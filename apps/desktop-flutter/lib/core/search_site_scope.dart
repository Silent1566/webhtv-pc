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
