import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/core/webdav_v3_master.dart';
import 'package:webhtv_pc/core/webdav_v3_projection.dart';

const _actor = '123e4567-e89b-42d3-a456-426614174000';
const _remoteActor = '223e4567-e89b-42d3-a456-426614174000';
const _version = '323e4567-e89b-42d3-a456-426614174000';
const _object = '423e4567-e89b-42d3-a456-426614174000';
const _sourceId = '523e4567-e89b-42d3-a456-426614174000';
const _sourceUrl = 'https://catalog.example/vod.json';
const _rawEpisode = 'https://episode.example/play?id=7&token=remote-only';
String get _digest => webDavSourceDigest(LocalSourceKey.of(_sourceUrl));
WebDavHistoryItem _history({
  int updatedAt = 5000,
  int position = 1234,
  String episode = _rawEpisode,
}) => WebDavHistoryItem(
  sourceDigest: _digest,
  siteKey: 'site-a',
  vodId: 'movie-7',
  vodName: 'Example movie',
  flag: 'main',
  episodeName: 'Feature',
  episodeId: webDavEpisodeIdDigest(episode),
  positionMs: position,
  durationMs: 9876,
  updatedAt: updatedAt,
);
Map<String, Object?> _envelope() => {
  'kind': 'History',
  'row': <String, Object?>{
    'key': 'site-a@@@movie-7',
    'vodPic': '',
    'wallPic': '',
    'vodName': 'Example movie',
    'vodFlag': 'main',
    'vodRemarks': 'Feature',
    'episodeUrl': _rawEpisode,
    'revSort': true,
    'revPlay': false,
    'createTime': 4000,
    'opening': 12,
    'ending': 34,
    'position': 1200,
    'duration': 9876,
    'speed': 1.25,
    'scale': -1,
  },
  'source': <String, Object?>{
    'url': _sourceUrl,
    'type': 0,
    'syncIdentity': _sourceId,
    'syncAddressAliasesJson': '[]',
  },
  'cidSuffix': true,
};
WebDavV3Master _master(Uint8List bytes) => WebDavV3Master(
  generation: 1,
  entries: {
    WebDavV3Projection.identity(_envelope()): WebDavV3Entry(
      module: WebDavV3Module.history,
      versions: [
        WebDavV3Version(
          id: _version,
          clock: {_remoteActor: 2},
          object: _object,
          hash: sha256.convert(bytes).bytes,
          size: bytes.length,
          modifiedAt: 4000,
          file: false,
          inline: bytes,
        ),
      ],
    ),
  },
);
void main() {
  test('never exports raw or fabricated episode URLs for digest-only local histories', () {
    final item = _history();
    final favorite = WebDavFavoriteItem(
      kind: 'vod',
      siteKey: 'site-a',
      targetId: 'movie-7',
      title: 'Example movie',
      sourceDigest: _digest,
      updatedAt: 5100,
    );
    final projected = WebDavV3Projection.project(
      document: WebDavSyncDocument(
        history: {item.matchKey: item},
        favorites: {favorite.matchKey: favorite},
      ),
      base: WebDavV3Master(generation: 1),
      actorId: _actor,
      counter: 1,
      selection: const WebDavSyncSelection(),
      knownSourceUrls: {_digest: _sourceUrl},
    );
    expect(projected.master.entries.keys, hasLength(1));
    expect(projected.skippedHistory, 1);
    final version = projected.master.entries.values.single.versions.single;
    final envelope = jsonDecode(utf8.decode(version.inline!)) as Map;
    expect(envelope['kind'], 'Keep');
    expect(envelope['cidSuffix'], true);
    expect(envelope['source'], {
      'url': _sourceUrl,
      'type': 0,
      'syncIdentity': '',
      'syncAddressAliasesJson': '[]',
    });
    expect(version.clock, {_actor: 1});
    expect(version.deleted, false);
    expect(version.file, false);
    expect(utf8.decode(version.inline!), isNot(contains('remote-only')));
  });

  test('updates a verified matching History preserving playable URL and Android-only fields', () {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(_envelope())));
    final base = _master(bytes);
    final item = _history();
    final projected = WebDavV3Projection.project(
      document: WebDavSyncDocument(history: {item.matchKey: item}),
      base: base,
      actorId: _actor,
      counter: 3,
      selection: const WebDavSyncSelection(),
      knownSourceUrls: {_digest: _sourceUrl},
      payloads: {_version: bytes},
      observedClocks: {
        base.entries.keys.single: {_remoteActor: 2},
      },
    );
    expect(projected.skippedHistory, 0);
    final version = projected.master.entries.values.single.versions.single;
    final envelope = jsonDecode(utf8.decode(version.inline!)) as Map;
    final row = envelope['row'] as Map;
    expect(row['episodeUrl'], _rawEpisode);
    expect(row['opening'], 12);
    expect(row['ending'], 34);
    expect(row['revSort'], true);
    expect(row['speed'], 1.25);
    expect(row['scale'], -1);
    expect(row['position'], 1234);
    expect(row['createTime'], 5000);
    expect(version.clock, {_remoteActor: 2, _actor: 3});
    final decoded = WebDavV3Projection.read(projected.master, {
      version.id: version.inline!,
    });
    expect(
      decoded.document.history.values.single.episodeId,
      webDavEpisodeIdDigest(_rawEpisode),
    );
    expect(decoded.document.history.values.single.positionMs, 1234);
  });

  test('preserves unmappable histories and unselected opaque modules without a local event', () {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(_envelope())));
    final base = _master(bytes);
    final item = _history(episode: 'https://different.example/2');
    final projected = WebDavV3Projection.project(
      document: WebDavSyncDocument(history: {item.matchKey: item}),
      base: base,
      actorId: _actor,
      counter: 1,
      selection: const WebDavSyncSelection(),
      knownSourceUrls: {_digest: _sourceUrl},
      payloads: {_version: bytes},
    );
    expect(projected.master.entries, isEmpty);
    expect(projected.skippedHistory, 1);
    expect(base.entries.values.single.versions.single.inline, bytes);
  });

  test('safe VOD Config creation remains a non-activating candidate with exact columns', () {
    const subscription = WebDavSubscriptionItem(
      url: _sourceUrl,
      name: 'Catalog',
      updatedAt: 5200,
    );
    final projected = WebDavV3Projection.project(
      document: WebDavSyncDocument(
        subscriptions: {subscription.matchKey: subscription},
      ),
      base: WebDavV3Master(generation: 1),
      actorId: _actor,
      counter: 1,
      selection: const WebDavSyncSelection(
        history: false,
        favorites: false,
        subscriptions: true,
      ),
      knownSourceUrls: {_digest: _sourceUrl},
    );
    final envelope = jsonDecode(
      utf8.decode(
        projected.master.entries.values.single.versions.single.inline!,
      ),
    ) as Map;
    final row = envelope['row'] as Map;
    expect(row.keys.toSet(), {
      'type',
      'time',
      'url',
      'json',
      'name',
      'logo',
      'home',
      'parse',
      'syncIdentity',
      'syncAddressAliasesJson',
    });
    expect(row['time'], -9223372036854775808);
    expect(row['json'], isNull);
    expect(row['type'], 0);
  });

  test('only explicit source-wide clears export all events and exact incoming scope suppresses old history', () {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(_envelope())));
    final base = _master(bytes);
    final item = _history(updatedAt: 4000);
    final projected = WebDavV3Projection.project(
      document: WebDavSyncDocument(historyTombstones: {item.matchKey: 6000}),
      base: base,
      actorId: _actor,
      counter: 1,
      selection: const WebDavSyncSelection(),
      knownSourceUrls: {_digest: _sourceUrl},
      payloads: {_version: bytes},
      clearTimes: {_digest: 6000},
    );
    final event = projected.master.historyDeletes.values.single;
    expect(event.scope, 'all');
    expect(event.sourceId, _sourceId);
    expect(event.configType, 0);
    final fetched = WebDavV3Master(
      generation: 2,
      entries: base.entries,
      historyDeletes: projected.master.historyDeletes,
    );
    final read = WebDavV3Projection.read(fetched, {
      _version: bytes,
    }, local: WebDavSyncSnapshot(history: [item]));
    expect(read.document.history, isEmpty);
    expect(read.document.historyTombstones[item.matchKey], 6000);
    final noClear = WebDavV3Projection.project(
      document: WebDavSyncDocument(historyTombstones: {item.matchKey: 6000}),
      base: base,
      actorId: _actor,
      counter: 1,
      selection: const WebDavSyncSelection(),
      knownSourceUrls: {_digest: _sourceUrl},
      payloads: {_version: bytes},
    );
    expect(noClear.master.historyDeletes, isEmpty);
  });
}
