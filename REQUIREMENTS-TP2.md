# Glimmer 两卡工程（llama.cpp TP2）任务清单

> 维护规则（按 requirements-doc-discipline）：需求/任务当次入档；完成打勾；只增不改旧语义，冲突向主人说明。
> 根目录：`E:\AI\work\论文\读论文\work\muse-glimmer-dl\`（服务器副本 `/D/home/wannago/work/glimmer-prod/`，旧构建树 `glimmer-turbo-tp2/` 下另有一份同步拷贝）
> 更新：2026-12-27 下午（**M33 短请求守卫 + M34 盘缓存签名根治与全部历史缓存复活上线**：commit `f63d6f4fa` + `1fee34668`，13:13，停机 31 分钟，核验 9 项全过，盘缓存 `32 prompts / 0 other files / 124 GiB`；**上线前测试撞出并修复 M35**（盘查找在公共前缀相同时取更短条目：修复前同样的目录 301s 全量重算 → 修复后 4.5s）；M33b 归档慢已定位到 get-tgt 段（D2H 665 MB/s，待修）；M16「≈全命中」显示完成；记录 Glimmer 是交错滑动注意力模型（窗口 2048）对缓存恢复的约束）
> 上次更新：2026-12-27 上午（挂账盘点：9 处陈旧状态对齐 + no-recompute 验收补录 + **生产日志复核新增 M33（短请求误借大残留槽 + 借用归档疑似回归）/ M34（盘缓存签名换代作废 105.6 GiB + 恢复先读盘后驱逐）**；同日早些：**M32 独立 FP8 attention kernel 实测：正确性闭环、精度分解实测=理论、FP16 累加无精度代价实锤、独立 kernel 速度无收益（ncu：Tensor 29%/占用率 25%）、建议不接入生产待主人拍板**；此前同日：M31 第六轮：主人三连质询后的硬件级取证——逐批曲线对齐、FA kernel SASS/ncu 计数器、本卡 Tensor Core 峰值实测、每批每卡完整账本；**更正第五轮与第五节的「attention 已满算力/引擎侧无空间」结论**；新增 M32 attention INT8/FP8 立项建议）
> 上次更新：2026-12-26（新增 M19b prefill GPU 空洞本质修复、12-26 归档/首字延迟修复记录；更正 M19 的「已完成」与 M25 的实施结论；M17 永久关闭）
> 上次更新：2026-12-24（补齐 M9–M16 的完成状态，新增 M17/M18；12-24 主人定范围：**M17 + M18 + M18b + M20 + M19 五项全部做好测完，一次上优化版**，原话「生产可以一直停着 等你全部搞好了再把你优化过的上生产」「含。包括后面说的gpu空洞的问题」）

## 一、进行中
> **12-27 盘点：本节已无进行中任务。** M17/M18/M18b 均于 12-24 上线；M18 的真机补测已过（M20/M21 据此开工并于 12-24 上线）；M17 功能自 12-25 起按主人令永久关闭（`GLIMMER_COLD_EXCLUSIVE=0`，规格保留供其它引擎参考）。M18b 的「待核实数字」按 M28 实测推算：20 万 token=1392 MiB → 约 7.3 KB/token，`--cache-ram 65536` 约合 900 万 token（≈7 个满长会话）；装不下走 LRU 淘汰最老（推算，未单独实测）。

- [x] **M17 冷大请求独占调度**（12-24 主人令「引擎优化」第 1 条；分支 `tp2-sched`，从 `tp2-upstream` 切；**12-24 已上线**）
  - 原话：「如果当前请求的prefill的缓存命中是0%，且上下文大于了100k，那就要等当前的prefill和decode都完成了，再服务它，它之后的请求排队。让这个大请求的prefill独占gpu，不然大家都慢。阵痛比长痛好。毕竟0%的大请求是不常有的。如果缓存命中不是0%，就可以按照引擎原来的逻辑正常调度，通常很快就可以prefill结束，进入多流并行decode」
  - 规则：冷大请求到达 → 等在跑的请求（prefill + decode）全部结束 → 冷大请求独占启动 → 它之后到达的请求排队 → 冷大请求 prefill 完成、进入生成后恢复原调度（多流并行 decode）
  - 口径（主管定，已向主人说明）：**需要新算的 token ≥ `GLIMMER_COLD_NEW_TOKENS`（默认 100000）且命中率 < `GLIMMER_COLD_HIT_RATIO`（默认 0.10）即冷大**。严格「命中 0%」会被「只命中 BOS 1 个 token」绕过，<10% 表示「基本没命中」
  - env `GLIMMER_COLD_EXCLUSIVE` 二进制默认关（同 M9 模式），验收后由生产脚本显式开；关闭时行为与改前逐位一致
  - 边界：等待中被取消不死锁、启动失败能退出独占态、多个冷大串行、与 `GLIMMER_SLOT_STICKY` / `GLIMMER_TREE_AUTO_SOLO` / `GLIMMER_PREFILL_EXCLUSIVE` 共存
  - 状态：代码完成；第一轮真机测试有证据的=冷大等待→排空→独占启动、全闲直接独占；第二轮补测中（独占期间第三请求排队/放行、等待中取消自愈等）
  - **12-24 主人抓出 M18 缺陷（原话「应该是有3个在跑，第4个被拦着才是合理的啊」）**：4×317K 并发时实测只有 1 个在跑、后 3 个全被拦。根因=同轮启动的 slot 尚未过门就被互相计入预算。正确行为=按顺序判定，3 个在跑（674226 / 1011139 ≤ 池）、第 4 个被拦（1348452）。修法=slot 加已准入标记，只把已过门的 slot 计入预算；该标记同时作为 M20 出队门的基础。上线前必须修掉并重测
  - **12-25 主人令：永久关闭（以后都设 0）**——原话「COLD_EXCLUSIVE设0，改一下需求，有另外一个任务兜底了，这个就以后都设零」。生产脚本默认值已改 0（`launch_glimmer_deepseek_prod_tp2.sh`，含注释标注）；功能代码保留，env 显式传 1 可随时恢复。R6 需求本身保留（`LONG-CONTEXT-CACHE-REQUIREMENTS.md`，供其他引擎参考）

- [x] **M18 KV pool 按请求大小布局 + decode 预留**（12-24 主人令「引擎优化」第 2 条；同上分支；**12-24 已上线**）
  - 原话：「kv pool的使用优化。要根据请求的大小，分布式的安排slot在kv pool里面的位置，不能都从0开始占用，那样就没法并行了。比如slot0的请求100k大小，分配kv 的0~200k预留decode的空间100k，第二个请求是200k的，分配slot1的时候就从kv的200k~500k。依此类推。decode可以预留128k，最大生成长度。总之，slot在kv的分配不能重叠了，保证不同slot的请求能真正并发起来。这一点你可以参考qengine的源码，他做得很好。」
  - 要求：各 slot 在 KV pool 的区间**不重叠**、**按请求大小分布**、**预留 decode 空间（128K）**；保证不同 slot 的请求真正并发；参考 qengine 源码
  - 生产现状：`--kv-unified -np 4 -c 1258291`（4 槽共享 1.2M 池；各槽 cell 是否已不重叠、是否留 decode 余量，待代码核实后定方案）
  - env `GLIMMER_KV_RESERVE` 二进制默认关（开启建议 131072）；池不够时降级预留，绝不因预留让本来能放的请求失败
  - **12-24 主人定：预留按 32768，不测 128K**（原话「直接按32k做，不用测128k了」）。依据：取舍表里 128K 下 4×200K 无法并发（1324K > 1258K）、900K 会话与任何并发都要等；32K 下两者都可并发（931K / 1285K 仅 900K+300K 要等）
  - 状态：代码完成（分支 `tp2-sched`，两处死锁缺陷已修）；12-24 主人令「生产可以停了，你拿去做测试」→ 真机验证中
- [x] **M18b 池满兜底清残留必须先存档**（12-24 主人令，并入 M18 同一分支；**12-24 已上线**）
  - 原话：「池满时，引擎先清一个空闲槽位的残留（这次是直接丢、不存档，有警告日志）。为什么不存到ram呢？所谓的残留也是之前的请求kv吧？如果后续这个请求再来呢？要全量重算吗？这违背了尽可能避免全量重算的目标。」
  - 现状：正常路径 `cache_idle_slots` 是「先存档再清」；只有池满兜底 `try_clear_idle_slots`（server-context.cpp:2229）直接丢（上游 TODO 自己写着 "move slot to level 2 cache instead of removing?"）
  - 改法：清之前先 `prompt_save`，存档失败打 WRN 后走原兜底
  - 待核实数字：该模型 state 每 token 字节数、`--cache-ram 65536` 能装几个长会话、装不下时的行为（决定「存了是否白存」）

## 二、待完成（按优先级）

- [x] **M20 按 KV 余量的回填调度 + 防饿死**（12-24 主人定「含」：与其它项一起做完再上线；**12-24 已上线**；I 岗在 M17/M18 补测全过后开工；评估报告 `GLIMMER-TP2-BACKFILL-EVAL.md`。规格要点：预算判定前移到出队时、装不下不占槽、等待超 `GLIMMER_BACKFILL_MAX_WAIT_MS`（默认 120000）升级阻塞队头、统一三道准入门；**冷大因「装不下」被挡时不设 M17 的 pending，按普通大请求走回填+aging**——主管修正）
  - 原话：「还有对请求的调度上，能否对请求大小进行排序或者优先级？如果当前正在服务1个或者多个请求，让在当前kv余量下能装得下的排队请求先进，装不下的大请求多等等，但也不能无限等下去。总之目的是让kv利用率高，减少反复在cpu之间搬移的次数。」
  - 现状问题（评估钉死）：**队头阻塞**——预算检查发生在任务已占上槽位之后，放不下的大请求占着槽位等，后面装得下的小请求没槽位可用。且不只 M18 有：旧 KV 预算门（`GLIMMER_KV_BUDGET_TOKENS`，默认按 `slots[0].n_ctx`=1048576）在生产 `GLIMMER_PREFILL_EXCLUSIVE=1` 下本来就生效，4×300K 就会把第 4 个拦住
  - 方案：预算判定前移到出队时（装不下就留在队列、不占槽）→ 小请求回填；等待超阈值（建议默认 120s，可配）升级为阻塞队头 → 防饿死；统一三处准入门（旧门、M18 门、池满兜底）；与 M17 的 pending 标志取或共存
  - 主管对评估的修正：M20 阶段公式**不计空闲槽残留**（现状每次启动新任务会先把它们存档清空），计残留与主动驱逐属于 M21
  - 不做纯短任务优先：会饿死长会话、打乱同前缀同槽语义
  - 工作量（评估估）：约 100–150 行，集中在 `process_single_task` 与 `update_slots`；前置 M17/M18 验完
- [x] **M21 空闲槽缓存按需留池 + 最久未用驱逐（先存档）**（12-24 主人第 3 条后半「减少反复在 cpu 之间搬移的次数」的落地；**必做**——实测依据：每次 launch 时 `cache_idle_slots` 把 idle 槽完整 state 存档到内存，单次 5–6.5 秒（D2H 2362MiB），同步发生在 launch 路径上 = **每请求几秒 GPU 空转，很可能就是主人观测到的「周期性 0%」**；**12-24 已上线**）
  - 现状：每启动一个新请求，引擎把**所有**空闲槽位的 KV 存档搬到内存并清空，哪怕池里不缺地方；下一轮同前缀请求再搬回来
  - 方案：`GLIMMER_IDLE_KEEP=1` 时不再无条件存档+清 idle 槽；准入公式计入 idle 残留；只在 KV 预算不够时按最久未用顺序**先存档再清**（显式 `[kv-evict]` 日志，R5）；保护名单（排队任务的 sticky 目标槽、即将启动任务命中的槽、刚完成的热会话 `GLIMMER_IDLE_HOT_MS`）；lone 出口防死锁
  - 验收：**每请求开头的拷贝侧搬移从 5–6.5 秒降到 <1 秒**；下一轮同前缀零拷贝命中；池紧张时驱逐先存档；M17/M18/M20 回归不受影响；env=0 与改前逐位一致；贪心输出一致
  - 依赖 M20 的准入公式（M20 已于 12-24 上线）

- [ ] **M24 async-TP：跨 ubatch 流水线（12-24 挂账；**评估结论 12-25：有条件可行，值得立项**）**
  - 评估报告 `GLIMMER-TP2-ASYNC-TP-EVAL.md`（服务器+本地，208 行）。**上游是空白**——无实现、无在途 PR（#22129 延迟 AR 仅 MoE 适用、#34619 one-shot 仅 NVLink），没有现成代码可抄
  - **关键结构结论**：**单个 graph（单 ubatch）内不存在重叠窗口**——每层 2 次 all-reduce 与下一层严格层间依赖（attn 输出必须 all-reduce 后才能进下一层）；唯一可行的窗口是 **跨 ubatch 流水线**（ubatch n+1 的整图可与 ubatch n 的 104 次 AR 并发；ubatch 间唯一真依赖是 KV cache 写入，发生在 AR 之前）
  - **方案 A（推荐）：跨 ubatch 流水线**——AR 从 compute stream 挪到专用 comm stream（event 等 KV 写完成）+ AR 张量双缓冲 + ubatch n+1 的 attention 前插 event wait。改动 meta backend 执行循环 + llama-context 提交策略，**约 300-550 行，开发 3-5 人日 + 验证 2-3 人日**
  - **方案 B（保守第一步）：只重叠"尾-头"窗口**（ubatch n 最后一层 ffn AR 与 ubatch n+1 的 embedding+首层 QKV 重叠）——80-120 行、1-2 人日，收益仅理论上限的 ~5-10%，**适合作方案 A 的第一步/对照组**
  - 方案 C（对照，非重叠）：降通信量（每层 AR 次数/数据量）
  - **数值一致性风险低**：归约顺序不变，贪心输出应逐位一致；**主要风险是缓冲竞态与 KV 写读排序**（竞态类 bug 难调试）
  - **预期收益**：理论藏掉 119ms/批 → 442ms/批（+21~27%）；按 50-80% 兑现估 **+10~17%（3648 → ~4000-4270 tok/s）**
  - **开工前置（零成本）**：先跑 §6 两个 nsys/AR_LOG 实验确认上限，再按「方案 B 尾-头重叠（1-2 人日）→ 方案 A 全量跨 ubatch 流水线（3-5 人日）」递进；**decode 路径保持不动以隔离回归风险**
  - 验证要求（照抄既有纪律）：贪心输出逐字一致、两卡回归全过、ms/步与 tok/s 对照、spec 接受率不回归、nsys 复测通信占比
- [x] **M25 消除每批 14.8% 真空闲（已上线：B1-rows `93f58966f` + B2 `e1ba94160e`；原记录 12-24 挂账；**评估结论 12-25：方案 B1 可行且有现成范式，但收益低于 async-TP**）**
  - 评估报告 `GLIMMER-TP2-MASK-GPU-EVAL.md`（服务器+本地，167 行）
  - **方案 B1（两卡各自设备端生成 mask）：可行，有现成范式**——fork 已有 `GGML_OP_TREE_MASK`（llama-graph.cpp:123-128 + smallops.cu:456-476）：「CPU 只上传小表（I32 pos/ancestry），mask 由 CUDA kernel 在设备端生成」的模式已在 tree 路径跑通。B1 = 把该模式扩展到 prefill 主路径。**约 300-400 行、5 个文件**（新 ggml op + CUDA kernel 移植 ~15 个谓词分支 + llama-graph 图构建 + llama-kv-cache 上传小表 + meta backend split case——**meta switch 的 default 是 GGML_ABORT，新 op 不加 case 会直接崩，必改项**）
  - **必须纠正的预期**：B1 **不省显存**（mask 819MB/卡@200K 仍要给 FA 消费）——只消 CPU 填充（24-53ms/批，∝n_kv）与 H2D 广播（819MB/批/卡）。省显存只有方案 C。
  - **收益（诚实口径）**：200K 端到端 **+3.5-7.6%**（上限受 14.8% 真空闲约束，与 PREFILL-GAP v6 的 ≤17% 一致）；1M 时放大到 ~10-20%
  - **方案 C（FA kernel 现算，不建显式 mask）**：技术可行但改动面大——需改 FA 三族 kernel（tile/mma_f16/vec）+ 图构建 + device 侧 cell 索引表，**1000+ 行、周级、高风险**（FA 是性能核心，44.1% kernel 占比）；是唯一省显存的方案（200K 819MB/卡，1M ~4GB/卡）。**中长期，不推荐现在做**
  - **推荐顺序**：B1 实测收益 ~4-7%（200K）低于 async-TP（+21% 上限）——**若以吞吐为唯一目标，B1 排在 async-TP 之后**；若目标是「消 GPU 空洞 + 为 1M 上下文铺路」，B1 值得做
  - 首期只覆盖 n_stream==1 && !alibi && !use_rows（生产单请求 prefill 形态），其余走原路径，env/cparams 开关与 B0 一致；验证靠 B0 的 sha256 对拍方法论（谓词逐行对照 llama-kv-cache.cpp:1989-2007）
  - **12-26 实施结论（见 M19b）**：上面「首期只覆盖 !use_rows」正是致命处——生产走的就是 rows 路径，这版 B1 从未生效；「B0 的 sha256 对拍」两侧都是 CPU 路径，验证无效。已按 rows 路径重写为 M25 B1-rows 并上线，验证改为设备端 mask 逐元素比对。实测收益也高于此处的估计（20 万 token +11.9%，而非 +3.5–7.6%）
- [ ] **M26 all-reduce 通信直接用 half 免格式转换（12-24 挂账；**诊断结论 12-25：收益不归零但降级并入 M24**）**
  - 诊断报告 `GLIMMER-TP2-M26-DIAG.md`（服务器+本地）：convert 来源钉死为 NCCL 压缩分支的两端格式对齐 kernel（F32→F16 压缩 + F16→F32 解压，ggml-cuda.cu L1809+，每次大 AR 恰好 2 个）；**3714 次有水分——真 convert 仅 2530 次（2×1265 对称），其余 1184 次是 rms_norm 的 `convert_dst` 模板参数被 LIKE '%convert%' 误匹配，不能省**
  - 收益修正：全免上限 +3.8~4.6%（被记录口径），半免约 +2%；数值风险比担心的小（wire 已是 half，改的只是容器格式）——但**工程面被低估：中大型活**（子图边界张量全链 F16 化：图构建+类型传播+kernel 适配），非「小活」
  - **降级并入 M24 async-TP**：通信藏进计算重叠后，convert+通信整段一起被藏住，M26 收益自动被覆盖；单独做性价比低。M24 落地后 nsys 复测 convert 仍显著（>2%）再启动 M26 全链 F16 或融合路线
- [ ] **M22 首请求 4.7 秒空转（12-24 挂起 → **12-25 归因已钉死，可做**）**
  - 诊断报告 `GLIMMER-TP2-M22-DIAG.md`（服务器+本地，120 行）
  - **来源钉死**：4916 MiB = **`attn_inp_kq_mask` 注意力掩码张量**——预留图阶段以 `n_kv = kv_swa->get_size()`（= n_ctx_seq = 1258496，全上下文最坏情况）× n_tokens 2048 × f16 构建（`dsv4_build_raw_kq_mask`，llama-graph.cpp:1071），经 CPU backend 的 CUDA_Host buft 走 `cudaMallocHost`。1258496×2048×2B 逐字节吻合；CUDA_Host compute buffer 5235.46 MiB = 319.46+4916.00 精确等于两块之和
  - **重复分配确认（根因不是两个 buffer，是同一块被整体 free 后重钉）**：DFlash speculative init 调 `set_embeddings_layer_inp` **无条件置 `sched_need_reserve=true`**（llama-context.cpp:1844，注释明说"without this reserve, the draft acceptance drops to zero"）→ 首请求 `decode()` 入口 `sched_reserve()` 重跑预留图 → 节点数变化（2797→2812）→ galloc 判定 chunk 增长（**仅 +0.02 MiB**）→ 整块 `cudaFreeHost`（806.7ms）+ `cudaMallocHost`（2336ms）。即使只大 0.02 MiB 也整块重钉 5 GB
  - **修复首选「预热」**：speculative 初始化完成后（模型加载尾部、开始监听前）主动跑一次 `sched_reserve()`，把 free+realloc 挪出首请求路径——**首请求空转 -4.7s 中的 ~3.3-4.7s 全消**。风险低（reserve 幂等，只挪时间不改语义）。free list（救不了增长重钉）与减宽度（破坏图复用）方案已否决

- [x] **M19 prefill 阶段 GPU 利用率周期性空洞**（12-24 主人令；**分析+主因修复已完成**：主因=每请求 idle 槽存档 5–6.5s → M21 已上线治掉；逐轮形态实测每轮 0.78–1.20s、1 秒粒度稳态无持续 0% 秒；剩余每轮 60–112ms 检查点凹陷（跟进项已列）与首请求一次性 3.66s（M22 挂起）；理论极限与 prefill 剩余空间见本清单「五」节）
  - 主人原话：「我观测到引擎在prefill阶段gpu利用率有周期性的空洞，一会儿100%，一会儿0%，这可能是prefill慢的根本原因。既然专家全部在显存了，为什么还会出现0%的情况？在等待什么？你去引擎源码里好好挖一挖。」
  - 完整结论链见 `GLIMMER-TP2-PREFILL-GAP.md`（v6）与 `GLIMMER-TP2-THEORETICAL-LIMIT.md`
- [x] **M19b prefill GPU 空洞的本质修复：KQ mask 设备端生成（rows 路径）**（12-26 主人令；原话「在 prefill 过程中还是会有周期性的 GPU 空洞 大概一两秒就会空洞一秒左右 虽然之前查过 好像也说解决了 但是一样还存在 说明没有找到本质性的问题」「这两个问题你最好自己亲自去做」；主管亲自做，**12-26 已上线**）
  - **对上一条的更正**：12-24「主因=idle 槽存档、M21 治掉」不完整。受控实测（单请求、带 NCCL、`GLIMMER_BATCH_PROBE` 逐批分解）每批 = prep + **inputs（CPU 生成 KQ mask，GPU 空闲）** + **submit（把 mask 上传到两张卡）** + gpu_wait + inj；CPU 侧与上下文成正比：填输入 12+166 ms/百万 token、提交 37+195 ms/百万 token → 90 万上下文每批 GPU 干等约 350 ms（≈批周期的 22%），即监控上一两秒一次的深谷。decode 同病：20 万上下文每步 12 ms 里 GPU 只忙 3 ms（decode 两卡 util 仅 40% 的来源）
  - 根因：`-fa on --kv-unified` ⇒ `fused_kv_rows=1`、`get_n_kv_rows()≥256`，mask 走 **rows 分支**：张量 `[n_kv_rows, n_tokens/n_slices, 1, n_slices]` 由 CPU 逐格生成（`llama_kv_cache::set_input_attn_mask` → `set_input_attn_mask_impl`）再上传（两卡各一份）。**M25 B1 此前从未生效**：只实现在 `n_kv_rows==0` 分支（本模型不可达）；此前的「逐字节一致」验证两侧都是 CPU 路径
  - 修复：**M25 B1-rows**（commit `93f58966f`，`GLIMMER_MASK_GPU=1`，生产启动脚本默认开，设 0 回滚无需换二进制）——CPU 只填 rows（attention 本来就需要）+ 几 MB 小表（cell 位置 / 每序列最小位置 / 每 token 位置与序列）+ 每序列占用位图，kernel 在两卡各自生成完整 mask（谓词逐字移植 CPU 版：padding / 空 cell / 异序列 / causal / M-RoPE 2D 平局 / 三种 SWA 窗口）。门控抽成函数，图构建与复用判定共用（设备端生成与主机填充是不同的图：草稿树批不能复用 prefill 批的图，flags 随批次变化时重建图）
  - 验证：逐元素比对模式 `GLIMMER_MASK_VERIFY=1`（CPU 照常算参考，一批算完把设备端 mask 拷回比对；须把 mask 节点标记为 output，否则其显存块被后续节点复用、读回是垃圾）覆盖 base cache（causal）/ 滑窗 cache（非 causal）/ 位图路径（单 slice 多序列）/ 多切片（n_slices=2）/ 并发 decode / 续算 / 恢复 / 带图像请求，**累计 256+ 节点零不一致**；**输出 sha 与 CPU 路径逐字相同**（P200 冷跑 `207fda08d8eb528e`、P40 `fa6b8da029a6736c`、y.txt `0354e46c874ff6d0`）
  - 效果（同一二进制、同一 20 万 token 提示词，只差开关）：每批 CPU 填输入 **37 → 0.4 ms**、提交 **62 → 14 ms**、批周期 **648 → 561 ms**（100–200K 区间）；GPU 空闲估计 41.6 → 5.0 ms。冷跑 **3528 → 3948 tok/s（+11.9%）**；4 万 token 4614 → 4856（+5.2%）；上下文越长收益越大（按斜率外推 90 万约 +22%）
  - 实测事实（更正认知）：本模型 server 路径下 `ubatch->n_pos` 恒为 1（文本与图像请求皆是），`is_pos_2d()` 恒 false → mask 里的 M-RoPE 平局判定在 CPU/GPU 两条路径都不可达；此前「门控 `!is_pos_2d()` 排除了本模型」的说法不准确，B1 不可达的原因只是 rows 路径
  - **✅ 12-26 已由 M25 B2（decode 树批 GPU mask，commit `e1ba94160e`）完成；原记录——未完成（下一步）**：草稿树验证批（decode）仍走 CPU mask（CPU 路径还要隐藏树中非祖先条目）——decode 是 CPU 瓶颈，把树的祖先判定也搬到设备端 + 压每步其余 CPU 开销（rows 填充、提交），预期 decode 提速明显
- [x] **M27 全命中仍等 8 秒才出首字（12-25 主人报，12-26 修复上线）**
  - 原话：「为什么每次新的请求即使缓存命中接近百分之百，也要等 8 秒才收到第一个思考字呢？这 8 秒钟拿去干嘛去了？」
  - 根因：12-25 22:55 被换上的二进制（m22@4f3bddfd4）在 zero-copy 命中后、launch 前同步归档槽内全部残留（37 万残留 ≈ 6 s）；同会话下一轮是严格前缀扩展、截断不丢东西，这次归档是纯浪费
  - 主人裁决：「防跨会话借用后全量重算，这个必须保留，目标是任何情况下都不能全量重算……把时间尽量减到最小」→ 不 revert，改为同源跳过 + 提速
  - 修复：**C 同源跳过**（commit `7c611f32b`；`same_source = lcp + GLIMMER_ARCHIVE_SKIP_TAIL(默认 64) >= n_residue` 时跳过归档，日志 `continues slot in place ... archive skipped`）→ 命中→开工 2.85 ms，TTFT 1.5 s
  - 同时查出该二进制**丢 NCCL**（CMake 找不到 NCCL 只给 warning、静默回落内部 AllReduce，每批慢 110–150 ms）→ 重配 `-DNCCL_ROOT=/D/home/wannago/work/nccl-local`；验法 `nm -D libggml-cuda.so.1.3.0 | grep -c ncclAllReduce`>0。教训：二进制溯源三步核验（md5 + 启动时间 + commit 指纹）
- [x] **M28 借用时归档 / 恢复 / checkpoint 提速（12-26，主人令「把时间尽量减到最小」）**
  - 两个病根：① TP2 meta backend 对按列切分的 KV 张量（`ne=[256,…]` Q8_0，每 token 一行、每卡每行 136 B）在通用 chunk 分支逐卡 2D 拷贝=每行一个 PCIe 小突发 ≈0.5 GB/s；② 缓存条目 / checkpoint 的 state 缓冲是不初始化分配器，首写全是 4 KiB 页缺页 0.88 GB/s
  - 修复：**窄行整块传输**（commit `f1a32d2ae`：每卡行块一次连续 1D 传输 + 主机多线程拼行，`GLIMMER_META_NARROW_ROWS=0` 回退）+ **state 缓冲申请大页**（commit `1cac9a43b`：`common_state_hint_hugepage()`，`MADV_HUGEPAGE`，`GLIMMER_STATE_HUGEPAGE=0` 关；主机 THP 为 madvise 模式须显式提示，`madvise` 只收页对齐地址——malloc 指针偏 16 字节，未对齐会静默失效）
  - 效果（20 万 token 会话，1392 MiB）：借用时归档（选中→开工）**3.30 s → 0.32 s**、恢复 0.30 s、context checkpoint 的 target 步 **127 → 45–55 ms**；续算 / 借用 / 恢复的输出与修复前逐字一致，零全量重算。生产实况（修复后）：65.7 万 token 会话 2.7 s、42.4 万 token 会话 7 s（均为缓存命中）
  - 挂账：checkpoint target 步剩余 ~45 ms 的来源、每请求固定 2 次 checkpoint、tokenize/解析 ~1 s（TTFT 1.5 s 的其余部分）
- [x] **M29 生产统一入口：glimmer-prod（12-26 主人令，当日完成并切换）**
  - 原话：「先把这个生产的所有东西放到一个文件夹里面去，以后生产的东西都从这儿启动，不要再出现又忘了编译哪一个，又忘了开启哪个功能了」
  - 背景：当日摸底发现旧栈三处隐患——①生产二进制 RUNPATH 外指实验构建目录（`glimmer-turbo-tp2-m22/…/build-ftl/bin`，靠启动脚本 LD_LIBRARY_PATH 兜着，直接运行会加载错库）；②7 个功能开关走代码默认值、脚本里看不见；③旧启动脚本停同端口用 `kill -9`、日志每次截断、bin 目录混着 38 个历史后缀 so
  - 落地：`/D/home/wannago/work/glimmer-prod/` 唯一入口，六件套 `env.sh`（配置唯一事实来源：24 个 GLIMMER 开关全显式）/`lib.sh`（共用自检判据）/`build.sh`（固定配置+NCCL 找不到拒配+构建后自检）/`deploy.sh`（自检→releases/ 归档→指纹 manifest）/`ctl.sh`（start/stop/restart/status/verify/features/plan/logs）/`README.md`；src/models/nccl/cache 软链接纳入
  - 防呆闭环：NCCL 漏编→构建期拦；功能符号/旧分支→FEATURE_CHECKS 8 项+每个开关名必须在二进制里；库搜索路径外指→自检只放行 `$ORIGIN`/本文件夹/系统 CUDA（`CMAKE_BUILD_RPATH_USE_ORIGIN` + 双入口 RPATH）；开关忘设→`ctl.sh features` 源码 getenv 全量双向对照；运行漂移→`ctl.sh verify`（环境/命令行/库/指纹/NCCL/健康逐项核）；部署偷换→manifest.md5
  - 切换实录：等价性证明（参数逐项一致；环境只多 12 个显式开关、值全等代码默认）→查负载等全空→旧 ctl 优雅停（落盘）→deploy 23 文件→新 ctl start（READY 12s）→verify 9 项全过→P40 sha `fa6b8da029a6736c` 与旧栈一致、4878 tok/s。停机窗口约 6 分钟
  - 收口：旧 `~/work/models/{glimmer_prod_ctl,launch_glimmer_deepseek_prod_tp2}.sh` 改转发（原版 `*.retired-20261226`）；旧日志路径软链接到 `glimmer-prod/logs/glimmer-server.log`（监控页 8093 不断，日志改追加不截断）；旧 `build/bin` 改名 `bin.retired-20261226`；回滚点 `releases/bin-20261226-legacy`（含 ROLLBACK.md：旧产物 RUNPATH 外指会被自检拦，紧急回滚走手动步骤，勿删 build-ftl 构建目录）
  - 教训：自检器自身也要反向验证——拿旧产物试跑自检，抓出 nm 取列错、开关扫描少 `-h`、RUNPATH 的 PASS 不以前面结果为准三个自检 bug；`reject_foreign_env` 初版在 load_env 之后检查会误把 env.sh 自己的导出当"调用环境夹带"，修为加载前快照、同名同值放行异值拦
- [x] **M25 B2 decode 树批 mask 设备端生成（12-26 当日完成并上线，commit `e1ba94160e`）**
  - 背景与动机：B1-rows 上线后 decode 仍是 CPU 瓶颈（20 万上下文每步 12ms 里 GPU 只忙 3ms）——草稿树验证批的 mask 还在 CPU 上全量生成（F16 [n_kv_rows × ~17] ≈ 数 MB/步上传两卡）+ `set_input_attn_mask_tree` 的 O(n_tokens×n_kv) `std::find` 找列；B1 门控 `!ubatch.tree_parent` 把树批排除在外
  - 实现：扩展 `GGML_OP_ATTN_MASK_BUILD`——flags bit4=树批，a 表尾段加树表（每 token 4×I32：pos/cell/祖先位图 0-31/32-63，O(n_tokens) 填表）；kernel 每块（256 列）预扫树表把「列→树 token」映射进共享内存（`rows[c]` 与树表 cell id 直接比较，**不需要 cols 列映射**），行内查本 token 祖先位图，非祖先树列写 -INF（与 CPU `set_input_attn_mask_tree` 语义逐字对齐）；门控放开为「树批 ≤64 token、非 M-RoPE 2D、单序列」（超出此形态自动落 CPU 老路径）；verify 参考生成补 tree 隐藏；`form_count` 扩 [32][8]
  - 验证：MASK_VERIFY 全程逐元素比对——flags=25 节点（树批）在 1.1 万/5.9 万/58.6 万上下文、同源续算、并发 decode、长 prefill 全形态下与 CPU 参考零不一致；生产真实业务树批 decode（mean len 12，acceptance 0.73）正常
  - 实测（同 bin A/B，GLIMMER_MASK_GPU=1/0）：decode 每步 8.95 万 ctx 4.934→4.551ms（**+8.4%**）、6.9 万 ctx 3.062→2.890ms（+5.9%）；tgt 批 inputs 平均 2.63→1.50ms；尾部慢步（>40ms）off 48 步 vs on 10 步（CPU 树隐藏是部分步的卡点）；上下文越长收益越大（mask 线性放大）
  - 部署：走 glimmer-prod 六件套全流程（build.sh 自检全过 → 验证+部署 → verify 9 项 PASS）；回滚点 `releases/bin-20261226-131552`
  - 顺带修：`lib.sh` 两处 `A && B` 管道段模式——非受管变量时 rc=1，`set -o pipefail` 下静默杀掉 build.sh/verify（此前全靠会话环境字典序侥幸）
  - 🆕 遗留发现（12-26，与 B2 无关但触目）：**停机落盘只存 slot 残留，RAM 池内无主条目不落盘**——13:16 重启后 P40 前缀只有 42115-token 部分条目可恢复，54.6 万 token 重算；且 compat 签名含模型文件**路径**（`compat_add_file(params.model.path)`），12:01 换启动路径（work/models → glimmer-prod/models）时旧签名 f40d 系列 ~17GB 盘缓存即整体作废。「任何情况下不能全量重算」的下一个攻坚点 = 停机落盘完整性 + 路径无关签名
- [x] **M30 落盘修复（12-26 主人令「落盘的问题要修」，当日完成并上线，commit 链 `590f50962`→`4ba47f200`+两处校验修复）**
  - **修复四件**：①停机 `flush_prompt_cache` 存**全部** slot（原版跳过 processing 标记槽；停机时池数据完好，丢它=全量重算）+ 每个 slot/state 的落盘结果逐条日志 + `flush: M/N prompt states (K tokens) are on disk` 汇总行（谁没存上从此不静默）；②盘缓存 compat 签名**去路径化**（basename+size+mtime，换启动路径/搬 models 目录不再作废）；③**legacy 双白名单**——旧算法（全路径版）签名同时识别，12-26 上午换路径时作废的 7 个 4ce4 文件（三条 43-70 万 token 业务大会话，~12GB）**直接复活**；④`read_header` 的 compat 校验改用**文件名自带前缀**（识别与读取两处都要过，v2 曾漏改 read() 导致「识别 7 prompts 却读不出」——P40 又重算一轮才抓到）。
  - **验收**：测试实例端到端 PASS（prefill→SIGTERM→flush 日志→重启→cache 全命中）；生产停机落盘实测存下 586146/699064/239452 三条大会话；上线后 P40 **cache_n=586102、prompt_n=5（只算 tail）、sha 稳定**——「任何情况下不能全量重算」在重启场景闭环。诊断打印 `[compat-debug]`（启动时打 compat/legacy 与盘上前缀分布）保留，便于以后排缓存问题。
  - **坑（三层递进）**：v2 补丁 impl 函数体里 model/mmproj/draft 三行仍调 basename 版 wrapper（full_paths 丢失→legacy 恒等于新版）；read() 的 read_header 第二处校验漏改；测试实例端到端首跑 FAIL 是因为 test_instance.sh 没配 `--cache-disk`（盘缓存根本没建，不是代码问题）——已补参数。
- [ ] **M31 大上下文 prefill/decode 归因与优化（12-26 取证定案，主人问「7 万与 9 万解码差 100 多不合理」；M31 已启动，阶段成果如下，继续项在末尾）**
  - **decode 归因（干净对照：同内容前缀递增 10 档，4 万→50 万 token）**：≤16 万 ctx 的 decode 速度与长度**基本无关**（2.0-2.6 ms/tok），主导变量是**草稿接受率**（0.40-0.70 波动）；主人观察的「7 万 346 vs 9 万 220」主要是两轮 prompt 内容不同导致 acceptance 0.47 vs 0.28（每 token 摊步数不同），不是超线性衰减。**acceptance 相近的 12 万 vs 50 万 token 档：2.04 vs 3.88 ms/tok（×1.9 @ ctx×4.2）**。
  - **🆕 12-26 深夜取证修正（GAP_PROBE 探针 + 无 draft 对照，两条旧结论被推翻）**：①**全量 prefill 没有空洞**——18.9 万 token @4038 tok/s、批间零间隙、每 2048 批 decode 段 392→460ms 单调线性（=flash_attn 随 ctx 的物理增长）；此前「122 秒空洞占 55%」是对 BATCHPROBE between 字段的误读（该字段把 decode 段本身计了进去）。②**新发现的大鱼：恢复态增量 prefill 慢 2.1 倍**——同等内容建缓存 35.2 万 token @3322 tok/s，重启恢复后增量 26.8 万 token 只剩 **1595 tok/s**（业务大量场景=续会话增量，此问题影响面大）；draft/target 串行耦合只占 prefill ~11%（无 draft 纯 target 3519 vs 有 draft 3142，已排除主因嫌疑）。
  - **🔴🆕 12-26 深夜第二轮：恢复态增量「-52%」全景定案（四层探针 [gap]/[gap2]/[gap3]/[qdbg] + A/B 矩阵）**。**结论：不存在「恢复态特有衰减」——全量/恢复态共用同一条 O(n_kv) 成本线**（批黑洞 405ms + 1.75ms/千 tok×n_kv，斜率完全一致），恢复态只是起点 n_kv 高（35 万→80 万全程高位）+ `prompt_per_second` 分母只算新增 tokens。每 2048-token 批周期 wall（恢复态 1422ms 实测闭环）= **①tgt 前向真实 GPU 202-305ms**（graph_compute wall，attention O(n_tok×n_kv) 物理量；[bp] gpu 段早期读到的 14ms/26.5ms 是早期 bin 的口径假象）+ **②set_inputs 95ms**（[bp] inputs 段，含 mask 填表等，GLIMMER_MASK_PARALLEL=1 实测**无收益**→mask 填表非大头，成分待拆）+ **③inj#1 CPU 死等 547-1400ms**。**③的机制链（[qdbg] 打印铁证）**：`written=0、devname=10`——**TP2 meta backend 的 event_new/record/wait 三件套全是 nullptr（ggml-backend-meta.cpp:202/3212）** → `ev_layer_inp_written` 永远创建不出来 → `inject_queued` 条件在 written 处短路 → **bit32/bit64（DRAFTOPT 32/64）的 queued 机制从上线起就是死代码**（此前 DRAFTOPT=48 的 +5.1% 全部来自 bit16）；事件不可用时走 fallback `inject_src->synchronize()`=整 tgt sched 同步；且中间 prefill 批 `has_output=false` 跳过 server 层 2b sync，**GPU 异步尾段全部由每组第一个 inj 批的 synchronize(tgt) 承接**。GPU 40% 利用率之谜=CPU 死等+TP2 双卡/draft 三流串行。
  - **A/B 实验结论（F 系列 6 轮，全部 sha=e01b…/7235… 双一致，生成零漂移）**：GLIMMER_MASK_PARALLEL=1（±0.8%噪声）、DRAFTOPT=112（=生产 48 的等效+死位 64，无新增收益）、二者叠加——**prefill 增量 1420→1420/1453/1449 tok/s 全部持平，不上产**。生产最终零改动（bin 仍 8e264bb9a4，env 不变）。
  - **✅ 已上线：DRAFTOPT=48**（env.sh 一行，12-26 晚生效）——实测 80 万 ctx decode 182.0→191.3 tok/s（**+5.1%**）、小 ctx +3.2%、多轮 sha 一致。**12-26 深夜修正认知：+5.1% 全部来自 bit16（跳过 sched 末段 split 同步），bit32 从未生效**。
  - **decode 步 CPU 成分表（LPROF 纯 decode，每步产 ~16 token）**：dft.8_wait_lattice 2.35ms + gap.8_returned 5.68ms（p95 31ms）+ smpl.1_set_logits 2.05ms ≈ **10ms/步 CPU 串行**；大 ctx 每步 GPU 14-18ms——**CPU 与 GPU 若重叠，50 万 ctx decode 理论 ~2ms/token（当前 3.9-5.5）**——重叠方案待设计。
  - **投机解码价值实锤**：无 draft 纯 target decode 43.2 tok/s vs 有 draft 209（26.8 万 ctx）= **4.8×**。
  - **🆕 12-26 深夜第三轮：meta event 修复做成（queued 激活）但串行架构下零 wall 收益——不上产，留作流水化基石**。①修复链（源码分支 `ae5928b0c`+后续修正）：meta backend 的 backend iface 补 event_record/wait（转发 `ggml_backend_meta_simple_backend(backend,0)` 的 rank0 流）、**device iface 三件套回退 nullptr（运行时 `simple_devs` 是空的、设备名是字面 "Meta()"，[0] 是 UB——第一版因此侥幸没崩）**；事件创建改走 rank0 真实设备（`layer_inp_dev_alloc` 里 simple_backend(0)→get_device）；`inject_queued` 的设备名条件回 `&&` 短路链内（**教训：提出链外无条件求值 `null->layer_inp_dev_dev`，非 inj 批/M22 prewarm 的 tgt 批当场 segfault——二分三轮才抓到**）。②验证（G3/G4/G5 多轮）：**queued=1、inj evwait 277ms→0.01ms、220 个死等批清零、sha 全程一致**——修复本身完全正确。③**但增量 prefill 1419→1419 零变化**：等待从 evwait 段整体搬进 draft compute 段（inj#1 pubatch 288ms）——**update_slots 串行架构下 CPU 空出来无活可干，wall 由 GPU 串行链决定**。④**结论：未来 wall 收益必须动架构**——（a）tgt 前向异步提交+CPU build 重叠（流水深度 2，预估省 CPU 段 117/批≈+38%，复杂度高）；（b）draft 陪跑延后/合并（需读 DFlash draft KV 覆盖范围）；（c）set_inputs 95ms 拆解（与架构无关，可先行）。
  - **🆕 12-26 深夜第四轮：「set_inputs 95ms」是测试环境假象，生产不存在——增量化无对象，任务终结**。①追因：`[masktab]` 打点 0 行暴露 mask 没走 GPU 路径——**测试实验的 ENVS 一直漏了 `GLIMMER_MASK_GPU=1`**（生产 env.sh 有，test_instance.sh 默认列表没有、调用脚本也没传）——`llm_graph_use_gpu_mask()` 假 → F16 host 大表路径 → 95ms 全部是 host 填表，与恢复态/增量化无关。②**带生产真实 env 重跑（G7）**：`[masktab]` rows 0.32+seqs 0.28+pos 0.04=**合计 0.65ms/批**、[bp] inputs **1.36ms**——M25 B1 的 GPU mask 早已把大表干掉；**全量 3328（+18%）、恢复态增量 1760（+24%）——生产真实基线远高于此前全部实验**（1419/1595 都是漏 MASK_GPU 的低估）。③**修复版 bit64 终审（G8=48 vs G9=112，同一修复 bin、生产 env）**：prefill 1766/1761、decode 174.8/172.0 全持平（±1.6% 噪声）——**bit64 上产无收益，DRAFTOPT 维持 48**。④**生产真实批周期（恢复态增量 1165ms）= tgt 前向 GPU 202ms（物理）+ draft 陪跑串行链 ~900ms + 小表/杂 ~5ms**——下一步收益只存在于：(a) tgt 异步提交+CPU build 重叠（架构级，预估 +38%）；(b) draft 陪跑延后/合并；(c) decode CPU 段。⑤**教训（已入流程）**：性能实验的 env 必须逐项对照生产 env.sh——一次漏传 MASK_GPU 造出「95ms 假目标」追了一整轮；实验脚本应直接 source 生产 env 白名单。
  - **🆕 12-26 深夜第五轮：nsys 终审——「tgt compute ~1100ms」=flash attention 物理计算，非 bug；M31 五轮闭环**。账本再反转：`yq`（tgt CPU 段）仅 34ms（p50 25）、spec（draft 链）1128ms——**tgt 的 `graph_compute` 是 async 提交（[bp] gpu 段 p50 仅 14ms=提交开销），真实 GPU 时间藏在 draft 同步等里**；CPU 空闲 97%，**「异步提交+CPU 重叠」的收益上限仅 ~3% 而非 +38%（build 段在 MASK_GPU 下只剩 3.4ms）**——架构流水化降级为低优先级。nsys kernel 榜（增量段采样）：**flash_attn_ext_f16<128,128,8,8> 占 77.1%**（2080 次、均 38ms）、NCCL AllReduce_f16 17.6%（1.2ms 均）、mask build 0.3%、q8_0 dequant 0.7%（已融合进 flash 路径）——**~1100ms/批 = 30 层 flash 的物理计算（O(n_tok×n_kv)），kernel 效率正常**。**「恢复态增量 -52%」最终定案：n_kv 高位区的 attention 物理成本 + 统计分母口径，非 bug**；进一步提速只剩算法级（KV 稀疏化/层次 KV/量化 attention，大工程需主人拍板）。decode 侧与此同构（flash 主导=KV 带宽极限，第二轮已判）。
  - **M31 继续项（五轮闭环后）**：M31 主线（大上下文 prefill/decode 归因）**物理量闭环，无待修 bug**。保留项：①架构级流水（tgt 异步+CPU 重叠，上限 ~3%，低优先级）；②draft 陪跑延后（需读 DFlash draft KV 覆盖范围）；③decode CPU 段重叠（10ms/步，收益 ~10-20%）；④meta event 修复留源码分支作基石。**主人可随时点的算法级大工程**：KV 稀疏化/层次 KV/量化 attention（预估值级收益，需立项评估）。**⚠️ 12-27 第六轮更正：「无待修 bug」成立；但「物理量闭环」只说明成本随 n_kv 增长是因果 attention 的物理规律，不等于已到硬件极限——FA kernel 内 Tensor 管线仅 56%、整卡 Tensor Active 40~47%、占用率 14%。见下条与 M32。**
  - **🔴 12-26/27 第六轮：主人三连质询后的硬件级取证——「无 bug」成立，「已到极限/无优化空间」不成立（更正第五轮）**。主人原话：「同样的请求内容，全量计算的时候速度远大于增量计算……不管是全量还是增量，注意力计算应该是相同的，速度上为什么会差两倍？……flash_attn_ext_f16 这个为什么是用 16 位计算？为什么不用 4090 的 FP8 快速计算核？……CUDA 核和 Tensor 核是两个独立的硬件吧？你都用上了吗？」取证口径=同一生产 bin（`36572854e1`）+ 生产 env 白名单全集 + nsys（`--cuda-graph-trace=node` 展开 CUDA Graph + 整卡 GPU Metrics）+ ncu（16 个 FA 实例逐个计数器）+ SASS + 本卡峰值基准（R0）。产物：服务器 `glimmer-turbo-tp2-m25-merge/gap-probe/h-out/`（H1/H4/H3/H5/H6/H2/R0），分析脚本本地 `gap-probe/`。
    - **① 全量 vs 增量差两倍 = 纯 n_kv 口径，增量路径零额外开销**：全量 p130=352383 tok/105.7s=**3334 tok/s**（token 平均 n_kv 17.6 万）；增量 p260=新算 450663 tok/255.2s=**1766 tok/s**（平均 n_kv 57.8 万）。**同一 n_kv 处逐批周期重合**（360K：870.6 vs 871.4ms；448K：991.7 vs 993.4；576K：1183 vs 1173；704K：1360 vs 1349，差 <1%）；批周期 ≈ 370 + 1.37×n_kv/千 ms。**同一请求 p260：全量 364.2s vs 增量 255.2s（省 108s，-30%）**——不如按 token 数预期的 -44%，是因为被缓存的 35.2 万 token 恰是最便宜的 token（因果 attention 成本∝位置，它们只占 p260 总 attention 计算量的 19.2%）。
    - **② FA 用 FP16 而非 FP8/INT8 = llama.cpp 没实现（上游同样没有）**：mma 路径只实例化 F16 K/V（`DECL_FATTN_MMA_F16_CASE` 仅 `GGML_TYPE_F16`），q8_0 KV 每批每层整体 dequant 成 F16；SASS 实证 `HMMA.16816.F32 ×384 + HMMA.16816.F16 ×384`（一半 FP32 累加、一半 FP16 累加）。**本卡实测峰值（R0，SM 2655MHz/371W）：FP16(FP32 累加) 173.5 TFLOPS、FP8 e4m3 345.1（2.0×）、INT8 691.1（4.0×）、CUDA core FP32 79.6**——4090 的 Tensor Core 对「FP16/FP8 + FP32 累加」只有半速。FA kernel 当前有效吞吐 171~182 TFLOPS/卡。**12-27 补测（主人提示「FP8 配 FP16 累加，算力翻倍达到 INT8 水平」——本卡实测成立）：FP16×FP16 累加 334.2、FP8×FP16 累加 678.8（= INT8 691.2 的 98%，为 FP8×FP32 累加的 1.97×）、INT4 1382**。现有 kernel 的 QK^T 段是 FP32 累加（`T_C_KQ = tile<…, float>`，半速档）、PV 段已是 FP16 累加（`T_C_VKQ = tile<…, half2>`，全速档），混合峰值 ≈254。M32 据此改为阶梯方案（见 M32 条目）。
    - **③ CUDA 核与 Tensor 核都在用，但都没喂饱、分时交替**：整卡 Tensor Active 40.5%（全量）/47.3%（增量），指令发射 18.5%/23.9%。**ncu 全局层 FA**（13 层，占增量段 64%）：Tensor **56.0%**、FMA 14.3%、ALU 19.2%、XU 7.5%、发射 30.5%、L2 58.7%、L1/TEX 33.1%、DRAM 10.7%、**占用率 14.2%（222 寄存器 + 33.9KB smem → 每 SM 仅 2 block/6.8 warp）、No Eligible 69.2%**——各单元都没满，是低占用率下的依赖链等待。**窗口层 FA**（39 层）：Tensor 41.7%、固定 ~396us/层、合计 15.6ms/批（滑窗剪枝生效，与 n_kv 无关）。**每批每卡账本**：全量段 630ms = attention 229.6（36%：全局层 214 + 窗口层 15.6）| GEMM（u4_mul_mat，INT4 Tensor Core `mma.m16n8k64.s4.s4`）186.6（30%）| NCCL AllReduce 116.8（19%，100 次×1.17ms，~23GB/s≈PCIe P2P 上限）| norm 22.7 + 量化 12.6 + 转换 9.2 + 其它 ~10（9%）| CPU 提交与间隙 ~42（7%）；增量段 1167ms = attention 753（64%，全局层 746）| GEMM 201（17%）| AllReduce 121（10%）| 小 kernel ~56（5%）| CPU ~30（3%）。
    - **可调空间复核（源码+ncu）**：`launch_fattn` 走 stream-K，grid=min(2×128, …)=256 已打满驻留上限；tile 固定 `ncols=64`（8 token×8 head，`gqa_ratio=8→ncols2=8`），是 KV 只读一遍的 GQA 最优切分，上游无更大 tile 实例。**结论：FP16 下没有任何配置级空间，提速只能换数据类型或改 kernel 流水**。注意 ncu details 页全局层 FA 的「Memory Throughput 105%」不对应任何硬件子单元（raw 页 L2 58.6/L1TEX 33.1/DRAM 10.7；100~107 区间只有 `dram__bytes.sum.per_second=104.72 Gbyte/s` 这个纯数值巧合），不能当「访存打满」证据。
    - **优化空间重估（全量段 / 增量段）**：attention 换 FP8（1.5×）：+14% / +26%；INT8 QK + FP8 PV（SageAttention2 式，~2×）：+20% / +45%；FA 占用率/流水（Tensor 56→75%）：约 +8% / +15%；AllReduce 与计算重叠：+11% / +14%；GEMM 效率 56→75%：+5~9%；小 kernel 融合：+4~7%。**全部做到约 1.7~1.8×；其中 attention 数据类型是唯一能带来 >30% 增量段收益的方向**。见 M32。**⚠️ 12-27 独立 kernel 实测更正：这一行是「峰值提升→吞吐提升」的线性假设；独立 FP8 kernel 实测吞吐 1.0×（Tensor 管线仅 29% 忙、占用率 25%），见 M32 条目。**
    - **取证工具教训（已入记忆卡）**：nsys 默认不展开 CUDA Graph（graph 内 kernel 全看不到，须 `--cuda-graph-trace=node`，否则得出「GPU 空隙 42.7%」假象）；ncu 须 `sudo -n`、设备用 `--devices`、**别测 u4_mul_mat（grid 级归约触发「Backing up device memory」整卡 ~20GB/pass，每实例数十秒到 2 分钟）**；ncu/nsys 包裹下 `pgrep -f "llama-server -m" | head -1` 取到的是 profiler（SIGTERM 发错进程，两轮各多停机约 20 分钟，已修 `h_run*.sh` 的 `srv_pid`）；ncu details 页 Duration 单位按实例自动选（us/ms），不换算会把长实例判成短实例；nsys 自定义 GPU Metrics 集是 YAML `.config`（alias 须等于文件名），FP16/INT8 Tensor 与 FMA/ALU 的 realtime 变体不可采。
  - 取证工具链（已可用）：`LPROF=1`（批内 CPU 段：prep_batch_kv/submit/wait_lattice/walk）、`GLIMMER_BATCH_PROBE=1`（批级 between/apply/inputs/gpu）、`GLIMMER_GAP_PROBE=1`（**批循环三段 render/decode/post，>50ms 打明细，M31 新增**）、`GGML_TP2_DBG_TREE=1`（树判定）、`nsys profile --trace=cuda`（GPU kernel/拷贝榜；perf 需 sudo、strace/gdb 被 Yama 挡）。测试脚本 `gap-probe/decode_curve.sh`（≤16 万档）/`decode_curve2.sh`（大档）/`m31_probe.sh`（取证一条龙）/`nodraft_test.sh`（无 draft 对照）。**注意：恢复态增量实验要用「短前缀建缓存→重启→长前缀增量」构造，测试实例要配 --cache-disk。**
- [ ] **M32 attention 换 INT8/FP8 Tensor Core kernel（12-27 立项 → 当日独立 kernel 实测定案：原方案不接入生产；仅剩「阶梯 0」待主人拍板，见末尾「建议」）**
  - 依据（M31 第六轮账本）：全局层 FA 占增量段 64% / 全量段 34%；当前 FP16 有效 171~182 TFLOPS/卡，本卡 FP8 345 TFLOPS / INT8 691 TOPS；SageAttention2（INT8 QK + FP8 PV）在 4090 上 481 TOPS ≈ FA2 FP16 的 ~2.7×；源码复核确认 FP16 下无配置级空间（tile/并行度均已是上游最优）
  - 方案（最轻优先）：在 `fattn-mma` 框架上新增量化变体——Q/K→INT8（per-token / per-channel + K 的 per-thread 平滑）或 e4m3，V→e4m3，P→e4m3；MMA 换 `mma.sync.m16n8k32`（FP8）/`m16n8k32.s8.s8.s32`（INT8）；KV 以量化形态直接进 smem（顺带省掉每批每层的 q8_0→F16 整体 dequant，9.2ms/批），smem/寄存器减半 → 每 SM 驻留 block 数翻倍
  - 门控：env 开关默认关（关=与现役逐位一致）；只对 prefill 大批（Q->ne[1] ≥ 64）启用，decode 继续走现役路径
  - 验收：①输出 sha 不再逐位一致（量化 attention 必然漂移）→ 改用主人的业务用例主观判定 + 客观指标（长上下文检索准确率、对 FP16 路径输出的 KL 散度）；②增量 p260（新算 45 万 token）prefill 提速 ≥25%；③全量 p130 不劣化；④窗口层不回归
  - 风险：长上下文 attention 对 QK 量化敏感（SageAttention2 靠 per-thread K 平滑 + FP8 PV 才稳住 128K 级）；本模型权重已是 INT4，叠加 attention 量化的精度损失必须用业务用例实测，不能只看论文
  - **12-27 主人提示后的阶梯方案（每步独立可验证、可回退；改动量为读源码后的估计）**：
    - **阶梯 0：QK^T 段改 FP16 累加**（PV 段已是）——只改累加器类型 `T_C_KQ` float→half2 + 补一个 half2 累加的 mma 重载 + softmax 读数转换，<50 行，不改数据类型。FA 峰值 254→334。精度：logits 的 128 项求和由 FP32 改 FP16，误差约 0.05 量级（估算，须 A/B 实测）
    - **阶梯 1：PV 段改 FP8(e4m3) + FP16 累加**——V、P 的 8 位 smem/ldmatrix 布局 + FP8 mma 封装 + P 量化，约 150~200 行。FA 峰值 →426。精度风险小（P∈[0,1]，V 的误差经加权平均稀释）
    - **阶梯 2：QK^T 段也换 8 位**——峰值 →685（= INT8 水平）。两个选项：**(a) INT8，直接读 q8_0 KV 的原生 INT8 值**（m16n8k32 的 k=32 正好对应一个 q8_0 block，零二次量化，顺带省掉每批每层的整体 dequant；约 200 行，精度最稳）；(b) FP8 + FP16 累加（主人原方案，约 150~200 行，一种数据类型一种指令，改动最小；但 e4m3 只有 3 位尾数，q8_0→e4m3 是二次有损量化，K 的误差直接进 logits，约 2% 量级（估算），SageAttention 正是因此在 QK 上选 INT8）
    - 端到端预估（保守，估算）：阶梯 0 增量段约 +8%；0+1 约 +20%；全做约 +35%
  - **12-27 独立 kernel 实测（主人选「KV 直接 FP8 + 累加改 FP16」后，先写自包含 kernel 验证精度/速度；代码 `gap-probe/fp8/`，未接生产、未动生产树）**：
    - **正确性（已闭环）**：`fa_fp8.cuh` 自包含 FP8 attention（Q/K/V 全 e4m3；QK^T 可选 FP32/FP16 累加；PV FP16 累加）；`test_fa_fp8.cu` 10 用例主对拍全过；MMA fragment 布局用 `probe_mma.cu` 实测钉死（两次凭记忆推 PTX 布局都错）；`compute-sanitizer racecheck` 全 kernel 0 hazards
    - **精度分解（实测=理论，首块 64 列；理论值由 `sim_pquant.py` numpy 算出）**：P 乘 256 量化成 e4m3 的噪声 **2.06~2.24%**（理论 2.09%）；归一化分母 Σp 对 ΣP_q **0.55~0.61%**（理论 0.57%）；FP16 累加舍入 **0.026%**。完整 attention：对量化输入 FP32 参考 2.3~2.6%，对原始 F32 **5.2~5.5%**（Q/K/V/P 四处 e4m3 的 3 位尾数，√(3×2.2²+2.1²)≈5.3% 吻合）。**精度阶梯（`sim_pquant.py` numpy 同口径实测，对原始 F32）：A 现役（Q F16 / KV Q8_0 / P F16）0.73% → B 只把 KV 存储换成 e4m3、attention 仍走 FP16 3.69% → C' Q/K/V 全 e4m3、P 不量化 4.48% → C 本次方案（P 也 e4m3）4.93%**（与 GPU 实测 5.2~5.5% 同量级吻合）——**差 6.7 倍；且光「KV 存储换 e4m3」这一步就让误差涨 5 倍，与 kernel 写法无关。主人说的「KV 用 FP8 就不存在转换损失」实际相反：现役 q8_0→F16 的 dequant 是无损的（只是花时间，M31 账本占增量段 0.7%），换成 e4m3 存储本身就是一次有损量化**
    - **FP16 累加无精度代价（实锤）**：QK^T 段 FP16 对 FP32 累加 2.520% 对 2.518%；PV 段 FP16 对 FP32 累加 2.09273% 对 2.09264%（差在第 5 位有效数字）。主人这一点判断正确
    - **速度：独立 kernel 未拿到收益**——149~189 TFLOPS（512tok×8K 180、1024×8K 165、2048×8K 189、1024×32K 149、4096² 170、8192² 179），与现役 FP16 kernel 171~182 同量级；FP16 累加档不比 FP32 档快。**ncu 画像（8192² 与 1024×8K 一致，`gap-probe/fp8/ncu_*.txt`）：Tensor 管线仅 29.4%（已是最高的计算管线：ALU 26.5 / FMA 22.7 / LSU 30.8），L1/smem 数据通路 54% 最接近饱和；168 寄存器 + 20.7KB smem → 每 SM 3 block = 12 warp，占用率 25%，每调度器 2.88 个活跃 warp、57% 周期无 warp 可发射；每条指令平均等 6.65 周期 = 等 global 载入 1.2~1.8 + 依赖链 1.28 + 等数学管线 0.66~0.77 + 等 smem 0.35 + 等同步 0.3。Tensor 峰值翻倍只作用在 29% 忙的那个部件上**
    - **结论与边界**：①「KV 直接 FP8」**精度不能兼得**——P 必须量化成 FP8 才能进 FP8 Tensor Core，这 2.1% 是这条路固有的，与 kernel 写法无关；②速度收益**未被证明、也未被否定**：独立 kernel 的 Tensor 活跃度（29%）低于现役 kernel（56%，M31 第六轮），「不提速」只对本独立实现成立；在现役结构上换 FP8 的理论上限约 1.4×（attention 层：56%→28% 加不变的 44% 非 Tensor），须把 FP8 通路移植进现役 kernel 后实测；③本条目上面几处是峰值口径的假设，独立 kernel 实测均不成立，予以更正：「attention 换 FP8 1.5×」「smem/寄存器减半→驻留 block 翻倍」（实测 168 寄存器、25% 对现役 14%）「PV 段 FP8 精度风险小」（P 量化噪声 2.1%，不小）
    - **建议（待主人拍板）**：不按本方案接入生产。**无风险可做的是阶梯 0**（现役 kernel QK^T 段 FP32→FP16 累加，不改数据类型）——FP16 累加无精度代价已在 FP8 kernel 上实锤，但现役 FP16 输入下 logits 128 项求和的舍入影响仍须 A/B 实测；若主人愿为「可能的 prefill +20~27%」接受 attention 误差从 0.73% 升到 ~5%，下一步是在现役 kernel 结构上做阶梯 1（PV 段 FP8）实测速度
    - **测试侧教训（已入记忆卡）**：分段参考 `ref_block0` 两级归约复用同一块 shared，「所有线程读完 red[0]」与「线程 0 覆盖 red[0]」之间缺一次 `__syncthreads()` → 慢的 warp 把 sp[0] 当最大值，输出随调度变化（11776/262144 元素连跑不同），把 2% 的真实误差虚构成 12%；它当时「只报告不判决」所以藏了两天。修复后加了常驻确定性自检（参考连跑 3 次逐位比对）并把分段 3/4 纳入判决。**排查路径（可复用）**：kernel 与参考不一致时，先用 kernel 导出的中间量在 host 上重算，把「kernel 错」与「参考错」分开；同数据多次运行结果不同 = 参考有竞态的实锤；`compute-sanitizer --tool racecheck --show-backtrace device` 直接给出竞态行
  - 其余方向（收益较小，排后）：FA 占用率/流水（+8~15%）、AllReduce 与计算重叠（+11~14%，`glimmer-turbo-tp2-ar` 树已有前期实验）、GEMM 效率 56→75%（+5~9%）、小 kernel 融合（+4~7%）
- [x] **M33 短请求误借大残留槽（12-27 13:13 上线，commit `f63d6f4fa`；修法 33a）**
  - **实证（现行进程 12-27 00:44 启动，当日上午）**：task 1473188 在 slot 0 冷跑 461609 token（175s）后，一个 **157 token 的小请求** task 1484377 到达 → `selected slot by sticky reuse, lcp 41 sim 0.261` → `zero-copy hit (lcp 41)` 选中 slot 0 → `archived 461846 residue tokens of slot 0 before the reuse, took 9591 ms`（阻塞在 queue 线程，小请求无法开工；期间两个排队请求 1484378/1484379 被取消，原因待查：客户端超时或主动取消，12-26 下午同类事件有 4 个）→ 46 万 token 会话的下一轮 task 1484384 发现槽被借走（`slot-sticky: task 1484384 waits for busy slot 0 (lcp 461846, sim 0.996)`），改选空槽 slot 1 并把刚归档的状态恢复回来（未重算，但多了一次「归档 + 恢复」搬家）。若小请求直接选空槽：小请求约 2s 完事、大会话原地续算（毫秒级）
  - **33a 根因（`tools/server/server-slot-sched.cpp:1083-1085`）**：相似度 = `lcp_best / task.tokens.size()`，分母是**请求长度**——短请求只要开头与残留有几十个 token 相同（系统提示开头）就超过 `slot_prompt_similarity`；注释「require a meaningful overlap so unrelated requests still spread across slots」的本意对短请求失效。修法候选：加相对/绝对下限（如 `lcp_best` 同时须占**残留长度**的显著比例，或 lcp ≥ 若干千 token），异源且有空槽时优先空槽；改动约 5~10 行，不触碰「不全量重算」语义
  - **33a 修法（已上线，`GLIMMER_STICKY_GUARD=1`，回滚设 0）**：超过相似度阈值但「不值得」借该槽的请求不借，去残留最小的空闲槽。判据 `worthwhile = n_residue == 0 || lcp/n_residue ≥ 0.5 || lcp/n_task ≥ 0.9`，三处共用（sticky 分支含 processing 槽、上游相似度分支、`GLIMMER_STICKY_SLOTS` busy 分支）；同源续写（lcp/n_residue ≥ 0.5）不受影响。首版「遇到第一个不值得的槽就置位」有漏洞——会拦掉对另一槽的同源续算，改为逐槽过滤
  - **测试实例实测（12-27，713308 token 条目，独立缓存目录，命令行逐项照抄生产 `engine_args`）**：48 token 异源短请求（公共前缀 30）守卫开 **0.27s**（日志 `sticky-guard: task … shares opening tokens with slot 0 only` → `selected by sticky-guard`，无归档）；守卫关对照 **8.3s**（`selected slot by sticky reuse, lcp 30 sim 0.625` → 借槽归档，`took 7834 ms`）；chat 冒烟请求（166 token，sim 0.235）同样被拦；同源续写 `sticky reuse, lcp 713308 sim 1.000` → `zero-copy hit`，`prompt_n=16`；E 级 0
  - **33b 借用归档慢——根因假设链已钉死（12-27 代码取证），修法=state 目标缓冲池化，待下个停机窗口验证上线**
    - **分段实测（`GLIMMER_CKPT_PROBE=1`，测试实例 713308 token）**：第一次归档 `alloc=0.2 ms get-tgt=7698.6 ms (4860.4 MiB) get-dft=104.4 ms`，即 D2H 段 **665 MB/s**；同一进程第二次归档同尺寸 `get-tgt=1311.3 ms`（**3.87 GB/s**，快 6 倍）；恢复方向 `set-tgt=959 ms`（5.3 GB/s）。生产长跑（12 小时进程）归档 46 万 token 用 9.6s/9.8s（约 340 MB/s）——每次都落慢路径
    - **拷贝路径（代码取证）**：归档 = `llama_io_write_host` 攒 `winfos`、析构一次 `ggml_backend_tensor_get_n` 批量拷贝 → [glimmer-narrow-rows] 窄行路径：每 rank 一次连续 1D DMA 进 **32 MiB 常驻分级缓冲**（M28 已池化，注释明说「每次 fault 新页比拷贝贵」），再主机多线程把两 rank 列片**拼行 memcpy 写进目标缓冲** `data.main.data()`。慢不在 DMA、不在 alloc，**在目标缓冲首触缺页**
    - **根因假设（与全部观测吻合）**：目标 state 缓冲每次 `alloc` 新 malloc（4.8 GiB，glibc 必走 mmap/munmap，页表每次清空），`common_state_hint_hugepage` 只设 VM_HUGEPAGE 标志；2 MiB 页在首触时由内核分配，THP=madvise + defrag=madvise 下内存碎片即回退 4 KiB + 压实停顿。第一次归档 = 665 MB/s ≈ 4 KiB fault 基线（M28 前实测 0.88 GB/s 同级）；第二次快 = alloc 前弹出了旧 state（obsolete 条目），glibc 刚 munmap 归还的连续内存让新缓冲直接拿到 2 MiB 页；生产长跑宿主 AnonPages ~300 GB 碎片化 → 每次归档都拿不齐大页。旁证：同一缓冲走 fread 读盘是 2.2 GB/s（内核 read 路径 fault 便宜），走 CUDA DMA 写是 0.66 GB/s（每页 fault 都过驱动，贵 3 倍）
    - **修法（最轻路线，改动集中在 `server_prompt_cache`）**：state 数据缓冲池化——alloc 时不新 malloc 而从池借（页已触碰、大页已建立、零 fault），条目淘汰/被取代时缓冲归还池不清空；池上限 1~2 份最大 state（约 5~10 GiB host 常驻，系统 available 272 GiB 充裕）。「第二次快」的实测本身就是页复用有效的证据，池化是把偶然变成机制。备选：2 MiB 对齐分配 + 归档前 CPU 预触（仍要多一遍 memset，次选）；pinned（锁页挤占，不选）
    - **验证方法（下个停机窗口，测试实例即可）**：①连发两次同尺寸归档，确认探针两次都是 3.9 GB/s 级；②`GLIMMER_COPYSTAT=1` 看 COPYSTAT 行；③进程 `/proc/<pid>/smaps_rollup` 的 AnonHugePages 前后对比；④对照守卫关场景的小请求开工延迟（8.3s → 应与守卫开同级）
- [x] **M34 盘缓存签名根治 + 全部历史缓存复活（12-27 13:13 上线，commit `f63d6f4fa`）**
  - **盘缓存现状（`work/models/prompt-cache-disk`，共 106 GiB / 28 文件）**：现行签名 `71d9a9736b3c521c` 只有 1 个文件 0.25 GiB（12-26 23:30）；启动日志 `1 prompts, 27 other files`——其余 27 个现行版本全部不识别：`f40d029f826b65ad` 17 个 74.07 GiB（12-26 07:54~12:00，换启动路径作废的那批）、`a29abaaaf7bb2084` 6 个 21.19 GiB（12-26 15:36~21:45，含 3.90/3.84/3.26 GiB 的大会话——M30 当晚 21:52 上线后换签名，**M30 自己上线前半天存的大会话缓存又作废了**）、`4ce424063cb0bef5` 4 个 10.32 GiB（启动日志 `legacy=48e8dcb7a5424e0b`，不是 4ce4——**M30「双白名单复活 4ce4」在现行版本上并未生效**）
  - 与「任何情况下不能全量重算」的冲突：每次换二进制改签名，旧会话缓存即作废 → 之后该会话的请求全量重算。现行进程启动后已有 2 次 ≥10 万 token 的全量 prefill（461609 token 175s、352287 token 109s，均为 `selected slot by LRU, n_tokens = 0` 且无磁盘恢复日志），**是否是昨天的会话因签名作废而重算，需主人确认这两个会话是不是新开的**
  - **处置（已上线）**：①不删——28 个文件头全部 `version=2`、格式一致，全部可救 ②签名改用 `llama_state_seq_layout_id(ctx)`（纯配置指纹：state 版本、arch、ctx_type、n_rs_seq、causal_attn、rope 参数；独立于 `compat_id`，不再随实现细节变化）+ KV 量化类型 `-ctk/-ctv`，当前签名 `7c1c05c23790afe7` ③四个历史签名经 `GLIMMER_DISK_COMPAT_EXTRA=71d9a9736b3c521c,a29abaaaf7bb2084,4ce424063cb0bef5,f40d029f826b65ad` 仍可读，日志 `[compat-debug] compat=… dir=…` 每前缀一行。上线结果：`disk prompt cache …: 32 prompts, 0 other files, 124013 MiB`（28 + 停机时旧版关停落盘的 4 个），零删除。旧签名条目恢复实测 713308 token 约 5s（`PROMPTLOAD find=2.3~3.7s set-tgt=0.96s set-dft=0.26s`），`prompt_n=1`
  - **认知修正**：优雅停止会落盘（`destroy()` → `flush_prompt_cache()` → `flush_to_disk()`，[flush-report] 逐条记账，低于最小 token 数的记 `NOT saved`），盘上文件的 mtime 集中在关停时刻即此。今天 00:44 那次重启后两个大会话（现 41.4 万 / 61.1 万 token）各全量重算了一遍——正是签名作废的代价；这次停机前核对负载（空闲）、停止后 4/4 状态落盘，新版全部认得
  - **恢复先读盘后驱逐（小项，未做，B 类待办；12-26 下午 #6 实证）**：回填 699064 token 缓存时先把 5059 MiB 从盘读入（约 2.3s）才发现 cell 不够（slot 0 占 586146，剩 672350）→ E 级 `failed to find … available cells` → `[kv-evict-restore]` 归档 slot 0（4048 MiB，约 9.8s）→ 重试成功，只增量 3096 token（未全量重算）。可改：恢复前先算 cell 是否够，不够先驱逐再读盘（省约 2.3s，且不打 E 级日志）。现行进程未触发（`failed to find` 0 次），源码路径仍在（`server-context.cpp:2560-2588`，`GLIMMER_RESTORE_EVICT=1`）
- [ ] **M19-prefill 空洞的跟进项（checkpoint 凹陷）**——12-24 主管拍板「C+D 暂不做」（见 `GLIMMER-TP2-PREFILL-GAP.md` 末尾决策：每轮 60–140ms 约 5–10%、验证成本高、等上游 #35473 / #30683；12-27 查两 PR 仍 open 未合并），上游迟迟不落地再自己动手。原记录（12-24，方案已写好，见 GLIMMER-TP2-PREFILL-GAP.md §3.5）：每轮开头 60–112ms 的 GPU 空转 = checkpoint 同步 D2H（周期性、非 0%，不阻塞上线）。推荐组合：**C 降频/只留最近**（依据：SWA 下旧 checkpoint 本就无用——get_reuse 的 pos_min_thold = pos_eval − n_swa + 2，太旧的恢复点用不上 → 降频不损失有效恢复点，次数约 ÷4）+ **D 目标改 pinned**（省 staged 二次拷贝，140→~90ms）。**不做** A 异步保存（prefill 中途保存时 cell 覆写竞态无法根除）、**不做** B 延后到 prefill 结束（削弱中途打断可恢复）。预期：凹陷 60–112ms → ~10–25ms 且频率 ÷4；前提先验证「SWA 下旧 checkpoint 无用」无回归（恢复命中率与全量重算率）
- [x] **M35 盘缓存条目比请求长 → 恢复后全量重算（12-27 上线前测试撞出并修复，commit `1fee34668`）**
  - **现象**：目录里同时有「长 16 token 的条目」和「与请求等长的条目」，请求 713308 → 恢复成功（`PROMPTLOAD lcp=713308 n_tokens=713324`）后全量重算 713308 token，**301s**；受控实验（同一个文件、请求截成前 200000）同样重算 50s
  - **缺陷与修复**：`is_better_match` 要求 lcp 与 f_keep 同时严格更优，公共前缀相同时更短的条目替换不了先遍历到的长条目。盘查找改用 `is_better_disk_match`（公共前缀相同时取更短的条目——请求与它等长或在其后续写，不产生「缓存比请求长」；其余判定不变）；内存缓存查找保持原规则（同前缀时保留槽内现成状态、不搬运）。复测同样的双条目目录：选中了等长条目 → `prompt_n=1`，4.5s
  - **机理（Glimmer 是交错滑动注意力模型，窗口 2048）**：全注意力层 KV 全量保存（state 随 token 线性增长），窗口层只留最近 2048 个位置。实测 `REUSECHK pos_min = n − 2048`；`get_reuse` 要求 `pos_min < pos_eval − n_swa + 2`——**等长恢复恰好差 1 个位置通过，续写（缓存是请求前缀）差 2 个位置通过，截短则落空**：只能找覆盖目标位置的 context checkpoint（prefill 只在尾部约 1 万 token 内滚动保存），找不到就把 n_past 清零
  - **边界（现行生产一直如此，非新版引入）**：会话回退到比「最短的同源条目」和「尾部 checkpoint」更早的位置 → 该请求全量重算，内存残留路径同样。要消除须让窗口层保存全量、或随 state 多存历史 checkpoint，显存/盘代价大，未立项
- [x] **M36 KV pool 扩容（12-28 主人令「GPU0/1 显存还剩得多，加 kv pool 撑到 23.3G 留 0.7g 余量」；当日完成）**
  - **结果**：`-c 1258291 → 1460000`（池 +16%），紧侧 GPU1 稳态 22013 → **23685 MiB（23.13 GiB，余 879 MiB ≥ 0.7 GiB 线）**，GPU0 22823 MiB；`GLIMMER_KV_BUDGET_TOKENS` 同步 1460000；verify 9 项 PASS、盘缓存 32 prompts 全识别、E 级 0
  - **实测标定（比理论重要）**：每 cell 每卡实际 ~**8.26 KiB**（1258291→1520000 的显存差分），高于纯 KV 理论 6.656 KiB（13 full 层 × (128+128) × f16）——差额是每 cell 杂项与草稿侧随池增长的开销。1520000 实测差 ~400 MiB 起不来（device1 快照：已分 16220 + 请求 7956.54 > 24564−驱动预留），1460000 一次起成。1520000→1460000 之间未细扫，后续要再压榨先试 1480000±
  - **slot 判断审计（主人第二问：池变大后 slot 判断是否跟着变大）**：①池级判断全部用 n_ctx，**自动跟着变大**——kv_admission_ok（`projected <= n_ctx`，backfill 出队门+kv-reserve STARTED 门共用）、「cached state exceeds the whole pool」、恢复驱逐的池容量；②单槽 `slot.n_ctx = n_ctx_slot()` = min(n_ctx_seq, kv_unified_per_slot, **n_ctx_train=1048576**)——**不变**，单会话最长仍 1M（训练长度上限，41 万/61 万会话远未到）；③`GLIMMER_KV_BUDGET_TOKENS` 是 env 独立常数**不会自动跟**，已手动同步（生产 backfill 开启时该门短路不生效，同步是防 backfill 关闭后预算门变紧）
  - **KV 量化核实（12-28 当日二次核实，修正早前误判）**：`-ctk/-ctv q8_0` **生效**——生产日志 PROMPTLOAD 的 state 大小实锤：713308 token `set-tgt=4860.4 MiB` = 7150 B/token，q8_0 理论 13 层×544 B（两卡合计 K+V）= 7072 B/token 吻合 99.2%（f16 需 14144 B/token，差一倍）；`set-dft=48.2 MiB` 不随 token 线性（草稿无逐 token KV）。参数链代码核对：`cparams.type_k → create_memory_attn → llama_kv_cache_iswa` 原样传递、fa on 下 q8_0 的 head_dim 对齐检查通过
- [x] **M37 四个超大会话互挤——因果链查明 + M38 热会话守卫修复并已上线（12-28：傍晚实发→深夜编码 a955dcf0c→主人授权停机测试→当晚 19:37 部署生产，verify 9 项全过，盘缓存 43 prompts/162.6 GiB 零丢失，master=tp2-ftl-archive 已推 GitHub）**
  - **业务形态**：四个 50~66 万 token 会话反复交替，合计 ~240 万 cell，**池 146 万物理装不下**——互挤是容量必然，不是 bug；能修的是互挤的代价
  - **🔴 定性更正（12-28 深夜写 M38 时核对 find_slot 源码推翻早前判断）**：此前判「恢复要求连续区间、池碎片化后总空余够也失败」**错误**——`find_slot(ubatch, false)` 本就是逐 cell 碎片收集（llama-kv-cache.cpp L1250 `n_test = cont ? n_tokens : 1`，空 cell 散布全池也能凑齐）；两次 E 级 `failed to find 577113/620326 available cells` 是**物理空余真不够**（驱逐链中间态），「分段恢复」方案作废、无需写码
  - **真实病灶 = 驱逐链踢热会话（kick-chain）**：364.02 驱逐 slot 3（C 620326 tok，**t_last 25 ms**——刚完成上一 turn）；365.08 驱逐 slot 1（D 635713 tok，**t_last 26 ms**）→ 被踢会话回来又踢下一个 → 每轮付 ~52 s 归档（M33b 慢）+ 4.3 GB state 读写；同时客户端超时 cancel 风暴（365~366 两分钟 cancel 21 个，全程累计 277 次）= 主人「等四五分钟没算出来」的直接体感；12-26 注释「NOT skip hot sessions / restore is a hard requirement」的设计被本次实测推翻
  - **等待制本身没漏**：restore 失败 → defer → slot release 重试的链路在（365.10 backfill waits 正常工作；zero-copy 恢复成功案例 365.20 prompt eval 仅 21 tok/461 ms），但被驱逐链的活锁抢了先——defer 之前恢复已经踢了人，形成循环
  - **M38 修复（a955dcf0c，server-context.cpp evict_one_idle_for_restore）**：`GLIMMER_RESTORE_HOT_GUARD_MS`（默认 45000，0=关）——有 slot 在 processing 时，t_last < 窗口的热槽不作为 restore 驱逐 victim → 驱逐链提前停 → restore 失败走既有 defer → 当前任务跑完释放后 retry（无 processing 时 force 路径 `ignore_protection` 自动解除守卫，恢复总是可达；冷 residue 超窗照常驱逐，归档保护不变）；no-victim 诊断日志加 hot_guard/busy/t_last 字段；效果预期：互挤从「分钟级 kick-chain + cancel 风暴」收敛为「等一个 turn + 一次驱逐归档」，与 M33b（归档 52s→1s）配套后互挤代价秒级
  - **✅ 测试与上线（12-28 晚，主人授权「优雅停生产，你去测试，测好了上生产」）**：小池等比复现（池 64 万，三会话各 ~22 万 tok，B+C 驻留 44 万后空余 20 万 < A r1 需求 22 万）+ busy=1 制造（B r1 n_predict=8000+ignore_eos decode 拉长 ~87s）+ 等 processing=1 再发 A r1。**守卫开（45000）PASS×2 复现**：A r1 restore 撞 busy=1+热槽（t_last 1.6s）→ `no victim: hot_guard=45000 ms, busy=1`（slot 2 hot=1）→ defer 等待制接住 → B 释放后 retry 守卫解除 → 只踢超窗冷槽（t_last 86.4s）→ 恢复成功；**守卫关（0）对照组实锤旧行为**：同时段踢 t_last 1608ms 热槽 = 12-28 生产互挤种子；**输出对拍**：两组恢复路径 sha 一致 d3e564f0e7d2174f（prompt_n=3616）；零 cancel、零新增大冷跑。测试坑三条：①llama-server 本体是 30KB wrapper、server 代码在 libllama-server-impl.so——验二进制版本要 strings impl.so；②GLIMMER_BACKFILL=1 时大请求被 backfill 准入 defer（公式计入 idle 残留+busy projected）到不了 restore 路径，测守卫须 BACKFILL=0（生产互挤=多请求竞态穿透 backfill 后走的 restore 路径，守卫与之同层独立生效）；③测试脚本响应文件名要带 tag 防第二轮覆盖。env.sh 显式加 GLIMMER_RESTORE_HOT_GUARD_MS=45000（build.sh 自检「二进制认识」覆盖）
  - **池物理上限的现实（不变）**：四会话并存需每卡 ~28 GiB，2×4090 装不下；M36 扩容 +16% 对这种形态杯水车薪（池已到显存顶余 0.86 GiB）——业务侧错峰或接受互挤（M38+M33b 把互挤代价压到秒级）
  - **运维教训**：①**重启间隔要给显存回收留时间**——上一进程退出后驱动回收 22 GiB 要几十秒，`ctl.sh restart` 的 `sleep 2` 在「失败后重试」场景会让下一次启动莫名 OOM（本次 1520000 三次失败里两次是这个竞态）；失败重启前先 `nvidia-smi` 确认显存归零再 `start`；②启动失败时的 gdb 栈回溯来自服务器的 coredump 管道，非人为调试；③扩容试错别自造启动脚本，唯一入口 = 改 `env.sh` + `ctl.sh`（主人令「专门有一个生产的启动脚本啊，改那个上面的参数就行了。不要自己造」）
- [x] **M16 前端一行「≈全命中」显示**（12-27 完成）：高缓存命中请求的 prefill tok/s 数字有误导性，面板 `dashboard.html` 的 Agents 表与 Recently finished 表两处单元格改为命中时显示 `≈ all cached`（中文「≈全命中」），已生效（备份 `.bak-20261227`）
- [ ] **主人报「12345 请求 deepseek 被拒」**（12-24，未决）：我方模拟经 12345 发 `model:"deepseek"` 是通的（落 12347）；等主人提供报错原文与请求细节再定位，勿先入为主改路由
- [ ] **conc4 极短输出污染口径**（低优先）：并发测试里单请求出现 1 token 极短输出（1000000 tok/s），汇总用中位数仍稳，应修测试脚本剔除

- [x] **恢复失败 bug 修复上线（12-24 晚，主人令「这个 bug 必须修」）**
  - 现象（主人日志分析+核实）：4 个 60–70 万 token 会话轮转，恢复需一次性凑 57–70 万 cell（`failed to find 571478/641349/697126/700652 available cells` × 18 次），空闲槽残留占池凑不齐；每次腾位取消排队请求（全日志 **72 次批量 cancel**，每次 2–4 个，为排队中的真实业务请求）
  - **定性修正（调查岗逐行解剖后）**：18 次恢复失败**全部被重试救回**（部分恢复只补增量，如 700652−571478=129064 ✓），**未造成全量重算**；主人列的 4 次巨型预填充是会话首轮/前缀不匹配的正常计算（前文无失败链）。真正伤害=**排队请求被取消（真实业务损失）+ 恢复路径曲折（80–100 分钟循环来源）**
  - 根因：M21（IDLE_KEEP=1）让 idle 槽 KV 留池占满池后，**恢复路径没接上驱逐机制**（只有准入路径有 evict；恢复失败兜底还是旧的"一次清所有+retry 一次"）
  - 修复（分支 `tp2-restore-fix`，commit `7163bf0`+`c474082`+`0550932`，server-context.cpp +117/-3）：恢复失败时**逐槽驱逐**（LRU、先 prompt_save 存档再清、保护排队任务 sticky 目标槽、不碰 processing、**不受热会话保护**——轮转场景会话刚用过就回来，热保护会让修复失效【主管审查发现】）、每驱逐一个就重试恢复、最多 slots.size() 轮防死循环；驱逐完仍不够 → 现状全量重算 + E 级日志；门控 `GLIMMER_RESTORE_EVICT` 默认开
  - **附带伤害确认**：被取消的 317700–317703 是排队中的真实 completion 请求（恢复曲折→客户端超时断开→reader 析构取消名下任务）——修复消除此根因
  - 验证：CPU 功能 9/9 PASS（驱逐/存档/无 cancel/门控回退/恢复语义不变）；生产形态「恢复失败→逐槽驱逐」路径未能在测试实例复现（host cache 跨轮残留，如实标注）→ 以 CPU 验证为准，上线后靠真实业务的 [kv-evict-restore] 日志确认
  - 上线（12-24 晚，停机 53 分钟，验证+上线一体）：生产 PID **3746203**，十一项+恢复专项核验全过（**cancel=0**、zero-copy 命中、checkpoint INFO 行生效、NCCL 链接抽验通过）；回滚物 `bin.prev-20261224-restore-fix`
  - **编译坑（已入账本）**：新构建目录 `-DGGML_CUDA_NCCL=ON` 找不到 NCCL 时**只 warning 不报错、静默回落 internal AllReduce**（TP2 不能用）→ 必须 `-DNCCL_ROOT=/D/home/wannago/work/nccl-local` + 验证产物 nccl 符号数/ldd 链接

## 三、结案·不做

- [x] **M22/4916 MiB 来源钉死**——已钉死（12-25）：= `attn_inp_kq_mask` 掩码张量（n_ctx_seq 全上下文 × n_tokens 2048 × f16，llama-graph.cpp:1071），重复分配根因 = DFlash init 无条件置 `sched_need_reserve=true` → 首请求 `sched_reserve()` 重跑预留图 → galloc 因 +0.02 MiB 增长整块 free+重钉 5 GB（FreeHost 806ms + MallocHost 2336ms）。修复=预热（模型加载尾部主动 `sched_reserve()` 一次）。报告 `GLIMMER-TP2-M22-DIAG.md`；已转为「二、待完成」的可执行项

- [x] **M10 llama.cpp 加「块哈希缓存」**——结案（12-23 主人令「那这个情况就不做了」）：Muse Glimmer 是 M-RoPE 模型（`n_pos_per_embd()=4`），`seq_add` 硬断言（`llama-kv-cache.cpp:669`）、`get_can_shift()` 返回 false（`:1309`），块哈希平移复用根本不可行；实现 300 行后回滚。唯一可用的复用是 M9 的整段前缀恢复。中途变化导致后半重算的替代 = 客户端结构化分段（稳定段前置、易变段后置）。评估 `GLIMMER-TP2-BLOCKHASH-EVAL.md`、结论 `GLIMMER-TP2-BLOCKHASH-V1.md`

## 四、已完成

- [x] **M23 两卡通信确认走 NCCL**（12-24 结案）：ldd 链接 libnccl.so.2（nccl-local，RUNPATH 解析）+ nm 有 ncclAllReduce 等符号（GGML_USE_NCCL 编译进去）+ CMakeCache GGML_CUDA_NCCL=ON + 生产日志无回落 WARN，三重确认——调查岗「疑回落 internal」的提醒作废，无需任何改动

- [x] **M17/M18/M18b/M20/M21 五项上线（12-24）**：分支 `tp2-sched` 合并 `tp2-prefill` → commit **442ce1d**；生产 PID **1822313** @12347（alias deepseek-v4.1-flash-qengine），**十一项核验全过**：health / 六个 env 生效 / 动态库全部来自 prod 目录且 md5 逐文件对齐 / 锚点一致 / 200K prefill **3648 tok/s** / 冷大独占日志触发 / 双卡 21337+22139 MiB / WebUI 12350 连通 / **零拷贝命中 0.60s**（冷跑 48.8s）/ **3×100K 并发 3 行 admitted、0 行 waits**。上线 env：`GLIMMER_COLD_EXCLUSIVE=1 GLIMMER_KV_RESERVE=32768 GLIMMER_KV_BUDGET_TOKENS=1258291 GLIMMER_IDLE_KEEP=1 GLIMMER_BACKFILL=1 GLIMMER_BACKFILL_MAX_WAIT_MS=120000`（`GLIMMER_MASK_PARALLEL` 不设=关）。回滚物：`bin.prev-20261224-sched` + 脚本 `.prev-20261224-sched`（命令见 GLIMMER-TP2-SCHED.md §11）。关键效果：并发请求在冷大 prefill 窗内 0.56 → **88.38 tok/s**（快 8.4 倍）、端到端快 2.6 倍（大请求自付 28 秒排空）；每请求少搬 5 秒（agent 10 轮省约 50 秒）
- [x] **上游 PR 系列（12-24，主人令「把这些都提上去，重复的就补充我们的结果」）**：净结果=**1 篇 PR + 2 条补数据的评论**
  - **PR-3 已建**：[server: log context checkpoint save at INFO with duration](https://github.com/ggml-org/llama.cpp/pull/35776)（分支 `pr3-server-ckpt-info`，单文件 +8 行；TRACE→INFO 并带保存耗时；性能数字照实标 2×4090/60–140ms）
  - **#33177 下补实测**（与我们的「池满先存档」重复，故不另开 PR）：[评论](https://github.com/ggml-org/llama.cpp/pull/33177#issuecomment-8027556217)（每请求 5.0s 同步 D2H/2227.6MiB、零拷贝 0.61s vs 恢复 0.7s、每轮 60–140ms 检查点凹陷；并指出存档耗时随空闲会话长度走而非新请求大小）
  - **#30683 下补实测 + 分叉边界分析**（与上游「checkpoint 复用/去重」重叠，故不另开 PR）：[评论](https://github.com/ggml-org/llama.cpp/pull/30683#issuecomment-8027719561)（每轮 1–2 个快照/81.5MiB/60–140ms；并诚实给出我们方案的分叉漏洞：新请求在两快照之间分叉时较新快照被拒、较旧被选，故「被包含的旧快照永不用到」不成立，删除会降低恢复效率）
  - **PR-4（并行填掩码）**：分支 `pr4-server-parallel-mask`（+60 行，env `LLAMA_MASK_PARALLEL` 默认关，门槛 n_stream==1 && n_tps>=256 && !alibi；输出 sha256 byte-identical；1.45×，占 prefill 3.9% 如实报）——与上游 #35270（graph 层）互补不重复；主管审阅后放行 push+建 PR
  - **PR-2（检查点降频）不提**：与 #35473（--min-checkpoint-tokens）、#30683 实质重叠；且「包含则删旧」有分叉漏洞（非严格行为等价）→ 改为在 #30683 补数据
  - **C+D（我们引擎自己降频）暂不做**：收益每轮 5–10%、验证需 GPU 窗口动生产模型、上游正在做 → 等其稳定再采纳/rebase（已记录理由）

- [x] **M16 Web 监控界面**（12-24）：qengine 同款监控面板上线 :12350（`webui/i-m16-webui.py`，`dashboard.html` 一行未改，SSE 2Hz，`/metrics`+`/slots`+`/props`+NVML）；数据 bug 三轮修复（recent 恒空、tok/s 10^9 量级、prefill_tps 轮询差分采不到快 prefill）后两表同源同值（200K 全量：两表 prefill 3570.4，引擎 timings 3589）。报告 `GLIMMER-TP2-WEBUI.md`
- [x] **M15 上生产**（12-24）：tp2-upstream 二进制（llama-server md5 e170df2d…）+ INT4-Q4_K + 官方 Meta 草稿 A + batch 2048/ub 4096 + `--spec-draft-n-ubatch 512` + `-c 1258291` + M5/M8/M9 全开；核验全过（200K prefill 3654.8、500K 复用命中 second cache_n=496046/0.2s、视觉、conc4 99.0）；回滚物 `bin.prev-20261224`。报告 `GLIMMER-TP2-PROD-FINAL.md`
- [x] **M14 草稿 n_ubatch 扫描**（12-23）：零影响（草稿一次只处理 16 token）；唯一收益省显存约 1G；主人拍板生产设 512。报告 `GLIMMER-TP2-DRAFT-UBATCH.md`
- [x] **M13 prefill 批大小扫描**（12-23）：1M ctx 下 batch 3072 OOM；524288 下更大批反而更慢（-2.1% ~ -4.2%），长 prompt prefill 是 memory-bound；维持 2048/4096。报告 `GLIMMER-TP2-BATCH-SCAN.md`
- [x] **M12 模型与草稿选型**（12-23）：主模型定版 INT4-Q4_K（UD-Q4_K_XL 功能全过但 200K prefill 慢 11%）；草稿定版官方 Meta INT4（对 unsloth Q4_K_M：bench9 +5.2%、20 prompt 中位 +8.6%）；M12b「UD 未转 Q4_U」证据链有缺陷（日志 verbosity 不够），不影响决策。报告 `GLIMMER-TP2-MODEL-Q8-EVAL.md`/`-UDQ4-SLOW.md`/`-DRAFT-CMP.md`
- [x] **M11 升级上游 master**（12-23）：分支 `tp2-upstream`（基于 upstream/master 15dd768），TP2 全部 16 commit 逐个 cherry-pick，仅 4 处冲突；构建 383/383；冒烟全过。未 push（须主人确认）。报告 `GLIMMER-TP2-UPSTREAM.md`
- [x] **M9 多模态 cache_reuse + 强制同槽**（12-23 完成，12-24 随 M15 上线；分支 `tp2-cache`，3 文件 +128/-15）
  - 多模态下启用前缀复用：图像占位符按 chunk id 参与匹配、图像段 KV 强制重算、`has_mtmd` 改请求级（`GLIMMER_MM_CACHE_REUSE`）
  - 强制同槽 + 等待让出：同前缀连续请求必须同槽，槽位被占则排队等待占用者让出，不换槽不重算；防死锁兜底；不同前缀不串行化（`GLIMMER_SLOT_STICKY`）
  - 验证全过：三场景正确性、强制同槽、占用者让出后同槽继续、**500K 同前缀连续两次 109.7s → 5.9s（18.5×）**、R5 四轮不衰减
  - 已知限制：短前缀（< checkpoint spacing 8192）KV 复用不完整（hybrid SWA + context checkpoint 位置约束）；M9 的 `n_cache_reuse` 分块平移在 M-RoPE 上不可用，实际生效的是整段前缀恢复（见 M10 结案）
  - 报告 `GLIMMER-TP2-CACHERUSE.md`；需求依据 `LONG-CONTEXT-CACHE-REQUIREMENTS.md`
- [x] **M8 两卡调优**（12-23）：批大小 1536→2048 采纳（bench9 +4.3%、conc4 +9.8%、显存 +1.7G/卡），已上线；ATTN_W8 与树生长阈值放弃
- [x] **M7 老数字对照重测**（12-23）：259.5/4047 出处钉死（tune-r2/r3，np1、K8V8、262144）；两卡比老数字 decode +21%、prefill +18%；K8V4 单流略快但 conc4 -31%
- [x] **M6/M6b/M6c 上游 PR 注释整改**（12-22）：非 ASCII=0、硬换行=0；新 PR #35528 OPEN、RFC issue #35526
- [x] **M5 树模式自动 solo**（12-22）：分支 tp2-tree 8289650，单请求生成时自动启用树（228 vs 172 tok/s，1.33×）；已随 M15 在生产开启
- [x] **M12（旧编号）树模式自动 solo 的生产切换确认**：已由 M5 完成并随 M15 上线，并入上条
- [x] **M4/M4b 上线前功能门**（12-22）：干净构建、1M 上下文、视觉、slot 落盘、cache-ram、并发、30 分钟压力全过
- [x] **两卡 TP2 生产切换**（12-22 13:24）：1M + mmproj@CUDA1，GPU0/1 各 19G，核验全过
- [x] **公平口径最终验收**（12-22）：decode 中位 1.19×、ms/步快 15–17%、200K prefill 1.31×
- [x] **no-recompute 改造验收补录（12-27 核对 12-25 第二轮实验日志 `norecompute-exp/exp.log`）**：记忆里一直是「结果未知，接手先查」。5 条判据全过——①`[no-recompute]` 日志出现（10 行，`restored after force-evicting idle residues`）；②13 次 `failed to find … available cells` 之后全部由强制驱逐救回，零次跟大 prefill；③R1 起 9 次 prompt eval 均为 3589~3658 tok 纯增量；④>10 万 tok 的 prompt eval 恰 3 次（三会话冷启动 21.7 万）；⑤三轮跑完无死锁（`EXPERIMENT_DONE`）。生产实证（12-27，按「最后一次启动」切分日志核对）：现行进程启动以来 `failed to find` 0 次、E 级 0 条；task 1484377 复用槽位前先把 461846 token 残留归档、未丢弃（归档语义生效——但这次归档耗时 9.6s 且本不该由这个 157 token 的小请求触发，见 M33）。**量具教训**：生产日志是追加的，12-26 中午以来含 19 次启动；E 级/失败类统计必须先按最后一次 `llama_server: initializing` 切分再数，否则会把旧进程的 7 条 E（#6 恢复失败 3 条、#17 gdb 调试启动 OOM 4 条）算到现行进程头上

## 五、理论极限分析（12-24，主人问「prefill 为什么比较低」）

- 报告 `GLIMMER-TP2-THEORETICAL-LIMIT.md`（服务器+本地）。**推翻性发现：Muse Glimmer 是 dense 模型不是 MoE**（GGUF 无 n_expert、nsys 无路由算子）——52 层（13 full-attn + 39 SWA 窗口 2048）、n_embd 6656、总参数 ~25.1B（与 INT4 15.686GB 吻合）。
- **decode：效率 ~97-100%，已贴物理极限**。dense 每 token 必读全部权重 15.7GB（TP2 每卡 7.85GB ÷ 有效 806GB/s = 9.73ms/步），spec ×4.1 token → 理论 ~340 tok/s，实测 331-348。长上下文 decode 199（200K 与 590K 相同）→ 瓶颈是 spec 接受率下降而非 KV 读。decode 剩余空间只有「更激进量化」或「更好的草稿模型」。
- **prefill 200K：算力利用率 ~62%**（纸面 5900 = INT4 GEMM 36µs + FP16 attention 133µs 每 token；实测 3648）；**590K：~91%**（attention O(n²) 主导、固定开销占比小）。**561ms/批构成**：TP all-reduce 46.5%（nccl 23.8GB/s ≈ PCIe Gen4 有效上限 88%，104 次/批 119ms）+ flash-attn 44.1%（170 TFLOPS ≈ 4090 FP16 spec 165 → **已满算力**）+ dtype convert 3.8% + **INT4 GEMM 仅 3.1%** + 其它零头。**prefill 不是带宽受限（权重读仅 9.7ms/批），瓶颈是 PCIe 通信与 13 层 full-attn 的 O(n²)**。
- **可挖空间**：① async-TP 把 119ms/批通信藏进计算重叠（理论 +21%）② 消除每批 14.8% 真空闲——mask GPU 生成/B0 并行填充（+8-15%）③ dtype convert 通信直接用 half（+2-3%）→ **200K 有望 3648 → ~4300-4800 tok/s**（推算待实测）。**长上下文（590K）已 91%，attention 已满算力，引擎侧无空间**（只能靠架构减 full-attn 层）。**⚠️ 12-27 更正（M31 第六轮）：「170 TFLOPS 已满算力」只是 FP16+FP32 累加口径的上限——本卡实测 FP8 Tensor Core 345 TFLOPS、INT8 691 TOPS，且 FA kernel 内 Tensor 管线活跃度仅 56%、占用率 14%；「引擎侧无空间」不成立，空间见第二节 M31 第六轮/M32。**
- 长上下文 decode 199 与 prefill 2172 的衰减都符合理论曲线；39 层 SWA 是该模型长上下文可扩展性的关键设计。

## 六、需求文档

- `LONG-CONTEXT-CACHE-REQUIREMENTS.md`：长上下文引擎的提示词缓存与槽位调度要求（最高原则：最大化复用、完全避免全量重算；R1 多模态前缀复用、R2 强制同槽、R3 可观测、R4 验收口径、R5 缓存不得无故丢弃；**R6 冷大请求独占调度、R7 KV pool 按请求大小布局**——12-24 新增）

- [x] **M22 首请求预热上线（12-25，PID 1760588）**：speculative 初始化后主动 `sched_reserve()` 把 ~4.7s 的整块 free+realloc 挪到加载阶段（生产日志 `M22 prewarm: compute buffers reserved, took 6108.65 ms`）；首请求延迟 16.87→13.36s（省 3.5s）；env `GLIMMER_M22_PREWARM` 默认开。来源钉死：4916 MiB = `attn_inp_kq_mask` 按全上下文预留图构建（n_ctx_seq×2048×f16）；重复分配根因 = DFlash init 无条件置 `sched_need_reserve`。报告 `GLIMMER-TP2-M22-DIAG.md`；上游 PR 不提（重复分配是上游通用问题，改法是我们的 TP2 场景，暂不提）
