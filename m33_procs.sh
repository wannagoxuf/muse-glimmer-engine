#!/bin/bash
# 只读：查两个遗留进程的来历（启动时间、父进程、输出去向、脚本内容摘要、是否在访问生产端口）
set -u
for pid in 3716067 2575645; do
    p=/proc/$pid
    [ -d "$p" ] || { echo "pid $pid 已不存在"; continue; }
    echo "================ pid $pid ================"
    echo "启动: $(ps -o lstart= -p $pid)   已运行: $(ps -o etime= -p $pid)   父进程: $(ps -o ppid= -p $pid) ($(ps -o cmd= -p "$(ps -o ppid= -p $pid | tr -d ' ')" 2>/dev/null | cut -c1-100))"
    echo "用户: $(ps -o user= -p $pid)   CPU: $(ps -o %cpu= -p $pid)%   内存: $(ps -o rss= -p $pid) KB"
    echo "cmdline: $(tr '\0' ' ' < $p/cmdline | cut -c1-300)"
    echo "stdout -> $(readlink $p/fd/1 2>/dev/null)   stderr -> $(readlink $p/fd/2 2>/dev/null)"
    echo "打开的文件（前 12）:"
    ls -l $p/fd 2>/dev/null | awk '{print "   " $NF}' | command grep -v '^   /dev/\|^   socket\|^   pipe\|^   anon_inode\|^   /proc' | sort -u | head -12
    echo "网络连接:"
    ss -tnp 2>/dev/null | command grep "pid=$pid," | awk '{print "   " $4 " -> " $5}' | sort | uniq -c | head -8
    echo "子进程:"
    pgrep -P $pid -a | cut -c1-160 | sed 's/^/   /'
done
echo
echo "================ sticky_repro.py ================"
f=/D/home/wannago/work/glimmer-turbo/dashboard/sticky_repro.py
ls -la --time-style='+%m-%d %H:%M' "$f" 2>&1
wc -l "$f" 2>/dev/null
echo "--- 目录里的相关文件 ---"
ls -la --time-style='+%m-%d %H:%M' /D/home/wannago/work/glimmer-turbo/dashboard/ 2>/dev/null | tail -20
echo "--- 脚本里的目标地址 / 循环 / 关键动作 ---"
command grep -nE "http://|:[0-9]{5}|while |for .* in range|sleep|urlopen|requests\.|def |n_predict|max_tokens|tokens\[" "$f" 2>/dev/null | cut -c1-200 | head -50
echo "--- 进程累计 IO ---"
cat /proc/3716067/io 2>/dev/null | head -4
