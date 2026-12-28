#!/bin/bash
# 测试实例一轮：起实例（新二进制 + 新版 env.sh + 独立缓存目录）→ 跑驱动 → 抓本次日志的关键行。不负责停。
#   bash m33_step_round.sh <tag> [KEY=VAL ...]
set -u
TDIR=/D/home/wannago/work/tmp-m33
tag=$1; shift
LOG=$TDIR/test-$tag.log
rm -f "$LOG"

echo "=== 缓存目录 ==="
ls -la --time-style='+%m-%d %H:%M' "$TDIR/cache" | command grep '\.cache' | awk '{printf "%s %s  %8.1f MiB  %s\n", $6, $7, $5/1048576, $8}'

echo "=== 启动 [$tag] ==="
bash /tmp/hpy/m33_test_instance.sh start "$tag" "$@" 2>&1 | tail -6 || { echo "启动失败"; exit 1; }

echo "=== 启动段的缓存识别 ==="
command grep -aE "compat-debug|disk prompt cache '|removing '|skipping '" "$LOG" | cut -c1-230
echo "E 级行数: $(command grep -ac ' E ' "$LOG")"

echo "=== 驱动 ==="
python3 -u /tmp/hpy/m33_run_test.py "$tag" 2>&1 | tee "$TDIR/run-$tag.txt"

echo "=== 日志关键行 ==="
command grep -aE "loaded prompt with|\[ckpt\]|sticky-guard|selected by|selected slot|zero-copy hit|no-recompute\]|archive|saved prompt|prompt eval time|prompt cache|restore|POST|slot +release|kv-evict|backfill| E | W " "$LOG" \
  | command grep -avE "load_model:|print_timing:.*graphs reused" | cut -c1-250 | tail -70
