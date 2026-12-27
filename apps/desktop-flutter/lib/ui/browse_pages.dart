/// 浏览页：首页/分类 + 详情（§17.2 首页/分类页、详情页）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/scheduler.dart';

import '../core/app_error.dart';
import '../core/navigation_playback.dart';
import '../core/navigation_playback_target.dart';
import '../core/resume_matching.dart';
import '../services/navigation_playback_session.dart';
import '../core/episode_manual_match.dart';
import '../core/episode_range.dart';
import '../core/episode_aggregation.dart';
import '../core/explicit_episode.dart';
import 'glass_dialog.dart';
import 'glass_widgets.dart';
import 'shell_navigation.dart';
import 'wallpaper_backdrop.dart';
import 'backdrop_scrim.dart';
import 'episode_version_dialog.dart';
import 'history_progress_picker.dart';
import 'history_resume_seed.dart';
import '../core/history_cross_site.dart';
import '../core/history_view.dart';
import '../core/detail_play_label.dart';
import '../core/media_spec.dart';
import '../core/poster_badge.dart';
import '../core/detail_ratings.dart';
import '../core/detail_source_merge.dart';
import '../core/external_detail_meta.dart';
import '../core/external_meta.dart';
import '../core/meta_source.dart';
import '../core/meta_pipeline.dart';
import '../core/related_videos.dart';
import '../core/playback_platform.dart';
import '../core/protocol.dart';
import '../core/push_parser.dart';
import '../core/recommendation_target.dart';
import '../core/site_group.dart';
import '../core/spider_account.dart';
import '../core/source_meta_resolver.dart';
import '../core/source_swap.dart';
import '../core/tmdb_detail_model.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_match_policy.dart';
import '../core/tmdb_season.dart';
import '../core/tmdb_source_payload.dart';
import '../core/tmdb_media.dart';
import '../core/tmdb_playback.dart';
import '../core/tmdb_title.dart';
import '../services/ai_episode_season_service.dart';
import '../services/ai_season_mapping_service.dart';
import '../services/detail_entry_trace.dart';
import 'detail_entry_layout_probe.dart';
import '../services/detail_load_trace.dart';
import '../services/spider_router.dart';
import '../services/site_service.dart';
import '../services/storage.dart';
import '../services/tmdb_season_service.dart';
import '../services/ui_preferences_store.dart';
import '../services/external_meta_service.dart';
import '../state/app_state.dart';
import '../state/detail_ratings_state.dart';
import '../state/playback_source_context.dart';
import '../state/search_state.dart';
import 'folder_browser_page.dart';
import '../state/tmdb_state.dart';
import 'ai_content/ai_recommendation_section.dart';
import 'ai_settings_page.dart';
import 'poster_caption_metrics.dart';
import 'poster_image.dart';
import 'async_action_feedback.dart';
import 'browser_component_settings.dart';
import 'config_pages.dart';
import 'player_page.dart';
import 'search_page.dart';
import 'detail_ratings_section.dart';
import 'detail_metadata_projection.dart';
import 'detail_comments_section.dart';
import 'detail_reviews_section.dart';
import 'detail_recommendations.dart';
import 'recommendation_detail_route.dart';
import 'layout_scale.dart';
import 'episode_match_dialog.dart';
import 'tmdb_detail_view.dart';
import 'media_spec_badges.dart';
import 'tmdb_episode_detail.dart';
import 'common.dart';
import 'meta_match_dialog.dart';
import 'scroll_behavior.dart';
import 'share_chapter_strip.dart';
import 'source_field.dart';
import 'search_site_selector.dart';
import 'source_swap_sheet.dart';
import 'spider_account_page.dart';
import 'tmdb_widgets.dart';
import 'toast.dart';
import 'shell_dock_insets.dart';
import 'glass_chrome.dart' show glassChromeControlTheme;
import 'tokens.dart';

part 'detail_episode_projection.dart';

class BrowsePage extends StatelessWidget {
  const BrowsePage({
    super.key,
    required this.state,
    this.integratedHeader = false,
  });

  final AppState state;
  final bool integratedHeader;

  @override
  Widget build(BuildContext context) {
    if (!state.hasConfig) {
      return const _EmptyHint(
        title: '还没有导入配置',
        message: '请点击顶栏「导入配置」，支持 URL、本地文件和 JSON 文本三种方式。',
      );
    }
    final site = state.selectedSite;
    if (site == null) {
      return const _EmptyHint(title: '请选择站点', message: '点击顶栏「选择站点」挑选一个可运行的站点。');
    }
    final availability = state.siteItems
        .where((item) => item.site.key == site.key)
        .map((item) => item.availability)
        .firstWhereOrNull();
    if (availability?.preparing == true && state.homeResult == null) {
      return _EmptyHint(
        title: '正在准备当前站点',
        message: availability!.reason ?? '准备完成后会自动加载内容。',
      );
    }
    if (availability != null &&
        !availability.preparing &&
        !availability.available) {
      return _UnsupportedSiteHint(
        site: site,
        availability: availability,
        onRetry: () => state.loadHome(site),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _BrowseTabBar(
          state: state,
          site: site,
          integratedHeader: integratedHeader,
        ),
        Expanded(
          child: Material(
            type: MaterialType.transparency,
            child: _VodGrid(state: state),
          ),
        ),
      ],
    );
  }
}

/// 海报网格度量。
///
/// 竖版海报标准比例是 `2:3`，网格按这个比例反推格子高度（见
/// [_VodGrid._gridMetrics]）。目标列宽与列间距不再写死在这里：它们
/// 跟着 `LayoutScale` 的密度档走（默认窗口 ≈ 185 / 11，1440p 全屏 ≈ 263 / 16）。
const double _posterGridPadding = 16;

/// 海报卡片文字区的常规密度下限。
const double _posterCaptionHeight = 40;

/// 顶部分类条（§17.1 分类区）：横向标签 + 选中下划线，**固定在网格上方**。
///
/// 为什么不再用「280px 左侧栏 + 垂直分类列表」（5559 真机实测 木偶[盘]）：
/// 1. 筛选维度渲染在侧栏里会**吃掉整栏高度**——该站点 5 个维度里仅「剧情」一组
///    就有 17 项，于是侧栏被筛选填满、真正的分类列表被挤出可视区（用户看到的
///    「分类不见了」正是这个）；
/// 2. 侧栏还带 `type=4 · key=02544b32…` 这类**内部调试字段**，不该出现在 UI 上；
/// 3. 分类是页面级上下文，横排在内容区顶部可以用满宽度，窗口缩放时也不挤压网格。
class _BrowseTabBar extends StatefulWidget {
  const _BrowseTabBar({
    required this.state,
    required this.site,
    required this.integratedHeader,
  });

  final bool integratedHeader;

  final AppState state;
  final Site site;

  @override
  State<_BrowseTabBar> createState() => _BrowseTabBarState();
}

class _BrowseTabBarState extends State<_BrowseTabBar> {
  final ScrollController _controller = ScrollController();

  /// 筛选面板是否展开。
  ///
  /// 状态提在这一层：面板是分类条正下方的**内联区**，展开/收起由分类条上的按钮
  /// 驱动，两者必须共享同一个状态源——放在按钮里也活不过一帧重建，放在面板里
  /// 它自己就没法决定自己该不该在树里。
  bool _filtersOpen = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final home = state.homeResult;
    final classes = home?.classes ?? const <VodClass>[];
    // 首页有推荐内容才保留「默认推荐」标签（否则它只是个空态入口）。
    final hasHomeList = home?.list.isNotEmpty ?? false;
    final selected = state.selectedTypeId;
    final loading =
        state.contentPhase == LoadPhase.loading || state.refreshingHome;
    // 当前分类可用的筛选维度。空 = 这个分类没有筛选，入口按钮**不渲染**。
    final filters = _VodGrid.filtersFor(state, selected);
    // 切到没有筛选维度的分类时按钮会消失，面板必须跟着收——否则用户再也收不起它。
    final open = _filtersOpen && filters.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          type: MaterialType.transparency,
          child: Container(
            height: math.max(
              46,
              MediaQuery.textScalerOf(context).scale(14) *
                      (Theme.of(context).textTheme.bodyMedium?.height ?? 1) +
                  8,
            ),
            padding: EdgeInsets.only(
              left: widget.integratedHeader ? AppSpace.xs : AppSpace.sm,
              right: widget.integratedHeader ? AppSpace.lg : AppSpace.xs,
              bottom: 1,
            ),
            child: Row(
              children: [
                Expanded(
                  // 桌面端的竖滚轮在 Flutter 里不驱动横向滚动，需要显式转一次，
                  // 否则分类多到溢出时滚轮推不动这条（§17.4 鼠标可用）。
                  // 鼠标左右拖由 `HorizontalMouseDrag` 打开（同样 §17.4）。
                  child: HorizontalMouseDrag(
                    child: WheelScroll(
                      controller: _controller,
                      child: SingleChildScrollView(
                        controller: _controller,
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            // 首页**没有推荐内容**时不显示「默认推荐」标签：那个标签点进去
                            // 只有空态（实测 126 站点里 40 个如此），留在条上只会误导用户。
                            if (hasHomeList)
                              _BrowseTab(
                                key: const ValueKey('browse-tab-default'),
                                label: '默认推荐',
                                selected: selected == null,
                                onTap: loading
                                    ? null
                                    : state.selectDefaultListing,
                              ),
                            for (final item in classes)
                              _BrowseTab(
                                key: ValueKey('browse-tab-${item.typeId}'),
                                label: item.typeName,
                                selected: selected == item.typeId,
                                onTap: loading
                                    ? null
                                    : () => state.loadCategory(item.typeId),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // 筛选入口：**只有真的有筛选维度时才出现**。
                //
                // 「没有筛选的分组就不应该有筛选按钮」（用户反馈 2026-10-13）——
                // 一个点了什么也没有的按钮比没有按钮更糟。
                if (filters.isNotEmpty)
                  _FilterToggleButton(
                    state: state,
                    open: open,
                    onToggle: () =>
                        setState(() => _filtersOpen = !_filtersOpen),
                  ),
                IconButton(
                  key: const ValueKey('browse-refresh'),
                  tooltip: selected == null ? '刷新首页' : '刷新当前分类',
                  onPressed: loading
                      ? null
                      : () {
                          if (selected != null) {
                            state.loadCategory(selected);
                          } else if (home == null) {
                            state.loadHome(widget.site);
                          } else {
                            state.refreshHomeSilent(widget.site);
                          }
                        },
                  icon: const Icon(Icons.refresh, size: 18),
                ),
              ],
            ),
          ),
        ),
        // 面板是**页面内联区**：展开时把下面的海报网格推下去，不遮住它。
        // 收起时子节点换成 `SizedBox.shrink()` —— 面板内容真的离开 widget 树
        // （不是 opacity 0），所以收起态 `find.text('重置筛选')` 必须是空。
        AnimatedSize(
          duration: AppMotion.base,
          curve: AppMotion.ease,
          alignment: Alignment.topCenter,
          child: open
              ? _FilterPanel(
                  state: state,
                  groups: filters,
                  showSurface: !widget.integratedHeader,
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// 单个分类标签：选中态用主色文字 + 下划线，未选中态为弱化文字。
///
/// 不用 `ChoiceChip` / `Tab`：Material 的 chip 自带实心底与描边，一行十几个会显得很
/// 重；这里需要的是「文字 + 细下划线」的轻量导航（对齐主流媒体库的分类条）。
class _BrowseTab extends StatelessWidget {
  const _BrowseTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      hoverColor: scheme.primary.withValues(alpha: 0.06),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 14,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              height: 3,
              width: 20,
              decoration: BoxDecoration(
                color: selected ? scheme.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 分类条上的**筛选开关按钮**：点一下展开、再点一下收起正下方的内联筛选面板。
///
/// 设计取舍（用户反馈 2026-10-13：「筛选区域不再默认展示，加一个按钮点击后
/// 展开」；2026-11 追加：「筛选层显示不好看，横向铺满？」）：
/// - **按需出现**：`groups` 为空时调用点根本不渲染这个按钮——没有筛选的分组
///   不该有一个点了没反应的按钮；
/// - **内联展开而不是悬浮小窗**：面板是分类条下方的页面内联区，宽度吃满内容区、
///   把海报网格往下推。原来 520px 的悬浮弹层排「年份 15 项 + 字母 27 项」这类
///   大维度要 5~6 行，右侧贴边、左侧大片留空，还压在海报墙上，观感零碎；
/// - **必须显示"已生效"**：面板收起之后，用户看不到自己选过什么。所以有生效
///   筛选时按钮**染成星等琥珀 + 数字角标**，一眼知道"现在筛着 2 个维度"；
/// - **「重置筛选」放进面板**：它属于筛选状态，和筛选控件在一起才不会找不到。
class _FilterToggleButton extends StatelessWidget {
  const _FilterToggleButton({
    required this.state,
    required this.open,
    required this.onToggle,
  });

  final AppState state;

  /// 面板当前是否展开。展开态图标翻转并给一层主色淡底，说明"这块归我管"。
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = context.semanticColors;
    final activeCount = state.categoryFilters.length;

    return Padding(
      padding: const EdgeInsets.only(right: AppSpace.xs),
      child: TextButton.icon(
        key: const ValueKey('category-filter-menu'),
        onPressed: onToggle,
        icon: Icon(
          open ? Icons.expand_less : Icons.tune,
          size: 18,
          color: activeCount > 0 ? semantic.magnitude : null,
        ),
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('筛选'),
            if (activeCount > 0) ...[
              const SizedBox(width: AppSpace.xs),
              // 数字角标：面板收起后，这是"筛了几项"的唯一提示。
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: semantic.magnitude,
                  borderRadius: AppRadius.pillAll,
                ),
                child: Text(
                  '$activeCount',
                  style: theme.textTheme.labelSmall?.copyWith(
                    // 琥珀底上用夜空墨色：琥珀是亮色，白字对比度不足。
                    color: AppPalette.nightGround,
                    fontWeight: AppWeight.title,
                  ),
                ),
              ),
            ],
          ],
        ),
        style: TextButton.styleFrom(
          backgroundColor: open
              ? theme.colorScheme.primary.withValues(alpha: 0.10)
              : null,
          foregroundColor: activeCount > 0
              ? semantic.magnitude
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 分类条正下方的**内联筛选面板**容器：贴齐内容区左右内边距、横铺满整个宽度。
///
/// 视觉目标是「媒体库的筛选工作台」而不是一个弹窗：
/// - 与点播顶区整合时共用页面背景；独立呈现时用染底区分层级，不画边线或投影；
/// - 维度多时面板自身纵向滚动，最大高度 = `max(窗口高 × 0.45, 340px)`：宽屏下
///   「年份 + 字母」这类大维度排成 1~3 行就够，不需要吃掉半屏；窗口最小尺寸
///   （1024×640，见 `app.dart` 的 `minimumSize`）下这也只占 340px，网格仍有余量；
/// - 上下内边距 `AppSpace.md`、左右 `AppSpace.lg`（= 海报网格的 16px 内边距，
///   面板里的第一枚 chip 与第一列海报左边缘对齐）。
class _FilterPanel extends StatelessWidget {
  const _FilterPanel({
    required this.state,
    required this.groups,
    required this.showSurface,
  });

  final bool showSurface;

  final AppState state;
  final List<VodFilterGroup> groups;

  @override
  Widget build(BuildContext context) {
    final maxHeight = math.max(MediaQuery.sizeOf(context).height * 0.45, 340.0);
    final active = state.categoryFilters;
    final body = Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        // 只有 chip 区滚动，"已生效 + 重置"这一条钉在面板底部：维度多到要滚动时
        // 重置按钮不能跟着滚出视野（那是用户筛不出结果时的唯一退路）。
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.lg,
                  AppSpace.md,
                  AppSpace.lg,
                  AppSpace.md,
                ),
                child: _FilterPanelBody(state: state, groups: groups),
              ),
            ),
            if (active.isNotEmpty)
              _FilterResetBar(state: state, groups: groups),
          ],
        ),
      ),
    );
    return showSurface ? GlassPane(child: body) : body;
  }
}

/// 面板底部那条**只在有生效筛选时出现**的汇总行。
///
/// 左边回答"我现在筛着什么"（面板收起后这个问题只能靠按钮上的数字角标回答），
/// 右边是「重置筛选」。没有生效筛选时整条不渲染——留一条空的分隔线加一个点不动
/// 的按钮，只会让面板底部多出一块没有信息量的死区。
class _FilterResetBar extends StatelessWidget {
  const _FilterResetBar({required this.state, required this.groups});

  final AppState state;
  final List<VodFilterGroup> groups;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs + 1,
        AppSpace.md,
        AppSpace.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _activeFilterSummary(groups, state.categoryFilters),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: AppSpace.md),
          TextButton.icon(
            key: const ValueKey('category-filter-clear'),
            onPressed: state.clearCategoryFilters,
            icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
            label: const Text('重置筛选'),
          ),
        ],
      ),
    );
  }
}

/// 「已生效 2 项：剧情 喜剧 · 地区 中国大陆」。
///
/// 维度名取站点给的 `group.name`、值取选项自己的 `name`（不是 key 里的原值：
/// 「中国大陆」这类显示名和 `cn` 这种值不是一回事）。生效值里若有当前分组列表
/// 里已经找不到的（切站、换分类后残留），直接把它原样带出来，不静默丢掉——
/// 用户看到的必须等于实际正在生效的。
String _activeFilterSummary(
  List<VodFilterGroup> groups,
  Map<String, String> active,
) {
  final parts = <String>[];
  final usedKeys = <String>{};
  for (final group in groups) {
    final value = active[group.key] ?? '';
    if (value.isEmpty) continue;
    usedKeys.add(group.key);
    var label = value;
    for (final option in group.options) {
      if (option.value == value) {
        label = option.name;
        break;
      }
    }
    parts.add('${group.name} $label');
  }
  for (final entry in active.entries) {
    if (entry.value.isEmpty || usedKeys.contains(entry.key)) continue;
    parts.add('${entry.key} ${entry.value}');
  }
  if (parts.isEmpty) return '';
  return '已生效 ${parts.length} 项：${parts.join(' · ')}';
}

/// 内联筛选面板的内容：每个维度一行「等宽标签 + 横向 chip」，维度再按可用宽
/// 排成 1~3 列。
///
/// 底部的「已生效 + 重置」不在这里，而在 `_FilterResetBar`：它必须钉在面板
/// 底部不随 chip 区滚动，所以由 `_FilterPanel` 的 Column 分层拼。
///
/// 布局对齐主流桌面媒体库：行首是该维度的标签列（**列内**各行等宽，所以同一个
/// 列里的 chip 左边缘对齐），右侧 chip 自适应换行。选中态是主色淡底 + 主色文字，
/// 未选中是弱化纯文字。
///
/// 为什么不是单列竖排：面板是通栏的（从 NavigationRail 右侧一直铺到窗口右缘），
/// 单列时三个维度只占左边约 1/3，右边是一大片同色空底，整条读起来像空条幅。
/// 多列是让「横向铺满」落到内容上而不是只落到容器上。
///
/// 为什么不用「每条一行 + 勾选框」：勾选框 + 实底高亮是设置表单的视觉语言，
/// 不像媒体库的筛选条；横向 chip 换行后「剧情」这类 17 项的维度只占 3 行。
class _FilterPanelBody extends StatelessWidget {
  const _FilterPanelBody({required this.state, required this.groups});

  final AppState state;
  final List<VodFilterGroup> groups;

  /// 标签列宽度的上下限：短名（「地区」）不留大片空白，长名（「资源类型」）
  /// 也不能无限挤压 chip 区。
  static const double _minLabelWidth = 40;
  static const double _maxLabelWidth = 88;

  /// 一列可用宽的下限。
  ///
  /// 420 ≈ 标签列上限 88 + 约 330 的 chip 区：这刚好能让「中国大陆」这类 4 字
  /// chip 并排 3 枚。再窄下去 chip 会碎成一列一枚，多列反而比单列更长，所以
  /// 面板每收窄一档 420，列数就少一列。
  static const double _columnMinWidth = 420;

  @override
  Widget build(BuildContext context) {
    // 筛选 chip **始终可点**。
    //
    // 原来这里在 `contentPhase == loading` 时把整条筛选栏禁用，理由写的是
    // 「连点会把多个响应乱序写回状态」。但那个理由**不成立**：状态层已经用
    // `_categoryRunId` 作废在途响应（`app_state.dart:1442`、`:1459`），
    // 乱序写回早就被挡住了。代价却很实在——站点慢的时候（桥接站、网盘站，
    // 实测 0.3~2s）整条筛选栏在请求期间完全点不动，用户看到的就是
    // 「筛选按钮点击没反应，不会筛选」（用户反馈 2026-10-11）。
    //
    // 即时生效的控件不应该在每次生效的过程中把自己关掉。
    const enabled = true;
    final active = state.categoryFilters;
    if (groups.isEmpty) return const SizedBox.shrink();
    // 列数由**面板实际可用宽**决定，而不是窗口宽：面板两侧各有 `AppSpace.lg`
    // 内边距、外面还挡着 NavigationRail。按窗口宽算会在小窗口下多切出一列。
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnCount = math
            .min((constraints.maxWidth / _columnMinWidth).floor(), 3)
            .clamp(1, groups.length);
        final columns = _splitBalanced(groups, columnCount);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var index = 0; index < columns.length; index++) ...[
              if (index > 0) const SizedBox(width: AppSpace.xxl),
              Expanded(
                child: _buildColumn(context, columns[index], active, enabled),
              ),
            ],
          ],
        );
      },
    );
  }

  /// 一列竖向排列若干维度，列内组与组之间补 `AppSpace.sm`。
  Widget _buildColumn(
    BuildContext context,
    List<VodFilterGroup> columnGroups,
    Map<String, String> active,
    bool enabled,
  ) {
    // 标签宽度**按列各算各的**：三列共享一个宽度时，最长那个维度名会替另外两列
    // 撑出一片没有内容的空白，横向铺满就白铺了。列内对齐已经足够读。
    final labelWidth = _measureLabelWidth(context, columnGroups);
    final rows = <Widget>[];
    for (final group in columnGroups) {
      if (rows.isNotEmpty) rows.add(const SizedBox(height: AppSpace.sm));
      rows.add(
        _FilterRow(
          group: group,
          labelWidth: labelWidth,
          selectedValue: active[group.key] ?? '',
          enabled: enabled,
          onSelect: (value) => state.setCategoryFilter(group.key, value),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }

  /// 把维度按**连续均衡**切成 [columnCount] 段：段长差 ≤ 1，且保持原顺序。
  ///
  /// 连续切而不是 round-robin：维度顺序（剧情 → 地区 → 时间）本身是用户可读的
  /// 语义，轮转会把它打散成「第 1、4 组在前，第 2、5 组在后」。
  List<List<VodFilterGroup>> _splitBalanced(
    List<VodFilterGroup> source,
    int columnCount,
  ) {
    final base = source.length ~/ columnCount;
    final extra = source.length % columnCount;
    final columns = <List<VodFilterGroup>>[];
    var start = 0;
    for (var index = 0; index < columnCount; index++) {
      final take = base + (index < extra ? 1 : 0);
      columns.add(source.sublist(start, start + take));
      start += take;
    }
    return columns;
  }

  /// 标签列宽度 = 所有维度名里最宽者 + 间距，夹在 [min, max] 之间。
  ///
  /// 用固定宽度会让「资源类型」被截断或「地区」后留一片空白；各行宽度不一致又会让
  /// chip 左边缘参差。按实际文本量一次即可两全。
  double _measureLabelWidth(
    BuildContext context,
    List<VodFilterGroup> columnGroups,
  ) {
    final style = _filterLabelStyle(context);
    final direction = Directionality.of(context);
    var widest = 0.0;
    for (final group in columnGroups) {
      final painter = TextPainter(
        text: TextSpan(text: group.name, style: style),
        maxLines: 1,
        textDirection: direction,
      )..layout();
      if (painter.width > widest) widest = painter.width;
    }
    return (widest + 10).clamp(_minLabelWidth, _maxLabelWidth);
  }
}

/// 行首维度标签的样式（筛选条各行的标签列共用）。
TextStyle _filterLabelStyle(BuildContext context) {
  final theme = Theme.of(context);
  return theme.textTheme.bodySmall!.copyWith(
    fontSize: 13,
    height: 1.2,
    color: theme.colorScheme.onSurfaceVariant,
  );
}

/// 单个筛选维度：一行「标签 + chip 换行区」。
class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.group,
    required this.labelWidth,
    required this.selectedValue,
    required this.enabled,
    required this.onSelect,
  });

  final VodFilterGroup group;
  final double labelWidth;
  final String selectedValue;
  final bool enabled;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    // 站点自带「全部」（`v` 为空串）时不重复补；缺失时必须补，否则该维度一旦
    // 选中就没有任何入口能取消它（只能整条重置）。
    //
    // 先按 `value` 去重：chip 的 key 是 `category-filter-<维度>-<值>`，
    // 一旦站点数据里出现两个同值选项（实测有站点给出两个空值选项），key 就重复，
    // Flutter 抛 `Duplicate keys found` —— **在真机上那是一屏红**。
    // 同值选项在语义上本来就是同一个筛选项，去重不丢信息，也保住了 key 的格式
    // （外部没有依赖 key 的测试，但没必要改）。
    final options = <VodFilterOption>[];
    final seenValues = <String>{};
    for (final option in group.options) {
      if (seenValues.add(option.value)) options.add(option);
    }
    final hasAll = options.any((option) => option.value.isEmpty);
    // 竖向节奏：行内 chip 之间 4px（`_FilterChip` 各 2px），维度之间 8px。
    // 维度间比维度内宽一档，读者才看得出「这一行是一个维度」而不是 chip 的
    // 连续换行。
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: labelWidth,
            child: Padding(
              padding: const EdgeInsets.only(top: 7),
              child: Tooltip(
                message: group.name,
                child: Text(
                  group.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _filterLabelStyle(context),
                ),
              ),
            ),
          ),
          Expanded(
            child: Wrap(
              children: [
                if (!hasAll)
                  _FilterChip(
                    key: ValueKey('category-filter-${group.key}-all'),
                    label: '全部',
                    selected: selectedValue.isEmpty,
                    onTap: enabled ? () => onSelect('') : null,
                  ),
                for (final option in options)
                  _FilterChip(
                    key: ValueKey(
                      'category-filter-${group.key}-${option.value}',
                    ),
                    label: option.name,
                    selected: option.value == selectedValue,
                    onTap: enabled ? () => onSelect(option.value) : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Modal variant of the category selector shared with folder browsing.
Future<Map<String, String>?> showFolderFilterSelector(
  BuildContext context, {
  required List<VodFilterGroup> groups,
  required Map<String, String> initialFilters,
}) => showModalBottomSheet<Map<String, String>>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) =>
      _FolderFilterSelector(groups: groups, initialFilters: initialFilters),
);

class _FolderFilterSelector extends StatefulWidget {
  const _FolderFilterSelector({
    required this.groups,
    required this.initialFilters,
  });

  final List<VodFilterGroup> groups;
  final Map<String, String> initialFilters;

  @override
  State<_FolderFilterSelector> createState() => _FolderFilterSelectorState();
}

class _FolderFilterSelectorState extends State<_FolderFilterSelector> {
  late Map<String, String> _filters = Map.of(widget.initialFilters);

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.sm,
        AppSpace.lg,
        AppSpace.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('目录筛选', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpace.md),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final group in widget.groups)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.sm),
                      child: _FilterRow(
                        group: group,
                        labelWidth: 72,
                        selectedValue: _filters[group.key] ?? '',
                        enabled: true,
                        onSelect: (value) => setState(() {
                          final next = Map<String, String>.of(_filters);
                          if (value.isEmpty) {
                            next.remove(group.key);
                          } else {
                            next[group.key] = value;
                          }
                          _filters = next;
                        }),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Row(
            children: [
              TextButton(
                onPressed: () => setState(() => _filters = {}),
                child: const Text('重置筛选'),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              const SizedBox(width: AppSpace.sm),
              FilledButton(
                key: const ValueKey('folder-filter-apply'),
                onPressed: () => Navigator.of(context).pop(_filters),
                child: const Text('应用'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// 单个筛选项 chip：选中为主色淡底 + 主色文字，未选中为弱化纯文字。
///
/// 选中用 `primary` 的**透明度淡化**而不是 `primaryContainer`：后者在深色主题下
/// 是一块很重的实底蓝，十几个维度排下来会异常晦澀；淡化底在深浅两套主题下都能
/// 得到参考实现那种「淡淡一层色块」的观感，而且主色文字对比度始终足够。
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: TagChip(
        label: label,
        selected: selected,
        onTap: onTap,
        // 这是可选控件：禁用时也必须保留选中态（见 `TagChip.selectable`）。
        selectable: true,
      ),
    );
  }
}

/// 海报网格及滚动加载页脚，视口从分类和筛选区下方开始。
class _VodGrid extends StatefulWidget {
  const _VodGrid({required this.state});

  final AppState state;

  /// 距底部提前预载的最小像素阈值，并随视口高度按比例放大（约 1.8 屏）。
  ///
  /// 桥接/爬虫站单页实测 0.3~2s；固定 700px 在 1440p 下不足两行，滚轮快滑
  /// 仍会撞到底部 spinner。按视口高度缩放后，大小窗口都能保留约 1.5~2 屏缓冲。
  static const double minPrefetchExtent = 1200;
  static const double prefetchViewportFactor = 1.8;

  /// 首屏进入分类时，若可滚余量不足 1.2 屏（即总高度不足 ~2.2 屏，含不足一屏），
  /// 自动在后台补足下一页；最多连续自动补足 [maxAutoFillPages] 页，避免极短
  /// 分页站点或慢站无上限刷请求。
  static const double autoFillViewportFactor = 1.2;
  static const int maxAutoFillPages = 2;

  static double prefetchExtentFor(double viewportDimension) =>
      math.max(minPrefetchExtent, viewportDimension * prefetchViewportFactor);

  /// 列表视口外预构建高度（1 屏）：提前触发下方海报卡片拉图与解码，
  /// 配合按实际列宽计算的 `posterCacheWidth`，单屏约占 ~6MB（远低于全局 64MB 预算）。
  static const ScrollCacheExtent scrollCacheExtent =
      ScrollCacheExtent.viewport(1.0);

  /// 取当前分类的筛选维度。
  ///
  /// 三个来源按优先级：分类结果 → 首页结果。
  /// 首页的 `filters` 是按 `type_id` 分组的 map，所以必须用当前 `type_id` 取子集；
  /// 分类请求返回的 `filters` 已经是**该分类自己的**一组（`map` 只有一个键或
  /// 直接就是列表），因此优先用它，拿不到再回退首页。
  /// 当前分类可用的筛选维度（分类结果优先，其次首页）。
  ///
  /// 公开而不是私有：分类条上的筛选入口按钮也要用它来决定**是否渲染**
  /// （没有维度就不该有按钮）。
  static List<VodFilterGroup> filtersFor(AppState state, String? typeId) {
    if (typeId == null) return const [];
    final fromCategory = _groupFor(state.categoryResult, typeId);
    if (fromCategory.isNotEmpty) return fromCategory;
    return _groupFor(state.homeResult, typeId);
  }

  static List<VodFilterGroup> _groupFor(SiteResult? result, String typeId) {
    final filters = result?.filters;
    if (filters == null || filters.isEmpty) return const [];
    final direct = filters[typeId];
    if (direct != null && direct.isNotEmpty) return direct;
    // 某些站点把全部维度放在单个键下（或键名与 type_id 不一致）：
    // 此时只要只有一组就直接用它。
    if (filters.length == 1) return filters.values.first;
    // 多组且没有一组对应当前 type_id：合并全部，但**按维度 key 去重**
    // （去重的原因与取舍见 `mergeFilterGroups` 的文档）。
    return mergeFilterGroups(filters.values);
  }

  @override
  State<_VodGrid> createState() => _VodGridState();
}

class _VodGridState extends State<_VodGrid> {
  final ScrollController _scrollController = ScrollController();
  String _contextKey = '';
  int _lastVodCount = 0;
  int _autoFillCount = 0;
  bool _autoFillBlocked = false;
  bool _triggerInFlight = false;
  bool _prefetchCheckScheduled = false;
  bool _pendingScrollReset = false;

  @override
  void initState() {
    super.initState();
    _contextKey = _computeFullContextKey();
    _lastVodCount = _currentVodCount();
    widget.state.addListener(_onStateChanged);
    _schedulePrefetchCheck();
  }

  @override
  void didUpdateWidget(covariant _VodGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.state, widget.state)) {
      oldWidget.state.removeListener(_onStateChanged);
      widget.state.addListener(_onStateChanged);
    }
    _syncContext(allowScrollReset: true);
    _schedulePrefetchCheck();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    _syncContext(allowScrollReset: true);
    _schedulePrefetchCheck();
  }

  int _currentVodCount() {
    final state = widget.state;
    final result = state.selectedTypeId == null
        ? state.homeResult
        : state.categoryResult;
    return result?.list.length ?? 0;
  }

  String _computeContextKey() {
    final state = widget.state;
    final filters = state.categoryFilters;
    final filterPart = filters.isEmpty
        ? ''
        : (filters.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
              .map((entry) => '${entry.key}=${entry.value}')
              .join('&');
    return '${state.selectedSite?.key ?? ''}|${state.selectedTypeId ?? ''}|$filterPart';
  }

  String _computeFullContextKey() =>
      '${_computeContextKey()}|gen=${widget.state.categoryLoadGeneration}';

  void _syncContext({required bool allowScrollReset}) {
    final nextKey = _computeFullContextKey();
    final nextCount = _currentVodCount();
    if (nextKey != _contextKey) {
      _contextKey = nextKey;
      _autoFillCount = 0;
      _autoFillBlocked = false;
      if (allowScrollReset) _pendingScrollReset = true;
    } else if (nextCount > _lastVodCount) {
      _autoFillBlocked = false;
    }
    _lastVodCount = nextCount;
  }

  void _schedulePrefetchCheck() {
    if (_prefetchCheckScheduled || !mounted) return;
    _prefetchCheckScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _prefetchCheckScheduled = false;
      if (!mounted) return;
      if (_pendingScrollReset) {
        _pendingScrollReset = false;
        if (_scrollController.hasClients && _scrollController.offset > 0) {
          _scrollController.jumpTo(0);
        }
      }
      _evaluatePrefetch();
    });
  }

  void _evaluatePrefetch() {
    if (!mounted || !_scrollController.hasClients) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) {
      return;
    }
    final viewport = position.viewportDimension;
    if (viewport <= 0) return;
    final state = widget.state;
    if (state.selectedTypeId == null) return;
    final vods = state.categoryResult?.list ?? const <Vod>[];
    if (vods.isEmpty) return;

    // 1) 首屏内容不足缓冲水位（含不足一屏 maxScrollExtent == 0）：自动静默补足。
    if (position.maxScrollExtent < viewport * _VodGrid.autoFillViewportFactor &&
        state.categoryAllowsAutoFill) {
      _triggerLoadMore(isAutoFill: true);
      return;
    }
    // 2) 用户已经滚入动态预载水位线内（例如追加后仍离底很近，或从详情页返回）。
    if (position.pixels > 0 &&
        position.extentAfter <= _VodGrid.prefetchExtentFor(viewport)) {
      _triggerLoadMore(isAutoFill: false);
    }
  }

  void _triggerLoadMore({required bool isAutoFill}) {
    final state = widget.state;
    if (!mounted || _triggerInFlight) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (state.selectedTypeId == null) return;
    if (state.contentPhase == LoadPhase.loading) return;
    if (!state.categoryHasMore ||
        state.categoryLoadingMore ||
        state.categoryAppendError != null) {
      return;
    }
    if (_autoFillBlocked) return;
    if (isAutoFill && _autoFillCount >= _VodGrid.maxAutoFillPages) return;

    final contextBefore = _contextKey;
    final countBefore = _currentVodCount();
    final pageBefore = state.categoryPage;
    if (isAutoFill) _autoFillCount++;
    _triggerInFlight = true;
    unawaited(
      state.loadMoreCategory().whenComplete(() {
        _triggerInFlight = false;
        if (!mounted || _contextKey != contextBefore) return;
        final progressed =
            _currentVodCount() > countBefore || state.categoryPage != pageBefore;
        if (!progressed) {
          // 列表未推进（被取消、空返回或测试 stub）：停止本轮自动续拉，
          // 直到新条目进入或用户再次向下滚动。
          _autoFillBlocked = true;
          return;
        }
        _schedulePrefetchCheck();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final result = state.selectedTypeId == null
        ? state.homeResult
        : state.categoryResult;
    final vods = result?.list ?? const <Vod>[];
    // 猫源/部分站点首页只返回分类（`class` 非空）而 `list` 为空，需要用户先点分类。
    // 直接显示"没有内容"会把正常站点误报成空站（实测 126 站点里 40 个如此），
    // 因此按“有无分类”区分两种空态文案。
    final hasClasses = result?.classes.isNotEmpty ?? false;
    final loading =
        state.contentPhase == LoadPhase.loading || state.refreshingHome;
    // 分页页脚只在分类上下文里出现：首页结果没有分页语义。
    final paged = state.selectedTypeId != null && vods.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _gridMetrics(context, constraints.maxWidth);
        return Stack(
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: _onScrollMetrics,
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: CustomScrollView(
                  controller: _scrollController,
                  scrollCacheExtent: _VodGrid.scrollCacheExtent,
                  slivers: [
                  if (vods.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _emptyState(
                        loading: loading,
                        hasClasses: hasClasses,
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(
                        _posterGridPadding,
                        14,
                        _posterGridPadding,
                        8,
                      ),
                      sliver: SliverGrid(
                        gridDelegate: metrics.delegate,
                        delegate: SliverChildBuilderDelegate(
                          (context, index) => _VodCard(
                            key: ValueKey('vod-card-${vods[index].vodId}'),
                            vod: vods[index],
                            posterCacheWidth: metrics.posterCacheWidth,
                            onTap: () => _openDetail(context, vods[index]),
                          ),
                          childCount: vods.length,
                        ),
                      ),
                    ),
                  if (paged)
                    SliverToBoxAdapter(child: _ScrollFooter(state: state)),
                  SliverToBoxAdapter(
                    child: SizedBox(height: shellDockBottomInsetOf(context)),
                  ),
                  ],
                ),
              ),
            ),
            if (loading && vods.isNotEmpty)
              const Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: _BrowseBusyBar(),
              ),
          ],
        );
      },
    );
  }

  bool _onScrollMetrics(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    _schedulePrefetchCheck();
    return false;
  }

  /// 滚动到底自动加载下一页。
  ///
  /// 重入靠**状态层**拦（`categoryLoadingMore` / `categoryHasMore`），这里不自己
  /// 记账：滚动通知一帧可能来好几条（update + end），在 UI 里判重很容易漏。
  bool _onScroll(ScrollNotification notification) {
    // 只认最外层列表；嵌套滚动（如筛选条内部）不参与触发。
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;
    final scrolledDown =
        (notification is ScrollUpdateNotification &&
            (notification.scrollDelta ?? 0) > 0) ||
        (notification is OverscrollNotification && notification.overscroll > 0);
    if (scrolledDown) {
      _autoFillBlocked = false;
    }
    final threshold = _VodGrid.prefetchExtentFor(metrics.viewportDimension);
    if (metrics.extentAfter > threshold) {
      return false;
    }
    if (scrolledDown || notification is ScrollEndNotification) {
      _triggerLoadMore(isAutoFill: false);
    }
    return false;
  }

  Widget _emptyState({required bool loading, required bool hasClasses}) {
    if (loading) return const LoadingBlock();
    if (hasClasses) {
      return const _EmptyHint(
        title: '请选择一个分类',
        message:
            '该站点首页只返回分类列表（未提供推荐内容）。'
            '点顶部分类条里的任一项即可加载影片；若分类也为空，再切换站点或更新配置。',
      );
    }
    return const _EmptyHint(
      title: '没有内容',
      message: '该分类返回空列表。若站点不可用，请切换站点或更新配置。',
    );
  }

  /// 网格度量：先按可用宽度定列数与列宽，再由列宽推出格子高度。
  ///
  /// 为什么不用 `SliverGridDelegateWithMaxCrossAxisExtent`：它的 `mainAxisExtent`
  /// 是固定值，窗口变窄时列宽变小、高度不变，海报会被压成非 2:3 或被裁切。
  /// 这里列宽已知，格子高度就能精确算成「海报 2:3 + 文字区」，任何窗口宽度下
  /// 比例都稳定（§17.5 要求窗口缩放布局稳定）。
  static ({SliverGridDelegate delegate, int posterCacheWidth}) _gridMetrics(
    BuildContext context,
    double maxWidth,
  ) {
    final target = LayoutScale.cardWidth(context);
    final spacing = LayoutScale.gutter(context);
    final usable = maxWidth - _posterGridPadding * 2;
    final columns = LayoutScale.columnsFor(usable, target, spacing);
    final cellWidth = (usable - (columns - 1) * spacing) / columns;
    final caption = posterCaptionFixedExtent(
      context,
      width: cellWidth,
      minimum: LayoutScale.caption(context, _posterCaptionHeight),
      lineGap: _VodCard.captionLineGap,
    );
    // cacheWidth 是物理像素：跟随当前 DPR，不照搬固定 2 倍，避免 1 倍屏多解码、
    // 高 DPI 屏欠采样。用 LayoutScale 推出的实际列宽，而非近似的目标卡宽。
    final posterCacheWidth = math.max(
      1,
      (cellWidth * MediaQuery.devicePixelRatioOf(context)).round(),
    );
    return (
      delegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: spacing,
        mainAxisSpacing: 8,
        mainAxisExtent: cellWidth * 1.5 + 8 + caption,
      ),
      posterCacheWidth: posterCacheWidth,
    );
  }

  Future<void> _openDetail(BuildContext context, Vod vod) async {
    final state = widget.state;
    // 离开列表前让出站点的并发通道，避免在途分类预载阻塞详情页（尤其 JS/单并发站）。
    state.cancelCategoryPrefetch(reason: '进入详情，暂停分类预载');
    final site = state.selectedSite;
    if (site?.indexs == 1 &&
        effectiveNavigationPlaybackMode(
              state.navigationPlaybackSettings.mode,
              isNavigationSource: site?.indexs == 1,
            ) ==
            NavigationPlaybackMode.search &&
        !vod.isFolder &&
        vod.vodTag != 'action' &&
        SpiderAccountAction.fromVod(vod) == null) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SearchRoutePage(
            child: SearchPage(
              state: state,
              initialKeyword: vod.vodName,
              navigationTarget: state.navigationPlaybackTargetFor(
                vod,
                origin: site,
              ),
            ),
          ),
        ),
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(state: state, vod: vod),
      ),
    );
    if (!mounted) return;
    _autoFillBlocked = false;
    _schedulePrefetchCheck();
  }
}

/// 海报卡片：海报（2:3 圆角，带年份/评分角标）+ 居中标题 + 备注。
///
/// 标题居中、只用一档弱化色——参照实现的卡片就是「图 + 居中一行字」，不加边框
/// 与卡片底色，密集排列时比带底色的卡片干净得多。
///
/// 角标（用户提供参考截图 2026-10-09）：左上角**年份**、右下角**评分**。
/// 取值与判定在 `core/poster_badge.dart`（纯逻辑，含「remarks 不一定是评分」的
/// 关键约束：网盘站给的是 `全29集`，那种情况不能当评分画角标）。
/// 列表重载期间贴在视口顶部的细等待条（覆盖层，不占布局、不遮挡海报）。
///
/// 减动态下换成静态色条而不是去掉：反馈是动作确认，不能因为减少动效就消失。
class _BrowseBusyBar extends StatelessWidget {
  const _BrowseBusyBar();

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final reduced = media.disableAnimations || media.accessibleNavigation;
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      label: '正在加载内容',
      child: TweenAnimationBuilder<double>(
        // 从「已经可见」出发：0.35 → 1 而不是 0 → 1。
        tween: Tween(begin: reduced ? 1 : 0.35, end: 1),
        duration: reduced ? Duration.zero : AppMotion.fast,
        curve: AppMotion.ease,
        builder: (context, value, child) =>
            Opacity(opacity: value, child: child),
        child: Container(
          key: const ValueKey('browse-refresh-busy'),
          height: 2,
          color: reduced ? theme.colorScheme.primary : null,
          child: reduced ? null : const LinearProgressIndicator(minHeight: 2),
        ),
      ),
    );
  }
}

class _VodCard extends StatelessWidget {
  static const captionLineGap = 2.0;

  const _VodCard({
    super.key,
    required this.vod,
    required this.posterCacheWidth,
    required this.onTap,
  });

  final Vod vod;
  final int posterCacheWidth;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final year = PosterBadge.yearOf(vod);
    final score = PosterBadge.scoreOf(vod);
    final remark = PosterBadge.textRemarkOf(vod);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // `AspectRatio` 而不是 `Expanded`：海报比例由比例盒子保证，文字区再高
          // 也不会把海报压成非 2:3。
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PosterImage(url: vod.vodPic, cacheWidth: posterCacheWidth),
                  if (year != null)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: _PosterBadge(
                        text: year,
                        key: const ValueKey('poster-badge-year'),
                      ),
                    ),
                  if (score != null)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: _PosterBadge(
                        text: score,
                        highlight: true,
                        key: const ValueKey('poster-badge-score'),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Column(
              children: [
                Text(
                  vod.vodName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: posterCaptionTitleStyle(theme),
                ),
                if (remark != null) ...[
                  const SizedBox(height: captionLineGap),
                  Text(
                    remark,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: posterCaptionSubtitleStyle(theme),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 海报角标（年份 / 评分）。
///
/// 用半透明黑底 + 白字而不是主题色：海报画面本身色彩不可控（实测有高饱和海报），
/// 半透明黑底在任何海报上都能保证白字可读，且不与主色冲突。
class _PosterBadge extends StatelessWidget {
  const _PosterBadge({super.key, required this.text, this.highlight = false});

  final String text;

  /// 评分角标用暖色强调（年份是中性信息）。
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? const Color(0xCCE8830C) : const Color(0x99000000),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          height: 1.2,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 滚动加载页脚：[加载中] / [加载更多] / [没有更多了]。
///
/// 为什么除了自动触发还要有按钮：第一页不足一屏时（实测站点只回 3~6 条的短
/// 分类），列表不产生任何滚动，滚动通知永远不触发，下一页就永远拿不到。
/// 按钮是这种「无滚动可滚」场景的唯一入口，同时也给不习惯无限滚动的用户一个
/// 明确的下一步。
class _ScrollFooter extends StatelessWidget {
  const _ScrollFooter({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (state.categoryLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: LoadingBlock(center: false),
          ),
        ),
      );
    }
    if (state.categoryAppendError != null && state.categoryHasMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
        child: Center(
          child: TextButton.icon(
            key: const ValueKey('category-load-more-retry'),
            onPressed: state.contentPhase == LoadPhase.loading
                ? null
                : state.retryLoadMoreCategory,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    if (state.categoryHasMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
        child: Center(
          child: TextButton.icon(
            key: const ValueKey('category-load-more'),
            onPressed: state.contentPhase == LoadPhase.loading
                ? null
                : state.loadMoreCategory,
            icon: const Icon(Icons.expand_more, size: 18),
            label: const Text('加载更多'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 20),
      child: Center(
        child: Text(
          '已经到底啦',
          key: const ValueKey('category-list-end'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 详情页（§17.2 详情页）。
class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.state,
    required this.vod,
    this.historyFlag = '',
    this.historyEpisodeId = '',
    this.resumeSeed,
    this.sourceContext,
    this.sourceSiteKey = '',
    this.entryTrace,
    this.navigationTarget,
    this.siteOverride,
    this.onSourceMatched,
    this.fromFolder = false,
  });

  final AppState state;
  final Vod vod;
  final DetailEntryTrace? entryTrace;

  /// 用**哪一份配置**看这一页（`null` = 生效配置，既有行为）。
  ///
  /// 只有「历史记录来自其它配置」时才非空：那种记录必须用原配置的站点与请求头
  /// 加载详情、播放，而**不能**为此切换生效配置（用户决定：不切配置，也不改
  /// 顶栏选中的站点）。取值见 `AppState.playbackContextFor`。
  final PlaybackSourceContext? sourceContext;

  /// 原来源配置里这条记录所属站点的 key（[sourceContext] 非空时才有意义）。
  final String sourceSiteKey;

  /// 历史命中的线路 flag（空串 = 未传入）。
  ///
  /// 由历史页传入**用户点的那一条**记录，优先于页面自己查到的"最近一条"：
  /// 同一部剧有多条历史时，点旧记录却续新记录是错的
  /// （`docs/phase6/design/02` §7.1）。
  final String historyFlag;

  /// 历史命中的集入口目标（空串 = 未传入）。
  final String historyEpisodeId;

  /// 跨源续播种子：原记录的线路/集/进度（null = 本次不是"从别的源续播"）。
  ///
  /// 跨源时 [AppState.resumePositionFor] 必然落空——它按**当前站点**的
  /// `siteKey + flag + episodeId` 查本机历史，而用户点的那条记录属于另一个源。
  /// 所以必须把原记录自带的 `positionMs/durationMs` 一路带进来，由
  /// [resolveResumeStart] 判定"是不是同一集"后再换算成起点。
  final ResumeSeed? resumeSeed;
  final NavigationPlaybackTarget? navigationTarget;
  final Site? siteOverride;

  /// 导航元数据始终属于同一张卡片；命中前 vod 没有任何站源身份。
  TmdbItem? get recommendation => vod.recommendation;
  final ValueChanged<Vod>? onSourceMatched;
  final bool fromFolder;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  /// 手动账号动作条目（JVM 标记 + 核心校验）。
  ///
  /// 命中时本页**不是**媒体详情：不加载详情/元数据，只渲染账号配置页。
  /// 未知或不合法的标记恒为 `null`，条目照旧走普通媒体路径。
  late final SpiderAccountAction? _accountAction = SpiderAccountAction.fromVod(
    widget.vod,
  );

  Widget? _folderPage;
  Widget? _detailView;
  final _backdropReadiness = TmdbBackdropReadiness();
  DetailLoadTrace? _pageLoadTrace;
  TimingsCallback? _pageFrameTimings;
  Timer? _pageFrameDeadline;
  bool _holdingRecommendationDetail = false;
  bool _observingRecommendationExit = false;

  /// 返回后恢复原详情的完成信号；恢复期间再次点推荐作品时等待它，
  /// 而不是在搜索反馈消失后静默丢弃这次导航。
  Completer<void>? _recommendationRestore;

  /// 本页加载详情/播放用的**站点**。
  ///
  /// 原来源记录要落在它自己那份配置的站点上；普通记录仍是当前选中站点
  /// （既有行为）。这里**不**调用 `selectSite`，顶栏与生效配置不受影响。
  Site? get _pageSite =>
      widget.sourceContext?.siteByKey(widget.sourceSiteKey) ??
      widget.siteOverride ??
      widget.state.selectedSite;

  /// 本页查询/写入历史用的来源 key（`null` = 沿用当前历史范围）。
  String? get _pageSourceKey {
    final context = widget.sourceContext;
    if (context == null) return null;
    return context.sourceKey;
  }

  /// 同源（同一份配置）其它站点的历史候选缓存。
  ///
  /// 为什么要缓存：[_history] 与 [_resolveDetailHistory] 在 build 里被调用多次，而这条
  /// 查询比「本站这一集」那条宽——它要扫同一个源里同名/同身份的所有行。缓存键
  /// 覆盖作品、站点、身份与聚合偏好；[_onStateChanged] 里整体失效（播放写库、
  /// 切换站点、TMDB 身份到达都会走通知）。
  List<PlaybackHistory> _crossSiteCandidates = const [];
  String _crossSiteCandidatesKey = '';

  /// 本页进度解析缓存（本站 + 同源其它站点，见 [_resolveDetailHistory]）。
  _DetailHistoryResolution? _historyResolution;
  String _historyResolutionKey = '';

  /// 播放器路由是否还开着。
  ///
  /// 开着时进度写库（播放中每 5 秒一次）只失效缓存、**不重建**：播放器整屏盖在
  /// 上面，重建这页纯属浪费；等返回后补一次重建即可（见 [_play] 的 await 之后）。
  bool _playerRouteOpen = false;

  PlaybackHistory? _writtenHistory;

  ResumeSeed? get _entryResumeSeed =>
      _writtenHistory == null ? widget.resumeSeed : null;

  ResumeSeed? _resumeSeedFor(
    VodPlayLine line,
    int index,
    ResumeSeed? override,
  ) {
    if (widget.state.detailLinesLoading) return null;
    if (override != null) return override;
    final target = widget.navigationTarget;
    final vod = _currentVod ?? widget.vod;
    final site = _pageSite;
    if (target != null &&
        target.resumeSeed != null &&
        _writtenHistory == null &&
        site != null) {
      final match = matchNavigationPlayback(
        target: target,
        site: site,
        vod: vod,
        lines: [line],
      );
      return match == null || match.episodeIndex != index
          ? null
          : navigationResumeSeedForMatch(target, match);
    }
    final written = _writtenHistory;
    if (written == null) return widget.resumeSeed;
    final route = _externalRoutes[line.flag];
    final source = route == null
        ? (_pageSourceKey ?? widget.state.activeSourceKey)
        : widget.state.activeSourceKey;
    return written.sourceKey == source &&
            written.siteKey == (route?.siteKey ?? _pageSite?.key) &&
            written.vodId == (route?.vodId ?? _currentVod?.vodId) &&
            written.flag == line.playbackFlag &&
            written.episodeId == line.episodes[index].url
        ? resumeSeedOf(written)
        : null;
  }

  bool get _usingEntryHistory =>
      _writtenHistory == null &&
      (widget.resumeSeed != null ||
          widget.historyFlag.isNotEmpty ||
          widget.historyEpisodeId.isNotEmpty);

  /// 当前选中线路的 `flag`（`04` §3.1 ④）。
  ///
  /// 点击线路条即切换，下方剧集卡片随之变成该线路的集（对齐上游 `@id/flag`）。
  /// 空串表示「尚未选定」，此时默认取第一条线路。
  String _selectedLineFlag = '';

  /// 剧集卡片是否倒序（对齐上游 `@id/episodeReverse`）。
  bool _episodesReversed = false;
  final _episodeProjection =
      _EpisodeProjectionCache<_DetailEpisodeProjection>();
  final _allSeasonsProjection = _EpisodeProjectionCache<List<TmdbEpisode>>();
  final _metadataCardsProjection =
      _EpisodeProjectionCache<List<TmdbEpisodeCard>>();

  /// 剧集是否网格模式（对齐上游 `@id/episodeViewMode`）。
  ///
  /// 初值取用户偏好（`UiEpisodeViewMode`，默认网格）：这是「上次怎么看的，
  /// 这次还怎么看」的记忆，不再是每次进详情页都重置的临时状态。
  /// 用 `late` 初始化器是为了能读 `widget`——它在 `initState` 之后才求值。
  late bool _episodeGridMode =
      widget.state.episodeViewMode == UiEpisodeViewMode.grid;
  late bool _episodeShowScrapedName = widget.state.episodeShowScrapedName;
  late bool _episodeAggregateVersions = widget.state.episodeAggregateVersions;
  bool _versionDialogOpen = false;
  int _episodeSelectionEpoch = 0;

  /// 选集区间下标（`docs/phase6/design/03` §4.4）。
  ///
  /// 页面级临时状态（与 `_episodesReversed` / `_episodeGridMode` 同级），
  /// **不进 `AppState`**：它是纯展示状态，跨页面保留没有意义。
  int _rangeIndex = 0;

  /// 用户是否**手动**点过区间 chip。
  ///
  /// 手动选过之后切集不再重置区间（对齐上游 `manualEpisodeRange`）：
  /// 用户的显式意图优先于自动跟随。
  bool _manualRange = false;
  int? _allShareRange;

  /// 上一次渲染时的季度序号，用于检测切季（`design/03` §5.1）。
  int _lastSeasonEpoch = -1;

  /// 已触发过「按季聚合」的「作品 + 代际」键（全集摊平用）。
  ///
  /// 记键而不是记 bool：换作品/重新加载会推进 `TmdbState.generation`，那时必须
  /// 再拉一次；同一代际内重复触发只是白打一串季节请求。
  String _aggregateRequestKey = '';

  /// 聚合已经**落地**（成功，或全部季失败）的「作品 + 代际」键。
  ///
  /// 为什么要与 [_aggregateRequestKey] 分开：请求发出不等于有结果。无线路模式下
  /// 「还没结果」必须继续转圈（否则先闪一帧「没有可播放的剧集」假空态），而
  /// 「有结果但一季都没拿到」必须立刻退回占位卡片，不能永远转圈。
  String _aggregateSettledKey = '';

  /// 换源并入的**外部线路**（页面级临时状态）。
  ///
  /// 三条集合按 `flag` 对齐，缺一不可：
  /// - [_externalLines] 是渲染用的线路（`flag = 站点名 · 原线路名`）；
  /// - [_externalRoutes] 记住它真正来自哪个站点/哪个 vod，播放时定向解析；
  /// - [_externalStatus] 记住该站点的健康态，行尾色点用来源色。
  ///
  /// 全部**不写盘**：换源是「这一次看这部片」的临时选择，写盘会让下一次进别的
  /// 剧也带着上一部剧的外部线路（串线路）。
  final List<VodPlayLine> _externalLines = [];
  static const _automaticLineFlag = '自动匹配';
  NavigationPlaybackSession? _navigationDiscovery;
  List<NavigationSourceCollection> _navigationPlaybackSources = const [];
  final _navigationLineKeys = <String, String>{};
  Timer? _navigationDiscoveryDelay;
  bool _navigationDiscoveryAttempted = false;
  NavigationPlaybackSettings? _navigationRoundSettings;
  bool _navigationScopeUnselected = false;
  String? _navigationPlaybackMessage;
  int _navigationClickEpoch = 0;
  SiteService? _navigationService;
  String? _navigationSourceKey;
  Completer<void>? _navigationIntentCancelled;
  final Map<String, SwapLineRoute> _externalRoutes = {};
  final Map<String, SourceStatus> _externalStatus = {};

  /// 「换源后自动续播」的待续播集号；-1 表示当前没有这个意图。
  ///
  /// 用户在一集**播不出来**时才需要它：换源并入后应当接着播刚才那一集，而不是
  /// 回到第 1 集。这是一次性的意图，用过即复位（见 [_openSourceSwap]）。
  ///
  /// 注意它只是**原线路里的数组下标**（= 下面的 ordinal 减一），绝不能再拿去当
  /// 新线路的下标：不同站点的剧集数组**不同构**（可能含预告/花絮、可能季集
  /// 混排），下标相同不等于同一集。定位同一集靠下面两个「集号锚点」，
  /// 见 [_locateResumeEpisode]。
  int _pendingResumeEpisode = -1;

  /// 被点那一集在**它自己那条线路**里的 1-based 序号（episodeIndex + 1）。
  ///
  /// 新线路没有 tmdb 集号时按集名里的数字回落到它（第06集 / EP06 / S01E06）。
  int _pendingResumeOrdinal = -1;

  /// 被点那一集的 extra['tmdb_episode_number']；取不到为 -1。
  ///
  /// 这是首选锚点：集号是**语义**身份，不随外部线路的数组形态（预告/花絮/季集
  /// 混排）漂移。
  int _pendingResumeEpisodeNumber = -1;

  /// 自动续播那一次 [_play] 期间为 true：此时失败不再弹换源确认框。
  ///
  /// 否则「续播也失败」会再问一次换源，确认后又续播，形成自我递归的对话框。
  bool _resumingAfterSwap = false;

  /// 解析阶段是否在途；仅用于**显式**区分所有权，避免旧调用收掉后一次的反馈。
  ///
  /// 真正的防重入由 `AsyncActionFeedback` 按 owner（本页 context）判定：
  /// 同一 owner 已有在途动作时 `begin` 返回 null。这个令牌只回答一件事——
  /// 现在这个 feedback 是不是「我这一次调用」拿到的。
  AsyncActionFeedback? _playFeedback;

  /// 上一次已经推成通知的详情错误。
  ///
  /// 与 `app.dart` 的 `_shownLastError` 同一做法：拿上一次投影过的值做比较，只在
  /// 值**变成另一个错误**时推一条，因此同一个错误不会重复弹。比较用 [identical]，
  /// 所以「清掉后再来一个新错误」会重新推——按「非空与否」比较就做不到这一点。
  AppError? _shownDetailError;
  String? _resolvedExplicitPlayId;
  ExplicitEpisodeMatch? _explicitEpisode;
  bool _explicitEpisodePending = false;
  String? _explicitEpisodeError;
  bool _explicitHistoryMatches = false;

  /// 当前由详情错误推出去的那条通知的 id（没有则为 null）。
  int? _detailErrorToastId;

  /// 页面内已占用的线路 `flag`（原线路 + 已并入的外部线路）。
  Set<String> get _takenFlags => {for (final line in _externalLines) line.flag};

  /// 本页**全部**线路：来源线路在前，外部并入线路恒在其后。
  ///
  /// 合并顺序是定案：外部线路是「补充」，排在后面才不会让原本习惯的线路
  /// 位置发生跳动；所有需要「全部线路」的地方都必须走这里，否则会出现
  /// 「线路条有 4 条、hero 播的还是第 1 条」这类分裂。
  List<VodPlayLine> _linesOf(Vod vod) => [
    ...widget.state.playLinesOf(vod),
    ..._externalLines,
  ];

  /// 历史入口明确指向当前详情中的线路时，该条线路曾经可播；导航源仍需
  /// 保留它，才能让最近观看继续恢复这一条记录。
  bool _isHistoryPlaybackLine(VodPlayLine line) {
    final historyFlag = widget.historyFlag;
    return historyFlag.isNotEmpty &&
        (line.flag == historyFlag || line.playbackFlag == historyFlag);
  }

  bool _hasHistoryPlaybackLine(Vod vod) =>
      _linesOf(vod).any(_isHistoryPlaybackLine);

  /// 本页**真正可渲染、可播放**的线路。
  ///
  /// 导航源（`indexs == 1`）的站源线路只是索引条目（例如「片单（4 集）」），
  /// 站源在那一侧没有播放入口。用户反馈 2026-10-22：换源后线路条把这条
  /// 不可播放的线路也一并列了出来，点它只会得到「这一集没有可播放的地址」。
  /// 既然导航源的站源集数信息本来就一律丢弃，它也不该出现在线路条上——
  /// 因此导航源只认换源并入的外部线路；唯一例外是历史记录明确命中的站源线路，
  /// 它已被证明可播，重开详情时需要用于恢复播放。
  ///
  /// 普通站点仍是「原线路 + 外部线路」，与 [_linesOf] 完全一致。
  List<VodPlayLine> _playableLines(Vod vod) => _pageSite?.indexs == 1
      ? [
          ...widget.state.playLinesOf(vod).where(_isHistoryPlaybackLine),
          ..._externalLines,
        ]
      : _linesOf(vod);

  Map<String, SwapLineRoute> _displayLineRoutes(
    Vod vod,
    List<VodPlayLine> lines,
  ) {
    final site = _pageSite;
    return folderShareRoutes(
      lines: lines,
      fromFolder: widget.fromFolder,
      siteKey: site?.key ?? '',
      siteName: site?.name ?? '',
      vodId: vod.vodId,
      shareTitle: vod.vodName.trim().isEmpty ? widget.vod.vodName : vod.vodName,
      externalRoutes: _externalRoutes,
    );
  }

  /// **渲染归属门**：保留的 TMDB 数据是否属于本页影片。
  ///
  /// 为什么需要：`AppState.clearDetail()` 不再清 TMDB（否则第二次进同一部剧必然先
  /// 渲染一帧站源「原始模式」，再等 TMDB 重新请求回来才换成 TMDB 版本——用户反馈的
  /// 就是这句），于是内存里可能还留着**上一部剧**的作品维度数据。渲染侧必须先确认
  /// 归属，不属于本页的一律按「无 TMDB」降级，否则上一部剧的海报/标题/演职人员/
  /// 季集数字会串到本页（这正是当初 `clear()` 要解决的问题，不能为了秒开换回来）。
  ///
  /// `vodId` 为空（还没绑定过任何作品）时按「属于本页」处理：没有别人的数据可泄漏，
  /// 而状态条/设置入口需要照常显示。**例外**是合成条目（推荐回退页，本页 `vodId`
  /// 也为空）留下的 TMDB 数据：它只属于空 id 的页面，真实条目页从回退页返回时
  /// 必须当作「没有 TMDB」，否则另一部作品的标题/海报/季集会串到本页。
  bool get _tmdbOwnsThisPage {
    final state = widget.state;
    final tmdb = state.tmdb;
    // 只认本页请求的权威条目，站源重写 ID 后仍能归属；别的剧不能借此认领。
    // 合成条目页的 id 都是空串，`detailRequestVodId` 也会与每条合成条目相等；
    // 这时全局 `selectedVod` 可能还是上一部作品，归属必须只看本页条目。
    final vod = widget.vod.vodId.isEmpty
        ? widget.vod
        : state.detailRequestVodId == widget.vod.vodId
        ? state.selectedVod ?? widget.vod
        : widget.vod;
    if (widget.recommendation != null &&
        identical(tmdb.vod?.recommendation, widget.recommendation)) {
      return true;
    }
    if (vod.vodId.isNotEmpty) return tmdb.belongsTo(vod.vodId);
    if (tmdb.vodId.isNotEmpty) return false;
    // 合成条目页（推荐 / 缺站详情）没有 id 可判归属：空 id 的残留数据只属于
    // 上一部作品，必须再比一次身份或标题，否则新页面首帧会借用它的封面与简介。
    final declared = TmdbIdentity.from(
      vod.extra['media_type'],
      vod.extra['tmdb_id'],
    );
    if (declared != null) {
      final retained = tmdb.identity;
      return retained == null || retained == declared;
    }
    if (widget.recommendation?.externalIdentity != null) {
      return identical(tmdb.vod, widget.vod);
    }
    final retainedTitle = tmdb.vod?.vodName;
    return retainedTitle == null || retainedTitle == vod.vodName;
  }

  /// 属于本页影片的 TMDB 状态；`null` 表示按「无 TMDB」渲染。
  TmdbState? get _ownedTmdb => _tmdbOwnsThisPage ? widget.state.tmdb : null;

  TmdbState? _buildingTmdb;
  TmdbDetailData? _buildingTmdbData;

  TmdbDetailData? _dataOf(TmdbState? tmdb) =>
      tmdb != null && identical(tmdb, _buildingTmdb)
      ? _buildingTmdbData
      : tmdb?.detailData;

  /// 本页是不是**推荐回退页**：条目没有站源身份（`vodId` 为空）。
  ///
  /// 推荐卡片在当前站点没命中时，用 [recommendationFallbackVod] 造一条只有 TMDB
  /// 展示字段的合成条目：它没有可请求的 `vod_id`（[AppState.loadDetail] 因此跳过
  /// 站源详情请求），页面按导航源形态渲染——TMDB 剧集卡片 + 换源入口。
  bool get _navSourceFallback => widget.vod.vodId.isEmpty;

  /// 是否走「导航源」的极简选集路径：本页站点是导航源（`indexs == 1`）或本页是
  /// 推荐回退页，且用户**还没有换源**。
  ///
  /// 换源并入外部线路后判据自然失效（[_externalLines] 非空），页面回到既有的
  /// 「线路条 + 该线路的集」——那时才有真实线路与真实集可播（用户决策 5）。
  /// 导航源本身没有播放线路（用户原话：「实际也没有播放线路」）。
  NavigationPlaybackMode get _navigationMode => effectiveNavigationPlaybackMode(
    _navigationRoundSettings?.mode ??
        widget.state.navigationPlaybackSettings.mode,
    isNavigationSource: !_navSourceFallback && _pageSite?.indexs == 1,
  );

  bool get _navigationDefaultAvailable =>
      !_matchingRecommendation &&
      (_navSourceFallback || _pageSite?.indexs == 1) &&
      !_hasHistoryPlaybackLine(_currentVod ?? widget.vod) &&
      _navigationMode != NavigationPlaybackMode.legacy &&
      _navigationMode != NavigationPlaybackMode.search;

  bool get _navSourceMode =>
      (_navSourceFallback || _pageSite?.indexs == 1) &&
      !_hasHistoryPlaybackLine(_currentVod ?? widget.vod) &&
      (_navigationDefaultAvailable
          ? _selectedLineFlag.isEmpty || _selectedLineFlag == _automaticLineFlag
          : _externalLines.isEmpty);

  @override
  void initState() {
    super.initState();
    _navigationRoundSettings ??= widget.state.navigationPlaybackSettings;
    // 账号条目没有媒体详情：不发详情请求，也不注册详情相关的监听。
    if (_accountAction != null) {
      _scheduleEntryShell();
      return;
    }
    if (widget.vod.isFolder && !isBridgeFolderVodId(widget.vod.vodId)) {
      final state = widget.state;
      final source =
          widget.sourceContext ??
          state.playbackContextFor(state.activeSourceKey);
      final siteKey = _pageSite?.key ?? '';
      _folderPage = FolderBrowserPage(
        state: state,
        folder: widget.vod,
        site: source?.siteByKey(siteKey) ?? _pageSite,
        service: source?.service ?? state.siteService,
        filters: Map.of(state.categoryFilters),
        sourceContext: source,
      );
      _scheduleEntryShell();
      return;
    }
    // 必须监听 AppState：详情请求在页面挂载后才完成，不重建就永远停在加载中
    // （实测「第一次进去说没有线路、第二次一直转圈」的直接成因）。
    // 搜索页、Spider 管理页同样监听了各自的状态变更。
    widget.state.addListener(_onStateChanged);
    // TMDB 区块也需监听（异步匹配/详情完成后重建，`04` §3.3）。
    widget.state.tmdb.addListener(_onTmdbStateChanged);
    // 播放进度写库单独订阅：它不走全局 notify（播放中每 5 秒一次，全局通知会
    // 把首页/侧栏一起重建），见 [AppState.progressRevision]。
    widget.state.progressRevision.addListener(_onProgressWritten);
    _initialLoadClock = Stopwatch()..start();
    _initialLoadPending = true;
    _scheduleInitialLoad();
  }

  late final Vod? _recommendationMetadata = widget.recommendation == null
      ? null
      : widget.vod;

  late bool _matchingRecommendation = widget.recommendation != null &&
      widget.onSourceMatched != null && _pageSite != null &&
      _navSourceFallback &&
      _pageSite?.indexs != 1 &&
      widget.vod.vodName.trim().isNotEmpty;

  @override
  void didUpdateWidget(DetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recommendation != null &&
        oldWidget.vod.vodId.isEmpty && !_navSourceFallback) {
      _initialLoadPending = true;
      _scheduleInitialLoad();
    }
  }

  /// 与元数据并行。旧页面、已换源或已切换配置时，结果不能占用全局详情槽。
  Future<void> _matchRecommendation(Future<void> detailLoaded) async {
    final state = widget.state;
    final site = _pageSite!;
    final source = state.activeSourceKey;
    final service = state.siteService;
    final trace = state.detailLoadTrace;
    final target = await resolveRecommendationTarget(
      item: widget.recommendation!,
      site: site,
      similarityPercent: state.searchSimilarity,
      search: (site, keyword) async {
        final result = await state.search(site, keyword: keyword, quick: true);
        return result?.list.where((vod) =>
            vod.vodId.trim().isNotEmpty &&
            SpiderAccountAction.fromVod(vod) == null).toList();
      },
    );
    if (!mounted) return;
    setState(() => _matchingRecommendation = false);
    if (ModalRoute.isCurrentOf(context) == false ||
        _holdingRecommendationDetail || _externalLines.isNotEmpty ||
        source != state.activeSourceKey ||
        !identical(service, state.siteService) ||
        site.key != state.selectedSite?.key ||
        !identical(trace, state.detailLoadTrace)) {
      return;
    }
    if (target case RecommendationSiteTarget(:final vod)) {
      widget.onSourceMatched!(mergeSourceDetailDisplay(
        detail: vod,
        listing: widget.vod,
      ));
    } else {
      _queueNavigationDiscovery(detailLoaded);
    }
  }

  bool _initialLoadPending = false;
  bool _initialLoadScheduled = false;
  Stopwatch? _initialLoadClock;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != false && _initialLoadPending) {
      _scheduleInitialLoad();
    }
  }

  void _scheduleInitialLoad() {
    if (!_initialLoadPending || _initialLoadScheduled) return;
    _initialLoadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialLoadScheduled = false;
      if (!mounted ||
          !_initialLoadPending ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      _initialLoadPending = false;
      _markEntryShell();
      _syncDetailErrorToast();
      final detailLoaded = _loadPageDetail(
        mountToShell: _initialLoadClock?.elapsed,
      );
      if (_matchingRecommendation) {
        unawaited(_matchRecommendation(detailLoaded));
      } else {
        _queueNavigationDiscovery(detailLoaded);
      }
      _initialLoadClock = null;
    });
  }

  void _scheduleEntryShell() {
    if (widget.entryTrace == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _markEntryShell());
  }

  void _markEntryShell() {
    final entry = widget.entryTrace;
    if (!mounted || entry == null || entry.finished) return;
    if (ModalRoute.isCurrentOf(context) == false) {
      entry.finish('route_not_current');
      return;
    }
    entry.firstShell(
      frameNumber:
          SchedulerBinding.instance.platformDispatcher.frameData.frameNumber,
      kind: _accountAction != null
          ? 'account'
          : widget.vod.isFolder
          ? 'folder'
          : widget.vod.vodId.isEmpty
          ? 'synthetic'
          : 'source',
    );
  }

  bool get _navigationOwnerCurrent =>
      _navigationService != null &&
      identical(_navigationService, widget.state.siteService) &&
      _navigationSourceKey == widget.state.activeSourceKey;

  void _cancelNavigationIntent() {
    _navigationClickEpoch++;
    _playFeedback?.close();
    _playFeedback = null;
    final pending = _navigationIntentCancelled;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  void _invalidateNavigationSources() {
    _cancelNavigationIntent();
    _stopNavigationDiscovery();
    _navigationPlaybackSources = const [];
    _navigationLineKeys.clear();
    _externalLines.clear();
    _externalRoutes.clear();
    _externalStatus.clear();
    _selectedLineFlag = '';
    _allShareRange = null;
  }

  bool get _shouldDiscoverNavigationSources =>
      _navigationDefaultAvailable &&
      (_navigationMode != NavigationPlaybackMode.sourceAware ||
          _navSourceFallback ||
          _pageSite?.changeable != false);

  bool get _navigationMetadataReady {
    final metadata = _ownedTmdb;
    if (metadata?.phase == TmdbLoadPhase.disabled) return true;
    if (metadata?.detail == null) return false;
    final vod = _currentVod ?? widget.vod;
    final identity =
        metadata?.identity ??
        vod.tmdb?.identity ??
        TmdbIdentity.from(vod.extra['media_type'], vod.extra['tmdb_id']);
    return !_navigationRoundSettings!.preferCompleteSources ||
        identity?.isMovie == true ||
        metadata!.seasonEpisodeCounts.isNotEmpty;
  }

  void _queueNavigationDiscovery(Future<void> detailLoaded) {
    _navigationRoundSettings ??= widget.state.navigationPlaybackSettings;
    if (!_shouldDiscoverNavigationSources) return;
    _navigationService = widget.state.siteService;
    _navigationSourceKey = widget.state.activeSourceKey;
    if (_navigationMetadataReady) {
      _startNavigationDiscovery();
      return;
    }
    late final Timer delay;
    void ready() {
      if (identical(_navigationDiscoveryDelay, delay)) {
        _startNavigationDiscovery();
      }
    }

    delay = _navigationDiscoveryDelay = Timer(
      const Duration(seconds: 3),
      ready,
    );
    unawaited(detailLoaded.then((_) => ready()));
  }

  void _startNavigationDiscovery() {
    _navigationDiscoveryAttempted = true;
    _navigationDiscoveryDelay?.cancel();
    _navigationDiscoveryDelay = null;
    if (!mounted ||
        !_navigationOwnerCurrent ||
        !_shouldDiscoverNavigationSources ||
        ModalRoute.isCurrentOf(context) == false ||
        _navigationDiscovery != null) {
      return;
    }
    final target = widget.state.navigationPlaybackTargetFor(
      _currentVod ?? widget.vod,
      origin: _navSourceFallback ? null : _pageSite,
      metadata: _ownedTmdb,
    );
    final session = widget.state.createNavigationPlaybackSession(
      target,
      collectSources: true,
    );
    _navigationDiscovery = session;
    _navigationRoundSettings ??= session.settings;
    final selection = widget.state.navigationPlaybackSelection;
    _navigationScopeUnselected =
        !selection.allSources && selection.selectedSiteKeys.isEmpty;
    session.addListener(_onNavigationDiscovery);
    unawaited(session.start());
  }

  void _stopNavigationDiscovery() {
    _navigationDiscoveryDelay?.cancel();
    _navigationDiscoveryDelay = null;
    final session = _navigationDiscovery;
    _navigationDiscovery = null;
    if (session == null) return;
    session.removeListener(_onNavigationDiscovery);
    widget.state.cancelNavigationPlayback(session, 'detail_disposed');
    session.dispose();
  }

  String _navigationLineKey(NavigationSourceCollection item, VodPlayLine line) {
    final route = item.routes[line.flag];
    return jsonEncode([
      route?.siteKey ?? item.site.key,
      route?.vodId ?? item.vod.vodId,
      line.playbackFlag,
    ]);
  }

  void _onNavigationDiscovery() {
    final session = _navigationDiscovery;
    if (!mounted ||
        session == null ||
        !_navigationOwnerCurrent ||
        (!_playerRouteOpen && ModalRoute.isCurrentOf(context) == false)) {
      return;
    }
    if (!session.cancelled) _mergeNavigationSources(session);
    setState(() {});
  }

  bool get _navigationDiscoveryRunning =>
      _navigationDiscoveryDelay != null ||
      (_navigationDiscovery != null &&
          !_navigationDiscovery!.matchingComplete &&
          !_navigationDiscovery!.cancelled);

  bool get _hasNavigationSearchScope =>
      widget.state.navigationPlaybackSources.any(
        (option) =>
            option.enabled &&
            widget.state.navigationPlaybackSelection.includes(option.site.key),
      );

  void _retryNavigationDiscovery() {
    if (!mounted ||
        _navigationDiscoveryRunning ||
        ModalRoute.isCurrentOf(context) == false ||
        !_navigationOwnerCurrent ||
        !_hasNavigationSearchScope) {
      return;
    }
    _cancelNavigationIntent();
    _stopNavigationDiscovery();
    _navigationRoundSettings = widget.state.navigationPlaybackSettings;
    _navigationPlaybackMessage = null;
    _navigationDiscoveryAttempted = false;
    _navigationPlaybackSources = const [];
    setState(() {});
    if (_shouldDiscoverNavigationSources) {
      _queueNavigationDiscovery(Future<void>.value());
    }
  }

  Widget _buildNavigationDiscoveryStatus(List<VodPlayLine> lines) {
    final session = _navigationDiscovery;
    final enabled = _shouldDiscoverNavigationSources;
    final obsolete = _navigationService != null && !_navigationOwnerCurrent;
    final emptyScope = session?.sources.isEmpty ?? !_hasNavigationSearchScope;
    final running =
        enabled &&
        !obsolete &&
        !emptyScope &&
        (_navigationDiscoveryRunning || !_navigationDiscoveryAttempted);
    final message = obsolete
        ? '来源配置已更改，请重新进入详情'
        : !enabled
        ? null
        : emptyScope
        ? (_navigationScopeUnselected
              ? '未选择自动找源的来源，请在设置中选择来源或手动找源'
              : '暂无符合自动找源条件的来源，可检查设置或手动找源')
        : session?.cancelled == true ||
              (session == null && _navigationDiscoveryAttempted)
        ? '查找已停止，可重新查找或手动找源'
        : running
        ? '正在查找播放来源…'
        : lines.isEmpty
        ? '未找到匹配来源'
        : null;
    if (message == null && _navigationPlaybackMessage == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      key: const ValueKey('navigation-discovery-status'),
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (message != null)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (running) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: AppSpace.sm),
                ],
                Expanded(
                  child: Text(
                    message,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          if (_navigationPlaybackMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.sm),
              child: Text(_navigationPlaybackMessage!),
            ),
          Wrap(
            spacing: AppSpace.sm,
            children: [
              if (lines.isEmpty)
                TextButton.icon(
                  key: const ValueKey('navigation-manual-finder'),
                  onPressed: _openSourceSwap,
                  icon: const Icon(Icons.search, size: 18),
                  label: const Text('手动找源'),
                ),
              if (enabled)
                TextButton.icon(
                  key: const ValueKey('navigation-discovery-retry'),
                  onPressed: running || obsolete || !_hasNavigationSearchScope
                      ? null
                      : _retryNavigationDiscovery,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重新查找'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _mergeNavigationSources(NavigationPlaybackSession session) {
    final statuses = _siteStatusByKey();
    var changed = false;
    final matched = [
      for (final match in session.matches)
        ?collectNavigationSources(
          target: session.target,
          site: match.site,
          vod: match.vod,
          lines: match.lines,
          routes: match.routes,
        ),
    ];
    final collections = [...session.collections, ...matched];
    _navigationPlaybackSources = [...session.playbackCollections, ...matched];
    for (final item in collections) {
      if (widget.state.isSiteBlocked(item.site.key)) continue;
      for (final line in item.lines) {
        final key = _navigationLineKey(item, line);
        if (_navigationLineKeys.containsKey(key)) continue;
        final existing = _externalLines.where((candidate) {
          final route = _externalRoutes[candidate.flag];
          final itemRoute = item.routes[line.flag];
          return route?.siteKey == (itemRoute?.siteKey ?? item.site.key) &&
              route?.vodId == (itemRoute?.vodId ?? item.vod.vodId) &&
              candidate.playbackFlag == line.playbackFlag;
        }).firstOrNull;
        if (existing != null) {
          _navigationLineKeys[key] = existing.flag;
          continue;
        }
        final merged = externalPlayLine(
          siteName: item.site.name,
          line: line,
          taken: {..._takenFlags, _automaticLineFlag},
        );
        _externalLines.add(merged);
        _navigationLineKeys[key] = merged.flag;
        _externalRoutes[merged.flag] =
            item.routes[line.flag] ??
            SwapLineRoute(
              siteKey: item.site.key,
              siteName: item.site.name,
              vodId: item.vod.vodId,
            );
        _externalStatus[merged.flag] =
            statuses[item.site.key] ?? SourceStatus.unknown;
        changed = true;
      }
    }
    final sources = session.sources;
    final order = {
      for (var i = 0; i < sources.length; i++)
        sources[i].site.key: collections.length + i,
      for (var i = 0; i < collections.length; i++) collections[i].site.key: i,
    };
    final flags = _externalLines.map((line) => line.flag).toList();
    _externalLines.sort((a, b) {
      final rankA = order[_externalRoutes[a.flag]?.siteKey] ?? order.length;
      final rankB = order[_externalRoutes[b.flag]?.siteKey] ?? order.length;
      final rank = rankA.compareTo(rankB);
      return rank != 0
          ? rank
          : flags.indexOf(a.flag).compareTo(flags.indexOf(b.flag));
    });
    if (changed) setState(() {});
  }

  Widget _buildNavigationLineSelector(List<VodPlayLine> lines) {
    final defaultLine = VodPlayLine(
      flag: _automaticLineFlag,
      episodes: const [],
    );
    final choices = [defaultLine, ...lines];
    final selected = _navSourceMode
        ? _automaticLineFlag
        : _activeLine(lines).flag;
    return TmdbLineSelector(
      lines: choices,
      lineRoutes: _displayLineRoutes(_currentVod ?? widget.vod, lines),
      selectedFlag: selected,
      episodeCounts: {
        for (final line in lines) line.flag: line.episodes.length,
      },
      onChanged: (line) {
        _cancelNavigationIntent();
        if (line.flag == _automaticLineFlag) {
          setState(() {
            _selectedLineFlag = _automaticLineFlag;
            _allShareRange = null;
            _episodeSelectionEpoch++;
            _manualRange = false;
          });
        } else {
          _selectLine(line, lines);
        }
      },
      externalOrigins: {
        for (final entry in _externalRoutes.entries)
          entry.key: entry.value.siteName,
      },
      externalStatus: _externalStatus,
      onSwapSource: _openSourceSwap,
    );
  }

  Future<void> _playAutomaticTarget(NavigationPlaybackTarget target) async {
    if (!_navigationOwnerCurrent) {
      if (_navigationService != null) return;
      _navigationService = widget.state.siteService;
      _navigationSourceKey = widget.state.activeSourceKey;
    }
    if (_navigationDiscoveryDelay != null) _startNavigationDiscovery();
    final feedback = AsyncActionFeedback.begin(context, '正在匹配播放来源');
    if (feedback == null) return;
    final epoch = ++_navigationClickEpoch;
    final cancelled = Completer<void>();
    _navigationIntentCancelled = cancelled;
    _playFeedback = feedback;
    NavigationPlaybackSession? playback;
    var playerOpen = false;
    void syncPlaybackSources() {
      final session = playback;
      if (!mounted ||
          session == null ||
          session.cancelled ||
          epoch != _navigationClickEpoch ||
          !_navigationOwnerCurrent ||
          (!playerOpen && ModalRoute.isCurrentOf(context) == false)) {
        return;
      }
      _mergeNavigationSources(session);
    }

    bool current() =>
        mounted &&
        feedback.isCurrent &&
        epoch == _navigationClickEpoch &&
        _navigationOwnerCurrent &&
        _navSourceMode &&
        !(_navigationDiscovery?.cancelled ?? false) &&
        !(playback?.cancelled ?? false) &&
        ModalRoute.isCurrentOf(context) != false;
    try {
      final discovery = _navigationDiscovery;
      final settings =
          discovery?.settings ?? widget.state.navigationPlaybackSettings;
      (NavigationPlaybackMatch, VodPlayLine)? pickReady() {
        (NavigationPlaybackMatch, VodPlayLine)? backup;
        var bestScore = -1.0;
        final settled =
            discovery == null ||
            discovery.matchingComplete ||
            discovery.cancelled;
        for (final item in _navigationPlaybackSources) {
          if (widget.state.isSiteBlocked(item.site.key)) continue;
          final match = matchNavigationPlayback(
            target: target,
            site: item.site,
            vod: item.vod,
            lines: item.lines,
            preferCompleteSources: settings.preferCompleteSources,
          );
          if (match == null) continue;
          final flag =
              _navigationLineKeys[_navigationLineKey(item, match.line)];
          final line = _externalLines
              .where((candidate) => candidate.flag == flag)
              .firstOrNull;
          if (line == null) continue;
          final score = settings.preferCompleteSources
              ? navigationSourceCompleteness(target, match.vod, [
                  match.line,
                ], seasonNumber: match.seasonNumber)
              : null;
          if (score == null ||
              score >= settings.minEpisodeCompletenessPercent / 100) {
            return (match, line);
          }
          if (settled && score > bestScore) {
            backup = (match, line);
            bestScore = score;
          }
        }
        return backup;
      }

      while (current()) {
        final ready = pickReady();
        if (ready != null) {
          final (match, line) = ready;
          feedback.close();
          if (identical(_playFeedback, feedback)) _playFeedback = null;
          await _play(
            _currentVod ?? widget.vod,
            line,
            match.episodeIndex,
            resumeSeedOverride: navigationResumeSeedForMatch(target, match),
            isCurrent: () =>
                epoch == _navigationClickEpoch &&
                _navigationOwnerCurrent &&
                identical(discovery, _navigationDiscovery) &&
                !(discovery?.cancelled ?? false),
          );
          return;
        }
        if (discovery == null ||
            discovery.matchingComplete ||
            discovery.cancelled) {
          break;
        }
        final changed = Completer<void>();
        void notified() {
          if (!changed.isCompleted) changed.complete();
        }

        discovery.addListener(notified);
        try {
          await Future.any([changed.future, cancelled.future]);
        } finally {
          discovery.removeListener(notified);
        }
      }
      if (!current()) return;
      if (discovery != null || _navigationDiscoveryAttempted) {
        setState(() => _navigationPlaybackMessage = '未找到该集的匹配来源，可手动找源或重新查找');
        return;
      }
      feedback.dismiss();
      playback = widget.state.createNavigationPlaybackSession(target);
      playback.addListener(syncPlaybackSources);
      unawaited(playback.start());
      while (current()) {
        final attempt = playback.claimNext();
        if (attempt != null) {
          final PlaybackRequest? resolvedRequest;
          try {
            resolvedRequest = await widget.state.resolveNavigationPlaybackMatch(
              attempt.match,
              target,
              isCurrent: current,
            );
          } catch (error) {
            if (!current() || (error is AppError && error.isCancellation)) {
              return;
            }
            playback.markFailed(attempt.id, error);
            continue;
          }
          if (!mounted || !current()) return;
          final request = resolvedRequest;
          if (request != null) {
            feedback.close();
            if (identical(_playFeedback, feedback)) _playFeedback = null;
            _playerRouteOpen = true;
            playerOpen = true;
            try {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      PlayerPage(state: widget.state, request: request),
                ),
              );
            } finally {
              playerOpen = false;
              _playerRouteOpen = false;
            }
            return;
          }
          playback.markFailed(attempt.id, StateError('未取得可播放地址'));
          continue;
        }
        if (playback.exhausted || playback.cancelled) break;
        final changed = Completer<void>();
        void notified() {
          if (!changed.isCompleted) changed.complete();
        }

        playback.addListener(notified);
        try {
          await Future.any([changed.future, cancelled.future]);
        } finally {
          playback.removeListener(notified);
        }
      }
      if (current()) showToast('未找到该集的匹配线路，请手动换源。');
    } finally {
      if (playback != null) {
        playback.removeListener(syncPlaybackSources);
        widget.state.cancelNavigationPlayback(playback, 'detail_play_finished');
        playback.dispose();
      }
      if (identical(_playFeedback, feedback)) _playFeedback = null;
      if (identical(_navigationIntentCancelled, cancelled)) {
        _navigationIntentCancelled = null;
      }
      feedback.close();
    }
  }

  Future<void> _loadPageDetail({Duration? mountToShell}) {
    _finishPageFrameTrace('superseded');
    final state = widget.state;
    final previous = state.detailLoadTrace;
    final pending = state.loadDetail(
      widget.vod,
      siteOverride: _pageSite,
      serviceOverride: widget.sourceContext?.service,
    );
    final trace = state.detailLoadTrace;
    if (trace == null || identical(previous, trace)) return pending;
    widget.entryTrace?.linkDetailRun(trace.runId);
    _pageLoadTrace = trace;
    if (mountToShell != null) {
      trace.mark(
        'page_shell',
        fields: 'mountToShellMs=${mountToShell.inMilliseconds}',
      );
    }
    final binding = SchedulerBinding.instance;
    final frame = binding.platformDispatcher.frameData.frameNumber;
    if (frame >= 0) {
      trace.beginFrames(frame + 1);
      void timings(List<FrameTiming> frames) {
        trace.recordFrames(frames);
        if (trace.framesFinished && identical(_pageLoadTrace, trace)) {
          _finishPageFrameTrace();
        }
      }

      _pageFrameTimings = timings;
      binding.addTimingsCallback(timings);
    }
    return pending;
  }

  void _markFirstDetailFrame(LoadPhase phase, int playableLines) {
    final trace = _pageLoadTrace;
    if (trace == null ||
        !identical(trace, widget.state.detailLoadTrace) ||
        widget.state.detailRequestVodId != widget.vod.vodId ||
        (phase != LoadPhase.ready &&
            phase != LoadPhase.failed &&
            !(widget.state.detailLinesLoading && playableLines > 0)) ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final stage = phase == LoadPhase.failed
        ? 'first_error_frame'
        : 'first_detail_frame';
    if (trace.hasStage(stage)) return;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(_pageLoadTrace, trace) ||
          !identical(widget.state.detailLoadTrace, trace) ||
          widget.state.detailPhase != phase ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      trace.mark(
        stage,
        fields:
            'playableLines=$playableLines '
            'partial=${widget.state.detailLinesLoading}',
      );
      if (_pageFrameTimings == null) {
        _finishPageFrameTrace('no_engine_frame');
        return;
      }
      trace.endFrames(binding.platformDispatcher.frameData.frameNumber, stage);
      if (trace.framesFinished) {
        _finishPageFrameTrace();
        return;
      }
      // Engine timings are batched; don't remove the callback before this frame is reported.
      _pageFrameDeadline ??= Timer(const Duration(seconds: 2), () {
        _finishPageFrameTrace('report_timeout');
      });
    });
  }

  void _finishPageFrameTrace([String? reason]) {
    _pageFrameDeadline?.cancel();
    _pageFrameDeadline = null;
    final timings = _pageFrameTimings;
    if (timings != null) {
      SchedulerBinding.instance.removeTimingsCallback(timings);
      _pageFrameTimings = null;
    }
    if (reason != null) _pageLoadTrace?.finishFrames(reason);
    _pageLoadTrace = null;
  }

  ExternalDetail? _externalMeta;
  MetaFieldSnapshots? _externalFields;
  ExternalCommentPage _externalComments = const ExternalCommentPage();

  /// 已经为哪一次请求取过短评（避免每帧重复抓）。
  String? _commentsKey;
  String? _videosKey;
  int _videosGeneration = 0;
  // null 表示请求中，空列表表示已完成且无结果。
  final _externalVideos = <MetaSourceKind, List<TmdbVideo>?>{};

  /// 额外来源的评分（豆瓣等）；TMDB 分由 headerData 自带，不重复。
  Map<MetaSourceKind, double> _extraRatings = const {};
  String? _ratingsKey;

  /// 短评自己的一趟请求代数：与详情那趟互不取消。
  int _commentsGeneration = 0;

  /// 评分自己的一趟请求代数：与详情、短评都不互相取消。
  int _ratingsGeneration = 0;
  bool _externalCommentsLoading = false;
  MetaQuery? _commentsQuery;
  DetailValueSnapshot? _externalMetaInputs;
  Object? _externalMetaFallbackInputs;
  DetailValueFingerprint? _externalMetaFingerprint;
  DetailValueSnapshot? _externalMetaPolicy;
  DetailValueFingerprint? _externalMetaPolicyFingerprint;
  int _externalMetaPolicyFingerprintEpoch = -1;
  int _notificationEpoch = 0;

  /// 影评（长评）与短评是两条端点、两个游标，因此各存一份状态。
  ExternalReviewPage _externalReviews = const ExternalReviewPage();

  /// 「影评」标签**首次被切到才请求**：详情页的主要动作是播放，
  /// 不该为了一个用户可能不看的区块多花一次豆瓣额度。
  bool _reviewsRequested = false;
  bool _externalReviewsLoading = false;
  bool _externalReviewsLoadingMore = false;
  bool _externalReviewsFailed = false;
  int _reviewsGeneration = 0;

  /// 评论区当前标签：0 = 短评，1 = 影评。
  int _commentsTab = 0;
  int _externalMetaGeneration = 0;
  int _metaAuditEvents = 0;
  TmdbDetailData? _auditLastData;

  void _recordMetaAudit(
    String event,
    String reason, {
    String categories = 'none',
    bool modelChanged = false,
    int? incomingPhotos,
    int? incomingProviders,
  }) {
    if (!detailWorkDiagnostics || _metaAuditEvents >= 24) return;
    if (event == 'clear' && _externalMeta == null && _externalFields == null) {
      return;
    }
    _metaAuditEvents++;
    widget.state.log.info(
      '[detail-meta-audit] seq=$_metaAuditEvents event=$event reason=$reason '
      'categories=$categories modelIdentityChanged=$modelChanged '
      'entry=${widget.entryTrace?.entryId ?? 'none'} '
      'epoch=$_notificationEpoch pageGeneration=$_externalMetaGeneration '
      'current=${mounted && ModalRoute.isCurrentOf(context) != false} '
      'sourcePhase=${widget.state.detailPhase.name} '
      'tmdbPhase=${_buildingTmdb?.phase.name ?? 'unobserved'} '
      'detailRun=${_pageLoadTrace?.runId ?? 'none'} '
      'incomingPhotos=${incomingPhotos ?? 'none'} '
      'incomingProviders=${incomingProviders ?? 'none'} '
      'hasExternal=${_externalMeta != null} hasFields=${_externalFields != null}',
      scope: 'metadata',
    );
  }

  /// 上一次打过的「剧照来源构成」，用于去重日志（build 每帧都跑）。
  String _lastPhotoTrace = '';

  /// 剧照构成日志：一眼看出是「没取到」「取到了没合并」还是「合并了没渲染」。
  void _traceMetaPhotos(
    TmdbDetailData? tmdb,
    ExternalDetail? external,
    TmdbDetailData? merged,
    TmdbDetailData shown,
  ) {
    final trace = [
      'tmdb=${tmdb?.photoUrls.length ?? 0}/${tmdb?.stillUrls.length ?? 0}',
      'external=${external?.data.photoUrls.length ?? 0}/${external?.data.stillUrls.length ?? 0}',
      'merged=${merged?.photoUrls.length ?? 0}/${merged?.stillUrls.length ?? 0}',
      'shown=${shown.photoUrls.length}/${shown.stillUrls.length}',
      'source=${external == null ? 'none' : external.sourceLabel}',
    ].join(' ');
    if (trace == _lastPhotoTrace) return;
    _lastPhotoTrace = trace;
    widget.state.log.info('剧照构成 $trace', scope: 'metadata');
  }

  /// 只并剧照；其余可配置字段由原始来源快照逐字段选择。
  TmdbDetailData _mergeAggregates(
    TmdbDetailData primary,
    TmdbDetailData extra,
  ) {
    final photos = <String>[...primary.photoUrls];
    for (final url in extra.photoUrls) {
      if (!photos.contains(url)) photos.add(url);
    }
    final stills = <String>[...primary.stillUrls];
    for (final url in extra.stillUrls) {
      if (!stills.contains(url)) stills.add(url);
    }
    if (photos.length == primary.photoUrls.length &&
        stills.length == primary.stillUrls.length) {
      return primary;
    }
    return TmdbDetailData(
      tmdbId: primary.tmdbId,
      networks: primary.networks,
      mediaType: primary.mediaType,
      title: primary.title,
      originalTitle: primary.originalTitle,
      overview: primary.overview,
      tagline: primary.tagline,
      posterUrl: primary.posterUrl,
      backdropUrls: primary.backdropUrls,
      posterUrls: primary.posterUrls,
      photoUrls: photos,
      stillUrls: stills,
      seasons: primary.seasons,
      cast: primary.cast,
      creators: primary.creators,
      crew: primary.crew,
      creatorTeam: primary.creatorTeam,
      directors: primary.directors,
      writers: primary.writers,
      genres: primary.genres,
      countries: primary.countries,
      languages: primary.languages,
      rating: primary.rating,
      ratingSourceLabel: primary.ratingSourceLabel,
      voteCount: primary.voteCount,
      releaseDate: primary.releaseDate,
      runtime: primary.runtime,
      seasonCount: primary.seasonCount,
      episodeCount: primary.episodeCount,
      status: primary.status,
      homepage: primary.homepage,
    );
  }

  /// 同一来源只保留一个 chip：**管线优先，但留在原位**。
  ///
  /// 为什么管线赢：它的来源顺序与启停都在设置页里由用户控制，老链路
  /// （`DetailRatingService`）只是兜底通道。
  /// 为什么原位：评分行的站名顺序是固定的（TMDB → 豆瓣 → IMDb → 烂番茄 →
  /// Metacritic）。把管线的豆瓣/IMDb 分挪到行尾，同一个站名的位置会随设置
  /// 开关漂移——同一个页面出现两种顺序正是这行标签当初要避免的。
  DetailRatings _chipsRatings(DetailRatings ratings) {
    final imdbEnabled =
        widget.state.externalMetaEnabled &&
        widget.state.metaPipeline
            .orderOf(MetaField.rating)
            .contains(MetaSourceKind.imdb);
    var replaced = false;
    final entries = <DetailRatingEntry>[];
    for (final entry in ratings.entries) {
      if (entry.source == RatingSource.imdb && !imdbEnabled) {
        replaced = true;
        continue;
      }
      final value = _pipelineRatingOf(entry.source);
      if (value == null) {
        entries.add(entry);
        continue;
      }
      entries.add(entry.withValue(value.toStringAsFixed(1)));
      replaced = true;
    }
    if (!replaced) return ratings;
    return DetailRatings(
      entries: entries,
      loading: ratings.loading,
      failed: ratings.failed,
    );
  }

  /// 管线里该站名的分值（没有则 `null`）。
  double? _pipelineRatingOf(RatingSource source) {
    for (final entry in _extraRatings.entries) {
      if (_ratingSourceOf(entry.key) == source) return entry.value;
    }
    return null;
  }

  /// 元数据来源 → 评分行站名。只有这三个站名两边都有；
  /// Bangumi / Wikidata / 爬虫源不在评分行里，它们追加在后面。
  static RatingSource? _ratingSourceOf(MetaSourceKind kind) =>
      RatingSource.fromMetaSource(kind);

  static List<RatingSource> _ratingSourceOrder(MetaFieldRule rule) => [
    for (final source in rule.order) ?_ratingSourceOf(source),
  ];

  /// 评分按 `rating` 字段的来源管线取，**与 TMDB 是否匹配无关**。
  void _ensureRatings(Vod vod) {
    if (!widget.state.externalMetaEnabled) {
      if (_ratingsKey != null || _extraRatings.isNotEmpty) {
        _ratingsGeneration++;
        _ratingsKey = null;
        _extraRatings = const {};
      }
      return;
    }
    final title = vod.vodName.trim();
    if (title.isEmpty) return;
    // IMDb 分只能按 imdb_id 取：TMDB 的 external_ids 最权威，其次是外部元数据
    // 详情携带的编号。两者都可能晚于本方法到达，所以编号要进去重键——拿到编号
    // 后自然重跑一趟，而不是拿着旧结果永远补不上 IMDb。
    var imdbId = externalImdbId(_ownedTmdb?.detail).trim();
    if (imdbId.isEmpty) imdbId = (_externalMeta?.imdbId ?? '').trim();
    final query = _metaQueryOf(vod, imdbId: imdbId);
    final rule = widget.state.metaPipeline.ruleOf(MetaField.rating);
    final key =
        '${vod.vodId}|${_pageSite?.key}|$imdbId|${query.key}|${rule.toJson()}';
    if (_ratingsKey == key) return;
    _ratingsKey = key;
    _extraRatings = const {};
    final generation = ++_ratingsGeneration;
    unawaited(() async {
      final found = await widget.state.externalMetaService.ratingsByTitle(
        query,
      );
      if (!mounted || generation != _ratingsGeneration) return;
      setState(() => _extraRatings = Map.unmodifiable(found));
    }());
  }

  /// 已尝试过的自动绑定键（同一部影片 + 同一 IMDb 编号只试一次）。
  String? _autoTmdbKey;

  /// 用 IMDb 编号把 TMDB 身份确定性地绑上（只在 TMDB 已配置且尚未匹配时）。
  ///
  /// 走的是既有手动匹配链路（`matchTmdbManual`），因此季集、站点规则、
  /// 冲突标记全部复用，没有第二套绑定逻辑。
  Future<void> _autoBindTmdb(ExternalDetail detail, Vod vod) async {
    final imdb = detail.imdbId;
    if (imdb.isEmpty) return;
    final state = widget.state;
    bool canBind() => mounted &&
        ModalRoute.isCurrentOf(context) != false &&
        identical(_externalMeta, detail) &&
        widget.vod.vodId == vod.vodId &&
        _ownedTmdb?.hasMatch != true &&
        _ownedTmdb?.phase != TmdbLoadPhase.loading &&
        widget.recommendation?.identity == null;
    if (!state.tmdbConfig.isReady || !canBind()) return;
    final key = '${vod.vodId}|$imdb';
    if (_autoTmdbKey == key) return;
    _autoTmdbKey = key;
    final identity = await state.externalMetaService.resolveIdentity(
      _metaQueryOf(vod),
      MetaSourceKind.tmdb,
      0,
    );
    if (identity == null || !canBind()) return;
    final item = await state.resolveTmdbProviderId(
      '${identity.mediaType.name}:${identity.id}',
    );
    if (item == null || !canBind()) return;
    await state.matchTmdbManual(item: item, sourceTitle: vod.vodName);
  }

  MetaQuery _videoQuery(Vod vod) => _metaQueryOf(
    vod,
    imdbId: externalImdbId(_ownedTmdb?.detail).trim().isNotEmpty
        ? externalImdbId(_ownedTmdb?.detail).trim()
        : (_externalMeta?.imdbId ?? '').trim(),
  );

  bool get _waitingForTmdbVideos =>
      (_ownedTmdb?.videosPending ?? false) ||
      (widget.state.detailPhase == LoadPhase.loading &&
          (_ownedTmdb == null || _ownedTmdb?.phase == TmdbLoadPhase.idle));

  String _videoKey(Vod vod) {
    final state = widget.state;
    final query = _videoQuery(vod);
    return jsonEncode([
      _pageSourceKey ?? state.activeSourceKey,
      _pageSite?.key,
      vod.vodId,
      query.key,
      query.imdbId,
      state.metaOverrides.of(vod.vodId)?.key,
      identityHashCode(state.detailLoadTrace),
      state.externalMetaEnabled,
      state.metaPipeline.ruleOf(MetaField.videos).toJson(),
      _ownedTmdb?.generation,
      if (state.metaPipeline.orderOf(MetaField.videos).contains(MetaSourceKind.mdblist)) ...[
        state.tmdbConfigRevision,
        _ownedTmdb?.identity?.key,
        _externalMeta?.imdbId,
        vod.extra['imdb_id'],
        vod.extra['tmdb_id'],
        vod.extra['media_type'],
      ],
    ]);
  }

  void _updateTmdbVideoFallback(Vod vod, {bool reset = false}) {
    final tmdb = _ownedTmdb;
    final rule = widget.state.metaPipeline.ruleOf(MetaField.videos);
    if (tmdb == null ||
        rule.mode != MetaFieldMode.priority ||
        rule.order.firstOrNull == MetaSourceKind.tmdb ||
        !rule.order.contains(MetaSourceKind.tmdb)) {
      return;
    }
    if (!reset && !tmdb.videoRequestsDeferred) return;
    final key = _videoKey(vod);
    final generation = _videosGeneration;
    final tmdbGeneration = tmdb.generation;
    scheduleMicrotask(() {
      if (!mounted ||
          generation != _videosGeneration ||
          key != _videoKey(_currentVod ?? widget.vod) ||
          tmdb != _ownedTmdb ||
          tmdbGeneration != tmdb.generation ||
          (!reset && !tmdb.videoRequestsDeferred)) {
        return;
      }
      unawaited(
        tmdb.loadVideos(
          generation: tmdbGeneration,
          resetPriority: reset,
          allowFallback: !reset,
        ),
      );
    });
  }

  void _ensureVideos(Vod vod) {
    final state = widget.state;
    if (!state.externalMetaEnabled) {
      _videosKey = null;
      _videosGeneration++;
      _externalVideos.clear();
      return;
    }
    final key = _videoKey(vod);
    final rule = state.metaPipeline.ruleOf(MetaField.videos);
    final priority = rule.mode == MetaFieldMode.priority;
    if (_videosKey != key) {
      _videosKey = key;
      _videosGeneration++;
      _externalVideos.clear();
      _updateTmdbVideoFallback(vod, reset: true);
    }
    // 优先模式只推进到第一个未完成的来源；聚合模式同时加载各来源。
    for (final kind in rule.order) {
      if (kind == MetaSourceKind.tmdb) {
        if (!priority) continue;
        if (_ownedTmdb?.videoRequestsDeferred == true) {
          _updateTmdbVideoFallback(vod);
          return;
        }
        if (_waitingForTmdbVideos || (_ownedTmdb?.videos.isNotEmpty ?? false)) {
          return;
        }
        continue;
      }
      if (!_externalVideos.containsKey(kind)) {
        _externalVideos[kind] = null;
        unawaited(_loadExternalVideos(kind, vod, key, _videosGeneration));
      }
      if (priority && (_externalVideos[kind]?.isNotEmpty ?? true)) return;
    }
  }

  Future<void> _loadExternalVideos(
    MetaSourceKind kind, Vod vod, String key, int generation,
  ) async {
    final state = widget.state;
    final query = _videoQuery(vod);
    final pinned = state.metaOverrides.of(vod.vodId);
    List<TmdbVideo> videos;
    try {
      videos = switch (kind) {
        MetaSourceKind.douban when query.title.isNotEmpty ||
            pinned?.kind == MetaSourceKind.douban =>
          await state.externalMetaService.doubanVideos(query, pinned: pinned),
        MetaSourceKind.mdblist => await state.externalMetaService.mdblistVideos(
          identity: pinned == null ? _ownedTmdb?.identity : null,
          source: pinned == null ? vod : null,
          imdbId: pinned == null ? query.imdbId : _externalMeta?.imdbId ?? '',
          isTv: pinned?.isTv ?? _externalMeta?.identity.isTv ?? query.isTv,
        ),
        _ => const [],
      };
    } catch (_) {
      videos = const [];
    }
    if (!mounted || generation != _videosGeneration ||
        key != _videoKey(_currentVod ?? widget.vod)) {
      return;
    }
    setState(() => _externalVideos[kind] = videos);
  }

  List<TmdbVideo> get _relatedVideos => selectRelatedVideos(
    widget.state.metaPipeline.ruleOf(MetaField.videos),
    douban: _externalVideos[MetaSourceKind.douban] ?? const [],
    mdblist: _externalVideos[MetaSourceKind.mdblist] ?? const [],
    tmdb: _ownedTmdb?.videos ?? const [],
  );

  /// 短评与 TMDB 匹配状态**无关**：TMDB 没有短评、豆瓣有，所以单独取。
  void _ensureComments(Vod vod) {
    final rule = widget.state.metaPipeline.ruleOf(MetaField.comments);
    if (!widget.state.externalMetaEnabled ||
        !rule.order.contains(MetaSourceKind.douban)) {
      _commentsGeneration++;
      _commentsKey = null;
      _commentsQuery = null;
      _externalComments = const ExternalCommentPage();
      _externalCommentsLoading = false;
      _externalReviews = const ExternalReviewPage();
      _externalReviewsLoading = false;
      _externalReviewsFailed = false;
      _reviewsRequested = false;
      _commentsTab = 0;
      _reviewsGeneration++;
      return;
    }
    final title = vod.vodName.trim();
    if (title.isEmpty) return;
    final query = _metaQueryOf(vod);
    final key = '${vod.vodId}|${_pageSite?.key}|${query.key}|${rule.toJson()}';
    if (_commentsKey == key) return;
    _commentsKey = key;
    _commentsQuery = query;
    _externalCommentsLoading = false;
    _externalComments = const ExternalCommentPage();
    // 换片/换源后影评必须跟着失效，否则会把上一部片的影评挂在新片下面。
    _externalReviews = const ExternalReviewPage();
    _externalReviewsLoading = false;
    _externalReviewsLoadingMore = false;
    _externalReviewsFailed = false;
    _reviewsRequested = false;
    _commentsTab = 0;
    _reviewsGeneration++;
    final generation = ++_commentsGeneration;
    unawaited(() async {
      final page = await widget.state.externalMetaService.commentsByTitle(
        query,
      );
      if (!mounted || generation != _commentsGeneration) return;
      setState(() => _externalComments = page);
    }());
  }

  void _ensureExternalMeta(Vod vod, TmdbState? tmdb) {
    if (!widget.state.externalMetaEnabled) {
      _recordMetaAudit('clear', 'external_disabled');
      _externalMetaGeneration++;
      _externalMeta = null;
      _externalFields = null;
      _externalMetaInputs = null;
      _externalMetaFallbackInputs = null;
      _externalMetaFingerprint = null;
      _externalMetaPolicy = null;
      _externalMetaPolicyFingerprint = null;
      _externalMetaPolicyFingerprintEpoch = -1;
      return;
    }
    final query = _metaQueryOf(vod, includeAliases: true);
    final state = widget.state;
    final pipeline = state.metaPipeline;
    final pinned = state.metaOverrides.of(vod.vodId);
    final identity = tmdb?.identity;
    final config = state.tmdbConfig;
    final policySettings = <Object?>[
      widget.sourceContext,
      _pageSourceKey ?? state.activeSourceKey,
      _pageSite?.key,
      _pageSite?.api,
      state.tmdbConfigId,
      config.enabled,
      config.isReady,
      config.apiBase,
      config.language,
      config.imageBase,
      config.backdropBase,
      config.enabledSites,
      config.disabledSites,
      config.allowedSites,
      config.excludeKeywordsConfigured,
      config.smartMatch,
      config.heuristicSeasonGuessing,
      state.tmdbConfigRevision,
      state.externalMetaService,
      tmdb,
      identity?.key,
      for (final field in MetaField.values) ...[
        pipeline.ruleOf(field).mode,
        pipeline.ruleOf(field).order,
      ],
      pinned?.key,
    ];
    final settings = <Object?>[
      state.externalMetaEnabled,
      tmdb?.phase,
      tmdb?.error,
      ...policySettings,
    ];
    final data = _dataOf(tmdb);
    final policyValues = <Object?>[
      vod.vodId,
      vod.vodName,
      vod.vodPic,
      vod.vodContent,
      vod.vodArea,
      vod.vodYear,
      vod.vodDirector,
      vod.vodActor,
      vod.vodPlayFrom,
      vod.vodPlayUrl,
      vod.vodTag,
      vod.extra['type_name'],
      vod.extra['original_title'],
      vod.extra['tmdb_id'],
      vod.extra['media_type'],
      query.key,
      policySettings,
      data,
      tmdb?.detail?['external_ids'],
    ];
    const policyNodeLimit = 16384;
    const policyTextLimit = 256 * 1024;
    final policyMatch = _externalMetaPolicy?.matchesIfSmall(
      policyValues,
      limit: policyNodeLimit,
      textLimit: policyTextLimit,
    );
    final policyIsSmall =
        policyMatch != null ||
        (_externalMetaPolicy == null &&
            smallDetailValue(policyValues, policyNodeLimit, policyTextLimit));
    final overflowPolicyActive =
        _externalMetaPolicy == null &&
        _externalMetaPolicyFingerprintEpoch == _notificationEpoch;
    final policyFingerprint = !policyIsSmall && !overflowPolicyActive
        ? DetailValueFingerprint.capture(policyValues)
        : null;
    final samePolicy = policyIsSmall
        ? policyMatch ?? false
        : overflowPolicyActive ||
              (policyFingerprint != null &&
                  (_externalMetaPolicyFingerprint?.matches(policyFingerprint) ??
                      false));
    if (!samePolicy) {
      final changed = detailWorkDiagnostics
          ? _externalMetaPolicy?.changedListIndices(policyValues)
          : null;
      _recordMetaAudit(
        'clear',
        'policy_changed',
        categories: changed?.join(',') ?? 'unavailable',
        modelChanged: !identical(_auditLastData, data),
      );
      _externalMetaGeneration++;
      _externalMeta = null;
      _externalFields = null;
      _externalMetaInputs = null;
      _externalMetaFallbackInputs = null;
      _externalMetaFingerprint = null;
    }
    if (detailWorkDiagnostics) _auditLastData = data;
    if (policyIsSmall) {
      if (!samePolicy) {
        _externalMetaPolicy = DetailValueSnapshot(policyValues);
      }
      _externalMetaPolicyFingerprint = null;
      _externalMetaPolicyFingerprintEpoch = -1;
    } else if (!overflowPolicyActive) {
      _externalMetaPolicy = null;
      _externalMetaPolicyFingerprint = policyFingerprint;
      _externalMetaPolicyFingerprintEpoch = _notificationEpoch;
    }
    final waitForMetadata = state.detailPhase == LoadPhase.loading ||
        tmdb?.phase == TmdbLoadPhase.loading ||
        (tmdb?.phase == TmdbLoadPhase.idle && config.isReady);
    if ((widget.recommendation == null && waitForMetadata) ||
        vod.vodName.trim().isEmpty) {
      return;
    }
    final inputs = <Object?>[
      detailVodValues(vod),
      query.key,
      settings,
      detailProjectionValues(tmdb?.detail),
      if (tmdb?.item case final TmdbItem item) detailItemValues(item),
      if (tmdb != null)
        for (final episode in tmdb.episodes) detailEpisodeValue(episode),
    ];
    const inputNodeLimit = 8192;
    const inputTextLimit = 256 * 1024;
    final smallInputs = smallDetailValue(
      inputs,
      inputNodeLimit,
      inputTextLimit,
    );
    if (smallInputs) {
      if (_externalMetaInputs?.matches(inputs) ?? false) return;
      _externalMetaInputs = DetailValueSnapshot(inputs);
      _externalMetaFallbackInputs = null;
      _externalMetaFingerprint = null;
    } else {
      // Recheck large values once per notification without withdrawing equal fields.
      final fallback = (
        _notificationEpoch,
        vod,
        query.key,
        tmdb,
        tmdb?.detail,
        state.externalMetaService,
        state.tmdbConfigRevision,
        config.imageBase,
        config.backdropBase,
        identity?.key,
        pipeline,
        pinned?.key,
      );
      if (_externalMetaFallbackInputs == fallback) return;
      _externalMetaFallbackInputs = fallback;
      final fingerprint = DetailValueFingerprint.capture(inputs);
      if (fingerprint != null &&
          (_externalMetaFingerprint?.matches(fingerprint) ?? false)) {
        return;
      }
      _externalMetaInputs = null;
      _externalMetaFingerprint = fingerprint;
    }
    // Remarks/auxiliary values re-resolve while same-work policy fields stay visible.
    _recordMetaAudit('resolve', 'inputs_changed');
    final generation = ++_externalMetaGeneration;
    unawaited(() async {
      final fields = await widget.state.externalMetaService.resolveFields(
        query,
        source: vod,
        pipeline: pipeline,
        tmdb: data,
        tmdbIdentity: identity == null
            ? null
            : MetaIdentity.of(
                MetaSourceKind.tmdb,
                identity.mediaType,
                identity.tmdbId,
              ),
        pinned: pinned,
      );
      final loaded = fields.primary;
      // 不要在 TMDB 已匹配时丢弃结果：聚合字段（剧照）还要用它。
      if (!mounted ||
          generation != _externalMetaGeneration ||
          !widget.state.externalMetaEnabled) {
        _recordMetaAudit(
          'drop',
          !mounted
              ? 'unmounted'
              : generation != _externalMetaGeneration
              ? 'generation_changed'
              : 'disabled',
        );
        return;
      }
      _recordMetaAudit(
        'apply',
        loaded == null ? 'no_primary' : 'current_result',
        incomingPhotos: loaded?.data.photoUrls.length ?? 0,
        incomingProviders: fields.providers.length,
      );
      setState(() {
        _externalMeta = loaded;
        _externalFields = fields;
      });
      if (loaded == null) return;
      // 豆瓣/Bangumi 侧有 IMDb 编号时，用它做**确定性**的 TMDB 自动绑定
      // （按标题搜不到、但 IMDb 编号唯一，这条路不会认错续作/翻拍）。
      unawaited(_autoBindTmdb(loaded, vod));
    }());
  }

  /// 站源分类名 → 电影/剧集提示；判不出返回 `null`（交给外部源自己判断）。
  ///
  /// 为什么不用 `isTv` 的默认值：判错会让 `MetaMatchRules` 把类型不符的候选
  /// 直接丢掉，宁可交 `null` 让外部站自己按类型检索。
  MetaQuery _metaQueryOf(
    Vod vod, {
    String imdbId = '',
    bool includeAliases = false,
  }) {
    final typeName = '${vod.extra['type_name'] ?? ''}'.trim();
    final playLines = widget.state.playLinesOf(vod);
    final evidence = extractSourceEpisodeEvidence(
      title: vod.vodName,
      remarks: vod.vodRemarks,
      playLines: playLines,
    );
    final recommendation = widget.recommendation;
    return MetaQuery(
      identityHint: widget.state.metaOverrides.of(vod.vodId) ??
          recommendation?.externalIdentity,
      title: vod.vodName.trim(),
      year: firstYear(vod.vodYear ?? ''),
      isTv: recommendation?.isTv ?? _tvHintOf(typeName.toLowerCase()),
      episodeCount: evidence.observedCount,
      aliases: includeAliases
          ? [
              if (vod.extra['original_title'] case final String original)
                original,
            ]
          : const [],
      imdbId: imdbId,
      sourceKind: detectSourceKind(
        typeName: typeName,
        title: vod.vodName,
        remarks: vod.vodRemarks,
      ),
      episodeEvidence: evidence.hasSignal ? evidence : null,
    );
  }

  static bool? _tvHintOf(String type) {
    if (type.isEmpty) return null;
    if (type.contains('电影') ||
        type.contains('電影') ||
        type.contains('剧场版') ||
        type.contains('劇場版')) {
      return false;
    }
    const tvHints = [
      '电视剧',
      '電視劇',
      '剧集',
      '劇集',
      '国产剧',
      '國產劇',
      '日剧',
      '日劇',
      '美剧',
      '美劇',
      '韩剧',
      '韓劇',
      '连续剧',
      '連續劇',
      '动漫',
      '動漫',
      '动画',
      '動畫',
      '番剧',
      '番劇',
      '综艺',
      '綜藝',
    ];
    if (tvHints.any(type.contains)) return true;
    return null;
  }

  void _refreshExternalMeta() {
    _recordMetaAudit('clear', 'explicit_refresh');
    _externalMetaGeneration++;
    _commentsGeneration++;
    _ratingsGeneration++;
    _videosGeneration++;
    _videosKey = null;
    _externalVideos.clear();
    _externalMeta = null;
    _externalFields = null;
    _externalMetaInputs = null;
    _externalMetaFallbackInputs = null;
    _externalMetaFingerprint = null;
    _externalMetaPolicy = null;
    _externalMetaPolicyFingerprint = null;
    _externalMetaPolicyFingerprintEpoch = -1;
    _commentsKey = null;
    _commentsQuery = null;
    _externalCommentsLoading = false;
    _ratingsKey = null;
    _externalComments = const ExternalCommentPage();
    _externalReviews = const ExternalReviewPage();
    _externalReviewsLoading = false;
    _externalReviewsLoadingMore = false;
    _externalReviewsFailed = false;
    _reviewsRequested = false;
    _commentsTab = 0;
    _reviewsGeneration++;
    _extraRatings = const {};
    widget.state.externalMetaService.clearCache();
  }

  /// 评分标签与页尾外链共用这一份查询（页面只发一轮请求）。
  DetailRatingsController? _ratingsController;
  String? _ratingsOptionsKey;

  DetailRatings _syncRatings(DetailRatingRequest request) {
    final controller = _ratingsController ??= DetailRatingsController(
      service: widget.state.detailRatingService,
      omdbApiKey: () => widget.state.tmdbConfig.omdbApiKey,
      mdblistApiKey: () => widget.state.tmdbConfig.mdblistApiKey,
    )..addListener(_onRatingsChanged);
    final ratingRule = widget.state.metaPipeline.ruleOf(MetaField.rating);
    final optionsKey = jsonEncode([
      widget.state.externalMetaEnabled,
      ratingRule.toJson(),
      widget.state.tmdbConfig.omdbApiKey,
      widget.state.tmdbConfig.mdblistApiKey,
    ]);
    if (controller.requestKey != request.cacheKey ||
        _ratingsOptionsKey != optionsKey) {
      _ratingsOptionsKey = optionsKey;
      // 换作品或评分设置时重查；滚动、主题切换不得重发请求。
      controller.begin(request);
      unawaited(controller.load());
    }
    return controller.ratings;
  }

  void _onRatingsChanged() {
    if (!mounted) return;
    // 可能发生在 build 期间（begin 会通知一次）：构建中直接 setState 会抛错，
    // 推到下一帧。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.entryTrace?.finish('disposed');
    _backdropReadiness.dispose();
    if (_accountAction != null) {
      super.dispose();
      return;
    }
    if (_folderPage != null) {
      super.dispose();
      return;
    }
    _cancelNavigationIntent();
    _stopNavigationDiscovery();
    _finishPageFrameTrace('disposed');
    // 评分查询随页面一起收走：控制器会取消还在等限速间隔的请求。
    _externalMetaGeneration++;
    _commentsGeneration++;
    _reviewsGeneration++;
    _ratingsGeneration++;
    _videosGeneration++;
    _ratingsController?.dispose();
    _ratingsController = null;
    widget.state.removeListener(_onStateChanged);
    widget.state.tmdb.removeListener(_onTmdbStateChanged);
    widget.state.progressRevision.removeListener(_onProgressWritten);
    // 详情错误通知的动作指向本页的 `_openSourceSwap`，页面销毁后那条通知必须一起
    // 收走：否则用户返回列表后点「换源」，回调会拿一个已失效的 context 去开浮层。
    // 放到首帧之后而不是就地调用，理由同上——构建期不能标脏 `ToastHost`。
    final toastId = _detailErrorToastId;
    _detailErrorToastId = null;
    if (toastId != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => dismissToast(toastId),
      );
    }
    super.dispose();
  }

  DetailValueSnapshot? _sourceOnlyNotificationInputs;
  List<VodPlayLine> _notificationLines = const [];
  bool _smallNotificationLines = false;

  List<Object?> _historyNotificationValue(PlaybackHistory row) => [
    row.id,
    row.sourceKey,
    row.siteKey,
    row.vodId,
    row.vodName,
    row.vodPic,
    row.flag,
    row.episodeName,
    row.episodeId,
    row.positionMs,
    row.durationMs,
    row.updatedAt,
    row.completed,
    row.vodYear,
    row.tmdbId,
    row.mediaType,
  ];

  List<Object?>? _sourceOnlyInputs(Vod vod) {
    final state = widget.state;
    final tmdb = state.tmdb;
    final trace = state.detailLoadTrace;
    // Anything beyond a small, settled source-only page keeps the original path.
    if (state.externalMetaEnabled ||
        state.detailPhase != LoadPhase.ready ||
        state.detailLinesLoading ||
        state.detailError != null ||
        (trace != null && !trace.framesFinished) ||
        tmdb.detail != null ||
        tmdb.hasMatch ||
        tmdb.phase == TmdbLoadPhase.loading ||
        tmdb.busy ||
        tmdb.episodes.isNotEmpty ||
        tmdb.episodesBySeason.isNotEmpty ||
        tmdb.availableSeasons.isNotEmpty ||
        tmdb.seasonEpisodeCounts.isNotEmpty ||
        tmdb.cast.isNotEmpty ||
        tmdb.creators.isNotEmpty ||
        tmdb.recommendations.isNotEmpty ||
        tmdb.videos.isNotEmpty ||
        tmdb.photos.isNotEmpty ||
        tmdb.sourcePayload != null ||
        widget.sourceContext != null ||
        _externalLines.isNotEmpty ||
        _holdingRecommendationDetail ||
        _playerRouteOpen ||
        _navSourceMode ||
        !_smallNotificationLines ||
        !smallDetailValue(vod.extra)) {
      return null;
    }
    final config = state.tmdbConfig;
    final pipeline = state.metaPipeline;
    final pinned = state.metaOverrides.of(vod.vodId);
    final inputs = <Object?>[
      detailVodValues(vod),
      state.detailRequestVodId,
      trace,
      state.selectedVod?.vodId,
      state.selectedVod?.vodName,
      _pageSite,
      state.config,
      state.siteService,
      state.activeSourceKey,
      state.tmdbConfigId,
      state.tmdbConfigRevision,
      state.tmdbSiteKeyForAi,
      tmdb,
      tmdb.phase,
      tmdb.error,
      tmdb.generation,
      tmdb.metadataGeneration,
      tmdb.matchResult,
      tmdb.vodId,
      _tmdbOwnsThisPage,
      tmdb.seasonEpoch,
      tmdb.selectedSeason,
      tmdb.sourceLine?.flagKey,
      config.enabled,
      config.isReady,
      config.apiBase,
      config.language,
      config.imageBase,
      config.backdropBase,
      config.enabledSites,
      config.disabledSites,
      config.allowedSites,
      config.excludeKeywordsConfigured,
      config.smartMatch,
      config.heuristicSeasonGuessing,
      for (final field in MetaField.values) ...[
        pipeline.ruleOf(field).mode,
        pipeline.ruleOf(field).order,
      ],
      pinned?.key,
      state.historyScope,
      state.historyAggregation,
      state.episodeViewMode,
      state.episodeShowScrapedName,
      state.episodeAggregateVersions,
    ];
    if (!smallDetailValue(inputs, 512)) return null;
    for (final line in _notificationLines) {
      if (state.manualEpisodeAnchorsFor(vod, line).isNotEmpty ||
          state.manualEpisodeDroppedFor(vod, line) != 0 ||
          state.aiMappingsFor(vod, line) != null) {
        return null;
      }
    }
    if (_crossSiteHistoryCandidates(vod).isNotEmpty) return null;
    final history = _history;
    final site = _pageSite;
    final following = site == null
        ? null
        : state.followingForVod(siteKey: site.key, vodId: vod.vodId);
    inputs.addAll([
      _measureEntryWork(
        DetailEntryWork.favoriteRead,
        () => state.isFavorite(kind: 'vod', targetId: vod.vodId),
      ),
      following?.seriesKey,
      following?.season,
      history == null ? null : _historyNotificationValue(history),
    ]);
    return inputs;
  }

  void _onTmdbStateChanged() {
    _sourceOnlyNotificationInputs = null;
    _onStateChanged();
    if (_navigationDiscoveryDelay != null && _navigationMetadataReady) {
      _startNavigationDiscovery();
    }
  }

  void _onStateChanged() {
    _notificationEpoch++;
    if (_navigationService != null && !_navigationOwnerCurrent) {
      _invalidateNavigationSources();
    }
    final trace = _pageLoadTrace;
    if (trace != null && !identical(trace, widget.state.detailLoadTrace)) {
      _finishPageFrameTrace('superseded');
    }
    // 历史写库、切换站点、TMDB 身份到达都会走到这里：跨站点候选与进度解析
    // 的缓存必须跟着失效，否则卡片角标会停在「上一次播放之前」。失效要放在
    // 早退之前——`_holdingRecommendationDetail` 期间同样会写库/切站点。
    _crossSiteCandidatesKey = '';
    _historyResolution = null;
    _historyResolutionKey = '';
    if (!mounted || _holdingRecommendationDetail) return;
    _syncDetailErrorToast();
    final result = widget.state.detailResult;
    final vod =
        result != null &&
            result.list.isNotEmpty &&
            widget.state.detailRequestVodId == widget.vod.vodId
        ? result.list.first
        : widget.vod;
    final inputs = _sourceOnlyInputs(vod);
    if (inputs != null &&
        (_sourceOnlyNotificationInputs?.matches(inputs) ?? false)) {
      return;
    }
    _sourceOnlyNotificationInputs = inputs == null
        ? null
        : DetailValueSnapshot.captureIfSmall(inputs);
    setState(() {});
  }

  /// 播放进度写库后的刷新。
  ///
  /// 只失效缓存并重建：历史数据在库里，重建时 [_history] 会重新查。播放器开着时
  /// 跳过重建（[_playerRouteOpen]），返回时由 [_play] 的 await 之后补一次。
  void _onProgressWritten() {
    final write = widget.state.lastProgressWrite;
    if (write != null) {
      final local =
          write.sourceKey == (_pageSourceKey ?? widget.state.activeSourceKey) &&
          write.siteKey == _pageSite?.key &&
          (write.vodId == widget.vod.vodId ||
              write.vodId == _currentVod?.vodId);
      final external =
          write.sourceKey == widget.state.activeSourceKey &&
          _externalRoutes.values.any(
            (route) =>
                route.siteKey == write.siteKey && route.vodId == write.vodId,
          );
      if (local || external) {
        _writtenHistory = widget.state.findHistory(
          sourceKey: write.sourceKey,
          siteKey: write.siteKey,
          vodId: write.vodId,
          flag: write.flag,
          episodeId: write.episodeId,
        );
      }
    }
    _crossSiteCandidatesKey = '';
    _historyResolution = null;
    _historyResolutionKey = '';
    if (!mounted || _playerRouteOpen) return;
    // 写库可能发生在**路由 dispose 期间**（播放器的 dispose 在 pop 动画收尾才跑），
    // 那一刻 widget 树是锁住的：直接 setState 会抛
    // 「setState() called when widget tree was locked」。延到本帧末尾再标脏。
    void rebuild() {
      if (!mounted) return;
      setState(() {});
    }

    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      rebuild();
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) => rebuild());
    }
  }

  /// 把 [AppState.detailError] 投影成一条带「换源」动作的右下角通知。
  ///
  /// 为什么在这里而不是 `app.dart`：这条错误的动作是 `_openSourceSwap`——本页的
  /// 私有方法，全局投影够不着它。此前把横幅换成全局通知时，那个按钮就此丢失，
  /// 而文案里还写着「换源」，等于一句空话。**谁拥有动作，谁就拥有这条通知。**
  ///
  /// 按 [identical] 比较上一次投影过的错误：同一个错误只会推一条；清掉之后再出现
  /// 一个新错误（新的 `AppError` 实例）会重新推。
  void _syncDetailErrorToast() {
    final error = widget.state.detailError;
    if (identical(error, _shownDetailError)) return;
    _shownDetailError = error;
    if (error == null) {
      // 状态被别处清掉（刷新详情、离开页面）：那条通知不该留在屏幕上。已经不在
      // 栈里的 id 是空操作，所以重复走这里也不会出错。
      final staleId = _detailErrorToastId;
      _detailErrorToastId = null;
      if (staleId != null) dismissToast(staleId);
      return;
    }
    _detailErrorToastId = showToast(
      error.userMessage,
      kind: ToastKind.error,
      detail: '错误码：${error.kind.name}${error.retryable ? " · 可重试" : ""}',
      action: AppToastAction(
        // 测试契约（5 个文件按这个 key 定位「换源」入口），随按钮一起搬进通知。
        key: const ValueKey('detail-swap-source'),
        label: '换源',
        icon: Icons.swap_horiz,
        onPressed: _openSourceSwap,
      ),
      onDismiss: _onDetailErrorToastDismissed,
    );
  }

  /// 详情错误通知被收走（计时器/×）时清状态。
  ///
  /// [mounted] 这层门是必需的：通知挂在**全局**宿主上，页面先于它消失时
  /// （见 [dispose] 里的收尾）状态层可能已经被销毁，此时再清就是
  /// 「A AppState was used after being disposed」。
  void _onDetailErrorToastDismissed() {
    if (!mounted) return;
    widget.state.clearDetailError();
  }

  void _closeDetail() {
    // 离开详情页时清掉全局详情状态（§8.3）：结果与所选影片是页面级临时状态，
    // 不清理会让下一次进入详情页先渲染上一部剧的线路（实测串剧）。
    // 外部线路同样在这里失效（不写盘、不跨页残留）：它属于「这一次换源」，
    // 而不是这部片的新身份。
    _externalLines.clear();
    _externalRoutes.clear();
    _externalStatus.clear();
    _holdingRecommendationDetail = false;
    final restore = _recommendationRestore;
    _recommendationRestore = null;
    if (restore != null && !restore.isCompleted) restore.complete();
    widget.state.clearDetail();
    Navigator.of(context).pop();
  }

  /// 打开手动匹配弹窗（`04` §5.1）。
  Future<void> _openMatchDialog() async {
    final state = widget.state;
    final vod = _currentVod;
    // 一个入口覆盖三家：TMDB 结论写 `TmdbMatchRecord`，外部来源写 override。
    final searched = await showGlassDialog<bool>(
      context: context,
      builder: (_) => MetaMatchDialog(
        state: state,
        vod: vod ?? widget.vod,
        tmdbSearch: state.tmdbConfig.isReady ? state.searchTmdb : null,
        // 只认本页自己的 TMDB 状态：别的页面/上一条记录的匹配不能当「当前」。
        currentTmdb: _ownedTmdb?.identity,
        onPickTmdb: (item) {
          unawaited(
            state.matchTmdbManual(item: item, sourceTitle: vod?.vodName),
          );
        },
      ),
    );
    if (searched != true || !mounted) return;
    _refreshExternalMeta();
    await _loadPageDetail();
  }

  Future<void> _openSeasonDialog() async {
    final state = widget.state;
    // 归属门：不属于本页影片的 TMDB 数据不能拿来手动绑定季度（会把上一部剧的
    // 季集数绑到本页线路上）。
    final tmdb = _ownedTmdb;
    final counts = tmdb?.seasonEpisodeCounts ?? const <int, int>{};
    final seasons = tmdbSeasonDisplayOrder(counts.keys);
    if (seasons.isEmpty) {
      showToast('TMDB 未返回季度信息，暂时无法手动绑定季度', kind: ToastKind.error);
      return;
    }
    final line = tmdb?.sourceLine;
    // 【必须用**无类型**路由 + `decodeSeasonChoice`，不能 `showDialog<TmdbSeasonChoice>`】
    //
    // 弹窗 pop 的是 `_SeasonChoice`（私有枚举）或 `int`（季号），两者都不是
    // `TmdbSeasonChoice`。若把路由声明成 `showDialog<TmdbSeasonChoice>`，
    // `Navigator.pop` 会因「结果类型与路由期望类型不符」抛异常，
    // 对话框结果恒为 `null`——用户点“第 2 季”看起来就是“点了没反应”
    // （Phase 4 起就存在的缺陷，2026-10-16 由 L3 `phase6_ai_season_flow_test`
    // 驱动真实弹窗时揪出）。
    //
    // `decodeSeasonChoice` 本来就是为这一步写的转换函数，此前**从未被接线**。
    final raw = await showGlassDialog<Object?>(
      context: context,
      builder: (_) => TmdbSeasonDialog(
        tmdbSeasons: seasons,
        seasonCounts: counts,
        sourceEpisodeCount: line?.episodeCount ?? 0,
        currentSeason: tmdb != null && tmdb.selectedSeason >= 0
            ? tmdb.selectedSeason
            : null,
        canAutoSlice: tmdb?.canAutoSlice ?? false,
        aiReady: state.aiReady,
      ),
    );
    if (raw == null || !mounted) return;
    final choice = decodeSeasonChoice(raw);
    if (choice == null || !mounted) return;

    // **分流必须在 bindTmdbSeason 之前**（`docs/phase6/design/04` §7.1.1）：
    // `bindingModeOf` 对 AI 两项返回 null，与 `TmdbSeasonAuto` 同值，而 null 的
    // 含义是「清除手动绑定」。直接喂给 bindTmdbSeason 会让用户点「AI 识别」
    // 或「去配置 AI」时把已有绑定静默清掉。
    if (choice is TmdbSeasonAiSettings) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => AiSettingsPage(state: state)),
      );
      return;
    }
    if (choice is TmdbSeasonAi) {
      await _runAiSeasonAnalysis();
      return;
    }

    await state.bindTmdbSeason(choice);
    if (!mounted) return;
    await _reloadTmdbForActiveLine();
  }

  /// 跑一次 AI 集季分析并走预览确认（`docs/phase6/design/04` §7.2–§7.5）。
  Future<void> _runAiSeasonAnalysis() async {
    final state = widget.state;
    // 归属门：不属于本页影片的季集数不能参与 AI 切分（会按上一部剧的季集数切本页）。
    final tmdb = _ownedTmdb;
    final vod = _currentVod;
    final tmdbLine = tmdb?.sourceLine;
    if (vod == null || tmdbLine == null || tmdbLine.episodeCount == 0) {
      showToast('当前线路没有可分析的剧集', kind: ToastKind.error);
      return;
    }

    // 用 tmdb 线路自己的集名重建集列表，而**不是**取 UI 的 `_activeLine`：
    // 这样 `episodes.length` 与快照里的 `episodeCount` 必然同源（§7.5 的
    // 前后比对才有意义），也不会因 UI 线路选中态与 tmdb 态短暂不一致而错位。
    final episodes = [
      for (var i = 0; i < tmdbLine.episodeNames.length; i++)
        VodEpisode(
          name: tmdbLine.episodeNames[i],
          url: i < tmdbLine.episodeUrls.length ? tmdbLine.episodeUrls[i] : '',
        ),
    ];

    // 快照（`04` §7.5）：分析可能耗时几十秒，期间用户可能切了线路或换了站点，
    // 应用前必须比对，否则会把结果写到新线路上。
    final snapshotFlagKey = tmdbLine.flagKey;
    final snapshotCount = tmdbLine.episodeCount;
    final snapshotCounts = Map<int, int>.from(tmdb!.seasonEpisodeCounts);
    final orderedSnapshot = seasonBindingsSnapshot(episodes, snapshotCounts);
    final identitySnapshot =
        '${state.tmdbConfigId}|${state.tmdbSiteKeyForAi}|${tmdb.identity?.key}';

    final service = state.createAiSeasonService();
    var canceled = false;
    // 提前拿住 navigator：要等 `await` 之后才能关进度框，届时 `context` 可能已失效
    // （也因此不能用 `Navigator.of(context, ...)` 去做那件事）。
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(
      showGlassDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => GlassAlertDialog(
          key: const ValueKey('ai-season-progress'),
          title: const Text('AI 正在分析剧集结构…'),
          content: const Text('分析期间不会改动任何绑定。'),
          actions: [
            TextButton(
              key: const ValueKey('ai-season-cancel'),
              onPressed: () {
                canceled = true;
                service.cancel();
                Navigator.of(dialogContext).pop();
              },
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );

    final result = await service.analyze(
      title: vod.vodName,
      flagName: tmdbLine.sourceFlag,
      episodes: episodes,
      seasonCounts: snapshotCounts,
    );
    service.dispose();

    // 只在取消路径下**跳过**关闭进度框。
    //
    // 【两处都不能照抄计划的写法】
    //
    // 1. 顺序：计划写的是「先 `maybePop()` 再判 `canceled`」。用户点取消时进度框
    //    已由取消按钮自己 pop 掉了，此时 `maybePop()` 弹掉的是**详情页本身**
    //    （用户点「取消」却被退出详情页）。
    //
    // 2. `pop()` 而不是 `maybePop()`：`maybePop()` 会调 `Route.willPop()`，
    //    而 `ModalRoute.willPop()` 断言本路由的 `_ModalScopeState` 已构建
    //    （`routes.dart`: `'scope != null'`）。假服务端回得快时，`await` 在
    //    进度框的**第一帧之前**就返回了，`maybePop()` 当场断言失败
    //    （实测 `phase6_ai_season_flow_test`）。`pop()` 不经过 `willPop()`，
    //    因此不依赖“已经渲染过”。
    //
    // 安全性：进度框 `barrierDismissible: false`，唯一的退出路径就是取消按钮
    // （会置 `canceled`），所以 `!canceled` 时栈顶必然仍是进度框。
    if (!canceled && mounted) navigator.pop();
    if (canceled || !mounted) return;

    if (!result.success) {
      // 「已取消」是用户自己的选择，不是故障：按 info 推，否则错误通知永不自动
      // 关闭，用户取消一次分析就会留下一条要手动收走的提示。
      showToast(
        _aiFailureText(result.reason),
        kind: result.reason == AiSeasonFailure.canceled
            ? ToastKind.info
            : ToastKind.error,
      );
      return;
    }

    await _showAiPreview(
      result: result,
      snapshotFlagKey: snapshotFlagKey,
      snapshotCount: snapshotCount,
      snapshotEpisodes: episodes,
      snapshotCounts: snapshotCounts,
      orderedSnapshot: orderedSnapshot,
      identitySnapshot: identitySnapshot,
    );
  }

  /// AI 结果预览确认（§7.3）与应用（§7.4）。**必经确认才落盘。**
  Future<void> _showAiPreview({
    required AiSeasonAnalysis result,
    required String snapshotFlagKey,
    required int snapshotCount,
    required List<VodEpisode> snapshotEpisodes,
    required Map<int, int> snapshotCounts,
    required String orderedSnapshot,
    required String identitySnapshot,
  }) async {
    final proposed = buildSeasonBindings(
      analysis: result,
      episodes: snapshotEpisodes,
      seasonCounts: snapshotCounts,
    );
    final canApply =
        proposed.status == AiSeasonApplyStatus.applied ||
        proposed.status == AiSeasonApplyStatus.partial;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => RepaintBoundary(
        key: const ValueKey('ai-season-preview-boundary'),
        child: GlassAlertDialog(
          key: const ValueKey('ai-season-preview'),
          constraints: const BoxConstraints(maxWidth: 648),
          title: const Text('AI剧集 / 季度分析建议'),
          content: SizedBox(
            width: 600,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${_aiModeLabel(result.mode)} · ${(result.confidence * 100).round()}% · ${proposed.status.name}',
                  ),
                  Text(result.summary),
                  for (final warning in result.warnings) Text(warning),
                  if (result.mode == AiSeasonMode.keepOriginal)
                    const Text('清除本线路AI映射，恢复原始集列表'),
                  for (final binding in proposed.bindings)
                    Text(
                      '源${binding.sourceIndex + 1} ${snapshotEpisodes[binding.sourceIndex].name} → S${binding.seasonNumber}E${binding.episodeNumber}',
                    ),
                  if (proposed.skippedSourceIndexes.isNotEmpty)
                    Text(
                      '未映射，保留可播放：${proposed.skippedSourceIndexes.map((i) => snapshotEpisodes[i].name).join('、')}',
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('ai-season-apply'),
              onPressed: canApply ? () => Navigator.pop(context, true) : null,
              child: const Text('确认落库并应用'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    if (identitySnapshot !=
        '${widget.state.tmdbConfigId}|${widget.state.tmdbSiteKeyForAi}|${_ownedTmdb?.identity?.key}') {
      showToast('TMDB身份或来源已变化，请重新分析', kind: ToastKind.error);
      return;
    }
    final current = _ownedTmdb?.sourceLine;
    final vod = _currentVod;
    if (vod == null ||
        current == null ||
        current.flagKey != snapshotFlagKey ||
        current.episodeCount != snapshotCount) {
      showToast('线路已变化，建议作废，请重新分析', kind: ToastKind.error);
      return;
    }
    final applied = await widget.state.confirmAiSeasonMapping(
      analysis: result,
      vod: vod,
      flagKey: snapshotFlagKey,
      episodes: snapshotEpisodes,
      seasonCounts: snapshotCounts,
      snapshot: orderedSnapshot,
    );
    if (!mounted) return;
    if (applied == null ||
        applied.status == AiSeasonApplyStatus.rejected ||
        applied.status == AiSeasonApplyStatus.staleSnapshot) {
      showToast(
        '映射未应用：${applied?.status.name ?? '上下文已变化'}',
        kind: ToastKind.error,
      );
      return;
    }
    if (result.mode == AiSeasonMode.keepOriginal) {
      await widget.state.bindTmdbSeason(const TmdbSeasonKeepOriginal());
    }
    if (result.mode == AiSeasonMode.singleSeason) {
      await widget.state.bindTmdbSeason(TmdbSeasonNumber(result.seasonNumber));
    }
    if (!mounted) return;
    await widget.state.refreshAiSeasonMappings(
      vod,
      siteKey: widget.state.tmdbSiteKeyForAi,
    );
    if (mounted) setState(() => _aiSelectedSeason = -1);
    showToast(
      '映射已落库：${applied.mappedCount}集，保留${applied.skippedSourceIndexes.length}集原行为',
      kind: ToastKind.success,
    );
  }

  static String _aiModeLabel(AiSeasonMode? mode) => switch (mode) {
    AiSeasonMode.singleSeason => '单季',
    AiSeasonMode.flatByCounts => '按集数切片',
    AiSeasonMode.keepOriginal => '保持原始集列表',
    AiSeasonMode.explicitMapping => '逐集映射',
    null => '未知',
  };

  static String _aiFailureText(AiSeasonFailure reason) => switch (reason) {
    AiSeasonFailure.configIncomplete => 'AI 服务未配置完成',
    AiSeasonFailure.noEpisodes => '没有可分析的剧集',
    AiSeasonFailure.http => 'AI 接口返回错误',
    AiSeasonFailure.network => 'AI 网络错误',
    AiSeasonFailure.timeout => 'AI 请求超时',
    AiSeasonFailure.canceled => '已取消',
    AiSeasonFailure.invalidJson => 'AI 返回的不是合法 JSON',
    AiSeasonFailure.invalidMode => 'AI 返回的模式无法识别',
    AiSeasonFailure.invalidSeason => 'AI 给出的季度与 TMDB 不符',
    AiSeasonFailure.unsafeFlatMapping => 'AI 给出的集号映射不完整，已拒绝',
    AiSeasonFailure.invalidMapping => 'AI 的逐集映射不合法，已拒绝',
    AiSeasonFailure.none => 'AI 分析失败',
  };

  /// 本页要用的历史记录。
  ///
  /// 初次尊重入口选中的记录；本片产生新进度后改为查库。
  PlaybackHistory? get _history =>
      _measureEntryWork(DetailEntryWork.historyRead, _readHistory);

  PlaybackHistory? _readHistory() {
    final written = _writtenHistory;
    if (written != null) return written;
    final seed = _entryResumeSeed;
    if (seed != null) {
      // 跨源续播：线路/集/进度全部来自原记录。`episodeName` 也要带上——
      // 原记录的 `episodeId` 可能是安卓哈希，只有集名还能对上目标站点。
      return PlaybackHistory(
        id: 0,
        siteKey: _pageSite?.key ?? '',
        vodId: widget.vod.vodId,
        vodName: widget.vod.vodName,
        vodPic: widget.vod.vodPic,
        flag: seed.flag,
        episodeName: seed.episodeName,
        episodeId: seed.episodeId,
        positionMs: seed.positionMs,
        durationMs: seed.durationMs,
        updatedAt: 0,
        completed: seed.completed,
      );
    }
    if (_usingEntryHistory) {
      return PlaybackHistory(
        id: 0,
        siteKey: _pageSite?.key ?? '',
        vodId: widget.vod.vodId,
        vodName: widget.vod.vodName,
        vodPic: widget.vod.vodPic,
        flag: widget.historyFlag,
        episodeName: '',
        episodeId: widget.historyEpisodeId,
        positionMs: 0,
        durationMs: 0,
        updatedAt: 0,
      );
    }
    return widget.state.findHistory(
      siteKey: _pageSite?.key ?? '',
      vodId: widget.vod.vodId,
      // 原来源记录必须查它自己那条源的行。
      sourceKey: _pageSourceKey,
    );
  }

  /// 本站记录（或构造参数里那条记录）的续播目标（线路 + 集下标）。
  ///
  /// 在详情到达后才解析：`_activeLine` 依赖 `lines`，而 `lines` 在详情请求
  /// 返回前可能是列表页传入的残缺数据，在残缺数据上解析会得出错误线路。
  ///
  /// 传三个标量而不是 `PlaybackHistory`：`resolveHistoryTarget` 在纯逻辑层
  /// （`core/`），不得依赖 `services/storage.dart`。
  ///
  /// 这是**改造前就有的那条路径**：跨爬虫源的候选只在 [_resolveDetailHistory] 里参与
  /// 「谁更新」的比较，本站记录的解析规则一字未改。
  HistoryResumeTarget _ownResumeTarget(List<VodPlayLine> lines) {
    if (widget.state.detailLinesLoading) {
      return HistoryResumeTarget.firstEpisodeOf(lines);
    }
    final history = _history;
    if (history != null &&
        history.episodeId.isNotEmpty &&
        history.episodeName.isNotEmpty) {
      for (final line in lines) {
        if (line.playbackFlag != history.flag && line.flag != history.flag) {
          continue;
        }
        final hits = [
          for (var i = 0; i < line.episodes.length; i++)
            if (line.episodes[i].url == history.episodeId &&
                line.episodes[i].name == history.episodeName)
              i,
        ];
        if (hits.length == 1) {
          return HistoryResumeTarget(
            flag: line.flag,
            episodeIndex: hits.single,
            episodeName: line.episodes[hits.single].name,
            matched: true,
          );
        }
      }
    }
    return resolveHistoryTarget(
      historyFlag: history?.flag ?? '',
      historyEpisodeId: history?.episodeId ?? '',
      historyEpisodeName: history?.episodeName ?? '',
      lines: lines,
    );
  }

  /// 同源其它站点的历史候选（同一个配置、别的爬虫源）。
  ///
  /// 三条闸门，任一不满足都返回空：
  /// - **显式记录优先**：`resumeSeed` / 历史页点进来的那条记录已经指定了
  ///   「用哪条」，再掺入别的源会把用户点的记录顶掉（`design/02` §7.1）；
  /// - **只在同一份配置里找**：跨配置的记录归历史页的「用原来源打开」；
  /// - **身份/同名匹配跟随聚合偏好**：由
  ///   `AppState.findHistoryCandidatesAcrossSites` 统一处理，本页不重复判定。
  List<PlaybackHistory> _crossSiteHistoryCandidates(Vod vod) {
    if (_usingEntryHistory) return const [];
    final siteKey = _pageSite?.key ?? '';
    if (siteKey.isEmpty) return const [];
    final tmdb = _ownedTmdb;
    final identity = tmdb != null && tmdb.hasMatch ? tmdb.identity : null;
    final key = [
      vod.vodId,
      siteKey,
      widget.state.activeSourceKey,
      identity?.key ?? '',
      widget.state.historyAggregation,
    ].join('|');
    if (key == _crossSiteCandidatesKey) return _crossSiteCandidates;
    _crossSiteCandidatesKey = key;
    _crossSiteCandidates = widget.state.findHistoryCandidatesAcrossSites(
      siteKey: siteKey,
      vodId: vod.vodId,
      vodName: vod.vodName,
      tmdbId: identity?.tmdbId ?? 0,
      mediaType: identity?.mediaType.wireName ?? '',
      sourceKey: _pageSourceKey,
    );
    return _crossSiteCandidates;
  }

  HistoryCandidate _candidateOf(PlaybackHistory row) => HistoryCandidate(
    siteKey: row.siteKey,
    episodeName: row.episodeName,
    episodeId: row.episodeId,
    positionMs: row.positionMs,
    durationMs: row.durationMs,
    updatedAt: row.updatedAt,
    completed: row.completed,
  );

  /// 站点展示名：解析不到时退回「其他源」，绝不把站点 key 直接摆在界面上。
  String _siteLabelOf(String siteKey) {
    final name = widget.state.siteByKey(siteKey)?.name.trim() ?? '';
    return name.isEmpty ? '其他源' : name;
  }

  /// 本页的进度解析：默认目标 + 可续播选项 + 别的源的卡片标记。
  ///
  /// 为什么把三件事放在一起算：它们必须看**同一份**候选与同一个映射结果，
  /// 分开算就会出现「卡片标了别的源、按钮却续本站」这类不一致。
  /// 结果按「作品 + 当前线路 + 候选集合 + 本站记录」缓存；`_onStateChanged`
  /// 会清空缓存，播放写库后立刻重算。
  _DetailHistoryResolution _resolveDetailHistory(
    Vod vod,
    List<VodPlayLine> lines,
  ) {
    // An unfinished folder cannot prove a unique history match across all lines.
    if (widget.state.detailLinesLoading) {
      return _DetailHistoryResolution(
        target: HistoryResumeTarget.firstEpisodeOf(
          lines.isEmpty ? lines : [_activeLine(lines)],
        ),
        options: const [],
        mapped: const [],
        foreignPrimary: null,
        foreignSeed: null,
      );
    }
    // 先取候选再算键：候选查询自己带缓存键，键必须取到它的最新值，否则每次
    // 候选变化都会先用旧键算一轮、下一轮再重算。
    final candidates = _crossSiteHistoryCandidates(vod);
    final key = [
      vod.vodId,
      vod.vodName,
      _pageSite?.key ?? '',
      _selectedLineFlag,
      lines.length,
      _crossSiteCandidatesKey,
      '${_history?.updatedAt}',
      '${_history?.episodeId}',
    ].join('|');
    final cached = _historyResolution;
    if (cached != null && key == _historyResolutionKey) return cached;

    final ownTarget = _ownResumeTarget(lines);
    final active = lines.isEmpty ? null : _activeLine(lines);
    final progress = active == null || candidates.isEmpty
        ? const CrossSiteProgress(mapped: [], resumable: [])
        : buildCrossSiteProgress(
            candidates: candidates.map(_candidateOf),
            line: active,
          );
    final own = _history;
    final ownUpdatedAt = own?.updatedAt ?? 0;
    final ownResumable =
        own != null &&
        ownTarget.matched &&
        hasResumePositionMs(
          positionMs: own.positionMs,
          durationMs: own.durationMs,
          completed: own.completed,
        );
    final primaryForeign = progress.primary;
    final foreignResumable =
        primaryForeign != null && primaryForeign.candidate.hasResumePosition;
    // 默认目标（用户 2026-11-29 选型：取最近可续播的那条）：
    // 1. 本站没命中 → 用别的源；
    // 2. 本站不可续播（已看完/位置过短）而别的源可续播 → 用别的源，否则用户
    //    完全看不到那条唯一能续的记录（按钮会回落成「播放第一集」）；
    // 3. 两边可续播性相同 → 谁更新用谁，并列时本站优先（既有行为）；
    // 4. 两边都不可续播 → 谁更新标谁（保持「上次看到这里」的语义）。
    final bool useForeign;
    if ((_writtenHistory != null && ownTarget.matched) ||
        primaryForeign == null) {
      useForeign = false;
    } else if (!ownTarget.matched) {
      useForeign = true;
    } else if (foreignResumable != ownResumable) {
      useForeign = foreignResumable;
    } else {
      useForeign = primaryForeign.candidate.updatedAt > ownUpdatedAt;
    }
    final foreign = useForeign ? primaryForeign : null;
    final target = foreign != null
        ? HistoryResumeTarget(
            flag: active!.flag,
            episodeIndex: foreign.episodeIndex,
            episodeName: foreign.episodeName,
            matched: true,
          )
        : ownTarget;
    final foreignSeed = foreign == null
        ? null
        : reboundResumeSeed(mapped: foreign, line: active!);

    // 可续播选项：本站记录（有位置才列）+ 别的源里能续播的（按来源优先级）。
    // 顺序同时是弹框的展示顺序与默认选中项：**默认目标排第一**，弹框第一行
    // 与首屏按钮会走的那条永远一致。
    final options = <HistoryProgressChoice>[
      if (own != null && ownResumable)
        HistoryProgressChoice(
          sourceLabel: '本站',
          isOwnSite: true,
          lineFlag: ownTarget.flag,
          episodeIndex: ownTarget.episodeIndex,
          episodeName: ownTarget.episodeName,
          positionMs: own.positionMs,
          durationMs: own.durationMs,
          updatedAt: own.updatedAt,
        ),
      if (active != null)
        for (final mapped in progress.resumable)
          HistoryProgressChoice(
            sourceLabel: _siteLabelOf(mapped.candidate.siteKey),
            isOwnSite: false,
            lineFlag: active.flag,
            episodeIndex: mapped.episodeIndex,
            episodeName: mapped.episodeName,
            positionMs: mapped.candidate.positionMs,
            durationMs: mapped.candidate.durationMs,
            updatedAt: mapped.candidate.updatedAt,
            seed: reboundResumeSeed(mapped: mapped, line: active),
          ),
    ];
    final defaultIndex = foreign == null
        ? 0
        : options.indexWhere(
            (option) =>
                !option.isOwnSite &&
                option.episodeIndex == foreign.episodeIndex &&
                option.updatedAt == foreign.candidate.updatedAt,
          );
    if (defaultIndex > 0) {
      options.insert(0, options.removeAt(defaultIndex));
    }

    final resolution = _DetailHistoryResolution(
      target: target,
      options: options,
      mapped: progress.mapped,
      foreignPrimary: foreign,
      foreignSeed: foreignSeed,
    );
    _historyResolutionKey = key;
    _historyResolution = resolution;
    return resolution;
  }

  /// 某一张卡片上的「别的源」可续播选项（点集直接续播用）。
  ///
  /// 本站记录不在这里参与：点某一集时既有 [_resumeStartFor] 的精确查询已经能
  /// 命中本站那一集的记录，重复加一条只会让选择框出现两个一样的选项。
  List<HistoryProgressChoice> _progressOptionsForEpisode(
    Vod vod,
    VodPlayLine line,
    int episodeIndex,
  ) {
    if (widget.state.detailLinesLoading) return const [];
    final candidates = _crossSiteHistoryCandidates(vod);
    if (candidates.isEmpty) return const [];
    final progress = buildCrossSiteProgress(
      candidates: candidates.map(_candidateOf),
      line: line,
    );
    return [
      for (final mapped in progress.resumable)
        if (mapped.episodeIndex == episodeIndex)
          HistoryProgressChoice(
            sourceLabel: _siteLabelOf(mapped.candidate.siteKey),
            isOwnSite: false,
            lineFlag: line.flag,
            episodeIndex: mapped.episodeIndex,
            episodeName: mapped.episodeName,
            positionMs: mapped.candidate.positionMs,
            durationMs: mapped.candidate.durationMs,
            updatedAt: mapped.candidate.updatedAt,
            seed: reboundResumeSeed(mapped: mapped, line: line),
          ),
    ];
  }

  /// 按页面内 flag 找线路（找不到返回 null；调用方决定回落）。
  VodPlayLine? _lineOfFlag(List<VodPlayLine> lines, String flag) =>
      lines.where((line) => line.flag == flag).firstOrNull;

  /// 首屏「继续播放」：有冲突时先让用户选记录，选定后再起播。
  ///
  /// 只有一条（或没有）可续播记录时走改造前的路径——按钮上的「继续播放 ·
  /// 第N集」点下去就是播那一集，不该因为「同时存在过别的历史」多一次点击。
  Future<void> _playFromHero(Vod vod, List<VodPlayLine> lines) async {
    final explicitPlayId = _resolvedExplicitPlayId;
    if (explicitPlayId != null && _explicitEpisodePending) {
      final target = _explicitEpisode;
      if (target == null) {
        showToast(
          _explicitEpisodeError ?? '指定的剧集不存在：$explicitPlayId',
          kind: ToastKind.error,
        );
        return;
      }
      await _play(
        vod,
        target.line,
        target.episodeIndex,
        versionConfirmed: true,
        historyChoiceMade: true,
        resetProgress: !_explicitHistoryMatches,
      );
      return;
    }
    final navigation = widget.navigationTarget;
    final site = _pageSite;
    if (navigation != null &&
        site != null &&
        MatchConfidence.canAutoPlay(
          navigationTitleConfidence(navigation, vod),
        )) {
      final match = matchNavigationPlayback(
        target: navigation,
        site: site,
        vod: vod,
        lines: lines,
      );
      if (match != null) {
        await _play(
          vod,
          match.line,
          match.episodeIndex,
          historyChoiceMade: true,
        );
      } else {
        showToast('无法可靠定位原目标集，请选择正确的季度与剧集', kind: ToastKind.error);
      }
      return;
    }
    final resolution = _resolveDetailHistory(widget.vod, lines);
    final options = resolution.options;
    if (options.length >= 2) {
      final picked = await showHistoryProgressPicker(context, choices: options);
      if (!mounted || picked == null) return;
      // 线路必须跟着**选项自己的** flag 走：`episodeIndex` 是按那条线路算的
      // 原始下标，拿当前线路去播会把「本站 · 第 5 集」播成当前线路第 5 集
      // ——线路和集同时错。别的源选项恒映射到当前线路，所以两者一致；
      // 本站选项可能落在另一条线路上，必须按 flag 找回它。
      final line = _lineOfFlag(lines, picked.lineFlag) ?? _activeLine(lines);
      await _play(
        vod,
        line,
        picked.episodeIndex,
        versionConfirmed: _hasExactVersionHistory(line, picked.episodeIndex),
        resumeSeedOverride: picked.seed,
        // 用户已经选过记录：版本聚合那条路不许再用「按集再问一次」把它覆盖/重问。
        historyChoiceMade: true,
      );
      return;
    }
    // 单条/无冲突：线路必须跟着目标自己的 flag 走，否则「本站记录在线路二第 1 集」
    // 会被按当前线路的下标播成第 2 集（与选择框分支同一个坑，改造前就有）。
    final targetLine =
        _lineOfFlag(lines, resolution.target.flag) ?? _activeLine(lines);
    await _play(
      vod,
      targetLine,
      resolution.target.episodeIndex,
      versionConfirmed: _hasExactVersionHistory(
        targetLine,
        resolution.target.episodeIndex,
      ),
      resumeSeedOverride: resolution.foreignSeed,
      historyChoiceMade: true,
    );
  }

  bool _hasExactVersionHistory(VodPlayLine line, int index) {
    final history = _history;
    return index >= 0 &&
        index < line.episodes.length &&
        history?.flag == line.playbackFlag &&
        history?.episodeId == line.episodes[index].url;
  }

  /// 首屏按钮文案（`docs/phase6/design/02` §3.1）。
  ///
  /// 只有「线路与集都对上」且还有续播位置才叫「继续播放」——两个条件都交给
  /// 已有实现判断：`matched` 由 [resolveHistoryTarget] 给出，续播位置由
  /// [AppState.resumePositionFor] 给出（它已把 `completed` 与「位置过短」
  /// 一起处理）。这里不重复实现其中任何一条，否则两处判定会漂移。
  ///
  /// `matched == false` 时**不**提前返回：`historyPlayLabel` 内部已经判过
  /// `matched` 并回落到 `fallback`，在这里再判一次就是重复判定——也正是
  /// §3.1 要避免的那种漂移。
  ({String label, String tooltip}) _heroPlayCopy(
    List<VodPlayLine> lines,
    Vod vod,
    _DetailEpisodeProjection? projection,
  ) {
    if (widget.state.detailLinesLoading) {
      const label = '播放已加载剧集';
      return (label: label, tooltip: label);
    }
    final explicit = _explicitEpisodePending ? _explicitEpisode : null;
    if (explicit != null) {
      final label = '播放 · ${explicit.episode.name}';
      return (label: label, tooltip: label);
    }
    final resolution = _resolveDetailHistory(widget.vod, lines);
    // 两条以上可续播记录：按钮不再暗示「就续那一集」——点下去先让用户选
    // （用户 2026-11-29 选型）。数字进文案，用户点之前就知道会看到选择框。
    if (_writtenHistory == null && resolution.options.length >= 2) {
      final label = '继续播放（${resolution.options.length} 条记录）';
      return (label: label, tooltip: label);
    }
    final target = resolution.target;
    final resume = _resumePositionOf(
      vod,
      lines,
      target,
      seedOverride: resolution.foreignSeed,
    );
    // 推送的集名常带 "[2.44G] S01E01" 这类原始标签：按钮上展示清洗后的「第N集」。
    final cleaned = _pageSite?.key == pushSiteKey
        ? HistoryResumeTarget(
            flag: target.flag,
            episodeIndex: target.episodeIndex,
            episodeName: pushEpisodeLabel(target.episodeName),
            matched: target.matched,
          )
        : target;
    final sourceLine = _lineOfFlag(lines, target.flag);
    final sourceEpisode =
        sourceLine != null &&
            target.episodeIndex >= 0 &&
            target.episodeIndex < sourceLine.episodes.length
        ? sourceLine.episodes[target.episodeIndex]
        : null;
    final kind = _heroPlayKind(vod, target);
    final card = _heroEpisodeCard(vod, lines, target, projection);
    final part = sourceEpisode == null
        ? ''
        : EpisodeAggregation.contentPart(sourceEpisode.name);
    String format(bool includeTitle) => detailPlayLabel(
      target: cleaned,
      resumePosition: resume,
      kind: kind,
      card: card,
      contentPart: part,
      includeTitle: includeTitle,
    );
    return (label: format(false), tooltip: format(true));
  }

  DetailPlayKind _heroPlayKind(Vod vod, HistoryResumeTarget target) {
    final tmdb = _ownedTmdb;
    final mediaType = tmdb?.identity?.mediaType;
    if (mediaType == TmdbMediaType.movie) return DetailPlayKind.movie;
    final declaredType =
        (asNonEmptyString(vod.extra['media_type']) ??
                asNonEmptyString(asMap(vod.extra['tmdb'])['media_type']) ??
                '')
            .trim()
            .toLowerCase();
    final sourceTypes = [vod.extra['type_name'], vod.extra['vod_class']]
        .whereType<String>()
        .expand((value) => value.split(RegExp(r'[/,，、|]')))
        .map((value) => value.trim())
        .toList();
    if (mediaType == null &&
        (declaredType == 'movie' ||
            sourceTypes.any((value) => value.endsWith('电影')))) {
      return DetailPlayKind.movie;
    }
    final genres = _dataOf(tmdb)?.genres ?? const <String>[];
    final variety = genres.isNotEmpty
        ? EpisodeManualMatch.isVariety(genres)
        : sourceTypes.any((value) => value.endsWith('综艺')) ||
              EpisodeManualMatch.isVariety(sourceTypes);
    if (variety) return DetailPlayKind.variety;
    final seriesType = RegExp(
      r'^(?:电视剧|连续剧|剧集|(?:国产|大陆|港台|香港|台湾|日本|韩国|欧美|日韩|泰国|海外|日|韩|港|台|泰|短)剧)$',
    );
    if (mediaType == TmdbMediaType.tv ||
        declaredType == 'tv' ||
        sourceTypes.any(seriesType.hasMatch) ||
        sourceEpisodeNumber(target.episodeName) > 0) {
      return DetailPlayKind.series;
    }
    return DetailPlayKind.unknown;
  }

  TmdbEpisodeCard? _heroEpisodeCard(
    Vod vod,
    List<VodPlayLine> lines,
    HistoryResumeTarget target,
    _DetailEpisodeProjection? projection,
  ) {
    final rawLine = _lineOfFlag(lines, target.flag);
    if (rawLine == null ||
        target.episodeIndex < 0 ||
        target.episodeIndex >= rawLine.episodes.length) {
      return null;
    }
    final active = rawLine.flag == _activeLine(lines).flag;
    final rendered =
        projection?.lines[lines.indexOf(rawLine)] ??
        _renderEpisodeLine(vod, rawLine, active: active);
    return rendered.heroCardsBySourceIndex.putIfAbsent(
      target.episodeIndex,
      () => _projectHeroCard(rendered, target.episodeIndex, active: active),
    );
  }

  TmdbEpisodeCard? _projectHeroCard(
    _RenderedEpisodeLine rendered,
    int sourceIndex, {
    required bool active,
  }) {
    final position = rendered.sourceIndices.indexOf(sourceIndex);
    if (position < 0) return null;
    final episode = rendered.episodes[position];
    if (rendered.bound && episode.extra['episode_identity_confirmed'] == true) {
      return _aiEpisodeCard(episode);
    }
    final tmdb = _ownedTmdb;
    if (tmdb == null) return null;
    final season = _seasonOfEpisode(episode);
    if (season >= 0 && season != tmdb.selectedSeason) return null;
    final metadataSafe =
        active ||
        TmdbEpisodeCards.metadataSafeForLine(
          episodes: rendered.rawLine.episodes,
          selectedSeason: tmdb.selectedSeason >= 0 ? tmdb.selectedSeason : null,
          seasonOf: _seasonOfEpisode,
        );
    return tmdb
        .episodeCardsForEpisodes(
          [episode],
          seasonNumber: tmdb.selectedSeason >= 0 ? tmdb.selectedSeason : null,
          includeMetadata: metadataSafe,
        )
        .single;
  }

  /// 历史那一集的续播位置（`design/02` §3.1 的第二个条件）。
  ///
  /// **必须用与 [_play] 完全相同的身份去查**，否则就是「明明有播放记录却查不到」：
  ///
  /// - **线路**：`history.flag` 存的是**站点源线路名**，只能拿
  ///   [VodPlayLine.playbackFlag]（`sourceFlag ?? flag`）去比。
  ///   [HistoryResumeTarget.flag] 是**展示线路名**，桥接详情
  ///   （`bridge_playback_flags`）里两者并不相等——用户实报的历史写在「丫仙女」、
  ///   详情展示为「uc」：拿展示名查 `flag = ?` 永远落空，于是 `matched` 为真
  ///   （「上次看到这里」标记是对的）而文案回落成「播放第一集」。
  /// - **集**：`episodeId` 必须给 [VodEpisode.url]（站点入口，本地播放就是这样
  ///   写入的），`episodeName` 也必须一并给——同步来的 `episode_id` 是安卓哈希，
  ///   只能靠集名对上（同 [_play] 里那段注释）。
  ///
  /// 只认命中线路里的那一集：`episodeIndex` 是线路**原始下标**，越界时返回 null
  /// （详情刷新期间 `lines` 与本行可能短暂不同步），而不是拿别的集去猜。
  Duration? _resumePositionOf(
    Vod vod,
    List<VodPlayLine> lines,
    HistoryResumeTarget target, {
    ResumeSeed? seedOverride,
  }) {
    for (final line in lines) {
      if (line.flag != target.flag) continue;
      if (target.episodeIndex < 0 ||
          target.episodeIndex >= line.episodes.length) {
        return null;
      }
      return _resumeStartFor(
        vod,
        lines,
        line,
        target.episodeIndex,
        seedOverride: seedOverride,
      );
    }
    return null;
  }

  /// 续播起点：同源查本机历史，跨源用原记录的进度换算。
  ///
  /// [resolveResumeStart] 的语义是「先给同源的精确答案，没有才用种子换算」：
  /// 传入的 `fallback` 一旦命中就直接返回，所以同源场景的行为与改造前完全一致。
  /// `targetDurationMs` 传 0：详情页拿不到目标集的真实时长（要 open 视频才有），
  /// 纯逻辑层对 0 的约定是「走绝对毫秒」，见 [ResumePositionPolicy.migrate]。
  Duration? _resumeStartFor(
    Vod vod,
    List<VodPlayLine> lines,
    VodPlayLine line,
    int episodeIndex, {
    ResumeSeed? seedOverride,
    bool allowSeed = true,
  }) {
    final episode = line.episodes[episodeIndex];
    // 种子命中**同一集**时不再用本站精确查询做兜底：两者可能指向同一集的不同
    // 记录（本站旧记录 0:10、用户选的乙站记录 20:00），而 `resolveResumeStart`
    // 会先返回兜底——用户选了哪条却不从哪条续播，等于选择框在骗人。
    //
    // 反过来，种子对**别的集**也非空（详情页由 seed 打开时一直带着它）：那时
    // 本站那一集自己的记录才是精确答案，压掉它会让「点另一集」从 0 开始。
    final seed = allowSeed
        ? _resumeSeedFor(line, episodeIndex, seedOverride)
        : null;
    final seedWins =
        seed != null &&
        seedOverridesExactHistory(
          lines: lines,
          seed: seed,
          targetLine: line,
          targetEpisodeIndex: episodeIndex,
          targetEpisodeName: episode.name,
        );
    final fallback = seedWins
        ? null
        : widget.state.resumePositionFor(
            siteKey: _pageSite?.key ?? '',
            vodId: vod.vodId,
            flag: line.playbackFlag,
            episodeId: episode.url,
            episodeName: allowSeed && !widget.state.detailLinesLoading
                ? episode.name
                : null,
            sourceKey: _pageSourceKey,
          );
    // `targetDurationMs` 传 0：详情页拿不到目标集的真实时长（要 `open()` 成功
    // 才有），纯逻辑层对 0 的约定是「走绝对毫秒」。真正的比例换算交给播放器
    // ——种子的副本会随 `PlaybackRequest.resumeSeed` 一起下去，播放器拿到
    // `_controller.duration` 后重算一次（`player_page.dart` 的
    // `_effectiveStartPosition`）。这里算出的值同时也是首屏按钮文案的依据。
    return resolveResumeStart(
      lines: lines,
      // 构造参数里的种子（历史页/换源）优先；其次是本页自己找到的其它源记录
      // （[reboundResumeSeed] 已把它改写成目标线路自己的身份）。
      seed: seed,
      targetLine: line,
      targetEpisodeIndex: episodeIndex,
      targetEpisodeName: episode.name,
      targetDurationMs: 0,
      fallback: fallback,
    );
  }

  /// 历史那一集在**渲染列表**里的下标（-1 = 无，`design/02` §6）。
  ///
  /// 为什么需要换算：`resolveHistoryTarget` 给的是**线路原始下标**，而卡片是按
  /// `ordered`（已套用 TMDB 元数据 + 已季度过滤 + 可能已倒序）渲染的，
  /// 两个下标在「多季线路」或「倒序」下并不相等。直接把原始下标交给
  /// [TmdbEpisodeStrip.recentIndex] 会标错集。
  ///
  /// 同线路保留原始下标；跨线路优先用 URL + 集名消歧，再退化为既有匹配。
  ///
  /// **跨线路也要标**：同一部剧的「那一集」在各条线路上是同一集，用户切到别的
  /// 线路后仍然需要知道从哪继续（安卓版同样如此）。执行顺序：
  /// 1. `matched == false` 直接不标——「无历史」与「那一集已消失」（§4.1）都
  ///    标出来会把用户引到一条没有那一集的线路上；
  /// 2. 在本线路里映射到同一集，按可信度依次尝试：集入口 URL 相同（精确）→
  ///    集名相同（站点通常用「第 N 集」）→ 两条线路集数相同时按同下标对齐；
  /// 3. 三者都对不上就不标——宁可没有角标，也不能把用户引到错误的集；
  /// 4. 下标越界同样回落到「无标记」（详情刷新期间两个集合可能短暂不同步）。
  int _recentRenderedIndexFor(
    HistoryResumeTarget target,
    List<VodPlayLine> lines,
    VodPlayLine rawLine,
    List<int> sourceIndices,
  ) {
    if (!target.matched) return -1;
    final targetLine = lines
        .where((line) => line.flag == target.flag)
        .firstOrNull;
    if (targetLine == null ||
        target.episodeIndex < 0 ||
        target.episodeIndex >= targetLine.episodes.length) {
      return -1;
    }
    final historyEpisode = targetLine.episodes[target.episodeIndex];
    VodEpisode? mark =
        targetLine.flag == rawLine.flag &&
            target.episodeIndex < rawLine.episodes.length
        ? rawLine.episodes[target.episodeIndex]
        : rawLine.episodes
              .where(
                (episode) =>
                    episode.url == historyEpisode.url &&
                    episode.name == historyEpisode.name,
              )
              .firstOrNull;
    for (final episode in rawLine.episodes) {
      if (mark != null) break;
      if (episode.url == historyEpisode.url) {
        mark = episode;
        break;
      }
    }
    mark ??= rawLine.episodes
        .where((episode) => episode.name == historyEpisode.name)
        .firstOrNull;
    // 集名兜底：不同线路的命名常常不一致（「第 2 集」/「EP02」/「02」），
    // 按**集号数字**再对一次；这是同一部剧里最稳定的跨线路身份。
    final historyNumber = _episodeNameNumber(historyEpisode.name);
    if (mark == null && historyNumber > 0) {
      mark = rawLine.episodes
          .where((episode) => _episodeNameNumber(episode.name) == historyNumber)
          .firstOrNull;
    }
    if (mark == null &&
        rawLine.episodes.isNotEmpty &&
        rawLine.episodes.length == targetLine.episodes.length) {
      mark = rawLine.episodes[target.episodeIndex];
    }
    if (mark == null) return -1;
    final rawIndex = rawLine.episodes.indexOf(mark);
    return sourceIndices.indexOf(rawIndex);
  }

  Vod? get _currentVod {
    final result = widget.state.detailResult;
    if (result != null &&
        result.list.isNotEmpty &&
        widget.state.detailRequestVodId == widget.vod.vodId) {
      return result.list.first;
    }
    return widget.vod;
  }

  Future<void> _play(
    Vod vod,
    VodPlayLine line,
    int episodeIndex, {
    bool versionConfirmed = false,
    ResumeSeed? resumeSeedOverride,
    // 上层是否已经替用户定好了「用哪条记录」。版本聚合那条路只在没定好时才
    // 按集再问一次；用 `resumeSeedOverride != null` 推断会把「选了本站」漏掉
    // （本站选项的种子恒为 null）。
    bool historyChoiceMade = false,
    bool resetProgress = false,
    bool Function()? isCurrent,
  }) async {
    if (_explicitEpisodeError != null) {
      showToast(_explicitEpisodeError!, kind: ToastKind.error);
      return;
    }
    if (!(isCurrent?.call() ?? true) ||
        episodeIndex < 0 ||
        episodeIndex >= line.episodes.length) {
      return;
    }
    if (_episodeAggregateVersions && !versionConfirmed) {
      final mapped = widget.state.applyAiMappingsToLine(vod, line);
      final group = EpisodeAggregation.build(mapped.episodes, scope: line.flag)
          .where(
            (group) => group.versions.any(
              (version) => version.sourceIndex == episodeIndex,
            ),
          )
          .firstOrNull;
      if (group?.isMultiple == true) {
        await _playEpisodeGroup(
          vod,
          line,
          group!,
          resumeSeedOverride: resumeSeedOverride,
          historyChoiceMade: historyChoiceMade,
          isCurrent: isCurrent,
        );
        return;
      }
    }
    final selectionEpoch = _episodeSelectionEpoch;
    var launchedExplicitEpisode = false;
    if (_explicitEpisodePending) {
      final explicit = _explicitEpisode;
      if (explicit != null &&
          line.flag == explicit.line.flag &&
          line.episodes[episodeIndex].url == explicit.episode.url) {
        resetProgress = resetProgress || !_explicitHistoryMatches;
        launchedExplicitEpisode = true;
      }
    }
    final partialAtStart = widget.state.detailLinesLoading;
    final state = widget.state;
    final detailAtStart = state.detailLoadTrace;
    line = state.applyAiMappingsToLine(vod, line);
    final episode = line.episodes[episodeIndex];
    // 解析是网络往返：在它回来之前不给反馈，用户看到的就是「点了没反应」。
    // `begin` 返回 null 只有三种原因——页面已卸载、本页被别的路由覆盖、本页已有
    // 在途动作。三种都不该继续解析（被覆盖的旧页更不许迟到 push/通知）。
    final feedback = AsyncActionFeedback.begin(
      context,
      '正在准备播放：${episode.name}',
    );
    if (feedback == null) return;
    _playFeedback = feedback;
    bool current() =>
        feedback.isCurrent &&
        selectionEpoch == _episodeSelectionEpoch &&
        (isCurrent?.call() ?? true) &&
        (!partialAtStart || identical(detailAtStart, state.detailLoadTrace));
    if (state.detailLinesLoading) {
      setState(() => _selectedLineFlag = line.flag);
    }
    try {
      // 外部（换源并入）线路：播放必须**定向**到它自己那一个站点解析。
      //
      // 为什么不能只靠 `flag`：并入后的 `flag` 是本页的展示名（`站点名 · 原线路名`），
      // 站点自己并不认识它；真正的线路标识在 `playbackFlag` 里。而 `vodId` 也得换成
      // 来源站点的 vod，否则会拿原站点的 id 去问外部站点。
      final route = _externalRoutes[line.flag];
      final decision = await state.resolvePlayback(
        episodeTarget: episode.url,
        flag: line.playbackFlag,
        vodId: route?.vodId ?? vod.vodId,
        // 非 null 时只解析这一次、不切全局站源（顶栏/设置里的 site 不许变）。
        siteOverride: route == null
            ? (widget.sourceContext == null && widget.siteOverride == null
                  ? null
                  : _pageSite)
            : state.siteByKey(route.siteKey),
        // 原来源记录：解析走它自己那份配置的服务（请求头/规则/运行时都不串）。
        //
        // 外部并入线路是个例外：那条线路的站点属于**当前配置**，用原配置的
        // 服务去问会拿错请求头/运行时。两条来源不能混着用，按线路各自的归属走。
        serviceOverride: route == null ? widget.sourceContext?.service : null,
        isCurrent: partialAtStart ? current : null,
      );
      // 离页/被别的路由覆盖：`isCurrent` 会顺手收掉反馈并返回 false。
      if (!current()) {
        return;
      }
      if (decision == null || decision.url == null) {
        throw AppError(
          AppErrorKind.playbackUrlMissing,
          '播放决策没有返回可用地址',
          detail: 'line=${line.flag} episode=${episode.name}',
        );
      }
      if (!mounted) return;
      // §15.2「继续播放」：进入播放器时从历史位置续播（无有效历史则为 null）。
      //
      // 必须同时给 `episodeName`：同步来的历史 `episode_id` 存的是安卓哈希
      // （`episodeUrl` 的 SHA-256），与这里的 `episode.url`（站点入口）不同源，
      // 只靠 `episodeId` 永远命不中 → 手动拉取的历史点开就从头开始。
      //
      // 跨源（`resumeSeed` 非空）时上面这条查询必然落空：它按当前站点的
      // `siteKey` 查本机历史。此时改用原记录的进度做迁移，见 [_resumeStartFor]。
      final resume = resetProgress
          ? null
          : _resumeStartFor(
              vod,
              _linesOf(vod),
              line,
              episodeIndex,
              seedOverride: resumeSeedOverride,
              allowSeed: !partialAtStart,
            );
      // TMDB 季度身份（`04` §8.1）：已确证季度时透传；未确证时只传 URL/集名。
      // 归属门：不属于本页影片的 TMDB 数据不得带进播放器身份（会把进度写到错的季集上）。
      final tmdb = _ownedTmdb;
      final identity = TmdbPlaybackIdentity.of(
        identity: tmdb?.identity,
        episode: episode,
        flagKey: tmdb?.sourceLine?.flagKey ?? line.flag,
        seasonNumber:
            episode.extra['tmdb_season_number'] as int? ??
            (tmdb != null && tmdb.hasMatch && tmdb.selectedSeason >= 0
                ? tmdb.selectedSeason
                : -1),
        episodeNumber: _tmdbEpisodeNumberOf(episode),
        // IntroDB 只收 IMDb 键；拿不到就留空，该源会自行跳过。
        imdbId: externalImdbId(tmdb?.detail),
      );
      // 选集卡片数据（阶段 A）：与 [_buildEpisodeSlivers] 的 `cards` 用**同一套构造**，
      // 否则播放器浮层里的卡片会与详情页选集对不上——两者都按「当前季度过滤 →
      // 可能倒序 → 按原始线路下标推断缺号集编号」得出，任一环节走样都会错位。
      // 每条线路各算一份：播放器切线路时要取那条线路自己的卡片。
      final episodeCardsByFlag = _episodeCardsByFlag(vod);
      // 导航前收掉反馈：否则它会盖在播放器首帧上。owner 仍由本次调用持有到
      // 播放器返回（`finally` 里 close），期间本页不再有第二个播放动作。
      feedback.dismiss();
      // 播放期间进度写库只失效缓存、不重建（见 [_playerRouteOpen]）。
      _playerRouteOpen = true;
      if (launchedExplicitEpisode) _explicitEpisodePending = false;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(
            state: state,
            request: PlaybackRequest(
              url: decision.url!,
              // 当前集的多画质候选随请求下传：播放器据此显示入口、按索引重解析。
              qualities: decision.qualities,
              qualityIndex: decision.qualityIndex,
              // 解析选项由解析层给出：控制区解析条只在本次播放确实可切换时
              // 出现，不在 UI 侧读全局配置推断。
              parseSources: decision.parseSources,
              parseSource: decision.parseSource,
              // 历史里存**站点入口目标**（`episode.url`），而不是这个解析后的
              // 可播地址（带时效签名，站点不认）。续播时要拿它回传站点重解析。
              episodeTarget: episode.url,
              headers: decision.headers?.asRequestHeaders ?? const {},
              title: vod.vodName,
              // 历史要记在**真正来源**站点上：外部线路播出来的那条记录属于
              // 那个站点，记成「当前站源」会让历史页里的来源是错的。
              // 原来源播放时 `_pageSite` 就是那份配置里的站点。
              siteKey: route?.siteKey ?? _pageSite?.key ?? '',
              vodId: route?.vodId ?? vod.vodId,
              vodName: vod.vodName,
              episodeName: episode.name,
              flag: line.flag,
              playbackFlag: line.playbackFlag,
              playLines: _playableLines(vod)
                  .map((item) => state.applyAiMappingsToLine(vod, item))
                  .toList(),
              // 播放器换集/切线路要重新解析，必须继续定向到同一条外部线路。
              lineRoutes: _externalRoutes,
              displayLineRoutes: _displayLineRoutes(vod, _playableLines(vod)),
              episodeCardsByFlag: episodeCardsByFlag,
              // 面板的排列方向必须与详情页这一刻一致（用户看到的第 0 张 =
              // 播放器里的第 0 张），否则区间标签方向反着来。
              episodesReversed: _episodesReversed,
              episodeIndex: episodeIndex,
              vodPic: vod.vodPic,
              // 选集卡片的剧照回退图：与详情页卡片同一个取值口径（TMDB 海报优先、
              // 站源封面兜底）。有 TMDB 匹配时播放器才会拿到和详情页一样的那张图。
              posterUrl: _dataOf(_ownedTmdb)?.posterUrl ?? vod.vodPic,
              // 弹幕库搜索要按「片名 + 年份」区分同名不同年的剧（`一马当先` 2026
              // 电视剧 vs 2023 短剧）：播放器手上只有这份请求，年份只能由这里带下去。
              vodYear: vod.vodYear,
              startPosition: resume,
              // 外挂字幕（§10.3）与弹幕（§21 Phase 3）：播放结果 + 代理前 Header。
              subtitles: decision.subs,
              danmaku: decision.danmaku,
              subtitleHeaders:
                  decision.assetHeaders?.asRequestHeaders ?? const {},
              tmdb: identity.hasIdentity ? identity : null,
              // 种子随请求一起下去，由播放器拿到目标集真实时长后重算比例
              // （见 `_resumeStartFor` 注释与 `PlaybackRequest.resumeSeed`）。
              resumeSeed: resetProgress || partialAtStart
                  ? null
                  : _resumeSeedFor(line, episodeIndex, resumeSeedOverride),
              // 播放源归属：原来源播放时进度要写回那条记录自己的源。
              //
              // 外部并入线路例外：那条线路的站点属于**当前配置**，把它们记到
              // 原来源下会造出一条源与站点不匹配的历史（历史页点开会失败）。
              sourceKey: route == null
                  ? (widget.sourceContext?.sourceKey ?? '')
                  : '',
            ),
          ),
        ),
      );
      _playerRouteOpen = false;
      // 播放器在**自己的 dispose 里**写最后一条进度（pop 动画结束之后），所以
      // 这里先重建一次（数据可能还是旧的一帧），随后的 [progressRevision] 通知
      // 会再刷新一次——两次都是读库，不会出现「停在进播放器之前」。
      if (mounted) {
        _crossSiteCandidatesKey = '';
        _historyResolution = null;
        _historyResolutionKey = '';
        setState(() {});
      }
    } catch (error) {
      final failure = error is AppError
          ? error
          : AppError(AppErrorKind.unknown, '$error', cause: error);
      // 离页/被别的路由覆盖：这里必须放弃——被覆盖的旧页仍 `mounted`，
      // 只看 `mounted` 会放行迟到 push 与迟到通知。
      if (!current()) {
        return;
      }
      // 解析阶段到此结束：收起等待态并**交还 owner**。后面「确认换源 → 并入 →
      // 自动续播」是同一次用户动作的后半段，续播那次 [_play] 需要重新拿到反馈；
      // 占着 owner 不放到 `finally`，续播就会因为「本页已有在途动作」被挡掉。
      feedback.dismiss();
      feedback.close();
      if (!mounted) return;
      // 用户在站点里主动中断不是「这一集没有地址」，再问一次换源只会打断连播；
      // 自动续播那一趟失败同样只回到 通知（见 [_resumingAfterSwap]）。
      if (failure.kind == AppErrorKind.siteCancelled || _resumingAfterSwap) {
        showToast(failure.userMessage, kind: ToastKind.error);
        return;
      }
      // 只闪一条 SnackBar，用户没有任何可执行动作（用户反馈：看到「没有集数
      // 信息」的报错后不知道能干什么）。改成先问要不要换源：不换源就什么都不
      // 做；确认了才记住这一集，并入后自动接着播（见 [_openSourceSwap]）。
      final choice = await _confirmSwapAfterPlayFailure(episode, failure);
      if (!mounted || choice == _PlaybackFailureChoice.none) return;
      if (choice == _PlaybackFailureChoice.installBrowser) {
        // 装完直接重试这一集：用户点「安装浏览器内核」的意图是「让这一集能播」，
        // 不是「回到详情页再点一次播放」。
        final installed = await showBrowserComponentDialog(
          context,
          paths: state.paths,
        );
        if (!mounted || !installed) return;
        showToast('已安装浏览器内核，正在重试…', kind: ToastKind.success);
        await _play(vod, line, episodeIndex);
        return;
      }
      // 记下**三个**锚点：下标（原线路）、1-based 集号、tmdb 集号。续播定位
      // 按「tmdb 集号 → 集名数字 → 下标」的顺序在新线路里找同一集（见
      // [_locateResumeEpisode]），下标只是最后的兜底，不能单独用。
      setState(() {
        _pendingResumeEpisode = episodeIndex;
        final sourceNumber = sourceEpisodeNumber(episode.name);
        _pendingResumeOrdinal = sourceNumber > 0
            ? sourceNumber
            : episodeIndex + 1;
        _pendingResumeEpisodeNumber = _tmdbEpisodeNumberOf(episode);
      });
      await _openSourceSwap();
    } finally {
      // 只收**自己**那一次：续播可能已经拿到新反馈，旧调用不得动它。
      if (identical(_playFeedback, feedback)) _playFeedback = null;
      feedback.close();
    }
  }

  /// 播放失败时的动作选择框。
  ///
  /// 文案说清两件事：这一集缺可播放地址、换源后会自动接着播这一集。
  /// [RepaintBoundary] 的 key 与 :1530 同一约定——每个路由各有自己的
  /// RepaintBoundary，证据截图只能按 key 指这一层，整窗截图不存在。
  Future<_PlaybackFailureChoice> _confirmSwapAfterPlayFailure(
    VodEpisode episode,
    AppError failure,
  ) async {
    // 标题已经说明了「这一集没有可播放的地址」，正文只需要**具体原因**：
    // [AppError.userMessage] 会把错误类别再拼一遍，遇到 detail 又重复同类描述
    // 时就变成括号嵌套的重复噪音（见 buildPlayRequest 里的 detail），故优先取
    // message；只有在 message 为空这种退化情况下才回落到 userMessage。
    final message = failure.message.trim();
    final reason = message.isNotEmpty ? message : failure.userMessage;
    // 浏览器内核缺失是**能力缺失**，不是「这一集没地址」：给的动作应该是
    // 「装浏览器」而不是「换源」（换到别的线路同样要解析，照样失败）。
    final canInstallBrowser =
        failure.kind == AppErrorKind.parseSniffUnavailable;
    final choice = await showGlassDialog<_PlaybackFailureChoice>(
      context: context,
      builder: (dialogContext) => RepaintBoundary(
        key: const ValueKey('detail-playback-failed-boundary'),
        child: GlassAlertDialog(
          key: const ValueKey('detail-playback-failed'),
          title: const Text('这一集没有可播放的地址'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(episode.name),
              const SizedBox(height: 6),
              // 原始错误弱化处理：它是给用户判断「是站点挂了还是真没地址」的
              // 线索，不该和标题抢注意力。
              Text(reason, style: Theme.of(dialogContext).textTheme.bodySmall),
              const SizedBox(height: 12),
              const Text('换到别的线路后，会自动接着播这一集。'),
            ],
          ),
          actions: [
            TextButton(
              key: const ValueKey('detail-playback-failed-dismiss'),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_PlaybackFailureChoice.none),
              child: const Text('知道了'),
            ),
            if (canInstallBrowser)
              FilledButton(
                key: const ValueKey('detail-playback-failed-install-browser'),
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_PlaybackFailureChoice.installBrowser),
                child: const Text('安装浏览器内核'),
              ),
            FilledButton(
              key: const ValueKey('detail-playback-failed-swap'),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_PlaybackFailureChoice.swap),
              child: const Text('换源'),
            ),
          ],
        ),
      ),
    );
    return choice ?? _PlaybackFailureChoice.none;
  }

  /// 站点 key → 来源健康态（浮层里的色点与并入后线路的行尾色点共用）。
  ///
  /// 走 [buildMagnitudes] 而不是自己算星等：星等与状态色的换算只该有一处实现，
  /// 否则浮层与列表页会对同一个站点给出两种颜色。它逐条按 `item.site.key` 算，
  /// 所以直接按 [SiteMagnitude.siteKey] 建表——**不要**用名称中转：重名的两个
  /// 站点会在名称键上互相覆盖，一个站显示成另一个站的健康度。
  Map<String, SourceStatus> _siteStatusByKey() {
    final state = widget.state;
    final items = state.siteItems;
    final magnitudes = buildMagnitudes(
      items: items,
      health: {for (final row in state.siteHealth()) row.siteKey: row},
    );
    final byKey = <String, SourceStatus>{
      for (final magnitude in magnitudes) magnitude.siteKey: magnitude.status,
    };
    return {
      for (final item in items)
        item.site.key: byKey[item.site.key] ?? SourceStatus.unknown,
    };
  }

  /// 清空换源并入的外部线路，回到默认线路。
  void _clearExternalLines() {
    if (_externalLines.isEmpty) return;
    _cancelNavigationIntent();
    _stopNavigationDiscovery();
    _navigationPlaybackSources = const [];
    _navigationLineKeys.clear();
    setState(() {
      _externalLines.clear();
      _externalRoutes.clear();
      _externalStatus.clear();
      _allShareRange = null;
      // 选中态归零 = 回到默认（第一条 / 历史命中的那条），而不是停在一条
      // 已经不存在的 flag 上（那会让 `_activeLine` 落到 `lines.first` 之外的猜测）。
      _selectedLineFlag = '';
    });
    unawaited(_reloadTmdbForActiveLine());
  }

  /// 打开换源浮层，并把选中的候选并入本页线路。
  ///
  /// 浮层负责搜索/勾选/解析（W1 已实现），这里只做三件事：把它需要的三个回调
  /// 接到 [AppState]（UI 层不得直接发网络请求）、把结果包装成外部线路、把选择
  /// 落到「集数最多」的那条线路上。
  Future<void> _openSourceSwap() async {
    _cancelNavigationIntent();
    final state = widget.state;
    final vod = _currentVod;
    if (vod == null) {
      // 拿不到本片详情就无从换源：待续播意图跟着失效，别留给下一次。
      _clearPendingResume();
      return;
    }
    final statuses = _siteStatusByKey();
    MultiSiteSearchOutcome? swapSearch;
    final groupRules = state.siteGroupSettings.enabledRules;
    final searchSites = [
      for (final item in state.searchSiteItems)
        SearchSiteOption(
          siteKey: item.site.key,
          name: item.site.name,
          groups: siteGroupsOf(item.site.name, rules: groupRules),
          enabled: item.canSearch,
          disabledReason: item.canSearch
              ? null
              : item.availability.reason ?? '运行时暂不可用',
        ),
    ];
    final rows = await showSourceSwapSheet(
      context,
      keyword: playbackSourceKeyword(vod, _ownedTmdb),
      searchListenable: state,
      outcomeOf: () => swapSearch,
      siteOptions: searchSites,
      initialSiteKeys: state.sourceSwapSearchSiteKeys,
      onSiteSelectionConfirmed: state.setSourceSwapSearchSiteKeys,
      onSearch: (keyword, scope) async {
        final search = state.searchAll(keyword, quick: true, scope: scope);
        // searchAll 在开始异步请求前同步登记批次；只读取和取消此弹窗创建的批次。
        swapSearch = state.activeSearch;
        await search;
      },
      onProbe: (candidate) => state.swapProbe(
        siteKey: candidate.siteKey,
        vodId: candidate.vodId,
        vodName: candidate.vodName,
        listing: candidate.listing,
      ),
      onBrowseFolder: (siteKey, folder) async {
        final site = state.siteByKey(siteKey);
        final service = state.siteService;
        if (site == null || service == null || !context.mounted) return null;
        return Navigator.of(context).push<Vod>(
          MaterialPageRoute<Vod>(
            builder: (_) => FolderBrowserPage(
              state: state,
              folder: folder,
              site: site,
              service: service,
              selectionOnly: true,
            ),
          ),
        );
      },
      initialSimilarity: state.searchSimilarity,
      onSimilarityChanged: state.setSearchSimilarity,
      statusOf: (siteKey) => statuses[siteKey] ?? SourceStatus.unknown,
    );
    if (swapSearch != null && identical(state.activeSearch, swapSearch)) {
      state.cancelSearch();
    }
    // 取消 = 什么都不做。绝不在这里清空已有外部线路：用户按 Esc 不该丢掉刚才的工作。
    if (rows == null || rows.isEmpty || !mounted) {
      // 浮层被关掉（返回 null）说明这次换源没发生：待续播意图必须失效，
      // 否则它会让**下一次**换源并入后莫名自动开播。
      _clearPendingResume();
      return;
    }
    // 只取**原线路 + 已并入**的 flag 做占用集：外部 flag 必须页面内唯一。
    // 重新并入同一分享时整组替换，避免目录刷新后留下重复或已删除的篇章。
    final refreshedShares = {
      for (final row in rows)
        for (final route in row.routes.values) ?route.shareKey,
    };
    final replacedFlags = {
      for (final entry in _externalRoutes.entries)
        if (refreshedShares.contains(entry.value.shareKey)) entry.key,
    };
    final taken = <String>{
      for (final line in state.playLinesOf(vod)) line.flag,
      ..._takenFlags.difference(replacedFlags),
    };
    final mergedLines = <VodPlayLine>[];
    final mergedRoutes = <String, SwapLineRoute>{};
    final mergedStatus = <String, SourceStatus>{};
    for (final row in rows) {
      for (final line in row.lines) {
        // 空线路没有任何可播的集，并入只会得到一条点不动的 chip。
        if (line.episodes.isEmpty) continue;
        final merged = externalPlayLine(
          siteName: row.candidate.siteName,
          line: line,
          taken: taken,
        );
        mergedLines.add(merged);
        // 目录展开后的线路必须回到分享条目自己的 id，否则换集会拿父目录 id
        // 去问站源并被判业务错误（与历史续播同一语义）。
        mergedRoutes[merged.flag] =
            row.routes[line.flag] ??
            SwapLineRoute(
              siteKey: row.candidate.siteKey,
              siteName: row.candidate.siteName,
              vodId: row.candidate.vodId,
            );
        mergedStatus[merged.flag] =
            statuses[row.candidate.siteKey] ?? SourceStatus.unknown;
      }
    }
    if (mergedLines.isEmpty) {
      // 勾选的候选项全都没有集数：什么都没并入，意图一并失效。
      _clearPendingResume();
      return;
    }
    setState(() {
      _externalLines.removeWhere((line) => replacedFlags.contains(line.flag));
      _externalRoutes.removeWhere((flag, _) => replacedFlags.contains(flag));
      _externalStatus.removeWhere((flag, _) => replacedFlags.contains(flag));
      _externalLines.addAll(mergedLines);
      _externalRoutes.addAll(mergedRoutes);
      _externalStatus.addAll(mergedStatus);
    });
    // 选线的两套语义，按「本次有没有待续播意图」分开：
    // - 没有意图（错误条 CTA 进来的普通换源）：默认选「集数最多」的那条，原线路
    //   一起比；只在外部线路不少于当前线路时才切，全部更少就保持用户原来的
    //   选择，不做无谓跳动。
    // - 有意图（刚有一集播失败了）：必须落到外部线路上，见下。
    // 导航源例外：站源线路不可播放，不参与选线（见 [_playableLines]）。
    final lines = _playableLines(vod);
    final VodPlayLine best;
    if (_pendingResumeEpisode >= 0 && _externalLines.isNotEmpty) {
      // 有续播意图时，选中的线路与播的集必须是**同一条**，且必须是外部线路：
      // 原线路刚刚被证明播不通，落回去等于换源没换（且续播那一趟抑制了确认框，
      // 用户只会看到一条 SnackBar）。
      best = _resumeExternalLine(mergedLines);
    } else {
      // 没有待续播意图：语义与改造前逐字一致——并入后选「集数最多」的那条。
      var widest = _activeLine(lines);
      for (final line in _externalLines) {
        if (line.episodes.length >= widest.episodes.length) widest = line;
      }
      best = widest;
    }
    _selectLine(best, lines, reloadTmdb: false);
    await _reloadTmdbForActiveLine(selectedLineFlag: best.flag);
    await _resumeAfterSourceSwap(vod, best);
  }

  /// [_externalLines] 里集数最多的那条（并列取先并入的）。调用方保证非空。
  ///
  /// 为什么是它：续播必须落在**本次并入进来**的线路上。原线路刚刚被证明播不通，
  /// 拿它续播只会再失败一次，用户除了 SnackBar 什么都看不到。
  VodPlayLine _widestExternalLine() {
    var widest = _externalLines.first;
    for (final line in _externalLines.skip(1)) {
      if (line.episodes.length > widest.episodes.length) widest = line;
    }
    return widest;
  }

  VodPlayLine _resumeExternalLine(List<VodPlayLine> mergedLines) {
    final candidates = mergedLines.isNotEmpty ? mergedLines : _externalLines;
    final episodeNumber = _pendingResumeEpisodeNumber;
    final ordinal = _pendingResumeOrdinal;
    if (episodeNumber >= 0) {
      for (final line in candidates) {
        if (line.episodes.any(
          (e) => _tmdbEpisodeNumberOf(e) == episodeNumber,
        )) {
          return line;
        }
      }
    }
    if (ordinal >= 1) {
      for (final line in candidates) {
        if (line.episodes.any((e) => _episodeNameNumber(e.name) == ordinal)) {
          return line;
        }
      }
    }
    return _widestExternalLine();
  }

  /// 在 [episodes] 里按**集号**定位待续播的那一集。
  ///
  /// 固定优先级，逐级回落（每一步都是「证据更强的身份优先」）：
  /// 1. tmdb 集号相等——语义身份，最可靠；
  /// 2. 集名里**最后一个**数字段等于 ordinal——`第06集`/`EP06`/`S01E06` 都命中 6；
  /// 3. 原下标（[fallbackIndex]），仅当下标仍落在范围内且不与明确集号冲突时可用；
  /// 4. 全落空 → 第 0 集，并把「发生了回退」带回去（调用方要提示用户）。
  ///
  /// 返回值是 (下标, 是否回退)。用私有结果类而不是 record：本仓库既有代码里
  /// 没有 record 解构的用法，保持同一个风格。
  _ResumeLocatorHit _locateResumeEpisode(
    List<VodEpisode> episodes,
    int episodeNumber,
    int ordinal,
    int fallbackIndex,
  ) {
    if (episodes.isEmpty) return const _ResumeLocatorHit(0, true);
    if (episodeNumber >= 0) {
      for (var i = 0; i < episodes.length; i += 1) {
        if (_tmdbEpisodeNumberOf(episodes[i]) == episodeNumber) {
          return _ResumeLocatorHit(i, false);
        }
      }
    }
    if (ordinal >= 1) {
      for (var i = 0; i < episodes.length; i += 1) {
        if (_episodeNameNumber(episodes[i].name) == ordinal) {
          return _ResumeLocatorHit(i, false);
        }
      }
    }
    if (fallbackIndex >= 0 && fallbackIndex < episodes.length) {
      final targetNumber = _episodeNameNumber(episodes[fallbackIndex].name);
      if (targetNumber <= 0 || ordinal <= 0 || ordinal == fallbackIndex + 1) {
        return _ResumeLocatorHit(fallbackIndex, false);
      }
    }
    return const _ResumeLocatorHit(0, true);
  }

  /// 集名里的**最后一个** 1~4 位数字段；整条名字里没有数字时返回 -1。
  ///
  /// 为什么取最后一个：`S01E06` 的最后一个数字才是集号，`第2季第6集` 同理；
  /// 取第一个会在季集混排时稳定错位。
  static int _episodeNameNumber(String name) {
    var value = -1;
    for (final match in _episodeNumberPattern.allMatches(name)) {
      final parsed = int.tryParse(match.group(1) ?? '');
      if (parsed != null) value = parsed;
    }
    return value;
  }

  static final RegExp _episodeNumberPattern = RegExp(r'(\d{1,4})');

  /// 并入完成后自动续播换源前那一集（见 [_pendingResumeEpisode]）。
  ///
  /// [line] 必须是**新并入的外部线路**（见 [_openSourceSwap] 的选线分支）：
  /// 原线路已经播不通，回到它上面续播等于这次换源白做。
  ///
  /// 定位按集号而不是下标（见 [_locateResumeEpisode]）；真的找不到同一集时从
  /// 第 1 集开始，并说清为什么——否则用户只会觉得「换源把我的集数弄丢了」。
  Future<void> _resumeAfterSourceSwap(Vod vod, VodPlayLine line) async {
    final resumeIndex = _pendingResumeEpisode;
    if (resumeIndex < 0) return;
    final episodeNumber = _pendingResumeEpisodeNumber;
    final ordinal = _pendingResumeOrdinal;
    // **先复位再播**：这一次续播若再失败，不能把同一个意图带到下一次换源上。
    // 这里不需要 setState：浮层刚关，页面上没有依赖它的渲染。
    _pendingResumeEpisode = -1;
    _pendingResumeOrdinal = -1;
    _pendingResumeEpisodeNumber = -1;
    if (line.episodes.isEmpty) return;
    final hit = _locateResumeEpisode(
      line.episodes,
      episodeNumber,
      ordinal,
      resumeIndex,
    );
    if (hit.fellBack) {
      showToast('「${line.flag}」只有 ${line.episodes.length} 集，已从第 1 集开始播放');
    }
    // 续播这一趟不再问「要不要换源」：失败仍回到 通知（见 [_play] 的 catch）。
    _resumingAfterSwap = true;
    try {
      await _play(vod, line, hit.index);
    } finally {
      _resumingAfterSwap = false;
    }
  }

  /// 清掉「换源后自动续播」的意图（浮层被取消、或什么都没并入时）。
  ///
  /// 三个锚点必须一起清：只清下标而留下集号，等于让一次被取消的意图从
  /// 下一次换源里漏出来。
  void _clearPendingResume() {
    if (_pendingResumeEpisode < 0) {
      _pendingResumeOrdinal = -1;
      _pendingResumeEpisodeNumber = -1;
      return;
    }
    if (!mounted) {
      _pendingResumeEpisode = -1;
      _pendingResumeOrdinal = -1;
      _pendingResumeEpisodeNumber = -1;
      return;
    }
    setState(() {
      _pendingResumeEpisode = -1;
      _pendingResumeOrdinal = -1;
      _pendingResumeEpisodeNumber = -1;
    });
  }

  static int _tmdbEpisodeNumberOf(VodEpisode episode) {
    final raw = episode.extra['tmdb_episode_number'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return -1;
  }

  @override
  Widget build(BuildContext context) {
    widget.entryTrace?.firstBuild(
      frameNumber:
          SchedulerBinding.instance.platformDispatcher.frameData.frameNumber,
    );
    final child = _measureEntryWork(
      DetailEntryWork.pagePrepare,
      () => _buildPage(context),
    );
    final trace = widget.entryTrace;
    return trace?.workDiagnostics == true
        ? DetailEntryLayoutProbe(trace: trace!, child: child)
        : child;
  }

  T _measureEntryWork<T>(DetailEntryWork work, T Function() action) {
    final trace = widget.entryTrace;
    return trace == null ? action() : trace.measureFirstBuild(work, action);
  }

  Widget _buildPage(BuildContext context) {
    final accountAction = _accountAction;
    if (accountAction != null) {
      return SpiderAccountPage(state: widget.state, action: accountAction);
    }
    if (_folderPage != null) return _folderPage!;
    // 推荐页共用全局详情槽；保留本页布局直到自己的详情恢复，避免滚动位置被短布局夹断。
    if (_holdingRecommendationDetail && _detailView != null) {
      return _detailView!;
    }
    return _detailView = _buildDetail(context);
  }

  Widget _buildDetail(BuildContext context) {
    final tmdb = _ownedTmdb;
    _buildingTmdb = tmdb;
    _buildingTmdbData = tmdb?.detailData;
    try {
      return _buildDetailView(context);
    } finally {
      _buildingTmdb = null;
      _buildingTmdbData = null;
    }
  }

  Widget _buildDetailView(BuildContext context) {
    final state = widget.state;
    // 只有「结果属于本页影片」才允许渲染（§8.3）。
    //
    // 详情结果是 AppState 上的全局字段，用户「返回列表 → 点另一部剧」时，前一个
    // 请求可能还在飞行（本机实测 3.9~7.1s），若直接取 `detailResult.list.first`，
    // 新页面会先套用上一部剧的线路与简介，点播即串剧。这里以请求目标 ID 判归属，
    // 因为站源可能重写返回的 vod_id；不属于本页时退回列表页传入的条目。
    final result = state.detailResult;
    final belongs =
        result != null &&
        result.list.isNotEmpty &&
        state.detailRequestVodId == widget.vod.vodId;
    final vod = belongs ? result.list.first : widget.vod;
    // 原线路 + 换源并入的外部线路（外部恒在后，见 [_linesOf]）。
    // 导航源例外：站源线路不可播放，不进线路条（见 [_playableLines]）。
    final lines = _playableLines(vod);
    _smallNotificationLines =
        lines.length <= 4 && lines.every((line) => line.episodes.length <= 32);
    final explicitPlayId =
        asNonEmptyString(widget.vod.vodPlayId) ??
        asNonEmptyString(vod.vodPlayId);
    if (belongs &&
        !state.detailLinesLoading &&
        explicitPlayId != null &&
        _resolvedExplicitPlayId != explicitPlayId) {
      _resolvedExplicitPlayId = explicitPlayId;
      _explicitEpisodeError = null;
      _explicitEpisode = null;
      _explicitEpisodePending = false;
      _explicitHistoryMatches = false;
      if (lines.isEmpty) {
        _explicitEpisodeError = '指定的剧集不存在：$explicitPlayId（详情没有可播放线路）';
      } else {
        final resolved = resolveExplicitEpisode(
          lines,
          explicitPlayId,
          preferredFlag: _history?.flag,
        );
        if (resolved == null) {
          _explicitEpisodeError = '指定的剧集不存在：$explicitPlayId';
        } else {
          _explicitEpisode = resolved;
          _explicitEpisodePending = true;
          _selectedLineFlag = resolved.line.flag;
          final history = _history;
          _explicitHistoryMatches =
              history != null &&
              matchesExplicitHistoryEpisode(
                historyEpisodeUrl: history.episodeId,
                historyEpisodeName: history.episodeName,
                episodeUrl: resolved.episode.url,
                episodeName: resolved.episode.name,
                matchById: true,
              );
        }
      }
    }
    if (!belongs &&
        !state.detailLinesLoading &&
        state.detailPhase == LoadPhase.ready &&
        explicitPlayId != null &&
        _resolvedExplicitPlayId != explicitPlayId) {
      _resolvedExplicitPlayId = explicitPlayId;
      _explicitEpisode = null;
      _explicitEpisodePending = false;
      _explicitHistoryMatches = false;
      _explicitEpisodeError = '指定的剧集不存在：$explicitPlayId（详情没有可播放内容）';
    }
    if (_explicitEpisodeError != null) {
      _markFirstDetailFrame(state.detailPhase, lines.length);
      return EmptyState(
        icon: Icons.error_outline,
        title: _explicitEpisodeError!,
      );
    }
    _notificationLines = _smallNotificationLines ? lines : const [];
    final notificationInputs = _sourceOnlyInputs(vod);
    _sourceOnlyNotificationInputs = notificationInputs == null
        ? null
        : DetailValueSnapshot.captureIfSmall(notificationInputs);
    // 「本片没有可播放线路」时的 TMDB 卡片：先按代际触发一次全季聚合，
    // 聚合未落地之前**只转圈**——否则会先闪一帧「没有可播放的剧集」假空态，
    // 再跳成卡片。聚合落地（成功或全部季失败）后才决定铺卡片还是退回文字分支。
    final noLineTmdb = _ownedTmdb;
    final noLineMode =
        !_navSourceMode &&
        lines.isEmpty &&
        noLineTmdb != null &&
        noLineTmdb.hasMatch;
    final noLineAggregating =
        noLineMode &&
        noLineTmdb.episodesBySeason.isEmpty &&
        noLineTmdb.seasonEpisodeCounts.isNotEmpty &&
        _aggregateSettledKey != _aggregateKey(noLineTmdb);
    if (noLineAggregating) {
      _ensureAllSeasonEpisodes(noLineTmdb, allowAnySource: true);
    }
    final noLineEpisodes = noLineMode && !noLineAggregating
        ? _allSeasonEpisodes(noLineTmdb)
        : const <TmdbEpisode>[];
    // 详情到达后自动切到历史线路（`docs/phase6/design/02` §4、§4.1）。
    //
    // 为什么在 build 里而不是 initState：详情请求在页面挂载后才完成，
    // initState 时 lines 还是残缺的。
    //
    // **必须等 `belongs` 为真**（= 本页的详情结果已到达），不能只看
    // `lines.isNotEmpty`：后者在详情未到达时可能是**列表页传入条目的残缺线路**，
    // 在残缺集合上解析会得出错误线路（§2.1 第二级的"唯一命中"在集合变小时
    // 可能假唯一），而且 `_selectedLineFlag` 一旦写入就**永久锁死**
    // （下面 `isEmpty` 守卫会让真详情到达后不再重解析）。
    //
    // 分集完整命中决定能否续播；集入口失效不应阻止恢复仍存在的历史线路。
    // 用户手动切过线路后，历史不得把选择抢回去。
    if (belongs &&
        !_navigationDefaultAvailable &&
        !state.detailLinesLoading &&
        lines.isNotEmpty &&
        _selectedLineFlag.isEmpty) {
      // 自动选线路**只认本站记录**（改造前的语义）：跨源目标映射到的是当前
      // 线路，拿它选线路会把 `_selectedLineFlag` 钉死在首条线路上并永久锁死
      // （下面的 `isEmpty` 守卫让真详情到达后不再重解析）。
      final target = _ownResumeTarget(lines);
      final historyFlag = _history?.flag ?? '';
      final historyEpisodeId = _history?.episodeId ?? '';
      final byFlag = historyFlag.isEmpty
          ? null
          : lines
                .where(
                  (line) =>
                      line.flag == historyFlag ||
                      line.playbackFlag == historyFlag,
                )
                .toList();
      // 多条线路可能共用同一个 `playbackFlag`（同一个解析源），这时只按 flag
      // 取 `firstOrNull` 会把用户送到列表里的第一条线路。用历史里的集入口在
      // 候选里精确定位用户真正播过的那条（见 [pickHistoryLine]）。
      final historyLine = byFlag == null
          ? null
          : pickHistoryLine(
              candidates: byFlag,
              historyEpisodeId: historyEpisodeId,
            );
      final initialFlag = target.matched ? target.flag : historyLine?.flag;
      if (initialFlag != null) {
        _selectedLineFlag = initialFlag;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          state.tmdb.selectLine(initialFlag);
          unawaited(state.reloadTmdb());
        });
      }
    }
    final loading = state.detailPhase == LoadPhase.loading;
    // 只预览已经返回的真实分集，不把季集数占位或上一部作品当作可播线路。
    final previewEpisodes =
        (loading || _matchingRecommendation) &&
        noLineEpisodes.isNotEmpty &&
        noLineTmdb!.episodesBySeason.isNotEmpty;
    final tmdb = state.tmdb;
    // 归属门：保留的 TMDB 数据不属于本页影片时，整块 TMDB 渲染按「无 TMDB」降级
    // （上一部剧的海报/标题/演职人员绝不能出现在本页，哪怕只有一帧）。
    final owned = _tmdbOwnsThisPage;
    // 展示规则只读取原始资源，不能把 TMDB enrich 的结果当作爬虫字段。
    final display = vod;
    // TMDB 展示模型（海报/背景/类型/时长/季集数/演职人员…）。
    final tmdbData = owned ? _dataOf(tmdb) : null;
    // 头部数据：未匹配 TMDB 时回退到来源海报，保证头部不空白。
    //
    // 提成局部变量是因为**页面级背景**要用同一份。两处各算一次的话，
    // 回退分支可能得出不同结果（背景与头部的图不一致）。
    final ratingRequest = DetailRatingRules.fromDetailMap(
      tmdb.detail,
      tmdbId: tmdb.identity?.tmdbId ?? 0,
      title: display.vodName,
      mediaType: tmdb.identity?.mediaType ?? TmdbMediaType.movie,
      fallbackTitle: vod.vodName,
    );
    // 评分要真的查外部站点：没有 TMDB 详情时整块不渲染（与安卓同一闸门），
    // 因此也不必为它发请求。
    final ratings = owned && tmdb.detail != null
        ? _syncRatings(ratingRequest)
        : const DetailRatings();
    _measureEntryWork(DetailEntryWork.externalPrepare, () {
      // 卡片与命中后的站源是同一作品。外部解析沿用首帧输入，不因 TMDB
      // 加载阶段或线路变化而清空、重发；字段投影仍实时使用站源和 TMDB。
      final card = widget.vod.recommendation;
      final pinned = state.metaOverrides.of(vod.vodId);
      final match = owned ? tmdb.matchResult : null;
      final useCard = card != null && pinned == null &&
          !(match is TmdbMatchHit && match.record.isManual);
      final metadataVod = useCard ? _recommendationMetadata! : vod;
      _ensureExternalMeta(metadataVod, owned && !useCard ? tmdb : null);
      _ensureComments(metadataVod);
      _ensureRatings(metadataVod);
      _ensureVideos(metadataVod);
    });
    // 评分行站名固定：管线分替换老链路的同位值（[_chipsRatings]），只有评分行
    // 装不下的来源（Bangumi 等）才在后面追加——同一个站名不允许出现两次。
    final ratingRule = state.metaPipeline.ruleOf(MetaField.rating);
    final ratingOrder = _ratingSourceOrder(ratingRule);
    final ratingChips = _chipsRatings(ratings);
    final renderedRatingSources = {
      for (final entry in ratingChips.entries) entry.source,
    };
    // 注意：TMDB 有数据时**也要**保留 external —— 聚合字段（剧照）还要并进来。
    // 之前这里 `&& tmdbData == null` 让合并永远不会发生（用户反馈 2026-11-18：
    // 「照片貌似只看到了 TMDB 的」）。
    final external = state.externalMetaEnabled ? _externalMeta : null;
    final externalRatingSource = external?.identity.kind;
    // TMDB 已匹配时，**聚合字段**（剧照）仍要并进来：TMDB 只有自己的剧照，
    // 豆瓣那 24 张不能因为「主来源是 TMDB」就被丢掉。
    final mergedData = tmdbData != null && external != null
        ? _mergeAggregates(tmdbData, external.data)
        : tmdbData;
    final fields = state.externalMetaEnabled ? _externalFields : null;
    final headerData = _measureEntryWork(
      DetailEntryWork.externalPrepare,
      () => SourceMetaResolver.resolve(
        pipeline:
            fields?.effectivePipeline(state.metaPipeline) ?? state.metaPipeline,
        source: vod,
        tmdb: mergedData,
        providers: fields?.providers ?? const {},
        primary: external?.data,
      ),
    );
    _traceMetaPhotos(tmdbData, external, mergedData, headerData);
    _markFirstDetailFrame(state.detailPhase, lines.length);

    // Lift recovery only when settled metadata supplies no artwork candidates.
    // A pending or failed image decode must not affect layout.
    final compactWithoutArtwork =
        lines.isEmpty &&
        !_navSourceMode &&
        !_navSourceFallback &&
        belongs &&
        state.detailPhase == LoadPhase.ready &&
        (!state.tmdbConfig.isReady ||
            (owned &&
                tmdb.phase != TmdbLoadPhase.idle &&
                tmdb.phase != TmdbLoadPhase.loading)) &&
        (!state.externalMetaEnabled || fields != null) &&
        headerData.backdropUrls.isEmpty &&
        (headerData.posterUrl ?? '').trim().isEmpty &&
        !headerData.posterUrls.any((url) => url.trim().isNotEmpty);
    _backdropReadiness.resetFor(headerData.backdropUrls);
    final actions = <Widget>[
      if (_matchingRecommendation)
        Padding(
          key: const ValueKey('async-action-feedback'),
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
          child: Center(
            child: Semantics(
              label: '正在查找片源',
              excludeSemantics: true,
              liveRegion: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LoadingBlock(size: 16, center: false),
                  if (MediaQuery.sizeOf(context).width >= 600) ...[
                    const SizedBox(width: AppSpace.sm),
                    Text('正在查找片源', style: Theme.of(context).textTheme.bodySmall),
                  ],
                ],
              ),
            ),
          ),
        ),
      // 合成条目没有站源身份：收藏/追番都以 `vodId` 为键，写进去只会得到一条
      // 点不开的空记录，因此回退页不给这两个入口（换源后落在真实条目上的页面照旧）。
      if (!_navSourceFallback)
        IconButton(
          tooltip:
              _measureEntryWork(
                DetailEntryWork.favoriteRead,
                () => state.isFavorite(kind: 'vod', targetId: vod.vodId),
              )
              ? '取消收藏'
              : '收藏该影片',
          onPressed: () => state.toggleFavorite(
            kind: 'vod',
            targetId: vod.vodId,
            title: vod.vodName,
            subtitle: vod.vodRemarks,
            // 海报取 hero 用的那份（TMDB 补位后），收藏卡片才能和详情页对上。
            vodPic: display.vodPic ?? '',
          ),
          icon: Icon(
            _measureEntryWork(
                  DetailEntryWork.favoriteRead,
                  () => state.isFavorite(kind: 'vod', targetId: vod.vodId),
                )
                ? Icons.bookmark
                : Icons.bookmark_border,
          ),
        ),
      Builder(
        builder: (context) {
          // 同上：合成条目没有站源身份，追番记录只会是一条点不开的空数据。
          if (_navSourceFallback) return const SizedBox.shrink();
          final site = state.selectedSite;
          if (site == null) return const SizedBox.shrink();
          final existing = _measureEntryWork(
            DetailEntryWork.favoriteRead,
            () => state.followingForVod(siteKey: site.key, vodId: vod.vodId),
          );
          final followed = existing != null;
          return IconButton(
            key: const ValueKey('detail-follow'),
            tooltip: followed ? '取消追剧' : '追剧',
            onPressed: () {
              if (followed) {
                unawaited(state.unfollowFollowing(existing));
                showToast('已取消追剧', kind: ToastKind.success);
                return;
              }
              final line = lines.isEmpty ? null : _activeLine(lines);
              state.followFromDetail(
                site: site,
                vod: vod,
                flag: line?.flag ?? '',
                sourceFlag: line?.sourceFlag ?? line?.playbackFlag ?? '',
                releasedEpisode: line?.episodes.length ?? 0,
              );
              showToast('已加入追剧', kind: ToastKind.success);
            },
            icon: Icon(followed ? Icons.star : Icons.star_border),
          );
        },
      ),
      IconButton(
        tooltip: '刷新详情',
        onPressed: () {
          _refreshExternalMeta();
          unawaited(_loadPageDetail());
        },
        icon: const Icon(Icons.refresh),
      ),
    ];

    Widget buildScrollView() {
      final projection = !_navSourceMode && lines.isNotEmpty
          ? _projectEpisodes(vod, lines)
          : null;
      final leadingContent = <Widget>[];
      final episodeSlivers = <Widget>[];
      if (owned) {
        leadingContent.add(
          TmdbStatusBar(
            state: tmdb,
            allSeasons: _navSourceMode,
            onConfigure: _openTmdbSettings,
            onMatch: _openMatchDialog,
            onRematch: _openMatchDialog,
            onSelectSeason: _openSeasonDialog,
            onRetry: () => state.reloadTmdb(),
          ),
        );
      }
      leadingContent.add(SizedBox(height: owned ? AppSpace.lg : AppSpace.xl));
      if (_navigationDefaultAvailable) {
        leadingContent.add(_buildNavigationDiscoveryStatus(lines));
      }
      if (_navigationDefaultAvailable && lines.isNotEmpty) {
        leadingContent.add(_buildNavigationLineSelector(lines));
      }
      if (previewEpisodes ||
          (lines.isEmpty && widget.recommendation != null &&
              (_matchingRecommendation || (loading && !_navSourceFallback)))) {
        if (!_matchingRecommendation) {
          leadingContent.add(Text(
            '正在加载播放线路…',
            style: Theme.of(context).textTheme.bodySmall,
          ));
        }
        if (previewEpisodes) {
          episodeSlivers.addAll(
            _buildTmdbOnlyEpisodes(
              context,
              noLineEpisodes,
              base: 'preview',
              onCardTap: null,
            ),
          );
        }
      } else if (_navSourceMode) {
        episodeSlivers.addAll(_buildNavSourceEpisodes(context, _ownedTmdb));
      } else if (noLineAggregating) {
        episodeSlivers.add(
          SliverToBoxAdapter(
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpace.xl),
              child: LoadingBlock(),
            ),
          ),
        );
      } else if (noLineEpisodes.isNotEmpty) {
        episodeSlivers.addAll(_buildNoLineEpisodes(context, noLineEpisodes));
      } else if (lines.isEmpty) {
        episodeSlivers.add(
          SliverToBoxAdapter(
            child: GlassPane(
              blurBackdrop: false,
              padding: const EdgeInsets.all(AppSpace.md),
              child: _buildNoLineEmptyState(context, noLineTmdb),
            ),
          ),
        );
      }

      if (projection != null) {
        if (state.detailLinesLoading) {
          leadingContent.add(
            Padding(
              key: const ValueKey('detail-lines-loading'),
              padding: const EdgeInsets.only(bottom: AppSpace.md),
              child: Row(
                children: [
                  const LoadingBlock(size: 16, center: false),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      '其余线路加载中，已加载剧集可播放',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        if (!_navigationDefaultAvailable) {
          leadingContent.add(
            TmdbLineSelector(
              lines: lines,
              lineRoutes: _displayLineRoutes(vod, lines),
              selectedFlag: _activeLine(lines).flag,
              recentFlag: _ownResumeTarget(lines).matched
                  ? _ownResumeTarget(lines).flag
                  : '',
              episodeCounts: projection.counts,
              onChanged: (line) => _selectLine(line, lines),
              externalOrigins: {
                for (final entry in _externalRoutes.entries)
                  entry.key: entry.value.siteName,
              },
              externalStatus: _externalStatus,
              onSwapSource: _openSourceSwap,
            ),
          );
        }
        final sourceLine = _activeLine(lines);
        final target = _resolveDetailHistory(widget.vod, lines).target;
        final sourceIndices =
            projection.lines[lines.indexOf(sourceLine)].sourceIndices;
        final recentIndex = _recentRenderedIndexFor(
          target,
          lines,
          sourceLine,
          sourceIndices,
        );
        final sourceIndex = recentIndex < 0
            ? sourceIndices.firstOrNull
            : sourceIndices[recentIndex];
        final sourceEpisode = sourceIndex == null
            ? null
            : sourceLine.episodes[sourceIndex];
        final sourceSpecs = parseSourceMediaSpecs([
          sourceEpisode?.name,
          mediaSpecFilename(sourceEpisode?.url),
          sourceLine.displayName,
          sourceLine.sourceFlag,
          if (!_externalRoutes.containsKey(sourceLine.flag)) ...[
            vod.vodRemarks,
            vod.vodName,
          ],
        ]);
        if (sourceSpecs.isNotEmpty) {
          leadingContent.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
              child: MediaSpecBadges(source: sourceSpecs),
            ),
          );
        }
        if (_externalLines.isNotEmpty) {
          leadingContent.add(
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs, bottom: 10),
                child: TextButton(
                  key: const ValueKey('detail-clear-external'),
                  onPressed: _clearExternalLines,
                  child: const Text('清空外部线路'),
                ),
              ),
            ),
          );
        }
        episodeSlivers.addAll(
          _buildEpisodeSlivers(context, vod, lines, projection),
        );
      }
      final trailingContent = <Widget>[
        ..._buildTmdbBlocks(context, tmdb, headerData),
        _buildExternalComments(context),
        _buildRecommendationBottom(vod),
        if (owned && tmdb.detail != null)
          DetailRatingsSection(
            request: ratingRequest,
            ratings: ratings,
            sourceOrder: ratingOrder,
            onOpen: state.openExternalUrl,
            onCopy: copyToClipboard,
            keyPrefix: 'detail-ratings',
          ),
      ];

      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: TmdbDetailHeader(
              paintImage: false,
              compactWithoutArtwork: compactWithoutArtwork,
              data: headerData,
              platformLabel: playbackPlatformLabel(
                networks: headerData.networks,
              ),
              heroOverview: headerData.overview,
              ratingTags: Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  if (tmdbData != null)
                    DetailRatingTags(
                      ratings: ratingChips,
                      tmdbRating: headerData.rating,
                      sourceOrder: ratingOrder,
                      mode: ratingRule.mode,
                    )
                  else if (external != null && headerData.rating > 0)
                    TagChip(
                      keyValue: 'detail-external-rating',
                      label: headerData.ratingLabel,
                      icon: Icons.star,
                      emphasized: true,
                    ),
                  for (final entry in _extraRatings.entries)
                    if (externalRatingSource != entry.key &&
                        !renderedRatingSources.contains(
                          _ratingSourceOf(entry.key),
                        ) &&
                        !(ratingRule.mode == MetaFieldMode.priority &&
                            (tmdbData != null
                                ? DetailRatingTags.hasVisibleScore(
                                    ratings: ratingChips,
                                    tmdbRating: headerData.rating,
                                    sourceOrder: ratingOrder,
                                  )
                                : (external != null && headerData.rating > 0))))
                      TagChip(
                        keyValue: 'detail-pipeline-rating-${entry.key.key}',
                        label:
                            '${entry.key.label} ${entry.value.toStringAsFixed(1)}',
                        icon: Icons.star,
                        emphasized: true,
                      ),
                ],
              ),
              heroActions: _navSourceMode || lines.isEmpty
                  ? (!_matchingRecommendation && _navSourceMode &&
                            _navigationMode != NavigationPlaybackMode.legacy
                        ? FilledButton.icon(
                            key: const ValueKey('detail-navigation-play'),
                            onPressed: () => _playNavigation(
                              isMovie: owned && tmdb.identity?.isMovie == true,
                            ),
                            icon: const Icon(Icons.play_arrow),
                            label: Text(_navigationActionLabel),
                          )
                        : null)
                  : Builder(
                      key: const ValueKey('detail-hero-play-presentation'),
                      builder: (context) {
                        final copy = _heroPlayCopy(lines, vod, projection);
                        final button = FilledButton.icon(
                          key: const ValueKey('detail-hero-play'),
                          onPressed: () => _playFromHero(vod, lines),
                          icon: const Icon(Icons.play_arrow),
                          label: Text(copy.label),
                        );
                        return copy.tooltip == copy.label
                            ? button
                            : Tooltip(
                                key: const ValueKey('detail-hero-play-tooltip'),
                                message: copy.tooltip,
                                child: button,
                              );
                      },
                    ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: leadingContent,
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverMainAxisGroup(slivers: episodeSlivers),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: trailingContent,
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: ShellNavigationPage.bottomInsetOf(context),
            ),
            sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
          ),
        ],
      );
    }

    return ShellNavigationPage(
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: PreferredSize(
          preferredSize: Size.fromHeight(
            AppBarTheme.of(context).toolbarHeight ?? kToolbarHeight,
          ),
          child: ValueListenableBuilder<bool>(
            valueListenable: _backdropReadiness,
            builder: (context, hasBackdrop, _) {
              final theme = Theme.of(context);
              final hasAppArtwork =
                  context.findAncestorWidgetOfExactType<WallpaperBackdrop>() !=
                  null;
              return Theme(
                data: hasBackdrop ? glassChromeControlTheme(theme) : theme,
                child: AppBar(
                  backgroundColor: hasBackdrop || hasAppArtwork
                      ? Colors.transparent
                      : theme.colorScheme.surface,
                  surfaceTintColor: Colors.transparent,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  flexibleSpace: hasBackdrop || hasAppArtwork
                      ? const IgnorePointer(
                          child: SizedBox.expand(
                            child: BackdropScrim(
                              kind: BackdropScrimKind.toolbar,
                            ),
                          ),
                        )
                      : null,
                  title: Text(headerData.title),
                  leading: IconButton(
                    tooltip: '返回',
                    onPressed: _closeDetail,
                    icon: const Icon(Icons.arrow_back),
                  ),
                  actions: actions,
                ),
              );
            },
          ),
        ),
        body: Stack(
          children: [
            // 页面级**固定**背景（用户反馈 2026-10-13：「后续内容也应该显示在图片上」）。
            //
            // 为什么放在这里而不是头部里：`Positioned.fill` **脱离滚动**，所以
            // 整页内容都浮在图上；图片不会随内容滚走、下半页也不会变回纯色。
            // 头部因此不再自己画图（`paintImage: false`）。
            Positioned.fill(
              child: TmdbDetailBackdrop(
                urls: headerData.backdropUrls,
                readiness: _backdropReadiness,
              ),
            ),
            if (loading && lines.isEmpty && widget.recommendation == null &&
                !previewEpisodes)
              const Positioned.fill(child: Center(child: LoadingBlock()))
            else
              buildScrollView(),
          ],
        ),
      ),
    );
  }

  /// 线路已经在详情加载阶段展开，详情页只负责标准线路渲染。

  /// 剧照墙 / 演职人员 / 相关推荐 / 相关视频（`04` §3.1 ⑥–⑨）。
  ///
  /// 全部**可点击**（用户反馈：之前点击无效）：
  /// - 剧照 → 大图查看器（可翻页）；
  /// - 演职人员 → 人物页（简介/照片/作品）；
  /// - 相关推荐 → 该作品的 TMDB 详情页；
  /// - 相关视频 → 浏览器打开 / 复制链接。
  List<Widget> _buildTmdbBlocks(
    BuildContext context,
    TmdbState tmdb,
    TmdbDetailData fallback,
  ) {
    final matched = _dataOf(_ownedTmdb);
    final external = matched == null && widget.state.externalMetaEnabled
        ? _externalMeta
        : null;
    final data = fallback;
    final sourceOnly = matched == null && external == null;
    return [
      // 不发丝线（2026-11-12 用户反馈）：那条线让「选集」与「剧照」之间像被
      // 撕开了一道。区块间隔全部由 `SectionHeader` 的上 24 承担。
      if (external != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('detail-external-meta-source'),
            onPressed: () =>
                widget.state.openExternalUrl(external.identity.url),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text('资料来源：${external.sourceLabel}'),
          ),
        ),
      TmdbDetailSections(
        data: data,
        // 新的底部推荐行接管"猜你喜欢 / 个性推荐"，旧的"相关推荐"海报墙
        // 不再重复渲染（同一批作品在页面上只出现一次）。
        recommendations: const [],
        videos: _relatedVideos,
        onPersonTap: sourceOnly ? null : _openPerson,
        prefixCastCharacters: matched != null,
        onRecommendationTap: _openItemDetail,
        onOpenVideo: widget.state.openExternalUrl,
        onCopyVideo: copyToClipboard,
      ),
    ];
  }

  /// 本页短评是否来自多个来源（决定徽标放标题行还是逐条放）。
  bool get _mixedCommentSources {
    final sources = _externalComments.comments.map((c) => c.source).toSet();
    return sources.length > 1;
  }

  /// 追加下一页短评。
  Future<void> _loadMoreComments() async {
    final query = _commentsQuery;
    if (query == null ||
        _externalCommentsLoading ||
        !_externalComments.hasMore) {
      return;
    }
    final generation = _commentsGeneration;
    setState(() => _externalCommentsLoading = true);
    final page = await widget.state.externalMetaService.commentsByTitle(
      query,
      offset: _externalComments.nextOffset,
    );
    if (!mounted || generation != _commentsGeneration) return;
    setState(() {
      _externalCommentsLoading = false;
      _externalComments = ExternalCommentPage(
        comments: [..._externalComments.comments, ...page.comments],
        total: page.total,
        hasMore: page.hasMore,
        nextOffset: page.nextOffset,
      );
    });
  }

  /// 外部评论区：短评 / 影评两个标签。
  ///
  /// 设计取舍（用户要求「支持多来源、尽可能多、可分页」）：
  /// - 每条带来源徽标，来源由模型决定，UI 不认具体站点；
  /// - 只显示文字/作者/评分/有用数，**不参与任何评分统计**；
  /// - 短评与影评都是 **5 条一页**（同一套节奏），「加载更多」按来源继续翻页。
  ///
  /// 为什么分成两个标签而不是混排：短评是「一眼扫口碑」，影评是「主动读长文」。
  /// 两类内容放在一条流里，短的会淹没长的，长的会打断扫读节奏。
  ///
  /// 渲染搬到 [ExternalCommentsSection] / [ExternalReviewsSection]：页面这里
  /// 只负责状态与切换。
  Widget _buildExternalComments(BuildContext context) {
    final hasComments = !_externalComments.isEmpty;
    final hasReviews = !_externalReviews.isEmpty || _externalReviewsFailed;
    // 两边都空且影评没在加载：整块不渲染，不留空白带（沿用短评原有取舍）。
    if (!hasComments && !hasReviews && !_externalReviewsLoading) {
      return const SizedBox.shrink();
    }
    return Column(
      key: const ValueKey('detail-comments-area'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: AppSpace.md,
            right: AppSpace.md,
            top: AppSpace.md,
          ),
          child: SegmentedButton<int>(
            key: const ValueKey('detail-comments-tabs'),
            segments: [
              // 标签只写类名，不重复条数：区块标题里已经写着「短评（2/413365）」，
              // 同一信息说两遍会让两处数字看起来像在互相矛盾。
              const ButtonSegment(value: 0, label: Text('短评')),
              const ButtonSegment(value: 1, label: Text('影评')),
            ],
            selected: {_commentsTab},
            showSelectedIcon: false,
            onSelectionChanged: (value) {
              final next = value.first;
              if (next == _commentsTab) return;
              setState(() => _commentsTab = next);
              // 首次切到影评才请求（_ensureReviews 自带去重）。
              if (next == 1) _ensureReviews();
            },
          ),
        ),
        if (_commentsTab == 0)
          ExternalCommentsSection(
            page: _externalComments,
            mixedSources: _mixedCommentSources,
            loadingMore: _externalCommentsLoading,
            onLoadMore: _loadMoreComments,
          )
        else
          _buildReviews(context),
      ],
    );
  }

  Widget _buildReviews(BuildContext context) {
    if (_externalReviewsLoading && _externalReviews.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Row(
          key: const ValueKey('detail-reviews-loading'),
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: AppSpace.sm),
            Text('正在加载影评…', style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      );
    }
    return ExternalReviewsSection(
      page: _externalReviews,
      loadingMore: _externalReviewsLoadingMore,
      onLoadMore: _loadMoreReviews,
      onOpen: _openReview,
      onOpenUrl: (url) => unawaited(widget.state.openExternalUrl(url)),
      failed: _externalReviewsFailed,
      onRetry: () => _ensureReviews(force: true),
    );
  }

  /// 影评按需加载：切到标签或点「重试」时才发请求。
  void _ensureReviews({bool force = false}) {
    if (_reviewsRequested && !force) return;
    final rule = widget.state.metaPipeline.ruleOf(MetaField.comments);
    final query = _commentsQuery;
    if (!widget.state.externalMetaEnabled ||
        !rule.order.contains(MetaSourceKind.douban) ||
        query == null) {
      return;
    }
    _reviewsRequested = true;
    final generation = ++_reviewsGeneration;
    setState(() {
      _externalReviewsLoading = true;
      _externalReviewsFailed = false;
    });
    unawaited(() async {
      final page = await widget.state.externalMetaService.reviewsByTitle(query);
      if (!mounted || generation != _reviewsGeneration) return;
      setState(() {
        _externalReviewsLoading = false;
        _externalReviews = page;
        // 空结果 + total=0 分不清「这部片没有影评」和「接口降级/限流」（豆瓣超限时
        // 正是这么返回）。按失败处理：给用户重试，而不是把一次故障写成作品事实。
        _externalReviewsFailed = page.isEmpty && page.total == 0;
      });
    }());
  }

  Future<void> _loadMoreReviews() async {
    final query = _commentsQuery;
    if (query == null ||
        _externalReviewsLoadingMore ||
        !_externalReviews.hasMore) {
      return;
    }
    final generation = _reviewsGeneration;
    setState(() => _externalReviewsLoadingMore = true);
    final page = await widget.state.externalMetaService.reviewsByTitle(
      query,
      offset: _externalReviews.nextOffset,
    );
    if (!mounted || generation != _reviewsGeneration) return;
    setState(() {
      _externalReviewsLoadingMore = false;
      _externalReviews = ExternalReviewPage(
        reviews: [..._externalReviews.reviews, ...page.reviews],
        total: page.total > 0 ? page.total : _externalReviews.total,
        hasMore: page.hasMore,
        nextOffset: page.nextOffset,
      );
    });
  }

  /// 打开一篇影评的全文。正文是另一次请求，失败只影响这个弹窗。
  void _openReview(ExternalReview review) {
    showDialog<void>(
      context: context,
      builder: (context) => ExternalReviewReader(
        review: review,
        load: () =>
            widget.state.externalMetaService.reviewParagraphs(review.id),
        onOpenUrl: (url) => unawaited(widget.state.openExternalUrl(url)),
      ),
    );
  }

  /// 底部推荐行（猜你喜欢 / 个性推荐·TMDB / 个性推荐·豆瓣）。
  ///
  /// 三行各自独立加载、各自失败，因此这里**不**复用 `_buildTmdbBlocks` 的
  /// "TMDB 归属门"：没有 TMDB 匹配或未配置凭据时，豆瓣行与按标题搜索仍然可用。
  /// `sourceOnly` 只表达"站源禁用了 TMDB 富集"，此时仅"猜你喜欢"用详情内嵌
  /// 的 recommendations/similar，不额外打分页网络请求。
  Widget _buildRecommendationBottom(Vod vod) {
    final owned = _tmdbOwnsThisPage ? widget.state.tmdb : null;
    final site = _pageSite;
    final item = owned?.item;
    return DetailRecommendations(
      dependencies: widget.state.recommendationDependencies,
      current: widget.state.recommendationSeedForVod(
        vod,
        site: site,
        tmdbItem: item,
      ),
      embeddedRelated:
          vod.extra.containsKey('recommendations') ||
          vod.extra.containsKey('similar'),
      // 来源详情内嵌的 recommendations/similar 优先（`sourceOnly` 下唯一的数据源），
      // 没有内嵌 payload 时退回 TMDB 原始详情。
      detail:
          (vod.extra.containsKey('recommendations') ||
              vod.extra.containsKey('similar'))
          ? vod.extra
          : owned?.detail,
      sourceOnly:
          site != null &&
          !widget.state.tmdbConfig.isSiteEnabled(site.key, site.name),
      onOpenItem: _openRecommendationOnSelectedSite,
      onSearchTitle: _searchRecommendationTitle,
      // AI 推荐行排在底部推荐区的最下方，与上面三行同一套卡片与点击去向；
      // 未配置 AI 时区块自身返回 SizedBox.shrink()，不占位也不请求。
      trailing: AiRecommendationSection(
        framed: false,
        state: widget.state,
        seedTitle: vod.vodName,
        onOpenItem: _openRecommendationOnSelectedSite,
        onSearchTitle: _searchRecommendationTitle,
      ),
    );
  }

  /// 无可用站源条目或作品身份时保留标题搜索。
  void _searchRecommendationTitle(String title) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchRoutePage(
          title: '搜索站源',
          child: SearchPage(state: widget.state, initialKeyword: title),
        ),
      ),
    );
  }

  /// 等待上一条详情恢复后，交给首页与人物作品共用的推荐入口。
  void _openRecommendation(TmdbItem item, {required Site? site}) {
    final feedback = AsyncActionFeedback.begin(context, '正在查找详情：${item.title}');
    if (feedback == null) return;
    unawaited(
      _navigateRecommendation(
        item,
        site: site,
        actionContext: context,
        feedback: feedback,
      ),
    );
  }

  /// 纯 TMDB 详情页上的推荐点击：站点是**生效配置的选中站点**。
  ///
  /// 那一页只有 `service/identity` 与若干回调，没有本页的 `_pageSite`，按 brief
  /// 的口径「纯 TMDB 页用 state.selectedSite」。
  void _openRecommendationOnSelectedSite(TmdbItem item) =>
      _openRecommendation(item, site: widget.state.selectedSite);

  Future<void> _navigateRecommendation(
    TmdbItem item, {
    required Site? site,
    required BuildContext actionContext,
    AsyncActionFeedback? feedback,
  }) async {
    try {
      if (!mounted || !actionContext.mounted) return;
      if (_holdingRecommendationDetail) {
        // 上一个推荐详情返回后仍在后台恢复原页；等待恢复完成再继续，
        // 期间保持反馈可见，避免 spinner 收起却什么都没发生。
        final restore = _recommendationRestore;
        if (restore == null) return;
        await restore.future;
        if (!mounted || !actionContext.mounted) return;
        if (ModalRoute.of(actionContext)?.isCurrent == false) return;
      }
      if (feedback != null) {
        if (!feedback.isCurrent) return;
        feedback.dismiss();
        // 路由一旦开始推送，等待过程属于目标页；入口锁不能拖到返回后的
        // 二次详情刷新结束，否则回来立刻点下一张卡片会静默无响应。
        feedback.close();
      }
      await openRecommendationDetail(
        actionContext,
        widget.state,
        item,
        site: site,
        pushDetail: _pushRecommendationDetail,
        showFeedback: feedback != null,
      );
    } finally {
      feedback?.close();
    }
  }

  /// 在子路由存续期间保留当前详情布局，返回时恢复共享详情槽。
  Future<void> _pushRecommendationDetail(Widget detail) async {
    if (_holdingRecommendationDetail) return;
    if (!_observingRecommendationExit) {
      _observingRecommendationExit = true;
      // 路由完成也覆盖 removeRoute；仅靠返回按钮/PopScope 会漏掉待恢复页被移除的情况。
      unawaited(
        ModalRoute.of(context)?.popped.then((_) {
          if (!_holdingRecommendationDetail) return;
          _holdingRecommendationDetail = false;
          final restore = _recommendationRestore;
          _recommendationRestore = null;
          if (restore != null && !restore.isCompleted) restore.complete();
          if (widget.state.detailRequestVodId == widget.vod.vodId) {
            widget.state.clearDetail();
          }
        }),
      );
    }
    _holdingRecommendationDetail = true;
    Completer<void>? restore;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => detail),
      );
      if (!mounted) return;
      restore = Completer<void>();
      _recommendationRestore = restore;
      await _loadPageDetail();
    } finally {
      _recommendationRestore = null;
      _holdingRecommendationDetail = false;
      if (mounted) {
        setState(() {});
      }
      if (restore != null && !restore.isCompleted) restore.complete();
    }
  }

  /// 打开人物页（演职人员点击）。
  void _openPerson(TmdbPerson person) {
    final ref = person.ref;
    final state = widget.state;
    final vod = _currentVod ?? widget.vod;
    final query = _metaQueryOf(vod);
    // TMDB 人物 → 豆瓣人物：在**这部剧的豆瓣演职员表**里按姓名找，
    // 恰好 1 条才采用（宁缺勿错）。同步方法里拿不到豆瓣 cast，因此放在
    // photoLoader 的异步里做——顺带能把相册直接返回给人物页。
    final Future<List<String>> Function()? photoLoader = ref == null
        ? () async {
            final cast = await state.externalMetaService.doubanCastByTitle(
              query,
              0,
            );
            final wanted = normalizeTitle(person.name);
            final hits = <MetaPersonRef>{};
            for (final candidate in cast) {
              final candidateRef = candidate.ref;
              if (candidateRef == null) continue;
              if (normalizeTitle(candidate.name) != wanted) continue;
              hits.add(candidateRef);
            }
            final names = cast.take(10).map((p) => p.name).join('/');
            if (hits.length != 1) {
              state.log.info(
                '人物页来源：TMDB personId=${person.personId}；豆瓣对应=无'
                '（命中 ${hits.length} 条）；豆瓣演员表=${names.isEmpty ? '空' : names}',
                scope: 'metadata',
              );
              return const <String>[];
            }
            state.log.info(
              '人物页来源：TMDB personId=${person.personId}；豆瓣对应=${hits.first.key}',
              scope: 'metadata',
            );
            final twin = await state.externalMetaService.person(hits.first);
            return twin?.photos ?? const <String>[];
          }
        : null;
    state.log.info(
      ref == null
          ? '人物页来源：TMDB personId=${person.personId}（照片取自 TMDB 资料）'
          : '人物页来源：${ref.key}（照片取自主来源，TMDB 需经人物级映射）',
      scope: 'metadata',
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TmdbPersonPage(
          service: state.tmdbService,
          person: person,
          onOpenItemAsync: (actionContext, item) =>
              _openPersonWorkDetail(actionContext, item),
          onSearchTitle: _searchRecommendationTitle,
          externalLoader: ref == null ? null : state.externalMetaService.person,
          photoLoader: photoLoader,
        ),
      ),
    );
  }

  Future<void> _openPersonWorkDetail(
    BuildContext actionContext,
    TmdbItem item,
  ) => _navigateRecommendation(
    item,
    site: widget.state.selectedSite,
    actionContext: actionContext,
  );

  /// 站源剧集里的相关推荐与人物作品也走当前选中站点。
  void _openItemDetail(TmdbItem item) =>
      _openRecommendationOnSelectedSite(item);

  /// 当前线路（未选定时取第一条）。
  ///
  /// 必须先于任何渲染使用：线路决定「用哪条线路的集 + 哪个季度解析结果」。
  VodPlayLine _activeLine(List<VodPlayLine> lines) {
    for (final line in lines) {
      if (line.flag == _selectedLineFlag) return line;
    }
    return lines.first;
  }

  /// 切换线路（`04` §4.3：切换线路必须重新解析该线路的可播放季度）。
  ///
  /// 必须把**当前季度作为意图**传给状态层：新线路可能没有当前季度的集
  /// （例如「线路一 S1+S2」切到「只有 S2 的线路二」），不给意图就会回落到
  /// 默认季（S1），线路二在 S1 下一集都没有 → 剧集区空白。
  void _selectLine(
    VodPlayLine line,
    List<VodPlayLine> lines, {
    bool reloadTmdb = true,
  }) {
    if (!_navSourceMode &&
        line.flag == _activeLine(lines).flag &&
        (!widget.state.detailLinesLoading || _selectedLineFlag == line.flag)) {
      if (_allShareRange != null) {
        setState(() {
          _allShareRange = null;
          _episodeSelectionEpoch++;
        });
      }
      return;
    }
    // 归属门：不属于本页影片的 TMDB 数据不参与切线路（否则会把上一部剧的季号
    // 当成「当前季度意图」带进新线路解析）。
    final tmdb = _ownedTmdb;
    final preferred = tmdb?.selectedSeason ?? -1;
    final vod = _currentVod;
    final seasonSourceScope = vod == null
        ? null
        : _seasonSourceScopeForLine(line, vod);
    setState(() {
      _selectedLineFlag = line.flag;
      _allShareRange = null;
      _episodeSelectionEpoch++;
      _manualRange = false;
    });
    tmdb?.selectLine(
      line.flag,
      preferredSeason: preferred,
      seasonSourceScope: seasonSourceScope,
    );
    if (reloadTmdb) {
      unawaited(_reloadTmdbForActiveLine(selectedLineFlag: line.flag));
    }
  }

  TmdbSeasonSourceScope _seasonSourceScopeForLine(VodPlayLine line, Vod vod) {
    final route = _externalRoutes[line.flag];
    return TmdbSeasonSourceScope(
      siteKey: route?.siteKey ?? _pageSite?.key ?? '',
      vodId: route?.vodId ?? vod.vodId,
      sourceTitle: vod.vodName,
    );
  }

  Future<void> _reloadTmdbForActiveLine({String? selectedLineFlag}) async {
    final vod = _currentVod;
    if (vod == null) {
      await widget.state.reloadTmdb();
      return;
    }
    final lines = _playableLines(vod);
    final line = lines.isEmpty
        ? null
        : lines.firstWhere(
            (candidate) => candidate.flag == selectedLineFlag,
            orElse: () => _activeLine(lines),
          );
    await widget.state.reloadTmdb(
      lines: lines,
      selectedLineFlag: line?.flag,
      seasonSourceScope: line == null
          ? null
          : _seasonSourceScopeForLine(line, vod),
    );
  }

  int _aiSelectedSeason = -1;

  _RenderedEpisodeLine _renderEpisodeLine(
    Vod vod,
    VodPlayLine rawLine, {
    required bool active,
  }) {
    final tmdb = _ownedTmdb;
    final bound = widget.state.hasAiMappings(vod, rawLine);
    final fullLine = bound
        ? widget.state.applyAiMappingsToLine(vod, rawLine)
        : rawLine;
    List<VodEpisode> episodes;
    if (bound) {
      episodes = _aiSelectedSeason == -1
          ? fullLine.episodes
          : fullLine.episodes
                .where(
                  (episode) => _aiSelectedSeason == -100
                      ? episode.extra['tmdb_season_number'] == null
                      : episode.extra['tmdb_season_number'] ==
                            _aiSelectedSeason,
                )
                .toList();
    } else if (tmdb == null) {
      episodes = rawLine.episodes;
    } else {
      final enriched = active
          ? tmdb.applyEpisodesToLine(rawLine).line
          : rawLine;
      episodes = !active && tmdb.selectedSeason < 0
          ? rawLine.episodes
          : TmdbEpisodeRenderPolicy.filter(
              episodes: enriched.episodes,
              availableSeasons: active ? tmdb.availableSeasons : const [],
              selectedSeason: tmdb.selectedSeason,
              seasonOf: _seasonOfEpisode,
            );
    }
    return _RenderedEpisodeLine(rawLine, fullLine.episodes, episodes, bound);
  }

  /// 交给播放器的剧集卡片：**每条线路各一份**，按线路展示标识分组。
  ///
  /// 构造规则必须与 [_buildEpisodeSlivers] 里的 `cards` **逐条一致**，否则卡片与集对不上：
  /// - 当前线路取 `_renderEpisodeLine`（当前季度过滤后的渲染集）；
  /// - 尊重页面的倒序开关（用户看到的第 0 张必须就是播放器里的第 0 张）；
  /// - 自动刮削只认来源集名中明确的单集号，无号条目保留源名。
  ///
  /// 为什么每条线路都算：卡片原先只给「当前选中的线路」，播放器切到别的线路后
  /// `PlaybackRequest.copyWith` 会把旧卡片原样带过——两条线路集数恰好相等时，
  /// 旧线路的剧照会被贴到新线路的集上，长度校验根本查不出来。
  ///
  /// 为什么非当前线路走 `active: false`：季过滤依赖**这条线路自己**的季归属，
  /// 非当前线路不套用当前线路的季过滤结果（`04` §4.3）。
  ///
  /// 但集标题/剧照仍要给：播放器选集面板会预览别的线路，那一屏不能只剩来源集名
  /// （用户反馈 2026-11-22：切到非当前播放线路就看不到正确的 TMDB 图片）。放行条件
  /// 由 `TmdbEpisodeCards.metadataSafeForLine` 判定——这条线路里没有任何一集被明确
  /// 标成别的季才贴当前季的元数据；多季混排的线路宁可不贴，也不串季。
  ///
  /// 没有 TMDB 数据（未匹配/不属于本页影片）时返回空 Map：宁可没有卡片，
  /// 也不得用占位图或假简介冒充（`PRODUCT.md` §Product Principles 第 5 条）。
  Map<String, List<TmdbEpisodeCard>> _episodeCardsByFlag(Vod vod) {
    final tmdb = _ownedTmdb;
    if (tmdb == null) return const {};
    // 用 [_playableLines] 而不是 [_linesOf]：导航源的站源线路不可播放（用户
    // 反馈 2026-10-22），它既不会成为播放目标、也不该出现在播放器的卡片映射里。
    // 若用它，`activeFlag` 会落在站源线路上（`lines.first`），播放器面板据此
    // 判定「当前线路」，与真正播放的那条外部线路不一致。
    final lines = _playableLines(vod);
    if (lines.isEmpty) return const {};
    final activeFlag = _activeLine(lines).flag;
    final seasonNumber = tmdb.selectedSeason >= 0 ? tmdb.selectedSeason : null;
    final cards = <String, List<TmdbEpisodeCard>>{};
    for (final rawLine in lines) {
      final isActive = rawLine.flag == activeFlag;
      final rendered = _renderEpisodeLine(vod, rawLine, active: isActive);
      final episodes = rendered.episodes;
      final ordered = _episodesReversed ? episodes.reversed.toList() : episodes;
      // 季归属门：非当前线路也可能被播放器面板预览，那一屏同样要集标题/剧照；
      // 但只要这条线路里有一集明确属于别的季就不贴，否则会把当前季的 E5 贴成
      // 别季的 E5（串季比没图更糟）。
      final metadataSafe =
          isActive ||
          TmdbEpisodeCards.metadataSafeForLine(
            episodes: episodes,
            selectedSeason: seasonNumber,
            seasonOf: _seasonOfEpisode,
          );
      final autoCards = tmdb.episodeCardsForEpisodes(
        ordered,
        seasonNumber: seasonNumber,
        includeMetadata: metadataSafe,
      );
      cards[rawLine.flag] = rendered.bound
          ? _boundAwareCards(ordered, autoCards)
          : autoCards;
    }
    return cards;
  }

  /// 逐集挑卡片来源：**有显式绑定的集**用绑定元数据，其余集保留自动刮削。
  ///
  /// 为什么不能整条线路二选一：手动匹配通常只覆盖一部分集（用户常见操作是纠正
  /// 某一张卡再往后顺延）。整条线路切到「绑定元数据」分支时，没被锚点覆盖的集
  /// 没有 `tmdb_*` extra，卡片就会退回源名、丢掉剧照/日期/集标题——用户看到的
  /// 正是「匹配第 3 集之后前两集的刮削没了」。
  List<TmdbEpisodeCard> _boundAwareCards(
    List<VodEpisode> episodes,
    List<TmdbEpisodeCard> autoCards,
  ) => [
    for (var i = 0; i < episodes.length; i++)
      episodes[i].extra['episode_identity_confirmed'] == true
          ? _aiEpisodeCard(episodes[i])
          : i < autoCards.length
          ? autoCards[i]
          : _aiEpisodeCard(episodes[i]),
  ];

  TmdbEpisodeCard _aiEpisodeCard(VodEpisode episode) {
    final season = episode.extra['tmdb_season_number'] as int?;
    final number = episode.extra['tmdb_episode_number'] as int?;
    TmdbEpisode? metadata;
    for (final candidate
        in _ownedTmdb?.episodesBySeason[season] ?? const <TmdbEpisode>[]) {
      if (candidate.number == number) {
        metadata = candidate;
        break;
      }
    }
    return TmdbEpisodeCard(
      number: number ?? 0,
      title: metadata?.displayTitle ?? episode.name,
      sourceName: episode.name,
      seasonNumber: season ?? -100,
      date: metadata?.date ?? '',
      overview: metadata?.overview,
      stillUrl: metadata?.stillUrl,
      runtime: metadata?.runtime ?? 0,
      rating: metadata?.voteAverage ?? 0,
    );
  }

  _DetailEpisodeProjection _projectEpisodes(Vod vod, List<VodPlayLine> lines) {
    final state = widget.state;
    final tmdb = _ownedTmdb;
    final active = _activeLine(lines);
    final mappings = [for (final line in lines) state.aiMappingsFor(vod, line)];
    final inputs = <Object?>[
      _pageSourceKey ?? state.activeSourceKey, _pageSite?.key,
      vod.vodId, vod.vodName, state.tmdbConfigId, state.tmdbSiteKeyForAi,
      active.flag,
      _aiSelectedSeason,
      _episodesReversed,
      _episodeAggregateVersions,
      ..._metadataEpisodeInputs(tmdb),
      // Manual spreading and AI validity also use the binding store's season counts.
      if (tmdb == null) ...[
        state.tmdb.seasonEpisodeCounts.length,
        for (final e in state.tmdb.seasonEpisodeCounts.entries)
          (e.key, e.value),
      ],
    ];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final route = _externalRoutes[line.flag];
      final anchors = state.manualEpisodeAnchorsFor(vod, line);
      final ai = mappings[i];
      inputs.add((
        line.flag,
        line.sourceFlag,
        route?.siteKey,
        route?.vodId,
        line.episodes.length,
      ));
      for (final episode in line.episodes) {
        inputs.add((episode.name, episode.url, episode.extra.length));
        if (episode.extra.isNotEmpty) {
          _appendEpisodeValues(inputs, episode.extra);
        }
      }
      inputs.add(anchors.length);
      for (final a in anchors) {
        inputs.add((
          a.sourceIndex,
          a.sourceName,
          a.seasonNumber,
          a.episodeNumber,
          a.spread,
        ));
      }
      if (ai == null) {
        inputs.add(null);
      } else {
        inputs.add((
          ai.status,
          ai.bindings.length,
          ai.skippedSourceIndexes.length,
        ));
        for (final b in ai.bindings) {
          inputs.add((b.sourceIndex, b.seasonNumber, b.episodeNumber));
        }
        inputs.addAll(ai.skippedSourceIndexes);
      }
    }
    return _episodeProjection.resolve(inputs, () {
      final rendered = [
        for (final rawLine in lines)
          _renderEpisodeLine(vod, rawLine, active: rawLine.flag == active.flag),
      ];
      final activeIndex = lines.indexOf(active);
      return _projectActiveLine(
        vod,
        active,
        tmdb,
        rendered,
        activeIndex,
        mappings[activeIndex],
      );
    });
  }

  _DetailEpisodeProjection _projectActiveLine(
    Vod vod,
    VodPlayLine rawLine,
    TmdbState? tmdb,
    List<_RenderedEpisodeLine> rendered,
    int activeIndex,
    AiSeasonBindingsResult? ai,
  ) {
    final line = rendered[activeIndex];
    final episodes = line.episodes;
    final sourceIndices = line.sourceIndices;
    final wholeLine = identical(episodes, line.fullEpisodes);
    final fullGroups = EpisodeAggregation.build(
      line.fullEpisodes,
      scope: rawLine.flag,
      sourceIndices: wholeLine ? sourceIndices : null,
    );
    final sourceGroups = _episodeAggregateVersions
        ? (wholeLine
              ? fullGroups
              : EpisodeAggregation.build(
                  episodes,
                  scope: rawLine.flag,
                  sourceIndices: sourceIndices,
                ))
        : [
            for (var i = 0; i < episodes.length; i++)
              EpisodeGroup(
                key: '${rawLine.flag}:raw:$i',
                seasonNumber: _seasonOfEpisode(episodes[i]),
                episodeNumber: sourceEpisodeNumber(episodes[i].name),
                versions: [
                  EpisodeVersion(
                    episode: episodes[i],
                    sourceIndex: sourceIndices[i],
                    fileSize: EpisodeFileSize.parse(episodes[i].name),
                  ),
                ],
              ),
          ];
    final groups = _episodesReversed
        ? sourceGroups.reversed.toList()
        : sourceGroups;
    final ordered = groups
        .map((group) => group.versions.first.episode)
        .toList();
    final autoCards = tmdb == null
        ? TmdbEpisodeCards.build(
            sourceNames: ordered.map((episode) => episode.name).toList(),
            metadataByNumber: const <int, TmdbEpisode>{},
          )
        : tmdb.episodeCardsForEpisodes(
            ordered,
            seasonNumber: tmdb.selectedSeason >= 0 ? tmdb.selectedSeason : null,
            includeMetadata: true,
          );
    final rawCards = line.bound
        ? _boundAwareCards(ordered, autoCards)
        : autoCards;

    final cards = <TmdbEpisodeCard>[];
    for (var i = 0; i < rawCards.length; i++) {
      final group = groups[i];
      final representative = group.versions.first;
      final sourceIndex = representative.sourceIndex;
      final episode = representative.episode;
      cards.add(_groupCard(rawCards[i], group));
      if (sourceIndex < 0) continue;
      final confirmed =
          line.bound && episode.extra['episode_identity_confirmed'] == true;
      // Reuse the original card when the hero has the same metadata lookup.
      if (!confirmed) {
        if (tmdb == null) continue;
        final season = _seasonOfEpisode(episode);
        if (season >= 0 && season != tmdb.selectedSeason) continue;
      }
      line.heroCardsBySourceIndex[sourceIndex] = rawCards[i];
    }
    // 集级手动匹配：卡面标记、摘要行与卡片菜单（`docs/superpowers/specs/
    // 2026-11-21-episode-manual-match-design.md`）。标记按**卡片下标**算：
    // 聚合组里任一版本被锚点覆盖，整张卡就算手动匹配。
    final manualTargets = widget.state.manualEpisodeTargetsFor(vod, rawLine);
    final duplicateSourceIndexes = EpisodeManualMatch.duplicateIndexes(
      manualTargets,
    );
    final manualCardIndexes = <int>{};
    final duplicateCardIndexes = <int>{};
    for (var i = 0; i < groups.length; i++) {
      if (groups[i].versions.any(
        (version) => manualTargets.containsKey(version.sourceIndex),
      )) {
        manualCardIndexes.add(i);
      }
      if (groups[i].versions.any(
        (version) => duplicateSourceIndexes.contains(version.sourceIndex),
      )) {
        duplicateCardIndexes.add(i);
      }
    }
    return (
      lines: rendered,
      counts: {for (final r in rendered) r.rawLine.flag: r.episodes.length},
      groups: groups,
      ordered: ordered,
      cards: cards,
      hasDuplicates: fullGroups.any((g) => g.isMultiple),
      manualIndexes: manualCardIndexes,
      duplicateIndexes: duplicateCardIndexes,
      aiSeasons: ai == null
          ? const <int>[]
          : (ai.bindings.map((b) => b.seasonNumber).toSet().toList()..sort()),
      aiSkipped: ai?.skippedSourceIndexes.isNotEmpty ?? false,
    );
  }

  List<Widget> _buildEpisodeSlivers(
    BuildContext context,
    Vod vod,
    List<VodPlayLine> lines,
    _DetailEpisodeProjection projection,
  ) {
    final tmdb = _ownedTmdb;
    final rawLine = _activeLine(lines);
    final share = groupSwapLines(lines, _displayLineRoutes(vod, lines))
        .where((group) => group.hasChapters && group.contains(rawLine.flag))
        .firstOrNull;
    final chapters = share == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: ShareChapterStrip(
              group: share,
              selectedFlag: rawLine.flag,
              episodeCounts: projection.counts,
              allSelected: _allShareRange != null,
              onSelectAll: () {
                if (_allShareRange != null) return;
                setState(() {
                  _allShareRange = 0;
                  _episodeSelectionEpoch++;
                });
              },
              onChanged: (line) => _selectLine(line, lines),
            ),
          );
    if (share != null && chapters != null && _allShareRange != null) {
      return _allShareSlivers(context, vod, share, chapters);
    }
    final sourceIndices =
        projection.lines[lines.indexOf(rawLine)].sourceIndices;
    final groups = projection.groups;
    final ordered = projection.ordered;
    final cards = projection.cards;
    // 本站记录的角标**只认本站目标**：默认续播目标可能来自别的爬虫源
    // （更新），但「上次看到这里」这句话说的是本站的记录，二者不能混用。
    final recentEpisodeIndex = _recentRenderedIndexFor(
      _ownResumeTarget(lines),
      lines,
      rawLine,
      sourceIndices,
    );
    final recentSourceIndex = recentEpisodeIndex < 0
        ? -1
        : sourceIndices[recentEpisodeIndex];
    final recentGroupIndex = groups.indexWhere(
      (group) => group.versions.any(
        (version) => version.sourceIndex == recentSourceIndex,
      ),
    );
    // 别的爬虫源的进度标记（`design/02` §9）：一张卡最多一个角标，多条记录
    // 合并成「N条」，来源名/位置/时间进 Tooltip；默认续播目标用第三色描边。
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final resolution = _resolveDetailHistory(widget.vod, lines);
    final foreignMarks = <int, EpisodeForeignProgressMark>{};
    for (final mapped in resolution.mapped) {
      final groupIndex = groups.indexWhere(
        (group) => group.versions.any(
          (version) => version.sourceIndex == mapped.episodeIndex,
        ),
      );
      if (groupIndex < 0) continue;
      final candidate = mapped.candidate;
      final ago = watchedAgoLabel(candidate.updatedAt, nowMs: nowMs);
      final detail = [
        '${_siteLabelOf(candidate.siteKey)} · ${mapped.episodeName}',
        '已看 ${clockText(candidate.positionMs)} / ${clockText(candidate.durationMs)}',
        if (ago.isNotEmpty) ago,
      ].join(' · ');
      final previous = foreignMarks[groupIndex];
      final active = identical(mapped, resolution.foreignPrimary);
      // 候选取自「来源优先级（身份段 → 同名段）」：同一张卡的第一条就是优先级
      // 最高那条，百分比用它（不是「时间最新」那条）。
      foreignMarks[groupIndex] = previous == null
          ? EpisodeForeignProgressMark(
              count: 1,
              percent: candidate.progressPercent,
              detail: detail,
              active: active,
              completed: candidate.completed,
            )
          : EpisodeForeignProgressMark(
              count: previous.count + 1,
              percent: previous.percent,
              detail: '${previous.detail}\n$detail',
              active: previous.active || active,
              completed: previous.completed,
            );
    }

    // 切季 → 区间回到该季第一集所在区间（`docs/phase6/design/03` §5.1）。
    _resetRangeOnSeasonChange(tmdb);

    // 区间分组（`docs/phase6/design/03` §4.1）。
    //
    // 未手动选过时，区间跟随「用户关注的那一集」：优先历史命中的集，
    // 否则第 0 集——否则用户从历史续播进来会看到第 1 页而当前集在第 4 页。
    final ranges = _rangeLabels(
      cards,
      EpisodeRangePolicy.build(
        ordered.length,
        _manualRange
            ? _rangeIndex * EpisodeRangePolicy.groupSize(ordered.length)
            : recentGroupIndex < 0
            ? 0
            : recentGroupIndex,
        _episodesReversed,
      ),
    );
    final rangeIndex = _manualRange
        ? _rangeIndex.clamp(0, ranges.length - 1)
        : EpisodeRangePolicy.selectedPosition(ranges);

    final variety = EpisodeManualMatch.isVariety(
      _dataOf(tmdb)?.genres ?? const [],
    );

    void showDetails(int index, TmdbEpisodeCard card) => _showEpisodeDetails(
      groups[index].episodeNumber > 0
          ? card
          : _sourceCardForDetails(card, ordered[index]),
      sourceName: groups[index].isMultiple
          ? groups[index].label
          : ordered[index].name,
      onAction: () => _playEpisodeGroup(vod, rawLine, groups[index]),
    );

    return [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ?chapters,
            // 这里只放 **AI** 的季节 chips：手动匹配也能让 hasEpisodeBindings 为真，
            // 但那种情况下 aiMappingsFor 可能为 null。
            if (projection.aiSeasons.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('全部映射'),
                    selected: _aiSelectedSeason == -1,
                    onSelected: (_) => setState(() => _aiSelectedSeason = -1),
                  ),
                  for (final season in projection.aiSeasons)
                    ChoiceChip(
                      label: Text('第$season季'),
                      selected: _aiSelectedSeason == season,
                      onSelected: (_) =>
                          setState(() => _aiSelectedSeason = season),
                    ),
                  if (projection.aiSkipped)
                    ChoiceChip(
                      label: const Text('其他 / 未映射'),
                      selected: _aiSelectedSeason == -100,
                      onSelected: (_) =>
                          setState(() => _aiSelectedSeason = -100),
                    ),
                ],
              ),
            TmdbEpisodeHeader(
              episodeCount: groups.length,
              reversed: _episodesReversed,
              gridMode: _episodeGridMode,
              lineName: share?.chapterName(rawLine) ?? rawLine.displayName,
              showScrapedName: _episodeShowScrapedName,
              onToggleNameMode: _toggleEpisodeNameMode,
              aggregateVersions: _episodeAggregateVersions,
              onToggleAggregation: projection.hasDuplicates
                  ? _toggleEpisodeAggregation
                  : null,
              onToggleReversed: () =>
                  setState(() => _episodesReversed = !_episodesReversed),
              onToggleGridMode: _toggleEpisodeGridMode,
            ),
            TmdbEpisodeMatchSummary(
              manualCount: widget.state
                  .manualEpisodeAnchorsFor(vod, rawLine)
                  .length,
              droppedCount: widget.state.manualEpisodeDroppedFor(vod, rawLine),
              onClear:
                  widget.state.manualEpisodeAnchorsFor(vod, rawLine).isEmpty
                  ? null
                  : () => widget.state.clearManualEpisodeMatch(
                      vod: vod,
                      line: rawLine,
                      siteKey: widget.state.tmdbSiteKeyForAi,
                    ),
            ),
            // 剧集海报卡片：本线路**唯一**的选集入口（用户反馈 2026-10-08：
            // 有卡片时不再渲染文字版集按钮，二者取其一）。
            // 聚合只改变此处投影；未匹配 TMDB 时用来源剧照/海报兑底，
            // 保证「每集都有画面」。
          ],
        ),
      ),
      TmdbEpisodeStrip(
        sliverMode: true,
        key: ValueKey('tmdb-episode-strip-${rawLine.flag}'),
        cards: cards,
        keyPrefix: 'tmdb-episode-card-${rawLine.flag}',
        actionLabel: '播放',
        showScrapedName: _episodeShowScrapedName,
        cardWidth: _episodeCardWidth(context, groups.length),
        gridMode: _episodeGridMode,
        // 剧照缺失/失败时回退本剧海报（TMDB 海报优先，否则来源海报）。
        posterUrl: _dataOf(_ownedTmdb)?.posterUrl ?? vod.vodPic,
        recentIndex: recentGroupIndex,
        foreignMarks: foreignMarks,
        ranges: ranges,
        rangeIndex: rangeIndex,
        onRangeChanged: (index) => setState(() {
          _rangeIndex = index;
          _manualRange = true;
        }),
        variety: variety,
        manualIndexes: projection.manualIndexes,
        duplicateIndexes: projection.duplicateIndexes,
        onTap: (index, _) => _playEpisodeGroup(vod, rawLine, groups[index]),
        onEpisodeMenu: (index, card, position) => _showEpisodeMenu(
          context,
          vod,
          rawLine,
          groups,
          index,
          card,
          position,
          () => showDetails(index, card),
        ),
        onLongPress: showDetails,
      ),
    ];
  }

  // 单篇按原有季度和版本规则展示，全部始终使用未过滤的文件及原始下标。
  List<Widget> _allShareSlivers(
    BuildContext context,
    Vod vod,
    SwapLineGroup share,
    Widget chapters,
  ) {
    final all = share.allEpisodes;
    final entries = _episodesReversed ? all.reversed.toList() : all;
    final cards = [
      for (final entry in entries)
        TmdbEpisodeCard(
          number: sourceEpisodeNumber(entry.episode.name),
          title: entry.episode.name.isEmpty
              ? '第${entry.episodeIndex + 1}集'
              : entry.episode.name,
          chapterName: entry.chapterName,
        ),
    ];
    final ranges = EpisodeRangePolicy.build(
      entries.length,
      0,
      _episodesReversed,
    );

    void play(int index) {
      final entry = entries[index];
      unawaited(
        _play(vod, entry.line, entry.episodeIndex, versionConfirmed: true),
      );
    }

    return [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            chapters,
            TmdbEpisodeHeader(
              lineName: '全部',
              episodeCount: entries.length,
              reversed: _episodesReversed,
              gridMode: _episodeGridMode,
              onToggleReversed: () => setState(() {
                _episodesReversed = !_episodesReversed;
                _allShareRange = 0;
              }),
              onToggleGridMode: _toggleEpisodeGridMode,
            ),
          ],
        ),
      ),
      TmdbEpisodeStrip(
        key: const ValueKey('tmdb-episode-strip-all'),
        keyPrefix: 'tmdb-episode-card-all',
        sliverMode: true,
        cards: cards,
        cardWidth: _episodeCardWidth(context, entries.length),
        gridMode: _episodeGridMode,
        posterUrl: _dataOf(_ownedTmdb)?.posterUrl ?? vod.vodPic,
        ranges: ranges,
        rangeIndex: _allShareRange ?? 0,
        onRangeChanged: (index) => setState(() => _allShareRange = index),
        onTap: (index, _) => play(index),
        onLongPress: (index, card) => _showEpisodeDetails(
          card,
          sourceName: '${card.chapterName} · ${card.title}',
          onAction: () => play(index),
        ),
      ),
    ];
  }

  TmdbEpisodeCard _groupCard(TmdbEpisodeCard card, EpisodeGroup group) =>
      TmdbEpisodeCard(
        number: card.number,
        title: group.isMultiple && card.title == card.sourceName
            ? group.label
            : EpisodeFileSize.strip(card.title),
        sourceName: EpisodeFileSize.strip(card.sourceName),
        date: card.date,
        overview: card.overview,
        stillUrl: card.stillUrl,
        runtime: card.runtime,
        rating: card.rating,
        seasonNumber: group.seasonNumber >= 0
            ? group.seasonNumber
            : card.seasonNumber,
        variantCount: group.versions.length,
        fileSizeLabel: group.sizeSummary,
        groupLabel: group.label,
      );

  void _toggleEpisodeAggregation() {
    final next = !_episodeAggregateVersions;
    setState(() {
      _episodeAggregateVersions = next;
      _episodeSelectionEpoch++;
      _rangeIndex = 0;
      _manualRange = false;
    });
    unawaited(widget.state.setEpisodeAggregateVersions(next));
  }

  TmdbEpisodeCard _sourceCardForDetails(
    TmdbEpisodeCard card,
    VodEpisode episode,
  ) {
    if (card.number > 0 &&
        (episode.extra['episode_identity_confirmed'] == true ||
            sourceEpisodeNumber(episode.name) > 0)) {
      return card;
    }
    // 富集 extra 也可能由位置猜号生成，不能作为单集身份的证明。
    return TmdbEpisodeCard(
      number: 0,
      title: episode.name,
      seasonNumber: card.seasonNumber,
      stillUrl: _dataOf(_ownedTmdb)?.posterUrl,
    );
  }

  /// 卡片菜单（右键 / 长按）：播放、剧集详情、手动匹配…、恢复自动匹配。
  Future<void> _showEpisodeMenu(
    BuildContext context,
    Vod vod,
    VodPlayLine line,
    List<EpisodeGroup> groups,
    int index,
    TmdbEpisodeCard card,
    Offset? position,
    VoidCallback onDetails,
  ) async {
    final group = groups[index];
    final manualTargets = widget.state.manualEpisodeTargetsFor(vod, line);
    final hasManual = group.versions.any(
      (version) => manualTargets.containsKey(version.sourceIndex),
    );
    final overlay = Overlay.of(context).context.findRenderObject();
    final box = overlay is RenderBox ? overlay : null;
    final anchor = position ?? (box?.size.center(Offset.zero) ?? Offset.zero);
    final theme = Theme.of(context);
    final selected = await showMenu<String>(
      context: context,
      shape: ContentMenuBorder(theme),
      color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: .97),
      elevation: 0,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(anchor.dx, anchor.dy, 1, 1),
        Offset.zero & (box?.size ?? MediaQuery.sizeOf(context)),
      ),
      items: <PopupMenuEntry<String>>[
        const PopupMenuItem<String>(value: 'play', child: Text('播放')),
        const PopupMenuItem<String>(value: 'details', child: Text('剧集详情')),
        const PopupMenuItem<String>(value: 'match', child: Text('手动匹配…')),
        if (hasManual)
          const PopupMenuItem<String>(value: 'clear', child: Text('恢复自动匹配')),
      ],
    );
    if (!mounted || selected == null) return;
    switch (selected) {
      case 'play':
        _playEpisodeGroup(vod, line, group);
      case 'details':
        onDetails();
      case 'match':
        await _openEpisodeMatchDialog(vod, line, groups, index);
      case 'clear':
        await widget.state.clearManualEpisodeMatch(
          vod: vod,
          line: line,
          sourceIndex: group.versions.first.sourceIndex,
          siteKey: widget.state.tmdbSiteKeyForAi,
        );
    }
  }

  /// 打开匹配弹窗并把结果写回（顺延还是仅此一集由弹窗按钮决定）。
  Future<void> _openEpisodeMatchDialog(
    Vod vod,
    VodPlayLine line,
    List<EpisodeGroup> groups,
    int index,
  ) async {
    final tmdb = _ownedTmdb;
    if (tmdb == null) return;
    final seasonCounts = tmdb.seasonEpisodeCounts;
    if (seasonCounts.isEmpty) {
      showToast('TMDB 还没有季集数据，暂时无法手动匹配', kind: ToastKind.info);
      return;
    }
    final group = groups[index];
    final groupIndexes = {
      for (final version in group.versions) version.sourceIndex,
    };
    EpisodeMatchTarget? current;
    for (final entry
        in widget.state.manualEpisodeTargetsFor(vod, line).entries) {
      if (groupIndexes.contains(entry.key)) {
        current = entry.value;
        break;
      }
    }
    final seasons = seasonCounts.keys.toList()..sort();
    final fallbackSeason = group.seasonNumber >= 0
        ? group.seasonNumber
        : tmdb.selectedSeason >= 0
        ? tmdb.selectedSeason
        : seasons.first;
    final choice = await showEpisodeMatchDialog(
      context,
      title: vod.vodName,
      seasonEpisodeCounts: seasonCounts,
      initialSeason: current?.seasonNumber ?? fallbackSeason,
      initialEpisode:
          current?.episodeNumber ??
          (group.episodeNumber > 0 ? group.episodeNumber : index + 1),
      variety: EpisodeManualMatch.isVariety(_dataOf(tmdb)?.genres ?? const []),
      loadSeason: (season) async {
        await tmdb.ensureAllSeasonEpisodes(
          generation: tmdb.generation,
          allowAnySource: true,
        );
        return tmdb.episodesBySeason[season];
      },
    );
    if (choice == null || !mounted) return;
    final version = group.versions.first;
    await widget.state.matchEpisodeManually(
      vod: vod,
      line: line,
      sourceIndex: version.sourceIndex,
      sourceName: version.episode.name,
      seasonNumber: choice.seasonNumber,
      episodeNumber: choice.episodeNumber,
      spread: choice.spread,
      siteKey: widget.state.tmdbSiteKeyForAi,
    );
  }

  void _showEpisodeDetails(
    TmdbEpisodeCard card, {
    String sourceName = '',
    String actionLabel = '播放',
    VoidCallback? onAction,
  }) {
    final tmdb = _ownedTmdb;
    final ratingRule = widget.state.metaPipeline.ruleOf(MetaField.rating);
    unawaited(
      showTmdbEpisodeDetails(
        context,
        card: card,
        sourceName: sourceName,
        externalMeta: widget.state.externalMetaService,
        ratingService: widget.state.detailRatingService,
        omdbApiKey: widget.state.tmdbConfig.omdbApiKey,
        mdblistApiKey: widget.state.tmdbConfig.mdblistApiKey,
        ratingSourceOrder: _ratingSourceOrder(ratingRule),
        ratingMode: ratingRule.mode,
        recommendationDependencies: widget.state.recommendationDependencies,
        onSearchTitle: _searchRecommendationTitle,
        onSearchSource: (title, identity) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => SearchRoutePage(
              title: '搜索站源',
              child: SearchPage(
                state: widget.state,
                initialKeyword: title,
                identityHint: identity,
              ),
            ),
          ),
        ),
        onOpenItem: _openItemDetail,
        onOpenItemAsync: (actionContext, item) => _navigateRecommendation(
          item,
          site: widget.state.selectedSite,
          actionContext: actionContext,
        ),
        service: widget.state.tmdbService,
        item: tmdb?.hasMatch == true ? tmdb?.item : null,
        sourcePayload: tmdb?.sourcePayload,
        sourcePlan: tmdb?.sourcePayload == null
            ? null
            : planTmdbSource(
                tmdb!.sourcePayload!,
                required: tmdb.identity?.isMovie == true
                    ? {'core', 'credits', 'images', 'videos'}
                    : {
                        'episode:${card.seasonNumber}:${card.number}',
                        'episode_videos:${card.seasonNumber}:${card.number}',
                      },
                targetLanguage: widget.state.tmdbConfig.language,
              ),
        actionLabel: actionLabel,
        onAction: onAction,
        onPersonTap: _openPerson,
      ),
    );
  }

  /// 用**真实集号**修正区间标签（`docs/phase6/design/03` §4.2）。
  ///
  /// 集号可能不连续（缺号、重复号），直接用列表下标会误导
  /// （对齐上游 `buildCardEpisodeRanges` 的标签修正）。
  List<EpisodeRange> _rangeLabels(
    List<TmdbEpisodeCard> ordered,
    List<EpisodeRange> ranges,
  ) {
    final corrected = <EpisodeRange>[];
    for (final range in ranges) {
      final slice = EpisodeRangePolicy.slice(ordered, range);
      if (slice.isEmpty) {
        corrected.add(range);
        continue;
      }
      final first = slice.first.number > 0
          ? slice.first.number
          : range.start + 1;
      final last = slice.last.number > 0 ? slice.last.number : range.end;
      corrected.add(
        EpisodeRange(
          label: first == last ? '$first' : '$first-$last',
          start: range.start,
          end: range.end,
          selected: range.selected,
        ),
      );
    }
    return corrected;
  }

  /// 切季时把区间回到该季第一集所在区间（`docs/phase6/design/03` §5.1）。
  ///
  /// 用季度序号检测而不是回调链：`build` 会被多次通知触发，回调容易
  /// 在时序上漏掉或多触发。
  void _resetRangeOnSeasonChange(TmdbState? tmdb) {
    final seasonEpoch = tmdb?.seasonEpoch ?? -1;
    if (_lastSeasonEpoch == seasonEpoch) return;
    _lastSeasonEpoch = seasonEpoch;
    _rangeIndex = 0;
    _manualRange = false;
  }

  /// 切换「列表 / 网格」并把新值写回偏好。
  ///
  /// 只改本页状态、不写盘的话，用户的选择活不过一次返回；
  /// `AppState.setEpisodeViewMode` 内部已做归一化与 notify + 落盘。
  void _toggleEpisodeGridMode() {
    final next = !_episodeGridMode;
    setState(() => _episodeGridMode = next);
    unawaited(
      widget.state.setEpisodeViewMode(
        next ? UiEpisodeViewMode.grid : UiEpisodeViewMode.list,
      ),
    );
  }

  void _toggleEpisodeNameMode() {
    final next = !_episodeShowScrapedName;
    setState(() => _episodeShowScrapedName = next);
    unawaited(widget.state.setEpisodeShowScrapedName(next));
  }

  /// 导航源选集区：卡片**只**来自 TMDB，站源的集名/集数/顺序一律不参与。
  ///
  /// 卡片 key 前缀另起 `tmdb-episode-card-nav-` 命名空间：既有集成门禁按
  /// `tmdb-episode-card-<线路 flag>-` 前缀数卡来断言「不补集/不丢集」，两条
  /// 路径的口径必须彻底隔开。
  /// 导航源形态的「暂时没有可铺的剧集」空态：一句原因 + 换源入口。
  ///
  /// 两条来源共用（真实导航源 / 推荐回退页），原因分开说：回退页的站点并不是
  /// 导航源，照搬「该站点是导航源」会是假话。
  ///
  /// [isMovie] 只影响措辞：电影没有「集」可言，照搬「不提供可直接播放的剧集」
  /// 会在用户点的正是一部电影时说一句不成立的话（导航源的空态里没有别的东西
  /// 能纠正它）。其余情形（剧集、媒体类型未知）沿用原句。
  Widget _buildNavSourceSwapEmpty({bool isMovie = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        _navSourceFallback
            ? '这部作品在当前站点没有条目，暂时只能换源播放。'
            : isMovie
            ? '该站点是导航源，只提供索引，不提供可直接播放的地址。'
            : '该站点是导航源，只提供索引，不提供可直接播放的剧集。',
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        key: const ValueKey('nav-source-swap-empty'),
        onPressed: _openSourceSwap,
        icon: const Icon(Icons.swap_horiz, size: 16),
        label: const Text('换源'),
      ),
    ],
  );

  List<Widget> _buildNavSourceEpisodes(BuildContext context, TmdbState? tmdb) {
    // TMDB 未配置 / 未匹配：给一句说明 + 换源入口，**不**回退渲染站源集卡片
    // （用户决策 7：站源没有可播地址，渲染出来只会误导）。
    if (tmdb == null || !tmdb.hasMatch) {
      return [SliverToBoxAdapter(child: _buildNavSourceSwapEmpty())];
    }
    final counts = tmdb.seasonEpisodeCounts;
    final episodes = _allSeasonEpisodes(tmdb);
    // 「数据已到齐」与「聚合已结束」是两件事：任一成立才有资格离开加载态。前者
    // 覆盖普通剧（每季都回来了），后者覆盖全季失败（靠 [seasonEpisodeCounts]
    // 补占位卡）与「一季都没回来」的真空态。
    final allSeasonsArrived =
        counts.isEmpty || counts.keys.every(tmdb.episodesBySeason.containsKey);
    final settled = _aggregateSettledKey == _aggregateKey(tmdb);
    // 电影、以及 TMDB 没给任何季度集数的剧：没有「集」可铺，也没有请求可发。
    // 继续转圈就是永久空态（这条路径没有站源线路可退回），直接给换源入口。
    final isMovie = tmdb.item?.isTv == false;
    if (counts.isEmpty) {
      return [
        SliverToBoxAdapter(child: _buildNavSourceSwapEmpty(isMovie: isMovie)),
      ];
    }
    if (episodes.isEmpty) {
      // 请求确实结束了却一集也拿不到 → 诚实的空态，而不是把「没有数据」当成
      // 「仍在加载」。
      if (settled) {
        return [
          SliverToBoxAdapter(child: _buildNavSourceSwapEmpty(isMovie: isMovie)),
        ];
      }
      // 聚合是**显式触发**的补充加载（`TmdbState` 不会自动调）：本帧先转圈，
      // 聚合到达后 `notifyListeners` 会重建本页。
      _ensureAllSeasonEpisodes(tmdb);
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: LoadingBlock(),
          ),
        ),
      ];
    }
    if (!allSeasonsArrived && !settled) {
      // 只到了一部分季：此时铺卡会先出 3 张、再跳成 5 张。等整块聚合结束。
      _ensureAllSeasonEpisodes(tmdb);
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: LoadingBlock(),
          ),
        ),
      ];
    }
    return _buildTmdbOnlyEpisodes(
      context,
      episodes,
      base: 'nav-${widget.vod.vodId}',
      onCardTap: _showNavSourceSwapDialog,
    );
  }

  /// 「本片没有可播放线路」的选集区：卡片与导航源同源（TMDB 全集），只是
  /// key 前缀与弹窗文案换一套。
  ///
  /// 调用前已由本片无线路与「摊得出剧集」两道门保证有卡片可铺，
  /// 因此这里没有空态——空态留给页面主分支的提示文字 + 换源按钮。
  List<Widget> _buildNoLineEpisodes(
    BuildContext context,
    List<TmdbEpisode> episodes,
  ) => _buildTmdbOnlyEpisodes(
    context,
    episodes,
    // 前缀必须与导航源的 `nav-` 彻底隔开：既有门禁按前缀数卡。
    base: 'noline-${widget.vod.vodId}',
    onCardTap: _showNoLineSwapDialog,
  );

  /// 「本片没有可播放线路」的空态提示区：图标 + 标题 + 弱化说明 +
  /// 并列的两条出路（TMDB 动作、换源）。
  ///
  /// 为什么不是一句裸 `Text` + 换源按钮：用户走到这里既不知道为什么不能播，
  /// 也找不到 TMDB 的入口，而空态是这条路径上**唯一**的解释与自救机会。
  /// 标题说人话；`vod_play_url` 只留在弱化说明行里——用户看不懂这个词，但排障
  /// 需要它。
  Widget _buildNoLineEmptyState(BuildContext context, TmdbState? tmdb) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tmdbAction = _noLineTmdbAction(tmdb);
    return Container(
      key: const ValueKey('detail-no-line-empty'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.lg + 1),
      child: Row(
        children: [
          Icon(
            Icons.play_disabled_outlined,
            size: 24,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('本片在当前源没有可播放的剧集', style: theme.textTheme.titleSmall),
                const SizedBox(height: AppSpace.xs),
                Text(
                  widget.state.detailError?.userMessage ??
                      '该影片没有可播放的剧集（vod_play_url 为空）。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.md),
          // 两条出路并列。换源是保底那条，永远在；TMDB 动作随状态出现。
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (tmdbAction != null) ...[
                tmdbAction,
                const SizedBox(width: AppSpace.sm),
              ],
              OutlinedButton.icon(
                key: const ValueKey('detail-no-line-swap'),
                onPressed: _openSourceSwap,
                icon: const Icon(Icons.swap_horiz, size: 16),
                label: const Text('换源'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 空态里的 TMDB 动作按钮；无事可做时返回 `null`。
  ///
  /// 判定沿用 `TmdbStatusBar`（`tmdb_widgets.dart`）的既有多态口径，不另立一套：
  /// 未配置给配置入口、未匹配/失败给匹配入口、已匹配给纯 TMDB 详情入口。
  ///
  /// 「已匹配却摊不出剧集」（电影、全季聚合全失败）时**不给**匹配入口——该匹配
  /// 的已经匹配上了，再匹配一次只会把用户送回同一个空态。
  Widget? _noLineTmdbAction(TmdbState? tmdb) {
    if (tmdb == null || !tmdb.shouldRender) return null;
    // 已匹配时**不再给入口**（用户决策 2026-11-11：去掉「在 TMDB 中查看」）。
    // 该匹配的已经匹配上了，空态的出路只剩「换源」；纯 TMDB 详情页仍可从
    // 推荐卡片与演职人员作品进入。
    if (tmdb.hasMatch) return null;
    switch (tmdb.phase) {
      case TmdbLoadPhase.disabled:
        return FilledButton.tonal(
          key: const ValueKey('detail-no-line-tmdb'),
          onPressed: _openTmdbSettings,
          child: const Text('配置 TMDB'),
        );
      case TmdbLoadPhase.ready || TmdbLoadPhase.failed:
        return FilledButton.tonal(
          key: const ValueKey('detail-no-line-tmdb'),
          onPressed: _openMatchDialog,
          child: const Text('匹配 TMDB'),
        );
      // 空闲（还没发起加载）与匹配中都不给入口：此时点下去要么重复发起、
      // 要么与状态条上正在转的那一趟抢请求。
      case TmdbLoadPhase.idle || TmdbLoadPhase.loading:
        return null;
    }
  }

  /// 打开 TMDB 设置页：状态条与空态共用这一处跳转。
  Future<void> _openTmdbSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TmdbSettingsPage(state: widget.state),
      ),
    );
  }

  /// 全季全集的 TMDB 剧集：正片季优先、季内集号升序（用户决策 6：铺出 TMDB 全部
  /// 季的全部集，不按季分组渲染）。
  ///
  /// 首选 [TmdbState.episodesBySeason]（按季聚合的真实集名/剧照）。
  ///
  /// 下面按 `seasonEpisodeCounts` 摊平的那一段现在是**兜底**：聚合请求失败
  /// （例如全季 404）时 `episodesBySeason` 永远为空，没有它就一集都铺不出来，
  /// 用户只能看到「没有可播放的剧集」——那正是这条路径要消灭的空态。兜底只能
  /// 给出集号占位（`第 N 集`），数量仍与 TMDB 全季全集一致。
  List<TmdbEpisode> _allSeasonEpisodes(TmdbState tmdb) =>
      _allSeasonsProjection.resolve(
        _metadataEpisodeInputs(tmdb),
        () => _flattenAllSeasonEpisodes(tmdb),
      );

  List<TmdbEpisode> _flattenAllSeasonEpisodes(TmdbState tmdb) {
    final bySeason = tmdb.episodesBySeason;
    if (bySeason.isNotEmpty) {
      final seasons = tmdbSeasonDisplayOrder(bySeason.keys);
      return [
        for (final season in seasons)
          ...(bySeason[season]!.toList()
            ..sort((a, b) => a.number.compareTo(b.number))),
      ];
    }
    final counts = tmdb.seasonEpisodeCounts;
    if (counts.isEmpty) return const [];
    final selected = tmdb.selectedSeason;
    final metadata = tmdb.episodeMetadataByNumber;
    final seasons = tmdbSeasonDisplayOrder(counts.keys);
    return [
      for (final season in seasons)
        for (var number = 1; number <= counts[season]!; number++)
          (season == selected ? metadata[number] : null) ??
              TmdbEpisode(number: number, seasonNumber: season),
    ];
  }

  /// 由 TMDB 数据铺卡。等待线路时只读；导航源、确认无线路后仍可点击换源。
  ///
  /// [base] 决定卡片与选集条的 key 前缀，两个调用方各用一套命名空间。
  List<Widget> _buildTmdbOnlyEpisodes(
    BuildContext context,
    List<TmdbEpisode> episodes, {
    required String base,
    required Future<void> Function(TmdbEpisodeCard card)? onCardTap,
  }) {
    final ordered = _metadataCardsProjection.resolve(
      [base, episodes, _episodesReversed],
      () {
        final cards = TmdbEpisodeCards.fromMetadata(episodes);
        return _episodesReversed ? cards.reversed.toList() : cards;
      },
    );
    // 没有季度切换器，也就没有「切季重置区间」；焦点固定在首页区间。
    final ranges = _navRangeLabels(
      ordered,
      EpisodeRangePolicy.build(
        ordered.length,
        _manualRange
            ? _rangeIndex * EpisodeRangePolicy.groupSize(ordered.length)
            : 0,
        _episodesReversed,
      ),
    );
    final rangeIndex = _manualRange
        ? _rangeIndex.clamp(0, ranges.length - 1)
        : EpisodeRangePolicy.selectedPosition(ranges);
    final navigationActionLabel =
        base.startsWith('nav-') &&
            _navigationMode != NavigationPlaybackMode.legacy
        ? _navigationActionLabel
        : '换源播放';
    final showManualSwap =
        base.startsWith('nav-') &&
        _externalLines.isEmpty &&
        (!_navigationDefaultAvailable || !_shouldDiscoverNavigationSources);
    return [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showManualSwap)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TmdbEpisodeHeader(
                      episodeCount: ordered.length,
                      reversed: _episodesReversed,
                      gridMode: _episodeGridMode,
                      // 没有线路可言：`lineName` 留空（用户决策 4）。
                      onToggleReversed: () => setState(
                        () => _episodesReversed = !_episodesReversed,
                      ),
                      onToggleGridMode: _toggleEpisodeGridMode,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('nav-source-episode-swap'),
                    onPressed: _openSourceSwap,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 24),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.sm,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.swap_horiz, size: 16),
                    label: const Text('换源'),
                  ),
                ],
              )
            else
              TmdbEpisodeHeader(
                episodeCount: ordered.length,
                reversed: _episodesReversed,
                gridMode: _episodeGridMode,
                // 没有线路可言：`lineName` 留空（用户决策 4）。
                onToggleReversed: () =>
                    setState(() => _episodesReversed = !_episodesReversed),
                onToggleGridMode: _toggleEpisodeGridMode,
              ),
          ],
        ),
      ),
      TmdbEpisodeStrip(
        sliverMode: true,
        key: ValueKey('tmdb-episode-strip-$base'),
        cards: ordered,
        keyPrefix: 'tmdb-episode-card-$base',
        actionLabel: onCardTap == null ? '' : navigationActionLabel,
        cardWidth: _episodeCardWidth(context, ordered.length),
        gridMode: _episodeGridMode,
        posterUrl: _dataOf(_ownedTmdb)?.posterUrl ?? widget.vod.vodPic,
        ranges: ranges,
        rangeIndex: rangeIndex,
        onRangeChanged: (index) => setState(() {
          _rangeIndex = index;
          _manualRange = true;
        }),
        // 「最近播放」标记不传：历史存的是**线路集下标**，卡片是 TMDB 摊平序，
        // 两者不同构，按位置标注会在多季剧上标错卡。
        onTap: onCardTap == null ? null : (_, card) => unawaited(onCardTap(card)),
        onLongPress: onCardTap == null
            ? null
            : (_, card) => _showEpisodeDetails(
                card,
                actionLabel: '换源播放',
                onAction: () => unawaited(onCardTap(card)),
              ),
      ),
    ];
  }

  /// 导航源卡片的区间标签：用卡片自身的 TMDB 集号修正（与 [_rangeLabels] 同一
  /// 目的）。跨季后集号会从 1 重新开始，取不到（`<= 0`）时退回下标口径。
  List<EpisodeRange> _navRangeLabels(
    List<TmdbEpisodeCard> ordered,
    List<EpisodeRange> ranges,
  ) {
    final corrected = <EpisodeRange>[];
    for (final range in ranges) {
      final slice = EpisodeRangePolicy.slice(ordered, range);
      if (slice.isEmpty) {
        corrected.add(range);
        continue;
      }
      final first = _cardNumberOr(slice.first, range.start + 1);
      final last = _cardNumberOr(slice.last, range.end);
      corrected.add(
        EpisodeRange(
          label: first == last ? '$first' : '$first-$last',
          start: range.start,
          end: range.end,
          selected: range.selected,
        ),
      );
    }
    return corrected;
  }

  /// 卡片的 TMDB 集号；解析不出（0）时退回 [fallback]（列表下标口径）。
  int _cardNumberOr(TmdbEpisodeCard card, int fallback) =>
      card.number > 0 ? card.number : fallback;

  /// 聚合去重键：「作品 + 代际」。换作品/重新加载会推进 `TmdbState.generation`，
  /// 那时必须再拉一次；同一代际内重复触发只是白打一串季节请求。
  String _aggregateKey(TmdbState tmdb) => '${tmdb.vodId}#${tmdb.generation}';

  /// 触发「按季聚合」，同一代际只触发一次。
  ///
  /// 不在 `build` 里 `await`：聚合要逐季多打几次请求，等它等于让选集区先空着。
  ///
  /// 完成后把键记进 [_aggregateSettledKey] 并重建一次：无线路模式要靠它区分
  /// 「还在请求」与「请求完了但一集都没有」，前者继续转圈，后者退回占位卡片。
  void _ensureAllSeasonEpisodes(TmdbState tmdb, {bool allowAnySource = false}) {
    final key = _aggregateKey(tmdb);
    if (key == _aggregateRequestKey) return;
    _aggregateRequestKey = key;
    unawaited(
      tmdb
          .ensureAllSeasonEpisodes(
            generation: tmdb.generation,
            allowAnySource: allowAnySource,
          )
          .whenComplete(() {
            if (!mounted) return;
            setState(() => _aggregateSettledKey = key);
          }),
    );
  }

  String get _navigationActionLabel =>
      _navigationMode == NavigationPlaybackMode.search ? '搜索站源' : '播放（自动选源）';

  Future<void> _playNavigation({TmdbEpisodeCard? card, bool? isMovie}) async {
    final vod = _currentVod ?? widget.vod;
    final tmdb = _ownedTmdb;
    final identity = tmdb?.identity ?? vod.tmdb?.identity;
    final historyTarget = widget.state.navigationPlaybackTargetFor(
      vod,
      origin: _navSourceFallback ? null : _pageSite,
    );
    final entry = _entryResumeSeed;
    final seed = entry ?? historyTarget.resumeSeed;
    final target = navigationTargetFor(
      vod,
      searchTitle: playbackSourceKeyword(vod, tmdb),
      identity: identity,
      seasonNumber:
          card?.seasonNumber ??
          (seed == null &&
                  identity?.isTv == true &&
                  tmdb != null &&
                  tmdb.selectedSeason >= 0
              ? tmdb.selectedSeason
              : null),
      episodeNumber: card?.number,
      resumeSeed: card == null ? seed : null,
      resumeSeasonNumber: card == null && entry == null
          ? historyTarget.resumeSeasonNumber
          : null,
      isMovie: isMovie,
      expectedEpisodeCounts: widget.state.navigationEpisodeCounts(tmdb),
      knownRegularSeasonNumbers: widget.state
          .navigationKnownRegularSeasonNumbers(tmdb),
    );
    if (_navigationMode == NavigationPlaybackMode.search) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SearchRoutePage(
            child: SearchPage(
              state: widget.state,
              initialKeyword: target.searchTitle,
              navigationTarget: target,
            ),
          ),
        ),
      );
      return;
    }
    await _playAutomaticTarget(target);
  }

  /// 导航源卡片的点击：旧模式说明，新模式直接按偏好匹配或搜索。
  ///
  /// 卡片不可直接播（用户决策 3）：导航源只提供索引，没有可播地址。这里也**不**
  /// 记忆待续播意图——换源后线路与集都是另一套，按旧下标续播只会播错集。
  Future<void> _showNavSourceSwapDialog(TmdbEpisodeCard card) =>
      _navigationMode != NavigationPlaybackMode.legacy
      ? _playNavigation(card: card)
      : _showSwapOnlyDialog(
          card,
          boundaryKey: 'nav-source-swap-boundary',
          dialogKey: 'nav-source-swap',
          dismissKey: 'nav-source-swap-dismiss',
          confirmKey: 'nav-source-swap-confirm',
          title: _navSourceFallback ? '需要换源播放' : '导航源需要换源播放',
          reason: _navSourceFallback
              ? '当前站点没有这部作品，换到有播放线路的站点后即可播放。'
              : '当前站点是导航源，只提供索引，不提供可直接播放的地址。',
        );

  /// 「本片没有可播放线路」的卡片点击：与导航源同一条换源链路，只换文案。
  ///
  /// 同样不记忆待续播意图（理由见 [_showNavSourceSwapDialog]）。
  Future<void> _showNoLineSwapDialog(TmdbEpisodeCard card) =>
      _showSwapOnlyDialog(
        card,
        boundaryKey: 'no-line-swap-boundary',
        dialogKey: 'no-line-swap',
        dismissKey: 'no-line-swap-dismiss',
        confirmKey: 'no-line-swap-confirm',
        title: '需要换源播放',
        reason: '当前站点没有可播放的线路（该影片的剧集地址为空）。',
      );

  /// 两条「卡片只是换源入口」路径共用的说明框。
  ///
  /// 差别只有文案与 key：文案必须区分「站点性质」与「本片没有地址」两种原因，
  /// 否则用户会以为换源也解决不了问题；key 分开是为了让两套门禁各自断言自己
  /// 那条路径，不互相干扰。
  Future<void> _showSwapOnlyDialog(
    TmdbEpisodeCard card, {
    required String boundaryKey,
    required String dialogKey,
    required String dismissKey,
    required String confirmKey,
    required String title,
    required String reason,
  }) async {
    // `RepaintBoundary` 的 key 与 [DetailPageState._confirmSwapAfterPlayFailure]
    // 同一约定：每个路由各有自己的 RepaintBoundary，截图证据只能按 key 指这一层。
    final wantsSwap = await showGlassDialog<bool>(
      context: context,
      builder: (dialogContext) => RepaintBoundary(
        key: ValueKey(boundaryKey),
        child: GlassAlertDialog(
          key: ValueKey(dialogKey),
          title: Text(title),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_navEpisodeLabel(card)),
              const SizedBox(height: 6),
              // 说明弱化处理：它是解释「为什么点了不播」的背景，不该和标题抢
              // 注意力（与上面那条换源确认框同一口径）。
              Text(reason, style: Theme.of(dialogContext).textTheme.bodySmall),
              const SizedBox(height: 12),
              const Text('换到有播放线路的站点后，选集区即可正常播放。'),
            ],
          ),
          actions: [
            TextButton(
              key: ValueKey(dismissKey),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('知道了'),
            ),
            FilledButton(
              key: ValueKey(confirmKey),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('换源'),
            ),
          ],
        ),
      ),
    );
    // `showDialog` await 之后 context 可能已随页面销毁而失效。
    if (!mounted || wantsSwap != true) return;
    await _openSourceSwap();
  }

  /// 卡片在提示框里的集信息：`S2E5 · 标题`。
  String _navEpisodeLabel(TmdbEpisodeCard card) {
    final code = card.seasonNumber > 0
        ? 'S${card.seasonNumber}E${card.number}'
        : 'E${card.number}';
    return card.title.isEmpty ? code : '$code · ${card.title}';
  }

  String? _preferredGroupUrl(Vod vod, VodPlayLine line, EpisodeGroup group) {
    final current = _history;
    PlaybackHistory? latest =
        current?.flag == line.playbackFlag &&
            group.versions.any(
              (version) => version.episode.url == current?.episodeId,
            )
        ? current
        : null;
    final route = _externalRoutes[line.flag];
    for (final version in group.versions) {
      final hit = widget.state.findHistory(
        siteKey: route?.siteKey ?? _pageSite?.key ?? '',
        vodId: route?.vodId ?? vod.vodId,
        flag: line.playbackFlag,
        episodeId: version.episode.url,
        sourceKey: route == null ? _pageSourceKey : '',
      );
      if (hit != null &&
          hit.flag == line.playbackFlag &&
          hit.episodeId == version.episode.url &&
          (latest == null || hit.updatedAt > latest.updatedAt)) {
        latest = hit;
      }
    }
    return latest?.episodeId;
  }

  Future<void> _playEpisodeGroup(
    Vod vod,
    VodPlayLine rawLine,
    EpisodeGroup group, {
    ResumeSeed? resumeSeedOverride,
    bool historyChoiceMade = false,
    bool Function()? isCurrent,
  }) async {
    if (group.versions.isEmpty || _versionDialogOpen) return;
    var version = group.versions.first;
    if (group.isMultiple) {
      final origin = ModalRoute.of(context);
      final epoch = _episodeSelectionEpoch;
      final flag = _selectedLineFlag;
      final preferredUrl = _preferredGroupUrl(vod, rawLine, group);
      _versionDialogOpen = true;
      EpisodeVersion? selected;
      try {
        selected = await showEpisodeVersionDialog(
          context,
          group: group,
          lineName: rawLine.displayName,
          preferredUrl: preferredUrl,
        );
      } finally {
        _versionDialogOpen = false;
      }
      if (!mounted ||
          selected == null ||
          origin?.isCurrent == false ||
          epoch != _episodeSelectionEpoch ||
          flag != _selectedLineFlag ||
          _currentVod?.vodId != vod.vodId) {
        return;
      }
      version = selected;
    }
    final currentVod = _currentVod;
    if (currentVod == null || currentVod.vodId != vod.vodId) return;
    final currentLine = _playableLines(currentVod)
        .where((line) => line.flag == rawLine.flag)
        .firstOrNull;
    final rawIndex = version.sourceIndex;
    if (currentLine == null ||
        rawIndex < 0 ||
        rawIndex >= currentLine.episodes.length ||
        currentLine.episodes[rawIndex].url != version.episode.url) {
      return;
    }
    // 这一集在别的爬虫源上也有进度时，点卡片的含义变成「从哪条记录继续」：
    // 一条直接用它起播，两条以上先让用户选（用户 2026-11-29 选型）。
    // 本站记录不参与这里——[_play] 内既有的精确查询已经能命中它。
    var seed = resumeSeedOverride;
    // 调用方已经替用户定好用哪条记录时（首屏选择框 / 自动默认 / 历史页跨源）
    // 不再问第二次：同一集可能在两个源上都有进度，第二次弹框会让用户重复做
    // 同一个决定；静默改用别源种子更糟——那会把用户刚选的那条换掉。
    final options = resumeSeedOverride != null || historyChoiceMade
        ? const <HistoryProgressChoice>[]
        : _progressOptionsForEpisode(currentVod, currentLine, rawIndex);
    if (options.length == 1) {
      seed = options.single.seed;
    } else if (options.length >= 2) {
      final epoch = _episodeSelectionEpoch;
      final picked = await showHistoryProgressPicker(context, choices: options);
      if (!mounted ||
          picked == null ||
          epoch != _episodeSelectionEpoch ||
          _currentVod?.vodId != currentVod.vodId) {
        return;
      }
      seed = picked.seed;
    }
    await _play(
      currentVod,
      currentLine,
      rawIndex,
      versionConfirmed: true,
      resumeSeedOverride: seed,
      isCurrent: isCurrent,
    );
  }

  /// 剧集卡片宽度（`04` §4.4 列数策略的卡片版）。
  ///
  /// 集数多的线路把卡做窄，使一行能看到更多集，减少横向滚动；集数少时保持
  /// 大卡以突出剧照。窗口很窄时兜底到最小宽度，不得为负或过小。
  static double _episodeCardWidth(BuildContext context, int episodeCount) {
    final width = MediaQuery.sizeOf(context).width;
    final targetColumns = switch (episodeCount) {
      <= 8 => 5,
      <= 20 => 7,
      _ => 9,
    };
    final spacing = LayoutScale.gutter(context);
    final available = width - 32 - (targetColumns - 1) * spacing;
    final raw = available / targetColumns;
    // 上下限跟着密度标度走：1280 的小窗不再卡在 150（那是「看着小」的直接
    // 来源），2560 也不再吹到 300——宽度该换成列数，而不是变成巨卡。
    final floor = LayoutScale.episodeCardWidth(context);
    // 上界只留 1.15：超宽屏该长列数，不是长成 400px 的巨卡。
    return raw.clamp(floor, floor * 1.15);
  }

  /// 剧集所在季度。
  ///
  /// 优先取 TMDB 富集写入的 `tmdb_season_number`；否则回退到**来源集名**里的
  /// 季度信号（`第 N 季` / `SxxExx`）。
  ///
  /// 为什么必须回退：富集只为**当前选中季度**写 `tmdb_season_number`，其余
  /// 季度的集不会被标记。若只看 `extra`，多季线路的季度过滤就会失效
  /// （所有集都被当成「未分类」而保留，选集数永不缩小）。
  /// 来源集名是**事实源**（§27 原则 1），用它分类不引入任何猜测。
  static int _seasonOfEpisode(VodEpisode episode) {
    final raw = episode.extra['tmdb_season_number'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return sourceSeasonNumber(episode.name);
  }
}

/// [_DetailPageState._locateResumeEpisode] 的返回值：命中的下标 + 是否发生了回退。
///
/// 用一个小类而不是 record：本仓库既有代码里没有 record 解构的用法，
/// 而带名字的字段在调用处（读 `hit.index` / `hit.fellBack`）比 `$1`/`$2` 清楚。
class _ResumeLocatorHit {
  const _ResumeLocatorHit(this.index, this.fellBack);

  /// 目标线路里该集的数组下标。
  final int index;

  /// true 表示没找到同一集、已回退到第 1 集（调用方应提示用户）。
  final bool fellBack;
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return EmptyState(title: title, message: message);
  }
}

/// 站点运行时未支持时的明确提示（§8.1 “不得显示空列表”）。
class _UnsupportedSiteHint extends StatelessWidget {
  const _UnsupportedSiteHint({
    required this.site,
    required this.availability,
    required this.onRetry,
  });

  final Site site;
  final SiteAvailability availability;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      title: '站点运行时未安装或不支持',
      message:
          '站点「${site.name}」需要 ${availability.runtimeName} 运行时。\n'
          '${availability.reason ?? ""}\n'
          '请在站点列表中选择其他可运行站点。',
      action: TextButton(
        onPressed: () => unawaited(onRetry()),
        child: const Text('重试'),
      ),
    );
  }
}

/// 与 `package:collection` 的 `firstOrNull` 等价的本地实现，避免为此新增依赖。
extension _FirstWhereOrNull<T> on Iterable<T> {
  T? firstWhereOrNull() {
    for (final item in this) {
      return item;
    }
    return null;
  }
}

/// 播放失败后用户选择的动作。
///
/// 为什么不是 bool：浏览器内核缺失时正确动作既不是「知道了」也不是「换源」，
/// 而是「装组件后重试这一集」——两种动作用一个布尔表达不了，硬塞会让调用方
/// 用注释去猜语义。
enum _PlaybackFailureChoice {
  /// 什么都不做（关闭对话框）。
  none,

  /// 换到别的线路并续播这一集。
  swap,

  /// 先安装浏览器组件，装成功再重试这一集。
  installBrowser,
}

/// 详情页的进度解析结果：默认目标 + 可续播选项 + 别的源的卡片标记。
///
/// 三件事必须由**同一次**计算得出（见 `_DetailPageState._resolveDetailHistory`）：
/// 分开算就会出现「卡片标了别的源、按钮却续本站」这类自相矛盾的界面。
class _DetailHistoryResolution {
  const _DetailHistoryResolution({
    required this.target,
    required this.options,
    required this.mapped,
    required this.foreignPrimary,
    required this.foreignSeed,
  });

  /// 默认续播目标（首屏按钮的集下标、线路 chip 的「最近播放」标记都用它）。
  final HistoryResumeTarget target;

  /// 可续播的记录，按最近观看倒序；两条以上时首屏按钮先弹选择框。
  final List<HistoryProgressChoice> options;

  /// 别的爬虫源里能映射到当前线路的候选，按最近观看倒序（卡片角标用）。
  final List<MappedHistoryCandidate> mapped;

  /// 默认目标来自别的爬虫源时非空（卡片按它决定第三色描边）。
  final MappedHistoryCandidate? foreignPrimary;

  /// 默认目标来自别的爬虫源时的迁移种子（null = 走本站的精确查询）。
  final ResumeSeed? foreignSeed;
}
