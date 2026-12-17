/// 配置主地址与备用地址的有序集合及失败回退规则。
///
/// 对齐安卓版：
/// - `Config.urlsJson` 保存同一接口的主备地址列表，顺序表达连接优先级；
/// - `Config.replaceUrl`：主地址切换后旧主地址从列表移除，新地址排到最前。
library;

/// 清洗地址列表：trim、去空、保序去重。
List<String> normalizeConfigAddresses(Iterable<String> values) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in values) {
    final value = raw.trim();
    if (value.isEmpty) continue;
    if (seen.add(value)) result.add(value);
  }
  return result;
}

/// 备用地址列表归一化：去空、去重，并排除与主地址相同的项。
List<String> normalizeConfigBackupAddresses(
  String primary,
  Iterable<String> backups,
) {
  final primaryTrimmed = primary.trim();
  return [
    for (final value in normalizeConfigAddresses(backups))
      if (value != primaryTrimmed) value,
  ];
}

/// 解析备用地址多行文本（每行一个），排除主地址、空行与重复项。
List<String> parseConfigBackupAddresses(String text, {String primary = ''}) {
  final lines = text.split(RegExp(r'\r\n|\r|\n'));
  return normalizeConfigBackupAddresses(primary, lines);
}

/// 编辑弹窗回填：每行一个备用地址。
String formatConfigBackupAddresses(Iterable<String> backups) =>
    normalizeConfigAddresses(backups).join('\n');

/// 失败回退候选：主地址在前，全部备用地址按录入顺序在后，去重但不截断。
List<String> configFailoverCandidates({
  required String primary,
  required Iterable<String> backups,
}) {
  final primaryTrimmed = primary.trim();
  if (primaryTrimmed.isEmpty) return const [];
  return List.unmodifiable(
    normalizeConfigAddresses([primaryTrimmed, ...backups]),
  );
}

/// 主地址切换到 [nextPrimary] 后的备用地址列表。
///
/// 对齐安卓 `Config.replaceUrl(oldPrimary, nextPrimary)`：
/// 从 `[oldPrimary, ...backups]` 移除旧主地址和命中项，把命中项放回第 0 位；
/// 返回剩下的备用地址（不含新主地址）。旧主地址不保留在备用列表中。
List<String> configBackupsAfterAddressSwitch({
  required String currentPrimary,
  required Iterable<String> backups,
  required String nextPrimary,
}) {
  final oldPrimary = currentPrimary.trim();
  final newPrimary = nextPrimary.trim();
  final ordered = normalizeConfigAddresses([oldPrimary, ...backups]);
  ordered.remove(oldPrimary);
  if (newPrimary.isEmpty) return List.unmodifiable(ordered);
  ordered.remove(newPrimary);
  ordered.insert(0, newPrimary);
  return List.unmodifiable(ordered.skip(1));
}
