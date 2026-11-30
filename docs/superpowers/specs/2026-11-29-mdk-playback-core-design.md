# MDK 播放核心设计

## Goal and settled decisions
新增可实际播放的 MDK 核心，保留 MPV 默认值和既有播放流程。用户提供的 UZN Windows v1.9.0 仅有 mpv 静态证据，不能作为 MDK 实现来源；MDK 使用官方 fvp 0.40.0 的 package:fvp/mdk.dart。

- Settled: Windows 优先，Linux 保持可构建；在播放参数选择 MPV / MDK，稳定保存 playbackCore=mpv|mdk；旧配置与非法值回落 MPV。
- Assumed: 核心选择在重新打开播放器后生效，不在播放中偷偷替换引擎；设置必须说明生效时机。
- Ruled out: 改写全部控制器为 video_player 或自建 C++ MDK bridge，都会重复既有控制/生命周期逻辑；使用 media-kit 的真实 PlatformPlayer seam。
- Completion: MDK 真机 MP4/HLS/带 Header 播放、首帧、暂停/seek/续播、音量倍速和轨道检查；设置持久化与 MPV 风险相关回归通过；完整 Windows 构建含 MDK 运行库。

## Architecture
Hybrid: Lead 先实现核心枚举、PlayerOptions 完整值语义和纹理后端 interface，再并行委派 MDK adapter、设置 UI、SDK 构建部署。Lead 最后接线 PlayerController / PlayerPage 并独立验收。

现有 Player(platformPlayer:) 接收 PlatformPlayer；MDK adapter 满足该 interface，保持状态/streams、Media(start/httpHeaders)、播放/暂停/seek/音量/倍速/轨道及截图语义。额外 TexturePlaybackBackend interface 只承载纹理、尺寸、应用设置与字幕/音轨偏移。MPV 实现保持不变，不新增另一套播放器页面。

## Frozen interfaces
- core/player_core.dart: enum PlayerCore { mpv, mdk }; String get id; String get label; static PlayerCore fromId(Object? value).
- PlayerOptions: final PlayerCore playbackCore, default PlayerCore.mpv; constructor/copyWith/normalized/toJson/fromJson/equality/hashCode 全部保留该字段；导出 PlayerCore。
- services/texture_playback_backend.dart: abstract interface class TexturePlaybackBackend { ValueListenable<int?> get textureId; ValueListenable<Size?> get videoSize; Future<void> applyOptions(PlayerOptions options); Future<void> setSubtitleOffset(int milliseconds); Future<void> setAudioOffset(int milliseconds); }.
- services/mdk_player.dart: class MdkPlatformPlayer extends PlatformPlayer implements TexturePlaybackBackend; constructor MdkPlatformPlayer({PlayerConfiguration configuration = const PlayerConfiguration()}); 延迟初始化 native player，不能让未选择 MDK 的启动路径加载它。
- ui/mdk_video.dart: class MdkVideo extends StatefulWidget; constructor MdkVideo({super.key, required Player player, required TexturePlaybackBackend backend, BoxFit fit = BoxFit.contain, double? aspectRatio, SubtitleViewConfiguration subtitleViewConfiguration = const SubtitleViewConfiguration()}); 视频与字幕不接收手势，既有 PlayerPage 处理键鼠。
- PlayerController: 新 core 参数默认 MPV；MDK 使用 Player(platformPlayer: MdkPlatformPlayer())；player getter 保持，videoController 仅在 MPV 分支使用；支持 capabilities 判定；页面初次读取已保存核心，替换控制器保留当前页面的核心。

## Behavior and scope
Windows 硬解优先 MFT/D3D11，失败回退 FFmpeg；关闭硬解只用软件 decoder。Linux 用官方平台 decoder 顺序。Header 必须通过 avio.headers 且每次 open 重置；prepare(startPosition) 消费 Media.start，不做打开后额外第二连接 seek。错误必须进入现有失败态，不把未播放或缺失纹理当成功。停止/换片/释放取消采样和过期异步回调，不能让上一部的 completed 触发下一部连播。

MPV 专属设置（音频直通、dynaudnorm、LUT、HDR 算法/峰值、MiB 缓存及次字幕/原生关键帧导航）不得在 MDK 上假装生效。设置页标识/禁用，保留保存值便于切回；播放器菜单按实际核心处理。字幕、弹幕与所有控件仍在 Flutter 视频纹理上方，不对纹理加实时模糊。原代理、解析、历史、OSD、全屏、队列与章节逻辑不改。

## Build and license
fvp 精确锁定 0.40.0，不采用浮动 SDK nightly。MDK SDK 通过官方可复用归档 URL + SHA-256 固定并缓存，沿用仓库超时/校验失败即停止的依赖准备方式。Windows / Linux CMake 的 FVP_DEPS_URL/FVP_DEPS_ARCHIVE/FVP_DEPS_SHA256 必须进入正式构建路径；发布包自动收齐 plugin/MDK/FFmpeg 等运行库。保留 BSD-3-Clause 和 MDK/FFmpeg 许可及 Flutter key 的准确说明，不从参考程序拷贝代码或运行库。

## Evidence
Reference evidence: .local/mdk-reference-evidence/README-findings.md and fvp-0.40.0.tar.gz. Primary sources: https://pub.dev/packages/fvp/versions/0.40.0 ; https://github.com/wang-bin/fvp ; https://github.com/wang-bin/mdk-sdk ; https://github.com/wang-bin/mdk-sdk/wiki/Player-APIs .

## Acceptance matrix
1. JSON old/unknown/core-specific copy/normalize/equality; UI select-save-reload and reopen timing copy.
2. Adapter fixture tests for open/headers/start, tracks/metadata/seek/pause/volume/rate/errors/cancellation and stale notifications; actual native test remains mandatory.
3. Native Windows MP4 + HLS local fixtures, required Referer/UA, non-black frame, progressing position, paused clock, seek target and resume, initial position, replacement, bad URI, dispose.
4. Existing controller lifecycle/proxy/track/navigation/volume/menu/page suites selected by final diff.
5. After captures of settings at 1024x640 dark and light, plus MDK playback texture; if any regression-risk styling is changed, matching Before captures are required.
6. Windows release build; deployed MDK DLLs and pinned SDK hashes verified. Linux build/runtime limitations must be reported honestly.
