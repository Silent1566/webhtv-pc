import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../core/danmaku.dart';
import '../core/danmaku_content.dart';
import 'player_overlay.dart';
import 'tokens.dart';

Future<void> showDanmakuContentSheet(
  BuildContext context, {
  required List<DanmakuItem> items,
  required ValueListenable<Duration> positionListenable,
  required int durationMs,
  int timeOffsetMs = 0,
  ValueListenable<int>? timeOffsetListenable,
  required ValueChanged<Duration> onSeek,
  bool dismissOnSeek = true,
}) => showPlayerGlassSheet<void>(
  context: context,
  isScrollControlled: true,
  constraints: BoxConstraints(
    maxWidth: 720,
    maxHeight: math.min(620, MediaQuery.sizeOf(context).height * .9),
  ),
  builder: (context) => DanmakuContentSheet(
    items: items,
    positionListenable: positionListenable,
    durationMs: durationMs,
    timeOffsetMs: timeOffsetMs,
    timeOffsetListenable: timeOffsetListenable,
    onSeek: onSeek,
    dismissOnSeek: dismissOnSeek,
  ),
);

class DanmakuContentSheet extends StatefulWidget {
  const DanmakuContentSheet({
    super.key,
    required this.items,
    required this.positionListenable,
    required this.durationMs,
    this.timeOffsetMs = 0,
    this.timeOffsetListenable,
    required this.onSeek,
    this.dismissOnSeek = true,
  });

  final List<DanmakuItem> items;
  final ValueListenable<Duration> positionListenable;
  final int durationMs;
  final int timeOffsetMs;
  final ValueListenable<int>? timeOffsetListenable;
  final ValueChanged<Duration> onSeek;
  final bool dismissOnSeek;

  @override
  State<DanmakuContentSheet> createState() => _DanmakuContentSheetState();
}

class _DanmakuContentSheetState extends State<DanmakuContentSheet> {
  static const _rowHeight = 44.0;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  late List<DanmakuItem> _all;
  late List<DanmakuItem> _items;
  late int _current;
  bool _follow = true;

  int get _offset => widget.timeOffsetListenable?.value ?? widget.timeOffsetMs;
  String get _keyword => _search.text.trim();

  @override
  void initState() {
    super.initState();
    _all = filterDanmakuContent(widget.items);
    _applyFilter();
    widget.positionListenable.addListener(_positionChanged);
    widget.timeOffsetListenable?.addListener(_offsetChanged);
  }

  @override
  void didUpdateWidget(DanmakuContentSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionListenable != widget.positionListenable) {
      oldWidget.positionListenable.removeListener(_positionChanged);
      widget.positionListenable.addListener(_positionChanged);
    }
    if (oldWidget.timeOffsetListenable != widget.timeOffsetListenable) {
      oldWidget.timeOffsetListenable?.removeListener(_offsetChanged);
      widget.timeOffsetListenable?.addListener(_offsetChanged);
    }
    if (oldWidget.items != widget.items) {
      _all = filterDanmakuContent(widget.items);
      _applyFilter();
    } else {
      _current = _currentIndex();
      _revealCurrent();
    }
  }

  @override
  void dispose() {
    widget.positionListenable.removeListener(_positionChanged);
    widget.timeOffsetListenable?.removeListener(_offsetChanged);
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  int _currentIndex() => currentDanmakuContentIndex(
    _items,
    positionMs: widget.positionListenable.value.inMilliseconds,
    timeOffsetMs: _offset,
  );

  void _positionChanged() {
    final index = _currentIndex();
    if (index == _current) return;
    setState(() => _current = index);
    _revealCurrent();
  }

  void _offsetChanged() {
    setState(() => _current = _currentIndex());
    _revealCurrent();
  }

  void _applyFilter() {
    _items = _keyword.isEmpty
        ? _all
        : filterDanmakuContent(_all, keyword: _keyword);
    _current = _currentIndex();
    _revealCurrent();
  }

  void _revealCurrent() {
    if (!_follow || _items.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_follow || !_scroll.hasClients) return;
      final p = _scroll.position;
      final target = (_current * _rowHeight - p.viewportDimension / 3).clamp(
        0.0,
        p.maxScrollExtent,
      );
      final distance = (target - p.pixels).abs();
      if (distance < 1) return;
      if (distance > p.viewportDimension ||
          MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(target);
      } else {
        _scroll.animateTo(
          target,
          duration: AppMotion.base,
          curve: AppMotion.ease,
        );
      }
    });
  }

  void _seek(DanmakuItem item) {
    final ms = danmakuSeekPositionMs(
      itemTimeMs: item.timeMs,
      timeOffsetMs: _offset,
      durationMs: widget.durationMs,
    );
    widget.onSeek(Duration(milliseconds: ms));
    if (mounted && widget.dismissOnSeek) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SafeArea(
      key: const ValueKey('danmaku-content-sheet'),
      top: false,
      minimum: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('弹幕内容', style: theme.textTheme.titleLarge),
                    _badge(
                      _keyword.isEmpty
                          ? '共 ${_all.length} 条'
                          : '${_items.length} / ${_all.length} 条',
                    ),
                    if (_offset != 0)
                      _badge(
                        '偏移 ${_offset > 0 ? '+' : ''}${(_offset / 1000).toStringAsFixed(1)}s',
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '关闭',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('danmaku-content-search'),
                  controller: _search,
                  onChanged: (_) => setState(_applyFilter),
                  decoration: InputDecoration(
                    hintText: '搜索弹幕内容…',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _search.clear();
                              setState(_applyFilter);
                            },
                          ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpace.md),
              FilledButton.tonalIcon(
                key: const ValueKey('danmaku-content-follow'),
                onPressed: _items.isEmpty
                    ? null
                    : () {
                        setState(() => _follow = !_follow);
                        _revealCurrent();
                      },
                icon: Icon(_follow ? Icons.pause : Icons.my_location, size: 18),
                label: Text(_follow ? '跟随中' : '跟随播放'),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          const Divider(height: 1),
          Expanded(
            child: _items.isEmpty
                ? Center(
                    child: Text(
                      _all.isEmpty ? '当前未加载弹幕' : '没有匹配的弹幕',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  )
                : NotificationListener<UserScrollNotification>(
                    onNotification: (event) {
                      if (_follow && event.direction != ScrollDirection.idle) {
                        setState(() => _follow = false);
                      }
                      return false;
                    },
                    child: ListView.builder(
                      key: const ValueKey('danmaku-content-list'),
                      controller: _scroll,
                      padding: EdgeInsets.zero,
                      itemExtent: _rowHeight,
                      itemCount: _items.length,
                      itemBuilder: _row,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _badge(String label) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: .08),
        borderRadius: AppRadius.pillAll,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int index) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final item = _items[index];
    final active = index == _current;
    return Semantics(
      key: ValueKey('danmaku-content-row-$index'),
      selected: active,
      button: true,
      child: Material(
        color: active
            ? colors.primary.withValues(alpha: .12)
            : Colors.transparent,
        borderRadius: AppRadius.smAll,
        child: InkWell(
          borderRadius: AppRadius.smAll,
          onTap: () => _seek(item),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
            child: Row(
              children: [
                SizedBox(
                  width: 58,
                  child: FittedBox(
                    alignment: Alignment.centerLeft,
                    fit: BoxFit.scaleDown,
                    child: Text(
                      formatDanmakuTime(item.timeMs),
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontFeatures: const [FontFeature.tabularFigures()],
                        fontSize: 13,
                        color: active
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Text.rich(
                    _highlight(item.text, colors.primary),
                    style: theme.textTheme.bodyMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  TextSpan _highlight(String text, Color primary) {
    final ranges = danmakuMatchRanges(text, _keyword);
    if (ranges.isEmpty) return TextSpan(text: text);
    final highlight = TextStyle(
      color: primary,
      backgroundColor: primary.withValues(alpha: .16),
      fontWeight: AppWeight.title,
    );
    final spans = <TextSpan>[];
    var start = 0;
    for (final range in ranges) {
      if (range.start > start) {
        spans.add(TextSpan(text: text.substring(start, range.start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(range.start, range.end),
          style: highlight,
        ),
      );
      start = range.end;
    }
    if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
    return TextSpan(children: spans);
  }
}
