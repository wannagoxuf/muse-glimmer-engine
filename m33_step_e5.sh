#!/bin/bash
# 受控实验 E5：停当前测试实例 → 缓存目录只留 a29a 原文件（轮 A 已证明等长可恢复）→ 重启 → 发「请求是缓存前缀」的短请求
#   bash m33_step_e5.sh <tag> <N> [KEY=VAL ...]
set -u
TDIR=/D/home/wannago/work/tmp-m33
tag=$1; n=$2; shift 2
NAME=a29abaaaf7bb2084-770051a16c59b3610a716e7cfa777f3d.cache
bash /tmp/hpy/m33_test_instance.sh stop 2>&1 | tail -2
mkdir -p "$TDIR/hold"
mv "$TDIR/cache"/*.cache "$TDIR/hold/" 2>/dev/null
cp "$TDIR/orig/$NAME" "$TDIR/cache/"
echo "=== 缓存目录 ==="
ls -la --time-style='+%m-%d %H:%M:%S' "$TDIR/cache" | command grep '\.cache' | awk '{printf "%s %s  %8.1f MiB  %s\n", $6, $7, $5/1048576, $8}'

LOG=$TDIR/test-$tag.log
rm -f "$LOG"
bash /tmp/hpy/m33_test_instance.sh start "$tag" "$@" 2>&1 | tail -4 || { echo "启动失败"; exit 1; }
command grep -aE "disk prompt cache '" "$LOG" | cut -c1-200

echo "=== 发请求 prompt = tokens[:$n]（缓存 $((713308)) token，请求是它的前缀）==="
python3 -u /tmp/hpy/m33_run_prefix.py "$tag" "$n" 2>&1 | tee "$TDIR/run-$tag.txt"

echo "=== 日志关键行（PROMPTLOAD 起，去掉进度行）==="
k=$(command grep -an "selected slot\|selected by" "$LOG" | head -1 | cut -d: -f1)
tail -n +"${k:-1}" "$LOG" | command grep -avE "progress =|graphs reused" | cut -c1-250 | head -60
