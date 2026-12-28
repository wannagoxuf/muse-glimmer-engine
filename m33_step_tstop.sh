#!/bin/bash
# 停测试实例并核对关停落盘（新二进制写出的应是新签名 7c1c…；写入时盘上作为其前缀的旧文件会被取代）
set -u
TDIR=/D/home/wannago/work/tmp-m33
tag=$1
bash /tmp/hpy/m33_test_instance.sh stop 2>&1 | tail -3
echo "=== 关停落盘记录 [$tag] ==="
command grep -aE "flush: [0-9]+ prompt tokens|saved prompt with|flush_to_disk|NOT|are on disk" "$TDIR/test-$tag.log" | cut -c1-230
echo "=== 缓存目录现状 ==="
ls -la --time-style='+%m-%d %H:%M:%S' "$TDIR/cache" | command grep '\.cache' | awk '{printf "%s %s  %8.1f MiB  %s\n", $6, $7, $5/1048576, $8}'
nvidia-smi --query-gpu=index,memory.used --format=csv,noheader | head -2
