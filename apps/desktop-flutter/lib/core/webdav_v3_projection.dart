import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'source_key.dart';
import 'webdav_sync.dart';
import 'webdav_v3_master.dart';

/// A deliberately narrow Android adapter. Unknown records are never rewritten.
/// History exports require a verified existing playable Android row; PC episode
/// digests are identifiers, not playback URLs.
abstract final class WebDavV3Projection {
  static const _historyColumns = <String>{
    'key',
    'vodPic',
    'wallPic',
    'vodName',
    'vodFlag',
    'vodRemarks',
    'episodeUrl',
    'revSort',
    'revPlay',
    'createTime',
    'opening',
    'ending',
    'position',
    'duration',
    'speed',
    'scale',
  };
  static const _keepColumns = <String>{
    'key',
    'siteName',
    'vodName',
    'vodPic',
    'createTime',
    'type',
  };
  static const _configColumns = <String>{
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
  };

  static String identity(Map<String, Object?> envelope) {
    final kind = envelope['kind'] as String;
    final row = envelope['row'] as Map;
    final source = envelope['source'] as Map?;
    final parts = <Object?>[kind];
    if (source != null) {
      final id = source['syncIdentity'];
      parts.add(<String, Object?>{
        'type': source['type'],
        'identity': id is String && id.isNotEmpty ? id : source['url'],
      });
    }
    switch (kind) {
      case 'Config':
        final id = row['syncIdentity'];
        parts.add(id is String && id.isNotEmpty ? id : row['url']);
        parts.add(row['type']);
      case 'History':
        parts.add(row['key']);
      case 'Keep':
        parts.add(row['key']);
        parts.add(row['type']);
      default:
        throw const FormatException('Unmapped Android record');
    }
    return 'db/${kind.toLowerCase()}/${sha256.convert(utf8.encode(jsonEncode(parts)))}';
  }

  static WebDavV3ProjectionRead read(
    WebDavV3Master master,
    Map<String, Uint8List> payloads, {
    WebDavSyncSnapshot local = const WebDavSyncSnapshot(),
  }) {
    final records = <String, WebDavV3PortableRecord>{};
    final history = <String, WebDavHistoryItem>{};
    final favorites = <String, WebDavFavoriteItem>{};
    final subscriptions = <String, WebDavSubscriptionItem>{};
    final sourceIds = <String, Set<String>>{};
    var skipped = 0;
    for (final entry in master.entries.entries) {
      if (entry.value.versions.length != 1) continue;
      final version = entry.value.versions.single;
      if (version.deleted || version.file) continue;
      final data = version.inline ?? payloads[version.id];
      if (data == null) continue;
      final record = _decode(entry.key, entry.value.module, version, data);
      if (record == null) {
        if (entry.value.module == WebDavV3Module.history ||
            entry.value.module == WebDavV3Module.keep ||
            entry.value.module == WebDavV3Module.config) {
          skipped++;
        }
        continue;
      }
      records[entry.key] = record;
      final sourceId = record.sourceId;
      if (_isUuid(sourceId)) {
        (sourceIds[record.sourceDigest] ??= <String>{}).add(sourceId);
      }
      if (record.history case final item?) {
        final old = history[item.matchKey];
        if (old == null || item.updatedAt > old.updatedAt) {
          history[item.matchKey] = item;
        }
      }
      if (record.favorite case final item?) {
        final old = favorites[item.matchKey];
        if (old == null || item.updatedAt > old.updatedAt) {
          favorites[item.matchKey] = item;
        }
      }
      if (record.subscription case final item?) {
        final old = subscriptions[item.matchKey];
        if (old == null || item.updatedAt > old.updatedAt) {
          subscriptions[item.matchKey] = item;
        }
      }
    }
    final tombstones = <String, int>{};
    for (final item in [...history.values, ...local.history]) {
      final ids = sourceIds[item.sourceDigest];
      if (ids == null || ids.length != 1) continue;
      for (final event in master.historyDeletes.values) {
        if (event.configType != 0 ||
            event.sourceId != ids.single ||
            event.deletedAt < item.updatedAt) {
          continue;
        }
        final matches = switch (event.scope) {
          'all' => true,
          'site' => event.siteKey.isNotEmpty && event.siteKey == item.siteKey,
          'item' =>
            (event.siteKey.isNotEmpty &&
                    event.vodId.isNotEmpty &&
                    event.siteKey == item.siteKey &&
                    event.vodId == item.vodId) ||
                event.historyKey == '${item.siteKey}@@@${item.vodId}',
          _ => false,
        };
        if (matches) {
          tombstones[item.matchKey] = max(
            tombstones[item.matchKey] ?? 0,
            event.deletedAt,
          );
        }
      }
    }
    for (final tomb in tombstones.entries) {
      if ((history[tomb.key]?.updatedAt ?? 0) <= tomb.value) {
        history.remove(tomb.key);
      }
    }
    return WebDavV3ProjectionRead(
      document: WebDavSyncDocument(
        history: history,
        favorites: favorites,
        subscriptions: subscriptions,
        historyTombstones: tombstones,
      ),
      records: records,
      sourceIds: sourceIds,
      skippedRecords: skipped,
    );
  }

  static WebDavV3ProjectedMaster project({
    required WebDavSyncDocument document,
    required WebDavV3Master base,
    required String actorId,
    required int counter,
    required WebDavSyncSelection selection,
    required Map<String, String> knownSourceUrls,
    Map<String, Uint8List> payloads = const {},
    Map<String, Map<String, int>> observedClocks = const {},
    Map<String, int> clearTimes = const {},
  }) {
    final view = read(base, payloads);
    final entries = <String, WebDavV3Entry>{};
    final members = <String, Uint8List>{};
    final events = <String, WebDavV3HistoryDeletion>{};
    var skippedHistory = 0, skippedFavorites = 0, skippedSubscriptions = 0;
    void emit(
      Map<String, Object?> envelope,
      WebDavV3Module module,
      int modifiedAt,
    ) {
      final key = identity(envelope);
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
      final hash = cryptoHash(bytes);
      final old = base.entries[key];
      if (old != null && old.module != module) return;
      if (old != null &&
          old.versions.any((v) => !v.deleted && _equal(v.hash!, hash))) {
        return;
      }
      if (bytes.length > webDavV3MaxDataBytes) return;
      final clock = Map<String, int>.from(
        observedClocks[key] ?? const <String, int>{},
      );
      final own =
          old?.versions.fold<int>(
            0,
            (value, v) => max(value, v.clock[actorId] ?? 0),
          ) ??
          0;
      clock[actorId] = max(counter, own + 1);
      final id = _uuid();
      final inline = bytes.length <= webDavV3MaxInlineBytes ? bytes : null;
      entries[key] = WebDavV3Entry(
        module: module,
        versions: [
          WebDavV3Version(
            id: id,
            clock: clock,
            object: _uuid(),
            hash: hash,
            size: bytes.length,
            modifiedAt: modifiedAt,
            file: false,
            inline: inline,
          ),
        ],
      );
      if (inline == null) members[id] = bytes;
    }

    if (selection.history) {
      for (final item in document.history.values) {
        final url = knownSourceUrls[item.sourceDigest];
        if (url == null || !isSafeWebDavSubscriptionUrl(url)) {
          skippedHistory++;
          continue;
        }
        final matches = view.records.values
            .where(
              (r) => r.history?.matchKey == item.matchKey && r.sourceUrl == url,
            )
            .toList();
        if (matches.length != 1) {
          skippedHistory++;
          continue;
        }
        final record = matches.single;
        final remote = record.history!;
        if (item.updatedAt <= remote.updatedAt) continue;
        final envelope = _copy(record.envelope);
        final row = envelope['row'] as Map<String, Object?>;
        row['vodName'] = item.vodName;
        row['vodFlag'] = item.flag;
        row['vodRemarks'] = item.episodeName;
        row['createTime'] = item.updatedAt;
        row['position'] = item.positionMs;
        row['duration'] = item.durationMs;
        // episodeUrl, source identity, offsets, artwork, ordering, speed and scale
        // remain exactly as the verified Android row supplied them.
        emit(envelope, WebDavV3Module.history, item.updatedAt);
      }
      for (final clear in clearTimes.entries) {
        final url = knownSourceUrls[clear.key];
        final ids = view.sourceIds[clear.key];
        if (url == null ||
            !isSafeWebDavSubscriptionUrl(url) ||
            ids == null ||
            ids.length != 1 ||
            clear.value <= 0) {
          continue;
        }
        if (base.historyDeletes.values.any(
          (e) =>
              e.sourceId == ids.single &&
              e.configType == 0 &&
              e.scope == 'all' &&
              e.deletedAt >= clear.value,
        )) {
          continue;
        }
        final id = _uuid();
        events[id] = WebDavV3HistoryDeletion(
          id: id,
          sourceId: ids.single,
          configType: 0,
          scope: 'all',
          historyKey: '',
          siteKey: '',
          vodId: '',
          deletedAt: clear.value,
        );
      }
    }
    if (selection.favorites) {
      for (final item in document.favorites.values) {
        if (item.kind != 'vod') continue;
        final url = knownSourceUrls[item.sourceDigest];
        if (url == null ||
            !isSafeWebDavSubscriptionUrl(url) ||
            !_identifier(item.siteKey) ||
            !_identifier(item.targetId) ||
            item.title.trim().isEmpty) {
          skippedFavorites++;
          continue;
        }
        final matches = view.records.values
            .where(
              (r) =>
                  r.favorite?.matchKey == item.matchKey && r.sourceUrl == url,
            )
            .toList();
        if (matches.length > 1) {
          skippedFavorites++;
          continue;
        }
        Map<String, Object?> envelope;
        if (matches.isNotEmpty) {
          final old = matches.single;
          if (item.updatedAt <= old.favorite!.updatedAt) continue;
          envelope = _copy(old.envelope);
          final row = envelope['row'] as Map<String, Object?>;
          row['vodName'] = item.title;
          row['createTime'] = item.updatedAt;
        } else {
          final source = _knownSource(view, item.sourceDigest, url);
          if (source == null) {
            skippedFavorites++;
            continue;
          }
          envelope = {
            'kind': 'Keep',
            'row': <String, Object?>{
              'key': '${item.siteKey}@@@${item.targetId}',
              'siteName': item.siteKey,
              'vodName': item.title,
              'vodPic': null,
              'createTime': item.updatedAt,
              'type': 0,
            },
            'source': source,
            'cidSuffix': true,
          };
        }
        emit(envelope, WebDavV3Module.keep, item.updatedAt);
      }
    }
    if (selection.subscriptions) {
      for (final item in document.subscriptions.values) {
        if (!isSafeWebDavSubscriptionUrl(item.url) ||
            item.name.trim().isEmpty) {
          skippedSubscriptions++;
          continue;
        }
        final matches = view.records.values
            .where((r) => r.subscription?.sourceDigest == item.sourceDigest)
            .toList();
        if (matches.length > 1) {
          skippedSubscriptions++;
          continue;
        }
        // A real Android Config contains caches/settings that PC cannot own.
        // Preserve it. New addresses are explicit, non-activating candidates.
        if (matches.isNotEmpty) continue;
        emit(
          {
            'kind': 'Config',
            'row': <String, Object?>{
              'type': 0,
              'time': -9223372036854775808,
              'url': item.url,
              'json': null,
              'name': item.name,
              'logo': null,
              'home': null,
              'parse': null,
              'syncIdentity': '',
              'syncAddressAliasesJson': '[]',
            },
          },
          WebDavV3Module.config,
          item.updatedAt,
        );
      }
    }
    return WebDavV3ProjectedMaster(
      WebDavV3Master(
        generation: base.generation,
        entries: entries,
        historyDeletes: events,
      ),
      members,
      skippedHistory: skippedHistory,
      skippedFavorites: skippedFavorites,
      skippedSubscriptions: skippedSubscriptions,
    );
  }

  static Map<String, Object?>? _knownSource(
    WebDavV3ProjectionRead view,
    String digest,
    String url,
  ) {
    final sources = view.records.values
        .where((r) => r.sourceDigest == digest && r.sourceUrl == url)
        .map(
          (r) => r.envelope['kind'] == 'Config'
              ? _sourceFromConfig(r.envelope['row'] as Map<String, Object?>)
              : r.envelope['source'] as Map<String, Object?>,
        )
        .toList();
    if (sources.isEmpty) {
      return {
        'url': url,
        'type': 0,
        'syncIdentity': '',
        'syncAddressAliasesJson': '[]',
      };
    }
    final identities = sources.map((s) => s['syncIdentity'] ?? '').toSet();
    if (identities.length != 1) return null;
    return Map<String, Object?>.from(sources.first);
  }

  static Map<String, Object?> _sourceFromConfig(Map<String, Object?> row) => {
    for (final key in const [
      'url',
      'type',
      'syncIdentity',
      'syncAddressAliasesJson',
    ])
      key: row[key],
  };

  static WebDavV3PortableRecord? _decode(
    String key,
    WebDavV3Module module,
    WebDavV3Version version,
    Uint8List bytes,
  ) {
    try {
      if (bytes.length != version.size ||
          !_equal(cryptoHash(bytes), version.hash!) ||
          bytes.length > webDavV3MaxDataBytes) {
        return null;
      }
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is! Map ||
          raw.keys.any(
            (k) => !const {'kind', 'row', 'source', 'cidSuffix'}.contains(k),
          ) ||
          raw['cidSuffix'] != null && raw['cidSuffix'] is! bool) {
        return null;
      }
      final envelope = Map<String, Object?>.from(raw);
      final kind = envelope['kind'];
      final value = envelope['row'];
      if ((kind == 'History' || kind == 'Keep') &&
          envelope['cidSuffix'] != true) {
        return null;
      }
      if (kind == 'Config' && envelope.containsKey('cidSuffix')) return null;
      if (value is! Map) return null;
      final row = Map<String, Object?>.from(value);
      envelope['row'] = row;
      final expectedModule = switch (kind) {
        'History' => WebDavV3Module.history,
        'Keep' => WebDavV3Module.keep,
        'Config' => WebDavV3Module.config,
        _ => null,
      };
      if (expectedModule != module) return null;
      final columns = kind == 'History'
          ? _historyColumns
          : kind == 'Keep'
          ? _keepColumns
          : _configColumns;
      if (row.length != columns.length ||
          row.keys.any((k) => !columns.contains(k))) {
        return null;
      }
      Map<String, Object?>? source;
      if (kind == 'Config') {
        if (envelope.containsKey('source')) return null;
        source = _sourceFromConfig(row);
      } else {
        final rawSource = envelope['source'];
        if (rawSource is! Map) return null;
        source = Map<String, Object?>.from(rawSource);
        envelope['source'] = source;
      }
      if (!_safeSource(source) || identity(envelope) != key) return null;
      final url = source['url'] as String;
      final digest = webDavSourceDigest(LocalSourceKey.of(url));
      final sourceId = source['syncIdentity'] as String? ?? '';
      if (kind == 'Config') {
        final name = row['name'];
        final time = row['time'];
        if (name is! String || name.trim().isEmpty || time is! int) return null;
        return WebDavV3PortableRecord(
          key,
          version,
          envelope,
          url,
          digest,
          sourceId,
          subscription: WebDavSubscriptionItem(
            url: url,
            name: name,
            updatedAt: max(version.modifiedAt, 1),
          ),
        );
      }
      final portableKey = row['key'];
      final title = row['vodName'];
      final time = row['createTime'];
      if (portableKey is! String ||
          title is! String ||
          title.trim().isEmpty ||
          time is! int ||
          time <= 0) {
        return null;
      }
      final parts = portableKey.split('@@@');
      if (parts.length != 2 || !parts.every(_identifier)) return null;
      if (kind == 'Keep') {
        if (row['type'] != 0 || row['type'] is! int) return null;
        return WebDavV3PortableRecord(
          key,
          version,
          envelope,
          url,
          digest,
          sourceId,
          favorite: WebDavFavoriteItem(
            kind: 'vod',
            siteKey: parts[0],
            targetId: parts[1],
            title: title,
            sourceDigest: digest,
            vodPic: _safePoster(row['vodPic']),
            updatedAt: time,
          ),
        );
      }
      final episode = row['episodeUrl'];
      final flag = row['vodFlag'];
      final remarks = row['vodRemarks'];
      final position = row['position'];
      final duration = row['duration'];
      if (episode is! String ||
          episode.trim().isEmpty ||
          RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(episode) ||
          flag is! String ||
          remarks is! String ||
          position is! int ||
          position < 0 ||
          duration is! int ||
          duration < 0) {
        return null;
      }
      return WebDavV3PortableRecord(
        key,
        version,
        envelope,
        url,
        digest,
        sourceId,
        history: WebDavHistoryItem(
          sourceDigest: digest,
          siteKey: parts[0],
          vodId: parts[1],
          vodName: title,
          vodPic: _safePoster(row['vodPic']),
          flag: flag,
          episodeName: remarks,
          episodeId: webDavEpisodeIdDigest(episode),
          positionMs: position,
          durationMs: duration,
          updatedAt: time,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  static bool _safeSource(Map<String, Object?> source) {
    if (source.length != 4 ||
        source.keys.any(
          (k) => !const {
            'url',
            'type',
            'syncIdentity',
            'syncAddressAliasesJson',
          }.contains(k),
        ) ||
        source['type'] != 0 ||
        source['type'] is! int) {
      return false;
    }
    final url = source['url'];
    final id = source['syncIdentity'];
    final aliases = source['syncAddressAliasesJson'];
    if (url is! String ||
        !isSafeWebDavSubscriptionUrl(url) ||
        id != null && (id is! String || id.isNotEmpty && !_isUuid(id)) ||
        aliases is! String) {
      return false;
    }
    try {
      final list = jsonDecode(aliases);
      return list is List &&
          list.every((v) => v is String && isSafeWebDavSubscriptionUrl(v));
    } catch (_) {
      return false;
    }
  }

  static String _safePoster(Object? value) =>
      value is String && isSafeWebDavSubscriptionUrl(value) ? value : '';
  static bool _identifier(String value) =>
      value.isNotEmpty &&
      !value.contains('@@@') &&
      value.length <= 2048 &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);
  static bool _isUuid(String value) =>
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
          .hasMatch(value);
  static Map<String, Object?> _copy(Map<String, Object?> source) =>
      Map<String, Object?>.from(jsonDecode(jsonEncode(source)) as Map);
  static bool _equal(List<int> a, List<int> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);
  static String _uuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}

class WebDavV3PortableRecord {
  const WebDavV3PortableRecord(
    this.key,
    this.version,
    this.envelope,
    this.sourceUrl,
    this.sourceDigest,
    this.sourceId, {
    this.history,
    this.favorite,
    this.subscription,
  });
  final String key, sourceUrl, sourceDigest, sourceId;
  final WebDavV3Version version;
  final Map<String, Object?> envelope;
  final WebDavHistoryItem? history;
  final WebDavFavoriteItem? favorite;
  final WebDavSubscriptionItem? subscription;
}

class WebDavV3ProjectionRead {
  const WebDavV3ProjectionRead({
    required this.document,
    required this.records,
    required this.sourceIds,
    required this.skippedRecords,
  });
  final WebDavSyncDocument document;
  final Map<String, WebDavV3PortableRecord> records;
  final Map<String, Set<String>> sourceIds;
  final int skippedRecords;
}

class WebDavV3ProjectedMaster {
  const WebDavV3ProjectedMaster(
    this.master,
    this.packageMembers, {
    this.skippedHistory = 0,
    this.skippedFavorites = 0,
    this.skippedSubscriptions = 0,
  });
  final WebDavV3Master master;
  final Map<String, Uint8List> packageMembers;
  final int skippedHistory, skippedFavorites, skippedSubscriptions;
}
