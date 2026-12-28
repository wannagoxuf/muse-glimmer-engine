#!/bin/bash
# A#9 清理前二级盘点（只读）：各 worktree 的构建产物大小、取证目录内容、git worktree 与分支状态
set -u
W=/D/home/wannago/work
cd "$W"
echo "=== git worktree 清单 ==="
git -C glimmer-turbo-tp2-m22/llama.cpp worktree list 2>&1 | cut -c1-170
echo
echo "=== 各 worktree 的构建产物（build* / bin / 第三方构建目录）==="
for d in glimmer-turbo glimmer-turbo-tp2 glimmer-turbo-tp2-*; do
    [ -d "$d" ] || continue
    for s in "$d" "$d/llama.cpp"; do
        for b in "$s"/build "$s"/build-* "$s"/build_* "$s"/bin "$s"/out "$s"/dist; do
            [ -d "$b" ] && du -sh "$b" 2>/dev/null
        done
    done
done
echo
echo "=== 各 worktree 的源码体积（不含构建）与 git 状态 ==="
for d in glimmer-turbo glimmer-turbo-tp2 glimmer-turbo-tp2-*; do
    [ -d "$d" ] || continue
    if [ -e "$d/llama.cpp/.git" ]; then
        br=$(git -C "$d/llama.cpp" rev-parse --abbrev-ref HEAD 2>/dev/null)
        hd=$(git -C "$d/llama.cpp" rev-parse --short HEAD 2>/dev/null)
        dirty=$(git -C "$d/llama.cpp" status --porcelain 2>/dev/null | wc -l)
        ahead=$(git -C "$d/llama.cpp" rev-list --count tp2-ftl-archive..HEAD 2>/dev/null)
        echo "$d/llama.cpp  branch=$br head=$hd 未提交=$dirty 相对 tp2-ftl-archive 领先提交=$ahead"
    elif [ -e "$d/.git" ]; then
        echo "$d  (自带 .git)"
    fi
done
echo
echo "=== 取证目录内容（前 12）==="
echo "--- glimmer-turbo-tp2/profile ---";   du -sh glimmer-turbo-tp2/profile/* 2>/dev/null | sort -h | tail -12
echo "--- m25-merge/first-token-latency ---"; du -sh glimmer-turbo-tp2-m25-merge/first-token-latency/* 2>/dev/null | sort -h | tail -12
echo "--- m25-merge/gap-probe ---";          du -sh glimmer-turbo-tp2-m25-merge/gap-probe/* 2>/dev/null | sort -h | tail -22
echo "--- glimmer-turbo-tp2-prod/llama.cpp ---"; du -sh glimmer-turbo-tp2-prod/llama.cpp/* 2>/dev/null | sort -h | tail -8
echo
echo "=== tmp-m33 测试产物 ==="
du -sh /D/home/wannago/work/tmp-m33/* 2>/dev/null
