#!/bin/bash
# M38 热会话守卫互挤场景测试（小池等比复现 12-28 生产互挤）
# 用法: bash m38_test.sh <GUARD_MS> <tag>
#   GUARD_MS=45000 守卫开（期望: busy 时热槽不被驱逐 -> defer -> B 完成后 retry 成功）
#   GUARD_MS=0     守卫关对照（旧行为: busy 时照样驱逐刚完成的热槽）
set -u
EXP=/D/home/wannago/work/norecompute-exp
T=/tmp/hpy/m38
PORT=12351
GUARD=$1
TAG=$2
mkdir -p "$T"
R=$T/result-$TAG.txt
: > "$R"

say() { echo "[$(date '+%T')] $*" | tee -a "$R"; }

send() { # send <payload.json> <n_predict> <outfile> [ignore_eos]
    local p=$1 np=$2 out=$3 ie=${4:-0}
    python3 -c "
import json,sys
d=json.load(open('$p'))
d['n_predict']=$np
d['cache_prompt']=True
d['ignore_eos']=bool($ie)
sys.stdout.write(json.dumps(d))
" | curl -s --max-time 900 http://127.0.0.1:$PORT/completion \
        -H 'Content-Type: application/json' -d @- > "$out"
}

wait_processing() { # 等 requests_processing >= $1（最多 120s）
    local want=$1 i
    for i in $(seq 1 120); do
        local n
        n=$(curl -s --max-time 3 http://127.0.0.1:$PORT/metrics | command grep '^llamacpp:requests_processing' | awk '{print $2}')
        [ -n "$n" ] && [ "$n" -ge "$want" ] && return 0
        sleep 1
    done
    return 1
}

LOG=/D/home/wannago/work/tmp-m33/test-$TAG.log

say "=== 场景开始 GUARD_MS=$GUARD tag=$TAG ==="

# 0) 干净起点：停旧实例 + 清测试缓存目录（不碰生产缓存）
bash /tmp/hpy/m33_test_instance.sh stop >/dev/null 2>&1
rm -rf /D/home/wannago/work/tmp-m33/cache
mkdir -p /D/home/wannago/work/tmp-m33/cache

# 1) 起测试实例（生产 env + 覆盖池=640000/reserve=8192/热守卫）
#    池 64 万：B+C 各 ~22 万驻留后空余 ~20 万 < A r1 需求 ~22 万 -> restore 必驱逐；
#    且 A r1 backfill 准入 22 万 <= 64 万 - B 在跑 22 万 = 42 万放行 -> 能直达 restore 撞 busy=1
bash /tmp/hpy/m33_test_instance.sh start "$TAG" \
    GLIMMER_CTX=640000 \
    GLIMMER_KV_BUDGET_TOKENS=640000 \
    GLIMMER_KV_RESERVE=8192 \
    GLIMMER_BACKFILL=0 \
    GLIMMER_RESTORE_HOT_GUARD_MS=$GUARD || { say "FAIL: instance start"; exit 1; }

# 2) 三会话冷跑（各 ~18 万 token；C r0 会触发 admission 驱逐 A -> 池里 B+C 驻留）
say "--- A r0 冷跑 ---"
send $EXP/payloads/sessA_r0.json 64 $T/respA0-$TAG.json || { say "FAIL: A r0"; exit 1; }
say "A r0 done: $(head -c 60 $T/respA0-$TAG.json)"
say "--- B r0 冷跑 ---"
send $EXP/payloads/sessB_r0.json 64 $T/respB0-$TAG.json || { say "FAIL: B r0"; exit 1; }
say "B r0 done: $(head -c 60 $T/respB0-$TAG.json)"
say "--- C r0 冷跑（触发 admission 驱逐 A）---"
send $EXP/payloads/sessC_r0.json 64 $T/respC0-$TAG.json || { say "FAIL: C r0"; exit 1; }
say "C r0 done: $(head -c 60 $T/respC0-$TAG.json)"

# 3) 关键场景：B r1 后台 decode 拉长（busy=1，ignore_eos 保证跑满 8000 tok ~15-25s），
#    等它进入 processing 后再发 A r1（restore ~22 万 cell：池里 B+C 各 ~22 万驻留、空余 ~20 万
#    -> 必驱逐；C t_last 刚刚 <45s 热槽 -> 守卫应拦 -> defer；B 完成 release 后 retry 成功）
say "--- B r1 后台（n_predict=8000 + ignore_eos 拉长 decode，制造 busy=1）---"
send $EXP/payloads/sessB_r1.json 8000 $T/respB1-$TAG.json 1 &
BPID=$!
wait_processing 1 || { say "FAIL: B r1 not processing in 120s"; exit 1; }
say "B r1 confirmed processing; sending A r1"
say "--- A r1 前台（restore ~22 万 cell，撞上 busy=1 + C 热槽）---"
send $EXP/payloads/sessA_r1.json 64 $T/respA1-$TAG.json
wait $BPID
say "B r1 done: $(head -c 60 $T/respB1-$TAG.json)"
say "A r1 done: $(head -c 60 $T/respA1-$TAG.json)"

# 4) 收尾
bash /tmp/hpy/m33_test_instance.sh stop >/dev/null 2>&1

# 5) 断言
say "=== 断言（对 $LOG）==="
python3 - "$LOG" "$R" "$GUARD" <<'PYEOF'
import io, re, sys
log, rout, guard = sys.argv[1], sys.argv[2], sys.argv[3]
L = io.open(log, encoding='utf-8', errors='replace').read().split('\n')

def count(pat):
    return sum(1 for l in L if re.search(pat, l))

def say(m):
    with open(rout, 'a', encoding='utf-8') as f:
        f.write(m + '\n')
    print(m)

nv_guard = count(r"no victim.*hot_guard=%s ms, busy=1" % guard)
evict    = [l for l in L if 'kv-evict-restore' in l and 'archived' in l]
cancel   = count(r"cancel task")
bigpref  = [l for l in L if re.search(r"prompt eval time.*\|\s+(\d{6}) tokens", l) and int(re.search(r"\|\s+(\d{6}) tokens", l).group(1)) >= 100000]
restore_fail = count(r"failed to load prompt from cache")
restore_ok   = count(r"restored after force-evicting|restored.*in place")

say("T1 no-victim(hot_guard=%s,busy=1) 次数: %d" % (guard, nv_guard))
say("T2 kv-evict-restore 驱逐 %d 次:" % len(evict))
for e in evict:
    say("    " + e.strip()[:200])
say("T3 cancel task 次数: %d" % cancel)
say("T4 >=10万 token prompt eval（全量重算取证）: %d 次" % len(bigpref))
for b in bigpref:
    say("    " + b.strip()[:200])
say("T5 restore 失败(defer 前兆): %d 次 / force-restore 成功: %d 次" % (restore_fail, restore_ok))

verdict = []
if guard == '45000':
    verdict.append(("T1 守卫生效(busy=1 时 no-victim)", nv_guard >= 1))
    verdict.append(("T3 无 cancel 风暴", cancel <= 2))
    verdict.append(("T4 无新增大冷跑", len(bigpref) <= 3))   # 只允许 A/B/C 三个 r0
    verdict.append(("T6 恢复最终成功", restore_ok >= 1 or (restore_fail >= 1 and count(r"prompt eval time.*\|\s+\d+ tokens") < 4)))
else:
    # 对照判据：驱逐发生，且 victim 的 t_last < 45000 ms（踢的是守卫本应保护的热槽 = 旧行为实锤）
    hot_kick = 0
    for e in evict:
        m = re.search(r"t_last (\d+) ms ago", e)
        if m and int(m.group(1)) < 45000:
            hot_kick += 1
    say("T1c 对照:踢热槽(t_last<45s)次数: %d" % hot_kick)
    verdict.append(("T1c 对照:守卫关时 busy 时段踢热槽(旧行为)", hot_kick >= 1))
allpass = all(v for _, v in verdict)
for name, v in verdict:
    say("  [%s] %s" % ('PASS' if v else 'FAIL', name))
say("=== 总判定: %s ===" % ('PASS' if allpass else 'FAIL'))
PYEOF

say "=== 场景结束 tag=$TAG ==="
