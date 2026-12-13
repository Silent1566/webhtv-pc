/// 弹幕内容浏览纯逻辑（对齐安卓 `ui/dialog/DanmakuContent.java`）。
///
/// 职责：按关键词过滤并按时间排序、二分查找当前播放时刻对应的弹幕索引、
/// 计算考虑时间偏移后的跳播位置、格式化时间戳与高亮区间。
library;

import 'danmaku.dart';

/// 文本中命中关键词的区间（半开 `[start, end)`）。
class DanmakuTextRange {
  const DanmakuTextRange(this.start, this.end);

  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is DanmakuTextRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'DanmakuTextRange($start, $end)';
}

/// 过滤非空弹幕并按出现时间升序排列；[keyword] 为空时返回全部有效条目。
List<DanmakuItem> filterDanmakuContent(
  List<DanmakuItem> source, {
  String keyword = '',
}) {
  if (source.isEmpty) return const [];
  final query = keyword.trim().toLowerCase();
  final result = <DanmakuItem>[];
  for (final item in source) {
    if (item.text.isEmpty) continue;
    if (query.isEmpty || item.text.toLowerCase().contains(query)) {
      result.add(item);
    }
  }
  result.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return List.unmodifiable(result);
}

/// 点击某条弹幕后应跳转到的播放位置（毫秒）。
///
/// 正偏移（`timeOffsetMs > 0`）表示弹幕延后出现，因此弹幕在视频里实际
/// 出现于 `itemTimeMs + timeOffsetMs`。结果夹取到 `[0, durationMs]`
/// （当 `durationMs > 0` 时）。
int danmakuSeekPositionMs({
  required int itemTimeMs,
  required int timeOffsetMs,
  int durationMs = 0,
}) {
  final shifted = itemTimeMs + timeOffsetMs;
  if (shifted <= 0) return 0;
  if (durationMs > 0 && shifted > durationMs) return durationMs;
  return shifted;
}

/// 在按 `timeMs` 升序排列的 [items] 中，二分查找当前播放时刻 [positionMs]
/// 对应的最近一条弹幕下标（满足 `item.timeMs + timeOffsetMs <= positionMs`）。
///
/// 列表为空或全部弹幕都在当前时刻之后时返回 `-1`。
int currentDanmakuContentIndex(
  List<DanmakuItem> items, {
  required int positionMs,
  int timeOffsetMs = 0,
}) {
  if (items.isEmpty) return -1;
  var low = 0;
  var high = items.length - 1;
  var found = -1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    final shifted = items[mid].timeMs + timeOffsetMs;
    if (shifted <= positionMs) {
      found = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return found;
}

/// 格式化弹幕时间戳：`MM:SS`（不足 1 小时）或 `H:MM:SS`。
String formatDanmakuTime(int timeMs) {
  final clamped = timeMs < 0 ? 0 : timeMs;
  final totalSeconds = clamped ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds ~/ 60) % 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$mm:$ss';
}

/// 找出 [text] 中所有不重叠的大小写不敏感命中区间，用于列表高亮。
List<DanmakuTextRange> danmakuMatchRanges(String text, String keyword) {
  final query = keyword.trim();
  if (text.isEmpty || query.isEmpty) return const [];
  final lowerText = text.toLowerCase();
  final lowerQuery = query.toLowerCase();
  final ranges = <DanmakuTextRange>[];
  var from = 0;
  while (from <= lowerText.length - lowerQuery.length) {
    final index = lowerText.indexOf(lowerQuery, from);
    if (index < 0) break;
    ranges.add(DanmakuTextRange(index, index + lowerQuery.length));
    from = index + lowerQuery.length;
  }
  return ranges;
}
