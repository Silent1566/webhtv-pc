/// 弹幕渲染层：把「播放事实 + 弹幕列表」翻译成 `canvas_danmaku` 引擎的调用。
///
/// ## 为什么换成引擎（ADR-0013 修订 5）
///
/// 旧实现用「自有墙钟插值播放器上报位置」驱动弹幕，为此堆了重复上报、迟到上报、
/// 小幅倒退、停滞冻结、追齐等待一整套判据；在 60Hz / DPR 1.0 的真实窗口上观感仍不达标。
/// 这里改为业界通行做法：**运动由引擎自己的动画时钟推进，播放器位置只决定「这一刻投放谁」**
/// （与 DRE、canvas_danmaku、ns_danmaku、weizhenye/Danmaku 同构）。
///
/// 于是「位置报告迟到/重复/倒退」不再可能让已动的弹幕倒退或冻住——它们只影响投放时机。
///
/// ## 两个踩过的坑（都写在这里，避免再犯）
///
/// 1. `DanmakuOption.fontWeight` 不是 CSS 字重，而是 **`FontWeight.values` 的下标**（0..8）。
///    传 400 会直接 `RangeError`，而且异常发生在 `addDanmaku` 内部——表现为「一条都不出来」。
///    要 w400 就传 `FontWeight.w400.index`（= 3）。
/// 2. 引擎的轨道数是按**已布局的视图高度**算的；布局之前投放会因为没有轨道被丢弃，
///    且游标已前移、不会重放。所以布局就绪前不改选项也不投放。
///
/// 反向滚动（mode 6）与定位动画（mode 7）使用同一引擎的动画通道。
/// 开启特效时滚动改用 RichDanmakuTracks，同样按帧推进，不开逐条时钟。
library;

import 'dart:math' as math;

import 'package:canvas_danmaku/canvas_danmaku.dart' as engine;
import 'package:flutter/material.dart';

import '../core/danmaku.dart';
import '../core/danmaku_rich.dart';
import '../core/danmaku_style.dart';
import 'danmaku_rich_tracks.dart';

/// 引擎要的是 `FontWeight.values` 的下标，不是 CSS 字重。
///
/// `FontWeight.values` = [w100, w200, w300, w400, w500, ...]，所以 w400 是 **3**。
/// 默认用 w400（微软雅黑没有真 Medium，w500 会合成加粗发糊，见 DESIGN.md）。
const int danmakuFontWeightIndex = 3;

// 引擎的动画通道没有轨道数上限，且会为每条立即创建纹理。即使用户
// 未设同屏上限也要限制此通道，普通滚动、顶底弹幕不占用这一额度。
const int _maxEffectTextures = 64;

/// 把 [DanmakuStyle] 翻译成引擎选项。
engine.DanmakuOption danmakuOptionFor(
  DanmakuStyle style, {
  double rate = 1,
  String? fontFamily,
}) {
  final speed = rate.isFinite && rate > 0 ? rate : 1.0;
  return engine.DanmakuOption(
    fontSize: DanmakuItem.defaultTextSizeSp * style.textScale,
    // 下标语义（见文件头）：3 = FontWeight.w400。绝不能用 400。
    fontWeight: style.textBold
        ? FontWeight.values.indexOf(FontWeight.w700)
        : danmakuFontWeightIndex,
    fontFamily: fontFamily,
    opacity: style.opacity,
    area: style.areaRatio.clamp(0.1, 1.0),
    duration: style.scrollDurationMs / 1000 / speed,
    staticDuration: style.fixedDurationMs / 1000 / speed,
    strokeWidth: style.strokeWidth,
    hideScroll: !style.showScroll || style.richStyleEnabled,
    hideTop: !style.showTop,
    hideBottom: !style.showBottom,
    hideSpecial: !style.showSpecial && !style.showReverse,
    lineHeight: style.lineSpacing,
    massiveMode: style.massiveMode,
    safeArea: style.safeArea,
  );
}

/// 反向弹幕用从左到右的位移，不能作为普通滚动投放。
engine.DanmakuItemType danmakuItemTypeFor(DanmakuType type) {
  switch (type) {
    case DanmakuType.reverse:
    case DanmakuType.special:
      return engine.DanmakuItemType.special;
    case DanmakuType.scroll:
      return engine.DanmakuItemType.scroll;
    case DanmakuType.top:
      return engine.DanmakuItemType.top;
    case DanmakuType.bottom:
      return engine.DanmakuItemType.bottom;
  }
}

engine.DanmakuContentItem<Object?> danmakuContentFor(
  DanmakuItem item, {
  DanmakuColorMode colorMode = DanmakuColorMode.original,
  double textScale = 1,
  double rate = 1,
  double reverseY = 0,
  int scrollDurationMs = 20000,
}) {
  final color = colorMode == DanmakuColorMode.white
      ? Colors.white
      : Color(item.color);
  final type = danmakuItemTypeFor(item.type);
  if (type != engine.DanmakuItemType.special) {
    return engine.DanmakuContentItem<Object?>(
      item.text,
      color: color,
      type: type,
      extra: item,
      isColorful: colorMode == DanmakuColorMode.colorful,
    );
  }
  final speed = rate.isFinite && rate > 0 ? rate : 1.0;
  int scaledMs(int ms) => math.max(1, (ms / speed).round());
  if (item.type == DanmakuType.reverse) {
    return engine.SpecialDanmakuContentItem<Object?>(
      item.text,
      color: color,
      extra: item,
      fontSize: DanmakuItem.defaultTextSizeSp * textScale,
      duration: scaledMs(scrollDurationMs),
      hasStroke: true,
      // 投放后按引擎已排版的真实字宽修正起点，无需额外排版。
      translateXTween: Tween<double>(begin: -1, end: 1),
      translateYTween: ConstantTween<double>(reverseY),
    );
  }
  final effect = item.special!;
  final z = effect.rotateZ * math.pi / 180;
  final y = effect.rotateY * math.pi / 180;
  return engine.SpecialDanmakuContentItem<Object?>(
    item.text,
    extra: item,
    // 字形纹理保持不透明，只在合成时应用透明度，起始为 0 的淡入才可见。
    color: color.withAlpha(255),
    fontSize: item.textSizeSp * textScale,
    hasStroke: effect.stroke,
    duration: scaledMs(effect.durationMs),
    alphaTween: Tween<double>(begin: effect.startAlpha, end: effect.endAlpha),
    translateXTween: Tween<double>(begin: effect.x, end: effect.endX),
    translateYTween: Tween<double>(begin: effect.y, end: effect.endY),
    translationDuration: scaledMs(effect.moveMs),
    translationStartDelay: (effect.delayMs / speed).round(),
    rotateZ: y == 0 ? z : 0,
    matrix: y == 0 ? null : (Matrix4.rotationZ(z)..rotateY(y)),
    easingType: effect.easeIn ? Curves.easeInCubic : Curves.linear,
  );
}

/// 投放游标：只负责「按播放位置决定投放谁」，与渲染完全解耦（纯逻辑，可单测）。
class DanmakuEmitCursor {
  DanmakuEmitCursor({List<DanmakuItem> items = const []})
    : _items = _sorted(items);

  List<DanmakuItem> _items;
  Map<DanmakuItem, int>? _ranks;

  // 首次启用才从完整有序列表排名，定位和改强度都不重新抽取。
  int _threshold(DanmakuItem item) =>
      (_ranks ??= rankRichDanmaku(_items))[item] ?? 101;

  int _next = 0;
  int _positionMs = 0;

  /// 下一条待投放的数量（测试用）。
  int get pendingCount => _items.length - _next;

  static List<DanmakuItem> _sorted(List<DanmakuItem> items) {
    final copy = [...items];
    copy.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return copy;
  }

  void reset(List<DanmakuItem> items, {int positionMs = 0}) {
    _items = _sorted(items);
    _ranks = null;
    _positionMs = positionMs;
    _next = _lowerBound(positionMs);
  }

  void seek(int positionMs) {
    _positionMs = positionMs;
    _next = _lowerBound(positionMs);
  }

  int _lowerBound(int positionMs) {
    var lo = 0;
    var hi = _items.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_items[mid].timeMs < positionMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// 前进到 [positionMs]，返回这段区间内应当投放的弹幕。
  List<DanmakuItem> advanceTo(int positionMs, {int toleranceMs = 250}) {
    if (positionMs + toleranceMs < _positionMs) {
      // 明显倒退（拖动/切集）：重新定位，不补发中间那段。
      seek(positionMs);
      return const [];
    }
    final emit = <DanmakuItem>[];
    while (_next < _items.length && _items[_next].timeMs <= positionMs) {
      emit.add(_items[_next]);
      _next++;
    }
    if (positionMs > _positionMs) _positionMs = positionMs;
    return emit;
  }
}

/// 弹幕层：把播放事实翻译成引擎调用。
class DanmakuEngineView extends StatefulWidget {
  const DanmakuEngineView({
    super.key,
    required this.items,
    required this.position,
    required this.style,
    this.playing = false,
    this.held = false,
    this.seeking = false,
    this.seek,
    this.rate = 1,
    this.liveItems = const [],
    this.fontFamily,
  });

  final List<DanmakuItem> items;
  final Duration position;
  final DanmakuStyle style;
  final String? fontFamily;
  final bool playing;
  final bool held;
  final bool seeking;
  final ({int revision, Duration target})? seek;
  final double rate;
  final List<DanmakuItem> liveItems;

  @override
  State<DanmakuEngineView> createState() => _DanmakuEngineViewState();
}

class _DanmakuEngineViewState extends State<DanmakuEngineView>
    with SingleTickerProviderStateMixin {
  engine.DanmakuController<Object?>? _controller;
  late final _rich = RichDanmakuTracks(this);
  final DanmakuEmitCursor _cursor = DanmakuEmitCursor();
  Object? _itemsKey;
  final _liveEmitted = Map<DanmakuItem, int>.identity();
  int _liveCursor = 0;
  bool _paused = false;
  ({int revision, Duration target})? _lastSeek;
  int? _pendingSeekTargetMs;
  int _seekOriginMs = 0;

  bool get _shouldPause => !widget.playing || widget.held || widget.seeking;

  @override
  void dispose() {
    _rich.dispose();
    super.dispose();
  }

  int _threshold(DanmakuItem item) {
    final arrival = _liveEmitted[item];
    return arrival == null
        ? _cursor._threshold(item)
        : rankLiveDanmaku(item, arrival);
  }

  int get _cursorPositionMs => widget.style.offsetPositionMs(
    _pendingSeekTargetMs ?? widget.position.inMilliseconds,
  );

  engine.DanmakuOption get _option => danmakuOptionFor(
    widget.style,
    rate: widget.rate,
    fontFamily: widget.fontFamily,
  );
  @override
  void didUpdateWidget(covariant DanmakuEngineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.style.enabled) {
      _controller = null;
      _liveEmitted.clear();
      _liveCursor = 0;
      _rich.clear();
      return;
    }
    _sync(oldWidget);
  }

  /// 反向行从显示区域下方向上分配，普通滚动从上向下。
  /// 引擎的定位通道没有轨道判定，同一反向行在退出前不能再叠一条。
  double? _reverseRow(engine.DanmakuController<Object?> controller) {
    final style = widget.style;
    final step =
        controller.option.fontSize * style.lineSpacing / controller.viewHeight;
    var count = (style.areaRatio / step).floor();
    if (style.safeArea && style.areaRatio == 1) count--;
    if (style.maxTracks > 0) count = math.min(count, style.maxTracks);
    if (count <= 0) return null;
    final occupied = <int>{};
    for (final entry in controller.specialDanmaku) {
      if (entry.expired || entry.content.extra is! DanmakuItem) continue;
      if ((entry.content.extra as DanmakuItem).type != DanmakuType.reverse) {
        continue;
      }
      final content = entry.content as engine.SpecialDanmakuContentItem;
      occupied.add((content.translateYTween.begin! / step).round());
    }
    for (var row = count - 1; row >= 0; row--) {
      if (!occupied.contains(row)) return row * step;
    }
    return style.massiveMode
        ? (controller.specialDanmaku.length % count) * step
        : null;
  }

  void _configureRich(Size size) {
    _rich.configure(
      style: widget.style,
      fontFamily: widget.fontFamily,
      rate: widget.rate,
      paused: _shouldPause,
      size: size,
    );
  }

  // 切换时按已走完的路程比例迁移；不回拨游标、不碰固定与 mode 6/7 通道。
  void _syncScroll(
    engine.DanmakuController<Object?> controller,
    DanmakuStyle? old,
  ) {
    final style = widget.style;
    if (style.richStyleEnabled) {
      _configureRich(Size(controller.viewWidth, controller.viewHeight));
      if (style.showScroll && old?.richStyleEnabled == false) {
        for (final entry in controller.scrollDanmaku) {
          final item = entry.content.extra;
          if (entry.expired || item is! DanmakuItem) continue;
          final progress =
              (controller.viewWidth - entry.xPosition) /
              (controller.viewWidth + entry.width);
          _rich.add(item, _threshold(item), progress: progress.clamp(0.0, 1.0));
        }
      }
    }
    final option = _option;
    if (option.lineHeight != controller.option.lineHeight) {
      // 0.3.4 遇到行距变化会提前返回，合并恢复默认值时须另行清空旧通道。
      controller.updateOption(
        controller.option.copyWith(lineHeight: option.lineHeight),
      );
    }
    controller.updateOption(option);
    if (old?.richStyleEnabled == true && !style.richStyleEnabled) {
      _rich.clear(
        transfer: (item, progress) {
          if (!style.showScroll) return;
          final content = danmakuContentFor(item, colorMode: style.colorMode);
          final screen = controller.viewWidth;
          // 原引擎只按「从右侧入场」判定能否复用轨道。按投放顺序迁回时，
          // 将先前条目暂退到本条入场那一刻，否则同刻过屏的条目会挤到首行。
          for (final earlier in controller.scrollDanmaku) {
            earlier.xPosition += (screen + earlier.width) * progress;
          }
          controller.addDanmaku(content);
          for (final entry in controller.scrollDanmaku) {
            entry.xPosition -= (screen + entry.width) * progress;
          }
        },
      );
    }
  }

  void _sync(DanmakuEngineView? oldWidget) {
    final controller = _controller;
    if (controller == null) return;
    // 布局就绪前不投放、不改选项（见文件头第 2 条）。
    if (controller.viewHeight <= 0 || controller.viewWidth <= 0) return;

    if (widget.seek == null && _lastSeek != null) {
      _lastSeek = null;
      _pendingSeekTargetMs = null;
      _seekOriginMs = 0;
      _cursor.seek(_cursorPositionMs);
    }

    if (oldWidget == null ||
        widget.style != oldWidget.style ||
        widget.fontFamily != oldWidget.fontFamily ||
        widget.rate != oldWidget.rate) {
      // 两类共享同一通道，关闭其中一类时只释放它自己的纹理。
      if (oldWidget != null &&
          (widget.style.showReverse != oldWidget.style.showReverse ||
              widget.style.showSpecial != oldWidget.style.showSpecial)) {
        controller.specialDanmaku.removeWhere((entry) {
          final source = entry.content.extra;
          if (source is! DanmakuItem) return false;
          final hidden = source.type == DanmakuType.reverse
              ? !widget.style.showReverse
              : !widget.style.showSpecial;
          return entry.needRemove(hidden);
        });
      }
      _syncScroll(controller, oldWidget?.style);
    } else if (widget.style.richStyleEnabled && _paused != _shouldPause) {
      _configureRich(Size(controller.viewWidth, controller.viewHeight));
    }

    final pause = _shouldPause;
    if (pause != _paused) {
      _paused = pause;
      if (pause) {
        controller.pause();
      } else {
        controller.resume();
      }
    }

    if (!identical(widget.items, _itemsKey)) {
      _itemsKey = widget.items;
      controller.clear();
      _rich.clear();
      _cursor.reset(widget.items, positionMs: _cursorPositionMs);
    } else if (oldWidget != null &&
        widget.style.timeOffsetMs != oldWidget.style.timeOffsetMs) {
      controller.clear();
      _rich.clear();
      _cursor.seek(_cursorPositionMs);
    }

    final seek = widget.seek;
    if (seek != null && seek != _lastSeek) {
      _lastSeek = seek;
      _seekOriginMs =
          oldWidget?.position.inMilliseconds ?? widget.position.inMilliseconds;
      _pendingSeekTargetMs = seek.target.inMilliseconds;
      controller.clear();
      _rich.clear();
      _cursor.seek(_cursorPositionMs);
    }

    final limit = widget.style.maxOnScreen;
    var active = _rich.length;
    final retainedLive = Set<DanmakuItem>.identity()
      ..addAll(widget.liveItems)
      ..addAll(_rich.items);
    for (final item in [
      ...controller.scrollDanmaku,
      ...controller.staticDanmaku,
      ...controller.specialDanmaku,
    ]) {
      if (item.expired) continue;
      active++;
      final arrival = item.content.extra;
      if (arrival is DanmakuItem) {
        retainedLive.add(arrival);
      }
    }
    _liveEmitted.removeWhere((item, _) => !retainedLive.contains(item));
    if (_shouldPause) return;
    final targetMs = _pendingSeekTargetMs;
    if (targetMs != null) {
      final positionMs = widget.position.inMilliseconds;
      // 请求之后的旧位置上报不能把已定位的游标再次拉回去。
      if (positionMs != targetMs && positionMs == _seekOriginMs) return;
      final reached =
          (positionMs - targetMs).abs() <= 250 ||
          (targetMs >= _seekOriginMs
              ? positionMs > targetMs
              : positionMs < targetMs);
      if (!reached) return;
      _pendingSeekTargetMs = null;
    }

    int totalItems() =>
        controller.scrollDanmaku.length +
        controller.staticDanmaku.length +
        controller.specialDanmaku.length;

    void emit(DanmakuItem item) {
      if (limit > 0 && active >= limit) return;
      final reverse = item.type == DanmakuType.reverse;
      if (reverse && !widget.style.showReverse) return;
      if (item.type == DanmakuType.special &&
          (!widget.style.showSpecial || item.special == null)) {
        return;
      }
      if (item.type == DanmakuType.scroll) {
        if (!widget.style.showScroll) return;
        if (widget.style.richStyleEnabled) {
          if (_rich.add(item, _threshold(item))) active++;
          return;
        }
      }
      if ((reverse || item.type == DanmakuType.special) &&
          controller.specialDanmaku.length >= _maxEffectTextures) {
        // 引擎只定期回收；新动画到点时先释放已过期的条目。
        final effects = controller.specialDanmaku;
        effects.removeWhere((entry) => entry.needRemove(entry.expired));
        if (effects.length >= _maxEffectTextures) return;
      }
      final row = reverse ? _reverseRow(controller) : 0.0;
      if (row == null) return;
      // 引擎可能因轨道已满或类型被隐藏而拒收。
      final before = limit > 0 ? totalItems() : 0;
      final content = danmakuContentFor(
        item,
        colorMode: widget.style.colorMode,
        textScale: widget.style.textScale,
        rate: widget.rate,
        reverseY: row,
        scrollDurationMs: widget.style.scrollDurationMs,
      );
      controller.addDanmaku(content);
      if (reverse &&
          content is engine.SpecialDanmakuContentItem &&
          controller.specialDanmaku.isNotEmpty &&
          identical(controller.specialDanmaku.last.content, content)) {
        content.translateXTween.begin =
            -content.rect.width / controller.viewWidth;
      }
      if (limit > 0) active += totalItems() - before;
    }

    // 同一对象在滚动窗口或仍在屏幕上时只投放一次。
    for (final item in widget.liveItems) {
      if (_liveEmitted.containsKey(item)) continue;
      _liveEmitted[item] = _liveCursor;
      if (item.type == DanmakuType.scroll &&
          item.pool == 0 &&
          item.text.isNotEmpty) {
        _liveCursor++;
      }
      emit(item);
    }

    for (final item in _cursor.advanceTo(_cursorPositionMs)) {
      emit(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.style.enabled) return const SizedBox.shrink();
    return LayoutBuilder(builder: _buildLayers);
  }

  Widget _buildLayers(BuildContext context, BoxConstraints constraints) {
    // 最小化时不保留无轨道的引擎。恢复后以最新选项和当前位置初始化，
    // 而不是在宽高仍为零时向旧控制器投放或丢掉这期间的开关变化。
    if (constraints.biggest.isEmpty) {
      _controller = null;
      _rich.clear();
      return const SizedBox.shrink();
    }
    final showRich = widget.style.richStyleEnabled && widget.style.showScroll;
    if (showRich) _configureRich(constraints.biggest);
    final screen = engine.DanmakuScreen<Object?>(
      key: const ValueKey('danmaku-engine-screen'),
      createdController: (controller) {
        _controller = controller;
        _itemsKey = widget.items;
        _cursor.reset(widget.items, positionMs: _cursorPositionMs);
        _paused = _shouldPause;
        if (_paused) controller.pause();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_controller, controller)) _sync(null);
        });
      },
      option: _option,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        // 给引擎固定身份；切换特效时只迁移滚动，不能重建引擎。
        if (showRich)
          IgnorePointer(
            child: ClipRect(
              child: Opacity(
                opacity: widget.style.opacity,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: RichDanmakuPainter(
                      _rich,
                      MediaQuery.disableAnimationsOf(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        screen,
      ],
    );
  }
}
