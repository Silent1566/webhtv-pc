/// 详情页「影评」区块：标题 → 星级 → 摘要 → 元信息 → 读全文 / 到豆瓣。
///
/// 与短评（[ExternalCommentsSection]）分开建模的理由不是「长得不一样」，而是
/// **数据契约不一样**：短评是 4 行以内的整段文字，影评是「截断的摘要 + 另一次请求
/// 才拿得到的全文」。把两者塞进一张卡片，用户就分不清眼前这段是全文还是开头。
///
/// 版式沿用详情页既有约定（`DESIGN.md`）：整块无底板、单列左对齐、留白分组，
/// 分节用 [SectionHeader]，标题行右侧挂来源徽标。
library;

import 'package:flutter/material.dart';

import '../core/external_detail_meta.dart';
import 'common.dart';
import 'external_rating_stars.dart';
import 'tokens.dart';

/// 影评列表。
class ExternalReviewsSection extends StatelessWidget {
  const ExternalReviewsSection({
    super.key,
    required this.page,
    this.loadingMore = false,
    this.onLoadMore,
    this.onOpen,
    this.onOpenUrl,
    this.fallbackUrl = '',
    this.failed = false,
    this.onRetry,
  });

  final ExternalReviewPage page;

  /// 「加载更多影评」是否在途。
  final bool loadingMore;
  final VoidCallback? onLoadMore;

  /// 打开一篇影评的全文。
  final ValueChanged<ExternalReview>? onOpen;

  /// 用系统浏览器打开豆瓣原文（图片与排版保真的兜底）。
  final ValueChanged<String>? onOpenUrl;
  final String fallbackUrl;

  /// 首屏请求失败。**必须与「没有影评」分开**：豆瓣限流时给的是空结果，
  /// 直接写「暂无影评」等于把一次故障说成作品事实。
  final bool failed;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (page.isEmpty && !failed) return const SizedBox.shrink();
    if (page.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          key: const ValueKey('detail-external-reviews'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(title: '影评'),
            Text(
              '影评暂时无法加载',
              key: const ValueKey('detail-reviews-failed'),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: AppSpace.xs),
            Row(
              children: [
                if (onRetry != null)
                  TextButton(
                    key: const ValueKey('detail-reviews-retry'),
                    onPressed: onRetry,
                    child: const Text('重试'),
                  ),
                if (fallbackUrl.isNotEmpty && onOpenUrl != null)
                  TextButton(
                    key: const ValueKey('detail-reviews-source'),
                    onPressed: () => onOpenUrl!(fallbackUrl),
                    child: const Text('到豆瓣查看影评'),
                  ),
              ],
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(AppSpace.md),
      child: Column(
        key: const ValueKey('detail-external-reviews'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: page.total > page.reviews.length
                ? '影评（${page.reviews.length}/${page.total}）'
                : '影评（${page.reviews.length}）',
            trailing: TagChip(
              keyValue: 'detail-reviews-source-badge',
              label: page.reviews.first.sourceLabel,
              icon: Icons.article_outlined,
            ),
          ),
          for (var i = 0; i < page.reviews.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.md),
              child: _reviewCard(context, page.reviews[i], i),
            ),
          if (page.hasMore)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('detail-reviews-more'),
                onPressed: loadingMore ? null : onLoadMore,
                icon: loadingMore
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more, size: 18),
                label: Text(loadingMore ? '加载中…' : '加载更多影评'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _reviewCard(BuildContext context, ExternalReview review, int index) {
    final theme = Theme.of(context);
    return Column(
      key: ValueKey('detail-review-item-$index'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (review.title.isNotEmpty) ...[
          Text(
            review.title,
            key: ValueKey('detail-review-title-$index'),
            style: theme.textTheme.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: AppSpace.xs),
        ],
        ExternalRatingStars(
          halfStars: review.ratingHalfStars,
          scoreOutOfTen: review.ratingOutOfTen,
          sourceLabel: review.sourceLabel,
          keyPrefix: 'detail-review',
          index: index,
        ),
        if (review.hasAbstract) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            review.abstractText,
            key: ValueKey('detail-review-abstract-$index'),
            style: theme.textTheme.bodyMedium,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: AppSpace.xs),
        Text(
          [
            if (review.author.isNotEmpty) review.author,
            if (review.votes > 0) '${review.votes} 有用',
            if (review.replies > 0) '${review.replies} 回复',
            if (review.date.isNotEmpty) review.date.split(' ').first,
          ].join(' · '),
          key: ValueKey('detail-review-meta-$index'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
        Row(
          children: [
            TextButton(
              key: ValueKey('detail-review-open-$index'),
              onPressed: onOpen == null ? null : () => onOpen!(review),
              child: const Text('阅读全文'),
            ),
            if (review.url.isNotEmpty && onOpenUrl != null)
              TextButton(
                key: ValueKey('detail-review-source-$index'),
                onPressed: () => onOpenUrl!(review.url),
                child: const Text('到豆瓣'),
              ),
          ],
        ),
      ],
    );
  }
}

/// 影评全文阅读面板。
///
/// 为什么是弹窗而不是把正文铺进详情页：一篇影评实测 1700–2300 字、20 段以上，
/// 直接展开会把下面的推荐行与外部链接推到很远，而详情页的主要动作是「播」。
/// 弹窗还让「读完关掉继续看」变成一次点击。
class ExternalReviewReader extends StatefulWidget {
  const ExternalReviewReader({
    super.key,
    required this.review,
    required this.load,
    this.onOpenUrl,
  });

  final ExternalReview review;

  /// 取正文段落；失败返回空列表。
  final Future<List<String>> Function() load;
  final ValueChanged<String>? onOpenUrl;

  @override
  State<ExternalReviewReader> createState() => _ExternalReviewReaderState();
}

class _ExternalReviewReaderState extends State<ExternalReviewReader> {
  List<String> _paragraphs = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final paragraphs = await widget.load();
    if (!mounted) return;
    setState(() {
      _paragraphs = paragraphs;
      _loading = false;
      _failed = paragraphs.isEmpty;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final review = widget.review;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpace.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      review.title,
                      key: const ValueKey('detail-review-reader-title'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('detail-review-reader-close'),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
              Text(
                [
                  if (review.author.isNotEmpty) review.author,
                  if (review.votes > 0) '${review.votes} 有用',
                  if (review.date.isNotEmpty) review.date.split(' ').first,
                ].join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Flexible(
                child: SingleChildScrollView(
                  key: const ValueKey('detail-review-reader-body'),
                  child: _body(context, theme),
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (review.url.isNotEmpty && widget.onOpenUrl != null)
                    TextButton(
                      key: const ValueKey('detail-review-reader-source'),
                      onPressed: () => widget.onOpenUrl!(review.url),
                      child: const Text('到豆瓣阅读全文（含图片）'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, ThemeData theme) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpace.lg),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_failed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '正文加载失败',
            key: const ValueKey('detail-review-reader-failed'),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: AppSpace.xs),
          TextButton(
            key: const ValueKey('detail-review-reader-retry'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < _paragraphs.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Text(
              _paragraphs[i],
              key: ValueKey('detail-review-paragraph-$i'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
