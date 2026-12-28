#!/bin/bash
# 只读：现行进程启动时的盘缓存识别情况、签名相关行；历次启动的识别行
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"
LOG=logs/glimmer-server.log
echo "=== 现行进程启动段的盘缓存行 ==="
start=$(command grep -an "llama_server: initializing" "$LOG" | tail -1 | cut -d: -f1)
sed -n "${start},\$p" "$LOG" | command grep -aE "disk prompt cache|other files|prompts,|slot.save|cache-disk|cache_disk|compat" | cut -c1-240 | head -20
echo
echo "=== 历次启动的识别行（含轮转日志）==="
for f in logs/glimmer-server.log.prev-* "$LOG"; do
    [ -f "$f" ] || continue
    echo "--- $f ($(stat -c '%y' "$f" | cut -c1-16)) ---"
    command grep -aE "disk prompt cache '|saved prompt with|flush: [0-9]+ prompt tokens" "$f" | cut -c1-200 | tail -24
done
echo
echo "=== bin/manifest 与 releases ==="
cat bin/manifest.txt | sed -n '1,5p'
ls -1dt releases/bin-* 2>/dev/null | head -6
