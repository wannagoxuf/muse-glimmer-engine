#!/bin/bash
# 轮 B 重跑：目录里同时放「长 16 token 的新签名条目」和「等长的 a29a 条目」，请求 713308。
# 期望：修复后 find 取等长条目（a29a），不重算；守卫关 → R2 借槽并归档（PROMPTSAVE 分段，M33b 数据）
set -u
TDIR=/D/home/wannago/work/tmp-m33
tag=$1; shift
bash /tmp/hpy/m33_test_instance.sh stop 2>&1 | tail -1
mv "$TDIR/cache"/*.cache "$TDIR/hold/" 2>/dev/null
cp "$TDIR/orig/a29abaaaf7bb2084-770051a16c59b3610a716e7cfa777f3d.cache" "$TDIR/cache/"
cp -p "$TDIR/hold/7c1c05c23790afe7-570543f37ac8a5a33643fdc75d9fba9c.cache" "$TDIR/cache/" 2>/dev/null \
    || { echo "hold 里没有 7c1c…5705 文件"; ls -la "$TDIR/hold"; exit 1; }
# 让等长的 a29a 条目后遍历（mtime 更新），专测「同前缀取更短」的规则
touch "$TDIR/cache/a29abaaaf7bb2084-770051a16c59b3610a716e7cfa777f3d.cache"
bash /tmp/hpy/m33_step_round.sh "$tag" "$@" 2>&1
