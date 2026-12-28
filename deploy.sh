#!/bin/bash
# ==============================================================================
# 把构建产物部署为生产 bin/ —— 过自检才准上；旧版自动归档到 releases/ 可回滚
#
#   bash deploy.sh            部署 build/bin（build.sh 的产物）
#   bash deploy.sh <目录>     部署指定目录（例如回滚：releases/bin-<时间戳>）
#
# 安全约束：
#   - 生产在跑（或端口被别的进程占着）时拒绝部署，先 bash ctl.sh stop
#   - 候选产物必须先过 check_binary（NCCL、功能符号、开关名单、库搜索路径）
#   - 部署后写 manifest.txt（来源 commit + 逐文件 md5），ctl.sh verify 拿它核对
# ==============================================================================
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

FROM=${1:-$PROD_ROOT/build/bin}
BIN_DIR=$PROD_ROOT/bin

say "=== 部署 → $BIN_DIR（来源 $FROM）==="
[ -d "$FROM" ] || die "来源目录不存在：$FROM"

# ---- 生产必须停着 ----
pid=$(find_pid || true)
if [ -n "$pid" ]; then
    die "生产正在运行（pid=$pid），先 bash ctl.sh stop 再部署"
fi
fp=$(find_foreign_pid | head -n1)
if [ -n "$fp" ]; then
    die "端口 $GLIMMER_PORT 被别的进程占用（pid=$fp，$(readlink -f "/proc/$fp/exe" 2>/dev/null)），先处理它"
fi

# ---- 候选产物自检 ----
say "自检候选产物"
check_binary "$FROM" || die "候选产物未通过自检，拒绝部署"

# ---- 旧版归档 ----
ts=$(date +%Y%m%d-%H%M%S)
if [ -d "$BIN_DIR" ] && [ -n "$(ls -A "$BIN_DIR" 2>/dev/null)" ]; then
    mkdir -p "$PROD_ROOT/releases"
    mv "$BIN_DIR" "$PROD_ROOT/releases/bin-$ts"
    say "旧版归档 → releases/bin-$ts（保留最近 5 份）"
    ls -1dt "$PROD_ROOT/releases"/bin-* 2>/dev/null | tail -n +6 | xargs -r rm -rf
fi

# ---- 安装 ----
mkdir -p "$BIN_DIR"
cp -a "$FROM"/. "$BIN_DIR/"

# ---- manifest ----
commit=$(git -C "$SRC" rev-parse HEAD 2>/dev/null || echo unknown)
branch=$(git -C "$SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
{
    echo "[branch] $branch"
    echo "[commit] $commit"
    echo "[built-from] $FROM"
    echo "[deployed-at] $(date '+%F %T')"
    echo "[host] $(hostname)"
    echo "[md5]"
    manifest_md5 "$BIN_DIR"
} > "$BIN_DIR/manifest.txt"

# ---- 部署后再核验一遍 ----
say "自检部署结果"
check_binary "$BIN_DIR" || die "部署后的 bin/ 未通过自检"
check_manifest "$BIN_DIR/manifest.txt" "$BIN_DIR" || die "部署后的指纹核对失败"

say ""
say "部署完成：commit ${commit:0:10}（$branch）"
say "启动：bash ctl.sh start   核验：bash ctl.sh verify"
