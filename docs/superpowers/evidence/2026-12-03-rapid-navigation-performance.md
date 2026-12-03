# 快速导航、详情工作量与资源安全 — 最终证据

## 本轮范围

保持既有布局、文案、播放、站源身份、历史、收藏与设置。实际只改两个生产文件：
- `apps/desktop-flutter/lib/ui/browse_pages.dart`：首次加载只在当前路由执行，覆盖后返回只补一次；同作品刷新不先撤回照片，身份/策略变化立即清理。
- `apps/desktop-flutter/lib/ui/detail_metadata_projection.dart`：只比较展示模型消费的数据，有界快照复用；溢出/深层输入保守后备，防止新模型身份引发元数据请求反馈。
TMDB/AppState/服务接口与共享会话所有权未移动，不因页面离开销毁共享缓存。保留历史累积修改；没有提交/推送。

## 实际 RED → GREEN

| 真实失败模式 | 优化前实测 | 最终控制 |
|---|---|---|
| 保留大详情首构建重复转换 | 512 人演职员表、来源尚未发请求，转换计数 1（期待 0） | 转换 0，实际访问 ≤2048 行；脏通知重建也有上限 |
| postframe 前被替换还发来源请求 | 旧作品请求 [a]（期待空） | widget 与原生均变为 0 |
| 同作品 ready 刷新先撤回已解析照片 | 新 remarks/嵌套值已到 resolver，但结果被阻塞，真实照片由 36 退到 12 | 旧 36 保留至当前结果返回并替换；真身份/策略变化仍清理 |
| 暂时覆盖后返回不加载 | 仍挂载页面返回当前后请求为空 | 覆盖时 0、返回恰好 1 |
| 快照/指纹无法保留导致不断解析 | 超长 source/TMDB 简介、1200/5000 cast、65 层辅助 JSON 固定帧内重复请求 | 稳定墙与请求；真字段/策略变化仍重解 |

最终定向组 `rapid-resolver-inputs-green.log`：**61 passed / exit 0**。包含 5 类溢出、覆盖/替换/pop、迟到来源/TMDB/元数据/图像结果、策略清理及字段连续性。
永久 runtime 变更控制验证 65 集与另一个 3 集用例；原生输入为 120 集，不冒充永久 120 集变更测试。无法安全比较的辅助原始数据在真实通知时保守重解，不宣称任意深度输入 O(1) 或零转换。

## 原生 Profile 与视觉证据

Puro webhtv，Windows Profile，实际客户区 **1280×720 / DPR1 / dark**。固定诊断 `240e50886c00fa19f5da75e0d69d23016ed7693f89a8902ffed386c2e2c969a6`，固定输入 `cd47b004db8491f32038f5502ede75862e305715552a1e9a147dd44aeafe920c`。
212 个合成 type1 站点、实际 Home 分页至 120 候选、120 集/线路 ×3。全程本地合成数据，不访问用户真实站源。每次 37 有序窗口、17 清理判据全 true、未知外连 0。

最终紧邻 **Before control3 → After final6**：

| 原生首构建 ms | Before | After |
|---|---:|---:|
| 首次详情路由（不是冷进程） | 20.816 | 23.913 |
| 暖 1 | 36.585 | 36.455 |
| 暖 2 | 56.637 | 48.512 |
| 暖 3 | 38.458 | 34.233 |
| 暖中位数 | **38.458** | **36.455** |

这一对暖中位数约 -5.2%，但多轮波动明显，不足以宣称稳定或真实站源收益。最初 Before control1 暖中位 34.043；被拒收全量扫描方案 46.809；后续中间候选 32.919、36.575、41.615；另一紧邻候选 34.976→47.963。全部结果保留，未挑最快一次。最终普通输入请求键全量哈希已合并为有界快照。
**用户日志约 100 ms 的首构建未在本地复现，不能声称解决。**
原生照片输入实际为 6 TMDB /30 合并，不是用户 12/36；36→12 的准确缺陷由真实 widget 状态链复现，不混作原生复现。
6 对同场景 PNG 中 Home、ready、lower、return 四对像素完全一致；其余为路由淡入及 spinner 阶段差异，Lead 已视觉检查。截图不是 exact-first-frame；实际 first_build 由生产帧号与 FrameTiming 配对。
所有 build/layout/paint flags OFF；没获取 CPU 表或原始 Timeline。临时 Stopwatch 诊断测得普通暖 projection 约100µs、元数据请求键3–5ms，已移除，不计入最终 A/B。Engine 与 Dart 时钟不混减，不汇总跨线程 inclusive 时间。

证据：`.local/perf-followup/rapid-navigation-before-control3/`、`rapid-navigation-after-final6/`、`rapid-navigation-final-paired-comparison2.json`；`.superpowers/sdd/2026-12-03-rapid-navigation-performance/native-final-pair.json`；配对图 `rapid-navigation-before-after-final6-contact.png`。

## 资源、回归、构建

- 实际 Shell/Detail/Live/Settings 连续六轮、旧 binding 异步 pop、迟到 Live 结果、Home 图片检查与监听器释放、缓存返回控制通过。
- 最终 47 文件风险组 **448 passed / 1 既有 Linux-only skip / exit 0**；运行前后最终源指纹无漂移。
- 全工程 Flutter analyze **No issues / exit 0**；git diff --check **exit 0**。
- Windows Release **build exit 0**；13 项载荷逐项哈希匹配；app.so 与构建缓存 AOT 匹配；19 项源码/测试/诊断指纹匹配。
- Python ZIP 离线核验 723 文件/10 包；libmpv v0.42.0-38-gbcde6b93c 指纹通过。
- 实际 Release 隔离资料库与回环源导航通过：Home→Live→Home→Detail（重复）→Settings→Home，标题/简介/设置控制正确，0 播放请求，自建窗口关窗 exit0。
- beta 按完整路径保留；没有终止其他工作区进程。

实际发布二进制背景豆瓣/热榜尝试由隔离代理拒绝 CONNECT（movie.douban.com、api.web.360kan.com），没有实际外部 HTTP。第二诊断运行6次，与此前Before5050FD6D隔离运行6次相同。它是既有背景任务的隔离阻断，不冒充实际二进制“无外连尝试”；Profile未知外连0是受控客户端场景。
既有 webview_windows CMake CMP0175 警告仍在，构建成功，未扩大范围修改依赖。

## 最终产物

入口：`apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe`。业务版本以 **data/app.so** 为准，不以 exe 时间为准。
- **SHA256：1326D5866F126237EB53B59F5B38FFB2197A70D5CA77EC7090303896A1C2B790**
- **22,070,152 bytes**
- 清单：`.local/perf-followup/rapid-navigation-final-artifact.json`
- 实际运行：`.local/perf-followup/rapid-navigation-release-native/runs/after-1326D5866F12-phkvb6oa/result.json`

完整阶段/失败/返修证据保留在 `.superpowers/sdd/2026-12-03-rapid-navigation-performance/` 的 review、三轮 spec/quality 报告及 evidence-stage-ledger。未记录 Session 子任务模型白名单，子任务沿用会话路由。最终 Lead 裁决不以子任务完成通知代替验收。
