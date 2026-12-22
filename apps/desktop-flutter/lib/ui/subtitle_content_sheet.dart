import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../core/audio_ai/srt_cues.dart';
import 'player_overlay.dart';
import 'tokens.dart';

Future<void> showSubtitleContentSheet(
  BuildContext context, {
  required SrtDocument? primary,
  required SrtDocument? secondary,
  required ValueListenable<Duration> positionListenable,
  required int durationMs,
  required int timeOffsetMs,
  required ValueChanged<Duration> onSeek,
}) => showPlayerGlassSheet<void>(
  context: context,
  isScrollControlled: true,
  constraints: BoxConstraints(
    maxWidth: 760,
    maxHeight: math.min(640, MediaQuery.sizeOf(context).height * .9),
  ),
  builder: (context) => SubtitleContentSheet(
    primary: primary,
    secondary: secondary,
    positionListenable: positionListenable,
    durationMs: durationMs,
    timeOffsetMs: timeOffsetMs,
    onSeek: onSeek,
  ),
);

/// A snapshot-only browser. Loading, decoding and media-generation ownership
/// stay with the caller; no URL, file or network dependency enters this panel.
class SubtitleContentSheet extends StatefulWidget {
  const SubtitleContentSheet({
    super.key,
    required this.primary,
    required this.secondary,
    required this.positionListenable,
    required this.durationMs,
    required this.timeOffsetMs,
    required this.onSeek,
    this.dismissOnSeek = true,
  });

  final SrtDocument? primary;
  final SrtDocument? secondary;
  final ValueListenable<Duration> positionListenable;
  final int durationMs;
  final int timeOffsetMs;
  final ValueChanged<Duration> onSeek;
  final bool dismissOnSeek;

  @override
  State<SubtitleContentSheet> createState() => _SubtitleContentSheetState();
}

enum _Track { both, primary, secondary }

class _SubtitleRow {
  const _SubtitleRow(this.primary, this.secondary);
  final SrtCue? primary;
  final SrtCue? secondary;
  int get startMs => (primary ?? secondary!).startMs;
  int get endMs => math.max(primary?.endMs ?? 0, secondary?.endMs ?? 0);
  bool active(int position) => [primary, secondary].any(
    (cue) => cue != null && cue.startMs <= position && position < cue.endMs,
  );
}

List<_SubtitleRow> _merge(SrtDocument? primary, SrtDocument? secondary) {
  List<SrtCue> ordered(SrtDocument? document) =>
      (document?.cues
                .where(
                  (cue) =>
                      cue.endMs > cue.startMs && cue.text.trim().isNotEmpty,
                )
                .toList() ??
            <SrtCue>[])
        ..sort((a, b) {
          final time = a.startMs.compareTo(b.startMs);
          return time != 0 ? time : a.index.compareTo(b.index);
        });
  final first = ordered(primary);
  final second = ordered(secondary);
  final rows = <_SubtitleRow>[];
  var a = 0;
  var b = 0;
  while (a < first.length || b < second.length) {
    final left = a < first.length ? first[a] : null;
    final right = b < second.length ? second[b] : null;
    if (left == null || right != null && right.startMs < left.startMs) {
      rows.add(_SubtitleRow(null, right));
      b++;
    } else if (right == null || left.startMs < right.startMs) {
      rows.add(_SubtitleRow(left, null));
      a++;
    } else {
      rows.add(_SubtitleRow(left, right));
      a++;
      b++;
    }
  }
  return rows;
}

class _SubtitleContentSheetState extends State<SubtitleContentSheet> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  List<_SubtitleRow> _all = [];
  List<_SubtitleRow> _items = [];
  List<int> _prefixEnd = [];
  Set<int> _active = {};
  _Track _track = _Track.both;
  bool _follow = true;
  double _rowHeight = 76;
  String get _keyword => _search.text.trim().toLowerCase();

  @override
  void initState() {
    super.initState();
    _applyFilter();
    widget.positionListenable.addListener(_positionChanged);
  }

  @override
  void didUpdateWidget(SubtitleContentSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionListenable != widget.positionListenable) {
      oldWidget.positionListenable.removeListener(_positionChanged);
      widget.positionListenable.addListener(_positionChanged);
    }
    _applyFilter();
  }

  @override
  void dispose() {
    widget.positionListenable.removeListener(_positionChanged);
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _applyFilter() {
    _all = _merge(
      _track == _Track.secondary ? null : widget.primary,
      _track == _Track.primary ? null : widget.secondary,
    );
    _items = _keyword.isEmpty
        ? _all
        : _all
              .where(
                (row) => [row.primary, row.secondary].any(
                  (cue) => cue?.text.toLowerCase().contains(_keyword) ?? false,
                ),
              )
              .toList();
    var end = 0;
    _prefixEnd = _items.map((row) => end = math.max(end, row.endMs)).toList();
    _active = _activeIndices();
    _revealCurrent();
  }

  Set<int> _activeIndices() {
    final position =
        widget.positionListenable.value.inMilliseconds - widget.timeOffsetMs;
    var low = 0;
    var high = _items.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_items[mid].startMs <= position) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final active = <int>{};
    // Prefix maxima retain long overlapping cues without scanning the entire
    // history on every playback tick. Intervals are half-open, including gaps.
    for (var i = low - 1; i >= 0 && _prefixEnd[i] > position; i--) {
      if (_items[i].active(position)) active.add(i);
    }
    return active;
  }

  void _positionChanged() {
    final active = _activeIndices();
    if (setEquals(active, _active)) return;
    setState(() => _active = active);
    _revealCurrent();
  }

  void _revealCurrent() {
    if (!_follow || _active.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_follow || !_scroll.hasClients || _active.isEmpty) {
        return;
      }
      final current = _active.reduce(math.max);
      final position = _scroll.position;
      final target = (current * _rowHeight - position.viewportDimension / 3)
          .clamp(0.0, position.maxScrollExtent);
      if ((target - position.pixels).abs() >= 1) _scroll.jumpTo(target);
    });
  }

  void _seek(_SubtitleRow row) {
    var target = math.max(0, row.startMs + widget.timeOffsetMs);
    if (widget.durationMs > 0) target = math.min(target, widget.durationMs);
    widget.onSeek(Duration(milliseconds: target));
    if (mounted && widget.dismissOnSeek) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    _rowHeight =
        76 * math.max(1, MediaQuery.textScalerOf(context).scale(14) / 14);
    return SafeArea(
      key: const ValueKey('subtitle-content-sheet'),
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
                    Text('字幕内容', style: theme.textTheme.titleLarge),
                    Text(
                      _keyword.isEmpty
                          ? '共 ${_all.length} 行'
                          : '${_items.length} / ${_all.length} 行',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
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
          TextField(
            key: const ValueKey('subtitle-content-search'),
            controller: _search,
            onChanged: (_) => setState(_applyFilter),
            decoration: InputDecoration(
              hintText: '搜索字幕内容…',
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
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: AppSpace.xs,
                  runSpacing: AppSpace.xs,
                  children: [
                    for (final item in _Track.values)
                      ChoiceChip(
                        key: ValueKey('subtitle-content-filter-${item.name}'),
                        label: Text(switch (item) {
                          _Track.both => '双轨',
                          _Track.primary => '主轨',
                          _Track.secondary => '次轨',
                        }),
                        selected: _track == item,
                        showCheckmark: false,
                        onSelected: (_) => setState(() {
                          _track = item;
                          _applyFilter();
                        }),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              TextButton.icon(
                key: const ValueKey('subtitle-content-follow'),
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
          if (widget.timeOffsetMs != 0)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: Text(
                  '偏移 ${widget.timeOffsetMs > 0 ? '+' : ''}${(widget.timeOffsetMs / 1000).toStringAsFixed(1)}s',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: _items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.lg),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _all.isEmpty ? '当前没有可浏览的外挂文本字幕' : '没有匹配的字幕',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium,
                          ),
                          const SizedBox(height: AppSpace.sm),
                          Text(
                            _all.isEmpty
                                ? '支持 SRT、ASS、SSA、VTT；内嵌和图形字幕暂不可浏览'
                                : '试试其他关键词，或清空搜索',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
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
                    child: Scrollbar(
                      controller: _scroll,
                      child: ListView.builder(
                        key: const ValueKey('subtitle-content-list'),
                        controller: _scroll,
                        padding: EdgeInsets.zero,
                        itemExtent: _rowHeight,
                        itemCount: _items.length,
                        itemBuilder: _row,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, int index) {
    final row = _items[index];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = _active.contains(index);
    return Semantics(
      key: ValueKey('subtitle-content-row-$index'),
      selected: active,
      button: true,
      child: Tooltip(
        message: [
          row.primary?.text,
          row.secondary?.text,
        ].whereType<String>().join('\n'),
        child: Material(
          color: active
              ? colors.primary.withValues(alpha: .12)
              : Colors.transparent,
          borderRadius: AppRadius.smAll,
          child: InkWell(
            borderRadius: AppRadius.smAll,
            onTap: () => _seek(row),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: AppSpace.sm,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 64,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _time(row.startMs),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: active
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (row.primary != null) _cue(row.primary!, false),
                        if (row.primary != null && row.secondary != null)
                          const SizedBox(height: AppSpace.xs),
                        if (row.secondary != null) _cue(row.secondary!, true),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _cue(SrtCue cue, bool secondary) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = secondary
        ? theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)
        : theme.textTheme.bodyMedium;
    final text = cue.text.replaceAll(RegExp(r'[\r\n]+'), ' ');
    final spans = <TextSpan>[];
    final lower = text.toLowerCase();
    var cursor = 0;
    if (_keyword.isNotEmpty) {
      for (
        var start = lower.indexOf(_keyword);
        start >= 0;
        start = lower.indexOf(_keyword, cursor)
      ) {
        if (start > cursor) {
          spans.add(TextSpan(text: text.substring(cursor, start)));
        }
        cursor = start + _keyword.length;
        spans.add(
          TextSpan(
            text: text.substring(start, cursor),
            style: TextStyle(
              color: colors.primary,
              backgroundColor: colors.primary.withValues(alpha: .16),
              fontWeight: AppWeight.title,
            ),
          ),
        );
      }
    }
    if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
    return Semantics(
      label: '${secondary ? '次轨' : '主轨'}：${cue.text}',
      child: Text.rich(
        TextSpan(children: spans),
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

String _time(int milliseconds) {
  final seconds = math.max(0, milliseconds) ~/ 1000;
  String two(int value) => value.toString().padLeft(2, '0');
  return seconds >= 3600
      ? '${seconds ~/ 3600}:${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}'
      : '${two(seconds ~/ 60)}:${two(seconds % 60)}';
}
