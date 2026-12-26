/// B 站 mode 7 的声明式参数。坐标是相对画布的比例，角度为度，时间为毫秒。
/// 仅保留已验证的值，不解释脚本、字体路径或外部资源。
library;

import 'dart:convert';

typedef DanmakuSpecial = ({
  double x,
  double y,
  double endX,
  double endY,
  double startAlpha,
  double endAlpha,
  int durationMs,
  int moveMs,
  int delayMs,
  double rotateZ,
  double rotateY,
  bool stroke,
  bool easeIn,
});

typedef SpecialPayload = ({String text, DanmakuSpecial effect});

/// 旧式像素坐标以 672 × 438 为基准。新式相对坐标不随字号变化。
double? _coordinate(Object? value, int extent, bool relative) {
  final n = _number(value);
  if (relative) return n != null && n.abs() <= 4 ? n : null;
  if (n == null || n.abs() > extent * 4) return null;
  return n.abs() <= 1 ? n : n / extent;
}

double? _number(Object? value) {
  final n = switch (value) {
    num v => v.toDouble(),
    String v => double.tryParse(v),
    _ => null,
  };
  return n != null && n.isFinite ? n : null;
}

/// XML 和 TXT 都只能带有界的 JSON 数组，不把坏数据退化成滚动原文。
SpecialPayload? parseSpecialPayload(String raw) {
  if (raw.length > 4096 || !raw.trimLeft().startsWith('[')) return null;
  try {
    return decodeSpecialPayload(jsonDecode(raw));
  } on FormatException {
    return null;
  }
}

SpecialPayload? decodeSpecialPayload(Object? value, {bool relative = false}) {
  if (value is! List || value.length < 5) return null;
  final text = value[4];
  if (text is! String || text.trim().isEmpty || text.length > 256) return null;
  Object? at(int index) => index < value.length ? value[index] : null;
  final x = _coordinate(value[0], 672, relative);
  final y = _coordinate(value[1], 438, relative);
  final endX = _coordinate(at(7) ?? value[0], 672, relative);
  final endY = _coordinate(at(8) ?? value[1], 438, relative);
  if (x == null || y == null || endX == null || endY == null) return null;
  // 缓存按数值保存，不能把 1e-7 中的负号误作渐变分隔符。
  final alpha = switch (value[2]) {
    [num a, num b] when relative => [a, b],
    String s => s.split('-'),
    num n => [n],
    _ => null,
  };
  if (alpha == null || alpha.length > 2) return null;
  final startAlpha = _number(alpha.first);
  final endAlpha = _number(alpha.last);
  if (startAlpha == null ||
      endAlpha == null ||
      startAlpha < 0 ||
      startAlpha > 1 ||
      endAlpha < 0 ||
      endAlpha > 1) {
    return null;
  }
  final seconds = _number(value[3]);
  if (seconds == null || seconds < 0.001 || seconds > 60) return null;
  final durationMs = (seconds * 1000).round();
  final move = _number(at(9) ?? durationMs);
  final delay = _number(at(10) ?? 0);
  final z = _number(at(5) ?? 0);
  final yRotation = _number(at(6) ?? 0);
  if (move == null ||
      delay == null ||
      move < 0 ||
      delay < 0 ||
      move > 60000 ||
      delay > 60000 ||
      z == null ||
      yRotation == null) {
    return null;
  }
  return (
    text: text.trim(),
    effect: (
      x: x,
      y: y,
      endX: endX,
      endY: endY,
      startAlpha: startAlpha,
      endAlpha: endAlpha,
      durationMs: durationMs,
      moveMs: move.round().clamp(1, 60000),
      delayMs: delay.round(),
      rotateZ: z.remainder(360),
      rotateY: yRotation.remainder(360),
      stroke: !const {false, 'false', 0, '0'}.contains(at(11)),
      easeIn: const {true, 'true', 1, '1'}.contains(at(13)),
    ),
  );
}

/// 缓存中显式标记为相对坐标，避免反序列化时再次缩放越界的起止位置。
List<Object> encodeSpecialPayload(String text, DanmakuSpecial effect) => [
  effect.x,
  effect.y,
  [effect.startAlpha, effect.endAlpha],
  effect.durationMs / 1000,
  text,
  effect.rotateZ,
  effect.rotateY,
  effect.endX,
  effect.endY,
  effect.moveMs,
  effect.delayMs,
  effect.stroke,
  '',
  effect.easeIn,
];
