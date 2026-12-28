# Muse Glimmer 1.5 双卡 TP2 生产（wannagoxuf）

- 引擎源码：分支 `tp2-ftl-archive`（现役 commit 1fee34668：M33 短请求守卫 + M34 盘缓存签名稳定契约 + M35 盘查找同前缀取更短条目）
- 本分支 `prod-config`：生产参数配置与启动/构建/部署脚本 + 测试工具 + 实测取证，与源码分支配套
- 生产唯一入口：`/D/home/wannago/work/glimmer-prod/`（env.sh 唯一配置源；ctl.sh start/stop/restart/status/verify/features；build.sh 构建自检；deploy.sh 部署归档）
- 关键配置（env.sh）：GLIMMER_CTX=1460000（12-28 实测上限，每 cell ~8.26 KiB/卡）、GLIMMER_STICKY_GUARD=1（M33）、GLIMMER_DISK_COMPAT_EXTRA 四个历史签名（M34）
- 文档：REQUIREMENTS-TP2.md（全部 M 编号条目的实证与决策记录）
