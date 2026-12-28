#!/bin/bash
# M33/M34 端到端测试实例（GPU0/1，端口 12351）。命令行逐项照抄生产 engine_args（直接用生产 lib.sh 生成），
# 配置来自 $TDIR/env.sh（= 即将部署为生产的那一版），与生产的差异只有：
#   端口/别名、--slot-save-path/--cache-disk 指向独立目录（不碰生产缓存）、二进制目录（默认 build/bin）、
#   独立的 pid/log。停止走 SIGTERM 并等待退出，不强杀。
#   bash m33_test_instance.sh start <tag> [BIN_DIR=<目录>] [KEY=VAL ...]   # KEY=VAL 追加/覆盖环境变量
#   bash m33_test_instance.sh stop
#   bash m33_test_instance.sh status
set -u
PROD_ROOT=${PROD_ROOT:-/D/home/wannago/work/glimmer-prod}
TDIR=/D/home/wannago/work/tmp-m33
PORT=12351
ALIAS=glimmer-test-m33
PIDFILE=$TDIR/test-instance.pid

. "$PROD_ROOT/lib.sh"

find_pid() {
    if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
        cat "$PIDFILE"
        return 0
    fi
    pgrep -f "llama-serve[r].*--port $PORT" | head -1
}

cmd_stop() {
    local pid; pid=$(find_pid || true)
    [ -z "$pid" ] && { say "not running"; return 0; }
    say "stopping test instance pid=$pid (SIGTERM)..."
    kill "$pid"
    for i in $(seq 1 180); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
        say "ERROR: still running after 180s (left running, not killed)"
        return 1
    fi
    rm -f "$PIDFILE"
    say "stopped"
}

cmd_start() {
    local tag=$1; shift
    local bin_dir=$PROD_ROOT/build/bin
    local kv
    for kv in "$@"; do
        case "$kv" in
            BIN_DIR=*) bin_dir=${kv#BIN_DIR=} ;;
        esac
    done
    local pid; pid=$(find_pid || true)
    [ -n "$pid" ] && { say "already running pid=$pid"; return 0; }
    local bin=$bin_dir/llama-server
    [ -x "$bin" ] || { say "MISSING: $bin"; return 1; }
    [ -f "$TDIR/env.sh" ] || { say "MISSING: $TDIR/env.sh"; return 1; }
    mkdir -p "$TDIR/cache"

    # ---- 与部署后的生产逐项一致的环境 ----
    # shellcheck disable=SC1091
    . "$TDIR/env.sh"
    export GLIMMER_PORT=$PORT GLIMMER_ALIAS=$ALIAS
    for kv in "$@"; do
        case "$kv" in
            BIN_DIR=*) ;;
            *) export "$kv" ;;
        esac
    done

    mapfile -t args < <(engine_args)
    local final=() i a
    i=0
    while [ $i -lt ${#args[@]} ]; do
        a=${args[$i]}
        if [ "$a" = "--slot-save-path" ] || [ "$a" = "--cache-disk" ]; then
            final+=("$a" "$TDIR/cache"); i=$((i+2))
        else
            final+=("$a"); i=$((i+1))
        fi
    done

    local log=$TDIR/test-$tag.log
    # GLIMMER_TEST_EXTRA：可选的追加命令行参数（如 "--log-verbose"），按空白切分成词
    read -ra extra <<< "${GLIMMER_TEST_EXTRA:-}"
    [ ${#extra[@]} -gt 0 ] && final+=("${extra[@]}")

    say "=== test instance [$tag]: bin=$bin_dir np=$GLIMMER_NP ctx=$GLIMMER_CTX port=$PORT log=$log"
    say "STICKY_GUARD=${GLIMMER_STICKY_GUARD:-<unset>} CKPT_PROBE=${GLIMMER_CKPT_PROBE:-<unset>} COMPAT_EXTRA=${GLIMMER_DISK_COMPAT_EXTRA:-<unset>}"
    say "cmdline: ${final[*]}" | cut -c1-600
    GL_LOG="$log" LD_LIBRARY_PATH="$bin_dir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        setsid -f bash -c 'exec "$@" >> "$GL_LOG" 2>&1' _ "$bin" "${final[@]}"

    sleep 2
    pid=$(find_pid || true)
    say "pid=$pid"
    for i in $(seq 1 150); do
        pid=$(find_pid || true)
        [ -z "$pid" ] && { say "DIED during startup; log tail:"; tail -n 30 "$log"; return 1; }
        if curl -s --max-time 3 "http://127.0.0.1:$PORT/health" | command grep -q '"status":"ok"'; then
            echo "$pid" > "$PIDFILE"
            say "READY after $((i*2+2))s pid=$pid"
            return 0
        fi
        sleep 2
    done
    say "ERROR: not ready in 300s"; tail -n 20 "$log"; return 1
}

case "${1:-}" in
    start) shift; cmd_start "$@" ;;
    stop)  cmd_stop ;;
    status) pid=$(find_pid || true); [ -n "$pid" ] && ps -o pid,etime --no-headers -p "$pid" || say "not running" ;;
    *) say "usage: $0 {start <tag> [BIN_DIR=<目录>] [KEY=VAL ...]|stop|status}"; exit 1 ;;
esac
