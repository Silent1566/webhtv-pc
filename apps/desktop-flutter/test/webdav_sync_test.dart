import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

const String _digest =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
WebDavHistoryItem _history({
  String digest = _digest,
  String episode = 'raw-episode',
  int updatedAt = 100,
  int position = 10,
}) => WebDavHistoryItem(
  sourceDigest: digest,
  siteKey: 'site',
  vodId: 'vod',
  vodName: 'Show',
  flag: 'line',
  episodeName: 'E1',
  episodeId: episode,
  positionMs: position,
  durationMs: 1000,
  updatedAt: updatedAt,
);

class _MemoryStore implements WebDavSyncStore {
  _MemoryStore(this.value);
  WebDavSyncSnapshot value;
  @override
  Future<WebDavSyncSnapshot> snapshot() async => value;
  @override
  Future<WebDavApplyResult> apply(
    WebDavSyncDocument merged,
    WebDavSyncSnapshot before,
  ) async => WebDavApplyResult(after: value, settledKeys: const <String>{});
}

class _MemoryJournal implements WebDavSyncJournalStore {
  WebDavSyncJournal value = WebDavSyncJournal.empty();
  int writes = 0;
  @override
  Future<WebDavSyncJournal> read() async => value;
  @override
  Future<void> write(WebDavSyncJournal journal) async {
    value = journal;
    writes++;
  }
}

class _Remote implements WebDavRemote {
  _Remote(this.document, {this.exists = true, this.onGet});
  WebDavSyncDocument document;
  bool exists;
  void Function()? onGet;
  int puts = 0;
  @override
  Future<WebDavFetchedDocument> get() async {
    onGet?.call();
    return WebDavFetchedDocument(
      document: document,
      etag: 'v1',
      exists: exists,
    );
  }

  @override
  Future<bool> put(
    WebDavSyncDocument value,
    WebDavFetchedDocument fetched,
  ) async {
    puts++;
    document = value;
    exists = true;
    return true;
  }
}

void main() {
  test('episode digest is empty-safe, SHA256 and hex-idempotent; raw wire IDs rejected', () {
    expect(webDavEpisodeIdDigest(''), '');
    expect(
      webDavEpisodeIdDigest('abc'),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    final item = _history(episode: 'https://episode.example/1?token=private');
    final digest = webDavEpisodeIdDigest(item.episodeId);
    expect(webDavEpisodeIdDigest(digest.toUpperCase()), digest);
    final doc = WebDavSyncDocument(history: {item.matchKey: item});
    expect(doc.encode(), isNot(contains('token=private')));
    final raw = doc.toJson();
    ((raw['history'] as Map)[item.matchKey] as Map)['episodeId'] =
        item.episodeId;
    expect(
      () => WebDavSyncDocument.decode(jsonEncode(raw)),
      throwsFormatException,
    );
  });

  test('missing episode address survives document and journal round trip', () {
    final item = _history(episode: '');
    final document = WebDavSyncDocument(history: {item.matchKey: item});
    final decoded = WebDavSyncDocument.decode(document.encode());
    expect(decoded.history.keys, [item.matchKey]);
    expect(decoded.history.values.single.episodeId, isEmpty);
    final journal = WebDavSyncJournal(document: document);
    final restored = WebDavSyncJournal.fromJson(journal.toJson());
    expect(restored.document.history.values.single.episodeId, isEmpty);
  });

  group('WebDavSyncDocument', () {
    test('requires PC marker, complete containers, full identity, and positive timestamps', () {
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
          jsonEncode({'format': 'webhtv-pc-sync', 'version': 1, 'history': {}}),
        ),
        throwsFormatException,
      );
      final invalid = {
        'format': 'webhtv-pc-sync',
        'version': 1,
        'history': {
          'x': {
            'sourceDigest': _digest,
            'siteKey': 's',
            'vodId': 'v',
            'vodName': 'n',
            'flag': 'f',
            'episodeName': 'e',
            'episodeId': 'url',
            'positionMs': 0,
            'durationMs': 1,
            'updatedAt': 0,
          },
        },
        'favorites': {},
        'historyTombstones': {},
        'favoriteTombstones': {},
      };
      expect(
        () => WebDavSyncDocument.decode(jsonEncode(invalid)),
        throwsFormatException,
      );
    });
    test('same site/id/episode from two source digests remains distinct and stable', () {
      final a = _history();
      const other =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final b = _history(digest: other);
      final doc = WebDavSyncDocument(history: {a.matchKey: a, b.matchKey: b});
      final encoded = doc.encode();
      expect(WebDavSyncDocument.decode(encoded).history, hasLength(2));
      expect(encoded, isNot(contains('local|')));
    });
    test('invalid history entry is never silently dropped', () {
      final raw = {
        'format': 'webhtv-pc-sync',
        'version': 1,
        'history': {'bad': {}},
        'favorites': {},
        'historyTombstones': {},
        'favoriteTombstones': {},
      };
      expect(
        () => WebDavSyncDocument.decode(jsonEncode(raw)),
        throwsFormatException,
      );
    });
  });

  group('WebDavSyncEngine', () {
    test('initial empty snapshot does not delete remote data', () {
      final item = _history();
      final remote = WebDavSyncDocument(history: {item.matchKey: item});
      final merged = WebDavSyncEngine.mergeDocuments(
        WebDavSyncDocument.empty(),
        remote,
      );
      expect(merged.history, contains(item.matchKey));
    });
    test('tombstone at equal timestamp wins; greater update revives, deterministic equal LWW', () {
      final item = _history(updatedAt: 500);
      final deleted = WebDavSyncEngine.mergeDocuments(
        WebDavSyncDocument.empty(),
        WebDavSyncDocument(
          history: {item.matchKey: item},
          historyTombstones: {item.matchKey: 500},
        ),
      );
      expect(deleted.history, isEmpty);
      final revived = WebDavSyncEngine.mergeDocuments(
        WebDavSyncDocument.empty(),
        WebDavSyncDocument(
          history: {item.matchKey: _history(updatedAt: 501)},
          historyTombstones: {item.matchKey: 500},
        ),
      );
      expect(revived.history, hasLength(1));
      final first = _history(updatedAt: 700, position: 5);
      final second = _history(updatedAt: 700, position: 7);
      expect(
        WebDavSyncEngine.mergeDocuments(
          WebDavSyncDocument(history: {first.matchKey: first}),
          WebDavSyncDocument(history: {second.matchKey: second}),
        ).encode(),
        WebDavSyncEngine.mergeDocuments(
          WebDavSyncDocument(history: {second.matchKey: second}),
          WebDavSyncDocument(history: {first.matchKey: first}),
        ).encode(),
      );
    });
    test('retry capture retains original delete time and removed source stays unclaimed', () {
      final item = _history();
      final initial = WebDavSyncJournal(
        document: WebDavSyncDocument(history: {item.matchKey: item}),
        historyFingerprints: {item.matchKey: 'previous'},
      );
      final known = WebDavSyncSnapshot(knownHistorySourceDigests: {_digest});
      final first = WebDavSyncEngine.captureLocalChanges(
        journal: initial,
        snapshot: known,
        nowMs: 200,
      );
      final retry = WebDavSyncEngine.captureLocalChanges(
        journal: first,
        snapshot: known,
        nowMs: 999,
      );
      expect(first.document.historyTombstones[item.matchKey], 200);
      expect(retry.document.historyTombstones[item.matchKey], 200);
      final removedSource = WebDavSyncEngine.captureLocalChanges(
        journal: initial,
        snapshot: const WebDavSyncSnapshot(),
        nowMs: 300,
      );
      expect(removedSource.document.historyTombstones, isEmpty);
      expect(removedSource.document.history[item.matchKey], item);
    });
  });

  test('first sync creates a journal under missing parents', () async {
    final directory = await Directory.systemTemp.createTemp(
      'first-webdav-sync-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File.fromUri(
      directory.uri.resolve('missing/parent/journal.json'),
    );
    final journal = FileWebDavSyncJournalStore(file);
    final item = _history();
    final snapshot = WebDavSyncSnapshot(history: [item]);
    final remote = _Remote(WebDavSyncDocument.empty(), exists: false);
    final phases = <String>[];

    expect(await file.parent.exists(), isFalse);
    final result = await WebDavSyncCoordinator.sync(
      store: _MemoryStore(snapshot),
      journalStore: journal,
      remote: remote,
      nowMs: 300,
      onPhase: phases.add,
    );

    expect(result.after.history, [item]);
    expect(remote.puts, 1);
    expect(remote.document.history, contains(item.matchKey));
    expect((await journal.read()).document.history, contains(item.matchKey));
    expect(phases, [
      'snapshot',
      'journal_read',
      'journal_write',
      'fetch',
      'merge',
      'journal_write',
      'upload',
      'apply',
      'settle',
    ]);
  });

  test('cancel after remote GET keeps durable journal and does not apply local state', () async {
    final store = _MemoryStore(const WebDavSyncSnapshot());
    final journal = _MemoryJournal();
    var cancelled = false;
    final remote = _Remote(
      WebDavSyncDocument.empty(),
      exists: false,
      onGet: () => cancelled = true,
    );
    await expectLater(
      WebDavSyncCoordinator.sync(
        store: store,
        journalStore: journal,
        remote: remote,
        isCancelled: () => cancelled,
      ),
      throwsA(
        predicate<WebDavSyncException>((e) => e.code == 'SYNC_CANCELLED'),
      ),
    );
    expect(journal.writes, 1);
    expect(remote.puts, 0);
  });

  test(
    'onPhase reports fetch before cancel and ignores callback errors',
    () async {
      final store = _MemoryStore(const WebDavSyncSnapshot());
      final journal = _MemoryJournal();
      var cancelled = false;
      final remote = _Remote(
        WebDavSyncDocument.empty(),
        exists: false,
        onGet: () => cancelled = true,
      );
      final phases = <String>[];
      await expectLater(
        WebDavSyncCoordinator.sync(
          store: store,
          journalStore: journal,
          remote: remote,
          isCancelled: () => cancelled,
          onPhase: (phase) {
            phases.add(phase);
            throw StateError('ignore');
          },
        ),
        throwsA(
          predicate<WebDavSyncException>((e) => e.code == 'SYNC_CANCELLED'),
        ),
      );
      expect(phases, ['snapshot', 'journal_read', 'journal_write', 'fetch']);
    },
  );
}
