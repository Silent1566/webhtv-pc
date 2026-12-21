import 'package:flutter/material.dart';

import '../core/qr_code.dart';

/// Pure Flutter QR presentation with a four-module quiet zone.
final class QrCodeView extends StatelessWidget {
  const QrCodeView({super.key, required this.data, this.size = 220, this.background = Colors.white, this.foreground = Colors.black});
  final String data;
  final double size;
  final Color background, foreground;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _QrCodePainter(QrCode.encode(data), foreground: foreground, background: background),
  );
}

final class _QrCodePainter extends CustomPainter {
  const _QrCodePainter(this.code, {required this.foreground, required this.background});
  final QrCode code;
  final Color foreground, background;

  @override
  void paint(Canvas canvas, Size size) {
    final backgroundPaint = Paint()..color = background;
    canvas.drawRect(Offset.zero & size, backgroundPaint);
    const quiet = 4;
    final modules = code.size + quiet * 2;
    final unit = size.shortestSide / modules;
    final paint = Paint()..color = foreground;
    for (var y = 0; y < code.size; y++) {
      for (var x = 0; x < code.size; x++) {
        if (!code.bits[y][x]) continue;
        canvas.drawRect(Rect.fromLTWH((x + quiet) * unit, (y + quiet) * unit, unit, unit), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrCodePainter oldDelegate) =>
      oldDelegate.code.version != code.version || oldDelegate.code.bits != code.bits || oldDelegate.foreground != foreground || oldDelegate.background != background;
}
