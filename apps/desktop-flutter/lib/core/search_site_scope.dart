import 'protocol.dart';

/// Explicit scope wins; disabling all-site search defaults to a usable home site.
String defaultSearchSiteKey({
  String? explicitSiteKey,
  required bool aggregate,
  Site? homeSite,
}) {
  final explicit = explicitSiteKey?.trim() ?? '';
  if (explicit.isNotEmpty) return explicit;
  if (aggregate || homeSite == null || homeSite.hide || !homeSite.searchable) {
    return '';
  }
  return homeSite.key.trim();
}

/// 单次搜索的站点范围：null 不限站点，空集合不搜索任何站点。
///
/// 显式选择在提交时去重并保存为不可变快照。
class SearchSiteScope {
  const SearchSiteScope.all() : siteKeys = null, group = '';

  SearchSiteScope.only(Iterable<String> siteKeys, {String group = ''})
    : siteKeys = Set<String>.unmodifiable(
        siteKeys.map((key) => key.trim()).where((key) => key.isNotEmpty),
      ),
      group = group.trim();

  final Set<String>? siteKeys;

  final String group;

  bool includes(String siteKey) =>
      siteKeys == null || siteKeys!.contains(siteKey.trim());
}
