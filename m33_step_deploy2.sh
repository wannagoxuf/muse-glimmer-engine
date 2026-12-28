#!/bin/bash
# 上线第二步：部署 → 启动 → 核验 → 启动日志核对
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"
echo "=== deploy ==="
bash deploy.sh 2>&1 | command grep -vE "含 (ncclAllReduce|smallops|ggml_backend_meta|common_state|llama_mask|llm_graph|archive skipped|continues slot)|二进制认识 GLIMMER_" | tail -14
echo "deploy exit=${PIPESTATUS[0]}"

n0=$(wc -l < logs/glimmer-server.log)
echo "=== start ==="
bash ctl.sh start 2>&1 | tail -6
echo "start exit=${PIPESTATUS[0]}"

echo "=== verify ==="
bash ctl.sh verify 2>&1 | tail -16
echo "verify exit=${PIPESTATUS[0]}"

echo "=== 本次启动的日志：缓存识别与告警 ==="
tail -n +"$((n0 + 1))" logs/glimmer-server.log | command grep -aE "compat-debug|disk prompt cache '|removing '|skipping '|initializing|main: server|listening| E " | cut -c1-230 | head -30
echo "E 级行数: $(tail -n +"$((n0 + 1))" logs/glimmer-server.log | command grep -ac ' E ')"
echo "=== 缓存目录 ==="
ls -l cache/ | awk '/\.cache$/{p=substr($9,1,16); n[p]++; s[p]+=$5} END{for(k in n) printf "  %s  %3d 个  %8.1f MiB\n", k, n[k], s[k]/1048576}'
nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv,noheader | head -2
