import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';
import 'package:webhtv_pc/services/lan_mesh_portable_codec.dart';
import 'package:webhtv_pc/services/lan_mesh_replica.dart';
import 'package:webhtv_pc/services/lan_mesh_replica_store.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  late Directory temp;
  late AppState state;
  late LanMeshReplicaStore store;
  late LanMeshReplica replica;
  late _SecureBackend secure;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mesh-replica-test-');
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/logs',
        },
      ),
      warmAutoRoutes: false,
    );
    secure = _SecureBackend();
    store = LanMeshReplicaStore(
      dataDir: temp.path,
      groupSecret: List<int>.generate(32, (index) => index),
      secureBackend: secure,
    );
    replica = LanMeshReplica(
      state: state,
      actorId: '11111111-1111-4111-8111-111111111111',
      store: store,
    );
  });
  tearDown(() {
    state.dispose();
    store.dispose();
    temp.deleteSync(recursive: true);
  });

  test(
    'extended capture works without an active VOD source and survives restart',
    () async {
      final first = await replica.capture({
        MeshModule.config,
        MeshModule.settings,
      }, isCurrent: () => true);
      expect(first.index.modules, {MeshModule.config, MeshModule.settings});
      expect(
        first.index.entries.values.every(
          (entry) => entry.module == MeshModule.settings,
        ),
        isTrue,
      );
      expect((await store.loadJournal())?.completedModules, {
        MeshModule.config,
        MeshModule.settings,
      });

      final restartedStore = LanMeshReplicaStore(
        dataDir: temp.path,
        groupSecret: List<int>.generate(32, (index) => index),
        secureBackend: secure,
      );
      final restarted = LanMeshReplica(
        state: state,
        actorId: '11111111-1111-4111-8111-111111111111',
        store: restartedStore,
      );
      expect(
        (await restarted.capture({
          MeshModule.config,
        }, isCurrent: () => true)).index.modules,
        {MeshModule.config},
      );
      expect((await restartedStore.loadJournal())?.groupId, store.groupId);
      restartedStore.dispose();
    },
  );

  test('cancelled capture does not advance durable journal state', () async {
    await expectLater(
      replica.capture({MeshModule.config}, isCurrent: () => false),
      throwsA(isA<MeshException>()),
    );
    expect(await store.loadJournal(), isNull);
  });

  test('without a group only isolated modules are disabled', () async {
    final noGroupStore = LanMeshReplicaStore(dataDir: '${temp.path}/ungrouped');
    final noGroup = LanMeshReplica(
      state: state,
      actorId: '11111111-1111-4111-8111-111111111111',
      store: noGroupStore,
    );
    final settings = await noGroup.capture({
      MeshModule.settings,
    }, isCurrent: () => true);
    expect(settings.index.modules, {MeshModule.settings});
    expect((await noGroupStore.loadJournal())!.objects, isEmpty);
    await expectLater(
      noGroup.capture({MeshModule.tracks}, isCurrent: () => true),
      throwsA(isA<MeshException>()),
    );
    noGroupStore.dispose();
  });

  test(
    'all concurrent variants and bytes survive restart without a VOD source',
    () async {
      final before = await replica.capture({
        MeshModule.webHome,
      }, isCurrent: () => true);
      final row = <String, Object?>{
        'name': 'web_home_extension',
        'type': 'boolean',
        'value': false,
      };
      final key = meshPortableKey('pref', row);
      final firstBytes = Uint8List.fromList(
        utf8.encode(jsonEncode({'kind': 'pref', 'row': row})),
      );
      final secondBytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'kind': 'pref',
            'row': {...row, 'value': true},
          }),
        ),
      );
      final left = _version(
        '33333333-3333-4333-8333-333333333333',
        _peer,
        firstBytes,
      );
      final right = _version(
        '44444444-4444-4444-8444-444444444444',
        _other,
        secondBytes,
      );
      final remote = MeshSnapshot(
        MeshIndex(
          actorId: _peer,
          sequence: 1,
          modules: {MeshModule.webHome},
          entries: {
            key: MeshEntry.withVersions(MeshModule.webHome, [left, right]),
          },
        ),
        {left.id: firstBytes, right.id: secondBytes},
      );
      await replica.merge(before, remote, isCurrent: () => true);

      final restartedStore = LanMeshReplicaStore(
        dataDir: temp.path,
        groupSecret: List<int>.generate(32, (index) => index),
        secureBackend: secure,
      );
      final restarted = LanMeshReplica(
        state: state,
        actorId: _local,
        store: restartedStore,
      );
      final after = await restarted.capture({
        MeshModule.webHome,
      }, isCurrent: () => true);
      expect(after.index.entries[key]!.versions.map((version) => version.id), [
        left.id,
        right.id,
      ]);
      expect(after.objects[left.id], firstBytes);
      expect(after.objects[right.id], secondBytes);
      restartedStore.dispose();
    },
  );

  test(
    'losing invalid variants are rejected before journal mutation',
    () async {
      final before = await replica.capture({
        MeshModule.webHome,
      }, isCurrent: () => true);
      final journalBefore = jsonEncode((await store.loadJournal())!.toJson());
      final row = <String, Object?>{
        'name': 'web_home_extension',
        'type': 'boolean',
        'value': false,
      };
      final key = meshPortableKey('pref', row);
      final bytes = Uint8List.fromList(
        utf8.encode(jsonEncode({'kind': 'pref', 'row': row})),
      );
      final invalidBytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'kind': 'pref',
            'row': {...row, 'value': 'https://private/token'},
          }),
        ),
      );
      final good = _version(
        '33333333-3333-4333-8333-333333333333',
        _peer,
        bytes,
      );
      final bad = _version(
        '44444444-4444-4444-8444-444444444444',
        _other,
        invalidBytes,
      );
      final remote = MeshSnapshot(
        MeshIndex(
          actorId: _peer,
          sequence: 1,
          modules: {MeshModule.webHome},
          entries: {
            key: MeshEntry.withVersions(MeshModule.webHome, [good, bad]),
          },
        ),
        {good.id: bytes, bad.id: invalidBytes},
      );
      await expectLater(
        replica.merge(before, remote, isCurrent: () => true),
        throwsA(isA<MeshException>()),
      );
      expect(jsonEncode((await store.loadJournal())!.toJson()), journalBefore);
    },
  );

  test(
    'noncanonical projection is rejected without rewriting a remote version',
    () async {
      final before = await replica.capture({
        MeshModule.config,
      }, isCurrent: () => true);
      final journalBefore = jsonEncode((await store.loadJournal())!.toJson());
      final row = <String, Object?>{
        'type': 0,
        'time': 1,
        'url': 'https://public.example/config.json',
        'json': 'private-inline-config',
        'name': 'Public',
        'logo': null,
        'home': null,
        'parse': null,
        'syncIdentity': null,
        'syncAddressAliasesJson': '[]',
      };
      final key = meshPortableKey('Config', row);
      final bytes = Uint8List.fromList(
        utf8.encode(jsonEncode({'kind': 'Config', 'row': row})),
      );
      expect(meshPortableProject(key, MeshModule.config, bytes), isNotNull);
      final version = _version(
        '33333333-3333-4333-8333-333333333333',
        _peer,
        bytes,
      );
      final remote = MeshSnapshot(
        MeshIndex(
          actorId: _peer,
          sequence: 1,
          modules: {MeshModule.config},
          entries: {key: MeshEntry(MeshModule.config, version)},
        ),
        {version.id: bytes},
      );
      await expectLater(
        replica.merge(before, remote, isCurrent: () => true),
        throwsA(isA<MeshException>()),
      );
      expect(jsonEncode((await store.loadJournal())!.toJson()), journalBefore);
    },
  );

  test(
    'login metadata survives only in the scoped secure backend and clears',
    () async {
      final before = await replica.capture({
        MeshModule.loginState,
      }, isCurrent: () => true);
      final row = <String, Object?>{
        'name': 'login_state_snapshot',
        'type': 'string',
        'value': jsonEncode({
          'entries': [
            {'path': 'app/files/player/state.json', 'size': 5, 'modified': 1},
          ],
        }),
      };
      final key = meshPortableKey('pref', row);
      final bytes = Uint8List.fromList(
        utf8.encode(jsonEncode({'kind': 'pref', 'row': row})),
      );
      final version = _version(
        '33333333-3333-4333-8333-333333333333',
        _peer,
        bytes,
      );
      await replica.merge(
        before,
        MeshSnapshot(
          MeshIndex(
            actorId: _peer,
            sequence: 1,
            modules: {MeshModule.loginState},
            entries: {key: MeshEntry(MeshModule.loginState, version)},
          ),
          {version.id: bytes},
        ),
        isCurrent: () => true,
      );
      final journal = (await store.loadJournal())!;
      expect(journal.objects, isEmpty);
      expect(
        jsonEncode(journal.toJson()),
        isNot(contains('app/files/player/state.json')),
      );
      expect(
        secure.values.keys.any(
          (key) => key.startsWith('lan_mesh.replica.login.'),
        ),
        isTrue,
      );
      expect(await store.loadSensitiveObjects(journal), {version.id: bytes});
      expect(store.objectDirectory.listSync(), isEmpty);

      final restartedStore = LanMeshReplicaStore(
        dataDir: temp.path,
        groupSecret: List<int>.generate(32, (index) => index),
        secureBackend: secure,
      );
      final restarted = LanMeshReplica(
        state: state,
        actorId: _local,
        store: restartedStore,
      );
      final after = await restarted.capture({
        MeshModule.loginState,
      }, isCurrent: () => true);
      expect(after.index.entries[key]!.version.id, version.id);
      expect(after.objects[version.id], bytes);
      final differentProfile = LanMeshReplicaStore(
        dataDir: temp.path,
        profileScope: '${temp.path}/other-profile',
        groupSecret: List<int>.generate(32, (index) => index),
        secureBackend: secure,
      );
      expect(await differentProfile.loadSensitiveObjects(journal), isEmpty);
      differentProfile.dispose();
      await restartedStore.clearJournal();
      expect(await restartedStore.loadJournal(), isNull);
      expect(await restartedStore.loadSensitiveObjects(journal), isEmpty);
      restartedStore.dispose();
    },
  );

  test(
    'unreferenced objects fail snapshot validation before journal mutation',
    () async {
      final before = await replica.capture({
        MeshModule.settings,
      }, isCurrent: () => true);
      final journalBefore = jsonEncode((await store.loadJournal())!.toJson());
      final row = <String, Object?>{
        'name': 'theme_mode',
        'type': 'int',
        'value': 0,
      };
      final key = meshPortableKey('pref', row);
      final bytes = Uint8List.fromList(
        utf8.encode(jsonEncode({'kind': 'pref', 'row': row})),
      );
      final version = _version(
        '33333333-3333-4333-8333-333333333333',
        _peer,
        bytes,
      );
      final remote = MeshSnapshot(
        MeshIndex(
          actorId: _peer,
          sequence: 1,
          modules: {MeshModule.settings},
          entries: {key: MeshEntry(MeshModule.settings, version)},
        ),
        {
          version.id: bytes,
          '55555555-5555-4555-8555-555555555555': Uint8List.fromList([1]),
        },
      );
      await expectLater(
        replica.merge(before, remote, isCurrent: () => true),
        throwsA(isA<MeshException>()),
      );
      expect(jsonEncode((await store.loadJournal())!.toJson()), journalBefore);
    },
  );
}

const _local = '11111111-1111-4111-8111-111111111111';
const _peer = '22222222-2222-4222-8222-222222222222';
const _other = '55555555-5555-4555-8555-555555555555';

MeshVersion _version(String id, String actor, Uint8List bytes) => MeshVersion(
  id: id,
  clock: {actor: 1},
  modifiedAt: 1,
  size: bytes.length,
  hash: Uint8List.fromList(sha256.convert(bytes).bytes),
);

final class _SecureBackend implements MeshCredentialBackend {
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
