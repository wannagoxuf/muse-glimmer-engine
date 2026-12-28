#!/bin/bash
# 停机一步：紧挨着再查一次负载（有在跑/排队的请求就不停），然后 ctl.sh stop，再核对关停 flush 的落盘结果
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"
proc=$(curl -s --max-time 5 127.0.0.1:12347/metrics | awk '/^llamacpp:requests_processing /{print $2}')
defr=$(curl -s --max-time 5 127.0.0.1:12347/metrics | awk '/^llamacpp:requests_deferred /{print $2}')
busy=$(curl -s --max-time 5 127.0.0.1:12347/slots | python3 -c 'import json,sys; print(sum(1 for x in json.load(sys.stdin) if x.get("is_processing")))')
echo "负载: processing=${proc:-?} deferred=${defr:-?} busy_slots=${busy:-?}   $(date '+%T')"
if [ "${proc:-x}" != "0" ] || [ "${defr:-x}" != "0" ] || [ "${busy:-x}" != "0" ]; then
    echo "有业务在跑，不停机"; exit 3
fi
n0=$(ls cache/ | command grep -c '\.cache$')
echo "停机前缓存文件数: $n0"

bash ctl.sh stop 2>&1 | tail -12
echo "ctl.sh stop exit=${PIPESTATUS[0]}"

echo "=== 关停 flush 的落盘记录 ==="
tail -n 80 logs/glimmer-server.log | command grep -aE "flush: [0-9]+ prompt tokens|saved prompt with|NOT|flush:|terminat|shutdown|error|Error| E " | cut -c1-230
n1=$(ls cache/ | command grep -c '\.cache$')
echo "停机后缓存文件数: $n1"
ls -lat --time-style='+%m-%d %H:%M' cache/ | head -10
ss -ltnp 2>/dev/null | command grep -E ':12347\b' || echo "12347 已无监听"
nvidia-smi --query-gpu=index,memory.used --format=csv,noheader | head -2
