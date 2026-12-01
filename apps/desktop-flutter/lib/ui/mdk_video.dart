/// MDK 的视频纹理渲染层。
///
/// 与 media-kit 的 `Video` 保持同一份**页面契约**：同样的 `fit`、同样的
/// `aspectRatio` 覆盖、同样的字幕样式配置，且**不接收任何手势**——播放器的
/// 单击/双击/右键/长按全部由 `PlayerPage` 自己的手势层处理，这里只负责画帧。
///
/// 为什么不复用 `Video`：它绑定 `VideoController`（media-kit 的原生视频输出），
/// 而 MDK 的帧是引擎自己的 Flutter 纹理。两者只能共用上层的排版参数。
library;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' show SubtitleViewConfiguration;

import '../services/texture_playback_backend.dart';

class MdkVideo extends StatelessWidget {
  const MdkVideo({
    super.key,
    required this.player,
    required this.backend,
    this.fit = BoxFit.contain,
    this.aspectRatio,
    this.subtitleViewConfiguration = const SubtitleViewConfiguration(),
  });

  /// 只用于读取字幕流；播放控制仍走 `PlayerController`。
  final Player player;
  final TexturePlaybackBackend backend;
  final BoxFit fit;

  /// 非空时覆盖引擎上报的画面比例（画面比例菜单的「拉伸/裁剪」档位）。
  final double? aspectRatio;
  final SubtitleViewConfiguration subtitleViewConfiguration;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int?>(
      valueListenable: backend.textureId,
      builder: (context, textureId, _) => ValueListenableBuilder<Size?>(
        valueListenable: backend.videoSize,
        builder: (context, size, _) => Stack(
          fit: StackFit.expand,
          children: [
            if (textureId == null)
              const ColoredBox(color: Colors.black)
            else
              _frame(textureId, size),
            if (subtitleViewConfiguration.visible) _subtitles(context),
          ],
        ),
      ),
    );
  }

  Widget _frame(int textureId, Size? size) {
    final texture = Texture(textureId: textureId);
    final ratio = aspectRatio ?? _ratioOf(size);
    if (size == null || size.width <= 0 || size.height <= 0) {
      if (ratio == null) return texture;
      return Center(child: AspectRatio(aspectRatio: ratio, child: texture));
    }
    // 尺寸已知时用 FittedBox：contain / cover 都能得到与 media-kit 一致的结果。
    return FittedBox(
      fit: fit,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: size.width,
        height: size.height,
        child: texture,
      ),
    );
  }

  double? _ratioOf(Size? size) {
    if (size == null || size.height <= 0) return null;
    return size.width / size.height;
  }

  Widget _subtitles(BuildContext context) {
    return StreamBuilder<List<String>>(
      stream: player.stream.subtitle,
      initialData: player.state.subtitle,
      builder: (context, snapshot) {
        final lines = snapshot.data ?? const <String>[];
        if (lines.isEmpty) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: subtitleViewConfiguration.padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final line in lines)
                  Text(
                    line,
                    textAlign: TextAlign.center,
                    style: subtitleViewConfiguration.style,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
