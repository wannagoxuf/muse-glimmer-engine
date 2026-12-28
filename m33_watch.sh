#!/bin/bash
# 只读：上线后生产日志——请求/盘恢复/守卫/归档/E 级
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"
start=$(command grep -an "llama_server: initializing" logs/glimmer-server.log | tail -1 | cut -d: -f1)
echo "现行进程日志起始行 $start / 共 $(wc -l < logs/glimmer-server.log) 行   now $(date '+%T')   uptime $(ps -o etime= -p "$(cat glimmer.pid)")"
echo "E 级行数: $(tail -n +"$start" logs/glimmer-server.log | command grep -ac ' E ')"
echo "=== 关键事件 ==="
tail -n +"$start" logs/glimmer-server.log | command grep -aE "loaded prompt with|\[ckpt\]|sticky-guard|selected by|selected slot|no-recompute\]|archived|saved prompt|prompt eval time|kv-evict|kv-reserve\] slot [0-9]+ task [0-9]+ (waits|admitted)|slot +release|POST|removing '|skipping '|failed" \
  | command grep -av "graphs reused" | cut -c1-230 | tail -45
echo "=== metrics ==="
curl -s --max-time 5 127.0.0.1:12347/metrics | command grep -E "^(llamacpp:requests_processing|llamacpp:requests_deferred|llamacpp:requests_success_total|llamacpp:prompt_tokens_total|llamacpp:tokens_predicted_total|llamacpp:n_busy_slots|llamacpp:n_idle_slots) "
