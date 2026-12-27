part of 'companion_panel.dart';

Color _accent(Persona? actor) {
  const palette = [
    Color(0xffc6b5ff),
    Color(0xffffbea2),
    Color(0xff91ddff),
    Color(0xffb1f2c4),
    Color(0xffffb8db),
  ];
  final seed = (actor?.id ?? '').runes.fold<int>(
    0,
    (hash, c) => (31 * hash + c) % palette.length,
  );
  return palette[seed];
}

String _mood(CompanionSession s) =>
    s.busy && s.emotion == 'neutral' ? 'thinking' : s.emotion;

class _Portrait extends StatelessWidget {
  const _Portrait(this.actor, {this.mood = 'neutral', this.size = 32});
  final Persona? actor;
  final String mood;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (label, tilt, lift) = switch (mood) {
      'happy' || 'amused' || 'touched' => ('开心', .025, -.06),
      'surprised' => ('疑惑', -.055, -.025),
      'thinking' => ('思考中', .04, .025),
      'sleepy' => ('困倦', -.025, .04),
      'annoyed' => ('不悦', -.025, 0.0),
      _ => ('陪看', 0.0, 0.0),
    };
    final still = MediaQuery.disableAnimationsOf(context);
    final duration = still ? Duration.zero : const Duration(milliseconds: 240);
    return Semantics(
      container: true,
      image: true,
      label: '${actor?.name ?? '影伴'} · $label',
      child: AnimatedRotation(
        duration: duration,
        turns: still ? 0 : tilt,
        curve: Curves.easeOutBack,
        child: AnimatedSlide(
          duration: duration,
          offset: Offset(0, still ? 0 : lift),
          curve: Curves.easeOut,
          child: CustomPaint(
            size: Size.square(size),
            painter: _Kitten(_accent(actor), mood),
          ),
        ),
      ),
    );
  }
}

/// The ear silhouette, cheeks and expression are drawn locally for every role.
class _Kitten extends CustomPainter {
  const _Kitten(this.tint, this.mood);
  final Color tint;
  final String mood;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 40);
    final p = Paint()..color = tint;
    canvas.drawCircle(const Offset(20, 20), 20, p);
    p.color = const Color(0xff242342);
    final face = Path()
      ..moveTo(6, 20)
      ..lineTo(7, 8)
      ..quadraticBezierTo(8, 5, 16, 12)
      ..quadraticBezierTo(20, 11, 24, 12)
      ..quadraticBezierTo(32, 5, 33, 8)
      ..lineTo(34, 20)
      ..cubicTo(40, 39, 0, 39, 6, 20);
    canvas.drawPath(face, p);
    p.strokeWidth = 2.3;
    p.strokeCap = StrokeCap.round;
    final happy = ['happy', 'touched', 'amused'].contains(mood);
    final puzzled = mood == 'surprised';
    for (final x in [14.0, 26.0]) {
      p.color = const Color(0xffff9baf);
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(x < 20 ? 10 : 30, 26),
          width: 4,
          height: 2.5,
        ),
        p,
      );
      p.color = const Color(0xfffff8eb);
      if (happy) {
        p.style = PaintingStyle.stroke;
        canvas.drawPath(
          Path()
            ..moveTo(x - 2.3, 22)
            ..quadraticBezierTo(x, 17.5, x + 2.3, 22),
          p,
        );
        p.style = PaintingStyle.fill;
      } else if (mood == 'sleepy' || mood == 'annoyed') {
        canvas.drawLine(
          Offset(x - 2, 22),
          Offset(
            x + 2,
            mood == 'sleepy'
                ? 22
                : x < 20
                ? 24
                : 20,
          ),
          p,
        );
      } else {
        final center = Offset(
          mood == 'thinking' ? x + 1.5 : x,
          mood == 'thinking' ? 19 : 21,
        );
        canvas.drawOval(
          Rect.fromCenter(
            center: center,
            width: puzzled ? 5 : 3.5,
            height: puzzled ? 6 : 5,
          ),
          p,
        );
      }
    }
    if (puzzled) {
      canvas.drawCircle(const Offset(20, 26), 2, p);
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(17, 25)
          ..quadraticBezierTo(20, happy ? 32 : 28, 23, 25),
        p
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }
  }

  @override
  bool shouldRepaint(_Kitten oldDelegate) =>
      oldDelegate.tint != tint || oldDelegate.mood != mood;
}
