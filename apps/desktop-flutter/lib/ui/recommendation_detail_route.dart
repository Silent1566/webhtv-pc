/// 推荐与人物作品的共用入口：有身份先入页，只有标题才在入口等待搜索。
library;

import 'package:flutter/material.dart';

import '../core/protocol.dart';
import '../core/recommendation_target.dart';
import '../core/tmdb_identity.dart';
import '../state/app_state.dart';
import 'async_action_feedback.dart';
import 'browse_pages.dart';
import 'search_page.dart';

/// 打开 [item] 的详情页。
///
/// 无站点仍可显示元数据，但不发站源请求，也不创建播放身份。
Future<void> openRecommendationDetail(
  BuildContext context,
  AppState state,
  TmdbItem item, {
  required Site? site,
  Future<void> Function(Widget detail)? pushDetail,
  Future<void> Function()? onTitleFallback,
  bool showFeedback = true,
}) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
  Future<void> push(Widget detail) => pushDetail?.call(detail) ??
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => detail));

  if (item.hasWorkIdentity) {
    await push(_RecommendationDetail(state: state, site: site, item: item));
    return;
  }
  // 人物页在调用异步作品回调前已经持有一条路由级反馈；此时复用它的等待
  // 状态，不重复占用同一入口锁，否则第二次 begin 会被自己的防重入挡掉。
  final feedback = showFeedback
      ? AsyncActionFeedback.begin(context, '正在查找详情：${item.title}')
      : null;
  if (showFeedback && feedback == null) return;
  try {
    final target = await resolveRecommendationTarget(
      item: item,
      site: site,
      similarityPercent: state.searchSimilarity,
      // 与换源浮层同一口径（安卓 startInlineSourceSearch 也是 quick）。
      search: (site, keyword) async =>
          (await state.search(site, keyword: keyword, quick: true))?.list,
    );
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
    if (feedback != null) {
      if (!feedback.isCurrent) return;
      feedback.dismiss();
      // 路由接管后立即释放入口锁，避免目标页停留期间锁住同一入口。
      feedback.close();
    }
    switch (target) {
      case RecommendationSiteTarget(:final vod):
      case RecommendationNavSourceTarget(:final vod):
        await push(DetailPage(state: state, vod: vod, siteOverride: site));
      case RecommendationTitleSearchTarget(:final title):
        if (onTitleFallback != null) {
          await onTitleFallback();
          return;
        }
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => SearchRoutePage(
              title: '搜索站源',
              child: SearchPage(state: state, initialKeyword: title),
            ),
          ),
        );
    }
  } finally {
    feedback?.close();
  }
}

/// 站源命中只更新当前路由的详情参数，不替换路由或重建详情页 State。
class _RecommendationDetail extends StatefulWidget {
  const _RecommendationDetail({
    required this.state,
    required this.site,
    required this.item,
  });

  final AppState state;
  final Site? site;
  final TmdbItem item;

  @override
  State<_RecommendationDetail> createState() => _RecommendationDetailState();
}

class _RecommendationDetailState extends State<_RecommendationDetail> {
  late Vod _vod = recommendationFallbackVod(widget.item);

  @override
  Widget build(BuildContext context) => DetailPage(
    state: widget.state,
    siteOverride: widget.site,
    key: _vod.isFolder && !isBridgeFolderVodId(_vod.vodId)
        ? ValueKey(_vod.vodId)
        : null,
    vod: _vod,
    onSourceMatched: (vod) => setState(() => _vod = vod),
  );
}
