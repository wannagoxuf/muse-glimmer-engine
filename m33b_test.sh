#!/bin/bash
# M33b 归档提速端到端测试（池化 state 缓冲 A/B）
# 用法: bash m33b_test.sh <POOL_MIB> <tag>
#   POOL_MIB=0     池关（旧行为基线：每次归档新 mmap，首触缺页）
#   POOL_MIB=10240 池开（修复：第 1 次归档预触，后续命中热页）
# 场景：A/B/C r0 三冷跑（C r0 admission 归档 A）→ A/B/C r1 轮转（每个 restore 驱逐归档上一会话残留）
# 取证：GLIMMER_CKPT_PROBE=1 的 [ckpt] PROMPTSAVE 分段计时（alloc/get-tgt/get-dft）
set -u
EXP=/D/home/wannago/work/norecompute-exp
T=/tmp/hpy/m33b
PORT=12351
POOL=$1
TAG=$2
mkdir -p "$T"
R=$T/result-$TAG.txt
: > "$R"

say() { echo "[$(date '+%T')] $*" | tee -a "$R"; }

send() { # send <payload.json> <n_predict> <outfile>
    local p=$1 np=$2 out=$3
    python3 -c "
import json,sys
d=json.load(open('$p'))
d['n_predict']=$np
d['cache_prompt']=True
sys.stdout.write(json.dumps(d))
" | curl -s --max-time 900 http://127.0.0.1:$PORT/completion \
        -H 'Content-Type: application/json' -d @- > "$out"
}

LOG=/D/home/wannago/work/tmp-m33/test-$TAG.log

say "=== M33b 场景 POOL_MIB=$POOL tag=$TAG ==="

bash /tmp/hpy/m33_test_instance.sh stop >/dev/null 2>&1
rm -rf /D/home/wannago/work/tmp-m33/cache
mkdir -p /D/home/wannago/work/tmp-m33/cache

bash /tmp/hpy/m33_test_instance.sh start "$TAG" \
    BIN_DIR=/D/home/wannago/work/glimmer-prod/build/bin \
    GLIMMER_CTX=640000 \
    GLIMMER_KV_BUDGET_TOKENS=640000 \
    GLIMMER_KV_RESERVE=8192 \
    GLIMMER_BACKFILL=0 \
    GLIMMER_STATE_POOL_MIB=$POOL \
    GLIMMER_CKPT_PROBE=1 || { say "FAIL: instance start"; exit 1; }

say "--- 三冷跑 r0 ---"
send $EXP/payloads/sessA_r0.json 64 $T/respA0-$TAG.json && say "A r0 done" || { say "FAIL: A r0"; exit 1; }
send $EXP/payloads/sessB_r0.json 64 $T/respB0-$TAG.json && say "B r0 done" || { say "FAIL: B r0"; exit 1; }
send $EXP/payloads/sessC_r0.json 64 $T/respC0-$TAG.json && say "C r0 done（admission 归档 A）" || { say "FAIL: C r0"; exit 1; }

say "--- r1 轮转（restore 驱逐归档链）---"
send $EXP/payloads/sessA_r1.json 64 $T/respA1-$TAG.json && say "A r1 done（归档 C 残留）" || { say "FAIL: A r1"; exit 1; }
send $EXP/payloads/sessB_r1.json 64 $T/respB1-$TAG.json && say "B r1 done（归档 A 残留）" || { say "FAIL: B r1"; exit 1; }
send $EXP/payloads/sessC_r1.json 64 $T/respC1-$TAG.json && say "C r1 done（归档 B 残留）" || { say "FAIL: C r1"; exit 1; }

bash /tmp/hpy/m33_test_instance.sh stop >/dev/null 2>&1

say "=== PROMPTSAVE 分段计时（$LOG）==="
command grep -a "PROMPTSAVE" "$LOG" | tee -a "$R" | cut -c1-200
say "=== archived 事件（时间戳差可算耗时）==="
command grep -aE "archived slot|archived .* tokens" "$LOG" | tee -a "$R" | cut -c1-200
say "=== E 级检查 ==="
command grep -ac "failed to load prompt" "$LOG" | tee -a "$R"
say "=== 场景结束 tag=$TAG ==="
