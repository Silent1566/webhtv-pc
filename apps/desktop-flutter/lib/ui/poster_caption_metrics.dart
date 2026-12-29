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

/// Fixed O(1) caption height for a poster card with one title line and one
/// optional subtitle line. Avoids O(N) full-list text measurement and prevents
/// row-height shifts (scroll jumps) when appended pages introduce remarks.
double posterCaptionFixedExtent(
  BuildContext context, {
  required double width,
  required double minimum,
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
  try {
    painter.text = TextSpan(text: '星海Mg', style: titleStyle);
    painter.layout(maxWidth: width);
    final titleHeight = painter.height;
    painter.text = TextSpan(text: '星海Mg', style: subtitleStyle);
    painter.layout(maxWidth: width);
    final subtitleHeight = painter.height;
    return math.max(minimum, titleHeight + lineGap + subtitleHeight);
  } finally {
    painter.dispose();
  }
}

typedef _CaptionLayout = ({
  double width,
  TextStyle title,
  TextStyle subtitle,
  TextDirection direction,
  TextScaler scaler,
  Locale? locale,
  TextWidthBasis widthBasis,
  TextHeightBehavior? heightBehavior,
});

/// 只保留本页上次布局的行高，不持有 TextPainter 或 BuildContext。
/// 超出上限的文本仍参与本次精确测量和去重，只是不跨布局保留。
class PosterCaptionCache {
  static const _limitPerStyle = 1024;
  _CaptionLayout? _layout;
  Map<String, double> _titles = const {};
  Map<String, double> _subtitles = const {};

  void clear() {
    _layout = null;
    _titles = _subtitles = const {};
  }

  static Map<String, double> _bounded(Map<String, double> heights) =>
      heights.length <= _limitPerStyle
          ? heights
          : Map.fromEntries(heights.entries.take(_limitPerStyle));
}

// 进入批处理的下限与分块大小分开，100 个聚合分组也能受益。
const _minCaptionBatch = 32;

// 一段最多 128 个短标题。由引擎按换行分别生成真实行度量，不能按
// 字数或固定样例推测宽高。超宽、特殊字符和首尾行高有差异时仍单独排版。
final _simpleCaption = RegExp(r'^[a-zA-Z0-9\u4e00-\u9fff][ a-zA-Z0-9\u4e00-\u9fff]*$');

void _measureShortLines(
  Iterable<String> texts,
  _CaptionLayout layout,
  TextStyle style,
  Map<String, double> heights,
) {
  const chunkSize = 128;
  final unique = {
    for (final text in texts)
      if (text.length <= 32 && !text.endsWith(' ') && _simpleCaption.hasMatch(text))
        text,
  };
  if (unique.length < _minCaptionBatch) return;
  final painter = TextPainter(
    textDirection: layout.direction,
    textScaler: layout.scaler,
    locale: layout.locale,
    textWidthBasis: layout.widthBasis,
    textHeightBehavior: layout.heightBehavior,
  );
  final batch = <String>[];
  void flush() {
    painter.text = TextSpan(text: batch.join('\n'), style: style);
    painter.layout();
    final lines = painter.computeLineMetrics();
    if (lines.length != batch.length) return;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.width + 1 < layout.width) heights[batch[i]] = line.height;
    }
  }

  try {
    for (final text in unique) {
      batch.add(text);
      if (batch.length == chunkSize) {
        flush();
        batch.clear();
      }
    }
    if (batch.isNotEmpty) flush();
  } finally {
    painter.dispose();
  }
}

/// A fixed-row poster grid reserves space for its tallest one-line caption.
double posterCaptionExtent(
  BuildContext context, {
  required double width,
  required double minimum,
  required Iterable<({String title, String? subtitle})> captions,
  PosterCaptionCache? cache,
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
  final layout = (
    width: width,
    title: titleStyle,
    subtitle: subtitleStyle,
    direction: Directionality.of(context),
    scaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    widthBasis: defaults.textWidthBasis,
    heightBehavior:
        defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context),
  );
  final previous = cache?._layout == layout ? cache : null;
  TextPainter? painter;
  double measure(String text, TextStyle style) {
    final active = painter ??= TextPainter(
      textAlign: TextAlign.center,
      textDirection: layout.direction,
      textScaler: layout.scaler,
      locale: layout.locale,
      maxLines: 1,
      ellipsis: '…',
      textWidthBasis: layout.widthBasis,
      textHeightBehavior: layout.heightBehavior,
    );
    active.text = TextSpan(text: text, style: style);
    active.layout(maxWidth: width);
    return active.height;
  }

  var extent = minimum;
  final titles = <String, double>{};
  final subtitles = <String, double>{};
  final behavior = layout.heightBehavior;
  final cold = cache != null && previous == null &&
      layout.direction == TextDirection.ltr &&
      (behavior == null ||
          (behavior.applyHeightToFirstAscent && behavior.applyHeightToLastDescent));
  final rows = cold ? captions.toList(growable: false) : captions;
  if (cold && rows.length >= _minCaptionBatch) {
    _measureShortLines(rows.map((c) => c.title), layout, titleStyle, titles);
    _measureShortLines(
      rows.map((c) => c.subtitle).whereType<String>(),
      layout,
      subtitleStyle,
      subtitles,
    );
  }
  try {
    for (final caption in rows) {
      final title = titles.putIfAbsent(
        caption.title,
        () => previous?._titles[caption.title] ?? measure(caption.title, titleStyle),
      );
      final subtitle = caption.subtitle;
      final extra = subtitle == null
          ? 0.0
          : lineGap +
                subtitles.putIfAbsent(
                  subtitle,
                  () => previous?._subtitles[subtitle] ?? measure(subtitle, subtitleStyle),
                );
      extent = math.max(extent, title + extra);
    }
  } finally {
    painter?.dispose();
  }
  cache
    ?.._layout = layout
    .._titles = PosterCaptionCache._bounded(titles)
    .._subtitles = PosterCaptionCache._bounded(subtitles);
  return extent;
}
