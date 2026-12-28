#!/bin/bash
# ==============================================================================
# Glimmer 两卡（TP2）生产 —— 配置的唯一事实来源
#
# 规则（2026-12-26 主人令：生产的所有东西放一个文件夹，以后都从这儿启动，
#       不要再出现「忘了编译哪一个」「忘了开启哪个功能」）：
#   1. 生产用到的每一条路径、每一个引擎参数、每一个功能开关都写在本文件；
#      ctl.sh 只读这里，自己不带任何默认值。
#   2. 源码会读取、而本文件没有写的 GLIMMER_* 开关 = 走代码默认值 = 遗漏。
#      `bash ctl.sh features` 会把源码里的全部开关与这里逐个对照。
#   3. 改完本文件：`bash ctl.sh restart && bash ctl.sh verify`
#      verify 逐项核对运行中的实例与本文件一致（环境变量、命令行、库的来源、二进制指纹）。
#   4. 这里写「必须导出」的开关用 export；只给启动脚本用的参数不用 export（不进进程环境）。
#
# 各项的来历：M5/M8/M9/M14/M15/M17–M22/M25–M28/M33/M34/M36 见 REQUIREMENTS-TP2.md（任务清单）。
# ==============================================================================

# ---------------------------------------------------------------- 源码与构建
# 生产二进制只能由 build.sh 从这棵源码树构建（软链接 src/）。build.sh 要求：
# 分支等于 SRC_BRANCH 且工作区干净——这样 manifest 里的 commit 能唯一代表生产的二进制。
SRC_BRANCH=tp2-ftl-archive
# 构建配置（与 2026-12-26 上线验证过的构建逐项相同；改任何一项都要重新做功能与性能回归）
CMAKE=/home/wannago/.local/lib/python3.12/site-packages/cmake/data/bin/cmake
CMAKE_GENERATOR="Unix Makefiles"
BUILD_JOBS=8
# 自检必须命中的功能符号：二进制里缺任何一个就不允许部署（防「编译了旧分支/漏了补丁」）
#   格式  库文件名|符号或字符串|q=符号(nm -C) 或 a=字符串(grep -a)
FEATURE_CHECKS=(
  "libggml-cuda.so.1.3.0|ncclAllReduce|u"       # NCCL 已编入（U=未定义引用；缺了会静默回落内部 AllReduce，每批慢 110–150ms）
  "libggml-cuda.so.1.3.0|smallops_attn_mask_build|q"     # M25 B1-rows KQ mask 设备端生成
  "libggml-base.so.1.3.0|ggml_backend_meta_get_narrow_rows|q"  # M28 KV 窄行整块传输
  "libllama-common.so.1.2.0|common_state_hint_hugepage|q"      # M28 state 缓冲大页
  "libllama.so.1.2.0|llama_mask_verify_on|q"                 # M25 逐元素验证模式
  "libllama.so.1.2.0|llm_graph_mask_on_gpu|q"
  "libllama-server-impl.so|archive skipped|a"                 # M27 同源续算跳过归档
  "libllama-server-impl.so|continues slot|a"
)
# 每个 export 的 GLIMMER_* 开关名还必须作为字符串出现在二进制里（ctl.sh/lib.sh 自动检查）

# ---------------------------------------------------------------- 对外身份
GLIMMER_PORT=12347                                   # 12345 路由按此端口做健康探测；停机期间 deepseek 请求自动落到 12348（qwen4）
GLIMMER_ALIAS=deepseek-v4.1-flash-qengine            # 对外模型名（伪装 DeepSeek，路由与客户端都认这个名字）
GLIMMER_TP2_GPU=0,1                                  # 两卡张量并行；GPU2/3 归 qwen4

# ---------------------------------------------------------------- 规模与引擎参数
GLIMMER_CTX=1460000                               # 上下文池（12-28 实测扩容：每 cell ~8.26 KiB/卡（KV f16+杂项），紧侧 GPU1 23.13 GiB 余 0.86 GiB；1520000 实测差 ~400 MiB 起不来）
GLIMMER_NP=4                                         # 并发槽位数
GLIMMER_CTK=q8_0                                     # K 量化（敏感，勿降）
GLIMMER_CTV=q8_0                                     # V 量化
GLIMMER_BATCH=2048                                   # 每批 token（M8：2048 比 1536 +4.3%，并发 +9.8%）
GLIMMER_NMAX=15                                      # 草稿深度（≥15 饱和）
GLIMMER_DRAFT_UB=512                                 # 草稿前向批大小（M14：GPU0 省约 1G）
GLIMMER_IMG_MAX=4096                                 # 视觉 token 上限
GLIMMER_CACHE_RAM=65536                              # 内存里的会话状态缓存上限（MiB）
GLIMMER_SPEC_TYPE=draft-dflash

# ---------------------------------------------------------------- 导出给引擎的环境变量
# ---- 两卡通信 ----
export CUDA_VISIBLE_DEVICES=$GLIMMER_TP2_GPU
export NCCL_CUMEM_ENABLE=0
export GGML_CUDA_ALLREDUCE=nccl                      # 必须 nccl。二进制若没带 NCCL，引擎只打一行提示然后静默回落——verify 会查
export GGML_CUDA_AR_COMPRESS=f16
export DRAFTOPT=48                                    # M31: inject_queued+跳过末段 split 同步（12-26 实测大 ctx decode 182→191 tok/s，sha 一致）
# ---- 投机解码 ----
export SPEC_TREE_N=16                                # 树规模（R1 定案）
export SPEC_TREE_GROW=0.01,0.5,0.8
export LLAMA_ARG_BATCH=$GLIMMER_BATCH
# ---- 调度与缓存复用 ----
export GLIMMER_PREFILL_EXCLUSIVE=1                   # 有 prefill 在跑时压 decode，一轮只起一个 prompt 槽
export GLIMMER_STICKY_SLOTS=1                        # 同前缀优先落原槽
export GLIMMER_TREE_AUTO_SOLO=1                      # M5 只剩一个请求在生成时自动切树状草稿
export GLIMMER_MM_CACHE_REUSE=1                      # M9 多模态前缀复用（图像段 KV 强制重算）
export GLIMMER_SLOT_STICKY=1                         # M9 强制同槽：目标槽被占则等，不换槽不重算
export GLIMMER_KV_RESERVE=32768                      # M18 decode 预留（主人定 32768）
export GLIMMER_KV_BUDGET_TOKENS=1460000             # M18 预算门按真实池容量（与 GLIMMER_CTX 同步）
export GLIMMER_IDLE_KEEP=1                           # M21 空闲槽 KV 按需留池（消每请求开头 5–6.5s 存档）
export GLIMMER_BACKFILL=1                            # M20 回填调度：装不下的出队等待，小请求见缝插针
export GLIMMER_BACKFILL_MAX_WAIT_MS=120000           # M20 防饿死阈值
export GLIMMER_M22_PREWARM=1                         # M22 预热：首请求 4.7s 空转挪到加载阶段
# ---- 12-26 上线（代码默认即开，这里显式写出，不让任何功能处在「脚本里看不见」的状态）----
export GLIMMER_MASK_GPU=1                            # M25 B1-rows KQ mask 设备端生成（20 万 token 冷跑 +12%）；回滚设 0
export GLIMMER_ARCHIVE_SAME_SRC_SKIP=1               # M27 同源续算跳过归档（首字 8s 的修复）
export GLIMMER_ARCHIVE_ON_REUSE=1                    # 借用槽位前先归档残留（防跨会话借用后全量重算——必须保留）
export GLIMMER_ARCHIVE_SKIP_TAIL=64                  # M27 判定同源的容差（token）
export GLIMMER_META_NARROW_ROWS=1                    # M28 KV 窄行整块传输（归档 3.3s→0.32s）
export GLIMMER_STATE_HUGEPAGE=1                      # M28 归档/checkpoint 缓冲申请大页（checkpoint 127→45ms）
export GLIMMER_STATE_POOL_MIB=10240                     # M33b state 缓冲池：归档/checkpoint 缓冲页驻留复用（MiB，默认 10240=10 GiB；0=回退每次新 mmap 缺页行为，12-28 归档慢修复）
export GLIMMER_RESTORE_EVICT=1                       # 恢复放不下时逐槽驱逐空闲槽
export GLIMMER_RESTORE_HOT_GUARD_MS=45000               # M38 热会话守卫：有任务在跑时恢复驱逐链不踢 45s 内活跃过的槽（defer 等待制接住，释放后重试；0=回退旧行为，12-28 互挤修复）
export GLIMMER_IDLE_HOT_MS=300000                    # 最近 5 分钟用过的会话视为热会话，驱逐时最后才动
# ---- 12-27 上线（M33/M34，代码默认即开，这里显式写出）----
export GLIMMER_STICKY_GUARD=1                        # M33 短请求守卫：只沾了开头几十个 token 的请求不借带大残留的槽，去残留最小的空闲槽；回滚设 0
export GLIMMER_DISK_COMPAT_EXTRA=71d9a9736b3c521c,a29abaaaf7bb2084,4ce424063cb0bef5,f40d029f826b65ad   # M34 仍可读的历史签名（12-26 的四代，文件格式与现行一致，共 105.6 GiB）；只影响读取，新文件一律用当前签名
# ---- 明确关闭 ----
export GLIMMER_COLD_EXCLUSIVE=0                      # M17 冷大独占：12-25 主人令永久 0（另有任务兜底）
export GLIMMER_COLD_NEW_TOKENS=100000                # 仅 COLD_EXCLUSIVE=1 时生效：新算 token ≥ 此值才算冷大
export GLIMMER_COLD_HIT_RATIO=0.10                   # 仅 COLD_EXCLUSIVE=1 时生效：命中率 < 此值才算冷大
export GLIMMER_ATTN_W8=0                             # M8 实测无收益，不开
export GLIMMER_MASK_PARALLEL=0                       # B0 并行填 mask：已被 MASK_GPU 取代，不开
# ---- 故意不设（不设即代码默认 = 开）----
#   SMALLOPS_TOPK        top-k 采样融合 kernel，不设=开
# ---- 诊断探针，生产一律不开（会拖慢）----
#   GLIMMER_BATCH_PROBE / GLIMMER_CKPT_PROBE / GLIMMER_COPYSTAT / GLIMMER_HOSTBUF_PROBE
#   GLIMMER_MASK_PROF / GLIMMER_MASK_VERIFY / GGML_TP2_AR_LOG / GGML_TP2_DBG_TREE
#   LLAMA_TRACE / LLAMA_GRAPH_*_DEBUG / LLAMA_KV_CACHE_DEBUG / *_PROBE / *_DEBUG / *_TRACE
