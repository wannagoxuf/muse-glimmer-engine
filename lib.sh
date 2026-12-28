#!/bin/bash
# ==============================================================================
# Glimmer 两卡（TP2）生产 —— 共用函数（build.sh / deploy.sh / ctl.sh 都 source 本文件）
# 所有判据只在这里定义一份：哪些文件必须存在、哪些功能必须编进二进制、哪些环境变量必须导出、
# 命令行长什么样。三个脚本对「什么是正确的生产」没有各自的说法。
# ==============================================================================

PROD_ROOT=${PROD_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)}
export PROD_ROOT
SRC=$PROD_ROOT/src        # 源码树（软链接），build.sh 与 ctl.sh 的 features/plan 都用它
BIN_DIR_DEFAULT=$PROD_ROOT/bin

# 受管环境变量前缀（配置事实，放在这里以便 load_env 在加载 env.sh 之前就能识别它们）
MANAGED_PREFIXES="GLIMMER_ GGML_ SPEC_ LLAMA_ SMALLOPS_ NCCL_ CUDA_VISIBLE_DEVICES"

# 引擎运行需要的文件（libggml-base 没有 RUNPATH 之外的依赖，其余每个都带指向构建目录的搜索路径）
RUNTIME_FILES=(
    llama-server
    libllama-server-impl.so
    libllama.so.1.2.0
    libllama-common.so.1.2.0
    libmtmd.so.1.2.0
    libggml.so.1.3.0
    libggml-base.so.1.3.0
    libggml-cuda.so.1.3.0
    libggml-cpu.so.1.3.0
)

C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YLW=$'\033[33m'; C_OFF=$'\033[0m'
say() { printf '%s\n' "$*"; }
ok()  { printf '  %s[PASS]%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
bad() { printf '  %s[FAIL]%s %s\n' "$C_RED" "$C_OFF" "$*"; FAILED=$((FAILED + 1)); }
wrn() { printf '  %s[WARN]%s %s\n' "$C_YLW" "$C_OFF" "$*"; }
die() { printf '%s错误:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

# ------------------------------------------------------------------ 配置
load_env() {
    # 在加载 env.sh 之前，快照调用环境里已存在的受管变量（名字=值）。
    # 之后 reject_foreign_env 拿这份快照判断"调用者带了什么"，不会被 env.sh 自己的导出污染。
    CALLER_MANAGED=$(compgen -e | while read -r v; do
        if is_managed_name "$v"; then printf '%s=%s\n' "$v" "${!v}"; fi
    done | LC_ALL=C sort)

    # shellcheck disable=SC1091
    . "$PROD_ROOT/env.sh" || die "无法加载 $PROD_ROOT/env.sh"
    for v in GLIMMER_PORT GLIMMER_ALIAS GLIMMER_TP2_GPU SRC_BRANCH CMAKE; do
        [ -n "${!v:-}" ] || die "env.sh 缺少 $v"
    done
}

# 变量名是否以任一受管前缀开头
is_managed_name() {
    local v=$1 p
    for p in $MANAGED_PREFIXES; do
        case "$v" in "$p"*) return 0 ;; esac
    done
    return 1
}

# 本文件导出的、受管前缀的环境变量，格式 NAME=VALUE，按名排序（= 运行实例必须呈现的环境）
expected_exports() {
    local v
    for v in $(compgen -e); do
        if is_managed_name "$v"; then printf '%s=%s\n' "$v" "${!v}"; fi
    done | LC_ALL=C sort
}

# 运行实例里允许出现、但不是本文件导出的受管变量（引擎或运行库自己会设）
EXPECTED_EXTRA_ENV=()

# 引擎的完整命令行参数（每行一个），ctl.sh 用它启动，也用它核对运行中的实例
engine_args() {
    cat <<EOF
-m
$PROD_ROOT/models/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf
--mmproj
$PROD_ROOT/models/mmproj-Muse-Glimmer-1.5-30B-INT4.gguf
--mmproj-device
CUDA1
-ngl
999
-fa
on
-ub
4096
-np
$GLIMMER_NP
-c
$GLIMMER_CTX
-ctk
$GLIMMER_CTK
-ctv
$GLIMMER_CTV
--kv-unified
-sm
tensor
--model-draft
$PROD_ROOT/models/dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf
-ngld
999
--spec-type
$GLIMMER_SPEC_TYPE
--spec-draft-n-max
$GLIMMER_NMAX
--spec-draft-device
CUDA0
--spec-draft-n-ubatch
$GLIMMER_DRAFT_UB
--jinja
--temp
1.0
--top-p
0.95
--top-k
64
--image-max-tokens
$GLIMMER_IMG_MAX
--host
127.0.0.1
--port
$GLIMMER_PORT
--alias
$GLIMMER_ALIAS
--metrics
--cache-ram
$GLIMMER_CACHE_RAM
--slot-save-path
$PROD_ROOT/cache
--cache-disk
$PROD_ROOT/cache
EOF
}

# 调用者环境里不得夹带受管变量：那会在不知不觉中覆盖 env.sh（配置漂移的来源）。
# 判定基于 load_env 时的快照：同名同值放行（无害），env.sh 未定义的或值不同的拦下。
reject_foreign_env() {
    if [ -z "${CALLER_MANAGED:-}" ]; then
        return 0
    fi
    local want line vname cur conflict=0
    want=$(expected_exports)
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        vname=${line%%=*}
        if command grep -qxF -- "$line" <<< "$want"; then
            continue    # 与 env.sh 完全同值，无害
        fi
        cur=$(command grep -F -- "${vname}=" <<< "$want" | head -n1)
        say "调用环境夹带受管变量 ${line%%=*}（调用值 ${line#*=}；env.sh 设定 ${cur#*=}）"
        conflict=1
    done <<< "$CALLER_MANAGED"
    if [ "$conflict" -ne 0 ]; then
        say "先 unset 它们（生产配置只认 env.sh），或换一个干净的环境执行。"
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------ 找进程
# 只认「可执行文件就在本文件夹 bin/ 里」的进程；别的目录起的同名服务不管（也不碰）
find_pid() {
    local p
    for p in $(pgrep -f "llama-serve[r].*--port $GLIMMER_PORT" 2>/dev/null); do
        if [ "$(readlink -f "/proc/$p/exe" 2>/dev/null)" = "$PROD_ROOT/bin/llama-server" ]; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    return 1
}

# 占着端口的、不是本文件夹起的进程（旧入口/手工起的）：只报告，绝不杀
find_foreign_pid() {
    local p
    for p in $(pgrep -f "llama-serve[r].*--port $GLIMMER_PORT" 2>/dev/null); do
        if [ "$(readlink -f "/proc/$p/exe" 2>/dev/null)" != "$PROD_ROOT/bin/llama-server" ]; then
            printf '%s\n' "$p"
        fi
    done
    return 0
}

# ------------------------------------------------------------------ 二进制自检
# check_binary <目录>：这份产物能不能当生产用。任何一项不过，build/deploy 都不会往下走。
check_binary() {
    local dir=$1 f p lc found
    FAILED=0
    [ -x "$dir/llama-server" ] || { bad "缺 $dir/llama-server"; return 1; }

    # 1) 运行需要的文件齐全
    local missing=()
    for f in "${RUNTIME_FILES[@]}"; do [ -f "$dir/$f" ] || missing+=("$f"); done
    if [ ${#missing[@]} -eq 0 ]; then ok "运行文件齐全（${#RUNTIME_FILES[@]} 个）"; else bad "缺文件：${missing[*]}"; fi
    [ ${#missing[@]} -eq 0 ] || return 1

    # 2) 功能符号/字符串（清单在 env.sh 的 FEATURE_CHECKS）
    local item lib needle mode
    for item in "${FEATURE_CHECKS[@]}"; do
        IFS='|' read -r lib needle mode <<< "$item"
        f="$dir/$lib"
        case "$mode" in
            u) lc=$(LC_ALL=C nm -D "$f" 2>/dev/null | awk '$1=="U"{print $2}' | command grep -cF -- "$needle") ;;
            q) lc=$(LC_ALL=C nm -C "$f" 2>/dev/null | command grep -cF -- "$needle") ;;
            a) lc=$(command grep -acF -- "$needle" "$f") ;;
            *) lc=0 ;;
        esac
        if [ "${lc:-0}" -gt 0 ]; then ok "$lib 含 $needle"; else bad "$lib 里找不到 $needle（$mode）"; fi
    done

    # 3) env.sh 导出的每个 GLIMMER_* 开关，名字必须出现在二进制里：缺了说明这份二进制不认识这个开关
    #    （编译了旧分支/漏了补丁时，启动脚本设了也白设）
    local names
    names=$(expected_exports | awk -F= '/^GLIMMER_/{print $1}')
    if [ -n "$names" ]; then
        found=$(printf '%s\n' "$names" | LC_ALL=C command grep -ahoF -f /dev/stdin "${RUNTIME_FILES[@]/#/$dir/}" 2>/dev/null | LC_ALL=C sort -u)
        local n
        for n in $names; do
            if command grep -qxF -- "$n" <<< "$found"; then ok "二进制认识 $n"; else bad "二进制里没有开关 $n"; fi
        done
    fi

    # 4) NCCL 真的能加载（库文件存在且在搜索路径上）
    if LC_ALL=C ldd "$dir/libggml-cuda.so.1.3.0" 2>/dev/null | command grep -q "libnccl.so"; then
        ok "libnccl 可解析：$(LC_ALL=C ldd "$dir/libggml-cuda.so.1.3.0" | awk '/libnccl.so/{print $3}')"
    else
        bad "libggml-cuda 找不到 libnccl"
    fi

    # 5) 库搜索路径不得指向本文件夹之外的工作目录（否则不经脚本直接运行时会加载别处的库）
    local rp_bad=0
    for f in "${RUNTIME_FILES[@]}"; do
        local rp entry
        rp=$(LC_ALL=C readelf -d "$dir/$f" 2>/dev/null | sed -n 's/.*(\(RUNPATH\|RPATH\)).*\[\(.*\)\].*/\2/p')
        for entry in $(tr ':' '\n' <<< "$rp" | command grep -v '^$'); do
            case "$entry" in
                '$ORIGIN'*) ;;
                "$PROD_ROOT"/*) ;;
                /usr/local/cuda*) ;;
                *) bad "$f 的库搜索路径指向本文件夹之外：$entry"; rp_bad=1 ;;
            esac
        done
    done
    [ "$rp_bad" -eq 0 ] && ok "库搜索路径只含 \$ORIGIN / 本文件夹 / 系统 CUDA"

    [ "$FAILED" -eq 0 ]
}

# ------------------------------------------------------------------ 指纹
# manifest.txt：bin/ 里每个文件的 md5 + 来源。ctl.sh verify 用它判断「磁盘上的生产文件被动过没有」
manifest_md5() {
    local dir=$1
    ( cd "$dir" && for f in *; do
        [ -f "$f" ] || continue
        [ "$f" = "manifest.txt" ] && continue
        printf '%s  %s\n' "$(md5sum < "$f" | cut -d' ' -f1)" "$f"
      done | LC_ALL=C sort -k2 )
}

check_manifest() {
    local mf=$1 dir=$2 want got
    [ -f "$mf" ] || { bad "没有 $mf（bin/ 不是经 deploy.sh 部署的）"; return 1; }
    want=$(awk '/^\[md5\]/{f=1;next} /^\[/{f=0} f&&NF' "$mf")
    got=$(manifest_md5 "$dir")
    if [ "$want" = "$got" ]; then ok "bin/ 与 manifest.txt 指纹一致（$(wc -l <<< "$got") 个文件）"; return 0; fi
    bad "bin/ 与 manifest.txt 不一致（文件被替换/增删，或没走 deploy.sh）"
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | command grep '^[<>]' | head -12 | sed 's/^/        /'
    return 1
}
