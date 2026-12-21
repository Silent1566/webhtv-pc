import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/lan_mesh_store.dart';
import 'package:webhtv_pc/services/storage.dart';

import 'lan_mesh_records_fixtures.dart';

void main() {
  late AppDatabase db;
  late MeshStore store;
  final sourceKey = LocalSourceKey.of(meshTestUrl);
  final sourceDigest = webDavSourceDigest(sourceKey);

  void history({
    String site = 'site',
    String vod = 'show',
    String? source,
    String episode = 'https://play.example/e1',
    String remarks = 'E1',
    int time = 100,
    int position = 10,
  }) => db.upsertHistory(
    sourceKey: source ?? sourceKey,
    adoptLegacySourceRows: false,
    siteKey: site,
    vodId: vod,
    vodName: 'Local Show',
    vodPic: 'https://private/photo?token=value',
    flag: 'line',
    episodeName: remarks,
    episodeId: episode,
    positionMs: position,
    durationMs: 1000,
    updatedAt: time,
  );

  void favorite({
    String kind = 'vod',
    String site = 'site',
    String vod = 'show',
    String? digest,
    int time = 100,
  }) => db.upsertFavorite(
    kind: kind,
    siteKey: site,
    targetId: vod,
    title: 'Local Show',
    subtitle: 'https://private/subtitle?token=value',
    vodPic: 'file:///home/user/photo.jpg',
    sourceDigest: digest ?? sourceDigest,
    updatedAt: time,
  );

  setUp(() {
    db = AppDatabase.inMemory();
    db.saveConfig(
      name: 'Current',
      origin: meshTestUrl,
      json: {},
      sourceKey: sourceKey,
    );
    store = MeshStore(
      database: db,
      actorId: meshTestActor,
      sourceKey: sourceKey,
      sourceUrl: meshTestUrl,
      siteKeys: {'site'},
    );
  });
  tearDown(() => db.dispose());

  test(
    'capture exports only current source, allowed sites and proven VOD keeps',
    () {
      history();
      history(source: '');
      history(source: LocalSourceKey.of('https://other.example/config.json'));
      history(site: 'other');
      favorite();
      favorite(kind: 'site', vod: 'site');
      favorite(kind: 'group', vod: 'group');
      favorite(vod: 'legacy', digest: '');
      favorite(vod: 'foreign', digest: 'a' * 64);
      favorite(site: 'other');
      final snap = store.capture({MeshModule.history, MeshModule.keep});
      expect(snap.index.entries, hasLength(2));
      expect(snap.index.entries.values.map((e) => e.module).toSet(), {
        MeshModule.history,
        MeshModule.keep,
      });
      final payload = snap.objects.values.map(utf8.decode).join();
      for (final text in [
        'play.example',
        'photo',
        'token',
        'file:',
        'subtitle',
        'local|',
      ]) {
        expect(payload, isNot(contains(text)));
      }
      final again = store.capture({MeshModule.history, MeshModule.keep});
      for (final entry in snap.index.entries.entries) {
        final original = entry.value.version;
        final repeated = again.index.entries[entry.key]!.version;
        expect(repeated.id, original.id);
        expect(repeated.clock, original.clock);
        expect(original.clock[meshTestActor], greaterThan(0));
        expect(
          original.id,
          meshOperationId(
            meshTestActor,
            entry.key,
            original.hash!,
            original.modifiedAt,
          ),
        );
      }
    },
  );

  test(
    'restored source frontier preserves unchanged local history identity',
    () {
      history();
      final original = store.capture({MeshModule.history});
      final restored =
          MeshStore(
            database: db,
            actorId: meshTestActor,
            sourceKey: sourceKey,
            sourceUrl: meshTestUrl,
            siteKeys: {'site'},
          )..restoreCausalState(
            sequence: original.index.sequence,
            entries: original.index.entries,
            historyDeletes: original.index.historyDeletes,
          );
      final repeated = restored.capture({MeshModule.history});
      expect(repeated.index.entries, hasLength(1));
      expect(
        repeated.index.entries.values.single.version.id,
        original.index.entries.values.single.version.id,
      );
      expect(
        repeated.index.entries.values.single.version.clock,
        original.index.entries.values.single.version.clock,
      );
    },
  );

  test('proven source binding survives restart and exports only exact clear intent', () {
    history();
    store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot(
        [androidMeshHistory()],
        modules: {MeshModule.history},
      ),
      isCurrent: () => true,
    );
    expect(store.durableSourceIds, {meshTestSourceId});
    db.clearHistory(sourceKey: sourceKey);
    final restored =
        MeshStore(
          database: db,
          actorId: meshTestActor,
          sourceKey: sourceKey,
          sourceUrl: meshTestUrl,
          siteKeys: {'site'},
        )..restoreCausalState(
          sequence: 10,
          entries: store.durableEntries,
          historyDeletes: store.durableHistoryDeletes,
          sourceIds: store.durableSourceIds,
          recordBindings: store.durableRecordBindings,
        );
    final cleared = restored.capture({MeshModule.history});
    expect(cleared.index.historyDeletes, hasLength(1));
    final event = cleared.index.historyDeletes.values.single;
    expect(event.sourceId, meshTestSourceId);
    expect(event.scope, 'all');
    expect(event.historyKey, isEmpty);
    expect(event.deletedAt, db.portableHistoryClearTimes()[sourceKey]);
    expect(
      jsonEncode(cleared.index.historyDeletes.keys.toList()),
      isNot(contains(sourceKey)),
    );
  });

  test('removed keep emits durable tombstone after restart', () {
    favorite();
    final before = store.capture({MeshModule.keep});
    final key = before.index.entries.keys.single;
    db.removeFavorite(kind: 'vod', siteKey: 'site', targetId: 'show');
    final removed = store.capture({MeshModule.keep});
    expect(removed.index.entries[key]!.version.deleted, isTrue);

    final restored =
        MeshStore(
          database: db,
          actorId: meshTestActor,
          sourceKey: sourceKey,
          sourceUrl: meshTestUrl,
          siteKeys: {'site'},
        )..restoreCausalState(
          sequence: removed.index.sequence,
          entries: store.durableEntries,
          historyDeletes: const {},
          recordBindings: store.durableRecordBindings,
          localTombstones: store.durableLocalTombstones,
        );
    final afterRestart = restored.capture({MeshModule.keep});
    expect(afterRestart.index.entries[key]!.version.deleted, isTrue);
  });

  test(
    'per-episode deletion and unmapped source clears never widen to all',
    () {
      history();
      final original = store.capture({MeshModule.history});
      db.deleteHistory(db.allHistory().single.id);
      expect(store.capture({MeshModule.history}).index.historyDeletes, isEmpty);
      history(time: 300);
      db.clearHistory(sourceKey: sourceKey);
      final unbound =
          MeshStore(
            database: db,
            actorId: meshTestActor,
            sourceKey: sourceKey,
            sourceUrl: meshTestUrl,
            siteKeys: {'site'},
          )..restoreCausalState(
            sequence: original.index.sequence,
            entries: original.index.entries,
            historyDeletes: const {},
          );
      expect(
        unbound.capture({MeshModule.history}).index.historyDeletes,
        isEmpty,
      );
    },
  );

  test('strict Android record entries reject every extra variant', () {
    final remote = androidMeshSnapshot(
      [androidMeshHistory()],
      modules: {MeshModule.history},
    );
    final row = remote.index.entries.entries.single;
    final version = row.value.version;
    final malformed = MeshSnapshot(
      MeshIndex(
        actorId: meshTestPeer,
        sequence: 1,
        modules: {MeshModule.history},
        entries: {
          row.key: MeshEntry.withVersions(MeshModule.history, [
            version,
            version,
          ]),
        },
      ),
      remote.objects,
    );
    expect(
      () => store.merge(
        store.capture({MeshModule.history}),
        malformed,
        isCurrent: () => true,
      ),
      throwsA(isA<MeshException>()),
    );
    expect(db.allHistory(), isEmpty);
  });

  test('Android whole-history identity offers latest episode without deleting others', () {
    history(episode: 'episode-1', time: 100);
    history(episode: 'episode-2', remarks: 'E2', time: 200);
    final snap = store.capture({MeshModule.history});
    expect(snap.index.entries, hasLength(1));
    expect(
      snap.index.entries.keys.single,
      'db/history/f34a3d1f9bc9e039bad9d85a9b936b444d74549f8f34b6c3d7d9acd925eb87f2',
    );
    final row =
        (jsonDecode(utf8.decode(snap.objects.values.single)) as Map)['row']
            as Map;
    expect(row['vodRemarks'], 'E2');
    expect(db.allHistory(sourceKey: sourceKey), hasLength(2));
  });

  test('import uses milliseconds, raw/hash dedup and never offers newly received data', () {
    history();
    history(
      episode: webDavEpisodeIdDigest('https://play.example/e1'),
      time: 80,
    );
    final before = store.capture({MeshModule.history});
    final remote = androidMeshSnapshot([
      androidMeshHistory(
        episode: 'https://play.example/e1',
        position: 345,
        duration: 6789,
      ),
      androidMeshHistory(vod: 'new', position: 987, duration: 12345),
    ]);
    final result = store.merge(before, remote, isCurrent: () => true);
    expect(result.received, 2);
    final rows = db.allHistory(sourceKey: sourceKey);
    expect(rows, hasLength(2));
    final matched = rows.singleWhere((r) => r.vodId == 'show');
    expect(matched.episodeId, 'https://play.example/e1');
    expect(matched.positionMs, 345);
    expect(matched.durationMs, 6789);
    expect(matched.updatedAt, 200);
    expect(result.outgoing.index.entries, isEmpty);
    final repeated = store.merge(
      store.capture({MeshModule.history}),
      remote,
      isCurrent: () => true,
    );
    expect(repeated.received, 0);
    expect(db.allHistory(sourceKey: sourceKey), hasLength(2));
  });

  test(
    'outgoing retains the original local version and clock, not remote author',
    () {
      history(time: 300);
      final before = store.capture({MeshModule.history});
      final result = store.merge(
        before,
        androidMeshSnapshot([androidMeshHistory(time: 200)]),
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(result.skipped, greaterThanOrEqualTo(1));
      final offered = result.outgoing.index.entries.values.single.version;
      final original = before.index.entries.values.single.version;
      expect(offered.id, original.id);
      expect(offered.clock, original.clock);
      expect(result.outgoing.objects[offered.id], before.objects[original.id]);
      expect(offered.clock.keys, [meshTestActor]);
      expect(db.allHistory().single.updatedAt, 300);
    },
  );

  test(
    'intersection is independent for history and keep, unselected stays local',
    () {
      history();
      favorite();
      final remote = androidMeshSnapshot(
        [androidMeshHistory(), androidMeshKeep()],
        modules: {MeshModule.keep},
      );
      final result = store.merge(
        store.capture({MeshModule.history, MeshModule.keep}),
        remote,
        isCurrent: () => true,
      );
      expect(result.received, 1);
      expect(result.outgoing.index.modules, {MeshModule.keep});
      expect(
        result.outgoing.index.entries.values.every(
          (e) => e.module == MeshModule.keep,
        ),
        isTrue,
      );
      expect(db.allHistory().single.updatedAt, 100);
      expect(db.listFavorites().single.updatedAt, 200);
    },
  );

  test('new VOD favorite receives source proof, legacy or foreign collision is protected', () {
    favorite(vod: 'legacy', digest: '');
    favorite(vod: 'foreign', digest: 'a' * 64);
    final remote = androidMeshSnapshot([
      androidMeshKeep(vod: 'new'),
      androidMeshKeep(vod: 'legacy'),
      androidMeshKeep(vod: 'foreign'),
      androidMeshKeep(vod: 'live', type: 1),
    ]);
    final result = store.merge(
      store.capture({MeshModule.keep}),
      remote,
      isCurrent: () => true,
    );
    expect(result.received, 1);
    expect(result.skipped, greaterThanOrEqualTo(3));
    final added = db.listFavorites().singleWhere((r) => r.targetId == 'new');
    expect(added.kind, 'vod');
    expect(added.sourceDigest, sourceDigest);
    expect(added.updatedAt, 200);
    expect(
      db.listFavorites().singleWhere((r) => r.targetId == 'legacy').updatedAt,
      100,
    );
    expect(
      db
          .listFavorites()
          .singleWhere((r) => r.targetId == 'foreign')
          .sourceDigest,
      'a' * 64,
    );
    expect(result.outgoing.index.entries, isEmpty);
  });

  test('exact source addresses and public aliases map, unrelated source never guessed', () {
    final result = store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot([
        androidMeshHistory(
          vod: 'alias',
          source: androidMeshSource(
            url: 'https://old.example/config.json',
            aliases: [meshTestUrl],
          ),
        ),
        androidMeshHistory(
          vod: 'foreign',
          source: androidMeshSource(url: 'https://media.example/config.json/'),
        ),
        androidMeshHistory(
          vod: 'private',
          source: androidMeshSource(url: '$meshTestUrl?token=value'),
        ),
        androidMeshHistory(vod: 'site', site: 'other'),
      ]),
      isCurrent: () => true,
    );
    expect(result.received, 1);
    expect(result.skipped, 3);
    expect(db.allHistory().single.vodId, 'alias');
  });

  test(
    'two Android source identities claiming current address are ambiguous',
    () {
      final result = store.merge(
        store.capture({MeshModule.history}),
        androidMeshSnapshot([
          androidMeshHistory(vod: 'first'),
          androidMeshHistory(
            vod: 'second',
            source: androidMeshSource(identity: meshTestPeer),
          ),
        ]),
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(result.skipped, 2);
      expect(db.allHistory(), isEmpty);
    },
  );

  test('local raw-episode tombstone blocks remote digest alias without resurrection', () {
    history();
    db.deleteHistory(db.allHistory().single.id);
    final remote = androidMeshSnapshot([
      androidMeshHistory(
        episode: webDavEpisodeIdDigest('https://play.example/e1'),
      ),
    ]);
    final result = store.merge(
      store.capture({MeshModule.history}),
      remote,
      isCurrent: () => true,
    );
    expect(result.received, 0);
    expect(result.outgoing.index.entries, isEmpty);
    expect(db.allHistory(), isEmpty);
    expect(db.historyDeletionCount, 1);
  });

  test(
    'known remote tombstone suppresses old offer but never deletes local row',
    () {
      history();
      final before = store.capture({MeshModule.history});
      final result = store.merge(
        before,
        androidMeshTombstone(before.index.entries.keys.single),
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(result.outgoing.index.entries, isEmpty);
      expect(db.allHistory(), hasLength(1));
      expect(db.historyDeletionCount, 0);
      expect(store.capture({MeshModule.history}).index.entries, isEmpty);
      history(time: 300);
      expect(store.capture({MeshModule.history}).index.entries, hasLength(1));
    },
  );

  test('unknown hashed tombstone has no guessed source or fabricated local deletion', () {
    history();
    final remoteKey = androidMeshKey(androidMeshHistory());
    final result = store.merge(
      store.capture({MeshModule.history}),
      androidMeshTombstone(remoteKey),
      isCurrent: () => true,
    );
    expect(result.skipped, 1);
    expect(result.outgoing.index.entries, hasLength(1));
    expect(db.allHistory(), hasLength(1));
    expect(db.historyDeletionCount, 0);
  });

  test('remote history event excludes old records and offers, newer update survives', () {
    history();
    const event = MeshHistoryDeletion(
      id: '66666666-6666-4666-8666-666666666666',
      sourceId: meshTestSourceId,
      configType: 0,
      scope: 'item',
      historyKey: 'site@@@show',
      siteKey: '',
      vodId: '',
      deletedAt: 200,
    );
    final remote = androidMeshSnapshot(
      [androidMeshHistory()],
      deletes: {event.id: event},
    );
    final result = store.merge(
      store.capture({MeshModule.history}),
      remote,
      isCurrent: () => true,
    );
    expect(result.received, 0);
    expect(result.outgoing.index.entries, isEmpty);
    expect(db.allHistory().single.updatedAt, 100);
    expect(db.historyDeletionCount, 0);
    history(time: 300);
    final next = store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot([], deletes: {event.id: event}),
      isCurrent: () => true,
    );
    expect(next.outgoing.index.entries, hasLength(1));
    expect(next.outgoing.index.historyDeletes, isEmpty);
  });

  test(
    'unmapped event-only source IDs are skipped, not used as interface keys',
    () {
      history();
      const event = MeshHistoryDeletion(
        id: '66666666-6666-4666-8666-666666666666',
        sourceId: meshTestSourceId,
        configType: 0,
        scope: 'all',
        historyKey: '',
        siteKey: '',
        vodId: '',
        deletedAt: 200,
      );
      final result = store.merge(
        store.capture({MeshModule.history}),
        androidMeshSnapshot([], deletes: {event.id: event}),
        isCurrent: () => true,
      );
      expect(result.skipped, 1);
      expect(result.outgoing.index.entries, hasLength(1));
    },
  );

  test(
    'stale SQLite snapshot blocks every write, including duplicate cleanup',
    () {
      history();
      final before = store.capture({MeshModule.history});
      history(time: 1000, position: 900);
      expect(
        () => store.merge(
          before,
          androidMeshSnapshot([androidMeshHistory(time: 2000)]),
          isCurrent: () => true,
        ),
        throwsA(isA<MeshException>()),
      );
      expect(db.allHistory().single.positionMs, 900);
      expect(db.allHistory().single.updatedAt, 1000);
    },
  );

  test('current source switch or missing reliable URL cancels import', () {
    final before = store.capture({MeshModule.history});
    db.saveConfig(
      name: 'Other',
      origin: 'https://other.example/config.json',
      json: {},
      sourceKey: LocalSourceKey.of('https://other.example/config.json'),
    );
    expect(
      () => store.merge(
        before,
        androidMeshSnapshot([androidMeshHistory()]),
        isCurrent: () => true,
      ),
      throwsA(isA<MeshException>()),
    );
    expect(db.allHistory(), isEmpty);
    expect(
      () => MeshStore(
        database: db,
        actorId: meshTestActor,
        sourceKey: 'local|file:///home/user/config',
        sourceUrl: 'file:///home/user/config',
        siteKeys: {'site'},
      ).capture({MeshModule.history}),
      throwsA(isA<MeshException>()),
    );
  });

  test(
    'cancellation during transaction rolls back all received rows and state',
    () {
      final before = store.capture({MeshModule.history});
      final remote = androidMeshSnapshot([
        androidMeshHistory(vod: 'first'),
        androidMeshHistory(vod: 'second'),
      ]);
      expect(
        () => store.merge(
          before,
          remote,
          isCurrent: () => db.allHistory().isEmpty,
        ),
        throwsA(isA<MeshException>()),
      );
      expect(db.allHistory(), isEmpty);
      expect(
        store
            .merge(
              store.capture({MeshModule.history}),
              remote,
              isCurrent: () => true,
            )
            .received,
        2,
      );
    },
  );

  test(
    'bytes, hash, size, JSON key and clock are verified before persistence',
    () {
      final valid = androidMeshSnapshot([androidMeshHistory()]);
      final key = valid.index.entries.keys.single;
      final original = valid.index.entries.values.single.version;
      for (final clock in [
        <String, int>{},
        {meshTestPeer: 0},
        {'unsafe': 1},
      ]) {
        final bad = MeshSnapshot(
          MeshIndex(
            actorId: meshTestPeer,
            sequence: 1,
            modules: {MeshModule.history},
            entries: {
              key: MeshEntry(
                MeshModule.history,
                MeshVersion(
                  id: original.id,
                  clock: clock,
                  modifiedAt: original.modifiedAt,
                  size: original.size,
                  hash: original.hash,
                ),
              ),
            },
          ),
          valid.objects,
        );
        expect(
          store
              .merge(
                store.capture({MeshModule.history}),
                bad,
                isCurrent: () => true,
              )
              .received,
          0,
        );
      }
      final corrupt = MeshSnapshot(valid.index, {
        original.id: Uint8List.fromList([1, 2, 3]),
      });
      final result = store.merge(
        store.capture({MeshModule.history}),
        corrupt,
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(result.skipped, 1);
      expect(db.allHistory(), isEmpty);
    },
  );

  test('received private optional data is not blindly republished under local clock', () {
    final envelope = androidMeshHistory(episode: 'file:///home/user/video.mp4');
    (envelope['row'] as Map)['vodPic'] = 'https://private/photo?token=value';
    final result = store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot([envelope]),
      isCurrent: () => true,
    );
    expect(result.received, 1);
    expect(result.outgoing.objects, isEmpty);
    final saved = db.allHistory().single;
    expect(saved.vodPic, isNull);
    expect(saved.episodeId, matches(RegExp(r'^[0-9a-f]{64}$')));
    final next = store.capture({MeshModule.history});
    expect(next.index.entries, isEmpty);
  });

  test('local favorite removed during session is not refilled from old remote keep', () {
    favorite();
    store.capture({MeshModule.keep});
    db.removeFavorite(kind: 'vod', siteKey: 'site', targetId: 'show');
    final result = store.merge(
      store.capture({MeshModule.keep}),
      androidMeshSnapshot([androidMeshKeep(time: 100)]),
      isCurrent: () => true,
    );
    expect(result.received, 0);
    expect(db.listFavorites(), isEmpty);
    expect(result.outgoing.index.entries.values.single.version.deleted, isTrue);
  });

  test('causal deletion cannot suppress a newer explicit update and joins its clock', () {
    history();
    var before = store.capture({MeshModule.history});
    final key = before.index.entries.keys.single;
    store.merge(
      before,
      androidMeshTombstone(key, clock: {meshTestActor: 2, meshTestPeer: 1}),
      isCurrent: () => true,
    );
    expect(store.capture({MeshModule.history}).index.entries, isEmpty);
    history(time: 300);
    before = store.capture({MeshModule.history});
    final version = before.index.entries.values.single.version;
    expect(version.clock[meshTestActor], greaterThan(2));
    expect(version.clock[meshTestPeer], 1);
  });

  test(
    'causally stale remote value cannot overwrite a newer local operation',
    () {
      history();
      store.capture({MeshModule.history});
      history(time: 200);
      final before = store.capture({MeshModule.history});
      final result = store.merge(
        before,
        androidMeshSnapshot(
          [androidMeshHistory(time: 300)],
          clock: {meshTestActor: 1},
        ),
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(db.allHistory().single.updatedAt, 200);
      expect(result.outgoing.index.entries, hasLength(1));
    },
  );

  test(
    'remote version identity cannot be reused with changed payload or clock',
    () {
      final first = androidMeshSnapshot([androidMeshHistory()]);
      store.merge(
        store.capture({MeshModule.history}),
        first,
        isCurrent: () => true,
      );
      expect(
        () => store.merge(
          store.capture({MeshModule.history}),
          androidMeshSnapshot([androidMeshHistory(time: 300)]),
          isCurrent: () => true,
        ),
        throwsA(isA<MeshException>()),
      );
      expect(db.allHistory().single.updatedAt, 200);
    },
  );

  test(
    'safe received bytes retain peer version and clock on later capture',
    () {
      final envelope = androidMeshHistory(episode: 'a' * 64);
      final peer = androidMeshSnapshot([envelope]);
      store.merge(
        store.capture({MeshModule.history}),
        peer,
        isCurrent: () => true,
      );
      final offered = store.capture({MeshModule.history});
      expect(offered.index.actorId, meshTestActor);
      expect(offered.index.entries.keys.single, peer.index.entries.keys.single);
      final version = offered.index.entries.values.single.version;
      expect(version.id, peer.index.entries.values.single.version.id);
      expect(version.clock, {meshTestPeer: 1});
      expect(offered.objects[version.id], peer.objects[version.id]);
    },
  );

  test(
    'caller-mutated snapshot hash cannot mutate the internal local offer',
    () {
      history();
      final snapshot = store.capture({MeshModule.history});
      snapshot.index.entries.values.single.version.hash![0] ^= 255;
      final next = store.capture({MeshModule.history});
      final result = store.merge(
        next,
        androidMeshSnapshot([]),
        isCurrent: () => true,
      );
      expect(
        result.outgoing.index.entries.values.single.version.hash,
        isNot(snapshot.index.entries.values.single.version.hash),
      );
    },
  );

  test('callback mutation after initial recheck cannot overwrite freshly written local row', () {
    history();
    final before = store.capture({MeshModule.history});
    var calls = 0;
    expect(
      () => store.merge(
        before,
        androidMeshSnapshot([androidMeshHistory(time: 2000)]),
        isCurrent: () {
          if (++calls == 3) history(time: 3000, position: 999);
          return true;
        },
      ),
      throwsA(isA<MeshException>()),
    );
    expect(db.allHistory().single.updatedAt, 100);
  });

  test('bridge context uses real public source, never gateway or interface identity', () {
    final bridgeKey = BridgeSourceKey.of(
      deviceUuid: 'device',
      interfaceKey: meshTestSourceId,
    );
    db.saveConfig(
      name: 'Bridge',
      origin: 'http://127.0.0.1:9978',
      json: {},
      sourceKey: bridgeKey,
      bridgeInterfaceKey: meshTestSourceId,
      bridgeConfigUrl: meshTestUrl,
      bridgeDevice: '127.0.0.1:9978',
    );
    final bridge = MeshStore(
      database: db,
      actorId: meshTestActor,
      sourceKey: bridgeKey,
      sourceUrl: meshTestUrl,
      siteKeys: {'site'},
    );
    // Two configured sources sharing the same public address cannot be disambiguated.
    expect(
      () => bridge.capture({MeshModule.history}),
      throwsA(isA<MeshException>()),
    );
    db.deleteConfig(
      db.listConfigs().singleWhere((c) => c.sourceKey == sourceKey).id,
    );
    final result = bridge.merge(
      bridge.capture({MeshModule.history}),
      androidMeshSnapshot([androidMeshHistory()]),
      isCurrent: () => true,
    );
    expect(result.received, 1);
    expect(db.allHistory().single.sourceKey, bridgeKey);
    final offered = bridge.capture({MeshModule.history});
    expect(
      offered.objects.values.any((b) => utf8.decode(b).contains('127.0.0.1')),
      isFalse,
    );
    expect(
      () => MeshStore(
        database: db,
        actorId: meshTestActor,
        sourceKey: bridgeKey,
        sourceUrl: 'http://127.0.0.1:9978',
        siteKeys: {'site'},
      ).capture({MeshModule.history}),
      throwsA(isA<MeshException>()),
    );
  });

  test(
    'same source UUID with contradictory address alias sets is ambiguous',
    () {
      final result = store.merge(
        store.capture({MeshModule.history}),
        androidMeshSnapshot([
          androidMeshHistory(vod: 'first'),
          androidMeshHistory(
            vod: 'second',
            source: androidMeshSource(
              url: 'https://old.example/config.json',
              aliases: [meshTestUrl],
            ),
          ),
        ]),
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(result.skipped, 2);
      expect(db.allHistory(), isEmpty);
    },
  );

  test('size and derived JSON identity mismatch skip without writes', () {
    final peer = androidMeshSnapshot([androidMeshHistory()]);
    final entry = peer.index.entries.entries.single;
    final version = entry.value.version;
    for (final testCase in [
      (key: entry.key, size: version.size + 1),
      (key: 'db/history/${'a' * 64}', size: version.size),
    ]) {
      final bad = MeshSnapshot(
        MeshIndex(
          actorId: meshTestPeer,
          sequence: 1,
          modules: {MeshModule.history},
          entries: {
            testCase.key: MeshEntry(
              MeshModule.history,
              MeshVersion(
                id: version.id,
                clock: version.clock,
                modifiedAt: version.modifiedAt,
                size: testCase.size,
                hash: version.hash,
              ),
            ),
          },
        ),
        peer.objects,
      );
      final result = store.merge(
        store.capture({MeshModule.history}),
        bad,
        isCurrent: () => true,
      );
      expect(result.received, 0);
      expect(result.skipped, 1);
    }
    expect(db.allHistory(), isEmpty);
  });

  test(
    'recognized keep tombstone prevents refill without active local deletion',
    () {
      favorite();
      final before = store.capture({MeshModule.keep});
      store.merge(
        before,
        androidMeshTombstone(
          before.index.entries.keys.single,
          module: MeshModule.keep,
        ),
        isCurrent: () => true,
      );
      expect(db.listFavorites(), hasLength(1));
      expect(store.capture({MeshModule.keep}).index.entries, isEmpty);
    },
  );

  test('one episode tombstone does not suppress a different VOD episode', () {
    history(episode: 'episode-1', time: 100);
    db.deleteHistory(db.allHistory().single.id);
    final result = store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot([
        androidMeshHistory(episode: 'episode-2', time: 200),
      ]),
      isCurrent: () => true,
    );
    expect(result.received, 1);
    expect(db.allHistory(sourceKey: sourceKey).single.episodeName, 'E1');
    expect(db.historyDeletionCount, 1);
  });

  test('same-name episodes prefer exact raw/hash identity and preserve the other episode', () {
    const first = 'https://play.example/episode-1';
    const second = 'https://play.example/episode-2';
    history(episode: first, remarks: 'Same Name', time: 100);
    history(episode: second, remarks: 'Same Name', time: 110);
    history(
      episode: webDavEpisodeIdDigest(first),
      remarks: 'Same Name',
      time: 90,
    );
    final result = store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot([
        androidMeshHistory(
          episode: first,
          remarks: 'Same Name',
          time: 200,
          position: 777,
        ),
      ]),
      isCurrent: () => true,
    );
    expect(result.received, 1);
    final rows = db.allHistory(sourceKey: sourceKey);
    expect(rows, hasLength(2));
    expect(rows.singleWhere((row) => row.episodeId == first).positionMs, 777);
    expect(rows.singleWhere((row) => row.episodeId == second).positionMs, 10);
    expect(db.historyDeletionCount, 0);
  });

  test('same-name ambiguous fallback skips instead of overwriting or deleting different episodes', () {
    history(
      episode: 'https://play.example/episode-1',
      remarks: 'Same Name',
      time: 100,
    );
    history(
      episode: 'https://play.example/episode-2',
      remarks: 'Same Name',
      time: 110,
    );
    final result = store.merge(
      store.capture({MeshModule.history}),
      androidMeshSnapshot([
        androidMeshHistory(
          episode: 'https://other.example/episode',
          remarks: 'Same Name',
          time: 200,
          position: 777,
        ),
      ]),
      isCurrent: () => true,
    );
    expect(result.received, 0);
    final rows = db.allHistory(sourceKey: sourceKey);
    expect(rows, hasLength(2));
    expect(rows.every((row) => row.positionMs == 10), isTrue);
    expect(db.historyDeletionCount, 0);
  });

  test('name fallback preserves local raw identity without minting private remote offer', () {
    history(episode: 'https://play.example/local-e1');
    final remote = androidMeshSnapshot([
      androidMeshHistory(episode: 'file:///home/user/private.mp4'),
    ]);
    final result = store.merge(
      store.capture({MeshModule.history}),
      remote,
      isCurrent: () => true,
    );
    expect(result.received, 1);
    expect(db.allHistory().single.episodeId, 'https://play.example/local-e1');
    expect(store.capture({MeshModule.history}).index.entries, isEmpty);
  });

  test('causally older deletion with later wall clock never retires newer tombstone', () {
    history();
    store.capture({MeshModule.history});
    history(time: 150);
    final before = store.capture({MeshModule.history});
    final key = before.index.entries.keys.single;
    store.merge(
      before,
      androidMeshTombstone(key, clock: {meshTestActor: 3}),
      isCurrent: () => true,
    );
    final deleted = store.capture({MeshModule.history});
    expect(deleted.index.entries, isEmpty);
    final stale = MeshSnapshot(
      MeshIndex(
        actorId: meshTestPeer,
        sequence: 2,
        modules: {MeshModule.history},
        entries: {
          key: MeshEntry(
            MeshModule.history,
            MeshVersion(
              id: '77777777-7777-4777-8777-777777777777',
              clock: {meshTestActor: 1},
              modifiedAt: 400,
              size: 0,
              hash: null,
            ),
          ),
        },
      ),
      const {},
    );
    store.merge(deleted, stale, isCurrent: () => true);
    expect(store.capture({MeshModule.history}).index.entries, isEmpty);
  });

  test(
    'external mutation of a remote tombstone does not poison session clocks',
    () {
      history();
      final before = store.capture({MeshModule.history});
      final mutable = {meshTestActor: 2, meshTestPeer: 1};
      final remote = androidMeshTombstone(
        before.index.entries.keys.single,
        clock: mutable,
      );
      store.merge(before, remote, isCurrent: () => true);
      mutable[meshTestPeer] = -1;
      history(time: 300);
      final next = store.capture({MeshModule.history});
      expect(next.index.entries.values.single.version.clock[meshTestPeer], 1);
    },
  );

  test(
    'unverified remote source address aliases are imported but never offered',
    () {
      final remote = androidMeshSnapshot([
        androidMeshHistory(
          episode: 'a' * 64,
          source: androidMeshSource(
            aliases: ['https://other.example/config.json'],
          ),
        ),
      ]);
      final result = store.merge(
        store.capture({MeshModule.history}),
        remote,
        isCurrent: () => true,
      );
      expect(result.received, 1);
      expect(result.outgoing.index.entries, isEmpty);
      expect(store.capture({MeshModule.history}).index.entries, isEmpty);
    },
  );
}
