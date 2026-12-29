/// 最近观看与收藏页（§17.2 历史页 / 收藏页，§15）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../core/app_error.dart';
import '../core/history_aggregation.dart';
import '../core/history_grouping.dart';
import '../core/history_scope.dart';
import '../core/history_view.dart';
import '../core/source_key.dart';
import '../core/startup_probe.dart';
import '../services/history_poster_repair.dart';
import '../services/storage.dart';
import '../services/tmdb_history.dart';
import '../state/app_state.dart';
import '../core/protocol.dart';
import '../core/push_parser.dart';
import 'glass_dialog.dart';
import 'poster_caption_metrics.dart';
import 'poster_image.dart';
import 'browse_pages.dart';
import 'common.dart';
import 'history_cross_source.dart';
import 'history_entry_detail.dart';
import 'playback_resume.dart';
import 'shell_dock_insets.dart';
import 'tokens.dart';
import 'glass_chrome.dart';
import 'viewing_report_page.dart';
import 'ai_integration_widgets.dart';
import 'toast.dart';

// `restoreHistoryPlaybackTarget` 已下沉到服务层（`proxy_server.dart`）；
// 这里重新导出，保持既有测试与调用方的 import 不变。
export '../services/proxy_server.dart' show restoreHistoryPlaybackTarget;

/// 历史卡片的目标列宽。
///
/// 与首页海报墙（`browse_pages.dart` 的 `_poster*`）是**同一套尺度**：
/// `DESIGN.md` 的「内容网格」写明全站共用「目标列宽 150px、列间距 14px、
/// 网格内边距 16px、海报下方文字区高 40px」。首页那份是文件私有常量，这里
/// 只能各自声明——**改动时必须两处一起改**，否则两块海报墙的尺度会分叉。
const double _historyCardTargetWidth = 150;

/// 历史卡片列间距（= 首页海报墙的列间距，见上）。
const double _historyCardSpacing = 14;

/// Caption reserve at ordinary text sizes, excluding the poster gap.
const double _historyCaptionHeight = 44;

// 仅在主壳内将屏外预建距离缩短到 64 像素，独立页沿用 Flutter 默认值。
ScrollCacheExtent? _libraryCacheExtent(BuildContext context) =>
    shellDockBottomInsetOf(context) > 0
        ? const ScrollCacheExtent.pixels(64)
        : null;

/// 海报格度量：最近观看与收藏共用（`DESIGN.md` 的「内容网格」一套尺度）。
///
/// 为什么不用 `SliverGridDelegateWithMaxCrossAxisExtent`：它的
/// `mainAxisExtent` 是固定值，窗口变窄时列宽变小、高度不变，海报会被
/// 压成非 2:3 或被裁切。这里列宽已知，格子高度就能精确算成
/// 「海报 2:3 + 文字区」。
///
/// 与首页海报墙（`browse_pages.dart#_gridDelegate`）同一套算法：那份是文件
/// 私有常量，改动时必须与 [_historyCardTargetWidth] 一起改。
SliverGridDelegate _posterGridDelegate(
  BuildContext context,
  double maxWidth,
  Iterable<({String title, String? subtitle})> captions, {
  PosterCaptionCache? cache,
  double progressExtent = 0,
}) {
  final usable = maxWidth - AppSpace.lg * 2;
  final columns = (usable / (_historyCardTargetWidth + _historyCardSpacing))
      .round()
      .clamp(2, 12);
  final cellWidth = (usable - (columns - 1) * _historyCardSpacing) / columns;
  final caption = posterCaptionExtent(
    context,
    width: cellWidth,
    minimum: _historyCaptionHeight - progressExtent,
    captions: captions,
    cache: cache,
  );
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: _historyCardSpacing,
    mainAxisSpacing: AppSpace.sm,
    mainAxisExtent: cellWidth * 1.5 + progressExtent + AppSpace.xs + caption,
  );
}

class _HistoryToolbar extends StatelessWidget {
  const _HistoryToolbar({required this.search, required this.actions});

  final Widget search;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final wide = constraints.maxWidth >= 900 * scale;
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: wide
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            flex: wide ? 1 : 0,
            fit: wide ? FlexFit.tight : FlexFit.loose,
            child: search,
          ),
          SizedBox(width: wide ? 12 : 0, height: wide ? 0 : 8),
          Wrap(
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: actions,
          ),
        ],
      );
    },
  );
}

/// 历史范围开关：只看当前播放源 / 看全部源。
///
/// 桥接后每台安卓设备上的每个源都是一条独立配置记录，站点 key 会重名
/// （都是 `csp_xxx`），不隔离就会出现跨源串进度。默认按源隔离；
/// 对齐安卓的 `global_history_mode` 开关（用户反馈 2026-10-26）。
class _HistoryScopeSwitch extends StatelessWidget {
  const _HistoryScopeSwitch({required this.state, required this.onChanged});

  final AppState state;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final global = state.historyScopeIsGlobal;
    return Tooltip(
      message: global ? '当前显示全部播放源的历史' : '当前只显示当前播放源的历史',
      child: OutlinedButton.icon(
        key: const ValueKey('history-scope-switch'),
        onPressed: () async {
          await state.setHistoryScope(
            global ? UiHistoryScope.source : UiHistoryScope.global,
          );
          onChanged();
        },
        icon: Icon(global ? Icons.public : Icons.filter_alt_outlined),
        label: Text(global ? '全部来源' : '当前来源'),
      ),
    );
  }
}

/// 历史聚合模式开关：同名作品合并 / 每集独立。
///
/// 用户 2026-10-27：「历史记录需要支持同名聚合……最好是默认这种模式同时保留
/// 现在没集独立的历史记录格式允许用户手动切换」。因此这里做成一个两态开关
/// （聚合 ↔ 逐条），默认聚合，选择落进 preferences。
class _HistoryAggregationSwitch extends StatelessWidget {
  const _HistoryAggregationSwitch({
    required this.state,
    required this.onChanged,
  });

  final AppState state;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final off = state.historyAggregationIsOff;
    return Tooltip(
      message: off ? '当前每集一条独立历史；点此改为按同名作品聚合' : '当前按同名作品聚合；点此改为每集一条独立历史',
      child: OutlinedButton.icon(
        key: const ValueKey('history-aggregation-switch'),
        onPressed: () async {
          await state.setHistoryAggregation(
            off ? UiHistoryAggregation.tmdb : UiHistoryAggregation.off,
          );
          onChanged();
        },
        icon: Icon(off ? Icons.view_list_outlined : Icons.layers_outlined),
        label: Text(off ? '逐集' : '聚合'),
      ),
    );
  }
}

/// 非当前源的来源角标。
///
/// 为什么用主题色而不是固定色：角标落在海报上，海报画面色彩不可控，
/// 固定的半透明白/黑在某些封面上会不可读（与 [_HistoryBadge] 同一理由）。
class _HistorySourceChip extends StatelessWidget {
  const _HistorySourceChip({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiaryContainer.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.swap_horiz,
            size: 11,
            color: theme.colorScheme.onTertiaryContainer,
          ),
          const SizedBox(width: 2),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onTertiaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.state,
    this.shellUnderlap = false,
    this.recoveryActions,
  });

  final bool shellUnderlap;
  final Widget? recoveryActions;

  final AppState state;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  String _keyword = '';

  /// 删除模式状态机（`docs/phase6/design/01` §3.1）。
  ///
  /// 纯逻辑在 `core/history_view.dart`（不依赖 Flutter），这里只持有实例。
  HistoryViewState _view = HistoryViewState.initial;

  AppState get _state => widget.state;

  bool _posterRepairScheduled = false;
  final _captionCache = PosterCaptionCache();

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  void _fontsChanged() => setState(_captionCache.clear);

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    super.dispose();
  }

  /// 当前展示的历史记录（拍平，供既有按条逻辑使用）。
  List<PlaybackHistory> get _items => _state.measureStartup(
    StartupTask.historyRead,
    () => _keyword.isEmpty
        ? _state.historyLibrary()
        : _state.searchHistoryLibrary(_keyword),
  );

  /// 空态。
  ///
  /// 「当前来源」按源严格过滤（`05` §6.1）之后，页面为空**不等于**没有历史：
  /// 全部来源里可能还有一屏看不见的记录，也可能全是归属不到源的老记录。
  /// 这时还写「暂无播放记录 / 播放任意剧集后会自动记录进度」就是假话，用户
  /// 会反复播放却始终看不到新记录——2026-10-28 反馈的另一面。
  Widget _emptyHistory() {
    final global = _state.historyScopeIsGlobal;
    final total = global ? 0 : _state.historyCount(sourceKey: '');
    if (_keyword.isNotEmpty || global || total == 0) {
      return const EmptyState(
        icon: Icons.history_outlined,
        title: '暂无播放记录',
        message: '播放任意剧集后会自动记录进度。',
      );
    }
    final unclaimed = _state.unclaimedHistoryCount();
    return EmptyState(
      icon: Icons.history_outlined,
      title: '当前来源暂无记录',
      message: unclaimed > 0
          ? '全部来源里还有 $total 条记录，其中 $unclaimed 条归属不到具体播放源'
                '（迁移前的老记录，或同步时判不出来源），只在「全部来源」里显示。'
          : '全部来源里还有 $total 条记录，来自其他播放源。',
      action: TextButton.icon(
        key: const ValueKey('history-empty-show-all'),
        onPressed: () async {
          await _state.setHistoryScope(UiHistoryScope.global);
          if (mounted) setState(() {});
        },
        icon: const Icon(Icons.public, size: 18),
        label: const Text('查看全部来源'),
      ),
    );
  }

  /// 把聚合投影里的代表记录还原成**真实的** PlaybackHistory。
  ///
  /// 为什么需要还原：HistoryGroupInput 是 core/ 的标量投影（不依赖
  /// services/storage.dart），而删除 / 播放 / 详情都要走既有按条 API，
  /// 那些 API 收的是带数据库 id 的 PlaybackHistory。按 id 回查而不是
  /// 重新构造：避免两个模型字段漂移时删错记录。
  PlaybackHistory? _recordOf(HistoryGroupInput input) {
    for (final record in _items) {
      if (record.id == input.id) return record;
    }
    return null;
  }

  ({String title, String? poster, String episodeLabel}) _cardMetadata(
    PlaybackHistory record,
  ) => _state.measureStartup(
    StartupTask.historyMetadata,
    () => _state.historyCardMetadata(record),
  );

  /// 旧版本历史没有保存海报：打开历史页时后台补齐，避免用户看到一屏破图占位。
  /// 按作品去重，最多补 12 个候选；已有图、只读及重复行不占用名额。
  ///
  /// 取图交给 [HistoryPosterRepair] 的三级回退：这里只负责挑候选、写结果、
  /// 重画。**为什么不能只查生效配置**：历史里混着别的播放源，它们的站点在
  /// 自己那份配置里，按生效配置找不到站点时补图就整条被跳过（原缺陷）。
  Future<void> _repairMissingPosters(List<PlaybackHistory> items) async {
    final service = _state.siteService;
    if (service == null) return;
    final candidates = _state.measureStartup(StartupTask.historyPosterScan, () {
      final candidates = <PlaybackHistory>[];
      final seen = <String>{};
      for (final item in items) {
        if (_state.isHistoryReadOnly(item)) continue;
        final hasPic = item.vodPic != null && item.vodPic!.trim().isNotEmpty;
        // 推送行即使有图也要补：推送源给的是网盘 logo，刮削海报才对（安卓同逻辑）。
        if (hasPic && item.siteKey != pushSiteKey) continue;
        final key = '${item.sourceKey}@@@${item.siteKey}@@@${item.vodId}';
        if (seen.add(key)) candidates.add(item);
        if (candidates.length >= 12) break;
      }
      return candidates;
    });
    if (candidates.isEmpty) return;
    final repair = HistoryPosterRepair(
      siteService: service,
      configForSourceKey: _state.configForSourceKey,
      cachedTmdbPosterUrl: (siteKey, vodId) =>
          _state.cachedTmdbPosterUrl(siteKey: siteKey, vodId: vodId),
      // 生效源也要用合并后的配置：本地爬虫源只在那里，否则本地源的历史补不了图。
      fallbackConfig: _state.effectiveConfig,
    );
    var changed = false;
    for (final item in candidates) {
      if (item.siteKey != pushSiteKey &&
          (_cardMetadata(item).poster?.trim().isNotEmpty ?? false)) {
        continue;
      }
      // 推送行：先用 TMDB 匹配记录的海报（按标题域回退，旧记录换了 vod id 也能命中）。
      if (item.siteKey == pushSiteKey) {
        final scraped = _state
            .pushMatchedItem(vodId: item.vodId, title: item.vodName)
            ?.posterUrl
            ?.trim();
        if (scraped != null && scraped.isNotEmpty) {
          _state.updateHistoryPoster(item, scraped);
          changed = true;
          continue;
        }
      }
      // 单条旧记录补图失败不影响历史列表和继续播放。
      final poster = await repair.posterFor(item);
      if (poster == null || poster.trim().isEmpty) continue;
      _state.updateHistoryPoster(item, poster);
      changed = true;
    }
    if (changed && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _state.historyMetadataRevision,
    builder: (context, _) => _buildHistory(context),
  );

  Widget _buildHistory(BuildContext context) {
    final items = _items;
    // 首帧补图沿用这一帧的完整记录，不二次读库；后续构建仍按当前条件重读。
    if (!_posterRepairScheduled) {
      _posterRepairScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_repairMissingPosters(items));
      });
    }
    final (itemsById, hasDeletable) = _state.measureStartup(
      StartupTask.historyIndex,
      () {
        final byId = <int, PlaybackHistory>{};
        var deletable = false;
        for (final item in items) {
          byId[item.id] = item;
          deletable = deletable || !_state.isHistoryReadOnly(item);
        }
        return (byId, deletable);
      },
    );
    final groups = _state.measureStartup(
      StartupTask.historyGroup,
      () => _state.historyGroups(keyword: _keyword, records: items),
    );
    if (groups.isEmpty) _captionCache.clear();
    final seasonCards = _state.measureStartup(
      StartupTask.historySeasonCards,
      _state.seasonHistoryCards,
    );
    // Esc 退出删除态（`design/01` §3.1 的「退出方式」列）。
    //
    // 用 `CallbackShortcuts` + `Focus(autofocus: true)`，与播放页同一套写法
    // （`player_page.dart` 的 `buildPlayerShortcuts`）：无需自建 `Intent` 类，
    // 且不需要 `Actions` 映射。
    //
    // 只在非 `none` 态才消费 Esc：否则会把 Esc 从壳层其它控件手里抢走。
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_view.mode != HistoryViewMode.none) _exitDeleteMode();
        },
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, page) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.shellUnderlap)
                const SizedBox(height: kShellContentTopInset),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Material(
                  type: MaterialType.transparency,
                  child: _HistoryToolbar(
                    search: TextField(
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search),
                        hintText: '搜索片名或剧集名',
                      ),
                      onChanged: (value) => setState(() {
                        final next = value.trim();
                        _keyword = next;
                        // 搜索词变化**不退出**模式，但多选态下必须清空已选
                        // （否则会删到看不见的条目，`design/01` §3.2）。
                        // `withKeyword` 在值未变时返回同一实例，所以这里
                        // 无条件调用是安全的——它不会把用户刚勾的项清掉。
                        _view = _view.withKeyword(next);
                      }),
                    ),
                    actions: [
                      // 工具栏按模式渲染（`design/01` §3.1）：
                      // 多选态下只留「取消」在工具栏，其余动作在下面的多选工具栏里。
                      if (_view.mode == HistoryViewMode.none) ...[
                        // 列表为空时**两个删除入口都不渲染**（§3.2）。
                        // 历史范围开关（对齐安卓 `global_history_mode`）：默认只看
                        // **当前播放源**，开了才看全部源。
                        _HistoryScopeSwitch(
                          state: _state,
                          onChanged: () => setState(() {}),
                        ),
                        const SizedBox(width: 8),
                        _HistoryAggregationSwitch(
                          state: _state,
                          onChanged: () => setState(() {}),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          key: const ValueKey('history-viewing-report'),
                          onPressed: _openViewingReport,
                          icon: const Icon(Icons.insights_outlined),
                          label: const Text('观影报告'),
                        ),
                        IconButton(
                          key: const ValueKey('history-ai-business'),
                          tooltip: 'AI历史推荐与画像',
                          onPressed: () => openAiBusiness(context, _state),
                          icon: const Icon(Icons.auto_awesome_outlined),
                        ),
                        const SizedBox(width: 8),
                        if (hasDeletable)
                          OutlinedButton.icon(
                            key: const ValueKey('history-bulk-delete'),
                            onPressed: () => setState(
                              () => _view = _view.enterMultiSelect(),
                            ),
                            icon: const Icon(Icons.checklist_outlined),
                            label: const Text('批量删除'),
                          ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          key: const ValueKey('history-clear-all'),
                          onPressed: _confirmClearAll,
                          icon: const Icon(Icons.delete_sweep_outlined),
                          label: const Text('清空历史'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (_state.database == null)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Text('本地存储不可用，播放历史暂不记录。'),
                ),
              // 删除态提示条（`design/01` §3.1）。
              //
              // 删掉最后一条 → 列表为空 → 自动回到 `none`（§3.2），提示条随之消失。
              if (_view.mode == HistoryViewMode.singleDelete)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    children: [
                      const Expanded(child: Text('删除模式：点击卡片即删除该条记录')),
                      TextButton(
                        key: const ValueKey('history-delete-done'),
                        onPressed: _exitDeleteMode,
                        child: const Text('完成'),
                      ),
                    ],
                  ),
                ),
              // 多选态工具栏（`design/01` §3.1、§3.3）。
              if (_view.mode == HistoryViewMode.multiSelect)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _view.selectedIds.isEmpty
                              ? '批量删除：勾选要删除的记录'
                              : '已选 ${_view.selectedIds.length} 条',
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('history-select-all'),
                        // 只勾**当前可见**的（§3.2）：搜索后被挡住的不得被勾。
                        onPressed: () => setState(
                          () => _view = _view.selectAll([
                            for (final item in items)
                              if (!_state.isHistoryReadOnly(item)) item.id,
                          ]),
                        ),
                        child: const Text('全选'),
                      ),
                      TextButton(
                        key: const ValueKey('history-delete-selected'),
                        // 未勾选时**禁用**（`DESIGN.md`：一个点了什么也没有的
                        // 按钮比没有按钮更糟）。
                        onPressed: _view.canDeleteSelected
                            ? _confirmDeleteSelected
                            : null,
                        child: Text('删除选中(${_view.selectedIds.length})'),
                      ),
                      TextButton(
                        key: const ValueKey('history-cancel-select'),
                        onPressed: () =>
                            setState(() => _view = _view.exitMode()),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ),
              if (widget.recoveryActions case final actions?)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: actions,
                  ),
                ),
              const SizedBox(height: 1),
              // 季度历史卡片（`02` §7.1）：同一节目的每季一张卡片。
              // 删除语义按 §7.4 分级：删季度卡片不删同节目其他季度；
              // 「删除整部节目」是独立二级操作，需二次确认。
              if (seasonCards.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 12, 12, 4),
                  child: Text('季度进度'),
                ),
                for (final card in seasonCards)
                  ListTile(
                    key: ValueKey('season-card-${card.displayKey}'),
                    dense: true,
                    leading: const Icon(Icons.playlist_play),
                    title: Text(
                      '${card.identity?.key ?? '?'} · ${card.seasonLabel} · '
                      '第 ${card.episodeNumber} 集',
                    ),
                    subtitle: Text(
                      '${card.representative.sourceEpisodeName} · '
                      '${card.progressPercent}% · 来源 ${card.representative.sourceFlag}'
                      '${card.sources.length > 1 ? ' （共 ${card.sources.length} 个来源）' : ''}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '删除该季度进度（不影响同节目其他季度）',
                          onPressed: () {
                            final identity = card.identity;
                            if (identity == null) return;
                            _state.deleteSeasonProgress(
                              media: identity,
                              seasonNumber: card.seasonNumber,
                            );
                            setState(() {});
                          },
                          icon: const Icon(Icons.delete_outline, size: 18),
                        ),
                        IconButton(
                          tooltip: '删除整部节目的全部季度进度（二级操作）',
                          onPressed: () => _confirmDeleteMedia(card),
                          icon: const Icon(
                            Icons.delete_forever_outlined,
                            size: 18,
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 1),
              ],
              Expanded(
                child: Material(
                  type: MaterialType.transparency,
                  child: groups.isEmpty
                      ? _emptyHistory()
                      // 列数必须由**内容区**宽度推出，而不是 `MediaQuery` 的整窗宽：
                      // 壳层左侧有 `NavigationRail`(76) + `VerticalDivider`(1)，整窗宽
                      // 会比内容区宽 77px，列数就会比首页海报墙多算（`design/01` §2.2
                      // 要求两处共用同一套尺度）。
                      : ShellScrollUnderlap(
                          viewportBottom: widget.shellUnderlap
                              ? page.maxHeight
                              : null,
                          builder: (context, constraints, leading) =>
                              GridView.builder(
                                key: const ValueKey('history-grid'),
                                scrollCacheExtent: _libraryCacheExtent(context),
                                padding: EdgeInsets.fromLTRB(
                                  AppSpace.lg,
                                  AppSpace.lg + leading,
                                  AppSpace.lg,
                                  AppSpace.lg + shellDockBottomInsetOf(context),
                                ),
                                gridDelegate: _state.measureStartup(
                                  StartupTask.historyCaptionMeasure,
                                  () => _posterGridDelegate(
                                    context,
                                    constraints.maxWidth,
                                    groups.map(
                                      (group) => (
                                        title: group.representative.vodName,
                                        subtitle: _historySubtitle(
                                          group.representative,
                                        ),
                                      ),
                                    ),
                                    cache: _captionCache,
                                    progressExtent: 4,
                                  ),
                                ),
                                itemCount: groups.length,
                                itemBuilder: (context, index) =>
                                    _buildHistoryCard(
                                      context,
                                      groups[index],
                                      record: itemsById[groups[index].representative.id],
                                    ),
                              ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _historySubtitle(HistoryGroupInput item) {
    if (item.siteKey != pushSiteKey) return item.episodeName;
    final label = pushEpisodeLabel(item.episodeName);
    return label.isEmpty ? item.episodeName : label;
  }

  /// 单张历史卡片（对齐上游 `res/layout/adapter_vod.xml`）。
  ///
  /// 卡片渲染的是**一组**（[HistoryGroup]）：聚合模式下是同名作品合并后的
  /// 一张卡，逐集模式下组内恒为一条记录。两种形态共用同一套尺寸，
  /// 只有角标与副标题不同。
  ///
  /// **片名只渲染一次 `Text`**：`integration_test/phase5_sync_flow_test.dart`
  /// 按 `find.text(name)` 断言 `findsOneWidget`。`Tooltip` 的 `message` 是字符串、
  /// 不产生 `Text`，但这里仍然不加 tooltip——片名与集名已各占一行。
  Widget _buildHistoryCard(
    BuildContext context,
    HistoryGroup group, {
    PlaybackHistory? record,
  }) {
    final theme = Theme.of(context);
    final item = group.representative;
    final metadata = record == null ? null : _cardMetadata(record);
    final readOnly = parseSourceKey(item.sourceKey).isWebDav;
    // 来源标注（用户 2026-10-27：「标注当前线路和非当前线路」）。
    // 组内成员可能来自多个源：只要**有一个非当前源**就标注，并给出总数。
    final otherSources = [
      for (final sourceKey in group.sourceKeys)
        if (sourceKey.isNotEmpty && sourceKey != _state.activeSourceKey)
          sourceKey,
    ];
    final unknownSource = group.members.any((m) => m.sourceKey.isEmpty);
    final String? sourceLabel;
    if (otherSources.isNotEmpty) {
      final names = <String>[];
      for (final key in otherSources) {
        final label = _state.historySourceLabel(key);
        if (label != null && !names.contains(label)) names.add(label);
      }
      sourceLabel = names.isEmpty
          ? '其他来源'
          : (names.length == 1 ? names.first : '${names.length} 个其他来源');
    } else if (unknownSource) {
      sourceLabel = '来源未知';
    } else {
      sourceLabel = null;
    }
    return InkWell(
      key: ValueKey('history-row-${item.id}'),
      onTap: () => _onCardTap(group, record),
      onLongPress: readOnly ? null : _onCardLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // `AspectRatio` 保证海报 2:3：文字区再高也不会把海报压变形。
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PosterImage(
                    url: metadata == null ? item.vodPic : metadata.poster,
                  ),
                  // 多选态：左上角复选框（§3.1）。
                  if (_view.mode == HistoryViewMode.multiSelect && !readOnly)
                    Positioned(
                      left: 4,
                      top: 4,
                      child: Icon(
                        key: ValueKey('history-checkbox-${item.id}'),
                        _view.selectedIds.contains(item.id)
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        color: _view.selectedIds.contains(item.id)
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  // 删除态：盖一层删除遮罩（对齐上游 `@id/delete`）。
                  if (_view.mode == HistoryViewMode.singleDelete && !readOnly)
                    Container(
                      key: ValueKey('history-delete-overlay-${item.id}'),
                      color: theme.colorScheme.surface.withValues(alpha: 0.72),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.delete_outline,
                        size: 32,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  // 删除态下隐藏进度角标（对齐上游：删除态是「另一个模式」）。
                  if (_view.mode != HistoryViewMode.singleDelete || readOnly)
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: _HistoryBadge(
                        text: item.completed
                            ? '已看完'
                            : '已看 ${item.progressPercent}%',
                      ),
                    ),
                  // 来源（含未知来源）仅在海报左上标注，副标题只显示集名。
                  if ((_view.mode != HistoryViewMode.singleDelete || readOnly) &&
                      sourceLabel != null)
                    Positioned(
                      left: 6,
                      // 多选态的勾选框占住左上角，chip 让到它下方，避免叠字。
                      top: _view.mode == HistoryViewMode.multiSelect && !readOnly ? 30 : 6,
                      // 同时给 right：chip 的宽度必须被海报宽约束住，否则长
                      // 来源名会撑出海报（`Positioned` 只给 left 时是不定宽）。
                      right: 6,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _HistorySourceChip(
                          key: ValueKey('history-source-chip-${item.id}'),
                          label: sourceLabel,
                        ),
                      ),
                    ),
                  // 聚合数量：组内多于一条时显示「N 集」，
                  // 让用户一眼看出这张卡是合并过的而不是单条记录。
                  if ((_view.mode != HistoryViewMode.singleDelete || readOnly) &&
                      group.aggregated)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: _HistoryBadge(
                        key: ValueKey('history-group-count-${item.id}'),
                        text: '${group.members.length} 条',
                      ),
                    ),
                ],
              ),
            ),
          ),
          // 2px 进度条紧贴海报下沿（对齐上游 `@id/progress`）。
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: LinearProgressIndicator(
              value: item.progress,
              minHeight: 2,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  metadata?.title ?? item.vodName,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: posterCaptionTitleStyle(theme),
                ),
                Text(
                  metadata?.episodeLabel ?? _historySubtitle(item),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: posterCaptionSubtitleStyle(theme),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 卡片点击（Task 8 会按设置分流；此处先保持既有行为）。
  /// 卡片点击（`docs/phase6/design/01` §3.2）。
  ///
  /// 删除态下「点谁删谁」（对齐上游 `HistoryAdapter#setClickListener`）；
  /// 多选态下只切换勾选；默认态按设置分流（Task 8 补）。
  void _onCardTap(HistoryGroup group, PlaybackHistory? cachedRecord) {
    final record = cachedRecord ?? _recordOf(group.representative);
    if (record == null) return;
    if (_state.isHistoryReadOnly(record)) {
      showToast(
        _view.mode == HistoryViewMode.none
            ? '云端历史尚未匹配到本地播放源；导入对应源后才能查看详情或续播。'
            : '来源未匹配的云端历史为只读，无法删除；导入对应播放源并同步后可管理。',
      );
      return;
    }
    final item = record;
    switch (_view.mode) {
      case HistoryViewMode.singleDelete:
        _deleteOne(item);
      case HistoryViewMode.multiSelect:
        setState(() => _view = _view.toggleSelection(item.id));
      case HistoryViewMode.none:
        unawaited(_openBySetting(item));
    }
  }

  /// 长按：进入 / 退出删除态（对齐上游 `OnClickListener#onLongClick`）。
  ///
  /// 多选态下长按**不切到**删除态：两个模式的入口互斥（§3.1 的状态图里
  /// 没有 `multiSelect → singleDelete` 这条边），否则用户在多选态误长按会
  /// 丢掉已勾选的集合。
  void _onCardLongPress() {
    setState(() {
      _view = switch (_view.mode) {
        HistoryViewMode.singleDelete => _view.exitMode(),
        HistoryViewMode.multiSelect => _view,
        HistoryViewMode.none => _view.enterSingleDelete(),
      };
    });
  }

  /// 删除一条。
  ///
  /// **必须逐条走 `state.deleteHistory`**：它同时写 `history_deletions` 标记，
  /// 否则安卓下次推来旧记录会复活（`docs/phase5/design/02` §4.5）。
  void _deleteOne(PlaybackHistory item) {
    if (_state.isHistoryReadOnly(item)) return;
    _state.deleteHistory(item.id);
    setState(() {
      // 判定基准是**过滤后的可见列表**：搜索出 1 条、删掉它之后才退出；
      // 全量还有条目但被搜索挡住时**不**退出（`design/01` §3.2）。
      final remaining = _items
          .where((row) => row.id != item.id && !_state.isHistoryReadOnly(row))
          .length;
      if (remaining == 0) _view = _view.exitMode();
    });
  }

  /// 退出删除态 / 多选态（顶部「完成」与「取消」共用）。
  ///
  /// 两个模式都用 `exitMode()`：它回到 `none` 并清空选中集（`design/01` §3.2）。
  void _exitDeleteMode() => setState(() => _view = _view.exitMode());

  /// 批量删除确认（`docs/phase6/design/01` §3.3）。
  ///
  /// 必须写明**条数**与**不可撤销**：一次删多条是破坏性操作。
  /// 第二条说明来自 `docs/phase5/design/02` §4.5：删除会写
  /// `history_deletions` 标记，避免远端旧记录复活。
  Future<void> _confirmDeleteSelected() async {
    final itemsById = {for (final item in _items) item.id: item};
    final ids = <int>[];
    for (final id in _view.selectedInOrder) {
      final item = itemsById[id];
      if (item != null && !_state.isHistoryReadOnly(item)) ids.add(id);
    }
    if (ids.isEmpty) return;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassAlertDialog(
        key: const ValueKey('history-bulk-confirm-dialog'),
        title: const Text('批量删除播放历史'),
        content: Text(
          '将删除选中的 ${ids.length} 条播放历史。\n'
          '该操作不可撤销；已同步到安卓的删除标记会随下次同步生效。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('history-bulk-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // **逐条**删除：走既有的 `deleteHistory` 才能写 `history_deletions` 标记
    // （`docs/phase5/design/02` §4.5）。直接改本地列表会让远端旧记录复活。
    for (final id in ids) {
      _state.deleteHistory(id);
    }
    if (!mounted) return;
    setState(() => _view = _view.exitMode());
  }

  /// 打开观影报告（Phase 9 · P2-2）。
  ///
  /// 空列表也允许进入：报告页有自己的空态与范围切换，不需要先有历史。
  Future<void> _openViewingReport() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ViewingReportPage(state: _state)),
    );
  }

  /// 清空历史确认。
  ///
  /// 文案与逻辑**与既有实现一字不差**（`mvp_a_flow_test` 锁定「清空历史」），
  /// 只是从 `onPressed` 内联搬到方法里。
  Future<void> _confirmClearAll() async {
    final readOnlyCount = _state.historyLibrary().where(_state.isHistoryReadOnly).length;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassAlertDialog(
        title: const Text('清空播放历史'),
        content: Text(
          readOnlyCount == 0
              ? '该操作只清空播放历史，不会删除配置。'
              : '该操作只清空可删除的播放历史，不会删除配置；来源未匹配的 '
                    '$readOnlyCount 条云端历史将只读保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    _state.clearHistory();
    if (!mounted) return;
    setState(() => _view = _view.exitMode());
  }

  /// 「删除整部节目」二级操作（`02` §7.4）：必须先明确告知将删除的季度数量。
  Future<void> _confirmDeleteMedia(SeasonHistoryCard card) async {
    final identity = card.identity;
    if (identity == null) return;
    final count = _state.seasonProgressFor(identity).length;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassAlertDialog(
        key: const ValueKey('season-delete-media-confirm'),
        title: const Text('删除整部节目的播放进度'),
        content: Text(
          '将删除「${identity.key}」下全部 $count 个季度的播放进度。\n'
          '该操作不可撤销；同季度的其他来源也会被删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('season-delete-media-confirm-ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除全部'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    _state.deleteMediaProgress(identity);
    if (mounted) setState(() {});
  }

  /// 从历史恢复播放（实现见 `playback_resume.dart`：崩溃恢复横幅共用同一条路径）。
  ///
  /// 按「点击历史行为」设置分流（`docs/phase6/design/01` §4.1）：
  /// 默认 `detail`（进详情页），`play` 则是既有行为（直接续播）。
  Future<void> _openBySetting(PlaybackHistory item) {
    // 跨源续播（用户 2026-10-27）：这条记录属于**非当前播放源**时，先按
    // 「在当前源里找可替代站点」解析，而不是直接抛「站点已不在当前配置中」。
    // 逐集模式下 group 恒为单条，行为与既有实现一致。
    if (_state.isHistoryFromOtherSource(item)) {
      return openHistoryFromOtherSource(context, _state, item);
    }
    return _state.historyClickAction == UiHistoryClickAction.play
        ? resumeHistoryEntry(context, _state, item)
        : _openDetail(item);
  }

  /// 打开该条历史对应的详情页（实现见 `history_entry_detail.dart`：
  /// 首页的「查看详情」按钮走同一条路）。
  Future<void> _openDetail(PlaybackHistory item) =>
      openHistoryDetail(context, _state, item);
}

/// 海报左下角的进度角标（对齐上游 `@id/playback` 的半透明底胶囊）。
///
/// 底色取 `colorScheme.surface` 而不是写死黑：海报画面色彩不可控，而这里的
/// 文字用主题的 `labelSmall`，底与字必须成对取自同一主题才不会在亮色主题下
/// 变成「深底深字」。
class _HistoryBadge extends StatelessWidget {
  const _HistoryBadge({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Text(text, style: theme.textTheme.labelSmall),
    );
  }
}

/// 收藏页（§15）。
///
/// 形态对齐最近观看：同一套海报格（2:3 海报 + 两行文字区 + 同款列宽/间距），
/// 交互对齐安卓 `KeepActivity`：点击打开影片详情，长按（或标题栏按钮）进入
/// 删除态，删除态下「点谁删谁」。
class FavoritesPage extends StatefulWidget {
  const FavoritesPage({
    super.key,
    required this.state,
    this.shellUnderlap = false,
  });

  final bool shellUnderlap;

  final AppState state;

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  final _captionCache = PosterCaptionCache();

  void _fontsChanged() => setState(_captionCache.clear);

  /// 删除态（对齐安卓 `KeepAdapter#setDelete`）：卡片盖删除遮罩，点击即删除。
  bool _deleteMode = false;

  AppState get _state => widget.state;

  @override
  void initState() {
    super.initState();
    // 收藏可能在别处变化（详情页取消收藏），页面必须跟着重建。
    _state.addListener(_onStateChanged);
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    _state.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  List<FavoriteEntry> get _items => _state.favorites();

  /// 站点名：收藏只存 `site_key`，换源或删站后站点可能已不在当前配置里，
  /// 此时回退到 key 本身（原列表也是这么展示的）。
  String _siteLabel(String siteKey) {
    final sites = _state.effectiveConfig?.sites;
    if (sites != null) {
      for (final site in sites) {
        if (site.key == siteKey) return site.name;
      }
    }
    return siteKey;
  }

  /// 点击卡片：打开影片详情。
  ///
  /// 与追番页 `_openDetail` 同一条路径（换到该收藏所属站点 → 详情页），
  /// 因为详情的线路/播放地址必须由站点自己回答。
  Future<void> _open(FavoriteEntry item) async {
    if (item.kind != 'vod') {
      showToast('站点级收藏没有影片详情（类型=${item.kind}）');
      return;
    }
    final site = _state.siteInActiveSource(item.siteKey);
    if (site != null) await _state.selectSite(site);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(
          state: _state,
          vod: Vod(
            vodId: site == null ? '' : item.targetId,
            vodName: item.title,
            vodPic: item.vodPic.isEmpty ? null : item.vodPic,
          ),
        ),
      ),
    );
  }

  void _delete(FavoriteEntry item) {
    _state.database?.removeFavorite(
      kind: item.kind,
      siteKey: item.siteKey,
      targetId: item.targetId,
    );
    setState(() {
      // 空列表留在删除态没有意义，退出（对齐安卓：itemCount==0 时 setDelete(false)）。
      if (_items.isEmpty) _deleteMode = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _items;
    final shellTop = widget.shellUnderlap ? kShellContentTopInset : 0.0;
    return LayoutBuilder(
      builder: (context, page) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: shellTop),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Material(
              type: MaterialType.transparency,
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(
                    '收藏（${items.length}）',
                    style: theme.textTheme.titleMedium,
                  ),
                  const Text('点击打开影片详情；长按可进入删除模式。'),
                  if (items.isNotEmpty)
                    OutlinedButton.icon(
                      key: const ValueKey('favorites-delete-switch'),
                      onPressed: () =>
                          setState(() => _deleteMode = !_deleteMode),
                      icon: Icon(
                        _deleteMode ? Icons.done : Icons.delete_outline,
                        size: 18,
                      ),
                      label: Text(_deleteMode ? '完成' : '删除'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 1),
          Expanded(
            child: Material(
              type: MaterialType.transparency,
              child: items.isEmpty
                  ? const EmptyState(
                      icon: Icons.bookmark_border,
                      title: '暂无收藏',
                      message: '在详情页右上角可以收藏影片。',
                    )
                  : ShellScrollUnderlap(
                      viewportBottom: widget.shellUnderlap
                          ? page.maxHeight
                          : null,
                      builder: (context, constraints, leading) =>
                          GridView.builder(
                            key: const ValueKey('favorites-grid'),
                            scrollCacheExtent: _libraryCacheExtent(context),
                            padding: EdgeInsets.all(AppSpace.lg).copyWith(
                              top: AppSpace.lg + leading,
                              bottom:
                                  AppSpace.lg + shellDockBottomInsetOf(context),
                            ),
                            gridDelegate: _posterGridDelegate(
                              context,
                              constraints.maxWidth,
                              items.map(
                                (item) => (
                                  title: item.title,
                                  subtitle: _favoriteSubtitle(item),
                                ),
                              ),
                              cache: _captionCache,
                            ),
                            itemCount: items.length,
                            itemBuilder: (context, index) =>
                                _buildCard(context, items[index]),
                          ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  String _favoriteSubtitle(FavoriteEntry item) =>
      (item.subtitle ?? '').isEmpty ? _siteLabel(item.siteKey) : item.subtitle!;

  /// 单张收藏卡片：尺寸与文字排版**照抄**历史卡片（`_buildHistoryCard`），
  /// 这样两块海报墙在同一个窗口下不会出现两种格宽/字高。
  Widget _buildCard(BuildContext context, FavoriteEntry item) {
    final theme = Theme.of(context);
    final identity = '${item.kind}-${item.siteKey}-${item.targetId}';
    return InkWell(
      key: ValueKey('favorite-card-$identity'),
      onTap: () => _deleteMode ? _delete(item) : unawaited(_open(item)),
      onLongPress: () => setState(() => _deleteMode = !_deleteMode),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PosterImage(url: item.vodPic.isEmpty ? null : item.vodPic),
                  if (_deleteMode)
                    Container(
                      key: ValueKey('favorite-delete-overlay-$identity'),
                      color: theme.colorScheme.surface.withValues(alpha: 0.72),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.delete_outline,
                        size: 32,
                        color: theme.colorScheme.error,
                      ),
                    )
                  else
                    Positioned(
                      left: 6,
                      right: 6,
                      top: 6,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _HistoryBadge(text: _siteLabel(item.siteKey)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  item.title,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: posterCaptionTitleStyle(theme),
                ),
                Text(
                  _favoriteSubtitle(item),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: posterCaptionSubtitleStyle(theme),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 便于测试与诊断：把历史列表渲染成纯文本。
String describeHistory(List<PlaybackHistory> items) => items
    .map(
      (item) =>
          '${item.vodName} | ${item.episodeName} | ${item.progressPercent}% | '
          '${item.completed ? "completed" : "in-progress"}',
    )
    .join('\n');

/// 保持对 [AppError] 的显式引用，便于本文件单独测试错误提示。
String describeHistoryError(AppError error) => error.userMessage;
