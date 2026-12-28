# Muse Glimmer Engine — Muse Glimmer 1.5 专用推理加速引擎

基于 llama.cpp 的 fork，为 **Muse Glimmer 1.5 30B**（交错滑动窗口注意力 ISWA + DFlash-2 投机解码）在 **2× RTX 4090（张量并行 TP2）** 上做的专用加速与生产化改造。当前分支 `master` 即生产现役版本。

## 实测性能

生产配置：2× RTX 4090 24G，TP2，INT4-Q4_K 权重，KV q8_0，DFlash-2 投机解码，统一 KV 池 146 万 cell。

| 场景 | 实测 | 说明 |
|---|---|---|
| Prefill（冷跑） | **3,655 tok/s** | 200K token prompt 全量计算 |
| Prefill（会话增量续写） | 1,942 tok/s | 47 万 token 会话续写，只算新增的 1.5 万 token |
| Decode（长输出） | **289 tok/s** | 单请求连续生成 2.1 万 token（生产日志实测） |
| Decode（50 万上下文） | 173–191 tok/s | 大上下文场景（优化后） |
| 同会话续写 | **只算新增 token** | 47 万 token 会话下一轮仅计算 724 个新 token（zero-copy 原地续算） |
| 重启恢复 | 47 万 token / 7.6 s | 盘缓存直接恢复，含 1.5 万增量 prefill，零重算 |
| 全命中首字延迟 | ~1.5 s | 前缀全命中后的 TTFT（250K 上下文） |

任何情况下不做全量重算是本引擎的硬性设计约束：换槽、缓存淘汰、重启恢复三条路径都保证「没变的块复用、放不下就等待或先归档再驱逐」。

## 关键优化（相对上游 llama.cpp）

- **no-recompute 等待制**：池满/抢占/恢复失败的路径一律等待或先归档再驱逐，杜绝全量重算兜底
- **zero-copy 槽复用**：同前缀请求原地续算；跨会话借用前先把残留归档到盘缓存
- **M33 短请求守卫**：异源小请求不再误借带大残留的槽（开工延迟 8.3 s → 0.27 s）
- **M34 稳定盘缓存签名**：签名只依赖影响 KV 数值的配置（模型/KV 类型/rope 等），引擎代码升级不再作废盘缓存；历史签名通过白名单继续可读
- **M35 盘缓存条目选择**：公共前缀相同时取更短条目——滑动窗口模型下「缓存条目比请求长」会物理缺 KV 而全量重算（实测 301 s → 4.5 s）
- **M28 归档/恢复提速**：窄行 KV 整块传输 + 状态缓冲大页（借时归档 3.3 s → 0.32 s）
- M22 compute 预热、M25 设备端 attention mask、M31 草稿注入流水（DRAFTOPT）
- ISWA 双池 KV 管理（13 全注意力层全量池 + 39 滑动窗口层窗口池）、统一 KV 池按真实容量准入（backfill / kv-reserve 门）

## 分支导航

- `master` — 生产现役版本（与生产二进制 manifest 的 commit 一致）
- `prod-config` — 生产参数配置（env.sh 唯一配置源）与启动/构建/部署脚本（ctl.sh / build.sh / deploy.sh）、测试工具与实测取证
- `tp2-*` — 各优化方向的历史实验分支；`no-recompute` 为早期独立实现

## 生产部署

```bash
# 唯一入口（详见 prod-config 分支）
bash build.sh            # 构建 + 自检（NCCL/功能符号/开关名单/库路径）
bash ctl.sh start        # 启动（优雅停止：bash ctl.sh stop，会自动落盘全部会话）
bash ctl.sh verify       # 核验运行实例与 env.sh 逐项一致
```

配置写在 `env.sh`（唯一配置源），包括：上下文池大小、投机解码树参数、归档/守卫/回填等全部开关，每个开关注明来历与回滚方法。

---
上游 llama.cpp 的说明见其[官方仓库](https://github.com/ggml-org/llama.cpp)。本 fork 的任务实证与决策记录见 `prod-config` 分支的 `REQUIREMENTS-TP2.md`。
