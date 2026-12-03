# 真实站源首帧与字段连续性 — 诊断计划

**Goal:** 定位真实日志98.7/138.8ms首构建与ready后36→12→36的可证伪原因，而非用合成测试通过代替实际结果。
**Architecture:** 两条独立只读审计（首帧同步/布局工作；元数据清理与代际）先产出最小探针/正确测试路径。Lead负责同一详情页诊断接口，必要时仅添加有界、脱敏、可关的耗时与失效原因记录；之后依据实际证据实施最小修复。
**Tech Stack:** Puro webhtv Flutter3.47.5/Dart3.13.4 Windows；所有SDK串行由Lead执行。
**Spec:** 用户2026-12-03T16:44真实日志；保持既有UI/播放/站源身份/历史/收藏/设置与共享缓存，不访问真实内网/外部站源。

## 核实事实
- [x] 现场源码与上轮final匹配；dev1 app.so1326D586…；当前仅beta旧产物运行。提供日志未附SHA，暂不指定版本。
- [x] 两个首次FrameTiming分别98.7/138.8ms，raster都3.5ms；请求起点在shell之后，不能归因网络。
- [x] 4426.7ms total主要4415.5ms vsync overhead，build6.2ms，不能误作Dart执行4.4s。

## 执行
- [x] 首帧只读审计：优先真实cross-source/history/数据库/UI初次布局，给出最小分段和本地正确复现seam。
- [x] 连续性只读审计：区分身份/提供方/TMDB投影/字段输入/路由离开变化，给出清理原因记录的最小delta及严格ready阶段控制。
- [x] Lead冻结诊断seam/测试，渲染阶段归属审查修正；交付5B053F7A…诊断Release，启用real-source-v1标识，未发真实站源请求。
- [x] 权威runtime未使用fallback引起36→12路径actualRED→62GREEN，独立代码审查通过；53风险/524pass+平台skip、全analyze、native诊断合同、最终payload/source/AOT/隔离binary核验。
- [ ] 用户真实98.7/138.8ms首帧与其每次撤图的原因仍待诊断版新日志；本轮不声称已经定位或修复全部。

## 边界
禁止用新debounce/cachepurge掩盖问题、放宽阈值伪造100ms复现、关闭真实更新、改动用户DB或在日志里输出URL/token/原始payload。所有新任务attemptcap3累计，检查commands无限但childSDK/应用/网络0。
