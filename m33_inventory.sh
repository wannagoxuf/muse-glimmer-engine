#!/bin/bash
# A#9 清理前盘点（只读）：各旧构建树的大小与内容、被谁引用（软链接 / 运行进程 / 生产脚本）
set -u
W=/D/home/wannago/work
cd "$W"
echo "=== 顶层目录大小 ==="
du -sh glimmer-* topk* 2>/dev/null | sort -h
echo
for d in glimmer-turbo-tp2-m25-merge glimmer-turbo-tp2 glimmer-turbo-tp2-prod; do
    [ -d "$d" ] || { echo "--- $d 不存在"; continue; }
    echo "--- $d（按大小，前 14）---"
    du -sh "$d"/* "$d"/.[!.]* 2>/dev/null | sort -h | tail -14
done
echo
echo "=== topk* ==="
ls -d topk* 2>/dev/null | while read -r t; do du -sh "$t"; ls "$t" | head -8; done
echo
echo "=== 指向这些目录的软链接（work 下两层内）==="
find "$W" -maxdepth 2 -type l -printf '%p -> %l\n' 2>/dev/null | command grep -E 'glimmer|topk' | head -20
echo
echo "=== 运行进程引用（cwd/exe/打开文件在这些目录下）==="
for p in /proc/[0-9]*; do
    pid=${p#/proc/}
    c=$(readlink "$p/cwd" 2>/dev/null)
    e=$(readlink "$p/exe" 2>/dev/null)
    case "$c $e" in *glimmer-turbo*|*topk*) echo "pid=$pid cwd=$c exe=$e cmd=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null | cut -c1-120)";; esac
done
echo
echo "=== 生产脚本对这些路径的引用 ==="
command grep -rn "glimmer-turbo-tp2\|topk" glimmer-prod/*.sh glimmer-prod/env.sh 2>/dev/null | cut -c1-200
echo
echo "=== 磁盘 ==="
df -h /D | tail -1
