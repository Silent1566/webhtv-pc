import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';

const selected = WebDavSyncSelection(
  history: true,
  favorites: false,
  subscriptions: true,
);
const url = 'https://subscription.example/config.json';
WebDavSubscriptionItem item({String name = 'Remote', int at = 100}) =>
    WebDavSubscriptionItem(url: url, name: name, updatedAt: at);
WebDavSyncDocument doc(WebDavSubscriptionItem value) =>
    WebDavSyncDocument(subscriptions: {value.matchKey: value});
void main() {
  test('subscription removal never creates a cloud deletion', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final id = db.saveConfig(name: 'Keep remotely', origin: url, json: {});
    final store = StorageWebDavSyncStore(db, selection: selected);
    final before = await store.snapshot();
    final captured = WebDavSyncEngine.captureLocalChanges(
      journal: WebDavSyncJournal.empty(),
      snapshot: before,
      nowMs: 100,
      selection: selected,
    );
    db.deleteConfig(id);
    final after = WebDavSyncEngine.captureLocalChanges(
      journal: captured,
      snapshot: await store.snapshot(),
      nowMs: 200,
      selection: selected,
    );
    expect(
      after.document.subscriptions.keys,
      captured.document.subscriptions.keys,
    );
    expect(after.document.historyTombstones, isEmpty);
    expect(after.document.favoriteTombstones, isEmpty);
  });
  test(
    'concurrent history deletion is not restored by remote progress',
    () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      db.saveConfig(
        name: 'Source',
        origin: url,
        json: {},
        sourceKey: LocalSourceKey.of(url),
      );
      db.upsertHistory(
        sourceKey: LocalSourceKey.of(url),
        siteKey: 's',
        vodId: 'v',
        vodName: 'V',
        flag: 'f',
        episodeName: 'E',
        episodeId: 'raw',
        positionMs: 1,
        durationMs: 2,
        updatedAt: 1,
      );
      final store = StorageWebDavSyncStore(db);
      final before = await store.snapshot();
      final history = before.history.single;
      db.deleteHistory(db.allHistory().single.id);
      final result = await store.apply(
        WebDavSyncDocument(history: {history.matchKey: history}),
        before,
      );
      expect(db.allHistory(), isEmpty);
      expect(result.settledKeys, isEmpty);
    },
  );
  test('cancelled apply does not insert a subscription', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    var cancelled = false;
    final store = StorageWebDavSyncStore(
      db,
      selection: selected,
      isCancelled: () => cancelled,
    );
    final before = await store.snapshot();
    cancelled = true;
    await expectLater(
      store.apply(doc(item()), before),
      throwsA(
        isA<WebDavSyncException>().having(
          (e) => e.code,
          'code',
          'SYNC_CANCELLED',
        ),
      ),
    );
    expect(db.listConfigs(), isEmpty);
  });

  test(
    'rename before first selection gets identity time not stale cache time',
    () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final original = item(at: 100, name: 'Original');
      db.runInTransaction(
        () => db.writeWebDavSubscription(
          url: url,
          name: original.name,
          updatedAt: original.updatedAt,
          contentType: webDavSubscriptionContentType,
        ),
      );
      final id = db.listConfigs().single.id;
      db.updateConfigIdentity(id, name: 'Before first snapshot');
      final renamed = await StorageWebDavSyncStore(
        db,
        selection: selected,
      ).snapshot();
      expect(renamed.subscriptions.single.updatedAt, greaterThan(100));
      expect(db.listConfigs().single.updatedAt.millisecondsSinceEpoch, 100);
    },
  );
  test(
    'first snapshot after cache refresh uses creation identity clock',
    () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final id = db.saveConfig(
        name: 'Initial',
        origin: url,
        json: {'cache': 'old'},
      );
      final creation = db.listConfigs().single.updatedAt.millisecondsSinceEpoch;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      db.refreshConfigContent(
        id,
        json: {'cache': 'new'},
        siteCount: 0,
        liveCount: 0,
      );
      final snapshot = await StorageWebDavSyncStore(
        db,
        selection: selected,
      ).snapshot();
      expect(snapshot.subscriptions.single.updatedAt, creation);
    },
  );

  test('unsafe URLs are filtered locally and rejected strictly on wire without disclosure', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final bad = [
      'file:///tmp/config.json',
      '{"sites":[]}',
      'http://localhost/a',
      'http://localhost./a',
      'http://127.0.0.2/a',
      'http://127.1/a',
      'http://2130706433/a',
      'http://[::1]/a',
      'http://[::ffff:127.0.0.1]/a',
      'https://u:p@example.com/a',
      'https://example.com/a#fragment',
      'https://example.com/a?token=secret',
      'https://example.com/a?api_key=secret',
      'https://example.com/a?access-key=secret',
      'https://example.com/s/abcdefghijklmnop/route',
      'http://192.168.1.1/a',
    ];
    for (final address in bad) {
      db.saveConfig(
        name: 'Hidden',
        origin: address,
        json: {},
        makeActive: false,
      );
      expect(
        isSafeWebDavSubscriptionUrl(address),
        false,
        reason: 'unsafe address rejected',
      );
      final unsafe = WebDavSubscriptionItem(
        url: address,
        name: 'Hidden',
        updatedAt: 1,
      );
      expect(
        () => WebDavSyncDocument.decode(jsonEncode(doc(unsafe).toJson())),
        throwsFormatException,
      );
    }
    db.saveConfig(
      name: 'Bridge',
      origin: url,
      sourceKey: 'bridge|device|config',
      bridgeDevice: 'device',
      json: {},
    );
    db.saveConfig(
      name: 'Safe',
      origin: 'https://safe.example/a?lang=zh',
      json: {},
      makeActive: false,
    );
    final snapshot = await StorageWebDavSyncStore(
      db,
      selection: selected,
    ).snapshot();
    expect(snapshot.subscriptions.single.name, 'Safe');
    expect(snapshot.skippedSubscriptions, bad.length + 1);
  });
  test('placeholder insert and same-round history map never change active or fetch/cache', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final active = db.saveConfig(
      name: 'Active',
      origin: 'https://active.example/a',
      json: {'cache': 'keep'},
    );
    final store = StorageWebDavSyncStore(db, selection: selected);
    final incoming = item();
    final history = WebDavHistoryItem(
      sourceDigest: incoming.sourceDigest,
      siteKey: 's',
      vodId: 'v',
      vodName: 'V',
      flag: 'f',
      episodeName: 'E',
      episodeId: 'raw',
      positionMs: 1,
      durationMs: 10,
      updatedAt: 1,
    );
    await store.apply(
      WebDavSyncDocument(
        subscriptions: {incoming.matchKey: incoming},
        history: {history.matchKey: history},
      ),
      await store.snapshot(),
    );
    final saved = db.configBySourceKey(LocalSourceKey.of(url))!;
    expect(saved.contentType, webDavSubscriptionContentType);
    expect(saved.json, isEmpty);
    expect(saved.isActive, false);
    expect(saved.siteCount, 0);
    expect(saved.liveCount, 0);
    expect(db.activeConfig()!.id, active);
    expect(db.allHistory().single.sourceKey, LocalSourceKey.of(url));
  });
  test('remote rename preserves cache identity active and refreshed timestamps do not win names', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final id = db.saveConfig(
      name: 'Local',
      origin: url,
      json: {'cache': 'keep'},
      sourceKey: LocalSourceKey.of(url),
    );
    final store = StorageWebDavSyncStore(db, selection: selected);
    final before = await store.snapshot();
    final timestamp = before.subscriptions.single.updatedAt;
    db.refreshConfigContent(
      id,
      json: {'cache': 'new'},
      siteCount: 3,
      liveCount: 4,
      contentType: 'json',
    );
    expect((await store.snapshot()).subscriptions.single.updatedAt, timestamp);
    await store.apply(
      doc(item(at: timestamp + 100, name: 'Remote name')),
      await store.snapshot(),
    );
    final saved = db.listConfigs().single;
    expect(saved.id, id);
    expect(saved.isActive, true);
    expect(saved.json, {'cache': 'new'});
    expect(saved.siteCount, 3);
    expect(saved.liveCount, 4);
    expect(saved.contentType, 'json');
    expect(saved.sourceKey, LocalSourceKey.of(url));
    expect(saved.name, 'Remote name');
    db.updateConfigIdentity(id, name: 'Edited locally');
    final changed = await store.snapshot();
    expect(changed.subscriptions.single.name, 'Edited locally');
    expect(
      changed.subscriptions.single.updatedAt,
      greaterThan(timestamp + 100),
    );
  });
  for (final change in ['rename', 'delete', 'replace']) {
    test('concurrent subscription $change is retained', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final id = db.saveConfig(
        name: 'Before',
        origin: url,
        json: {},
        sourceKey: LocalSourceKey.of(url),
      );
      final store = StorageWebDavSyncStore(db, selection: selected);
      final before = await store.snapshot();
      if (change == 'rename') {
        db.updateConfigIdentity(id, name: 'Concurrent');
      } else {
        db.deleteConfig(id);
        if (change == 'replace') {
          db.saveConfig(name: 'Replacement', origin: url, json: {});
        }
      }
      final result = await store.apply(
        doc(
          item(
            at: before.subscriptions.single.updatedAt + 100,
            name: 'Incoming',
          ),
        ),
        before,
      );
      expect(result.settledKeys.where((key) => key.startsWith('s:')), isEmpty);
      expect(db.listConfigs().where((row) => row.name == 'Incoming'), isEmpty);
    });
  }
  test('disabled history and favorite tombstones never apply', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    db.saveConfig(
      name: 'Source',
      origin: url,
      json: {},
      sourceKey: LocalSourceKey.of(url),
    );
    db.upsertHistory(
      sourceKey: LocalSourceKey.of(url),
      siteKey: 's',
      vodId: 'v',
      vodName: 'V',
      flag: 'f',
      episodeName: 'E',
      episodeId: 'raw',
      positionMs: 1,
      durationMs: 2,
      updatedAt: 1,
    );
    db.upsertFavorite(
      kind: 'vod',
      siteKey: 's',
      targetId: 'v',
      title: 'V',
      updatedAt: 1,
    );
    final original = await StorageWebDavSyncStore(db).snapshot();
    final store = StorageWebDavSyncStore(
      db,
      selection: const WebDavSyncSelection(
        history: false,
        favorites: false,
        subscriptions: true,
      ),
    );
    await store.apply(
      WebDavSyncDocument(
        historyTombstones: {original.history.single.matchKey: 10},
        favoriteTombstones: {original.favorites.single.matchKey: 10},
      ),
      original,
    );
    expect(db.allHistory(), hasLength(1));
    expect(db.listFavorites(), hasLength(1));
  });

  test(
    'v3 favorite source binding is applied without changing the v2 wire schema',
    () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      db.upsertFavorite(
        kind: 'vod',
        siteKey: 'site',
        targetId: 'vod',
        title: 'Movie',
        updatedAt: 100,
      );
      final store = StorageWebDavSyncStore(
        db,
        selection: const WebDavSyncSelection(
          history: false,
          favorites: true,
          subscriptions: false,
        ),
      );
      final before = await store.snapshot();
      const digest =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      final favorite = WebDavFavoriteItem(
        kind: 'vod',
        siteKey: 'site',
        targetId: 'vod',
        title: 'Movie',
        sourceDigest: digest,
        updatedAt: 100,
      );
      final result = await store.apply(
        WebDavSyncDocument(favorites: {favorite.matchKey: favorite}),
        before,
      );
      expect(db.listFavorites().single.sourceDigest, digest);
      expect(result.settledKeys, contains('f:${favorite.matchKey}'));
      expect(
        WebDavSyncDocument(favorites: {favorite.matchKey: favorite}).encode(),
        isNot(contains('sourceDigest')),
      );
    },
  );
}
