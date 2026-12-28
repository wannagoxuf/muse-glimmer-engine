#!/bin/bash
# 停机前只读预检：①新二进制认识新开关名 ②生产此刻的业务负载（槽/队列/metrics 两次采样/日志尾）
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"
echo "=== 新二进制里的开关名 ==="
LC_ALL=C command grep -ahoE "GLIMMER_STICKY_GUARD|GLIMMER_DISK_COMPAT_EXTRA|sticky-guard: task" build/bin/libllama-server-impl.so | sort | uniq -c
LC_ALL=C command grep -ac "llama_state_seq_layout_id" build/bin/libllama.so.1.2.0 | sed 's/^/libllama 含 layout_id 引用数: /'

echo "=== 生产状态 ==="
bash ctl.sh status 2>&1 | tail -6
pid=$(cat glimmer.pid 2>/dev/null)
echo "uptime: $(ps -o etime= -p "$pid" 2>/dev/null)"

echo "=== 槽与队列 ==="
curl -s --max-time 5 127.0.0.1:12347/slots | python3 -c '
import json, sys
s = json.load(sys.stdin)
print("slots: %d  processing: %d" % (len(s), sum(1 for x in s if x.get("is_processing"))))
for x in s:
    print("  slot %s processing=%s n_tokens=%s" % (x.get("id"), x.get("is_processing"), (x.get("prompt") or "").count(" ") + 1 if x.get("prompt") else None))
' 2>&1 | head -12

m() { curl -s --max-time 5 127.0.0.1:12347/metrics | command grep -E "^(llamacpp:requests_processing|llamacpp:requests_deferred|llamacpp:requests_running|llamacpp:n_busy_slots|llamacpp:n_idle_slots|llamacpp:prompt_tokens_total|llamacpp:tokens_predicted_total|llamacpp:requests_success_total) " ; }
echo "=== metrics 采样 1 ==="; m
sleep 8
echo "=== metrics 采样 2（8 秒后，数值不变 = 此刻无业务）==="; m

echo "=== 日志尾（时间戳 = 进程启动起算）==="
tail -n 6 logs/glimmer-server.log | cut -c1-220
echo "now: $(date '+%F %T')"
