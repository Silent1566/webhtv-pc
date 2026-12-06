import 'dart:math' as math;

import 'package:flutter/material.dart';

TextStyle? posterCaptionTitleStyle(ThemeData theme) =>
    theme.textTheme.bodyMedium?.copyWith(fontSize: 13, height: 1.2);

TextStyle? posterCaptionSubtitleStyle(ThemeData theme) =>
    theme.textTheme.bodySmall?.copyWith(
      fontSize: 11,
      height: 1.2,
      color: theme.colorScheme.onSurfaceVariant,
    );

/// A fixed-row poster grid reserves space for its tallest one-line caption.
double posterCaptionExtent(
  BuildContext context, {
  required double width,
  required double minimum,
  required Iterable<({String title, String? subtitle})> captions,
  double lineGap = 0,
}) {
  final defaults = DefaultTextStyle.of(context);
  final theme = Theme.of(context);
  final bold = MediaQuery.boldTextOf(context);
  final lineHeight = MediaQuery.maybeLineHeightScaleFactorOverrideOf(context);
  final letterSpacing = MediaQuery.maybeLetterSpacingOverrideOf(context);
  final wordSpacing = MediaQuery.maybeWordSpacingOverrideOf(context);
  TextStyle effectiveStyle(TextStyle? style) {
    final base = style == null || style.inherit
        ? defaults.style.merge(style)
        : style;
    return base.copyWith(
      fontWeight: bold ? FontWeight.bold : null,
      height: lineHeight,
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
    );
  }

  final titleStyle = effectiveStyle(posterCaptionTitleStyle(theme));
  final subtitleStyle = effectiveStyle(posterCaptionSubtitleStyle(theme));
  final painter = TextPainter(
    textAlign: TextAlign.center,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: 1,
    ellipsis: '…',
    textWidthBasis: defaults.textWidthBasis,
    textHeightBehavior:
        defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context),
  );
  double measure(String text, TextStyle style) {
    painter.text = TextSpan(text: text, style: style);
    painter.layout(maxWidth: width);
    return painter.height;
  }

  var extent = minimum;
  final titles = <String, double>{};
  final subtitles = <String, double>{};
  try {
    for (final caption in captions) {
      final title = titles.putIfAbsent(
        caption.title,
        () => measure(caption.title, titleStyle),
      );
      final subtitle = caption.subtitle;
      final extra = subtitle == null
          ? 0.0
          : lineGap +
                subtitles.putIfAbsent(
                  subtitle,
                  () => measure(subtitle, subtitleStyle),
                );
      extent = math.max(extent, title + extra);
    }
  } finally {
    painter.dispose();
  }
  return extent;
}
