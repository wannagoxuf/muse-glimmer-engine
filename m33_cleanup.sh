#!/bin/bash
# A#9 清理执行：只删可再生的构建产物与本次测试的缓存副本。先核对引用与路径性质，再逐条删除。
set -u
W=/D/home/wannago/work
cd "$W"

BUILDS="
glimmer-turbo/llama.cpp/build
glimmer-turbo-tp2/llama.cpp/build
glimmer-turbo-tp2-ar/llama.cpp/build
glimmer-turbo-tp2-base415/llama.cpp/build
glimmer-turbo-tp2-draft/llama.cpp/build
glimmer-turbo-tp2-host/llama.cpp/build
glimmer-turbo-tp2-m22/llama.cpp/build-cuda
glimmer-turbo-tp2-m22/llama.cpp/build-cuda.pre-nccl-1225
glimmer-turbo-tp2-m25/llama.cpp/build
glimmer-turbo-tp2-m25-merge/llama.cpp/build
glimmer-turbo-tp2-m25-merge/llama.cpp/build-clean
glimmer-turbo-tp2-prefill/build
glimmer-turbo-tp2-restore-fix/build-cpu
glimmer-turbo-tp2-restore-fix/build-cuda
glimmer-turbo-tp2-topk/llama.cpp/build
glimmer-turbo-tp2-topk/llama.cpp/build-cache
glimmer-turbo-tp2-topk/llama.cpp/build-tree
glimmer-turbo-tp2-topk/llama.cpp/build-upstream
glimmer-turbo-tp2-upstream-pr/build-pr1
glimmer-turbo-tp2-upstream-pr/build-pr3
"
TMPS="
tmp-m33/hold
tmp-m33/cache
tmp-m33/orig
"

echo "=== 删前核对 ==="
bad=0
for p in $BUILDS $TMPS; do
    if [ ! -d "$p" ]; then echo "  不存在: $p"; bad=1; fi
    if [ -L "$p" ]; then echo "  是软链接，不删: $p"; bad=1; fi
done
# 没有运行进程的可执行文件/映射库在这些目录下
for proc in /proc/[0-9]*; do
    exe=$(readlink "$proc/exe" 2>/dev/null)
    case "$exe" in $W/tmp-m33/*|$W/*/llama.cpp/build*|$W/glimmer-turbo-tp2-prod/llama.cpp/build*|$W/glimmer-turbo-tp2-prefill/build*|$W/glimmer-turbo-tp2-upstream-pr/build*) echo "  进程 ${proc#/proc/} 的 exe 在清理范围内: $exe"; bad=1;; esac
    cwd=$(readlink "$proc/cwd" 2>/dev/null)
    case "$cwd" in $W/tmp-m33/*|$W/*/llama.cpp/build*) echo "  进程 ${proc#/proc/} 的 cwd 在清理范围内: $cwd"; bad=1;; esac
done
# 现役脚本是否引用被删目录（只看现役入口与 lib）
if command grep -nE "build-cuda|tmp-m33|llama\.cpp/build" glimmer-prod/*.sh glimmer-prod/env.sh 2>/dev/null | command grep -v "PROD_ROOT/build" ; then echo "  现役脚本有引用，见上"; bad=1; fi
[ $bad -ne 0 ] && { echo "核对未通过，不删"; exit 3; }
echo "  核对通过"

before=$(df --output=avail -B1 /D | tail -1)
echo "=== 删除构建产物 ==="
for p in $BUILDS; do s=$(du -sh "$p" 2>/dev/null | cut -f1); rm -rf -- "$p" && echo "  已删 $s  $p"; done
echo "=== 删除本次测试的缓存副本 ==="
for p in $TMPS; do s=$(du -sh "$p" 2>/dev/null | cut -f1); rm -rf -- "$p" && echo "  已删 $s  $p"; done
after=$(df --output=avail -B1 /D | tail -1)
echo "=== 结果 ==="
echo "释放 $(( (after - before) / 1024 / 1024 / 1024 )) GiB   $(df -h /D | tail -1)"
echo "保留: glimmer-turbo-tp2-m22/llama.cpp/build-ftl ($(du -sh glimmer-turbo-tp2-m22/llama.cpp/build-ftl 2>/dev/null | cut -f1))"
ls -la tmp-m33/ | tail -n +2
echo "=== 生产 ==="
bash glimmer-prod/ctl.sh status | tail -3
