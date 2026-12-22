import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_codec.dart';
import 'package:webhtv_pc/services/lan_mesh_replica_store.dart';

void main() {
  late Directory temp;
  late LanMeshReplicaStore store;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('mesh-replica-test-');
    store = LanMeshReplicaStore(dataDir: temp.path);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test(
    'peer list and journal survive reconstruction and stay bounded',
    () async {
      const actor = '11111111-1111-4111-8111-111111111111';
      final peers = [
        MeshStoredPeer(
          actorId: actor,
          host: '192.168.1.2',
          port: 9978,
          groupId: '0011223344556677',
          trusted: true,
          lastSeen: 1,
        ),
      ];
      await store.savePeers(peers);
      final firstVersion = MeshVersion(
        id: '33333333-3333-4333-8333-333333333333',
        clock: const {actor: 7},
        modifiedAt: 9,
        size: 1,
        hash: Uint8List.fromList(sha256.convert([1]).bytes),
      );
      final scope = meshFrontierScopeKey(
        MeshModule.config,
        'source-1',
        'db/config/item',
      );
      await store.saveJournal(
        MeshReplicaJournal(
          actorId: actor,
          sequence: 7,
          clocks: const {actor: 7},
          completedModules: const {MeshModule.history, MeshModule.config},
          frontiers: {
            scope: [meshVersionJournalJson(firstVersion)],
          },
        ),
      );
      store = LanMeshReplicaStore(dataDir: temp.path);
      expect((await store.loadPeers()).single.host, '192.168.1.2');
      final journal = await store.loadJournal();
      expect(journal?.sequence, 7);
      expect(journal?.completedModules, {
        MeshModule.history,
        MeshModule.config,
      });
      expect(journal?.frontiers[scope], [meshVersionJournalJson(firstVersion)]);
      expect(
        File('${temp.path}/lan_mesh/lan-mesh-peers.json').existsSync(),
        isTrue,
      );
      expect(
        File('${temp.path}/lan_mesh/lan-mesh-replica.json').existsSync(),
        isTrue,
      );
    },
  );

  test(
    'unknown journal modules fail closed instead of resetting causal state',
    () async {
      const actor = '11111111-1111-4111-8111-111111111111';
      await store.saveJournal(
        MeshReplicaJournal(
          actorId: actor,
          sequence: 7,
          clocks: const {actor: 7},
          completedModules: const {MeshModule.history},
        ),
      );
      final journalFile = File('${temp.path}/lan_mesh/lan-mesh-replica.json');
      final stored = await journalFile.readAsBytes();
      final raw =
          jsonDecode(utf8.decode(stored.sublist(1))) as Map<String, Object?>;
      raw['completedModules'] = ['history', 'futureModule'];
      await journalFile.writeAsBytes([
        0,
        ...utf8.encode(jsonEncode(raw)),
      ], flush: true);

      await expectLater(store.loadJournal(), throwsA(isA<MeshException>()));
    },
  );

  test('source proofs and record bindings survive journal reconstruction', () async {
    const actor = '11111111-1111-4111-8111-111111111111';
    const source = '22222222-2222-4222-8222-222222222222';
    const itemKey =
        'db/keep/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const profile =
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const scope = '["keep","$profile","$itemKey"]';
    final version = MeshVersion(
      id: '33333333-3333-4333-8333-333333333333',
      clock: const {actor: 1},
      modifiedAt: 2,
      size: 0,
      hash: null,
    );
    final journal = MeshReplicaJournal(
      actorId: actor,
      sequence: 1,
      clocks: const {actor: 1},
      completedModules: const {MeshModule.keep},
      frontiers: {
        scope: [meshVersionJournalJson(version)],
      },
      sourceBindings: {
        profile: [source],
      },
      recordBindings: {scope: '["keep","site","vod"]'},
    );
    await store.saveJournal(journal);
    final loaded = await store.loadJournal();
    expect(loaded!.sourceBindings, {
      profile: [source],
    });
    expect(loaded.recordBindings, {scope: '["keep","site","vod"]'});
    final malformed = MeshReplicaJournal.fromJson({
      ...journal.toJson(),
      'sourceBindings': {
        profile: [source, source],
      },
    });
    expect(malformed, isNull);
  });

  test(
    'encrypted journal rejects another group key and plaintext downgrade',
    () async {
      const actor = '11111111-1111-4111-8111-111111111111';
      final secret = List<int>.generate(32, (index) => index);
      store = LanMeshReplicaStore(dataDir: temp.path, groupSecret: secret);
      final journal = MeshReplicaJournal(
        actorId: actor,
        groupId: store.groupId,
        sequence: 1,
        clocks: const {actor: 1},
        completedModules: const {MeshModule.config},
      );
      await store.saveJournal(journal);
      final journalFile = File('${temp.path}/lan_mesh/lan-mesh-replica.json');
      expect((await journalFile.readAsBytes()).first, 1);
      final wrongGroup = LanMeshReplicaStore(
        dataDir: temp.path,
        groupSecret: List<int>.filled(32, 9),
      );
      await expectLater(
        wrongGroup.loadJournal(),
        throwsA(isA<MeshException>()),
      );

      await journalFile.writeAsBytes([
        0,
        ...utf8.encode(jsonEncode(journal.toJson())),
      ], flush: true);
      await expectLater(store.loadJournal(), throwsA(isA<MeshException>()));
    },
  );

  test(
    'object cache verifies hash and grants ranges only by indexed object',
    () async {
      final bytes = Uint8List.fromList(
        List.generate(4096, (index) => index & 255),
      );
      final hash = Uint8List.fromList(sha256.convert(bytes).bytes);
      const key = 'db/config/large';
      const actor = '11111111-1111-4111-8111-111111111111';
      const versionId = '33333333-3333-4333-8333-333333333333';
      final version = MeshVersion(
        id: versionId,
        clock: const {actor: 1},
        modifiedAt: 1,
        size: bytes.length,
        hash: hash,
        file: true,
      );
      final objectId = meshPortableObjectId(
        key,
        MeshModule.config,
        versionId,
        hash,
      );
      final index = MeshIndex(
        actorId: actor,
        sequence: 1,
        modules: const {MeshModule.config},
        entries: {
          key: MeshEntry.withVersions(MeshModule.config, [version]),
        },
      );
      await store.putBytes(bytes, expectedHash: hash, maxSize: 1 << 20);
      expect(
        await store.readObjectRange(
          index: index,
          objectId: objectId,
          offset: 100,
          length: 50,
        ),
        bytes.sublist(100, 150),
      );
      await expectLater(
        store.readObjectRange(
          index: index,
          objectId: actor,
          offset: 0,
          length: 20,
        ),
        throwsA(isA<MeshException>()),
      );
      await expectLater(
        store.readObjectRange(
          index: index,
          objectId: objectId,
          offset: bytes.length - 10,
          length: 20,
        ),
        throwsA(isA<MeshException>()),
      );
      await expectLater(
        store.putBytes(
          Uint8List.fromList(utf8.encode('bad')),
          expectedHash: hash,
          maxSize: 100,
        ),
        throwsA(isA<MeshException>()),
      );
    },
  );

  test('oversize files fail admission rather than succeeding and then being collected', () async {
    store = LanMeshReplicaStore(dataDir: temp.path, cacheCap: 8);
    final bytes = Uint8List.fromList(List.filled(9, 1));
    await expectLater(
      store.putBytes(
        bytes,
        expectedHash: sha256.convert(bytes).bytes,
        maxSize: 32,
      ),
      throwsA(isA<MeshException>()),
    );
    expect(store.objectDirectory.listSync(), isEmpty);
  });

  test(
    'pinned file grant survives GC and blocks admission until released',
    () async {
      store = LanMeshReplicaStore(dataDir: temp.path, cacheCap: 4);
      const actor = '11111111-1111-4111-8111-111111111111';
      const versionId = '33333333-3333-4333-8333-333333333333';
      const key = 'db/config/a';
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final hash = Uint8List.fromList(sha256.convert(bytes).bytes);
      final version = MeshVersion(
        id: versionId,
        clock: const {actor: 1},
        modifiedAt: 1,
        size: bytes.length,
        hash: hash,
        file: true,
      );
      final index = MeshIndex(
        actorId: actor,
        sequence: 1,
        modules: const {MeshModule.config},
        entries: {key: MeshEntry(MeshModule.config, version)},
      );
      final objectId = meshPortableObjectId(
        key,
        MeshModule.config,
        versionId,
        hash,
      );
      await store.putBytes(bytes, expectedHash: hash, maxSize: 4);
      final pin = store.pinObject(index: index, objectId: objectId);
      final next = Uint8List.fromList([5, 6, 7, 8]);
      await expectLater(
        store.putBytes(
          next,
          expectedHash: sha256.convert(next).bytes,
          maxSize: 4,
        ),
        throwsA(isA<MeshException>()),
      );
      expect(
        await store.readObjectRange(
          index: index,
          objectId: objectId,
          offset: 0,
          length: 4,
        ),
        bytes,
      );
      pin.release();
      pin.release();
      await store.putBytes(
        next,
        expectedHash: sha256.convert(next).bytes,
        maxSize: 4,
      );
      await expectLater(
        store.readObjectRange(
          index: index,
          objectId: objectId,
          offset: 0,
          length: 4,
        ),
        throwsA(isA<MeshException>()),
      );
    },
  );
}
