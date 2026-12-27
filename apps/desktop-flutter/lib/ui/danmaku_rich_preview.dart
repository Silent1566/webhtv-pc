import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/danmaku.dart';
import '../core/danmaku_rich.dart';
import '../core/danmaku_style.dart';
import 'danmaku_rich_paint.dart';

/// 预览用固定样本而非播放源。只在两条都静止时切换随机范围中的下一对。
class DanmakuRichPreview extends StatefulWidget {
  const DanmakuRichPreview({super.key, required this.style, this.fontFamily});

  final DanmakuStyle style;
  final String? fontFamily;

  @override
  State<DanmakuRichPreview> createState() => _PreviewState();
}

class _PreviewState extends State<DanmakuRichPreview>
    with SingleTickerProviderStateMixin {
  final _elapsed = ValueNotifier<int>(0);
  late final Ticker _ticker = createTicker(_tick);
  final _rows = <RichDanmakuLayout>[];
  int _pair = 0;
  bool _animate = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configure();
  }

  @override
  void didUpdateWidget(DanmakuRichPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.style != oldWidget.style ||
        widget.fontFamily != oldWidget.fontFamily) {
      _configure();
    }
  }

  void _configure() {
    _ticker.stop();
    final hasEffects = _showPair(0);
    _animate =
        hasEffects &&
        !MediaQuery.disableAnimationsOf(context) &&
        widget.style.richStyleStrength != DanmakuRichStrength.still;
    _elapsed.value = 0;
    if (_animate) _ticker.start();
  }

  void _tick(Duration elapsed) {
    final ms = elapsed.inMilliseconds;
    if (ms - _elapsed.value < 33) return;
    final pair = (ms + 500) ~/ 2100;
    if (pair != _pair && widget.style.activePrismMask != 0) _showPair(pair);
    _elapsed.value = ms;
  }

  bool _showPair(int pair) {
    const samples = [
      DanmakuItem(timeMs: 0, text: '前方高能', color: 0xff55eef9),
      DanmakuItem(timeMs: 0, text: '哈哈哈哈哈'),
    ];
    final style = widget.style.copyWith(textScale: 0.8);
    final mask = style.activePrismMask;
    final selected = DanmakuPrismEffect.values
        .where((e) => mask & e.bit != 0)
        .toList();
    _pair = pair;
    if (pair > 0 && selected.length <= 2) return true;
    var hasEffects = false;
    _clear();
    for (var i = 0; i < samples.length; i++) {
      final item = samples[i];
      final sample = selected.isEmpty
          ? style
          : style.copyWith(
              prismEffectMask: selected[(pair * 2 + i) % selected.length].bit,
            );
      final effect = resolveRichDanmaku(
        item,
        sample,
        threshold: i == 0 ? 5 : 101,
      );
      hasEffects |= effect != null;
      _rows.add(
        RichDanmakuLayout(
          item: item,
          style: sample,
          fontFamily: widget.fontFamily,
          rich: effect,
        ),
      );
    }
    return hasEffects;
  }

  void _clear() {
    for (final row in _rows) {
      row.dispose();
    }
    _rows.clear();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _elapsed.dispose();
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strength = widget.style.richStyleStrength;
    return Semantics(
      label: '特效弹幕预览：前方高能，哈哈哈哈哈',
      child: RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(12),
          ),
          child: CustomPaint(
            size: const Size(double.infinity, 88),
            painter: _PreviewPainter(
              _rows,
              _elapsed,
              _animate,
              strength != DanmakuRichStrength.local,
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.rows, this.elapsed, this.animate, this.enhanced)
    : super(repaint: elapsed);
  final List<RichDanmakuLayout> rows;
  final ValueNotifier<int> elapsed;
  final bool animate;
  final bool enhanced;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final cycle = (elapsed.value + 260 + i * 190) % (enhanced ? 2100 : 2300);
      final window = enhanced ? 1000 : 1200;
      final scale = math.min(1.0, size.width * .94 / row.width);
      canvas.save();
      canvas.translate(size.width / 2, size.height * (.25 + .5 * i));
      canvas.scale(scale);
      row.paint(
        canvas,
        Offset(-row.width / 2, -row.height / 2),
        animate && cycle < window ? cycle / window : 0,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_PreviewPainter oldDelegate) => true;
}
