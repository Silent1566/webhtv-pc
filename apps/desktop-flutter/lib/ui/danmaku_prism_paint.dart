part of 'danmaku_rich_paint.dart';

// 一个排版对应一个固定特效；同一进度的结果不依赖画过的帧数。
class _Prism {
  _Prism(this.effect, _Font font, RichDanmaku rich, this.width, this.start)
    : size = font.size {
    final text = rich.text;
    final stagger =
        effect == DanmakuPrismEffect.wave ||
        effect == DanmakuPrismEffect.arc ||
        effect == DanmakuPrismEffect.fan;
    // 与安卓相同：只有短纯汉字可拆。连字、组合字符、emoji 和双向文字始终整段 shaping。
    final split =
        stagger &&
        text.length > 1 &&
        text.length <= 12 &&
        text.codeUnits.every((c) => c >= 0x4e00 && c <= 0x9fff);
    final stroke = size * (rich.frame ? 0.068 : 0.11);
    runs = [
      for (final part in split ? text.split('') : [text])
        _Run(
          font,
          part,
          const Color(0xffffffff),
          stroke,
          false,
          outlineColor: const Color(0xcc16142c),
        ),
    ];
    if (effect == DanmakuPrismEffect.arc) {
      _pink = font.shape(text, Paint()..color = const Color(0xaaff47ac));
      _cyan = font.shape(text, Paint()..color = const Color(0xaa00ecff));
    }
    final colors = switch (effect) {
      DanmakuPrismEffect.embers || DanmakuPrismEffect.impact => _solar,
      DanmakuPrismEffect.arc ||
      DanmakuPrismEffect.meteor ||
      DanmakuPrismEffect.bubbles => _ice,
      DanmakuPrismEffect.stars || DanmakuPrismEffect.fan => _pearl,
      _ => _aurora,
    };
    _band = math.max(1, math.min(width, size * 5));
    _tint.shader = _spectrum(colors, _band, 0);
  }

  final DanmakuPrismEffect effect;
  final double width;
  final double size;
  final double start;
  late final List<_Run> runs;
  Paragraph? _pink;
  Paragraph? _cyan;
  late final double _band;
  final _tint = Paint()..blendMode = BlendMode.srcIn;
  final _layer = Paint();

  static const _aurora = [
    Color(0xff61f7ff),
    Color(0xffc2acff),
    Color(0xffffa4d1),
    Color(0xfffff1a6),
    Color(0xff61f7ff),
  ];
  static const _solar = [
    Color(0xffff8054),
    Color(0xffffce58),
    Color(0xffffffff),
    Color(0xffffd761),
    Color(0xffff8054),
  ];
  static const _ice = [
    Color(0xff59edff),
    Color(0xffcefffa),
    Color(0xffffffff),
    Color(0xffbba4ff),
    Color(0xff59edff),
  ];
  static const _pearl = [
    Color(0xfffec8ee),
    Color(0xffffffff),
    Color(0xffffebaf),
    Color(0xffffffff),
    Color(0xfffec8ee),
  ];

  static Gradient _spectrum(List<Color> colors, double band, double x) =>
      Gradient.linear(
        Offset(x, 0),
        Offset(x + band, band * 0.15),
        colors,
        const [0, 0.25, 0.5, 0.75, 1],
        TileMode.repeated,
      );

  void dispose() {
    for (final run in runs) {
      run.dispose();
    }
    _pink?.dispose();
    _cyan?.dispose();
  }

  double iconBeat(bool hot, double p) => hot
      ? _pulse(p) * (0.85 + 0.5 * _pulse((p * 4) % 1))
      : 1.45 * _pulse(p * 3.5) + 1.2 * _pulse((p - 0.31) * 2.8);

  void paint(Canvas canvas, Path? frame, double p) {
    _accent(canvas, frame, p);
    canvas.save();
    final pulse = _pulse(p);
    switch (effect) {
      case DanmakuPrismEffect.fan when runs.length == 1:
        canvas.translate(width * 0.06 * pulse, 0);
        canvas.scale(1 - 0.12 * pulse, 1);
        canvas.skew(0.12 * pulse, 0);
      case DanmakuPrismEffect.beat:
        final kick = 0.14 * _pulse((3 * p) % 1) * pulse;
        canvas.translate(0, size * 0.43 * kick);
        canvas.scale(1, 1 - kick);
      case DanmakuPrismEffect.bubbles:
        canvas.translate(0, -0.105 * size * pulse);
      case DanmakuPrismEffect.impact:
        final mass = 1 - 0.18 * _pulse(p * 4) + 0.12 * _pulse((p - 0.24) * 3.5);
        final sx = math.min(1.0, mass);
        canvas.translate(width * (1 - sx) / 2, 0);
        canvas.scale(sx, mass);
      case DanmakuPrismEffect.arc:
        final split = size * 0.095 * _pulse((p - 0.14) * 3);
        if (split > 0) {
          canvas.drawParagraph(
            _pink!,
            Offset(start - split, -_pink!.height / 2),
          );
          canvas.drawParagraph(
            _cyan!,
            Offset(start + split, -_cyan!.height / 2),
          );
        }
      default:
        break;
    }
    // 只给活动特效的字形开一层遮罩，平移光谱而不重建 Paragraph。
    _drawRuns(canvas, p, outline: true);
    final bounds = Rect.fromLTWH(0, -size, width, size * 2);
    canvas.saveLayer(bounds, _layer);
    _drawRuns(canvas, p, outline: false);
    final shift = _band * p;
    canvas.translate(shift, 0);
    canvas.drawRect(bounds.shift(Offset(-shift, 0)), _tint);
    canvas.restore();
    canvas.restore();
  }

  void _drawRuns(Canvas canvas, double p, {required bool outline}) {
    var left = start;
    for (var i = 0; i < runs.length; i++) {
      final run = runs[i];
      final paragraph = outline ? run.outline! : run.fill;
      final origin = Offset(left, -paragraph.height / 2);
      if (runs.length > 1 && effect == DanmakuPrismEffect.fan) {
        final side = (2 * i + 1 - runs.length) / runs.length;
        final cx = left + run.width / 2;
        final opening = _pulse(p);
        final lift = size * 0.16 * opening * (1 - 1.5 * side * side);
        canvas.save();
        canvas.translate(cx, -lift);
        canvas.rotate(side * math.pi * 0.1 * opening);
        canvas.scale(1 - 0.18 * opening, 1);
        canvas.drawParagraph(paragraph, origin.translate(-cx, 0));
        canvas.restore();
      } else {
        final phase = (p * (runs.length + 2) - i) / 3;
        final amplitude = effect == DanmakuPrismEffect.wave
            ? 0.21
            : runs.length > 1
            ? 0.13
            : 0.0;
        canvas.drawParagraph(
          paragraph,
          origin.translate(0, -size * amplitude * _pulse(phase)),
        );
      }
      left += run.width;
    }
  }

  void _accent(Canvas canvas, Path? frame, double p) {
    final alpha = _pulse(p);
    final x = width * p;
    final y = size * 0.61;
    final mid = width / 2;
    final ink = Paint()..strokeWidth = math.max(1, size * 0.045);
    Color light(int argb, [double factor = 1]) =>
        Color(argb).withValues(alpha: alpha * factor);
    void star(double cx, double cy, double radius, [double factor = 1]) {
      ink
        ..color = light(0xfffff6d4, factor)
        ..strokeWidth = math.max(1, radius * 0.32);
      canvas.drawLine(Offset(cx - radius, cy), Offset(cx + radius, cy), ink);
      canvas.drawLine(Offset(cx, cy - radius), Offset(cx, cy + radius), ink);
    }

    switch (effect) {
      case DanmakuPrismEffect.aurora:
      case DanmakuPrismEffect.wave:
        // 极光流色和逐字波浪只改变正文。
        return;
      case DanmakuPrismEffect.fan:
        final half = (width - size * 0.12) * 0.48 * alpha;
        ink.color = light(0xffffbd82, 2 / 3);
        for (var i = -4; i <= 4; i++) {
          final side = i / 4;
          canvas.drawLine(
            Offset(mid, y),
            Offset(mid + half * side, -y + size * 0.27 * side * side),
            ink,
          );
        }
        star(mid, y, size * 0.12);
      case DanmakuPrismEffect.beat:
        final bars = (width * 4 / size).floor().clamp(4, 20);
        final step = width / bars;
        ink.strokeWidth = step * 0.56;
        for (var i = 0; i < bars; i++) {
          final v = _pulse((p * 3 + i * 0.18) % 1);
          final cx = (i + 0.5) * step;
          ink.color = light(i.isEven ? 0xff54f6dc : 0xffff8dd7);
          canvas.drawLine(
            Offset(cx, y),
            Offset(cx, y - size * (0.08 + 0.34 * v * v)),
            ink,
          );
        }
      case DanmakuPrismEffect.bubbles:
        ink.strokeWidth = math.max(1, size * 0.026);
        for (var i = 0; i < 6; i++) {
          final t = (p + i * 0.38) % 1;
          final r = size * (0.06 + 0.12 * t);
          final cx = (i + 0.5) * width / 6 + size * 0.12 * math.sin(8 * t + i);
          final cy = (1 - 2 * t) * y;
          ink
            ..color = light(0xff72ecff, _pulse(t))
            ..style = PaintingStyle.stroke;
          canvas.drawCircle(Offset(cx, cy), r, ink);
          ink.style = PaintingStyle.fill;
          canvas.drawCircle(
            Offset(cx - 0.32 * r, cy - 0.38 * r),
            r * 0.23,
            ink,
          );
        }
      case DanmakuPrismEffect.orbit:
        final rx = width * 0.46;
        ink
          ..color = light(0xffa597ff, 2 / 3)
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1, size * 0.028);
        canvas.drawOval(Rect.fromLTRB(mid - rx, -y, mid + rx, y), ink);
        final angle = p * 2 * math.pi;
        final dx = rx * math.cos(angle);
        final dy = y * math.sin(angle);
        star(mid + dx, dy, size * 0.16);
        ink
          ..color = light(0xffb1faff)
          ..style = PaintingStyle.fill;
        canvas.drawCircle(Offset(mid - dx, -dy), size * 0.078, ink);
      case DanmakuPrismEffect.crystal:
      case DanmakuPrismEffect.arc:
        if (frame != null) {
          if (effect == DanmakuPrismEffect.crystal) {
            canvas.save();
            canvas.clipPath(frame);
            ink
              ..color = light(0xffffffff, 1 / 3)
              ..strokeWidth = 0.34 * size;
            canvas.drawLine(Offset(x - size, size), Offset(x, -size), ink);
            ink.strokeWidth = 0.08 * size;
            canvas.drawLine(
              Offset(x - 0.59 * size, size),
              Offset(x + 0.41 * size, -size),
              ink,
            );
            canvas.restore();
          }
          ink
            ..shader = _spectrum(_aurora, width, x)
            ..style = PaintingStyle.stroke
            ..strokeWidth = size * 0.075
            ..color = light(0xffffffff);
          canvas.drawPath(frame, ink);
          ink.shader = null;
        }
        if (effect == DanmakuPrismEffect.arc) {
          ink
            ..color = light(0xff78ffff)
            ..strokeWidth = size * 0.05;
          canvas.drawLine(Offset(math.max(0, x - size), y), Offset(x, y), ink);
          canvas.drawLine(
            Offset(width - x, -y),
            Offset(math.min(width, width - x + size), -y),
            ink,
          );
        }
        star(x, y, size * 0.18);
        star(width - x, -y, size * 0.13);
      case DanmakuPrismEffect.stars:
      case DanmakuPrismEffect.embers:
        for (var i = 0; i < 6; i++) {
          final t = (p + i * 0.17) % 1;
          final strength = _pulse(t);
          if (effect == DanmakuPrismEffect.stars) {
            star(
              t * width,
              i.isEven ? y : -y,
              size * (0.08 + 0.09 * strength),
              strength,
            );
          } else {
            final dx = (i + 0.25) * width / 6 + t * size * 0.36;
            ink.color = light(i.isEven ? 0xffff8744 : 0xffffda71, strength);
            canvas.drawCircle(
              Offset(dx, y * (1 - 2 * t)),
              size * 0.084 * (1 - t),
              ink,
            );
          }
        }
      case DanmakuPrismEffect.impact:
        final r = width * (0.1 + 0.39 * p);
        ink
          ..style = PaintingStyle.stroke
          ..color = light(0xffffb764);
        canvas.drawOval(Rect.fromLTRB(mid - r, -y * p, mid + r, y * p), ink);
        star(mid - r, -0.75 * y, 0.15 * size);
        star(mid + r, 0.75 * y, 0.15 * size);
      case DanmakuPrismEffect.meteor:
        final head = width - x;
        for (var i = 0; i < 9; i++) {
          ink.color = light(0xff6beaff, (9 - i) / 9);
          final dx = head + i * size * 0.18;
          canvas.drawLine(Offset(dx, y), Offset(dx + size * 0.18, y), ink);
        }
        star(head, y, size * 0.17);
    }
  }
}
