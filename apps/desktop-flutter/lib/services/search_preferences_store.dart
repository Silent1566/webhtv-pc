/// Aggregate-search preferences are separate from the legacy UI store, which
/// rebuilds its entire `ui` section when saving. No legacy key is migrated or lost.
library;

import 'log_service.dart';
import 'settings_file.dart';

class SearchPreferencesStore {
  SearchPreferencesStore({required this.path, this.log}) {
    final root = readSettingsRootSync(path);
    _aggregate = root['search_aggregate'] is bool
        ? root['search_aggregate'] as bool
        : true;
    _merge = root['search_aggregate_merge'] == true;
    final keys = root['search_site_keys'];
    if (keys is List) _siteKeys = _normalize(keys.whereType<String>());
  }

  final String path;
  final LogService? log;
  bool _aggregate = true;
  bool _merge = false;
  List<String>? _siteKeys;

  bool get aggregate => _aggregate;
  bool get merge => _merge;

  /// null means all eligible sites; an explicit empty list means none.
  List<String>? get siteKeys => _siteKeys;

  Future<bool> save({
    bool? aggregate,
    bool? merge,
    List<String>? siteKeys,
    bool resetSiteKeys = false,
  }) async {
    final keys = siteKeys == null ? null : _normalize(siteKeys);
    final result = writeSettingsSectionSync(
      path: path,
      writer: SettingsWriter.uiPreferences,
      mutate: (root) {
        if (aggregate != null) root['search_aggregate'] = aggregate;
        if (merge != null) root['search_aggregate_merge'] = merge;
        if (resetSiteKeys) {
          root.remove('search_site_keys');
        } else if (keys != null) {
          root['search_site_keys'] = keys;
        }
        return true;
      },
    );
    if (!result.ok) {
      log?.warning('聚合搜索设置保存失败：${result.error}', scope: 'search');
      return false;
    }
    if (aggregate != null) _aggregate = aggregate;
    if (merge != null) _merge = merge;
    if (resetSiteKeys) _siteKeys = null;
    if (keys != null) _siteKeys = keys;
    return true;
  }

  static List<String> _normalize(Iterable<String> keys) => List.unmodifiable(
    keys.map((key) => key.trim()).where((key) => key.isNotEmpty).toSet(),
  );
}
