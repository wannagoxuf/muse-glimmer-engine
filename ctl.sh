#!/bin/bash
# ==============================================================================
# 生产实例日常操作入口
#
#   bash ctl.sh start            启动（配置只来自 env.sh；调用环境夹带受管变量会拒绝）
#   bash ctl.sh stop             优雅停止（SIGTERM 等磁盘缓存落盘，最长 180s）
#   bash ctl.sh restart          重启
#   bash ctl.sh status           进程/健康/commit 一览
#   bash ctl.sh verify           ★ 核验运行实例 = env.sh（环境变量、命令行、库来源、指纹、健康）
#   bash ctl.sh features         ★ 源码里的全部 GLIMMER_* 开关 vs env.sh 对照（防「忘了开」）
#   bash ctl.sh plan             打印"下一次启动会是什么样"（参数+环境+commit）
#   bash ctl.sh health           健康检查
#   bash ctl.sh logs [N]         看日志末尾（默认 50 行）
#
# 铁律（2026-12-26 主人令）：生产的一切都从本文件夹启动；配置的唯一来源是 env.sh。
# ==============================================================================
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

BIN_DIR=$PROD_ROOT/bin
BIN=$BIN_DIR/llama-server
LOG=$PROD_ROOT/logs/glimmer-server.log
MANIFEST=$BIN_DIR/manifest.txt
PIDFILE=$PROD_ROOT/glimmer.pid

health() { curl -s --max-time 5 "http://127.0.0.1:$GLIMMER_PORT/health"; }

# ------------------------------------------------------------------ start
cmd_start() {
    if ! reject_foreign_env; then exit 1; fi

    local fp
    fp=$(find_foreign_pid | head -n1)
    if [ -n "$fp" ]; then
        die "端口 $GLIMMER_PORT 被别的进程占用（pid=$fp，$(readlink -f "/proc/$fp/exe" 2>/dev/null)）。不是本文件夹起的，不动它；先处理它再启动。"
    fi

    local pid
    pid=$(find_pid || true)
    if [ -n "$pid" ]; then
        say "已在运行 pid=$pid"
        return 0
    fi

    if ! check_manifest "$MANIFEST" "$BIN_DIR"; then
        die "bin/ 与 manifest.txt 不符（被改过或没走 deploy.sh）。重新部署：bash deploy.sh"
    fi

    # 日志轮转：超过 512MB 归档为 .prev-时间戳
    if [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt $((512 * 1024 * 1024)) ]; then
        mv "$LOG" "$LOG.prev-$(date +%Y%m%d-%H%M%S)"
    fi

    local args=()
    mapfile -t args < <(engine_args)
    say "启动 $BIN（日志 $LOG，追加模式）"
    say "参数 $(printf '%s ' "${args[@]}" | cut -c1-200) ..."
    GL_LOG="$LOG" LD_LIBRARY_PATH="$BIN_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        setsid -f bash -c 'exec "$@" >> "$GL_LOG" 2>&1' _ "$BIN" "${args[@]}"

    local i
    for i in $(seq 1 150); do
        sleep 2
        if health | command grep -q '"status":"ok"'; then
            pid=$(find_pid || true)
            [ -n "$pid" ] && printf '%s\n' "$pid" > "$PIDFILE"
            say "READY after $((i * 2))s pid=${pid:-?}"
            say ""
            cmd_verify_summary
            return 0
        fi
        if ! pgrep -f "llama-serve[r].*--port $GLIMMER_PORT" >/dev/null; then
            say "进程退出了，日志末尾："
            tail -n 25 "$LOG"
            return 1
        fi
    done
    say "ERROR: 300s 内未就绪，日志末尾："
    tail -n 25 "$LOG"
    return 1
}

# ------------------------------------------------------------------ stop
cmd_stop() {
    local pid
    pid=$(find_pid || true)
    if [ -z "$pid" ]; then
        fp=$(find_foreign_pid | head -n1)
        [ -n "$fp" ] && say "注意：本服务没在跑，但端口被别的进程占着（pid=$fp），未动它"
        say "not running"
        return 0
    fi
    say "stopping pid=$pid (SIGTERM, graceful——等磁盘缓存落盘，最长 180s)..."
    kill "$pid"
    local i
    for i in $(seq 1 180); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
        say "180s 未退出，SIGKILL（归档落盘可能丢失——正常情况到不了这一步）"
        kill -9 "$pid"
        sleep 2
    fi
    kill -0 "$pid" 2>/dev/null && { say "ERROR: still alive"; return 1; }
    rm -f "$PIDFILE"
    say "stopped"
}

# ------------------------------------------------------------------ verify
# 运行中的实例必须与 env.sh 完全一致。任何一项不符都算 FAIL 并给非零退出码。
cmd_verify() {
    FAILED=0
    say "=== 核验运行实例 vs env.sh ==="
    local pid
    pid=$(find_pid || true)
    if [ -z "$pid" ]; then
        bad "没有运行中的生产进程（exe=$BIN 的）"
        return 1
    fi
    ok "进程 pid=$pid"

    # 1) 磁盘上的 bin 与 manifest 一致（防部署后被替换）
    check_manifest "$MANIFEST" "$BIN_DIR" || true

    # 2) exe / 运行中的库 / NCCL
    if [ "$(readlink -f "/proc/$pid/exe")" = "$BIN" ]; then
        ok "exe 来自本文件夹"
    else
        bad "exe 不是 $BIN：$(readlink -f "/proc/$pid/exe")"
    fi
    local badlib=0 f nccldir
    nccldir=$(readlink -f "$PROD_ROOT/nccl" 2>/dev/null)
    while read -r f; do
        f=$(readlink -f "$f" 2>/dev/null || echo "$f")   # maps 里软链接已按物理路径记录，统一归一化再比对
        case "$f" in
            "$BIN_DIR"/*) ;;
            /usr/lib/*|/lib/*) ;;
            /usr/local/cuda*) ;;
            "$nccldir"/*) ;;
            *) say "        异常库来源: $f"; badlib=1 ;;
        esac
    done < <(awk '$6 ~ /\.so/ {print $6}' "/proc/$pid/maps" | sort -u)
    if [ "$badlib" -eq 0 ]; then ok "映射的库全部来自本文件夹 / nccl / 系统"; else bad "有库来自其它目录"; fi
    if command grep -q libnccl "/proc/$pid/maps"; then ok "libnccl 已映射"; else bad "libnccl 未映射（AllReduce 走了内部慢速实现）"; fi

    # 3) 环境变量 = env.sh 的导出（受管名字面集合相等，多一个少一个都不行）
    local tmp; tmp=$(mktemp)
    tr '\0' '\n' < "/proc/$pid/environ" \
        | command grep -E "^(GLIMMER_|GGML_|SPEC_|LLAMA_|SMALLOPS_|NCCL_|CUDA_VISIBLE_DEVICES)" \
        | LC_ALL=C sort > "$tmp.got"
    expected_exports > "$tmp.want"
    if diff -u "$tmp.want" "$tmp.got" > "$tmp.diff"; then
        ok "环境变量与 env.sh 完全一致（$(wc -l < "$tmp.want") 项）"
    else
        bad "环境变量与 env.sh 不一致（< 缺的 / > 多的）："
        sed 's/^/        /' "$tmp.diff" | head -30
    fi

    # 4) 命令行参数 = engine_args（cmdline 首行是 argv[0]，程序路径本身，跳过）
    tr '\0' '\n' < "/proc/$pid/cmdline" | command grep -v '^$' | tail -n +2 | LC_ALL=C sort > "$tmp.got2"
    engine_args | LC_ALL=C sort > "$tmp.want2"
    if diff -u "$tmp.want2" "$tmp.got2" > "$tmp.diff2"; then
        ok "命令行参数与 env.sh 生成的完全一致（$(wc -l < "$tmp.want2") 项）"
    else
        bad "命令行参数与 env.sh 不一致（< 应有 / > 实际）："
        sed 's/^/        /' "$tmp.diff2" | head -30
    fi

    # 5) 健康
    if health | command grep -q '"status":"ok"'; then
        ok "health ok"
    else
        bad "health: $(health | head -c 120)"
    fi

    # 6) 本轮日志无静默回落
    if tail -n 2000 "$LOG" 2>/dev/null | command grep -q "NCCL not compiled"; then
        bad "日志里有 'NCCL not compiled'（二进制没带 NCCL）"
    else
        ok "日志无 NCCL 回落"
    fi

    rm -f "$tmp" "$tmp.got" "$tmp.want" "$tmp.diff" "$tmp.got2" "$tmp.want2" "$tmp.diff2"
    say ""
    if [ "$FAILED" -eq 0 ]; then
        say "核验通过：运行实例 = env.sh 的配置。"
        return 0
    fi
    say "核验失败 $FAILED 项。修配置：改 env.sh → bash ctl.sh restart；修二进制：bash build.sh → stop → deploy.sh → start"
    return 1
}

# start 结束时的快速核验（不阻塞启动成功与否的判定）
cmd_verify_summary() {
    local pid; pid=$(find_pid || true)
    [ -n "$pid" ] || return 0
    if expected_exports | LC_ALL=C sort | diff -q - <(tr '\0' '\n' < "/proc/$pid/environ" \
            | command grep -E "^(GLIMMER_|GGML_|SPEC_|LLAMA_|SMALLOPS_|NCCL_|CUDA_VISIBLE_DEVICES)" | LC_ALL=C sort) >/dev/null 2>&1; then
        say "快速核验：环境与 env.sh 一致 ✓（完整核验随时跑 bash ctl.sh verify）"
    else
        say "警告：运行环境与 env.sh 有出入，请立即 bash ctl.sh verify 查看明细"
    fi
}

# ------------------------------------------------------------------ features
# 源码里出现的每个 GLIMMER_* 开关 vs env.sh：双向对照（漏设 + 设了但源码不认识 = 疑似拼写错误）
cmd_features() {
    say "=== 源码 GLIMMER_* 开关 vs env.sh 对照 ==="
    local src=$SRC
    local names locs
    names=$(command grep -rhoE 'getenv\("(GLIMMER_[A-Z0-9_]+)"\)' \
        "$src/src" "$src/tools/server" "$src/common" "$src/ggml/src" \
        --include='*.cpp' --include='*.h' --include='*.c' --include='*.cu' --include='*.cuh' 2>/dev/null \
        | sed -E 's/.*getenv\("(GLIMMER_[A-Z0-9_]+)"\)/\1/' | LC_ALL=C sort -u)
    if [ -z "$names" ]; then
        die "在源码里没扫到任何 GLIMMER_* 开关（源码路径不对？src → $src）"
    fi

    local set_names
    set_names=$(expected_exports | awk -F= '{print $1}')
    local n missing=0 dead=0
    say ""
    say "源码里有、env.sh 没写（走代码默认值——确认这是有意的就好）："
    for n in $names; do
        if ! command grep -qxF "$n" <<< "$set_names"; then
            locs=$(command grep -rn "getenv(\"$n\"" "$src/src" "$src/tools/server" "$src/common" "$src/ggml/src" \
                --include='*.cpp' --include='*.h' --include='*.c' --include='*.cu' 2>/dev/null | head -n1 | cut -c1-120)
            printf '   [默认] %-34s %s\n' "$n" "$locs"
            missing=$((missing + 1))
        fi
    done
    [ "$missing" -eq 0 ] && say "   （无）"
    say ""
    say "env.sh 写了、源码里 getenv 不到（疑似拼写错误或残留；只查 GLIMMER_——GGML_/LLAMA_/SPEC_/NCCL_ 由参数框架或 NCCL 库读取，不做此检查）："
    local n_glimmer_exports=0
    for n in $set_names; do
        case "$n" in
            GLIMMER_*) n_glimmer_exports=$((n_glimmer_exports + 1))
                if ! command grep -qxF "$n" <<< "$names"; then
                    printf '   [可疑] %s\n' "$n"
                    dead=$((dead + 1))
                fi ;;
        esac
    done
    [ "$dead" -eq 0 ] && say "   （无）"
    say ""
    say "env.sh 显式设置：$n_glimmer_exports 个 GLIMMER_ 开关（导出共 $(printf '%s\n' "$set_names" | wc -l) 项）；源码 GLIMMER_ 开关总数：$(printf '%s\n' "$names" | wc -l) 个"
    say "诊断/探针类开关生产一律不开（GLIMMER_*_PROBE / *_VERIFY / *_PROF / *_DEBUG / LLAMA_TRACE 等）"
}

# ------------------------------------------------------------------ plan / status / logs
cmd_plan() {
    say "=== 下一次启动的形态（配置源 env.sh）==="
    say "源码：$(readlink -f "$SRC")  分支 $(git -C "$SRC" rev-parse --abbrev-ref HEAD)  commit $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null)"
    if [ -f "$MANIFEST" ]; then
        say "当前 bin：commit $(sed -n 's/^\[commit\] //p' "$MANIFEST" | cut -c1-10)（部署于 $(sed -n 's/^\[deployed-at\] //p' "$MANIFEST")）"
    else
        say "当前 bin：没有 manifest（未经 deploy.sh 部署）"
    fi
    say ""
    say "--- 环境变量（受管）---"
    expected_exports
    say ""
    say "--- 命令行 ---"
    engine_args | paste -d' ' - - | sed 's/^/    /'
}

cmd_status() {
    local pid
    pid=$(find_pid || true)
    if [ -n "$pid" ]; then
        ps -o pid,etime,rss --no-headers -p "$pid" | sed 's/^/pid /'
        say "commit $(sed -n 's/^\[commit\] //p' "$MANIFEST" 2>/dev/null | cut -c1-10)"
        say "health: $(health | head -c 80)"
    else
        fp=$(find_foreign_pid | head -n1)
        if [ -n "$fp" ]; then
            say "not running（端口被别的进程占着：pid=$fp $(readlink -f "/proc/$fp/exe" 2>/dev/null)）"
        else
            say "not running"
        fi
    fi
}

cmd_logs() { tail -n "${2:-50}" "$LOG"; }

# ------------------------------------------------------------------ 入口
case "${1:-}" in
    start)   cmd_start ;;
    stop)    cmd_stop ;;
    restart) cmd_stop; sleep 2; cmd_start ;;
    status)  cmd_status ;;
    verify)  cmd_verify ;;
    features) cmd_features ;;
    plan)    cmd_plan ;;
    health)  health ;;
    logs)    cmd_logs "$@" ;;
    *) sed -n '3,16p' "$0" ;;
esac
