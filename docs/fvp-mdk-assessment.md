# FVP 与 MDK 选型及网络速率数据边界

## 建议

保留 MPV / MDK 两个用户可选核心。不要再把 FVP 作为第三核心，也不要用 FVP“替换”MDK：当前生产 MDK 实现已经通过 FVP 的低层 Dart 接口调用 libmdk。切换为 FVP 的 video_player 入口只是更换同一原生核心的适配层，不增加独立解码能力；本轮不改依赖或迁移适配层。

## 仓库事实与固定版本

- `pubspec.yaml` 与 `pubspec.lock`：FVP 0.40.0；`lib/services/mdk/mdk_engine.dart` 导入 `package:fvp/mdk.dart` 并创建 `fvp.Player()`。上述路径均相对 `apps/desktop-flutter/`。
- `scripts/mdk-sdk.lock.json`：原生 SDK 0.39.0，tag v0.39.0，tag commit `3c3a03646ca2c51a8969bcea9f81cbecce0770df`；下载资产与 SHA-256 锁定。
- 本机发行包 `include/mdk/c/global.h` 版本为 0.39.0；本次加载的 bundle 库字符串为 `MDK 0.39.0 (git eed59da)`。原生部署、许可证和锁定机制另见 [MDK runtime](mdk-runtime.md)。

## 为什么 MDK 直连曾不显示网速

原有 `PlayerController.sampleNetworkRate()` 有两条来源：应用内 LocalProxyServer 的真实上游 `receivedBytes` 增量，以及 MPV NativePlayer 的 `demuxer-cache-state/raw-input-rate`（失败回退 `cache-speed`）。MdkPlatformPlayer 不是 NativePlayer，因此没有本应用代理快照时返回 `null`。

应用内代理的计数链与核心无关；MDK 经有效 `/p/<token>/` 代理时已有流量来源。其他回环代理、JVM 代理、远程直连不自动拥有这份快照。因此不能将问题概括为“所有 MDK 播放都无法测速”。

## 上游字段的文档与实测冲突

FVP 作者在官方 [issue #240 的回复](https://github.com/wang-bin/fvp/issues/240#issuecomment-2798518943)（2025-04-12）写道：

> controller.getMediaInfo()?.bitRate, the value is read from container before stream open, and is the current download speed when playing

FVP 0.40.0 `lib/src/media_info.dart` 的 MediaInfo.bitRate 文档、原生 MDK 0.39.0 发行包 `include/mdk/MediaInfo.h` 的 MediaInfo.bit_rate 注释也说明该语义随状态变化。FVP 的 Player.mediaInfo 每次调用原生接口并生成新的 Dart 对象，不能用反复读取准备阶段快照代替 fresh 调用。

此前 Linux 原生受控 HTTP 实测显示：**该字段可作为原生下载速度估计，但不保证无传输时即时归零**：

| 阶段 | 实际发送速率 B/s | fresh bit_rate 中位数 | 观察 |
| --- | ---: | ---: | --- |
| 快速播放 | 约 500,580 | 4,338,365 | 约 8.67 倍，支持 bits/s 而非 bytes/s |
| 降速播放 | 约 131,036 | 1,154,442.5 | 约 8.81 倍，仍有估值窗口误差 |
| 服务端停流 | **0** | **1,969,732** | **6 秒、12 拍零发送时，字段仍为同一旧正值** |
| 暂停但仍下载 | 约 258,701 | 2,213,442 | 暂停不意味着传输为零 |
| 播放器停止 | **0** | **2,058,882** | 停止后仍保留旧值 |

统计表的速率/中位数窗口去除各阶段前两拍；停流反例覆盖整个 12 拍。探针每 500 ms fresh 调用 libmdk C ABI 的媒体信息接口。停流时仍为 Playing，媒体状态始终为 292（Loaded | Prepared | Buffered），缓存播放继续，缓冲由约 51.2 秒降至 45.7 秒，未出现 Stalled/Buffering/End。**以这些状态门控不能排除陈旧值**；“相同 N 拍就归零”也会误判稳定的真实速率，不予采用。

本次直接运行锁定 libmdk，并非真实 Flutter/FVP 插件进程。FVP getter 直通原生字段的源码事实说明问题不必由 Dart 缓存引起，但不能据此宣称已完成 Flutter 端到端验收。未捕获 prepare 回调瞬间的容器码率，不将该瞬间的文档语义误写为实测结论。

## 当前实现来源与边界

用户最新要求只显示下载速度，撤回为测速增加的代理与白名单方案。

- MDK 每次采样读取 fresh `mediaInfo.bitRate` 并除以 8，作为引擎报告的下载速度显示；不再因为网速切换到代理。
- 复用原有 `Future<double?>`、bytes/s 单位和屏显刷新周期。不可用/无效值返回 `null`，合法的 0 保持为 0。
- 仅在已打开的网络媒体上下文使用该值；本地文件、未打开/已停止时不把容器码率当网速。暂停不必然停止下载。
- 上述原生停流滞留是已知限制；不通过连续相同值、缓冲差分或播放状态猜测归零。
- MPV 和既有代理计数功能保留，但删除测速专用强制代理、可信服务设置、授权撤销及自定义连接实现。
- 使用时只需在播放器的屏显中开启“网速”，不需要添加可信服务或改播放地址。


## 实测证据与验证范围

本机可复现原生产物位于 ignored 目录 `apps/desktop-flutter/build/mdk-rate-probe/`：

- `mdk-rate-native-probe.c` / `mdk-rate-native-probe.py`：C ABI 采样与受控 HTTP 服务。
- `mdk-rate-native-rows.json`：102 个结构化样本；`mdk-rate-native-probe.log`：阶段和每拍记录。
- 同目录二进制和 240 秒循环 MP4 为临时验证资源，不属于跟踪文件。原生编译与约 51 秒运行均退出 0；Python 探针含当前工作树绝对路径，迁移后需调整。

原生反例确认范围是 **Linux、FVP 0.40.0 对应 libmdk 0.39.0**。Windows/macOS 未运行，不能声称三平台原生实测通过。Linux 原生应用进程冒烟已通过：integration_test/mdk_native_smoke_test.dart 的 2 项测试验证本地 MP4 播放前进、暂停冻结、seek，以及代理形态 HLS（无后缀分片、206、两层 master）prepare/播放。日志 /tmp/lead-mdk-native-smoke-final.log。运行复用既有 Linux sysroot、.local/mpv 真实库及本地 bundle 安装前缀；没有新增依赖或修改构建源码。此冒烟不是 UI 双核心切换端到端测试，也不扩展为 Windows/macOS 结论。这是本次简化前的历史冒烟证据；原生速率接线、撤回与核心切换的本轮验收另记录于 [实现计划](superpowers/plans/2026-12-05-player-core-switch-network-rate.md)。

## 一手来源

1. [FVP 固定版本 0.40.0](https://pub.dev/packages/fvp/versions/0.40.0)；源码包中的 `lib/src/media_info.dart`、`lib/src/player.dart`。
2. [FVP 作者关于 download speed 的回复](https://github.com/wang-bin/fvp/issues/240#issuecomment-2798518943)；结论须结合上述原生陈旧值反例阅读。
3. [MDK 0.39.0 release](https://github.com/wang-bin/mdk-sdk/releases/tag/v0.39.0)；发行包中的 `include/mdk/MediaInfo.h` 与 `include/mdk/c/global.h`。Git 仓库对应 commit 的同名头文件 URL 不可用，不将该 404 当作证据。
4. [MDK Player API 文档](https://github.com/wang-bin/mdk-sdk/wiki/Player-APIs)：`buffered(bytes)` 是缓存存量，而非累计网络接收字节。
