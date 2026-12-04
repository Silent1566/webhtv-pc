import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

const off = WebDavSyncSelection(history: false, favorites: false);
const all = WebDavSyncSelection(subscriptions: true, preferences: true);
const pref = WebDavPreferences(
  enabled: false,
  textScale: 1.5,
  opacity: 0.6,
  updatedAt: 100,
);
const sub = WebDavSubscriptionItem(
  url: 'https://source.example/config.json',
  name: 'Source',
  updatedAt: 100,
);
final history = WebDavHistoryItem(
  sourceDigest: sub.sourceDigest,
  siteKey: 'site',
  vodId: 'vod',
  vodName: 'Show',
  flag: 'line',
  episodeName: 'E1',
  episodeId: 'raw',
  positionMs: 10,
  durationMs: 1000,
  updatedAt: 100,
);
const favorite = WebDavFavoriteItem(
  kind: 'vod',
  siteKey: 'site',
  targetId: 'vod',
  title: 'Show',
  updatedAt: 100,
);
WebDavSyncDocument fullDocument() => WebDavSyncDocument(
  history: {history.matchKey: history},
  favorites: {favorite.matchKey: favorite},
  subscriptions: {sub.matchKey: sub},
  preferences: pref,
);

class Journal implements WebDavSyncJournalStore {
  WebDavSyncJournal value = WebDavSyncJournal.empty();
  int reads = 0;
  int writes = 0;
  void Function(int)? onWrite;
  @override
  Future<WebDavSyncJournal> read() async {
    reads++;
    return value;
  }

  @override
  Future<void> write(WebDavSyncJournal next) async {
    writes++;
    value = next;
    onWrite?.call(writes);
  }
}

class Remote implements WebDavRemote {
  Remote(this.document);
  WebDavSyncDocument document;
  int gets = 0;
  int puts = 0;
  bool fail = false;
  WebDavSyncDocument? conflict;
  @override
  Future<WebDavFetchedDocument> get() async {
    gets++;
    return WebDavFetchedDocument(
      document: document,
      etag: 'v$gets',
      exists: true,
    );
  }

  @override
  Future<bool> put(
    WebDavSyncDocument next,
    WebDavFetchedDocument fetched,
  ) async {
    puts++;
    if (fail) throw StateError('network failed');
    if (conflict != null) {
      document = conflict!;
      conflict = null;
      return false;
    }
    document = next;
    return true;
  }
}

class Preferences implements WebDavPreferencesStore {
  WebDavPreferences? value;
  bool accept = true;
  int reads = 0;
  int writes = 0;
  bool sawCancellation = false;
  void Function(int)? onSnapshot;
  void Function(int)? onApply;
  @override
  Future<WebDavPreferences?> snapshot() async {
    reads++;
    onSnapshot?.call(reads);
    return value;
  }

  @override
  Future<bool> apply(
    WebDavPreferences incoming,
    WebDavPreferences? before, {
    bool Function()? isCancelled,
  }) async {
    writes++;
    sawCancellation = isCancelled != null;
    if (!accept) return false;
    value = incoming;
    onApply?.call(writes);
    return true;
  }
}

void main() {
  for (final window in [
    'preferences apply',
    'after snapshot',
    'final journal write',
  ]) {
    for (final mutation in [
      'history update',
      'history delete',
      'favorite update',
      'favorite delete',
      'subscription rename',
      'preferences update',
    ]) {
      test('late $mutation during $window stays pending across sync', () async {
        final db = AppDatabase.inMemory();
        addTearDown(db.dispose);
        final configId = db.saveConfig(
          name: sub.name,
          origin: sub.url,
          json: {},
          sourceKey: LocalSourceKey.of(sub.url),
        );
        void progress(int at, int position) => db.upsertHistory(
          sourceKey: LocalSourceKey.of(sub.url),
          siteKey: history.siteKey,
          vodId: history.vodId,
          vodName: history.vodName,
          flag: history.flag,
          episodeName: history.episodeName,
          episodeId: history.episodeId,
          positionMs: position,
          durationMs: 1000,
          updatedAt: at,
        );
        progress(100, 10);
        // Favorites are new remote imports: a late delete must create a baseline even on first sync.
        final remote = Remote(
          WebDavSyncDocument(favorites: {favorite.matchKey: favorite}),
        );
        final journal = Journal();
        final prefs = Preferences()..value = pref;
        var fired = false;
        void mutate() {
          if (fired) return;
          fired = true;
          switch (mutation) {
            case 'history update':
              progress(200, 40);
            case 'history delete':
              db.deleteHistory(db.allHistory().single.id);
            case 'favorite update':
              db.upsertFavorite(
                kind: favorite.kind,
                siteKey: favorite.siteKey,
                targetId: favorite.targetId,
                title: 'Late title',
                updatedAt: 200,
              );
            case 'favorite delete':
              db.removeFavorite(
                kind: favorite.kind,
                siteKey: favorite.siteKey,
                targetId: favorite.targetId,
              );
            case 'subscription rename':
              db.updateConfigIdentity(configId, name: 'Late subscription');
            case 'preferences update':
              prefs.value = const WebDavPreferences(
                enabled: true,
                textScale: 2,
                opacity: 1,
                updatedAt: 200,
              );
          }
        }

        if (window == 'preferences apply') {
          prefs.onApply = (count) {
            if (count == 1) mutate();
          };
        }
        if (window == 'after snapshot') {
          prefs.onSnapshot = (count) {
            if (count == 2) mutate();
          };
        }
        if (window == 'final journal write') {
          journal.onWrite = (count) {
            if (count == 3) mutate();
          };
        }
        final store = StorageWebDavSyncStore(
          db,
          selection: all,
          preferencesStore: prefs,
        );
        Future<void> sync(int now) => WebDavSyncCoordinator.sync(
          store: store,
          journalStore: journal,
          remote: remote,
          selection: all,
          nowMs: now,
        );
        await sync(150);
        expect(fired, true);
        expect(remote.document.history.values.single.positionMs, 10);
        await sync(250);
        switch (mutation) {
          case 'history update':
            expect(remote.document.history.values.single.positionMs, 40);
            expect(db.allHistory().single.positionMs, 40);
          case 'history delete':
            expect(remote.document.history, isEmpty);
            expect(db.allHistory(), isEmpty);
            expect(
              remote.document.historyTombstones,
              contains(history.matchKey),
            );
          case 'favorite update':
            expect(remote.document.favorites.values.single.title, 'Late title');
            expect(db.listFavorites().single.title, 'Late title');
          case 'favorite delete':
            expect(remote.document.favorites, isEmpty);
            expect(db.listFavorites(), isEmpty);
            expect(remote.document.favoriteTombstones[favorite.matchKey], 250);
          case 'subscription rename':
            expect(
              remote.document.subscriptions.values.single.name,
              'Late subscription',
            );
            expect(db.listConfigs().single.name, 'Late subscription');
          case 'preferences update':
            expect(remote.document.preferences!.updatedAt, 200);
            expect(prefs.value!.updatedAt, 200);
        }
        await sync(350);
        if (mutation == 'favorite delete') {
          expect(remote.document.favoriteTombstones[favorite.matchKey], 250);
        }
        if (mutation == 'history delete') expect(db.allHistory(), isEmpty);
      });
    }
  }
  test('initial preferences snapshot await does not mix history and deletion epochs', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    db.saveConfig(
      name: sub.name,
      origin: sub.url,
      json: {},
      sourceKey: LocalSourceKey.of(sub.url),
    );
    db.upsertHistory(
      sourceKey: LocalSourceKey.of(sub.url),
      siteKey: history.siteKey,
      vodId: history.vodId,
      vodName: history.vodName,
      flag: history.flag,
      episodeName: history.episodeName,
      episodeId: history.episodeId,
      positionMs: 10,
      durationMs: 1000,
      updatedAt: 100,
    );
    final prefs = Preferences()..value = pref;
    prefs.onSnapshot = (count) {
      if (count == 1) db.deleteHistory(db.allHistory().single.id);
    };
    final snapshot = await StorageWebDavSyncStore(
      db,
      selection: all,
      preferencesStore: prefs,
    ).snapshot();
    expect(snapshot.history, isEmpty);
    expect(snapshot.historyDeletions, contains(history.matchKey));
  });

  test('CAS reread preserves latest disabled scopes rather than stale pending journal', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    db.upsertFavorite(
      kind: favorite.kind,
      siteKey: favorite.siteKey,
      targetId: favorite.targetId,
      title: 'Local',
      updatedAt: 300,
    );
    final journal = Journal()
      ..value = WebDavSyncJournal(document: fullDocument());
    const latestSub = WebDavSubscriptionItem(
      url: 'https://latest.example/source',
      name: 'Latest',
      updatedAt: 3,
    );
    const latestPref = WebDavPreferences(
      enabled: true,
      textScale: 2,
      opacity: 1,
      updatedAt: 3,
    );
    final latest = WebDavSyncDocument(
      historyTombstones: {history.matchKey: 2},
      subscriptions: {latestSub.matchKey: latestSub},
      preferences: latestPref,
    );
    final remote = Remote(fullDocument())..conflict = latest;
    const selection = WebDavSyncSelection(history: false);
    await WebDavSyncCoordinator.sync(
      store: StorageWebDavSyncStore(db, selection: selection),
      journalStore: journal,
      remote: remote,
      selection: selection,
    );
    expect(remote.gets, 2);
    expect(remote.puts, 2);
    expect(remote.document.history, isEmpty);
    expect(remote.document.historyTombstones, latest.historyTombstones);
    expect(remote.document.subscriptions.keys, latest.subscriptions.keys);
    expect(
      remote.document.subscriptions.values.single.toJson(),
      latestSub.toJson(),
    );
    expect(remote.document.preferences!.toJson(), latestPref.toJson());
    expect(journal.value.document.history.keys, [history.matchKey]);
    expect(journal.value.document.preferences!.toJson(), pref.toJson());
  });
  for (final deleted in [false, true]) {
    test(
      'failed journal disabled then re-enabled retains pending $deleted and original tomb time',
      () async {
        final db = AppDatabase.inMemory();
        addTearDown(db.dispose);
        db.saveConfig(
          name: sub.name,
          origin: sub.url,
          json: {},
          sourceKey: LocalSourceKey.of(sub.url),
        );
        if (!deleted) {
          db.upsertHistory(
            sourceKey: LocalSourceKey.of(sub.url),
            siteKey: history.siteKey,
            vodId: history.vodId,
            vodName: history.vodName,
            flag: history.flag,
            episodeName: history.episodeName,
            episodeId: history.episodeId,
            positionMs: history.positionMs,
            durationMs: history.durationMs,
            updatedAt: history.updatedAt,
          );
        }
        final journal = Journal();
        if (deleted) {
          journal.value = WebDavSyncJournal(
            document: WebDavSyncDocument(history: {history.matchKey: history}),
            historyFingerprints: {
              history.matchKey: WebDavSyncEngine.historyFingerprint(history),
            },
          );
        }
        final remote = Remote(WebDavSyncDocument.empty())..fail = true;
        const histOnly = WebDavSyncSelection(favorites: false);
        await expectLater(
          WebDavSyncCoordinator.sync(
            store: StorageWebDavSyncStore(db, selection: histOnly),
            journalStore: journal,
            remote: remote,
            selection: histOnly,
            nowMs: 200,
          ),
          throwsStateError,
        );
        final pending = journal.value.document.encode();
        remote.fail = false;
        const favOnly = WebDavSyncSelection(history: false);
        await WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(db, selection: favOnly),
          journalStore: journal,
          remote: remote,
          selection: favOnly,
          nowMs: 999,
        );
        expect(journal.value.document.encode(), pending);
        expect(remote.document.history, isEmpty);
        expect(remote.document.historyTombstones, isEmpty);
        await WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(db, selection: histOnly),
          journalStore: journal,
          remote: remote,
          selection: histOnly,
          nowMs: 999,
        );
        if (deleted) {
          expect(remote.document.historyTombstones[history.matchKey], 200);
        } else {
          expect(remote.document.history.keys, [history.matchKey]);
        }
      },
    );
  }
  test(
    'two SQLite clients with disjoint selection preserve all four cloud scopes',
    () async {
      final a = AppDatabase.inMemory(), b = AppDatabase.inMemory();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      a.saveConfig(
        name: sub.name,
        origin: sub.url,
        json: {},
        sourceKey: LocalSourceKey.of(sub.url),
      );
      a.upsertHistory(
        sourceKey: LocalSourceKey.of(sub.url),
        siteKey: history.siteKey,
        vodId: history.vodId,
        vodName: history.vodName,
        flag: history.flag,
        episodeName: history.episodeName,
        episodeId: history.episodeId,
        positionMs: 10,
        durationMs: 1000,
        updatedAt: 100,
      );
      b.upsertFavorite(
        kind: favorite.kind,
        siteKey: favorite.siteKey,
        targetId: favorite.targetId,
        title: favorite.title,
        updatedAt: 100,
      );
      final prefs = Preferences()..value = pref;
      const left = WebDavSyncSelection(favorites: false, subscriptions: true),
          right = WebDavSyncSelection(history: false, preferences: true);
      final ja = Journal(),
          jb = Journal(),
          remote = Remote(WebDavSyncDocument.empty());
      for (var round = 0; round < 2; round++) {
        await WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(a, selection: left),
          journalStore: ja,
          remote: remote,
          selection: left,
        );
        await WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(
            b,
            selection: right,
            preferencesStore: prefs,
          ),
          journalStore: jb,
          remote: remote,
          selection: right,
        );
      }
      expect(remote.document.history, hasLength(1));
      expect(remote.document.favorites, hasLength(1));
      expect(remote.document.subscriptions, hasLength(1));
      expect(remote.document.preferences!.toJson(), pref.toJson());
      expect(a.listFavorites(), isEmpty);
      expect(b.listConfigs(), isEmpty);
      expect(b.allHistory(), isEmpty);
    },
  );
  test('preferences null does not win and equal timestamps merge deterministically', () {
    const other = WebDavPreferences(
      enabled: true,
      textScale: 2,
      opacity: 1,
      updatedAt: 100,
    );
    final a = WebDavSyncDocument(preferences: pref),
        b = WebDavSyncDocument(preferences: other);
    expect(
      WebDavSyncEngine.mergeDocuments(a, b, selection: all).encode(),
      WebDavSyncEngine.mergeDocuments(b, a, selection: all).encode(),
    );
    expect(
      WebDavSyncEngine.mergeDocuments(
        WebDavSyncDocument.empty(),
        a,
        selection: all,
      ).preferences!.toJson(),
      pref.toJson(),
    );
    final second = WebDavSubscriptionItem(
      url: sub.url,
      name: 'Alternate',
      updatedAt: 100,
    );
    final c = WebDavSyncDocument(subscriptions: {sub.matchKey: sub}),
        d = WebDavSyncDocument(subscriptions: {second.matchKey: second});
    expect(
      WebDavSyncEngine.mergeDocuments(c, d, selection: all).encode(),
      WebDavSyncEngine.mergeDocuments(d, c, selection: all).encode(),
    );
  });
  test('declined preferences apply stays pending and cancellation callback is forwarded', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final prefs = Preferences()..accept = false;
    final journal = Journal();
    final remote = Remote(fullDocument());
    const selection = WebDavSyncSelection(
      history: false,
      favorites: false,
      preferences: true,
    );
    final result = await WebDavSyncCoordinator.sync(
      store: StorageWebDavSyncStore(
        db,
        selection: selection,
        preferencesStore: prefs,
        isCancelled: () => false,
      ),
      journalStore: journal,
      remote: remote,
      selection: selection,
    );
    expect(result.settledKeys, isEmpty);
    expect(journal.value.preferencesFingerprint, isNull);
    expect(journal.value.document.preferences!.toJson(), pref.toJson());
    expect(prefs.sawCancellation, true);
  });

  test('selection defaults, copies and old settings round trip', () {
    expect(const WebDavSyncSelection().toJson(), {
      'history': true,
      'favorites': true,
      'subscriptions': false,
      'preferences': false,
    });
    expect(
      WebDavSyncSelection.fromJson(null).toJson(),
      const WebDavSyncSelection().toJson(),
    );
    expect(WebDavSyncSelection.fromJson({'history': false}).history, false);
    expect(WebDavSyncSelection.fromJson({'history': 'false'}).history, true);
    expect(off.any, false);
    expect(off.copyWith(subscriptions: true).any, true);
    expect(WebDavSyncSelection.fromJson(all.toJson()).toJson(), all.toJson());
    expect(sub.sourceDigest, webDavSourceDigest(LocalSourceKey.of(sub.url)));
    expect(sub.matchKey, sub.sourceDigest);
  });
  test('v2 strict models, old v1 and old journal migrate', () {
    final raw = fullDocument().toJson();
    expect(raw['version'], 2);
    expect(
      WebDavSyncDocument.decode(jsonEncode(raw)).preferences!.textScale,
      1.5,
    );
    final v1 = Map<String, Object?>.from(raw)
      ..['version'] = 1
      ..remove('subscriptions')
      ..remove('preferences');
    final decoded = WebDavSyncDocument.decode(jsonEncode(v1));
    expect(decoded.subscriptions, isEmpty);
    expect(decoded.preferences, isNull);
    final oldJournal = {
      'format': webDavSyncDocumentFormat,
      'version': 1,
      'document': v1,
      'historyFingerprints': <String, String>{},
      'favoriteFingerprints': <String, String>{},
    };
    expect(WebDavSyncJournal.fromJson(oldJournal).toJson()['version'], 2);
    for (final version in [0, 3, 2.0, '2']) {
      expect(
        () =>
            WebDavSyncDocument.decode(jsonEncode({...raw, 'version': version})),
        throwsFormatException,
      );
    }
    for (final invalid in [
      {...pref.toJson(), 'textScale': 0.4},
      {...pref.toJson(), 'opacity': 1.1},
      {...pref.toJson(), 'opacity': double.nan},
      {...pref.toJson(), 'textScale': double.infinity},
      {...pref.toJson(), 'enabled': 1},
      {...pref.toJson(), 'updatedAt': 0},
      {...pref.toJson(), 'sourceUrl': 'https://private.example'},
    ]) {
      expect(() => WebDavPreferences.fromJson(invalid), throwsFormatException);
    }
    expect(
      () => WebDavSyncDocument.decode(
        jsonEncode({...raw}..remove('subscriptions')),
      ),
      throwsFormatException,
    );
    expect(
      () => WebDavSyncDocument.decode(jsonEncode({...raw, 'future': {}})),
      throwsFormatException,
    );
  });
  test(
    'all off leaves journal remote and preferences completely untouched',
    () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final journal = Journal();
      final remote = Remote(fullDocument());
      final prefs = Preferences();
      final result = await WebDavSyncCoordinator.sync(
        store: StorageWebDavSyncStore(
          db,
          selection: off,
          preferencesStore: prefs,
        ),
        journalStore: journal,
        remote: remote,
        selection: off,
      );
      expect(result.settledKeys, isEmpty);
      expect([
        journal.reads,
        journal.writes,
        remote.gets,
        remote.puts,
        prefs.reads,
        prefs.writes,
      ], everyElement(0));
    },
  );
  for (final scope in [
    'history',
    'favorites',
    'subscriptions',
    'preferences',
  ]) {
    test(
      'single selection $scope captures applies and settles only its scope',
      () async {
        final selection = WebDavSyncSelection.fromJson({
          ...off.toJson(),
          scope: true,
        });
        final db = AppDatabase.inMemory();
        addTearDown(db.dispose);
        db.saveConfig(
          name: 'Source',
          origin: sub.url,
          json: {},
          sourceKey: LocalSourceKey.of(sub.url),
        );
        final prefs = Preferences();
        final journal = Journal();
        final remote = Remote(fullDocument());
        final result = await WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(
            db,
            selection: selection,
            preferencesStore: prefs,
          ),
          journalStore: journal,
          remote: remote,
          selection: selection,
          nowMs: 200,
        );
        expect(result.after.history.length, selection.history ? 1 : 0);
        expect(result.after.favorites.length, selection.favorites ? 1 : 0);
        expect(
          result.after.subscriptions.length,
          selection.subscriptions ? 1 : 0,
        );
        expect(result.after.preferences != null, selection.preferences);
        expect(remote.document.history.keys, [history.matchKey]);
        expect(remote.document.favorites.keys, [favorite.matchKey]);
        expect(remote.document.subscriptions.keys, [sub.matchKey]);
        expect(remote.document.preferences!.enabled, false);
        final captured = WebDavSyncEngine.captureLocalChanges(
          journal: WebDavSyncJournal.empty(),
          snapshot: WebDavSyncSnapshot(
            history: [history],
            favorites: [favorite],
            subscriptions: [sub],
            preferences: pref,
          ),
          nowMs: 200,
          selection: selection,
        ).document;
        expect(captured.history.isNotEmpty, selection.history);
        expect(captured.favorites.isNotEmpty, selection.favorites);
        expect(captured.subscriptions.isNotEmpty, selection.subscriptions);
        expect(captured.preferences != null, selection.preferences);
      },
    );
  }
}
