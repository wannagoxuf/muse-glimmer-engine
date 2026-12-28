#!/bin/bash
# 上线第一步：停测试实例 → 提交源码 → 备份并同步 env.sh → 正式构建（自检）
set -u
P=/D/home/wannago/work/glimmer-prod
SRC=$P/src
TDIR=/D/home/wannago/work/tmp-m33

echo "=== 停测试实例 ==="
bash /tmp/hpy/m33_test_instance.sh stop 2>&1 | tail -2
ss -ltnp 2>/dev/null | command grep -E ':1235[19]\b' || echo "测试端口已无监听"

echo "=== 提交源码 ==="
cd "$SRC"
git status --short
git add tools/server/server-context.cpp tools/server/server-slot-sched.cpp
git commit -q -F /tmp/hpy/commit_msg_m35.txt || { echo "提交失败"; exit 1; }
git log --oneline -3
echo "未提交改动数: $(git status --porcelain | wc -l)"

echo "=== 同步 env.sh ==="
[ -f "$P/env.sh.bak-20261227" ] || cp -p "$P/env.sh" "$P/env.sh.bak-20261227"
cp "$TDIR/env.sh" "$P/env.sh"
diff "$P/env.sh.bak-20261227" "$P/env.sh"
bash -n "$P/env.sh" && echo "env.sh 语法 OK"

echo "=== 正式构建 ==="
bash "$P/build.sh" 2>&1 | command grep -vE "二进制认识 GLIMMER_(A|B|C|I|K|M|P|R|S[T-E]|T)" | tail -30
echo "build exit=${PIPESTATUS[0]}"
