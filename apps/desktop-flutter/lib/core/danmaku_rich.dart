// Port of Android RichDanmakuStyle.java (WebHTV contributors, Apache-2.0).
// 只用弹幕源数据决定装饰；不修改原文、原色，不读取显示色或绘制时钟。
import 'dart:math' as math;

import 'danmaku.dart';
import 'danmaku_style.dart';

enum RichFrameKind { heartPill, pill, hex, hot }

class RichDanmaku {
  const RichDanmaku({
    required this.kind,
    required this.text,
    required this.frame,
    required this.accent,
    this.count,
    this.effect,
  });

  final RichFrameKind kind;
  final String text;
  final bool frame;
  final int accent;
  final String? count;
  final DanmakuPrismEffect? effect;
}

bool _eligible(DanmakuItem item) =>
    item.type == DanmakuType.scroll && item.pool == 0 && item.text.isNotEmpty;

final _suffix = RegExp(r'\u200a(?:\ufe0f?♡|🔥)([0-9]{1,8}(?:[.][0-9])?[kw]?)$');

Match? _marker(String text) {
  final start = text.lastIndexOf('\u200a');
  if (start <= 0 || text.length - start > 14) return null;
  return _suffix.matchAsPrefix(text, start);
}

bool _chromatic(int color) {
  final r = color >> 16 & 255;
  final g = color >> 8 & 255;
  final b = color & 255;
  return math.max(r, math.max(g, b)) - math.min(r, math.min(g, b)) >= 35;
}

int _sourceColor(DanmakuItem item) {
  for (final color in item.sourceGradientColors ?? const <int>[]) {
    if (_chromatic(color)) return color;
  }
  return _chromatic(item.color) ? item.color : 0;
}

// Java String.hashCode 逐 UTF-16 单元累积，Long.hashCode 折叠高低 32 位。
// 每轮截断至无符号 32 位，使后续右移与 Java int 的 >>> 一致。
int _longHash(int value) => (value ^ (value >>> 32)).toUnsigned(32);

int _hash(DanmakuItem item) {
  var value = 0;
  for (final unit in item.text.codeUnits) {
    value = (31 * value + unit).toUnsigned(32);
  }
  value = (31 * value + _longHash(item.timeMs)).toUnsigned(32);
  value = ((value ^ (value >> 16)) * 0x7feb352d).toUnsigned(32);
  value = ((value ^ (value >> 15)) * 0x846ca68b).toUnsigned(32);
  return value ^ (value >> 16);
}

const _slots = [
  100,
  30,
  55,
  75,
  40,
  90,
  15,
  65,
  50,
  5,
  85,
  35,
  60,
  20,
  95,
  45,
  70,
  25,
  80,
  10,
];
const _excluded = 101;

/// [cursor] 是此前合格的普通滚动弹幕数；直播不等待凑满一组。
int rankLiveDanmaku(DanmakuItem item, int cursor) {
  if (!_eligible(item)) return _excluded;
  final threshold = _slots[cursor % _slots.length];
  if (threshold > 10 && _sourceColor(item) == 0 && _marker(item.text) == null) {
    return _excluded;
  }
  return threshold;
}

enum _Priority { marked, colored, plain, whiteFire }

_Priority _priority(DanmakuItem item) {
  final marker = _marker(item.text);
  final colored = _sourceColor(item) != 0;
  if (marker == null) return colored ? _Priority.colored : _Priority.plain;
  // 白色热评仅保留金色计数，不与其他弹幕争抢加框名额。
  if (!colored && item.text.startsWith('🔥', marker.start + 1)) {
    return _Priority.whiteFire;
  }
  return _Priority.marked;
}

/// 在时间窗口裁剪前按源顺序每 20 条排一次序。用实例区分同文同刻的不同弹幕。
Map<DanmakuItem, int> rankRichDanmaku(List<DanmakuItem> sorted) {
  final ranks = Map<DanmakuItem, int>.identity();
  final group = <({DanmakuItem item, int score, int order})>[];

  void assign() {
    group.sort((a, b) {
      final score = a.score.compareTo(b.score);
      if (score != 0) return score;
      final text = a.item.text.compareTo(b.item.text);
      return text != 0 ? text : a.order.compareTo(b.order);
    });
    // 末组不满时仅对已到达的槽位排序；每第 10、20 个槽位提供一份白字预算。
    final thresholds = _slots.sublist(0, group.length)..sort();
    var whiteBudget = thresholds.where((slot) => slot <= 10).length;
    for (var i = 0; i < group.length; i++) {
      final entry = group[i];
      final priority = _Priority.values[entry.score >> 29];
      final excluded =
          priority == _Priority.whiteFire ||
          (priority == _Priority.plain && whiteBudget-- <= 0);
      ranks[entry.item] = excluded ? _excluded : thresholds[i];
    }
    group.clear();
  }

  for (final item in sorted) {
    if (!_eligible(item)) continue;
    final score = (_priority(item).index << 29) | (_hash(item) & 0x1fffffff);
    group.add((item: item, score: score, order: group.length));
    if (group.length == _slots.length) assign();
  }
  if (group.isNotEmpty) assign();
  return ranks;
}

/// [threshold] 为 0 表示未排序的独立样本，此时使用稳定百分位。
RichDanmaku? resolveRichDanmaku(
  DanmakuItem item,
  DanmakuStyle style, {
  int threshold = 0,
}) {
  if (!style.richStyleEnabled || !_eligible(item)) return null;
  final marker = _marker(item.text);
  final color = _sourceColor(item);
  final hot = marker != null && item.text.startsWith('🔥', marker.start + 1);
  late final seed = _hash(item);
  if (threshold == 0) {
    threshold = 1 + (seed & 0x7fffffff) % 100;
    if (threshold > 10 && color == 0 && marker == null) threshold = _excluded;
  }
  final frame =
      threshold <= math.min(100, style.richStyleRatio) && (!hot || color != 0);
  final animate =
      style.richStyleStrength == DanmakuRichStrength.prism &&
      item.text.length <= 32;
  if (!frame && marker == null && !animate) return null;

  final text = marker == null
      ? item.text
      : item.text.substring(0, marker.start);
  final count = marker?.group(1);
  final red = color >> 16 & 255;
  final green = color >> 8 & 255;
  final blue = color & 255;
  final cyan = blue > red && green >= red && blue >= green * 0.7;
  final purple = (blue > green && blue > red) || (color == 0 && count == null);
  final kind = hot
      ? RichFrameKind.hot
      : cyan
      ? RichFrameKind.hex
      : count != null
      ? RichFrameKind.heartPill
      : RichFrameKind.pill;
  final accent = hot
      ? 0xffffbd56
      : cyan
      ? 0xff67eee6
      : purple
      ? 0xffc69afa
      : 0xffff85b1;
  DanmakuPrismEffect? effect;
  if (animate) {
    final mask = style.activePrismMask;
    effect = mask != 0
        ? _mix(mask, seed + _longHash(item.rowId))
        : _choose(text, hot, count != null, frame, cyan, color, seed);
  }
  return RichDanmaku(
    kind: kind,
    text: text,
    frame: frame,
    accent: accent,
    count: count,
    effect: effect,
  );
}

DanmakuPrismEffect _mix(int mask, int seed) {
  final effects = DanmakuPrismEffect.values.where((e) => e.bit & mask != 0);
  return effects.elementAt((seed & 0x7fffffff) % effects.length);
}

// 顺序即优先级，保留简繁体和大小写的原始匹配规则。
const _keywords = {
  DanmakuPrismEffect.wave: ['哈哈', '笑死', '可爱', '可愛', 'Haha'],
  DanmakuPrismEffect.arc: ['高能', '来了来了', '來了來了'],
  DanmakuPrismEffect.impact: ['起立', '太帅', '太帥', '燃起来', '燃起來'],
  DanmakuPrismEffect.fan: ['折扇', '古风', '古風', '国风', '國風', '仙气', '仙氣'],
  DanmakuPrismEffect.beat: ['节拍', '節拍', '踩点', '踩點', '好听', '好聽', 'BGM', 'bgm'],
  DanmakuPrismEffect.bubbles: ['泡泡', '冒泡', '潜水', '潛水', '好甜'],
  DanmakuPrismEffect.orbit: ['星环', '星環', '星空', '宇宙', '银河', '銀河'],
};

DanmakuPrismEffect _choose(
  String text,
  bool hot,
  bool liked,
  bool frame,
  bool cyan,
  int color,
  int seed,
) {
  if (hot) return DanmakuPrismEffect.embers;
  if (liked) return DanmakuPrismEffect.stars;
  for (final entry in _keywords.entries) {
    if (entry.value.any(text.contains)) return entry.key;
  }
  if (frame) return cyan ? DanmakuPrismEffect.arc : DanmakuPrismEffect.crystal;
  if (color != 0 || seed.isOdd) return DanmakuPrismEffect.aurora;
  return DanmakuPrismEffect.meteor;
}
