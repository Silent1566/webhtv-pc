import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';

const String _digestA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String _digestB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

WebDavHistoryItem _history({
  String digest = _digestA,
  String site = 'same',
  String vod = 'show',
  String episode = 'https://episode/1?token=private',
  int updatedAt = 100,
  int position = 20,
}) => WebDavHistoryItem(
  sourceDigest: digest,
  siteKey: site,
  vodId: vod,
  vodName: 'Show',
  flag: 'line',
  episodeName: 'E1',
  episodeId: episode,
  positionMs: position,
  durationMs: 1000,
  updatedAt: updatedAt,
);

void main() {
  group('PC-only WebDAV document', () {
    test('format/version required and Android/partial documents rejected', () {
      expect(
        () => WebDavSyncDocument.decode(jsonEncode({'version': 1})),
        throwsFormatException,
      );
      expect(
        () => WebDavSyncDocument.decode(
          jsonEncode({'format': 'android', 'version': 1}),
        ),
        throwsFormatException,
      );
      expect(
        () => WebDavSyncDocument.decode(
          jsonEncode({
            'format': 'webhtv-pc-sync',
            'version': 1,
            'history': {'bad': {}},
          }),
        ),
        throwsFormatException,
      );
    });

    test('source digest isolates same ids and only digest/raw identity is uploaded', () {
      final a = _history();
      final b = _history(digest: _digestB);
      final doc = WebDavSyncDocument(history: {a.matchKey: a, b.matchKey: b});
      final encoded = doc.encode();
      expect(WebDavSyncDocument.decode(encoded).history, hasLength(2));
      expect(encoded, contains(webDavEpisodeIdDigest(a.episodeId)));
      expect(encoded, isNot(contains('https://episode/1')));
      expect(encoded, isNot(contains('token=private')));
      expect(encoded, isNot(contains('local|')));
      expect(encoded, contains(a.sourceDigest));
    });
  });

  group('StorageWebDavSyncStore', () {
    late AppDatabase db;
    late StorageWebDavSyncStore store;
    setUp(() {
      db = AppDatabase.inMemory();
      store = StorageWebDavSyncStore(db);
    });
    tearDown(() => db.dispose());

    test(
      'source mapping, raw episode id and metadata survive round trip',
      () async {
        db.saveConfig(
          name: 'one',
          origin: 'https://one.example/config.json',
          json: {},
          sourceKey: 'local|https://one.example/config.json',
        );
        db.saveConfig(
          name: 'two',
          origin: 'https://two.example/config.json',
          json: {},
          sourceKey: 'local|https://two.example/config.json',
        );
        db.upsertHistory(
          sourceKey: 'local|https://one.example/config.json',
          siteKey: 'same',
          vodId: 'show',
          vodName: 'Show',
          vodPic: 'poster',
          flag: 'line',
          episodeName: 'E1',
          episodeId: 'https://episode/1?token=private',
          positionMs: 20,
          durationMs: 1000,
          updatedAt: 100,
          vodYear: '2020',
          tmdbId: 8,
          mediaType: 'tv',
        );
        db.upsertHistory(
          sourceKey: 'local|https://two.example/config.json',
          siteKey: 'same',
          vodId: 'show',
          vodName: 'Show',
          vodPic: 'poster2',
          flag: 'line',
          episodeName: 'E1',
          episodeId: 'https://episode/1?token=private',
          positionMs: 30,
          durationMs: 1000,
          updatedAt: 100,
          vodYear: '2021',
          tmdbId: 9,
          mediaType: 'tv',
        );
        final snapshot = await store.snapshot();
        expect(snapshot.history, hasLength(2));
        expect(
          snapshot.history.map((e) => e.episodeId),
          everyElement(
            webDavEpisodeIdDigest('https://episode/1?token=private'),
          ),
        );
        expect(
          snapshot.history.map((e) => e.sourceDigest).toSet(),
          hasLength(2),
        );
      },
    );

    test(
      'device A raw URL becomes device B digest and stays idempotent',
      () async {
        const source = 'local|https://shared.example/config.json';
        db.saveConfig(
          name: 'A',
          origin: 'https://shared.example/config.json',
          json: {},
          sourceKey: source,
        );
        db.upsertHistory(
          sourceKey: source,
          siteKey: 'site',
          vodId: 'vod',
          vodName: 'Show',
          flag: 'line',
          episodeName: 'E1',
          episodeId: 'https://signed.example/e1.m3u8?token=secret',
          positionMs: 42,
          durationMs: 1000,
          updatedAt: 200,
        );
        final deviceA = await store.snapshot();
        final cloud = WebDavSyncDocument(
          history: {for (final item in deviceA.history) item.matchKey: item},
        );
        final body = cloud.encode();
        expect(body, isNot(contains('https://signed.example')));
        expect(body, isNot(contains('token=secret')));
        final remoteItem = WebDavSyncDocument.decode(body)
            .history
            .values
            .single;
        expect(
          remoteItem.episodeId,
          webDavEpisodeIdDigest('https://signed.example/e1.m3u8?token=secret'),
        );

        final dbB = AppDatabase.inMemory();
        addTearDown(dbB.dispose);
        dbB.saveConfig(
          name: 'B',
          origin: 'https://shared.example/config.json',
          json: {},
          sourceKey: source,
        );
        final storeB = StorageWebDavSyncStore(dbB);
        final emptyBefore = await storeB.snapshot();
        final first = await storeB.apply(
          WebDavSyncDocument.decode(body),
          emptyBefore,
        );
        expect(first.after.history.single.episodeId, remoteItem.episodeId);
        final second = await storeB.snapshot();
        expect(second.history.single.episodeId, remoteItem.episodeId);
        expect(second.history.single.matchKey, remoteItem.matchKey);
        expect(
          webDavEpisodeIdDigest(remoteItem.episodeId),
          remoteItem.episodeId,
        );
        const raw = 'https://signed.example/e1.m3u8?token=secret';
        dbB.upsertHistory(
          sourceKey: source,
          siteKey: 'site',
          vodId: 'vod',
          vodName: 'Show',
          flag: 'line',
          episodeName: 'E1',
          episodeId: raw,
          positionMs: 85,
          durationMs: 1000,
          updatedAt: 300,
        );
        expect(dbB.allHistory(), hasLength(2));
        final played = await storeB.snapshot();
        expect(played.history, hasLength(1));
        expect(played.history.single.positionMs, 85);
        for (var round = 0; round < 2; round++) {
          final b = await storeB.snapshot();
          final wire = WebDavSyncDocument.decode(
            WebDavSyncDocument(
              history: {for (final i in b.history) i.matchKey: i},
            ).encode(),
          );
          await store.apply(wire, await store.snapshot());
          await storeB.apply(wire, b);
          expect(db.allHistory().single.episodeId, raw);
          expect(db.allHistory().single.positionMs, 85);
          expect(dbB.allHistory().single.episodeId, raw);
          expect(
            (await storeB.snapshot()).history.single.matchKey,
            remoteItem.matchKey,
          );
        }
        // A legacy duplicate remains possible before the next sync; tombstones remove both IDs.
        dbB.upsertHistory(
          sourceKey: source,
          siteKey: 'site',
          vodId: 'vod',
          vodName: 'Show',
          flag: 'line',
          episodeName: 'E1',
          episodeId: remoteItem.episodeId,
          positionMs: 42,
          durationMs: 1000,
          updatedAt: 200,
        );
        final deletion = WebDavSyncDocument(
          historyTombstones: {remoteItem.matchKey: 400},
        );
        await storeB.apply(deletion, await storeB.snapshot());
        await store.apply(deletion, await store.snapshot());
        expect(dbB.allHistory(), isEmpty);
        expect(db.allHistory(), isEmpty);
        await storeB.apply(
          WebDavSyncDocument.decode(body),
          await storeB.snapshot(),
        );
        expect(dbB.allHistory(), isEmpty);
        final replay = WebDavSyncEngine.captureLocalChanges(
          journal: WebDavSyncJournal.empty(),
          snapshot: await storeB.snapshot(),
          nowMs: 999,
        );
        expect(replay.document.historyTombstones[remoteItem.matchKey], 400);
      },
    );

    test('unknown and legacy source rows are not adopted', () async {
      db.upsertHistory(
        sourceKey: '',
        siteKey: 'old',
        vodId: 'v',
        vodName: 'Old',
        flag: 'f',
        episodeName: 'E',
        episodeId: 'ep',
        positionMs: 1,
        durationMs: 2,
        updatedAt: 1,
      );
      db.upsertHistory(
        sourceKey: 'unknown-source',
        siteKey: 'new',
        vodId: 'v',
        vodName: 'New',
        flag: 'f',
        episodeName: 'E',
        episodeId: 'ep',
        positionMs: 1,
        durationMs: 2,
        updatedAt: 1,
      );
      expect((await store.snapshot()).history, isEmpty);
    });

    test('remote delete uses the captured row id, scoped source, and remote timestamp', () async {
      const sourceOne = 'local|https://one.example/config.json';
      const sourceTwo = 'local|https://two.example/config.json';
      db.saveConfig(
        name: 'one',
        origin: 'https://one.example/config.json',
        json: {},
        sourceKey: sourceOne,
      );
      db.saveConfig(
        name: 'two',
        origin: 'https://two.example/config.json',
        json: {},
        sourceKey: sourceTwo,
      );
      db.upsertHistory(
        sourceKey: sourceOne,
        siteKey: 'same',
        vodId: 'show',
        vodName: 'Show',
        flag: 'line',
        episodeName: 'E1',
        episodeId: 'raw-id',
        positionMs: 20,
        durationMs: 1000,
        updatedAt: 100,
      );
      db.upsertHistory(
        sourceKey: sourceTwo,
        siteKey: 'same',
        vodId: 'show',
        vodName: 'Show',
        flag: 'line',
        episodeName: 'E1',
        episodeId: 'raw-id',
        positionMs: 30,
        durationMs: 1000,
        updatedAt: 100,
      );
      final before = await store.snapshot();
      final deleted = before.history.singleWhere(
        (e) => e.sourceDigest == webDavSourceDigest(sourceOne),
      );
      final result = await store.apply(
        WebDavSyncDocument(historyTombstones: {deleted.matchKey: 200}),
        before,
      );
      expect(result.after.history, hasLength(1));
      expect(
        result.after.history.single.sourceDigest,
        webDavSourceDigest(sourceTwo),
      );
      expect(
        db.historyDeletionIndex(sourceKey: sourceOne).values,
        contains(200),
      );
      expect(db.historyDeletionIndex(sourceKey: sourceTwo), isEmpty);
    });

    test(
      'concurrent update is retained when merged remote item is older',
      () async {
        const source = 'local|https://one.example/config.json';
        db.saveConfig(
          name: 'one',
          origin: 'https://one.example/config.json',
          json: {},
          sourceKey: source,
        );
        db.upsertHistory(
          sourceKey: source,
          siteKey: 'same',
          vodId: 'show',
          vodName: 'Show',
          flag: 'line',
          episodeName: 'E1',
          episodeId: 'raw-id',
          positionMs: 20,
          durationMs: 1000,
          updatedAt: 100,
        );
        final before = await store.snapshot();
        final item = before.history.single;
        db.upsertHistory(
          sourceKey: source,
          siteKey: 'same',
          vodId: 'show',
          vodName: 'Show',
          flag: 'line',
          episodeName: 'E1',
          episodeId: 'raw-id',
          positionMs: 99,
          durationMs: 1000,
          updatedAt: 101,
        );
        final older = WebDavHistoryItem(
          sourceDigest: item.sourceDigest,
          siteKey: item.siteKey,
          vodId: item.vodId,
          vodName: item.vodName,
          flag: item.flag,
          episodeName: item.episodeName,
          episodeId: item.episodeId,
          positionMs: 15,
          durationMs: item.durationMs,
          updatedAt: 100,
        );
        final result = await store.apply(
          WebDavSyncDocument(history: {older.matchKey: older}),
          before,
        );
        expect(result.after.history.single.positionMs, 99);
        expect(result.settledKeys, isEmpty);
      },
    );

    test(
      'database write failure rolls back the entire sync transaction',
      () async {
        const source = 'local|https://one.example/config.json';
        db.saveConfig(
          name: 'one',
          origin: 'https://one.example/config.json',
          json: {},
          sourceKey: source,
        );
        final item = WebDavHistoryItem(
          sourceDigest: webDavSourceDigest(source),
          siteKey: 's',
          vodId: 'v',
          vodName: 'Show',
          flag: 'f',
          episodeName: 'E',
          episodeId: 'raw',
          positionMs: 1,
          durationMs: 2,
          updatedAt: 10,
        );
        expect(
          () => db.runInTransaction(() {
            db.upsertHistory(
              sourceKey: source,
              siteKey: item.siteKey,
              vodId: item.vodId,
              vodName: item.vodName,
              flag: item.flag,
              episodeName: item.episodeName,
              episodeId: item.episodeId,
              positionMs: item.positionMs,
              durationMs: item.durationMs,
              updatedAt: item.updatedAt,
            );
            throw StateError('force rollback');
          }),
          throwsA(isA<StateError>()),
        );
        expect(db.historyCount(sourceKey: source), 0);
      },
    );
  });

  group('Journal durability', () {
    late Directory dir;
    late File file;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('webdav-journal-');
      file = File.fromUri(dir.uri.resolve('journal.json'));
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('corrupt existing journal fails instead of becoming empty', () async {
      await file.writeAsString('{broken');
      await expectLater(
        FileWebDavSyncJournalStore(file).read(),
        throwsA(isA<WebDavSyncException>()),
      );
    });

    test('atomic journal round trip and absent file is empty', () async {
      final store = FileWebDavSyncJournalStore(file);
      expect((await store.read()).document.isEmpty, isTrue);
      final item = _history();
      await store.write(
        WebDavSyncJournal(
          document: WebDavSyncDocument(history: {item.matchKey: item}),
        ),
      );
      expect((await store.read()).document.history, contains(item.matchKey));
    });
  });
}
