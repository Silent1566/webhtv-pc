/// Persisted contracts for navigation-driven playback and source selection.
library;

import 'dart:collection';

enum NavigationPlaybackMode { legacy, sourceAware, autoPlay, search }

NavigationPlaybackMode effectiveNavigationPlaybackMode(
  NavigationPlaybackMode mode, {
  required bool isNavigationSource,
}) => mode == NavigationPlaybackMode.sourceAware && isNavigationSource
    ? NavigationPlaybackMode.search
    : mode;

/// A per-configuration source range and its independent playback priority.
final class NavigationSourceSelection {
  NavigationSourceSelection({
    this.allSources = true,
    Set<String> selectedSiteKeys = const {},
    List<String> prioritySiteKeys = const [],
  }) : selectedSiteKeys = UnmodifiableSetView(
         _uniqueKeys(selectedSiteKeys).toSet(),
       ),
       prioritySiteKeys = List.unmodifiable(_uniqueKeys(prioritySiteKeys));

  final bool allSources;
  final Set<String> selectedSiteKeys;
  final List<String> prioritySiteKeys;

  bool includes(String key) {
    final normalized = key.trim();
    return normalized.isNotEmpty &&
        (allSources || selectedSiteKeys.contains(normalized));
  }

  /// Orders available keys without filtering them; source inclusion is independent.
  List<String> orderKeys(Iterable<String> availableKeys) {
    final available = _uniqueKeys(availableKeys);
    final remaining = available.toSet();
    final ordered = <String>[];
    for (final key in prioritySiteKeys) {
      if (remaining.remove(key)) ordered.add(key);
    }
    for (final key in available) {
      if (remaining.remove(key)) ordered.add(key);
    }
    return List.unmodifiable(ordered);
  }

  NavigationSourceSelection copyWith({
    bool? allSources,
    Set<String>? selectedSiteKeys,
    List<String>? prioritySiteKeys,
  }) => NavigationSourceSelection(
    allSources: allSources ?? this.allSources,
    selectedSiteKeys: selectedSiteKeys ?? this.selectedSiteKeys,
    prioritySiteKeys: prioritySiteKeys ?? this.prioritySiteKeys,
  );

  Map<String, Object?> toJson() => {
    'scope': allSources ? 'all' : 'custom',
    'selectedSiteKeys': selectedSiteKeys.toList()..sort(),
    'prioritySiteKeys': prioritySiteKeys,
  };

  factory NavigationSourceSelection.fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    final allSources = map['scope'] != 'custom';
    return NavigationSourceSelection(
      allSources: allSources,
      selectedSiteKeys: _strings(map['selectedSiteKeys']).toSet(),
      prioritySiteKeys: _strings(map['prioritySiteKeys']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NavigationSourceSelection &&
      other.allSources == allSources &&
      other.selectedSiteKeys.length == selectedSiteKeys.length &&
      other.selectedSiteKeys.containsAll(selectedSiteKeys) &&
      _orderedEquals(other.prioritySiteKeys, prioritySiteKeys);

  @override
  int get hashCode => Object.hash(
    allSources,
    Object.hashAllUnordered(selectedSiteKeys),
    Object.hashAll(prioritySiteKeys),
  );

  @override
  String toString() =>
      'NavigationSourceSelection(allSources: $allSources, '
      'selectedSiteKeys: $selectedSiteKeys, prioritySiteKeys: $prioritySiteKeys)';
}

/// Global playback behavior plus independent source overrides per configuration.
final class NavigationPlaybackSettings {
  NavigationPlaybackSettings({
    this.mode = NavigationPlaybackMode.autoPlay,
    this.maxMatchedSources = 3,
    this.preferCompleteSources = true,
    this.minEpisodeCompletenessPercent = 80,
    Map<String, NavigationSourceSelection> byConfig = const {},
  }) : byConfig = UnmodifiableMapView(_normalizedScopes(byConfig));

  final NavigationPlaybackMode mode;
  final int maxMatchedSources;
  final bool preferCompleteSources;
  final int minEpisodeCompletenessPercent;
  final Map<String, NavigationSourceSelection> byConfig;

  NavigationSourceSelection forConfig(String scopeKey) =>
      byConfig[scopeKey.trim()] ?? NavigationSourceSelection();

  NavigationPlaybackSettings withConfig(
    String scopeKey,
    NavigationSourceSelection selection,
  ) {
    final key = scopeKey.trim();
    if (key.isEmpty || key == 'default') return this;
    final next = Map<String, NavigationSourceSelection>.of(byConfig)
      ..[key] = selection;
    return copyWith(byConfig: next);
  }

  NavigationPlaybackSettings copyWith({
    NavigationPlaybackMode? mode,
    int? maxMatchedSources,
    bool? preferCompleteSources,
    int? minEpisodeCompletenessPercent,
    Map<String, NavigationSourceSelection>? byConfig,
  }) => NavigationPlaybackSettings(
    mode: mode ?? this.mode,
    maxMatchedSources: maxMatchedSources ?? this.maxMatchedSources,
    preferCompleteSources: preferCompleteSources ?? this.preferCompleteSources,
    minEpisodeCompletenessPercent:
        minEpisodeCompletenessPercent ?? this.minEpisodeCompletenessPercent,
    byConfig: byConfig ?? this.byConfig,
  );

  NavigationPlaybackSettings normalized() => NavigationPlaybackSettings(
    mode: mode,
    maxMatchedSources: maxMatchedSources >= 1 && maxMatchedSources <= 20
        ? maxMatchedSources
        : 3,
    preferCompleteSources: preferCompleteSources,
    minEpisodeCompletenessPercent:
        minEpisodeCompletenessPercent >= 1 &&
            minEpisodeCompletenessPercent <= 100
        ? minEpisodeCompletenessPercent
        : 80,
    byConfig: byConfig,
  );

  Map<String, Object?> toJson() {
    final settings = normalized();
    return {
      'version': 2,
      'mode': settings.mode.name,
      'maxMatchedSources': settings.maxMatchedSources,
      'preferCompleteSources': settings.preferCompleteSources,
      'minEpisodeCompletenessPercent': settings.minEpisodeCompletenessPercent,
      'byConfig': <String, Object?>{
        for (final entry in settings.byConfig.entries)
          entry.key: entry.value.toJson(),
      },
    };
  }

  factory NavigationPlaybackSettings.fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    final mode = NavigationPlaybackMode.values.firstWhere(
      (item) => item.name == map['mode'],
      orElse: () => NavigationPlaybackMode.autoPlay,
    );
    final count = map['maxMatchedSources'];
    final preferComplete = map['preferCompleteSources'];
    final percent = map['minEpisodeCompletenessPercent'];
    final byConfigRaw = map['byConfig'];
    return NavigationPlaybackSettings(
      mode: mode,
      maxMatchedSources: count is int ? count : 3,
      preferCompleteSources: preferComplete is bool ? preferComplete : true,
      minEpisodeCompletenessPercent: percent is int ? percent : 80,
      byConfig: byConfigRaw is Map
          ? {
              for (final entry in byConfigRaw.entries)
                if (entry.key is String &&
                    entry.value is Map &&
                    entry.key.trim().isNotEmpty)
                  entry.key: NavigationSourceSelection.fromJson(entry.value),
            }
          : const {},
    ).normalized();
  }

  @override
  bool operator ==(Object other) =>
      other is NavigationPlaybackSettings &&
      other.mode == mode &&
      other.maxMatchedSources == maxMatchedSources &&
      other.preferCompleteSources == preferCompleteSources &&
      other.minEpisodeCompletenessPercent == minEpisodeCompletenessPercent &&
      _mapEquals(other.byConfig, byConfig);

  @override
  int get hashCode => Object.hash(
    mode,
    maxMatchedSources,
    preferCompleteSources,
    minEpisodeCompletenessPercent,
    Object.hashAllUnordered(
      byConfig.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
  );

  @override
  String toString() =>
      'NavigationPlaybackSettings(mode: $mode, '
      'maxMatchedSources: $maxMatchedSources, '
      'preferCompleteSources: $preferCompleteSources, '
      'minEpisodeCompletenessPercent: $minEpisodeCompletenessPercent, '
      'byConfig: $byConfig)';
}

List<String> _uniqueKeys(Iterable<Object?> values) {
  final seen = <String>{};
  final keys = <String>[];
  for (final value in values) {
    if (value is! String) continue;
    final key = value.trim();
    if (key.isNotEmpty && seen.add(key)) keys.add(key);
  }
  return keys;
}

List<String> _strings(Object? raw) =>
    raw is Iterable ? _uniqueKeys(raw.cast<Object?>()) : const [];

Map<String, NavigationSourceSelection> _normalizedScopes(
  Map<String, NavigationSourceSelection> scopes,
) {
  final normalized = <String, NavigationSourceSelection>{};
  for (final entry in scopes.entries) {
    final key = entry.key.trim();
    if (key.isNotEmpty && key != 'default') normalized[key] = entry.value;
  }
  return normalized;
}

bool _orderedEquals<T>(List<T> first, List<T> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

bool _mapEquals<K, V>(Map<K, V> first, Map<K, V> second) {
  if (first.length != second.length) return false;
  for (final entry in first.entries) {
    if (second[entry.key] != entry.value) return false;
  }
  return true;
}
