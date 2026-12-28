#!/bin/bash
# ==============================================================================
# 从源码构建生产二进制 —— 配置写死在 env.sh，产物必须过自检
#
#   bash build.sh              配置（首次）+ 增量构建 + 自检，产物在 build/bin/
#   bash build.sh --reconfigure 强制重新配置 CMake
#   bash build.sh --clean        删掉 build/ 从零构建
#
# 约束（都是为了「manifest 里的 commit 能唯一代表这份二进制」）：
#   - 源码树（src/ 软链接）必须在分支 SRC_BRANCH 上，且工作区干净；否则拒绝构建。
#   - 构建目录固定是本文件夹的 build/，不借用任何实验构建目录。
#   - 构建完逐项自检（NCCL、功能符号、每个开关的名字、库搜索路径），有一项不过就不算构建成功。
# 构建与部署分开：这里只产出，`bash deploy.sh` 才会把产物换成生产 bin/。
# ==============================================================================
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

SRC=$PROD_ROOT/src
BUILD=$PROD_ROOT/build
MAKE=/usr/bin/make

say "=== Glimmer 生产构建 ==="
[ -d "$SRC" ] || die "源码树不存在：$SRC"
[ -x "$CMAKE" ] || die "CMake 不存在：$CMAKE（路径在 env.sh 的 CMAKE）"
[ -x "$MAKE" ] || die "make 不存在：$MAKE"

# ---- 源码状态 ----
branch=$(git -C "$SRC" rev-parse --abbrev-ref HEAD 2>/dev/null) || die "$SRC 不是 git 仓库"
commit=$(git -C "$SRC" rev-parse HEAD)
dirty=$(git -C "$SRC" status --porcelain 2>/dev/null | wc -l)
if [ "$branch" != "$SRC_BRANCH" ]; then
    die "源码树在分支 $branch 上，生产分支应为 $SRC_BRANCH（env.sh 的 SRC_BRANCH）。先切回去，或确认要换分支后改 env.sh。"
fi
if [ "$dirty" -ne 0 ]; then
    git -C "$SRC" status --short | head -10 | sed 's/^/    /'
    die "源码树有 $dirty 处未提交的改动：生产二进制必须能由 commit 唯一代表，先提交或还原。"
fi
say "源码：$SRC"
say "分支：$branch   commit：${commit:0:10}"

# ---- 配置 ----
# 配置项与 2026-12-26 上线验证过的构建逐项相同；多了两项库搜索路径设置：
#   CMAKE_BUILD_RPATH_USE_ORIGIN  同一构建里的库之间用 $ORIGIN 相对路径（默认会写死构建目录的绝对路径）
#   CMAKE_BUILD_RPATH             NCCL 从本文件夹的软链接找，搜索路径写成相对本文件夹
configure() {
    local log=$PROD_ROOT/logs/cmake-configure.log
    say "配置 CMake → $BUILD（日志 $log）"
    if ! "$CMAKE" -S "$SRC" -B "$BUILD" -G "$CMAKE_GENERATOR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CUDA_ARCHITECTURES=89 \
        -DCMAKE_CUDA_COMPILER=/usr/local/cuda-13.1/bin/nvcc \
        -DGGML_CUDA=ON -DGGML_CUDA_FA=ON -DGGML_CUDA_NCCL=ON \
        -DGGML_BACKEND_DL=OFF -DLLAMA_CURL=OFF \
        -DNCCL_ROOT="$PROD_ROOT/nccl" \
        -DCMAKE_BUILD_RPATH_USE_ORIGIN=ON \
        '-DCMAKE_BUILD_RPATH=$ORIGIN/../../nccl/lib:$ORIGIN/../nccl/lib' \
        > "$log" 2>&1; then
        tail -n 30 "$log"
        die "CMake 配置失败，完整日志：$log"
    fi
    { command grep -E "NCCL|CMAKE_CUDA_ARCHITECTURES|CMAKE_BUILD_TYPE|GGML_CUDA:|GGML_BACKEND_DL|LLAMA_CURL" "$BUILD/CMakeCache.txt" | sed 's/^/    /'; } || true
    command grep -q "^NCCL_LIBRARY:FILEPATH=." "$BUILD/CMakeCache.txt" || die "CMake 没找到 NCCL（NCCL_LIBRARY 为空）——不许带着这个状态构建，引擎会静默回落到慢速 AllReduce"
    if command grep -qi "NCCL not found" "$log"; then die "CMake 配置日志里出现 NCCL not found"; fi
    return 0
}

case "${1:-}" in
    --clean) say "删除 $BUILD"; rm -rf "$BUILD" ;;
    --reconfigure) rm -f "$BUILD/CMakeCache.txt" ;;
    "") ;;
    *) die "用法：bash build.sh [--reconfigure|--clean]" ;;
esac

[ -f "$BUILD/CMakeCache.txt" ] || configure
# 构建目录若指向别的源码树（整文件夹被搬过、或 src 换过），重新配置
if [ -f "$BUILD/CMakeCache.txt" ]; then
    cmake_src=$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$BUILD/CMakeCache.txt")
    if [ "$(readlink -f "$cmake_src")" != "$(readlink -f "$SRC")" ]; then
        say "构建目录记录的源码路径与当前不符，重新配置"
        rm -f "$BUILD/CMakeCache.txt"
        configure
    fi
fi

# ---- 构建 ----
t0=$SECONDS
say "构建 llama-server（-j$BUILD_JOBS，nice 10）……"
nice -n 10 "$MAKE" -C "$BUILD" llama-server -j"$BUILD_JOBS" > "$PROD_ROOT/logs/build.log" 2>&1 || {
    command grep -E "error|Error [0-9]" "$PROD_ROOT/logs/build.log" | head -20
    die "构建失败，完整日志：$PROD_ROOT/logs/build.log"
}
say "构建完成，用时 $(( (SECONDS - t0) / 60 )) 分 $(( (SECONDS - t0) % 60 )) 秒，日志 $PROD_ROOT/logs/build.log"

# ---- 自检 ----
say "自检 $BUILD/bin"
if check_binary "$BUILD/bin"; then
    say ""
    say "自检全部通过。部署为生产：先 bash ctl.sh stop，再 bash deploy.sh，再 bash ctl.sh start"
else
    say ""
    say "产物存于 $BUILD/bin（未通过自检，deploy.sh 也会拒绝）"
    exit 1
fi
