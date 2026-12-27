import 'dart:math' as math;
import 'dart:ui';

import '../core/danmaku.dart';
import '../core/danmaku_rich.dart';
import '../core/danmaku_style.dart';

part 'danmaku_prism_paint.dart';

/// 一条滚动弹幕的实测排版。外层持有布局并提供时钟、位移及整体透明度。
class RichDanmakuLayout {
  RichDanmakuLayout({
    required DanmakuItem item,
    required RichDanmaku? rich,
    required DanmakuStyle style,
    String? fontFamily,
  }) : _size = DanmakuItem.defaultTextSizeSp * style.textScale,
       _strength = style.richStyleStrength {
    final font = _Font(_size, fontFamily, style.textBold);
    final framed = rich?.frame ?? false;
    final count = rich?.count;
    final plain = !framed && count == null;
    final hot = rich?.kind == RichFrameKind.hot;
    final badge =
        framed && rich?.kind == RichFrameKind.heartPill && count != null;
    final color = framed
        ? const Color(0xffffffff)
        : hot && !plain
        ? const Color(0xffffdc80)
        : style.colorMode == DanmakuColorMode.white
        ? const Color(0xffffffff)
        : Color(item.color);
    final stroke = framed ? 0.0 : style.strokeWidth;
    final colorful = style.colorMode == DanmakuColorMode.colorful;
    _body = _Run(font, plain ? item.text : rich!.text, color, stroke, colorful);
    final inset = framed
        ? _size * (rich!.kind == RichFrameKind.hex ? 1.02 : 0.49)
        : plain
        ? stroke / 2
        : math.max(stroke / 2, _size * 0.12);
    final slot = _size * 1.13;
    _bodyStart = inset + (badge ? slot : 0);
    var measured = _body.width + inset * 2;
    if (count != null) {
      final small = _Font(_size * 0.84, fontFamily, style.textBold);
      final label = _Run(small, count, color, stroke, colorful);
      measured += slot + _size * 0.22 + label.width;
      final end = measured - inset - label.width;
      _counter = _Counter(
        label,
        end,
        badge ? inset + _size * 0.38 : end - slot / 2,
        hot,
        badge,
      );
    }
    width = measured;
    if (framed) _frame = _Frame(rich!, width, _size, _enhanced);
    if (_strength == DanmakuRichStrength.prism && rich?.effect != null) {
      _prism = _Prism(rich!.effect!, font, rich, width, _bodyStart);
    }
  }

  final double _size;
  final DanmakuRichStrength _strength;
  late final _Run _body;
  late final double _bodyStart;
  _Frame? _frame;
  _Counter? _counter;
  _Prism? _prism;

  late final double width;
  double get height => _size * 1.62;
  bool get _enhanced =>
      _strength == DanmakuRichStrength.enhanced ||
      _strength == DanmakuRichStrength.prism;

  void paint(Canvas canvas, Offset topLeft, double progress) {
    canvas.save();
    canvas.translate(topLeft.dx, topLeft.dy + height / 2);
    canvas.clipRect(Rect.fromLTWH(0, -height / 2, width, height));
    final p =
        _strength != DanmakuRichStrength.still && progress > 0 && progress < 1
        ? progress
        : 0.0;
    final prism = p == 0 ? null : _prism;
    _frame?.paint(canvas, prism == null ? p : 0);
    if (prism == null) {
      _body.paint(canvas, _bodyStart);
    } else {
      prism.paint(canvas, _frame?.path, p);
    }
    if (_counter case final counter?) {
      final beat = prism?.iconBeat(counter.hot, p) ?? _pulse(p);
      counter.paint(canvas, _size, beat, _enhanced, _body.baseline);
    }
    canvas.restore();
  }

  void dispose() {
    _body.dispose();
    _prism?.dispose();
    _counter?.label.dispose();
  }
}

double _pulse(double p) => p > 0 && p < 1 ? math.sin(math.pi * p) : 0;

class _Font {
  const _Font(this.size, this.family, this.bold);
  final double size;
  final String? family;
  final bool bold;

  Paragraph shape(String text, Paint paint) {
    final builder = ParagraphBuilder(ParagraphStyle(maxLines: 1))
      ..pushStyle(
        TextStyle(
          fontSize: size,
          fontFamily: family,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          height: 1.2,
          foreground: paint,
        ),
      )
      ..addText(text);
    return builder.build()
      ..layout(const ParagraphConstraints(width: double.infinity));
  }
}

// 填充与描边使用相同字形参数。所有 shaping 只发生在构造布局时。
class _Run {
  _Run(
    _Font font,
    String text,
    Color color,
    double stroke,
    bool colorful, {
    Color outlineColor = const Color(0xff000000),
  }) : fill = font.shape(text, Paint()..color = color) {
    if (stroke <= 0) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..color = outlineColor
      ..strokeWidth = stroke;
    if (colorful) {
      paint.shader = Gradient.linear(
        Offset.zero,
        Offset(math.max(1, width), 0),
        const [Color(0xfff2509e), Color(0xff308bcd)],
      );
    }
    outline = font.shape(text, paint);
  }

  final Paragraph fill;
  Paragraph? outline;
  double get width => fill.maxIntrinsicWidth;
  double get baseline => fill.alphabeticBaseline - fill.height / 2;

  void paint(Canvas canvas, double x, {double? baseline}) {
    final origin = Offset(
      x,
      baseline == null ? -fill.height / 2 : baseline - fill.alphabeticBaseline,
    );
    if (outline != null) canvas.drawParagraph(outline!, origin);
    canvas.drawParagraph(fill, origin);
  }

  void dispose() {
    fill.dispose();
    outline?.dispose();
  }
}

class _Frame {
  _Frame(RichDanmaku rich, this.width, this.size, this.enhanced) {
    final h = size * 0.73;
    final line = math.max(1.0, size * (enhanced ? 0.064 : 0.045));
    final hex = rich.kind == RichFrameKind.hex;
    if (hex) {
      final cut = size * 0.51;
      path.addPolygon([
        Offset(line, 0),
        Offset(cut, -h),
        Offset(width - cut, -h),
        Offset(width - line, 0),
        Offset(width - cut, h),
        Offset(cut, h),
      ], true);
      final tick = size * 0.75;
      _ticks = Path()
        ..moveTo(tick, -h * 0.68)
        ..lineTo(tick, h * 0.68)
        ..moveTo(width - tick, -h * 0.68)
        ..lineTo(width - tick, h * 0.68);
    } else {
      path.addRRect(
        RRect.fromLTRBR(line, -h, width - line, h, Radius.circular(h)),
      );
    }
    final colors = switch (rich.kind) {
      RichFrameKind.hot => const [Color(0xcc73280b), Color(0xccbd541c)],
      RichFrameKind.hex => const [Color(0xcc032534), Color(0xcc0d606e)],
      _ when rich.accent == 0xffc69afa => const [
        Color(0xcc501f87),
        Color(0xcc9349ba),
      ],
      _ => const [Color(0xccae124b), Color(0xccea417d)],
    };
    _fill.shader = Gradient.linear(
      Offset.zero,
      Offset(width * 0.58, 0),
      colors,
      null,
      TileMode.mirror,
    );
    _edge
      ..style = PaintingStyle.stroke
      ..strokeWidth = line
      ..color = Color(rich.accent);
  }

  final double width;
  final double size;
  final bool enhanced;
  final path = Path();
  final _fill = Paint();
  final _edge = Paint();
  Path? _ticks;
  static final _gold = Paint()
    ..style = PaintingStyle.stroke
    ..color = const Color(0xffffd488);
  static final _spark = Path()
    ..moveTo(0, -1)
    ..quadraticBezierTo(0, 0, 1, 0)
    ..quadraticBezierTo(0, 0, 0, 1)
    ..quadraticBezierTo(0, 0, -1, 0)
    ..quadraticBezierTo(0, 0, 0, -1);

  void paint(Canvas canvas, double progress) {
    canvas.drawPath(path, _fill);
    canvas.drawPath(path, _edge);
    if (_ticks != null) canvas.drawPath(_ticks!, _gold);
    if (progress == 0) return;
    final band = size * 1.85;
    final x = (width + band) * progress - band;
    final pulse = _pulse(progress);
    final beam = Paint()
      ..color = const Color(0xffffffff)
          .withValues(alpha: pulse * (enhanced ? 0.78 : 0.42))
      ..shader = Gradient.linear(
        Offset(x, 0),
        Offset(x + band, band * 0.2),
        const [Color(0x00ffffff), Color(0xffffffff), Color(0x00ffffff)],
        const [0, 0.5, 1],
      );
    canvas.drawPath(path, beam);
    if (!enhanced) return;
    canvas.save();
    canvas.translate(
      0.6 * size + progress * (width - 1.2 * size),
      -0.475 * size,
    );
    canvas.scale(size * 0.3);
    canvas.drawPath(
      _spark,
      Paint()..color = const Color(0xfffff8cd).withValues(alpha: pulse),
    );
    canvas.restore();
  }
}

class _Counter {
  const _Counter(this.label, this.x, this.iconX, this.hot, this.badge);
  final _Run label;
  final double x;
  final double iconX;
  final bool hot;
  final bool badge;

  static final _fire = Path()
    ..moveTo(-0.08, -0.55)
    ..cubicTo(0.28, -0.35, 0.05, -0.05, 0.29, -0.24)
    ..cubicTo(0.65, 0.64, -0.58, 0.67, -0.37, -0.09)
    ..cubicTo(-0.22, 0.09, -0.27, -0.25, -0.08, -0.55);
  static final _heart = Path()
    ..moveTo(0, 0.38)
    ..cubicTo(-0.89, -0.27, -0.29, -0.58, 0, -0.22)
    ..cubicTo(0.29, -0.58, 0.89, -0.27, 0, 0.38);

  void paint(
    Canvas canvas,
    double size,
    double beat,
    bool enhanced,
    double baseline,
  ) {
    canvas.save();
    canvas.translate(iconX, 0);
    canvas.scale(size * (1 + beat * (enhanced ? 0.14 : 0.075)));
    final ink = Paint();
    if (hot) {
      canvas.drawPath(_fire, ink..color = const Color(0xffff641c));
      canvas.translate(0, 0.2);
      canvas.scale(0.54, 0.56);
      ink.color = Color.lerp(
        const Color(0xffffd575),
        const Color(0xffffffc5),
        beat.clamp(0, 1),
      )!;
      canvas.drawPath(_fire, ink);
    } else {
      if (badge) {
        canvas.drawCircle(
          Offset.zero,
          0.49,
          ink..color = const Color(0xffffffff),
        );
        canvas.scale(0.75);
      }
      ink.color = badge ? const Color(0xffe83269) : const Color(0xffffa2c6);
      canvas.drawPath(_heart, ink);
    }
    canvas.restore();
    label.paint(canvas, x, baseline: baseline);
  }
}
