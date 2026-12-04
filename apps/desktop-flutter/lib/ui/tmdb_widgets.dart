/// TMDB 详情页组件（`docs/phase4/design/04` §3–§5、§7）。
///
/// 包含：
/// - **状态条**（6 态：未配置 / 站点禁用 / 未匹配 / 匹配中 / 已匹配 / 失败）；
/// - **季度选择器**（单季隐藏切换，多季分段控件，未知季度给选择入口）；
/// - **选集区辅助**（严格「不补集、不丢集」）；
/// - **手动匹配弹窗**与**季度绑定弹窗**；
/// - **相关视频**卡片（浏览器打开 + 复制链接）。
///
/// 关键契约：
/// - 站点禁用时**整块不渲染**（`04` §3.1）；
/// - 骨架屏高度与最终内容一致，避免布局跳动（`04` §3.3）；
/// - 全部 `tmdb*` 错误文案必须含「不影响站源浏览与播放」（`04` §3.4）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_error.dart';
import '../core/protocol.dart';
import '../core/tmdb_media.dart';
import '../core/tmdb_season.dart';
import '../state/tmdb_state.dart';
import 'glass_dialog.dart';
import 'glass_chrome.dart';
import 'glass_widgets.dart';
import 'poster_image.dart';
import 'common.dart';
import 'tokens.dart';
import 'scroll_behavior.dart';
import 'toast.dart';

/// 季度绑定的语义化选择类型定义在纯逻辑层（`lib/core/tmdb_season.dart`），
/// 此处重导出，使 UI 层与既有门禁用例只需依赖一个模块。
export '../core/tmdb_season.dart'
    show
        TmdbSeasonAi,
        TmdbSeasonAiSettings,
        TmdbSeasonAuto,
        TmdbSeasonAutoSlice,
        TmdbSeasonChoice,
        TmdbSeasonKeepOriginal,
        TmdbSeasonNumber,
        bindingModeOf;

/// 加载阶段（`04` §3.3）。
enum TmdbLoadPhase {
  /// 未开始（尚未加载或已清空）。
  idle,

  /// 加载中（显示骨架屏）。
  loading,

  /// 已就绪。
  ready,

  /// 加载失败（显示错误态 + 重试）。
  failed,

  /// TMDB 能力不可用（未配置 / 站点禁用）；整块不渲染。
  disabled,
}

/// 骨架屏固定高度（`04` §3.3：与最终内容高度一致，避免布局跳动）。
///
/// 40 = 32 高的动作按钮 + 上下各 4。原来写死 72（当时行首有图标、内容更高），
/// 去掉图标后行里只剩一行文字，文字居中于 72 会让它下方空出 26px——「状态条 →
/// 线路」看起来就比「线路 → 选集」大一截（用户 2026-11-12 问「是不是我的错觉」，
/// 实测是 58 vs 32，不是错觉）。
const double tmdbStatusBarHeight = 40;
const double tmdbSeasonSelectorHeight = 48;
const double tmdbSkeletonBlockHeight = 96;

/// 状态条动作按钮：**32 高**（= 行高），不用 Material 默认的 48 点击区。
///
/// 48 的点击区会把整行撑到 48，文字居中后行内下方多出 12px 空白，那一段会被
/// 读成「状态条 → 线路」的额外间距（见 [tmdbStatusBarHeight]）。
final ButtonStyle _statusTextStyle = TextButton.styleFrom(
  minimumSize: const Size(0, 32),
  padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  visualDensity: VisualDensity.compact,
);

final ButtonStyle _statusFilledStyle = FilledButton.styleFrom(
  minimumSize: const Size(0, 32),
  padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  visualDensity: VisualDensity.compact,
);

/// TMDB 状态条（`04` §3.1 ②）。
///
/// 站点禁用 / 未配置时返回 `SizedBox.shrink()`（整块不渲染）。
class TmdbStatusBar extends StatelessWidget {
  const TmdbStatusBar({
    super.key,
    required this.state,
    this.onConfigure,
    this.onMatch,
    this.onRematch,
    this.onSelectSeason,
    this.onRetry,
    this.allSeasons = false,
  });

  final TmdbState state;
  final VoidCallback? onConfigure;
  final VoidCallback? onMatch;
  final VoidCallback? onRematch;
  final VoidCallback? onSelectSeason;
  final VoidCallback? onRetry;
  final bool allSeasons;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 仅「站点被规则禁用」时整块不渲染（`04` §3.1）。
    // 「未配置」必须渲染——否则用户没有进入 TMDB 设置页的入口。
    if (!state.shouldRender) return const SizedBox.shrink();

    // 状态行现在直接铺在背景图上（本轮去掉页面级玻璃面）。它右侧的动作是
    // 文本按钮，主题里的 primary 压在任意底图上会掉对比度，所以套上与顶栏
    // 同一份 glassChromeControlTheme（控件墨色取 onSurface），而不是把面板
    // 加回来。
    return Theme(
      data: glassChromeControlTheme(theme),
      child: SizedBox(
        height: tmdbStatusBarHeight,
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            // 左右不再缩进：外层已经是正文的 16，再缩一次会让这一行的文字与
            // 右侧按钮比「线路」「选集」右移 16px（用户 2026-11-12 反馈
            // 「切换季度这一行开头和其他行没对齐」）。
            //
            // 行首的 `movie_filter` 图标也去掉（用户同一条反馈）：这一行要读的是
            // 「片名 + 第几季」，图标既不增加信息量，又占掉 32px 的起始位。
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(child: _buildBody(context)),
                const SizedBox(width: AppSpace.sm),
                ..._buildActions(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    switch (state.phase) {
      case TmdbLoadPhase.disabled:
        // 走到这里只可能是「未配置」（站点禁用已被 shouldRender 挡住）。
        return Text(
          '未配置 TMDB',
          key: const ValueKey('tmdb-status-unconfigured'),
          style: theme.textTheme.bodyMedium,
        );
      case TmdbLoadPhase.loading:
        return const _SkeletonLine(width: 160);
      case TmdbLoadPhase.failed:
        return Text(
          describeTmdbFailure(state.error),
          key: const ValueKey('tmdb-status-error'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.error,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        );
      case TmdbLoadPhase.idle:
        return const SizedBox.shrink();
      case TmdbLoadPhase.ready:
        if (!state.hasMatch) {
          return Text(
            '未匹配 TMDB',
            key: const ValueKey('tmdb-status-unmatched'),
            style: theme.textTheme.bodyMedium,
          );
        }
        return Text(
          tmdbStatusSummary(
            title: state.item?.title ?? '',
            isTv: state.item?.isTv == true,
            selectedSeason: state.selectedSeason,
            seasonNumbers: state.seasonEpisodeCounts.keys.toList(),
            allSeasons: allSeasons,
          ),
          key: const ValueKey('tmdb-status-matched'),
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
    }
  }

  List<Widget> _buildActions(BuildContext context) {
    switch (state.phase) {
      case TmdbLoadPhase.disabled:
        return [
          FilledButton.tonal(
            key: const ValueKey('tmdb-configure'),
            onPressed: onConfigure,
            style: _statusFilledStyle,
            child: const Text('去设置'),
          ),
        ];
      case TmdbLoadPhase.idle:
        return const [];
      case TmdbLoadPhase.loading:
        return const [
          SizedBox(
            width: 18,
            height: 18,
            child: LoadingBlock(center: false, size: 18),
          ),
        ];
      case TmdbLoadPhase.failed:
        return [
          TextButton(
            key: const ValueKey('tmdb-retry'),
            onPressed: onRetry,
            style: _statusTextStyle,
            child: const Text('重试'),
          ),
        ];
      case TmdbLoadPhase.ready:
        if (!state.hasMatch) {
          return [
            FilledButton.tonal(
              key: const ValueKey('tmdb-match'),
              onPressed: onMatch,
              style: _statusFilledStyle,
              child: const Text('匹配 TMDB'),
            ),
          ];
        }
        return [
          // 站点页的季度区退场后，这里是**唯一**的季度入口，所以不再用
          // `selectedSeason >= 0` 做条件——「季度未确定」恰恰最需要手动改绑
          // （原先那个分支由季度区里的「选择季度」按钮承担，它已经退场）。
          if (onSelectSeason != null && state.item?.isTv == true)
            TextButton(
              key: const ValueKey('tmdb-select-season'),
              onPressed: onSelectSeason,
              style: _statusTextStyle,
              // 文案直说它做什么（原「仅选季度」是给第二入口用的）。
              child: const Text('切换季度'),
            ),
          TextButton(
            key: const ValueKey('tmdb-rematch'),
            onPressed: onRematch,
            style: _statusTextStyle,
            child: const Text('重新匹配'),
          ),
        ];
    }
  }
}

class _SkeletonLine extends StatelessWidget {
  const _SkeletonLine({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: width,
      height: 16,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}

/// 季度文案（`docs/phase6/design/03` §2.2）。
///
/// 顶层而不是私有静态：季度按钮与 chip 条都要用。
String _seasonLabel(int season) => season == 0 ? '特别篇' : '第 $season 季';

/// 状态条正文：**这是什么** + **现在看的是第几季**。
///
/// 这里**没有评分参数**，是刻意的：评分已经在简介上方的评分标签行里显示，
/// 状态条再写一次就是同一屏两次同一个数（用户反馈 2026-11-12）。空出来的
/// 位置放季度——站点页原来独占一行的季度选择器已整行退场，季度不能跟着消失。
///
/// 抽成纯函数（而不是内联在 `_buildBody`）是为了让这条约定有可断言的落点：
/// 想加回评分就得改签名，而签名是被用例锁住的。
String tmdbStatusSummary({
  required String title,
  required bool isTv,
  required int selectedSeason,
  List<int> seasonNumbers = const [],
  bool allSeasons = false,
}) {
  if (!isTv) return 'TMDB · $title';
  final seasons = seasonNumbers.toSet().toList()..sort();
  if (allSeasons && seasons.length > 1) {
    return 'TMDB · $title · 全部 ${seasons.length} 季';
  }
  // 季度尚未解析时，单一 TMDB 季集表本身已足以确定所显示的季度；
  // 导航源仅按全季卡片展示，不应沿用来源线路的旧季度。
  final resolvedSeason = selectedSeason >= 0
      ? selectedSeason
      : seasons.length == 1
      ? seasons.single
      : -1;
  final season = resolvedSeason >= 0
      ? ' · ${_seasonLabel(resolvedSeason)}'
      : ' · 季度待定';
  return 'TMDB · $title$season';
}

/// 季度按钮的文案（`docs/phase6/design/03` §2.2）。
///
/// 季度区里那句「现在是什么季度」的说明文字。
String tmdbSeasonStatusLabel(TmdbState state) {
  final season = state.selectedSeason;
  return season >= 0 ? '当前季度：${_seasonLabel(season)}' : '未确定季度';
}

/// 季度 chip 条（`docs/phase6/design/03` §3）。
///
/// 站点详情页与纯 TMDB 详情页**共用**这一个实现：同一个概念只有一种视觉。
/// 它是纯展示组件（不依赖 `TmdbState`），因此两页都能用。
///
/// ## [selectableSeasons] 的语义（保留既有约定）
///
/// **空 = 全部不可点击（只展示）**，与 `TmdbDetailView` 原有语义一致
/// （`tmdb_detail_view.dart` 的该字段注释：「为空但 `seasons` 非空时只展示不可切换」）。
///
/// 注意**不要**写成 `selectableSeasons.isEmpty || contains(...)`：
/// 纯 TMDB 页传的是「已解析的可选季度」，解析不出时就是空——
/// 「空即可点」会让用户选到未确证的季度。
/// 站点页的季度本来就都是可选的，它显式传全量（见 `TmdbSeasonSelector`）。
class SeasonChipStrip extends StatelessWidget {
  const SeasonChipStrip({
    super.key,
    required this.seasons,
    required this.selectedSeason,
    this.selectableSeasons = const [],
    this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
    this.switcherKey = 'tmdb-season-switcher',
    this.chipKeyPrefix = 'tmdb-season',
  });

  /// 全部季度号（升序）。
  final List<int> seasons;

  /// 当前选中的季度。
  final int selectedSeason;

  /// 可切换的季度号；**为空表示全部不可切换**（只展示）。
  final List<int> selectableSeasons;

  final ValueChanged<int>? onChanged;

  /// 内容内边距。
  final EdgeInsets padding;

  /// chip 条容器的 key。站点页与纯 TMDB 页各用各的字面值，避免同树冲突。
  final String switcherKey;

  /// 各季 chip 的 key 前缀。
  ///
  /// **与 [switcherKey] 分开**而不是从它推导：站点页的既有字面值是
  /// 容器 `tmdb-season-switcher` + chip `tmdb-season-<n>`
  /// （`phase4_tmdb_ui_test` 按它们断言），推导会算出 `tmdb-season-switcher-1`。
  final String chipKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final ordered = tmdbSeasonDisplayOrder(seasons);
    // 单季无 chip 条（与站点页一致）：一个 chip 的「切换」没有意义。
    if (ordered.length <= 1) return const SizedBox.shrink();
    return SizedBox(
      height: tmdbSeasonSelectorHeight,
      // 季数多到溢出时用鼠标左右拖。
      child: HorizontalMouseDrag(
        child: ListView.separated(
          key: ValueKey(switcherKey),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(
            horizontal: padding.horizontal / 2,
            vertical: 6,
          ),
          itemCount: ordered.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final season = ordered[index];
            final selectable =
                selectableSeasons.contains(season) && onChanged != null;
            return ChoiceChip(
              key: ValueKey('$chipKeyPrefix-$season'),
              label: Text(_seasonLabel(season)),
              selected: season == selectedSeason,
              onSelected: selectable ? (_) => onChanged!(season) : null,
            );
          },
        ),
      ),
    );
  }
}

/// 季度选择器（`04` §4.1）。
///
/// **2026-11-12 起没有运行时调用点**：站点详情页的季度整行退场（「第几季」写进
/// TMDB 状态条），纯 TMDB 页用的是 [SeasonChipStrip]。保留它是因为季度用例
/// （`phase6_season_controls_test`）用它锁定「哪些季度可选 / 未确定季度怎么说明」
/// 这套规则；规则搬走时，这里与那些用例一起删。
class TmdbSeasonSelector extends StatelessWidget {
  const TmdbSeasonSelector({
    super.key,
    required this.state,
    this.onChanged,
    this.onSelectManual,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
    this.showManualEntry = true,
  });

  final TmdbState state;
  final ValueChanged<int>? onChanged;
  final VoidCallback? onSelectManual;

  /// 内容内边距（纯 TMDB 页传 `EdgeInsets.zero` 以贴合其内容列）。
  final EdgeInsets padding;

  /// 是否允许手动改绑。
  ///
  /// 默认 `true`。为 `false` 时季度按钮**渲染但禁用**——
  /// 与整块隐藏相比，禁用态仍能告诉用户「这里可以换季」，
  /// 只是当前上下文不允许（`DESIGN.md`：不要给点了没反应的假入口，
  /// 但也不要把能力藏起来）。
  final bool showManualEntry;

  /// 季度区只保留**一个**入口：chip 条 + 「选择季度」按钮（用户决策 2026-11-11）。
  ///
  /// 原先还有一个「第 N 季 ▾」下拉按钮，点它与点按钮都开同一个季度对话框，
  /// 而它旁边又挂着 chip 条——同一件事三个控件，用户要先分辨点哪个。
  /// 现在：**要切季就点 chip**（一步），需要手动改绑才点「选择季度」（开对话框）。
  /// 单季没有 chip 条，按钮仍常驻，改绑入口不丢。
  @override
  Widget build(BuildContext context) {
    if (!state.shouldRender || !state.hasMatch) return const SizedBox.shrink();
    final item = state.item;
    if (item == null || !item.isTv) return const SizedBox.shrink();

    final seasons = state.availableSeasons;
    // `showManualEntry=false` 时**渲染但禁用**：与整块隐藏相比，禁用态仍能
    // 告诉用户「这里可以换季」，只是当前上下文不允许（DESIGN.md：不给点了
    // 没反应的假入口，但也不要把能力藏起来）。
    final manual = TextButton(
      key: const ValueKey('tmdb-choose-season'),
      onPressed: showManualEntry ? onSelectManual : null,
      child: const Text('选择季度'),
    );
    return SizedBox(
      height: tmdbSeasonSelectorHeight,
      child: Row(
        children: [
          if (seasons.length > 1)
            Expanded(
              child: SeasonChipStrip(
                seasons: seasons,
                selectedSeason: state.selectedSeason,
                // 站点页的季度本来就都是可选的（`availableSeasons` 已过可播放季度
                // 解析），因此显式传全量而不是留空——空值语义是「只展示不可切换」。
                selectableSeasons: seasons,
                onChanged: onChanged,
                padding: padding,
                switcherKey: 'tmdb-season-switcher',
                chipKeyPrefix: 'tmdb-season',
              ),
            )
          else
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(left: padding.left),
                child: Text(
                  // 单季/未确定季度时，用一句话说明当前状态（原先靠按钮文字承担）。
                  tmdbSeasonStatusLabel(state),
                  key: const ValueKey('tmdb-season-context'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          const SizedBox(width: AppSpace.sm),
          manual,
        ],
      ),
    );
  }
}

/// 选集区渲染辅助（`02` §4.7）。
///
/// **不补集**：不生成线路没有的剧集。
/// **不丢集**：未分类（`-1`）的集永远保留。
abstract final class TmdbEpisodeRenderPolicy {
  /// 按季度过滤线路剧集。
  ///
  /// - `availableSeasons` 为空 → 返回全部（退化为扁平列表）；
  /// - 否则只保留 `season == selectedSeason` 的集**以及所有未分类的集**；
  /// - **过滤结果为空时返回全部集**（`design/03` §5.2）：详见函数末尾注释。
  static List<VodEpisode> filter({
    required List<VodEpisode> episodes,
    required List<int> availableSeasons,
    required int selectedSeason,
    required int Function(VodEpisode episode) seasonOf,
  }) {
    if (availableSeasons.isEmpty) return episodes;
    final result = <VodEpisode>[];
    for (final episode in episodes) {
      final season = seasonOf(episode);
      // 未分类的集无法被证明不属于当前季 → 必须保留（不得丢集）
      if (season < 0 || season == selectedSeason) result.add(episode);
    }
    // 过滤结果为空 → 回退全部集（`docs/phase6/design/03` §5.2）。
    //
    // 宁可显示「可能不对季」的集，也不能显示空白——用户会以为剧集丢了。
    // 这与 `DESIGN.md` 的「不丢集」纪律一致，也对齐上游
    // `computeVisibleEpisodes` 的 `visible.isEmpty() ? episodes : visible`。
    return result.isEmpty ? episodes : result;
  }

  /// 强制断言辅助：渲染数量必须等于该季线路剧集数（不得补集）。
  static bool matchesSeasonEpisodeCount({
    required List<VodEpisode> rendered,
    required List<VodEpisode> sourceEpisodes,
    required int selectedSeason,
    required int Function(VodEpisode episode) seasonOf,
  }) {
    if (rendered.length > sourceEpisodes.length) return false;
    final expected = sourceEpisodes.where((e) {
      final season = seasonOf(e);
      return season < 0 || season == selectedSeason;
    }).length;
    return rendered.length == expected;
  }
}

/// 手动匹配弹窗（`04` §5.1）。
class TmdbSeasonDialog extends StatelessWidget {
  const TmdbSeasonDialog({
    super.key,
    required this.tmdbSeasons,
    required this.seasonCounts,
    required this.sourceEpisodeCount,
    this.currentSeason,
    this.canAutoSlice = false,
    this.aiReady = false,
  });

  final List<int> tmdbSeasons;
  final Map<int, int> seasonCounts;
  final int sourceEpisodeCount;
  final int? currentSeason;

  /// `canSliceBySeasonCounts` 为真时「按集号自动切片」可用。
  final bool canAutoSlice;

  /// AI 服务是否就绪。未就绪时 AI 项引导去设置页（`04` §7.1）。
  final bool aiReady;

  /// 风险提示阈值：`|季度集数 - 线路集数| > max(2, 20%)`。
  static bool needsRiskWarning({
    required int seasonEpisodeCount,
    required int sourceEpisodeCount,
  }) {
    final threshold = (sourceEpisodeCount * 0.2).floor();
    final limit = threshold > 2 ? threshold : 2;
    return (seasonEpisodeCount - sourceEpisodeCount).abs() > limit;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassAlertDialog(
      key: const ValueKey('tmdb-season-dialog'),
      constraints: const BoxConstraints(maxWidth: 528),
      title: const Text('选择 TMDB 季度'),
      content: SizedBox(
        width: 480,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .64,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  key: const ValueKey('tmdb-season-auto'),
                  title: const Text('自动（清除手动绑定）'),
                  selected: currentSeason == null,
                  onTap: () => Navigator.of(context).pop(_SeasonChoice.auto),
                ),
                ListTile(
                  key: const ValueKey('tmdb-season-auto-slice'),
                  title: const Text('按集号自动切片'),
                  subtitle: canAutoSlice
                      ? null
                      : const Text('当前线路集数与 TMDB 季集数不匹配，无法安全自动切分'),
                  enabled: canAutoSlice,
                  onTap: canAutoSlice
                      ? () => Navigator.of(context).pop(_SeasonChoice.autoSlice)
                      : null,
                ),
                ListTile(
                  key: const ValueKey('tmdb-season-keep-original'),
                  title: const Text('保持原始集列表'),
                  onTap: () =>
                      Navigator.of(context).pop(_SeasonChoice.keepOriginal),
                ),
                // AI 项（`docs/phase6/design/04` §7.1）。
                //
                // 位置：在「保持原始集列表」之后、「各季」之前——AI 是**另一条**
                // 取得绑定的途径（结果仍需预览确认），与上面三个手动项同组，
                // 而不属于下面那一列“直接选定某一季”。
                //
                // 未配置时不隐藏这一项而是引导去设置：隐藏会让用户永远不知道
                // 有 AI 能力（Phase 4 的 TMDB 入口就是在这一点上踩过坑）。
                ListTile(
                  key: const ValueKey('tmdb-season-ai'),
                  leading: const Icon(Icons.auto_awesome),
                  title: const Text('AI 识别剧集/季度'),
                  subtitle: aiReady ? null : const Text('未配置 AI 服务，点击前往设置'),
                  onTap: () => Navigator.of(
                    context,
                  ).pop(aiReady ? _SeasonChoice.ai : _SeasonChoice.aiSettings),
                ),
                const SizedBox(height: 1),
                for (final season in tmdbSeasonDisplayOrder(tmdbSeasons))
                  ListTile(
                    key: ValueKey('tmdb-season-option-$season'),
                    title: Text(season == 0 ? '特别篇' : '第 $season 季'),
                    subtitle: Text(
                      '${seasonCounts[season] ?? 0} 集'
                      '${needsRiskWarning(seasonEpisodeCount: seasonCounts[season] ?? 0, sourceEpisodeCount: sourceEpisodeCount) ? ' · ⚠ 与线路集数差异较大，请确认' : ''}',
                    ),
                    selected: currentSeason == season,
                    onTap: () => Navigator.of(context).pop(season),
                  ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    '当前线路：$sourceEpisodeCount 集',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 季度绑定弹窗的选择结果。
enum _SeasonChoice { auto, autoSlice, keepOriginal, ai, aiSettings }

/// 把弹窗返回值翻译为语义化结果。
///
/// 语义化类型定义在 `lib/core/tmdb_season.dart`（纯逻辑层），此处转出以便 UI 层
/// 只依赖一个模块。
TmdbSeasonChoice? decodeSeasonChoice(Object? value) {
  if (value is int) return TmdbSeasonNumber(value);
  if (value is _SeasonChoice) {
    return switch (value) {
      _SeasonChoice.auto => const TmdbSeasonAuto(),
      _SeasonChoice.autoSlice => const TmdbSeasonAutoSlice(),
      _SeasonChoice.keepOriginal => const TmdbSeasonKeepOriginal(),
      _SeasonChoice.ai => const TmdbSeasonAi(),
      _SeasonChoice.aiSettings => const TmdbSeasonAiSettings(),
    };
  }
  return null;
}

/// 相关视频条目（`04` §7.2）。
///
/// 点击用系统默认浏览器打开；打开失败时提供「复制链接」兜底。
/// **不做应用内播放**。
class TmdbVideoTile extends StatelessWidget {
  const TmdbVideoTile({
    super.key,
    required this.video,
    this.onOpen,
    this.onCopy,
  });

  final TmdbVideo video;

  /// 打开地址（由调用方注入，便于测试与无浏览器环境降级）。
  final Future<bool> Function(String url)? onOpen;
  final Future<void> Function(String url)? onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      key: ValueKey('tmdb-video-${video.identity}'),
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            // 缩略图保持 168×94.5，与详情页原有密度一致。
            SizedBox(
              width: 168,
              height: 168 * 9 / 16,
              child: ClipRRect(
                borderRadius: AppRadius.smAll,
                child: PosterImage(url: video.thumbnailUrl, background: false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.name,
                    // w600 在中文字体上没有真 Medium，会走合成加粗（DESIGN.md
                    // 的 Real-Weight Rule）；标题只用 400 / 700 两档。
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${video.displayType} · ${video.scopeLabel}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              key: ValueKey('tmdb-video-open-${video.identity}'),
              tooltip: '用浏览器打开',
              icon: const Icon(Icons.open_in_new),
              onPressed: () async {
                final url = video.watchUrl;
                final opened = await onOpen?.call(url) ?? false;
                if (!opened) {
                  await onCopy?.call(url);
                  if (context.mounted) {
                    showToast('无法打开浏览器，已复制链接');
                  }
                }
              },
            ),
            IconButton(
              key: ValueKey('tmdb-video-copy-${video.identity}'),
              tooltip: '复制链接',
              icon: const Icon(Icons.link),
              onPressed: () async {
                await onCopy?.call(video.watchUrl);
                if (context.mounted) {
                  showToast('已复制链接', kind: ToastKind.success);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 复制文本到剪贴板（默认实现，供 [TmdbVideoTile] 使用）。
Future<void> copyToClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));

/// Rounded silhouette for native Material popup routes.
class ContentMenuBorder extends RoundedRectangleBorder {
  const ContentMenuBorder(ThemeData _) : super(borderRadius: AppRadius.lgAll);
}

class ContentGlassViewport extends StatelessWidget {
  const ContentGlassViewport({
    super.key,
    required this.child,
    this.underlap = false,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final bool underlap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (!underlap) {
      return GlassPane(blurBackdrop: false, padding: padding, child: child);
    }
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        const Positioned.fill(
          child: IgnorePointer(
            child: GlassPane(blurBackdrop: false, child: SizedBox.expand()),
          ),
        ),
        Padding(padding: padding, child: child),
      ],
    );
  }
}
