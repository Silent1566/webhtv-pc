import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/danmaku.dart';
import '../core/danmaku_rich.dart';
import '../core/danmaku_style.dart';
import 'danmaku_rich_paint.dart';

/// canvas_danmaku 0.3.4 的滚动通道只能移动一次性生成的文字纹理，
/// 不能以装饰后的宽度分轨或逐帧绘制。因此开启时，所有滚动弹幕在此共用
/// 一组轨道和一个按需 Ticker；播放器的位置上报仍只用于投放。
class RichDanmakuTracks extends ChangeNotifier {
  RichDanmakuTracks(this._vsync);

  final TickerProvider _vsync;
  Ticker? _ticker;
  Duration _last = Duration.zero;
  final _entries = <_Entry>[];
  Size _size = Size.zero;
  DanmakuStyle _style = DanmakuStyle.defaults;
  String? _fontFamily;
  bool _paused = true;
  double _rate = 1;
  int _lateFrames = 0;
  int _recoverFrames = 0;

  int get length => _entries.length;
  Iterable<DanmakuItem> get items => _entries.map((e) => e.item);
  double get _fontSize => DanmakuItem.defaultTextSizeSp * _style.textScale;
  double get _area => _size.height * _style.areaRatio;
  double get _step => _fontSize * math.max(_style.lineSpacing, 1.62);

  // 不透明度、时长、偏移等不改变轨道或缓存的字形。滑块拖动时不要重排行。
  static Record _layoutKey(DanmakuStyle style) => (
    style.textScale,
    style.textBold,
    style.strokeWidth,
    style.colorMode,
    style.richStyleStrength,
    style.richStyleRatio,
    style.activePrismMask,
    style.areaRatio,
    style.lineSpacing,
    style.maxTracks,
    style.massiveMode,
    style.safeArea,
  );

  void configure({
    required DanmakuStyle style,
    required String? fontFamily,
    required double rate,
    required bool paused,
    required Size size,
  }) {
    _paused = paused;
    _rate = rate.isFinite && rate > 0 ? rate : 1;
    final remeasure =
        _fontFamily != fontFamily ||
        _size != size ||
        (_style != style && _layoutKey(_style) != _layoutKey(style));
    _style = style;
    _fontFamily = fontFamily;
    _size = size;
    if (!_style.showScroll || !_style.richStyleEnabled) {
      clear();
      return;
    }
    if (remeasure && _entries.isNotEmpty) {
      final previous = _entries.toList();
      _entries.clear();
      for (final e in previous) {
        e.layout.dispose();
        add(e.item, e.threshold, progress: e.progress);
      }
    }
    _syncTicker();
  }

  void _syncTicker() {
    final run = !_paused && _entries.isNotEmpty;
    if (_entries.isEmpty) _lateFrames = _recoverFrames = 0;
    if ((_ticker?.isActive ?? false) == run) return;
    if (run) {
      _last = Duration.zero;
      (_ticker ??= _vsync.createTicker(_tick)).start();
    } else {
      _ticker?.stop();
    }
  }

  void _tick(Duration elapsed) {
    final gap = (elapsed - _last).inMicroseconds / 1000;
    _last = elapsed;
    // 单次慢帧不关动效；连续掉帧只暂停局部动画，滚动仍照常推进。
    if (gap >= 28) {
      _lateFrames = math.min(12, _lateFrames + 4);
      if (_lateFrames >= 9 || _recoverFrames > 0) _recoverFrames = 45;
    } else if (gap > 0) {
      if (_lateFrames > 0) _lateFrames--;
      if (_recoverFrames > 0) _recoverFrames--;
    }
    final delta = gap * _rate / _style.scrollDurationMs;
    _entries.removeWhere((entry) {
      entry.progress += delta;
      if (entry.progress < 1) return false;
      entry.layout.dispose();
      return true;
    });
    _syncTicker();
    notifyListeners();
  }

  /// 新条目和在途重排都使用实测包围盒。两条速度恒定，检查当前和前一条
  /// 完全出场时的间距即可排除中途追尾（长弹幕移动更快）。
  int? _row(double width, double progress) {
    var count = math.max(1, (_area / _step).floor());
    if (_style.safeArea && _style.areaRatio == 1 && count > 1) count--;
    if (_style.maxTracks > 0) count = math.min(count, _style.maxTracks);
    if (count < 1) return null;
    final screen = _size.width;
    final left = screen - (screen + width) * progress;
    final busy = <int>{};
    for (final e in _entries) {
      final ahead = e.progress >= progress;
      final right = e.left(screen) + e.layout.width;
      final gap = ahead ? left - right : e.left(screen) - left - width;
      final followerWidth = ahead ? width : e.layout.width;
      final exitGap =
          (e.progress - progress).abs() * (screen + followerWidth) -
          followerWidth;
      if (gap < 12 || exitGap < 0) busy.add(e.row);
    }
    for (var i = 0; i < count; i++) {
      if (!busy.contains(i)) return i;
    }
    return _style.massiveMode ? length % count : null;
  }

  bool add(DanmakuItem item, int threshold, {double progress = 0}) {
    if (_size.isEmpty || length >= 500) return false;
    var rich =
        _fontSize * 1.62 <= _area &&
            item.textSizeSp <= DanmakuItem.defaultTextSizeSp
        ? resolveRichDanmaku(item, _style, threshold: threshold)
        : null;
    RichDanmakuLayout measure() => RichDanmakuLayout(
      item: item,
      rich: rich,
      style: _style,
      fontFamily: _fontFamily,
    );
    var layout = measure();
    if (rich != null && layout.width > _size.width) {
      layout.dispose();
      rich = null;
      layout = measure();
    }
    final row = _row(layout.width, progress);
    if (row == null) {
      layout.dispose();
      return false;
    }
    _entries.add(_Entry(item, threshold, layout, row, progress, rich != null));
    _syncTicker();
    return true;
  }

  void clear({void Function(DanmakuItem, double)? transfer}) {
    for (final e in _entries) {
      transfer?.call(e.item, e.progress);
      e.layout.dispose();
    }
    _entries.clear();
    _syncTicker();
  }

  @override
  void dispose() {
    clear();
    _ticker?.dispose();
    super.dispose();
  }

  void paint(Canvas canvas, Size size, bool reduceMotion) {
    final strength = _style.richStyleStrength;
    final enhanced =
        strength == DanmakuRichStrength.enhanced ||
        strength == DanmakuRichStrength.prism;
    var budget =
        reduceMotion ||
            _recoverFrames > 0 ||
            strength == DanmakuRichStrength.still
        ? 0
        : enhanced
        ? 2
        : 1;
    for (final entry in _entries) {
      final motion = budget > 0 && entry.decorated
          ? entry.motion(size.width, _style.scrollDurationMs, enhanced)
          : 0.0;
      if (motion > 0) budget--;
      final top = (entry.row + .5) * _step - entry.layout.height / 2;
      entry.layout.paint(canvas, Offset(entry.left(size.width), top), motion);
    }
  }
}

class _Entry {
  _Entry(
    this.item,
    this.threshold,
    this.layout,
    this.row,
    this.progress,
    this.decorated,
  );
  final DanmakuItem item;
  final int threshold;
  final RichDanmakuLayout layout;
  final int row;
  double progress;
  final bool decorated;

  double left(double screen) => screen - (screen + layout.width) * progress;

  // 只在整条弹幕可见、能完整播完一次特效时启动。
  double motion(double screen, int duration, bool enhanced) {
    final entry = duration * layout.width / (screen + layout.width);
    final elapsed = duration * progress - entry;
    if (elapsed <= 0) return 0;
    final window = math.min(duration * .25, enhanced ? 1000.0 : 1200.0);
    final period = math.max(
      window + 1,
      math.min(duration * .46, enhanced ? 2100.0 : 2300.0),
    );
    final phase = elapsed % period;
    if (phase >= window || elapsed - phase + window > duration - 2 * entry) {
      return 0;
    }
    return phase / window;
  }
}

class RichDanmakuPainter extends CustomPainter {
  RichDanmakuPainter(this.tracks, this.reduceMotion) : super(repaint: tracks);
  final RichDanmakuTracks tracks;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) =>
      tracks.paint(canvas, size, reduceMotion);

  @override
  bool shouldRepaint(RichDanmakuPainter oldDelegate) => true;
}
