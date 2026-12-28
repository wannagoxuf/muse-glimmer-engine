#!/bin/bash
# H 第二轮：① 本卡 Tensor Core / CUDA core 实测峰值 ② nsys 展开 CUDA Graph（全量段 H5 + 增量段 H6）
#           ③ ncu 逐类 kernel 管线计数器（H2，跳过量取自 H5 的真实 kernel 构成）
# 同一 bin（=生产 36572854e1）、env=生产白名单 + 探针。收尾清理并 ctl.sh start 拉起生产。停实例一律 SIGTERM。
# 用法：nohup bash h_run2.sh GO > /tmp/h2s.out 2>&1 &
set -u
[ "${1:-}" = GO ] || { echo "need GO"; exit 1; }

PROD=/D/home/wannago/work/glimmer-prod
GAPD=/D/home/wannago/work/glimmer-turbo-tp2-m25-merge/gap-probe
BIN=$PROD/build/bin
SLOTDIR=$GAPD/test-slot-cache
OUT=$GAPD/h-out
ENVF=$OUT/h_env.list
PORT=12359
GGUF=/D/home/wannago/work/models/Muse-Glimmer-1.5-30B-GGUF

cp "$ENVF" "$OUT/h_env_ncu.list"
echo "GGML_CUDA_DISABLE_GRAPHS=1" >> "$OUT/h_env_ncu.list"
rm -f "$OUT/h2.skip"

ARGS=(
  -m "$GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
  --mmproj "$GGUF/mmproj-Muse-Glimmer-1.5-30B-INT4.gguf" --mmproj-device CUDA1
  -ngl 999 -fa on -ub 4096 -np 1 -c 1258291 -ctk q8_0 -ctv q8_0 --kv-unified -sm tensor
  --model-draft "$GGUF/dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
  -ngld 999 --spec-type draft-dflash --spec-draft-n-max 15 --spec-draft-device CUDA0 --spec-draft-n-ubatch 512
  --jinja --temp 1.0 --top-p 0.95 --top-k 64 --image-max-tokens 4096
  --host 127.0.0.1 --port $PORT --alias glimmer-test-tp2 --metrics
  --cache-ram 65536 --slot-save-path "$SLOTDIR" --cache-disk "$SLOTDIR"
)

ts()   { date '+%H:%M:%S'; }
say()  { echo "[$(ts)] $*"; }
srv_pid() { pgrep -f "glimmer-prod/build/bin/llama-server -m" 2>/dev/null; }

start_inst() {
  local logf=$1; shift
  local pid; pid=$(srv_pid | head -1)
  [ -n "$pid" ] && { say "already running pid=$pid"; return 0; }
  mkdir -p "$SLOTDIR"
  mapfile -t EV < "$ENVF"
  if [ $# -eq 0 ]; then
    setsid -f nohup env "${EV[@]}" "$BIN/llama-server" "${ARGS[@]}" > "$logf" 2>&1 < /dev/null
  else
    setsid -f nohup "$@" "$BIN/llama-server" "${ARGS[@]}" > "$logf" 2>&1 < /dev/null
  fi
  local i
  for i in $(seq 1 180); do
    sleep 2
    if curl -s --max-time 3 "http://127.0.0.1:$PORT/health" 2>/dev/null | command grep -q '"status":"ok"'; then
      pid=$(srv_pid | head -1)
      say "READY after $((i*2))s pid=$pid user=$(ps -o user= -p "$pid" 2>/dev/null)"
      return 0
    fi
    srv_pid >/dev/null || { say "DIED during startup; log tail:"; tail -n 20 "$logf"; tail -n 20 "$OUT/H2.ncu.log" 2>/dev/null; return 1; }
  done
  say "ERROR: not ready in 360s"; tail -n 15 "$logf"; return 1
}

stop_inst() {
  local pid i
  pid=$(srv_pid | head -1)
  if [ -n "$pid" ]; then
    if [ "$(ps -o user= -p "$pid" 2>/dev/null)" = root ]; then sudo -n kill "$pid"; else kill "$pid"; fi
    for i in $(seq 1 240); do srv_pid >/dev/null || break; sleep 1; done
    if srv_pid >/dev/null; then say "STOP ERROR: still running after 240s (left running, NOT killed)"; return 1; fi
    say "stopped (SIGTERM, ${i}s)"
  else
    say "stop: not running"
  fi
  for i in $(seq 1 450); do pgrep -f "nsight-(compute|systems)" >/dev/null || break; sleep 2; done
  pgrep -f "nsight-(compute|systems)" >/dev/null && say "WARN: profiler still alive after 900s" || say "profiler exited"
  return 0
}

clear_cache() { rm -rf "$SLOTDIR" 2>/dev/null; sudo -n rm -rf "$SLOTDIR" 2>/dev/null; mkdir -p "$SLOTDIR"; }

send() {
  local label=$1 pf=$2 np=$3 lim=$4 t0=$(date +%s)
  timeout "$lim" python3 "$GAPD/send_prompt.py" $PORT "$pf" --n-predict "$np" --label "$label" > "/tmp/$label.json" 2>&1
  say "$label: send rc=$? wall=$(( $(date +%s) - t0 ))s"
  python3 - "/tmp/$label.json" "$label" <<'PYEOF'
import json, sys
try:
    line = open(sys.argv[1]).read()
    j = json.loads(line[line.index('{'):line.rindex('}')+1])
    t = j.get('timings') or {}
    print("  %s: cache_n=%s prompt_n=%s prompt_ms=%.0f -> %.1f tok/s | sha=%s" % (
        sys.argv[2], t.get('cache_n'), t.get('prompt_n'), t.get('prompt_ms') or 0,
        t.get('prompt_per_second') or 0, (j.get('content_sha256') or '?')[:12]))
except Exception as e:
    print("  parse fail:", e, open(sys.argv[1]).read()[:300])
PYEOF
}

say "=== 前置 ==="
[ -x "$BIN/llama-server" ] || { say "MISSING $BIN/llama-server"; exit 1; }
[ -x /tmp/hpy/bench_tc ] || { say "MISSING /tmp/hpy/bench_tc"; exit 1; }
sudo -n true 2>/dev/null || { say "sudo 不可用"; exit 1; }
say "bin md5 $(md5sum "$BIN/llama-server" | cut -c1-12)"
bash "$PROD/ctl.sh" status

say "=== 优雅停生产 ==="
bash "$PROD/ctl.sh" stop || { say "生产停不掉，中止（不动生产）"; exit 1; }
sleep 2

say "=== R0 本卡峰值：FP16 / INT8 / FP8 Tensor Core 与 CUDA core FP32（GPU 空闲，各约 12 s）==="
( nvidia-smi --query-gpu=clocks.sm,clocks.mem,power.draw,temperature.gpu --format=csv,noheader -i 0 -l 1 > "$OUT/R0.smi.csv" 2>&1 & echo $! > "$OUT/R0.smi.pid" )
CUDA_VISIBLE_DEVICES=0 /tmp/hpy/bench_tc 3 2>&1 | tee "$OUT/R0.txt"
kill "$(cat "$OUT/R0.smi.pid")" 2>/dev/null
python3 - "$OUT/R0.smi.csv" <<'PYEOF'
import sys, re
rows = [l.strip() for l in open(sys.argv[1]) if l.strip()]
clk = [int(re.match(r"\s*(\d+)", l).group(1)) for l in rows if re.match(r"\s*\d+", l)]
pw = [float(l.split(",")[2].strip().split()[0]) for l in rows if l.count(",") >= 2]
if clk:
    print("  SM 时钟 MHz：min %d / 中位 %d / max %d；功耗 W：max %.0f（boost 时钟会随功耗墙下降）" % (
        min(clk), sorted(clk)[len(clk)//2], max(clk), max(pw) if pw else 0))
PYEOF

say "=== H5 清缓存 -> nsys(展开 CUDA Graph + 管线指标) -> 全量 p130 ==="
clear_cache
start_inst "$OUT/H5.log" sudo -n "$OUT/h_wrap_nsys2.sh" H5 || { say "H5 START FAIL"; tail -n 20 "$OUT/H5.log"; }
send H5 /tmp/gap_p130.txt 4 3600
stop_inst
touch "$OUT/H5.done"

say "=== H6 nsys(同上) -> 增量 p260（沿用 H5 落盘的缓存）==="
start_inst "$OUT/H6.log" sudo -n "$OUT/h_wrap_nsys2.sh" H6 || { say "H6 START FAIL"; tail -n 20 "$OUT/H6.log"; }
send H6 /tmp/gap_p260.txt 8 3600
stop_inst

say "=== H2 清缓存 -> ncu(禁用 CUDA Graph) -> 全量 p130；等 h2.skip（最多 480s，缺省 0）==="
clear_cache
i=0
while [ ! -f "$OUT/h2.skip" ] && [ $i -lt 96 ]; do sleep 5; i=$((i+1)); done
say "h2.skip = $(cat "$OUT/h2.skip" 2>/dev/null || echo 0)"
start_inst "$OUT/H2.log" sudo -n "$OUT/h_wrap_ncu2.sh" || { say "H2 START FAIL"; tail -n 20 "$OUT/H2.log"; tail -n 20 "$OUT/H2.ncu.log" 2>/dev/null; }
send H2 /tmp/gap_p130.txt 4 2400
stop_inst

say "=== 收尾：清理 -> 拉起生产 ==="
clear_cache
sudo -n chown -R wannago:wannago "$OUT" 2>/dev/null
rm -f "$GAPD/test-instance.pid"
bash "$PROD/ctl.sh" start
say "生产状态：$(bash "$PROD/ctl.sh" status | tr '\n' ' ')"
say "H2DONE"
