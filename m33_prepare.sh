#!/bin/bash
# M33/M34 端到端测试准备：建独立缓存目录，把最大的那个 a29abaaaf7bb2084 缓存文件拷两份（orig 只读底版 / cache 供实例读写），
# 提取 token 序列，检查端口与生产现状。只读生产缓存目录，不写不删。
set -u
TDIR=/D/home/wannago/work/tmp-m33
PC=/D/home/wannago/work/glimmer-prod/cache
mkdir -p "$TDIR/orig" "$TDIR/cache"

echo "=== 生产缓存目录 ==="
ls -ld "$PC"
ls -la "$PC" | command grep -c '\.cache$' | sed 's/^/cache files: /'
echo "--- a29abaaaf7bb2084-* 按大小 ---"
ls -laS "$PC"/a29abaaaf7bb2084-*.cache 2>/dev/null | awk '{printf "%s %12.1f MiB %s\n", $6" "$7" "$8, $5/1048576, $9}'

big=$(ls -S "$PC"/a29abaaaf7bb2084-*.cache 2>/dev/null | head -1)
[ -n "$big" ] || { echo "没有找到 a29abaaaf7bb2084-* 文件"; exit 1; }
name=$(basename "$big")
echo "选中: $name ($(stat -c %s "$big") 字节)"

echo "=== 拷贝到 $TDIR ==="
[ -f "$TDIR/orig/$name" ] || { time cp "$big" "$TDIR/orig/$name"; }
[ -f "$TDIR/cache/$name" ] || { time cp "$TDIR/orig/$name" "$TDIR/cache/$name"; }
chmod a-w "$TDIR/orig/$name"
ls -la "$TDIR/orig" "$TDIR/cache"

echo "=== 提取 token ==="
python3 /tmp/hpy/m33_extract_tokens.py "$TDIR/orig/$name" "$TDIR" || exit 1
ls -la "$TDIR/tokens_full.json"

echo "=== 端口 / 生产现状 ==="
ss -ltnp 2>/dev/null | command grep -E ':(12347|12351|12359)\b' || echo "12347/12351/12359 均无监听或 ss 无输出"
bash /D/home/wannago/work/glimmer-prod/ctl.sh status 2>&1 | tail -8
nvidia-smi --query-gpu=index,memory.used,memory.total,utilization.gpu --format=csv,noheader
df -h /D | tail -1
