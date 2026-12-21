import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/core/webdav_v3_master.dart';
import 'package:webhtv_pc/core/webdav_v3_projection.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/services/webdav_v3_sync_service.dart';

void main() {
  test('plain v3 coordinator preserves opaque entries and converges without repeat PUT', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-v3-coordinator-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const sourceUrl = 'https://catalog.example/vod.json';
    final digest = webDavSourceDigest(LocalSourceKey.of(sourceUrl));
    final envelope = <String, Object?>{
      'kind': 'History',
      'row': <String, Object?>{
        'key': 'site-a@@@movie-7',
        'vodPic': null,
        'wallPic': null,
        'vodName': 'Movie',
        'vodFlag': 'main',
        'vodRemarks': 'Feature',
        'episodeUrl': 'https://episode.example/7?token=remote-only',
        'revSort': false,
        'revPlay': false,
        'createTime': 1000,
        'opening': 3,
        'ending': 4,
        'position': 10,
        'duration': 200,
        'speed': 1.5,
        'scale': -1,
      },
      'source': <String, Object?>{
        'url': sourceUrl,
        'type': 0,
        'syncIdentity': 'aaaa0000-0000-4000-8000-000000000000',
        'syncAddressAliasesJson': '[]',
      },
      'cidSuffix': true,
    };
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
    const actor = 'bbbb0000-0000-4000-8000-000000000000';
    final version = WebDavV3Version(
      id: 'cccc0000-0000-4000-8000-000000000000',
      clock: {actor: 1},
      object: 'dddd0000-0000-4000-8000-000000000000',
      hash: sha256.convert(bytes).bytes,
      size: bytes.length,
      modifiedAt: 1000,
      file: false,
      inline: bytes,
    );
    final key = WebDavV3Projection.identity(envelope);
    final remote = _Remote(
      WebDavV3Master(
        generation: 2,
        entries: {
          key: WebDavV3Entry(
            module: WebDavV3Module.history,
            versions: [version],
          ),
        },
      ),
    );
    final store = _Store(
      WebDavSyncSnapshot(
        history: [
          WebDavHistoryItem(
            sourceDigest: digest,
            siteKey: 'site-a',
            vodId: 'movie-7',
            vodName: 'Movie',
            flag: 'main',
            episodeName: 'Feature',
            episodeId: webDavEpisodeIdDigest(
              'https://episode.example/7?token=remote-only',
            ),
            positionMs: 20,
            durationMs: 200,
            updatedAt: 2000,
          ),
        ],
        knownHistorySourceUrls: {digest: sourceUrl},
      ),
    );
    final journal = File('${dir.path}/plain.json');
    // Android may add the first playable match after an earlier PC sync.
    final initiallyEmpty = _Remote(WebDavV3Master(generation: 1));
    final skipped = await WebDavV3SyncCoordinator.sync(
      store: store,
      journalFile: journal,
      remote: initiallyEmpty,
      encrypted: false,
    );
    expect(skipped.skippedHistory, 1);
    expect(initiallyEmpty.puts, 0);
    expect(store.current.history.single.positionMs, 20);
    final first = await WebDavV3SyncCoordinator.sync(
      store: store,
      journalFile: journal,
      remote: remote,
      encrypted: false,
    );
    expect(first.skippedHistory, 0);
    expect(remote.puts, 1);
    final updated = WebDavV3Projection.read(
      WebDavV3MasterCodec.decode(remote.master!),
      const {},
    ).document.history.values.single;
    expect(updated.positionMs, 20);
    expect(store.current.history.single.positionMs, 20);
    final saved = journal.readAsStringSync();
    expect(saved, isNot(contains('remote-only')));
    expect(saved, isNot(contains(sourceUrl)));
    final firstActor = (jsonDecode(saved) as Map)['actor'];
    await WebDavV3SyncCoordinator.sync(
      store: store,
      journalFile: journal,
      remote: remote,
      encrypted: false,
    );
    expect(remote.puts, 1);
    expect(
      (jsonDecode(journal.readAsStringSync()) as Map)['actor'],
      firstActor,
    );
    expect(
      WebDavV3MasterCodec.decode(remote.master!).entries[key]!.versions,
      hasLength(1),
    );
  });
  test('all-unselected v3 does not read journals or contact remote', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-v3-none-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = File('${dir.path}/blocked')
      ..writeAsStringSync('not a journal');
    final remote = _Remote(WebDavV3Master(generation: 1));
    final store = _Store(const WebDavSyncSnapshot());
    await WebDavV3SyncCoordinator.sync(
      store: store,
      journalFile: journal,
      remote: remote,
      encrypted: true,
      selection: const WebDavSyncSelection(
        history: false,
        favorites: false,
        subscriptions: false,
        preferences: false,
      ),
    );
    expect(remote.fetches, 0);
    expect(journal.readAsStringSync(), 'not a journal');
    expect(store.applies, 0);
  });
  test('encrypted v3 creates only sealed master and journal and wrong passphrase never applies', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-v3-encrypted-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final remote = _Remote.empty(namespace: 'dottyback-encrypted-v3');
    final store = _Store(
      const WebDavSyncSnapshot(
        subscriptions: [
          WebDavSubscriptionItem(
            url: 'https://catalog.example/new.json',
            name: 'Candidate',
            updatedAt: 1000,
          ),
        ],
      ),
    );
    final journal = File('${dir.path}/encrypted.bin');
    await WebDavV3SyncCoordinator.sync(
      store: store,
      journalFile: journal,
      remote: remote,
      encrypted: true,
      passphrase: 'interop passphrase',
    );
    expect(remote.master!.take(4), [0x57, 0x44, 0x45, 1]);
    expect(journal.readAsBytesSync().take(4), [0x57, 0x44, 0x45, 1]);
    final puts = remote.puts;
    final applies = store.applies;
    final saved = journal.readAsBytesSync();
    await expectLater(
      WebDavV3SyncCoordinator.sync(
        store: store,
        journalFile: journal,
        remote: remote,
        encrypted: true,
        passphrase: 'wrong passphrase',
      ),
      throwsA(isA<WebDavSyncException>()),
    );
    expect(remote.puts, puts);
    expect(store.applies, applies);
    expect(journal.readAsBytesSync(), saved);
    expect(remote.namespaces.toSet(), {'dottyback-encrypted-v3'});
  }, timeout: const Timeout(Duration(minutes: 3)));
  test('invalid fetched bundle fails before database apply and journal acknowledgement', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-v3-bundle-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final bytes = Uint8List.fromList(utf8.encode('{"bad":true}'));
    const id = '11111111-1111-4111-8111-111111111111',
        object = '22222222-2222-4222-8222-222222222222',
        actor = '33333333-3333-4333-8333-333333333333';
    final remote = _Remote(
      WebDavV3Master(
        generation: 1,
        entries: {
          'db/history/item': WebDavV3Entry(
            module: WebDavV3Module.history,
            versions: [
              WebDavV3Version(
                id: id,
                clock: {actor: 1},
                object: object,
                hash: sha256.convert(bytes).bytes,
                size: bytes.length,
                modifiedAt: 1000,
                file: false,
              ),
            ],
          ),
        },
        packages: {
          object: WebDavV3Package(
            id: object,
            module: WebDavV3Module.history,
            hash: sha256.convert(bytes).bytes,
            size: bytes.length,
            members: {id},
          ),
        },
      ),
    );
    remote.objects[object] = Uint8List.fromList([1, 2, 3]);
    final store = _Store(const WebDavSyncSnapshot());
    final journal = File('${dir.path}/journal.json');
    await expectLater(
      WebDavV3SyncCoordinator.sync(
        store: store,
        journalFile: journal,
        remote: remote,
        encrypted: false,
      ),
      throwsA(isA<WebDavSyncException>()),
    );
    expect(store.applies, 0);
    expect(remote.puts, 0);
    expect(
      (jsonDecode(journal.readAsStringSync()) as Map)['fingerprints'],
      isEmpty,
    );
  });
  test('malformed journal is rejected before remote access or apply', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-v3-journal-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = File('${dir.path}/journal.json')
      ..writeAsStringSync(
        jsonEncode({
          'format': 'webhtv-webdav-v3-journal',
          'version': 1,
          'namespace': 'dottyback-plain-v3',
          'actor': '11111111-1111-4111-8111-111111111111',
          'counter': 0,
          'generation': 0,
          'fingerprints': {'h:x': 42},
          'clocks': {},
        }),
      );
    final remote = _Remote.empty();
    final store = _Store(const WebDavSyncSnapshot());
    await expectLater(
      WebDavV3SyncCoordinator.sync(
        store: store,
        journalFile: journal,
        remote: remote,
        encrypted: false,
      ),
      throwsA(isA<WebDavSyncException>()),
    );
    expect(remote.fetches, 0);
    expect(store.applies, 0);
  });

  test('CAS retries reread peers and preserve their opaque entries', () async {
    final remote = _Remote.empty();
    remote.failFirstCas = true;
    final entry = WebDavV3Entry(
      module: WebDavV3Module.config,
      versions: [
        WebDavV3Version(
          id: '11111111-1111-4111-8111-111111111111',
          clock: {'22222222-2222-4222-8222-222222222222': 1},
          object: null,
          hash: null,
          size: 0,
          modifiedAt: 1,
          file: false,
        ),
      ],
    );
    final result =
        await WebDavV3Engine(
          remote: remote,
          namespace: 'dottyback-plain-v3',
          actorId: '22222222-2222-4222-8222-222222222222',
        ).publish(
          WebDavV3Master(generation: 1, entries: {'db/config/item': entry}),
        );
    expect(remote.casAttempts, 2);
    expect(result.entries.keys, contains('pref/random/peer'));
    expect(result.entries.keys, contains('db/config/item'));
  });
}

class _Remote implements WebDavV3Remote {
  _Remote(WebDavV3Master initial)
    : master = WebDavV3MasterCodec.encode(initial);
  _Remote.empty({this.namespace = 'dottyback-plain-v3'});
  String namespace = 'dottyback-plain-v3';
  final namespaces = <String>[];
  int fetches = 0, casAttempts = 0;
  bool failFirstCas = false;
  Uint8List? master;
  int revision = 1;
  int puts = 0;
  final objects = <String, Uint8List>{};
  @override
  Future<WebDavV3FetchedMaster> fetchMaster(
    String namespace, {
    required int maxBytes,
  }) async {
    expect(namespace, this.namespace);
    namespaces.add(namespace);
    fetches++;
    return WebDavV3FetchedMaster(
      bytes: master,
      etag: '"$revision"',
      exists: master != null,
    );
  }

  @override
  Future<Uint8List?> fetchObject(
    String objectId, {
    required int maxBytes,
  }) async => objects[objectId];
  @override
  Future<bool> putImmutableObject(
    String objectId,
    Uint8List bytes, {
    required int maxBytes,
  }) async {
    if (objects.containsKey(objectId)) return false;
    objects[objectId] = bytes;
    return true;
  }

  @override
  Future<bool> publishMaster(
    String namespace,
    Uint8List bytes,
    WebDavV3FetchedMaster current, {
    required int maxBytes,
  }) async {
    casAttempts++;
    if (failFirstCas && casAttempts == 1) {
      master = WebDavV3MasterCodec.encode(
        WebDavV3Master(
          generation: 2,
          entries: {
            'pref/random/peer': WebDavV3Entry(
              module: WebDavV3Module.settings,
              versions: [
                WebDavV3Version(
                  id: '44444444-4444-4444-8444-444444444444',
                  clock: {'55555555-5555-4555-8555-555555555555': 1},
                  object: null,
                  hash: null,
                  size: 0,
                  modifiedAt: 1,
                  file: false,
                ),
              ],
            ),
          },
        ),
      );
      revision++;
      return false;
    }
    if (current.etag != '"$revision"') return false;
    master = bytes;
    revision++;
    puts++;
    return true;
  }
}

class _Store implements WebDavSyncStore {
  _Store(this.current);
  WebDavSyncSnapshot current;
  int applies = 0;
  @override
  Future<WebDavSyncSnapshot> snapshot() async => current;
  @override
  Future<WebDavApplyResult> apply(
    WebDavSyncDocument merged,
    WebDavSyncSnapshot before,
  ) async {
    applies++;
    current = WebDavSyncSnapshot(
      history: merged.history.values.toList(),
      favorites: merged.favorites.values.toList(),
      subscriptions: merged.subscriptions.values.toList(),
      historyDeletions: merged.historyTombstones,
      knownHistorySourceUrls: before.knownHistorySourceUrls,
    );
    return WebDavApplyResult(
      after: current,
      settledKeys: {
        for (final key in merged.history.keys) 'h:$key',
        for (final key in merged.favorites.keys) 'f:$key',
        for (final key in merged.subscriptions.keys) 's:$key',
      },
    );
  }
}
