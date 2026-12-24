import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/detail_ratings.dart';
import '../core/meta_pipeline.dart';
import '../services/external_url.dart';
import 'common.dart';
import 'toast.dart';
import 'tokens.dart';

/// Static scores: one star per label, no placeholder or navigation affordance.
class DetailRatingTags extends StatelessWidget {
  const DetailRatingTags({
    super.key,
    this.ratings = const DetailRatings(),
    this.tmdbRating = 0,
    this.sourceOrder,
    this.mode = MetaFieldMode.aggregate,
    this.showTmdbRating = true,
  });

  final DetailRatings ratings;
  final double tmdbRating;
  final List<RatingSource>? sourceOrder;
  final MetaFieldMode mode;
  final bool showTmdbRating;

  static final RegExp _scorePattern = RegExp(
    r'^(\d+(?:\.\d+)?)(?:%|/10|/100|/5|/4)?$',
  );

  /// 返回当前配置下是否会渲染至少一个评分标签（供页面判断优先模式下是否跳过追加标签）。
  static bool hasVisibleScore({
    DetailRatings ratings = const DetailRatings(),
    double tmdbRating = 0,
    List<RatingSource>? sourceOrder,
    bool showTmdbRating = true,
  }) {
    final bySource = <RatingSource, DetailRatingEntry>{
      for (final entry in ratings.entries) entry.source: entry,
    };
    final order = sourceOrder ?? RatingSource.values;
    for (final source in order) {
      if (source == RatingSource.tmdb) {
        if (showTmdbRating &&
            tmdbRating.isFinite &&
            tmdbRating > 0 &&
            tmdbRating <= 10) {
          return true;
        }
        continue;
      }
      final entry = bySource[source];
      if (entry != null && isValidScore(entry)) return true;
    }
    return false;
  }

  static bool isValidScore(DetailRatingEntry entry) {
    final text = entry.valueLabel.trim();
    final match = _scorePattern.firstMatch(text);
    if (match == null) return false;
    final value = double.tryParse(match.group(1)!);
    final max = entry.source.maxValidValue;
    return value != null && value.isFinite && value > 0 && value <= max;
  }

  @override
  Widget build(BuildContext context) {
    final bySource = <RatingSource, DetailRatingEntry>{
      for (final entry in ratings.entries) entry.source: entry,
    };
    final order = sourceOrder ?? RatingSource.values;
    final seen = <RatingSource>{};
    final chips = <Widget>[];
    for (final source in order) {
      if (!seen.add(source)) continue;
      if (source == RatingSource.tmdb) {
        if (showTmdbRating &&
            tmdbRating.isFinite &&
            tmdbRating > 0 &&
            tmdbRating <= 10) {
          chips.add(
            TagChip(
              keyValue: 'tmdb-detail-rating',
              label: '${RatingBrand.tmdb} ${tmdbRating.toStringAsFixed(1)}',
              icon: Icons.star,
              emphasized: true,
            ),
          );
          if (mode == MetaFieldMode.priority) break;
        }
        continue;
      }
      final entry = bySource[source];
      if (entry == null || !isValidScore(entry)) continue;
      chips.add(
        Tooltip(
          message: entry.detail.isEmpty
              ? '${entry.source.label} ${entry.valueLabel}'
              : '${entry.source.label} ${entry.valueLabel} · ${entry.detail}',
          child: TagChip(
            keyValue: 'detail-rating-tag-${entry.source.key}',
            label: '${entry.source.label} ${entry.valueLabel}',
            icon: Icons.star,
            emphasized: true,
          ),
        ),
      );
      if (mode == MetaFieldMode.priority) break;
    }
    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(
      key: const ValueKey('detail-rating-tags'),
      spacing: AppSpace.sm,
      runSpacing: AppSpace.xs,
      children: chips,
    );
  }

}

/// Footer navigation only; supplied ratings share the page's existing query.
class DetailRatingsSection extends StatelessWidget {
  const DetailRatingsSection({
    super.key,
    required this.request,
    this.ratings,
    this.sourceOrder,
    this.onOpen,
    this.onCopy,
    this.keyPrefix = 'detail-ratings',
  });
  final DetailRatingRequest request;

  /// 页面已经查好的评分（与评分标签共用同一轮查询）。为空时只按
  /// [request] 拼静态外链——外链不需要网络。
  final DetailRatings? ratings;
  final List<RatingSource>? sourceOrder;
  final Future<bool> Function(String url)? onOpen;
  final Future<void> Function(String url)? onCopy;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    // 页面还没开始查询（或没有评分服务）时，退化成「只按 request 拼静态外链」：
    // 外链不依赖网络，没理由跟着评分的加载状态一起缺席。
    final value = ratings;
    return _links(
      context,
      value == null || value.entries.isEmpty
          ? DetailRatingRules.build(request: request)
          : value,
    );
  }

  Widget _links(BuildContext context, DetailRatings values) {
    final openBySource = <RatingSource, DetailRatingEntry>{
      for (final entry in values.entries)
        if (entry.canOpen) entry.source: entry,
    };
    final links = <DetailRatingEntry>[];
    final added = <RatingSource>{};
    final preferred = sourceOrder;
    if (preferred != null && preferred.isNotEmpty) {
      for (final source in preferred) {
        final entry = openBySource[source];
        if (entry != null && added.add(source)) {
          links.add(entry);
        }
      }
    }
    for (final source in RatingSource.values) {
      final entry = openBySource[source];
      if (entry != null && added.add(source)) {
        links.add(entry);
      }
    }
    if (links.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 不发丝线（2026-11-12 用户反馈）：它把推荐行与外部链接切成两段。
          // 间隔由 `SectionHeader` 的上 24 / 下 10 承担，与其它区块同一套节奏。
          SectionHeader(title: '外部链接', keyValue: '$keyPrefix-section'),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              for (final entry in links)
                OutlinedButton.icon(
                  key: ValueKey('$keyPrefix-${entry.source.key}'),
                  onPressed: () => unawaited(_open(context, entry.url)),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: Text(entry.source.label),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _open(BuildContext context, String url) async {
    var opened = false;
    try {
      opened = await onOpen?.call(url) ?? (await ExternalUrl.open(url)).ok;
    } catch (_) {}
    if (opened) return;
    var copied = false;
    try {
      if (onCopy != null) {
        await onCopy!(url);
      } else {
        await Clipboard.setData(ClipboardData(text: url));
      }
      copied = true;
    } catch (_) {}
    if (!context.mounted) return;
    showToast(copied ? '无法打开浏览器，已复制链接' : '无法打开浏览器或复制链接', kind: ToastKind.error);
  }
}
