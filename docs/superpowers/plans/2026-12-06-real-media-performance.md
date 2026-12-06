# 真实媒体库与播放性能测量任务书

## 范围与决策

- 用户选择：使用本机现有媒体库与片源的隔离副本；原资料不写入，对外隐藏标题、地址和凭据。此次只测量，不优化生产行为、不启用 Linux 关闭引擎候选补丁。
- 平台：本机 Linux x64 的原生 Flutter profile AOT；私有 Xvfb/DBus/HOME/XDG，1280×800、1×、固定主题；明确记录软件渲染与 QEMU/共享后台负载边界，不冒称实体 GPU、release 或完整端到端认证。
- 拓扑：Hybrid。Lead 冻结快照、安全和输出契约；两个只读检查核实生产库/播放器入口；后续单一原生探针执行者拥有耦合实现，所有构建和测量串行；Lead 独立审查与复跑。
- 原有未提交 HIG、Linux 修复和其他工作全部保留，不提交、不清理别人的产物。

## 已验证输入与接口

Evidence root: `.superpowers/sdd/2026-12-06-real-media-performance/`（已 git-ignore）。

- Lead 已复制 8 个资料文件到 `private/snapshot/{config,data}/webhtv-pc`，目录 mode 0700、文件 0600；复制前后原始文件 SHA256 一致，复制库 `integrity_check=ok`。原资料不能被任何探针打开为可写库。
- 快照有 history=213、favorites=4、configs=28、config_sites=1598；不扩增记录伪造真实负载。原件 hashes 只在 private 中保存；源码基线 2042 个文件在 `lead/baseline-source-hashes.json`。
- 每次测量从 snapshot 建立新的运行副本；snapshot 不作为应用运行目录。`AppPaths.resolve` 支持四个 XDG 根目录（`apps/desktop-flutter/lib/services/app_paths.dart:37`）；完整壳可用 `WebHtvApp(stateFactory:)`（`lib/ui/app.dart:230`）。
- 原生播放器必须使用真实 `PlayerPage` 和真实 resolver；历史条目的目标不是可以直接当媒体 URL 的保证（`lib/ui/history_cross_source.dart:166`）。媒体原始进度从真实 Video/VideoController/Player 取得，不能使用乐观 UI seek 位置。
- `player_controller.dart:1473` 的 MPV firstFrame 实为 position>0 代理，不得写为精确首帧上屏。Flutter FrameTiming 不是视频 FPS/解码丢帧。

## 测量契约

1. 安全：工作副本禁用自动同步/上传、自动更新与非场景后台服务；保留原始播放行为相关设置。变化逐项记录。非必要不加载账号认证；不能关闭错误以美化结果。禁止用户 display :0、宿主 DBus、原应用实例和系统/共享 SDK 改动。
2. 数据：报告总记录数、生产页实际加载数、可见条目数/滚动范围、海报请求成功与失败计数（可获得时）。不要从数据库总量推断页面实际渲染量。真实网络失败是结果，不换成空数据或本地伪造媒体。
3. 媒体库：启动/数据读取与首次页面 frame 边界分开；真实历史、收藏与当前源浏览可用部分；测滚动和必要的页切换。默认 2 warmups + 7 measured runs；固定 viewport、主题、数据顺序。没有可滚动范围的场景标 N/A。
4. 播放：最多 3 个有原来源上下文的真实历史候选逐一尝试；来源解析与播放器页面阶段分别计时；每候选超时有界。选定一个可播放代表样本后默认 1 warmup + 3 measured runs，每次连续至少 20 秒原始进度观测，并测一次生产 seek 恢复。候选选择偏差、分辨率/编码（若真实可观测）、缓冲/错误、原始 position 推进必须保留。
5. 指标：每阶段 raw samples + median/p95/max + 样本数；Flutter build/raster/totalSpan 和 >16.67ms 计数仅表示 60Hz 参考阈值。CPU 为进程及其实际归属子进程、注明单核=100%口径；RSS 与采样间隔。播放首帧若仅代理必须命名 progress proxy；未验证的 dropped-frame/backend 属性值为 unavailable，不写 0。
6. 退出：正常页面 dispose/窗口关闭优先；超时终止只针对自有进程组，属于失败样本。原始 stderr 私有保存，旧 Linux 关闭诊断与播放错误分开计数，不屏蔽。run-02/03/04 均记录 dispose complete 后 -6；仅库复跑返回 0 但仍有 GLib critical。用户已明确选择继续完成测量并把关闭验收单列失败，本轮不修改生产关闭路径。
7. 产物：可复跑工具源/命令、私有原始日志、脱敏数值 JSON、环境/构建 provenance、运行截图（含私人内容不进公开报告）、失败/排除样本及限制。所有计算可从 raw samples 独立重算。

## 任务及预算

| 任务 | Boundary | 状态 / runs | 验收与证据 |
|---|---|---|---|
| 媒体库可行性 | 生产源码只读 | ready / Lead 接受可行性，1/3 | 真实页面 API、资料读取、后台服务与指标边界，file:line |
| 播放可行性 | 生产源码及 media_kit 依赖只读 | ready，1/3；Lead 已核对主要句柄与代理语义 | resolver、真实 PlayerPage、原始流、seek、统计能力限制 |
| Lead 快照/共享契约 | 此任务书、evidence/lead、evidence/private/snapshot | 已完成，run 1 | 数据完整性、原件/源码 hashes、环境清单 |
| 原生探针 | tool/real_media_perf（最多8个源文件）；profile/.dart_tool/ephemeral 标准生成物，插件注册文件内容不变；evidence/private/probe | run 1/3 干净 hand_back（构建生成目录边界）；run 2/3 有效初步证据，退回 Browse 与统计口径；run 3/3 交付，Lead 接受测量证据，关闭不通过 | 无生产文件改动，可运行，原生实测、raw samples、可复跑、失败诚实保留 |
| Lead 验收与报告 | docs/testing/real-media-performance-2026-12-06.md、evidence/lead | Lead review run 2：完整 run-04 复算、同包 lead-library-01 复跑、保护文件指纹与工具测试通过；报告 run 1 | [性能基线](../../testing/real-media-performance-2026-12-06.md)；关闭失败按用户选择单列，不改生产关闭路径 |

实施 brief 每次最多 3 runs；文件上限和命令/测试预算在实施 brief 单独冻结。不得把只读可行性结果当作完成测量。新的边界问题立即 hand_back。

## 当前限制

本机 QEMU Virtual CPU、10 logical CPUs、约 11.2 GiB RAM，建档时 MemAvailable 约 3.2 GiB、磁盘约 13 GiB；已有宿主后台负载。不可主动停止宿主程序制造低负载。完整 Flutter 引擎重编不是本任务，已有 profile cache 可用于应用 AOT 探针。运行时 renderer 与实际可播放性需实测确认。
