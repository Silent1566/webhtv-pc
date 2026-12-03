/// 星级行：五颗星 + 数字分数，或一行「未评分」。
///
/// 从 `detail_comments_section.dart` 抽出来，短评与影评共用一套：两处各画一遍星，
/// 迟早画出不同的星宽、不同的半星阈值，而它们在同一页上下相邻，差异一眼可见。
///
/// 版式约定（`DESIGN.md`「详情页短评与星级评分」）：
/// - 星级行**独占一行**，不塞进元信息：元信息是长短不一的灰字，星星跟在里面会每条
///   换一个 x 起算点；独占一行后纵向连起来就是一张评分表。
/// - **未评分写「未评分」，不画满格空星**：空星会被读成「0 星 / 很差」。
/// - 分数用**表格字形**（[tabular]），`10.0 / 8.0 / 6.5` 同宽，数字列不抖。
/// - 读屏只念一句「来源 评分 N 分（满分 10）」，星形 `ExcludeSemantics` 掉。
library;

import 'package:flutter/material.dart';

import 'tokens.dart';

class ExternalRatingStars extends StatelessWidget {
  const ExternalRatingStars({
    super.key,
    required this.halfStars,
    required this.scoreOutOfTen,
    required this.sourceLabel,
    this.keyPrefix = 'detail-comment',
    this.index = 0,
  });

  /// 半星步进 0..10（[ExternalComment.ratingHalfStars] / [ExternalReview.ratingHalfStars]）。
  final int halfStars;

  /// 10 分制分数，只用于显示文案。
  final double scoreOutOfTen;

  /// 读屏用的来源名（豆瓣 / Bangumi）。
  final String sourceLabel;

  /// 测试用键前缀：短评是 `detail-comment`，影评是 `detail-review`。
  final String keyPrefix;

  /// 同一列表内的序号：键里带上它，测试才能逐条定位。
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final score = scoreOutOfTen.toStringAsFixed(1);
    if (halfStars == 0) {
      return Semantics(
        label: '未评分',
        container: true,
        child: ExcludeSemantics(
          child: Text(
            '未评分',
            key: ValueKey('$keyPrefix-unrated-$index'),
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
      );
    }

    final full = halfStars ~/ 2;
    final half = halfStars.isOdd ? 1 : 0;
    final empty = 5 - full - half;
    // 星等琥珀只用在「已经拿到的那部分星」上；半星的左半也是实心，因此同色。
    // 空星用 outline：它只是「满格 5 颗」的刻度，不该抢正文注意力。
    final filledColor = context.semanticColors.magnitude;
    return Semantics(
      label: '$sourceLabel评分 $score 分（满分 10）',
      container: true,
      child: ExcludeSemantics(
        child: Row(
          key: ValueKey('$keyPrefix-rating-$index'),
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                for (var s = 0; s < full; s++)
                  Icon(Icons.star_rounded, size: 15, color: filledColor),
                for (var s = 0; s < half; s++)
                  Icon(Icons.star_half_rounded, size: 15, color: filledColor),
                for (var s = 0; s < empty; s++)
                  Icon(
                    Icons.star_outline_rounded,
                    size: 15,
                    color: theme.colorScheme.outline,
                  ),
              ],
            ),
            Text(
              score,
              key: ValueKey('$keyPrefix-score-$index'),
              style: tabular(theme.textTheme.labelLarge!)
                  .copyWith(color: theme.colorScheme.onSurface),
            ),
          ],
        ),
      ),
    );
  }
}
