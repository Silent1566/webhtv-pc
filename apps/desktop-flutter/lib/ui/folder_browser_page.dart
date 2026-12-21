import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

import '../core/app_error.dart';
import '../core/protocol.dart';
import '../services/site_service.dart';
import '../state/app_state.dart';
import '../state/folder_browser_state.dart';
import '../state/folder_playback_queue.dart';
import '../state/playback_source_context.dart';
import 'common.dart';
import 'tokens.dart';
import 'browse_pages.dart';
import 'async_action_feedback.dart';
import 'folder_episode_view.dart';
import 'player_page.dart';
import 'poster_image.dart';

/// 独立目录路由：进入子层或影片时隐藏本层，不重建父层列表。
class FolderBrowserPage extends StatefulWidget {
  const FolderBrowserPage({
    super.key,
    required this.state,
    required this.folder,
    required this.site,
    required this.service,
    this.filters = const {},
    this.sourceContext,
    this.ancestors = const [],
    this.selectionOnly = false,
    this.onSelectItem,
  });

  final AppState state;
  final Vod folder;
  final Site? site;
  final SiteService? service;
  final Map<String, String> filters;
  final PlaybackSourceContext? sourceContext;
  final List<String> ancestors;
  final bool selectionOnly;
  final Future<void> Function(Vod item)? onSelectItem;

  @override
  State<FolderBrowserPage> createState() => _FolderBrowserPageState();
}

class _FolderBrowserPageState extends State<FolderBrowserPage> {
  FolderBrowserState? _browser;
  final _scroll = ScrollController();
  final _episodeScroll = ScrollController();
  FolderPlaybackQueue? _queue;
  bool _episodeMode = false;
  String? _openingKey;

  @override
  void initState() {
    super.initState();
    final site = widget.site;
    final service = widget.service;
    if (site != null && service != null) {
      _browser = FolderBrowserState(
        service: service,
        site: site,
        folder: widget.folder,
        filters: widget.filters,
      )..addListener(_changed);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_browser!.load());
      });
    }
    _scroll.addListener(_onScroll);
    _episodeScroll.addListener(_onScroll);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    final browser = _browser;
    final scroll = _episodeMode ? _episodeScroll : _scroll;
    if (browser == null || !scroll.hasClients || browser.error != null) return;
    if (scroll.position.extentAfter < 240) unawaited(_loadEpisodePage());
  }

  @override
  void dispose() {
    _queue?.dispose();
    _browser?.dispose();
    _scroll.dispose();
    _episodeScroll.dispose();
    super.dispose();
  }

  List<Vod> get _videos =>
      _browser!.items.where(isVideoCandidate).toList()..sort((a, b) {
        final order = naturalCompare(a.vodName, b.vodName);
        return order == 0 ? a.vodId.compareTo(b.vodId) : order;
      });

  FolderPlaybackQueue _playbackQueue() => _queue ??= FolderPlaybackQueue(
    state: widget.state,
    browser: _browser!,
    sourceKey: widget.sourceContext?.sourceKey ?? '',
  );

  Future<void> _loadEpisodePage() => _playbackQueue().loadMore();

  Future<void> _editFilters() async {
    final browser = _browser;
    if (browser == null || browser.filterGroups.isEmpty) return;
    final selected = await showFolderFilterSelector(
      context,
      groups: browser.filterGroups,
      initialFilters: browser.filters,
    );
    if (!mounted || selected == null || mapEquals(selected, browser.filters)) {
      return;
    }
    final next = browser.withFilters(Map<String, String>.from(selected));
    next.addListener(_changed);
    browser.removeListener(_changed);
    _queue?.dispose();
    _queue = null;
    setState(() => _browser = next);
    browser.dispose();
    await next.load();
  }

  Future<void> _open(Vod item) async {
    if (_openingKey != null) return;
    final browser = _browser!;
    final isSelection = widget.selectionOnly || widget.onSelectItem != null;
    final browsableFolder =
        (item.isFolder || isBridgeFolderVodId(item.vodId)) &&
        !(isSelection && isBridgeFolderVodId(item.vodId));
    if (browsableFolder) {
      final selected = await Navigator.of(context).push<Vod>(
        MaterialPageRoute<Vod>(
          builder: (_) => !isBridgeFolderVodId(item.vodId)
              ? FolderBrowserPage(
                  state: widget.state,
                  folder: item,
                  site: browser.site,
                  service: browser.service,
                  filters: browser.filters,
                  sourceContext: widget.sourceContext,
                  ancestors: [...widget.ancestors, widget.folder.vodName],
                  selectionOnly: widget.selectionOnly,
                  onSelectItem: widget.onSelectItem,
                )
              : DetailPage(
                  state: widget.state,
                  vod: item,
                  sourceContext: widget.sourceContext,
                  sourceSiteKey: browser.site.key,
                ),
        ),
      );
      if (selected != null && widget.selectionOnly && mounted) {
        Navigator.of(context).pop<Vod>(selected);
      }
      return;
    }
    final onSelectItem = widget.onSelectItem;
    if (onSelectItem != null) {
      if (item.vodTag == 'action' || item.extra['action'] != null) return;
      setState(() => _openingKey = item.vodId);
      try {
        await onSelectItem(item);
      } finally {
        if (mounted) setState(() => _openingKey = null);
      }
      return;
    }
    if (widget.selectionOnly) {
      if (item.vodTag == 'action' || item.extra['action'] != null) return;
      Navigator.of(context).pop<Vod>(item);
      return;
    }
    if (!isVideoCandidate(item)) return;
    final feedback = AsyncActionFeedback.begin(
      context,
      '正在准备播放：${item.vodName}',
    );
    if (feedback == null) return;
    setState(() => _openingKey = item.vodId);
    try {
      final queue = _playbackQueue()..startPlaybackSession(item.vodId);
      final request = await queue.resolve(
        item.vodId,
        isCurrent: () => mounted && feedback.isCurrent,
      );
      if (!mounted || !feedback.isCurrent) return;
      feedback.dismiss();
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(
            state: widget.state,
            request: request,
            queue: queue,
            queueItemKey: item.vodId,
          ),
        ),
      );
    } catch (error) {
      if (!mounted || !feedback.isCurrent) return;
      final failure = error is AppError
          ? error
          : AppError(AppErrorKind.unknown, '$error', cause: error);
      feedback.dismiss();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(failure.userMessage)));
    } finally {
      feedback.close();
      if (mounted) setState(() => _openingKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final browser = _browser;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: BackButton(onPressed: () => Navigator.of(context).maybePop()),
        title: Text(
          widget.folder.vodName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (browser != null) ...[
            if (!widget.selectionOnly && widget.onSelectItem == null)
              SegmentedButton<bool>(
                key: const ValueKey('folder-mode-switch'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: false,
                    icon: Icon(Icons.view_list_outlined, size: 18),
                    label: Text('文件列表'),
                  ),
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.grid_view_outlined, size: 18),
                    label: Text('剧集模式'),
                  ),
                ],
                selected: {_episodeMode},
                onSelectionChanged: (values) =>
                    setState(() => _episodeMode = values.single),
              ),
            const SizedBox(width: 12),
            IconButton(
              tooltip: '刷新目录',
              onPressed: browser.loading ? null : browser.load,
              icon: const Icon(Icons.refresh),
            ),
          ],
          const SizedBox(width: 8),
        ],
      ),
      body: browser == null
          ? const EmptyState(
              icon: Icons.folder_off_outlined,
              title: '来源站点不可用，请返回列表重新选择。',
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _directoryHeader(browser),
                Expanded(
                  child: Material(
                    type: MaterialType.transparency,
                    child: _content(browser),
                  ),
                ),
              ],
            ),
    );
  }

  TextStyle? get _noteStyle {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 浅色壁纸的较暗区域需要比实底更深的副文字。
    final ink = MediaQuery.highContrastOf(context)
        ? scheme.onSurface
        : Color.lerp(
            scheme.onSurfaceVariant,
            scheme.onSurface,
            theme.brightness == Brightness.light ? .5 : .25,
          );
    return theme.textTheme.bodySmall?.copyWith(color: ink);
  }

  Widget _directoryHeader(FolderBrowserState browser) {
    final note = _noteStyle;
    final path = [
      browser.site.name,
      ...widget.ancestors,
      widget.folder.vodName,
    ].join(' / ');
    final count = browser.items.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xl,
        AppSpace.xs,
        AppSpace.xl,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.folder_open_rounded, size: 16, color: note?.color),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Tooltip(
                  message: path,
                  excludeFromSemantics: true,
                  child: Text(
                    path,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: note,
                  ),
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: AppSpace.md),
                Text(
                  browser.hasMore ? '已加载 $count 项' : '$count 项',
                  style: note,
                ),
              ],
              if (browser.filterGroups.isNotEmpty && !widget.selectionOnly) ...[
                const SizedBox(width: AppSpace.xs),
                IconButton(
                  key: const ValueKey('folder-filter-button'),
                  tooltip: '筛选目录',
                  onPressed: browser.loading ? null : _editFilters,
                  icon: Badge(
                    isLabelVisible: browser.filters.isNotEmpty,
                    label: Text('${browser.filters.length}'),
                    child: const Icon(Icons.filter_list),
                  ),
                ),
              ],
            ],
          ),
          if (browser.filters.isNotEmpty) ...[
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final filter in browser.filters.entries)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${filter.key}：${filter.value}'),
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppSpace.md),
          if (browser.loading)
            const LinearProgressIndicator(minHeight: 2)
          else
            Divider(
              height: 2,
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: .08),
            ),
        ],
      ),
    );
  }

  Widget _content(FolderBrowserState browser) {
    if (browser.items.isNotEmpty && _episodeMode) {
      return FolderEpisodeView(
        title: widget.folder.vodName,
        videos: _videos,
        folders: browser.items.where((item) => item.isFolder).toList(),
        controller: _episodeScroll,
        openingKey: _openingKey,
        onOpen: _open,
        footer: _footer(browser),
      );
    }
    if (browser.items.isEmpty) {
      final error = browser.error;
      return EmptyState(
        icon: error == null
            ? Icons.folder_open_outlined
            : Icons.folder_off_outlined,
        title: error != null
            ? '目录加载失败'
            : browser.loading
            ? '正在加载目录…'
            : '此目录暂无内容',
        message: error?.userMessage,
        action: error == null
            ? null
            : FilledButton.icon(
                onPressed: browser.retry,
                icon: const Icon(Icons.refresh),
                label: const Text('重试'),
              ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final note = _noteStyle;
    final picking = widget.selectionOnly || widget.onSelectItem != null;
    return Scrollbar(
      controller: _scroll,
      child: ListView.separated(
        key: const ValueKey('folder-list'),
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(
          AppSpace.md,
          AppSpace.sm,
          AppSpace.md,
          AppSpace.xl,
        ),
        itemCount: browser.items.length + 1,
        separatorBuilder: (context, index) => index == browser.items.length - 1
            ? const SizedBox.shrink()
            : Divider(
                indent: AppSpace.md + _thumbnailSize + AppSpace.md,
                endIndent: AppSpace.md,
                height: 1,
                color: scheme.onSurface.withValues(alpha: .06),
              ),
        itemBuilder: (context, index) {
          if (index == browser.items.length) return _footer(browser);
          final item = browser.items[index];
          final remark = item.vodRemarks?.trim() ?? '';
          return ListTile(
            key: ValueKey('folder-entry-${item.vodId}'),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.xs,
            ),
            horizontalTitleGap: AppSpace.md,
            leading: _thumbnail(item, scheme),
            title: Tooltip(
              message: item.vodName,
              excludeFromSemantics: true,
              child: Text(
                item.vodName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: item.isFolder
                    ? Theme.of(context).textTheme.titleMedium
                    : null,
              ),
            ),
            subtitle: remark.isEmpty
                ? null
                : Text(
                    remark,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: note,
                  ),
            trailing: _openingKey == item.vodId
                ? const LoadingBlock(size: 16, center: false)
                : Icon(
                    item.isFolder || picking
                        ? Icons.chevron_right_rounded
                        : Icons.play_arrow_rounded,
                    size: 20,
                  ),
            onTap: () => _open(item),
          );
        },
      ),
    );
  }

  static const _thumbnailSize = 40.0;

  Widget _thumbnail(Vod item, ColorScheme scheme) {
    final color = item.isFolder ? scheme.primary : scheme.onSurfaceVariant;
    return ClipRRect(
      borderRadius: AppRadius.smAll,
      child: PosterImage(
        url: item.vodPic?.trim(),
        width: _thumbnailSize,
        height: _thumbnailSize,
        cacheWidth: (_thumbnailSize * 2).round(),
        background: false,
        placeholder: ColoredBox(
          color: color.withValues(alpha: item.isFolder ? .14 : .10),
          child: Icon(
            item.isFolder ? Icons.folder_rounded : Icons.movie_outlined,
            size: 20,
            color: color,
          ),
        ),
      ),
    );
  }

  Widget _footer(FolderBrowserState browser) {
    final Widget content;
    if (browser.loading) {
      content = Text('正在加载目录…', style: _noteStyle);
    } else if (browser.error != null) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(browser.failedAppend ? '下一页加载失败' : '刷新目录失败'),
          TextButton.icon(
            onPressed: browser.retry,
            icon: const Icon(Icons.refresh),
            label: Text(browser.failedAppend ? '重试下一页' : '重试刷新'),
          ),
        ],
      );
    } else if (browser.hasMore) {
      content = TextButton(
        onPressed: _loadEpisodePage,
        child: const Text('加载更多'),
      );
    } else {
      content = Text('没有更多了', style: _noteStyle);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xl),
      child: Center(child: content),
    );
  }
}
