import 'package:flutter/material.dart';

enum CinematicTitleScale { hero, detail }

class CinematicTitle extends StatelessWidget {
  const CinematicTitle({
    super.key,
    required this.text,
    required this.scale,
    required this.style,
    this.textKey,
  });

  final String text;
  final CinematicTitleScale scale;
  final TextStyle? style;
  final Key? textKey;

  double _fontSize(double width) {
    final base = switch (scale) {
      CinematicTitleScale.hero => 52.0,
      CinematicTitleScale.detail => 42.0,
    };
    if (width >= 1080) return base;
    if (width >= 760) return base - 4;
    return base - 8;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final colorScheme = Theme.of(context).colorScheme;
      final titleColor = Color.lerp(
        colorScheme.onSurface,
        colorScheme.primary,
        0.42,
      )!;
      return Text(
        text,
        key: textKey,
        semanticsLabel: text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: (style ?? const TextStyle()).copyWith(
          color: titleColor,
          fontFamily: 'MaShanZheng',
          fontWeight: FontWeight.w400,
          fontSize: _fontSize(width),
          height: 1.04,
          letterSpacing: 0,
        ),
      );
    },
  );
}
