# 播放增强预设集成

## 已定范围
- 两项同时集成：分档人声增强、Anime4K 实时着色器；默认均关闭。
- 保留既有音量归一布尔值、音量/静音、直通与 LUT 行为。人声增强是均衡滤镜预设，不声称 AI 分离。
- 全局播放参数保存默认值（下次播放），播放菜单立即切换；MDK 保留取值但不开放 MPV 功能。
- 不复制 MarcoMovie 的 GPL Dart 控制器；六个 Anime4K v4.0.1 GLSL 资源采用原版 MIT 内容并附完整许可证。

## 执行拓扑与边界
Hybrid：主任务冻结 PlayerOptions 和播放器切换接口；独立资源与人声滤镜子任务不触碰此接口或其他已有媒体标签改动。
1. 资源（run 1/3，已验收）：assets/shaders/anime4k/、pubspec.yaml；校验发布版 SHA-256 和 MIT 文本。
2. 人声（run 2/3，已验收，含 AC3 直通与解码回归）：core/voice_enhancement.dart、core/mpv_properties.dart、对应单元/原生音频测试。固定枚举 off/light/standard/cinemaDialogue；audioFilter(normalize:) 生成有限白名单。
3. UI（run 1/3，已验收）：settings_detail_pages.dart、新的纯菜单构建器与设置/菜单测试；只增控件，沿用现有样式。
4. 真实渲染（run 3/3，干净 hand_back）：原离屏验证脚本不稳定；主任务仅接手临时脚本的有效帧检查，并在 softpipe 上连续两次独立验证通过。
5. 独立审查（run 1/3，已验收）：只读复核全链路、队列/错误回退与无关改动保护；报告无剩余具体缺陷，旧失败覆盖新着色器问题已独立复验修复。
6. 主线：core/anime4k.dart 定义固定链、校验值与路径编码；services/anime4k_service.dart 校验/修复缓存、异常清空；PlayerOptions 完整序列化/复制/相等性；controller 专用 GLSL 通道；设置和菜单复用状态。

## 验证顺序
- 先跑新增配置/资源/回退测试见红，再实现。
- 检查旧 JSON 不丢失音量归一，所有枚举组合正常往返，任意音频图不在白名单。
- 检查关闭清空、各档固定资源、缓存损坏修复、缺资源/内核拒绝回退、路径含空格/分隔符的转义。
- 真实 libmpv 音频：各预设切换、重开、有效 audio-out-params 和时间推进，音量/静音不变。
- 设置页选择和重载、MPV/MDK 禁用状态；播放菜单切换与其他参数不相互覆盖。
- 跑相关回归（LUT、现有音量归一、媒体标签）与静态分析，独立读最终 diff。

## 实现依据与防线
- 人声 EQ 频点/增益参考 mpvNova 的 MIT 预设（c16c54b572ce2f28eecb5e5f137c1a24bc182b2c，AudioFilterPresets.kt:75–101），独立生成固定 highpass/equalizer 链。
- `af` 只接受 4 档 × 归一开关的 8 个完整字面量；保留 `vf` 的 LUT 专用规则，不开放通用 lavfi 图。
- 使用 bloc97/Anime4K v4.0.1 原版六个着色器；资源 SHA-256 固定在 `core/anime4k.dart`，许可证随 Flutter assets 打包。
- 资源校验/缓存修复后，专用 `glsl-shaders` 列表写入并回读；不是写进任意 `mpvProperties`。
- 音频/GLSL 写入与运行时清理共用控制器串行队列，避免旧失败的异步清理覆盖新预设；已添加先红后绿的延迟清理回归。
- `af` 原生拒绝或异常时清空链；延迟滤镜/着色器错误转为非致命增强提示，不冒充片源错误。清空失败不声称已经恢复。

## 完成标准
测试与分析通过；资产/许可证完整；加载或切换失败不阻断原始播放；不触碰现有无关改动。无法现场证明的硬件/系统体验在交付中明确区分，不把属性回读当成画面增强已渲染。

## 验收发现与处理
- 两种旧清理/新档位交错顺序均有 RED→GREEN 回归：清理已开始、新档位随后进入；以及新档位已排队、旧错误随后到达。代次判断必须位于串行清理回调内，而不只是清理完成后。
- AC3 直通会记录 dynaudnorm 初始化失败但继续播放；回退前读取实际 `audio-out-params/format`，仅对 `spdif-*` 跳过 PCM 清理，保留下一条解码音轨要用的滤镜。原生 AC3/WAV 时间推进、滤镜保留与两个错误修订计数均验证。
- 播放菜单显示当前 `_options`，而非下次播放默认值；每个即时操作只更新对应持久化字段。实际页面回归覆盖未来默认值变化、即时人声/Anime4K 切换及 Shift+N 保留当前人声。
- 精确补充 mpv v0.40.0 的两种 hook 校验和三种 framebuffer/texture/uniform-buffer 分配错误字符串；只在增强激活/恢复阶段处理，网络、音频、无关 GPU/VO 警告及未激活时的普通错误不吞掉。字符串/路由已测试，未声称复现真实显存耗尽或证明固定 MAIN 链可到达所有 hook 错误。来源：`video/out/gpu/video.c:1612,1650`、`video/out/opengl/ra_gl.c:391`、`video/out/gpu/utils.c:224`、`video/out/gpu/shader_cache.c:636`。
- llvmpipe 离屏验证在未启用着色器的 Off 阶段也可能得到黑色/缺失像素；旧脚本误把相同无效缓存帧当作稳定。有效性检查移入稳定循环，重试有上限；生产代码未加入驱动特判。softpipe 连续两次验证三档真实程序使用、LUT 不变和 Off 精确还原。

## 验证记录
- 最终相关回归：788 passed、2 skipped（含最后资源分配防线、实际页面当前/默认状态隔离、真实 libmpv 音频），日志 `/tmp/webhtv-enhancement-regression-final.log`。
- 最终 19 个相关源/测试文件静态分析：No issues found；新增 braces/import 提示均已清除，日志 `/tmp/webhtv-enhancement-analyze-final.log`。
- 最终 Flutter kernel + asset bundle 构建退出码 0；kernel_blob.bin 为 120657520 字节，六个着色器及完整 MIT 文本在源码和产物中逐一匹配固定 SHA-256。构建日志 `/tmp/webhtv-enhancement-bundle-final.log`（成功时为空）。
- 真实图像验证：libmpv 0.40.0、`vo=libmpv`、Mesa softpipe；固定暂停帧 160×90 → 480×270，现有非恒等 LUT 保持。三档实际编译/链接并使用 10/13/25 个程序，分别改变 109240/112007/113213 个像素；关闭后 0/129600 像素变化，RGB 字节一致，无 mpv 错误或 GL 编译/链接失败。证据 `/tmp/anime4k-render.yU5xaJ8t/lead-softpipe/`；重放环境 `DISPLAY=:0 GALLIUM_DRIVER=softpipe LP_NUM_THREADS=1`。
- 尚未验证：Windows 实机、硬件 GPU 帧率/显存消耗、完整 Linux 桌面原生可执行文件构建；不作通用驱动兼容性或实时帧率保证。
- 本会话未记录 Session 模型路由白名单；子任务沿用会话默认模型，不声称使用了逐任务授权路由。
