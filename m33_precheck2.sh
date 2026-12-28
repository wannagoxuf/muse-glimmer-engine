#!/bin/bash
# 停机前第二步只读检查：最后那个大会话（槽里的残留）在盘上有没有归档；盘上有没有被启动时判为不可读的文件会被新二进制删除
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"
LOG=logs/glimmer-server.log
start=$(command grep -n "llama_server: initializing" "$LOG" | tail -1 | cut -d: -f1)
echo "现行进程日志起始行: $start / 共 $(wc -l < "$LOG") 行"
echo "=== task 1626141 在现行进程里的关键行 ==="
tail -n +"$start" "$LOG" | command grep -a "task 1626141" | command grep -aE "prompt eval time|loaded prompt|archive|restore|cache|n_tokens|prompt processing|n_past" | cut -c1-260 | tail -12
echo "=== 现行进程里的盘恢复/归档行（最近 12 条）==="
tail -n +"$start" "$LOG" | command grep -aE "loaded prompt with|PROMPTSAVE|archive|saving prompt|saved prompt" | cut -c1-230 | tail -12
echo "=== 盘缓存最近修改的文件 ==="
ls -lat --time-style='+%m-%d %H:%M' cache/ | head -8
echo "=== 按前缀统计（文件数 / 总大小）==="
ls -l cache/ | awk '/\.cache$/{p=substr($9,1,16); n[p]++; s[p]+=$5} END{for(k in n) printf "  %s  %3d 个  %8.1f MiB\n", k, n[k], s[k]/1048576}'
