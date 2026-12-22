import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/player_tracks.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/lan_mesh_adapters.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';
import 'package:webhtv_pc/services/lan_mesh_portable_codec.dart';
import 'package:webhtv_pc/services/lan_mesh_portable_inbox.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';

class _Secure implements MeshCredentialBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _State extends ChangeNotifier implements AppState {
  _State(this.paths);
  @override
  final AppPaths paths;
  @override
  bool incognito = false;
  @override
  String themeMode = 'dark';
  @override
  int searchSimilarity = 30;
  @override
  int searchThread = 20;
  @override
  String historyScope = 'source';
  @override
  String historyAggregation = 'tmdb';
  @override
  List<String> recentSearchKeywords = ['测试'];
  @override
  List<ConfigRecord> savedConfigs = [];
  @override
  Map<String, TrackChoice> meshTrackChoices = {};
  int writes = 0;
  @override
  Future<bool> setThemeMode(String value) async {
    writes++;
    themeMode = value;
    return true;
  }

  @override
  Future<bool> setHistoryScope(String value) async {
    writes++;
    historyScope = value;
    return true;
  }

  @override
  Future<bool> setHistoryAggregation(String value) async {
    writes++;
    historyAggregation = value;
    return true;
  }

  @override
  Future<void> setSearchSimilarity(int value) async {
    writes++;
    searchSimilarity = value;
  }

  @override
  Future<void> setSearchThread(int value) async {
    writes++;
    searchThread = value;
  }

  @override
  Future<bool> rememberMeshSearchKeywords(List<String> values) async {
    writes++;
    recentSearchKeywords = values;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const actor = '11111111-1111-4111-8111-111111111111';
  late Directory root;
  late _State state;
  late MeshPortableAdapters adapters;
  setUp(() {
    root = Directory.systemTemp.createTempSync('adapter-');
    state = _State(
      AppPaths.resolve(
        overrides: {
          'config': '${root.path}/config',
          'data': '${root.path}/data',
          'cache': '${root.path}/cache',
          'state': '${root.path}/state',
        },
      ),
    );
    adapters = MeshPortableAdapters(
      state: state,
      actorId: actor,
      groupId: '0123456789abcdef',
      secureBackend: _Secure(),
    );
  });
  tearDown(() {
    state.dispose();
    root.deleteSync(recursive: true);
  });

  test(
    'capture maps actual desktop settings/search without an active VOD source',
    () async {
      final a = await adapters.capture({
        MeshModule.settings,
        MeshModule.search,
        MeshModule.spider,
      }, isCurrent: () => true);
      final b = await adapters.capture({
        MeshModule.settings,
        MeshModule.search,
        MeshModule.spider,
      }, isCurrent: () => true);
      expect(a.index.modules, {
        MeshModule.settings,
        MeshModule.search,
        MeshModule.spider,
      });
      expect(a.index.sequence, greaterThan(0));
      expect(a.index.entries.keys, b.index.entries.keys);
      for (final key in a.index.entries.keys) {
        final version = a.index.entries[key]!.version;
        expect(version.id, b.index.entries[key]!.version.id);
        expect(version.clock[actor], greaterThan(0));
        expect(a.objects[version.id], isNotNull);
        final payload = jsonDecode(utf8.decode(a.objects[version.id]!)) as Map;
        expect(payload['kind'], 'pref');
        expect(
          key,
          meshPortableKey(
            'pref',
            Map<String, Object?>.from(payload['row'] as Map),
          ),
        );
      }
      final rows = a.objects.values
          .map((bytes) => (jsonDecode(utf8.decode(bytes)) as Map)['row'] as Map)
          .toList();
      expect(rows, contains(containsPair('name', 'keyword')));
      expect(rows, contains(containsPair('name', 'theme_mode')));
      expect(rows, contains(containsPair('name', 'search_thread')));
      expect(
        rows.where((row) => (row['name'] as String).contains('cache')),
        isEmpty,
      );
    },
  );

  test(
    'selected empty modules remain in complete capture without a VOD source',
    () async {
      final snapshot = await adapters.capture({
        MeshModule.tracks,
        MeshModule.devices,
        MeshModule.webHome,
        MeshModule.wallpaper,
        MeshModule.loginState,
      }, isCurrent: () => true);
      expect(snapshot.index.modules, {
        MeshModule.tracks,
        MeshModule.devices,
        MeshModule.webHome,
        MeshModule.wallpaper,
        MeshModule.loginState,
      });
      expect(snapshot.index.entries, isEmpty);
    },
  );

  test('validated search and setting preferences mutate real state only after local opt-in', () async {
    final source = MeshPortableAdapters(
      state: state,
      actorId: actor,
      groupId: '0123456789abcdef',
      secureBackend: _Secure(),
    );
    final captured = await source.capture({
      MeshModule.settings,
      MeshModule.search,
    }, isCurrent: () => true);
    state.themeMode = 'light';
    state.recentSearchKeywords = ['different'];
    expect((await adapters.apply(captured, isCurrent: () => true)).received, 0);
    expect(state.writes, 0);
    await adapters.capture({
      MeshModule.settings,
      MeshModule.search,
    }, isCurrent: () => true);
    expect(
      (await adapters.apply(captured, isCurrent: () => true)).received,
      greaterThan(0),
    );
    expect(state.themeMode, 'dark');
    expect(state.recentSearchKeywords, ['测试']);
    final writes = state.writes;
    expect(
      (await adapters.apply(captured, isCurrent: () => false)).received,
      0,
    );
    expect(state.writes, writes);
  });

  test(
    'selected foreign rows are staged across adapters, clear is group scoped',
    () async {
      final row = <String, Object?>{
        'uuid': '0123456789abcdef',
        'name': 'TV',
        'ip': '192.168.1.40',
        'type': 0,
      };
      final record = meshPortableProject(
        meshPortableKey('Device', row),
        MeshModule.devices,
        Uint8List.fromList(
          utf8.encode(jsonEncode({'kind': 'Device', 'row': row})),
        ),
      )!;
      final inbox = MeshPortableInbox(
        dataDir: state.paths.dataDir,
        profile: state.paths.configDir,
        groupId: '0123456789abcdef',
      );
      await inbox.put(record);
      expect(await adapters.counts(), containsPair(MeshModule.devices, 1));
      final captured = await adapters.capture({
        MeshModule.devices,
      }, isCurrent: () => true);
      expect(captured.index.entries, hasLength(1));
      expect(state.writes, 0);
      await adapters.clear();
      expect(await adapters.counts(), isEmpty);
    },
  );

  test('config export uses real saved public subscriptions without executable data', () async {
    state.savedConfigs = [
      ConfigRecord(
        id: 1,
        name: 'Public',
        origin: 'https://example.org/sub.json',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(20),
        siteCount: 1,
        liveCount: 0,
        json: {'spider': 'evil.jar', 'token': 'secret'},
      ),
      ConfigRecord(
        id: 2,
        name: 'Private',
        origin: 'http://10.0.0.1/sub.json',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(20),
        siteCount: 1,
        liveCount: 0,
      ),
      ConfigRecord(
        id: 3,
        name: 'Bridge',
        origin: 'https://example.org/bridge.json',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(20),
        siteCount: 1,
        liveCount: 0,
        bridgeDevice: 'tv',
      ),
    ];
    final snap = await adapters.capture({
      MeshModule.config,
    }, isCurrent: () => true);
    expect(snap.index.entries, hasLength(1));
    final row =
        (jsonDecode(utf8.decode(snap.objects.values.single)) as Map)['row']
            as Map;
    expect(row['url'], 'https://example.org/sub.json');
    expect(row['json'], isNull);
    expect(row['parse'], isNull);
    expect(state.writes, 0);
  });

  test(
    'every selected foreign row is validated and really staged, never active',
    () async {
      final source = MeshPortableInbox(
        dataDir: state.paths.dataDir,
        profile: state.paths.configDir,
        groupId: '0123456789abcdef',
        secureBackend: _Secure(),
      );
      final rows = [
        (
          'Track',
          MeshModule.tracks,
          <String, Object?>{
            'type': 1,
            'key': 'site@@@movie',
            'name': 'Chinese',
            'format': 'aac',
            'selected': 1,
          },
        ),
        (
          'Device',
          MeshModule.devices,
          <String, Object?>{
            'uuid': '0123456789abcdef',
            'name': 'TV',
            'ip': '192.168.1.40',
            'type': 0,
          },
        ),
        (
          'pref',
          MeshModule.webHome,
          <String, Object?>{
            'name': 'web_home_extension',
            'type': 'boolean',
            'value': true,
          },
        ),
        (
          'Config',
          MeshModule.config,
          <String, Object?>{
            'type': 0,
            'time': 12,
            'url': 'https://example.org/sub.json',
            'name': 'Source',
            'json': 'evil',
            'home': 'exec',
            'parse': 'exec',
            'logo': null,
            'syncIdentity': '',
            'syncAddressAliasesJson': '[]',
          },
        ),
      ];
      final entries = <String, MeshEntry>{}, objects = <String, Uint8List>{};
      var counter = 0;
      for (final (kind, module, row) in rows) {
        final record = meshPortableProject(
          meshPortableKey(kind, row),
          module,
          Uint8List.fromList(
            utf8.encode(jsonEncode({'kind': kind, 'row': row})),
          ),
        )!;
        final bytes = record.bytes;
        final hash = Uint8List.fromList(sha256.convert(bytes).bytes);
        final v = MeshVersion(
          id: meshOperationId(actor, record.key, hash, 1),
          clock: {actor: ++counter},
          modifiedAt: 1,
          size: bytes.length,
          hash: hash,
        );
        entries[record.key] = MeshEntry(module, v);
        objects[v.id] = bytes;
      }
      final selected = rows.map((row) => row.$2).toSet();
      await adapters.capture(selected, isCurrent: () => true);
      final resolved = MeshSnapshot(
        MeshIndex(
          actorId: actor,
          sequence: counter,
          modules: selected,
          entries: entries,
        ),
        objects,
      );
      expect(
        (await adapters.apply(resolved, isCurrent: () => true)).received,
        rows.length,
      );
      expect((await source.records()).length, rows.length);
      expect(state.writes, 0);
      final restored = await adapters.capture(selected, isCurrent: () => true);
      expect(restored.index.entries.keys, containsAll(entries.keys));
      for (final entryRow in entries.entries) {
        final key = entryRow.key, entry = entryRow.value;
        expect(
          adapters.validates(entry.module, key, objects[entry.version.id]!),
          isTrue,
        );
        expect(
          adapters.safeToCache(entry.module, key, objects[entry.version.id]!),
          isTrue,
        );
      }
    },
  );

  test('invalid hash, file flag, clocks, unknown keys and multiple winners never mutate state', () async {
    final good = await adapters.capture({
      MeshModule.settings,
    }, isCurrent: () => true);
    final row = good.index.entries.entries.first;
    final v = row.value.version;
    final cases = [
      MeshEntry(
        row.value.module,
        MeshVersion(
          id: v.id,
          clock: v.clock,
          modifiedAt: v.modifiedAt,
          size: v.size,
          hash: v.hash,
          file: true,
        ),
      ),
      MeshEntry.withVersions(row.value.module, [v, v]),
      MeshEntry(
        row.value.module,
        MeshVersion(
          id: v.id,
          clock: const {},
          modifiedAt: v.modifiedAt,
          size: v.size,
          hash: v.hash,
        ),
      ),
    ];
    for (final entry in cases) {
      final bad = MeshSnapshot(
        MeshIndex(
          actorId: actor,
          sequence: good.index.sequence,
          modules: good.index.modules,
          entries: {row.key: entry},
        ),
        good.objects,
      );
      expect((await adapters.apply(bad, isCurrent: () => true)).received, 0);
    }
    final hashBad = MeshSnapshot(good.index, {
      for (final entry in good.objects.entries)
        entry.key: Uint8List.fromList([...entry.value, 0]),
    });
    expect((await adapters.apply(hashBad, isCurrent: () => true)).received, 0);
    expect(state.writes, 0);
  });

  test('incognito and absent group cannot export isolated data', () async {
    state.incognito = true;
    expect(
      (await adapters.capture({
        MeshModule.search,
        MeshModule.settings,
      }, isCurrent: () => true)).index.entries,
      isEmpty,
    );
    state.incognito = false;
    final ungrouped = MeshPortableAdapters(state: state, actorId: actor);
    final snapshot = await ungrouped.capture({
      MeshModule.loginState,
      MeshModule.devices,
      MeshModule.webHome,
    }, isCurrent: () => true);
    expect(snapshot.index.modules, isEmpty);
    expect(snapshot.objects, isEmpty);
  });
}
