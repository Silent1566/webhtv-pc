import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/lan_mesh.dart';
import '../core/lan_mesh_records.dart';
import '../state/app_state.dart';
import 'lan_mesh_credential_store.dart';
import 'lan_mesh_portable_codec.dart';
import 'lan_mesh_portable_inbox.dart';

/// Nine opt-in extensions only. Foreign nonportable rows are inert inbox data.
/// The replica serializes calls and supplies resolved causal winners, never siblings.
final class MeshPortableAdapters {
  MeshPortableAdapters({
    required this.state,
    required this.actorId,
    this.groupId,
    MeshCredentialBackend? secureBackend,
  }) : _inbox = MeshPortableInbox(
         dataDir: state.paths.dataDir,
         profile: state.paths.configDir,
         groupId: groupId,
         secureBackend: secureBackend,
       ) {
    if (!isMeshId(actorId)) throw const MeshException('共享组设备标识无效');
  }
  final AppState state;
  final String actorId;
  final String? groupId;
  final MeshPortableInbox _inbox;
  Set<MeshModule> _selection = {};
  final Map<String, MeshVersion> _versions = {};
  int _sequence = 0;
  static const _isolated = <MeshModule>{
    MeshModule.tracks,
    MeshModule.devices,
    MeshModule.webHome,
    MeshModule.loginState,
    MeshModule.wallpaper,
  };

  bool validates(MeshModule module, String key, Uint8List bytes) =>
      meshPortableProject(key, module, bytes) != null;
  Uint8List? project(MeshModule module, String key, Uint8List bytes) =>
      meshPortableProject(key, module, bytes)?.bytes;
  bool safeToCache(MeshModule module, String key, Uint8List bytes) {
    if (module == MeshModule.loginState) return false;
    final safe = project(module, key, bytes);
    return safe != null && _equal(safe, bytes);
  }

  Future<Map<MeshModule, int>> counts() => _inbox.counts();
  Future<void> clear() async {
    _selection = {};
    _versions.clear();
    await _inbox.clear();
  }

  Future<MeshSnapshot> capture(
    Set<MeshModule> modules, {
    required bool Function() isCurrent,
  }) async {
    final selected = <MeshModule>{
      for (final module in modules)
        if (meshPortableModules.contains(module) &&
            (_inbox.groupId != null || !_isolated.contains(module)))
          module,
    };
    _selection = {};
    final items = <String, MeshPortableRecord>{};
    bool allowed() => isCurrent() && !state.incognito;
    if (!allowed()) return _snapshot({}, {});
    final staged = await _inbox.records(
      includeSensitive: selected.contains(MeshModule.loginState),
    );
    if (!allowed()) return _snapshot({}, {});
    for (final record in staged) {
      if (selected.contains(record.module)) items[record.key] = record;
    }
    void addPref(MeshModule module, String name, String type, Object value) {
      if (!selected.contains(module)) return;
      final row = <String, Object?>{'name': name, 'type': type, 'value': value};
      final key = meshPortableKey('pref', row);
      final item = meshPortableProject(
        key,
        module,
        utf8.encode(jsonEncode({'kind': 'pref', 'row': row})),
      );
      if (item != null) items[key] = item;
    }

    if (selected.contains(MeshModule.settings)) {
      addPref(
        MeshModule.settings,
        'theme_mode',
        'int',
        switch (state.themeMode) {
          'light' => 0,
          'dark' => 1,
          _ => -1,
        },
      );
      addPref(
        MeshModule.settings,
        'global_history_mode',
        'int',
        state.historyScope == 'global' ? 1 : 0,
      );
      if (['tmdb', 'title'].contains(state.historyAggregation)) {
        addPref(
          MeshModule.settings,
          'history_aggregation_by_tmdb',
          'boolean',
          state.historyAggregation == 'tmdb',
        );
      }
    }
    if (selected.contains(MeshModule.search)) {
      addPref(
        MeshModule.search,
        'keyword',
        'string',
        jsonEncode(state.recentSearchKeywords.take(10).toList()),
      );
    }
    if (selected.contains(MeshModule.spider)) {
      addPref(
        MeshModule.spider,
        'search_similarity',
        'int',
        state.searchSimilarity,
      );
      addPref(MeshModule.spider, 'search_thread', 'int', state.searchThread);
    }
    if (selected.contains(MeshModule.config)) {
      for (final config in state.savedConfigs.take(64)) {
        if (!allowed()) return _snapshot({}, {});
        if (!meshPortablePublicUrl(config.origin) ||
            config.bridgeDevice.isNotEmpty ||
            config.bridgeInterfaceKey.isNotEmpty) {
          continue;
        }
        final row = <String, Object?>{
          'type': 0,
          'time': config.updatedAt.millisecondsSinceEpoch,
          'url': config.origin,
          'json': null,
          'name': config.name,
          'logo': null,
          'home': null,
          'parse': null,
          'syncIdentity': '',
          'syncAddressAliasesJson': '[]',
        };
        final key = meshPortableKey('Config', row);
        final item = meshPortableProject(
          key,
          MeshModule.config,
          utf8.encode(jsonEncode({'kind': 'Config', 'row': row})),
        );
        if (item != null) items.putIfAbsent(key, () => item);
      }
    }
    if (!allowed()) return _snapshot({}, {});
    _selection = Set.unmodifiable(selected);
    return _snapshot(selected, items);
  }

  MeshSnapshot _snapshot(
    Set<MeshModule> modules,
    Map<String, MeshPortableRecord> items,
  ) {
    final entries = <String, MeshEntry>{}, objects = <String, Uint8List>{};
    final keys = items.keys.toList()..sort();
    for (final key in keys) {
      final item = items[key]!,
          hash = Uint8List.fromList(sha256.convert(item.bytes).bytes);
      final id = meshOperationId(actorId, key, hash, 1);
      var version = _versions[key];
      if (version == null || version.id != id) {
        _sequence++;
        version = MeshVersion(
          id: id,
          clock: {actorId: _sequence},
          modifiedAt: 1,
          size: item.bytes.length,
          hash: hash,
          file: key.startsWith('file/'),
        );
        _versions[key] = version;
      }
      entries[key] = MeshEntry(item.module, version);
      objects[id] = Uint8List.fromList(item.bytes);
    }
    if (_sequence == 0) _sequence = 1;
    return MeshSnapshot(
      MeshIndex(
        actorId: actorId,
        sequence: _sequence,
        modules: Set.unmodifiable(modules),
        entries: entries,
      ),
      objects,
    );
  }

  Future<({int received, int skipped})> apply(
    MeshSnapshot resolved, {
    required bool Function() isCurrent,
  }) async {
    var received = 0, skipped = 0;
    bool allowed() => isCurrent() && !state.incognito;
    if (!allowed()) {
      return (received: 0, skipped: resolved.index.entries.length);
    }
    final keys = resolved.index.entries.keys.toList()..sort();
    for (final key in keys) {
      final entry = resolved.index.entries[key]!;
      if (!allowed()) {
        skipped += keys.length - received - skipped;
        break;
      }
      if (!_selection.contains(entry.module) ||
          !meshPortableModules.contains(entry.module) ||
          entry.versions.length != 1) {
        skipped++;
        continue;
      }
      final v = entry.version;
      if (!isValidMeshVersion(v) || v.file != key.startsWith('file/')) {
        skipped++;
        continue;
      }
      if (v.deleted) {
        // Deletions affect isolated candidates only, never active app data or credentials.
        if (_inbox.groupId != null &&
            await _inbox.remove(key, entry.module, isCurrent: allowed)) {
          received++;
        } else {
          skipped++;
        }
        continue;
      }
      final bytes = resolved.objects[v.id];
      if (bytes == null ||
          bytes.length != v.size ||
          !_equal(sha256.convert(bytes).bytes, v.hash!)) {
        skipped++;
        continue;
      }
      final record = meshPortableProject(key, entry.module, bytes);
      if (record == null || !allowed()) {
        skipped++;
        continue;
      }
      // Never persist a foreign script/full config: only the validated projection reaches inbox.
      if (await _applyPreference(record, allowed)) {
        received++;
        continue;
      }
      if (!allowed()) {
        skipped++;
        continue;
      }
      if (await _inbox.put(record, isCurrent: allowed)) {
        received++;
      } else {
        skipped++;
      }
    }
    return (received: received, skipped: skipped);
  }

  Future<bool> _applyPreference(
    MeshPortableRecord record,
    bool Function() allowed,
  ) async {
    if (!record.key.startsWith('pref/') || !allowed()) return false;
    final raw = jsonDecode(utf8.decode(record.bytes)) as Map;
    final row = raw['row'] as Map;
    final value = row['value'];
    switch (record.module) {
      case MeshModule.settings:
        switch (row['name']) {
          case 'theme_mode':
            if (state.themeMode ==
                switch (value) {
                  -1 => 'system',
                  0 => 'light',
                  _ => 'dark',
                }) {
              return true;
            }
            return state.setThemeMode(switch (value) {
              -1 => 'system',
              0 => 'light',
              _ => 'dark',
            });
          case 'global_history_mode':
            if (state.historyScope == (value == 1 ? 'global' : 'source')) {
              return true;
            }
            return state.setHistoryScope(value == 1 ? 'global' : 'source');
          case 'history_aggregation_by_tmdb':
            if (state.historyAggregation ==
                (value == true ? 'tmdb' : 'title')) {
              return true;
            }
            return state.setHistoryAggregation(
              value == true ? 'tmdb' : 'title',
            );
        }
      case MeshModule.search:
        if (row['name'] == 'keyword') {
          final words = (jsonDecode(value as String) as List).cast<String>();
          if (jsonEncode(words) == jsonEncode(state.recentSearchKeywords)) {
            return true;
          }
          return state.rememberMeshSearchKeywords(words);
        }
      case MeshModule.spider:
        if (row['name'] == 'search_similarity') {
          if (state.searchSimilarity != value) {
            await state.setSearchSimilarity(value as int);
          }
          return allowed() && state.searchSimilarity == value;
        }
        if (row['name'] == 'search_thread') {
          if (state.searchThread != value) {
            await state.setSearchThread(value as int);
          }
          return allowed() && state.searchThread == value;
        }
      default:
        return false;
    }
    return false;
  }
}

bool _equal(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
