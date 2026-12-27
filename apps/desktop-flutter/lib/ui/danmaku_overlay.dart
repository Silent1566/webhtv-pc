/// 弹幕渲染层（设计文档 §21 Phase 3「字幕/弹幕可开启和关闭」、§10.3、§17.3，
/// `docs/phase9/design/02-subtitle-danmaku.md` §2.4「渲染时钟」）。
///
/// 实现方式：Flutter `CustomPaint` 叠加在 `Video` 之上，按播放位置逐帧绘制。
/// 之所以不用引擎原生渲染，是因为 media-kit（libmpv）并未暴露弹幕渲染入口，
/// 而设计文档的参考实现（Flutter + media-kit）也正是用叠加层做弹幕 UI。
///
/// 职责边界：
/// - 本文件只做「给定播放位置与弹幕列表 → 画在哪儿」；
///   轨道分配与可见性判定在 `lib/core/danmaku.dart`（纯逻辑，可单测）；
/// - 不做网络、不持有配置：数据由播放器页拉好后传入；
/// - 关闭时（[DanmakuStyle.enabled] 为 false）完全不绘制，这就是「弹幕可开启和关闭」。
///
/// ## 为什么要自带渲染时钟
///
/// 播放器上报的 `position` 是**事件驱动的离散值**，两次上报之间整页不重建，
/// 弹幕就停在原地看着像「一格一格跳」。这里用 [DanmakuMotionClock] 把离散位置
/// 插值成每帧连续位置，并用 [Ticker] 驱动重绘——**只重绘这一层，不 setState**，
/// 于是弹幕每帧都有位移，而播放器页不必为此重建。
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/danmaku.dart';
import '../core/danmaku_motion.dart';
import '../core/danmaku_style.dart';

// 兼容旧引用：Phase 3–8 的代码/测试一直从本文件取 `DanmakuStyle`。
export '../core/danmaku_style.dart';

/// 按 [style] 过滤出允许显示的弹幕类型。
List<DanmakuItem> filterDanmakuItems(
  List<DanmakuItem> items,
  DanmakuStyle style,
) {
  if (!style.enabled) return const [];
  return items.where((item) {
    switch (item.type) {
      case DanmakuType.scroll:
        return style.showScroll;
      case DanmakuType.reverse:
        return style.showReverse;
      case DanmakuType.special:
        return style.showSpecial;
      case DanmakuType.top:
        return style.showTop;
      case DanmakuType.bottom:
        return style.showBottom;
    }
  }).toList();
}

/// 单条弹幕占用的轨道高度（基准值，会按字号缩放）。
///
/// 从默认字号推导（行高 1.2 + 上下各 2px 呼吸），避免改了默认字号而轨道高度
/// 停在旧常数上，导致相邻轨道重叠。
const double danmakuTrackHeight = DanmakuItem.defaultTextSizeSp * 1.2 + 4;

/// 轨道内相邻弹幕的水平间距。
const double danmakuTrackGap = 12;

/// 顶部弹幕起始留白（避开播放器顶部控件）。
const double danmakuTopPadding = 8;

/// 底部弹幕距离画面底部的留白。
const double danmakuBottomPadding = 12;

/// 弹幕叠加层。
class DanmakuOverlay extends StatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.items,
    required this.position,
    required this.style,
    this.fontFamily,
    this.liveItems = const [],
    this.liveNowMs,
    this.playing = false,
    this.held = false,
    this.seeking = false,
    this.rate = 1,
    this.clockNow,
  });

  /// 全部静态弹幕（按时间轴驱动：位置 = [position]）。
  final List<DanmakuItem> items;

  /// 当前播放位置（驱动静态弹幕）。
  final Duration position;

  /// 直播弹幕（实时追加：位置 = 当前时刻 [liveNowMs] − 接收时刻）。
  ///
  /// [DanmakuItem.timeMs] 即直播弹幕的接收时刻（ms），
  /// 渲染时用「当前时刻」作为位置，弹幕在 scrollDurationMs 内完成移动后自然消失。
  final List<DanmakuItem> liveItems;

  /// 直播弹幕的当前时刻（ms）。null 时用墙钟逐帧取，直播弹幕同样每帧移动。
  final int? liveNowMs;

  final DanmakuStyle style;
  final String? fontFamily;

  /// 播放器是否正在播放：只有播放中才逐帧推进，暂停时弹幕停在原地。
  final bool playing;

  /// 画面是否停滞（加载、缓冲）：冻结弹幕，恢复后等上报追齐再对齐。
  final bool held;

  /// 播放器是否正在定位（拖动进度条 / 快进快退）。
  ///
  /// 与 [held] 分开：定位同样要冻结，但它的**结束**是权威信号——
  /// 上报值就是拖到的位置，立刻对表，不需要「等上报追上」。
  final bool seeking;

  /// 播放倍速（1.0 = 原速）。倍速下弹幕位移按同一倍率放大。
  final double rate;

  /// 时间源（测试注入用）。默认 [DateTime.now]。
  final DateTime Function()? clockNow;

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final DanmakuMotionClock _clock = DanmakuMotionClock();

  /// 每帧自增，作为 [CustomPaint] 的 repaint 通道：重绘不重建。
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);

  /// 排版缓存跨帧、跨重建复用（理由见 [DanmakuTextLayoutCache]）。
  final DanmakuTextLayoutCache _layoutCache = DanmakuTextLayoutCache();

  DanmakuScene? _staticScene;
  Object? _staticSceneKey;
  DanmakuScene? _liveScene;
  Object? _liveSceneKey;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _syncClock();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant DanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncClock();
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    _layoutCache.dispose();
    super.dispose();
  }

  DateTime _now() => (widget.clockNow ?? DateTime.now)();

  void _syncClock() {
    _clock.sync(
      position: widget.position,
      playing: widget.playing,
      rate: widget.rate,
      at: _now(),
      held: widget.held,
      seeking: widget.seeking,
    );
  }

  void _onTick(Duration _) {
    // 只推进重绘：这里若 setState，整页会跟着每帧重建。
    _frame.value = _frame.value + 1;
  }

  bool get _wantsTicker =>
      widget.playing &&
      !widget.held &&
      widget.style.enabled &&
      (widget.items.isNotEmpty || widget.liveItems.isNotEmpty);

  void _syncTicker() {
    if (_wantsTicker) {
      if (!_ticker.isActive) _ticker.start();
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  /// 静态弹幕场景：条目/样式/尺寸不变时复用，避免每次重建都重排轨道。
  DanmakuScene _staticSceneFor(double width, double height) {
    final style = widget.style;
    final key = (widget.items, style, width, height);
    final cached = _staticScene;
    if (cached != null && _staticSceneKey == key) return cached;
    final scene = DanmakuScene.plan(
      items: filterDanmakuItems(widget.items, style),
      enabled: style.enabled,
      scrollDurationMs: style.scrollDurationMs,
      fixedDurationMs: style.fixedDurationMs,
      width: width,
      height: height,
      trackHeight: danmakuTrackHeight * style.textScale,
      gap: danmakuTrackGap,
      maxTracksRatio: style.areaRatio,
      maxTracks: style.maxTracks,
    );
    _staticSceneKey = key;
    _staticScene = scene;
    return scene;
  }

  DanmakuScene _liveSceneFor(double width, double height) {
    final style = widget.style;
    final key = (widget.liveItems, style, width, height);
    final cached = _liveScene;
    if (cached != null && _liveSceneKey == key) return cached;
    final scene = DanmakuScene.plan(
      items: filterDanmakuItems(widget.liveItems, style),
      enabled: style.enabled,
      scrollDurationMs: style.scrollDurationMs,
      fixedDurationMs: style.fixedDurationMs,
      width: width,
      height: height,
      trackHeight: danmakuTrackHeight * style.textScale,
      gap: danmakuTrackGap,
      maxTracksRatio: style.areaRatio,
      maxTracks: style.maxTracks,
    );
    _liveSceneKey = key;
    _liveScene = scene;
    return scene;
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    if (!style.enabled || (widget.items.isEmpty && widget.liveItems.isEmpty)) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      // 单独成层：弹幕逐帧重绘时不连带重绘视频与控件层。
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            if (width <= 0 || height <= 0) return const SizedBox.shrink();

            final staticScene = _staticSceneFor(width, height);
            final liveScene = _liveSceneFor(width, height);
            if (staticScene.isEmpty && liveScene.isEmpty) {
              return const SizedBox.shrink();
            }

            final liveNowMs = widget.liveNowMs;
            return CustomPaint(
              size: Size(width, height),
              painter: DanmakuPainter(
                scene: staticScene,
                liveScene: liveScene,
                style: style,
                positionOf: () => _clock.sample(_now()),
                fontFamily: widget.fontFamily,
                liveNowOf: liveNowMs == null
                    ? () => _now().millisecondsSinceEpoch
                    : () => liveNowMs,
                layoutCache: _layoutCache,
                repaint: _frame,
              ),
            );
          },
        ),
      ),
    );
  }
}

typedef DanmakuTextKey = ({
  String text,
  double fontSize,
  double strokeWidth,
  int? color,
  double opacity,
  FontWeight weight,
  String? family,
  DanmakuColorMode colorMode,
});

/// 文本排版 + 位图缓存。
///
/// 必须挂在叠加层的 State 上（而不是每帧新建的 [DanmakuPainter]）：位置上报
/// 会导致整层重建，绘制器跟着换新，缓存若跟着绘制器走就等于没有缓存。
///
/// **为什么要缓存成位图，而不是每帧重画文字**：弹幕每帧都在动，文字若按小数
/// 坐标逐帧重新栅格化，字边抗锯齿的相位每帧都不一样，观感就是「字在闪、发虚、
/// 看着眼花」——这与位置是否连续无关（位置可以是完全线性的）。文字只栅格化
/// 一次，之后按**整数设备像素**平移同一张位图，边缘就彻底稳定了。
/// 做法与 weizhenye/Danmaku 的「离屏预渲染 + drawImage」、字节
/// DanmakuRenderEngine 的 `DrawCachePool` 一致。
class DanmakuTextLayoutCache {
  /// 缓存条数上限；超出就整体清空（弹幕文本天然高重复，命中率足够）。
  static const int maxEntries = 512;

  /// 位图缓存上限（位图比排版权重大，单独给一个更小的上限）。
  static const int maxGlyphs = 160;

  /// 位图按 2 倍栅格化，再按**小数坐标**缩小绘制。
  ///
  /// 两条约束同时成立才不花眼，缺一就会退化成其中一种毛病：
  /// - **位置必须连续**：1264 宽的窗口、25px、12s，理想速度是 2.1px/帧；
  ///   若把绘制位置取整，实际会变成 1/2/3px 交替，瞬时速度在 0.6×–1.3× 之间抖，
  ///   调慢速度后更糟（出现 2px 帧 = 双倍速，甚至 0px 帧 = 停住）。
  ///   这就是「字很清但看着花」的来源，所以位置一律不取整。
  /// - **字形不能每帧重排**：按小数坐标直接画文字，Impeller 每帧重新栅格化字形，
  ///   边缘相位逐帧变化（闪）。所以文字只栅格化一次成位图，之后只做平移。
  /// 2 倍栅格化 + 缩小一半绘制，是为了让平移后的位图仍然锐利（1 倍缩放会糊）。
  static const double glyphScale = 2;

  final Map<DanmakuTextKey, TextPainter> _layouts = {};
  final Map<DanmakuTextKey, DanmakuGlyphs> _glyphs = {};
  int _layoutCount = 0;
  int _rasterCount = 0;

  /// 累计真正做过的排版次数（测试用来确认命中缓存）。
  int get layoutCount => _layoutCount;

  /// 累计真正把文字栅格化成位图的次数（远小于帧数）。
  int get rasterCount => _rasterCount;

  TextPainter resolve({
    required DanmakuTextKey key,
    required TextPainter Function() build,
  }) {
    final cached = _layouts[key];
    if (cached != null) return cached;
    if (_layouts.length >= maxEntries) _layouts.clear();
    final painter = build()..layout();
    _layouts[key] = painter;
    _layoutCount++;
    return painter;
  }

  /// 取（或生成）这一条弹幕的位图：描边与填充在**同一张图**里合成，
  /// 之后每帧只做一次整数平移的 drawImage。
  DanmakuGlyphs glyphs({
    required DanmakuTextKey key,
    required TextPainter Function() fillBuilder,
    TextPainter Function()? strokeBuilder,
  }) {
    final cached = _glyphs[key];
    if (cached != null) return cached;
    // 只淘汰最旧的几条，不能整体清空：清空会让**当前屏幕上所有可见弹幕**在下一帧
    // 一起重新栅格化（paint 里做 PictureRecorder + toImageSync），表现为周期性顿挫。
    while (_glyphs.length >= maxGlyphs) {
      final oldest = _glyphs.keys.first;
      _glyphs.remove(oldest)?.image.dispose();
    }
    final fill = resolve(key: key, build: fillBuilder);
    final stroke = strokeBuilder?.call();
    // 内边距取整，保证文字在位图内部的相位固定（否则位图本身就带小数相位）。
    final padding = stroke == null ? 1.0 : 4.0;
    final width = ((fill.width + padding * 2) * glyphScale).ceil();
    final height = ((fill.height + padding * 2) * glyphScale).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(glyphScale);
    final at = Offset(padding, padding);
    stroke?.paint(canvas, at);
    fill.paint(canvas, at);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width, height);
    picture.dispose();
    _rasterCount++;
    final glyphs = DanmakuGlyphs(
      image: image,
      padding: padding,
      width: fill.width,
      scale: glyphScale,
    );
    _glyphs[key] = glyphs;
    return glyphs;
  }

  /// 释放位图（叠加层销毁时调用；位图持有原生内存）。
  void dispose() {
    for (final glyph in _glyphs.values) {
      glyph.image.dispose();
    }
    _glyphs.clear();
  }
}

/// 一条弹幕预渲染后的位图与其内边距。
class DanmakuGlyphs {
  const DanmakuGlyphs({
    required this.image,
    required this.padding,
    required this.width,
    required this.scale,
  });

  final ui.Image image;
  final double padding;

  /// 位图相对逻辑像素的放大倍数（见 [DanmakuTextLayoutCache.glyphScale]）。
  final double scale;

  /// 文字本身的宽度（排版用，不含内边距）。
  final double width;
}

/// 弹幕绘制器。
///
/// 每帧都要跑一遍，所以有两处「必须便宜」：
/// - 可见集合走预排场景（[DanmakuScene]），只碰屏幕上活跃的那几条；
/// - 文本排版按「文本 + 字号 + 颜色 + 描边」缓存，第二帧起不再重排。
class DanmakuPainter extends CustomPainter {
  DanmakuPainter({
    required this.scene,
    required this.liveScene,
    required this.style,
    required this.positionOf,
    required this.liveNowOf,
    this.fontFamily,
    this.layoutCache,
    super.repaint,
  });

  /// 静态弹幕场景（按播放位置查询）。
  final DanmakuScene scene;

  /// 直播弹幕场景（按墙钟查询）。
  final DanmakuScene liveScene;

  final DanmakuStyle style;
  final String? fontFamily;

  /// 采样当前播放位置（由渲染时钟插值得到）。
  final Duration Function() positionOf;

  /// 采样直播弹幕的「当前时刻」（epoch ms）。
  final int Function() liveNowOf;

  /// 排版缓存：由叠加层持有并跨帧、跨重建复用；不传则本绘制器自建一份。
  final DanmakuTextLayoutCache? layoutCache;

  late final DanmakuTextLayoutCache _cache =
      layoutCache ?? DanmakuTextLayoutCache();

  /// 当前采样到的播放位置（测试用）。
  int get debugPositionMs => positionOf().inMilliseconds;

  /// 累计做了多少次文本排版（测试用来确认命中缓存）。
  int get debugTextLayoutCount => _cache.layoutCount;

  /// 排版缓存本体（测试用来确认重建后仍在复用同一份）。
  DanmakuTextLayoutCache get debugLayoutCache => _cache;

  @override
  void paint(Canvas canvas, Size size) {
    if (!style.enabled) return;
    _paintEntries(
      canvas,
      size,
      scene.visibleAt(style.offsetPositionMs(positionOf().inMilliseconds)),
    );
    if (!liveScene.isEmpty) {
      final liveNowMs = liveNowOf();
      // 直播弹幕的时刻来自网络事件，0 表示还没收到任何消息。
      if (liveNowMs > 0) {
        _paintEntries(
          canvas,
          size,
          liveScene.visibleAt(style.offsetPositionMs(liveNowMs)),
        );
      }
    }
  }

  void _paintEntries(Canvas canvas, Size size, List<VisibleDanmaku> entries) {
    final paint = Paint()..filterQuality = FilterQuality.low;
    for (final entry in entries) {
      final item = entry.item;
      final fontSize = item.textSizeSp * style.textScale;
      final glyphs = _glyphsFor(item, fontSize);
      final offset = _offsetFor(entry, size, glyphs.width);
      if (offset == null) continue;
      // **小数坐标**绘制：速度连续，不做整像素取整（取整是速度量化的来源）。
      // 位图是 2 倍栅格化的，这里按一半尺寸绘制，所以不会因为小数位移而发虚。
      final dst = Rect.fromLTWH(
        offset.dx - glyphs.padding,
        offset.dy - glyphs.padding,
        glyphs.image.width / glyphs.scale,
        glyphs.image.height / glyphs.scale,
      );
      canvas.drawImageRect(
        glyphs.image,
        Rect.fromLTWH(
          0,
          0,
          glyphs.image.width.toDouble(),
          glyphs.image.height.toDouble(),
        ),
        dst,
        paint,
      );
    }
  }

  FontWeight get _weight => style.textBold ? FontWeight.w700 : FontWeight.w400;

  DanmakuGlyphs _glyphsFor(DanmakuItem item, double fontSize) {
    final strokeWidth = style.strokeWidth * 2;
    DanmakuTextKey key(int? color) => (
      text: item.text,
      fontSize: fontSize,
      strokeWidth: strokeWidth,
      color: color,
      opacity: style.opacity,
      weight: _weight,
      family: fontFamily,
      colorMode: style.colorMode,
    );
    final base = style.colorMode == DanmakuColorMode.white
        ? Colors.white
        : Color(item.color);
    late final textStyle = TextStyle(
      fontSize: fontSize,
      fontWeight: _weight,
      fontFamily: fontFamily,
      height: 1.2,
    );
    TextPainter painter(TextStyle style) => TextPainter(
      text: TextSpan(text: item.text, style: style),
      textDirection: TextDirection.ltr,
    );
    return _cache.glyphs(
      key: key(base.toARGB32()),
      fillBuilder: () => painter(
        textStyle.copyWith(
          color: base.withValues(alpha: base.a * style.opacity),
        ),
      ),
      strokeBuilder: strokeWidth <= 0
          ? null
          : () => _cache.resolve(
              key: key(null),
              build: () => painter(
                textStyle.copyWith(
                  foreground: Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = strokeWidth
                    ..strokeJoin = StrokeJoin.round
                    ..color = Colors.black.withValues(
                      alpha: 0.75 * style.opacity,
                    ),
                ),
              ),
            ),
    );
  }

  /// 计算某条弹幕的绘制位置。
  Offset? _offsetFor(VisibleDanmaku entry, Size size, double textWidth) {
    final item = entry.item;
    final trackHeight = danmakuTrackHeight * style.textScale;
    switch (item.type) {
      case DanmakuType.special:
        return null; // 仅活动引擎支持定位动画。
      case DanmakuType.scroll:
        // 从右侧进入、向左移出：progress 0 → x = width，1 → x = -textWidth。
        final travel = size.width + textWidth;
        final x = size.width - travel * entry.progress;
        final y = danmakuTopPadding + entry.track * trackHeight;
        return Offset(x, y);
      case DanmakuType.reverse:
        // 反向：从左侧进入、向右移出。
        final travel = size.width + textWidth;
        final x = -textWidth + travel * entry.progress;
        final y = danmakuTopPadding + entry.track * trackHeight;
        return Offset(x, y);
      case DanmakuType.top:
        final x = (size.width - textWidth) / 2;
        final y = danmakuTopPadding + entry.track * trackHeight;
        return Offset(x, y);
      case DanmakuType.bottom:
        final x = (size.width - textWidth) / 2;
        final y =
            size.height -
            danmakuBottomPadding -
            (entry.track + 1) * trackHeight;
        return Offset(x, y);
    }
  }

  @override
  bool shouldRepaint(covariant DanmakuPainter oldDelegate) {
    // 逐帧推进走 repaint 通道（渲染时钟），这里只处理「场景/样式换了」。
    if (oldDelegate.style != style || oldDelegate.fontFamily != fontFamily) {
      return true;
    }
    if (oldDelegate.scene != scene) return true;
    if (oldDelegate.liveScene != liveScene) return true;
    return false;
  }
}
