/// Android portable History/Keep projection. No network, storage or raw URL echo.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'lan_mesh.dart';
import 'webdav_sync.dart'
    show isSafeWebDavSubscriptionUrl, webDavEpisodeIdDigest;

const meshMaxRecordBytes = 4 * 1024 * 1024;
const meshMaxItems = 24000;
const meshMaxActors = 32;
const meshMaxCounter = 0x7fffffffffffffff;

/// Public subscriptions only. Even innocuous query parameters are local-only.
bool isSafeMeshSourceUrl(String value) {
  try {
    if (!isSafeWebDavSubscriptionUrl(value) ||
        RegExp(r'[\x00-\x20\x7f\\]').hasMatch(value)) {
      return false;
    }
    final uri = Uri.parse(value);
    if (uri.hasQuery || uri.hasFragment) return false;
    final decoded = Uri.decodeComponent(value);
    if (RegExp(r'[\x00-\x1f\x7f\\]').hasMatch(decoded)) return false;
    final decodedUri = Uri.parse(decoded);
    if (decodedUri.hasQuery ||
        decodedUri.hasFragment ||
        decodedUri.userInfo.isNotEmpty ||
        decodedUri.scheme != uri.scheme ||
        decodedUri.host != uri.host) {
      return false;
    }
    final path = decodedUri.path.toLowerCase().replaceAll(RegExp(r'/+'), '/');
    if (const [
      '/home/',
      '/users/',
      '/private/',
      '/var/',
      '/tmp/',
      '/mnt/',
    ].any(path.startsWith)) {
      return false;
    }
    return true;
  } catch (_) {
    return false;
  }
}

bool isSafeMeshIdentifier(String value) =>
    value.isNotEmpty &&
    value.length <= 512 &&
    RegExp(
      r'^[A-Za-z0-9_.\u00c0-\u02ff\u0370-\u052f\u3040-\u30ff\u3400-\u9fff-]+$',
    ).hasMatch(value);

bool _safeText(String value, {int limit = 512, bool empty = true}) =>
    value.length <= limit &&
    (value.isEmpty
        ? empty
        : value.trim().isNotEmpty &&
              RegExp(
                r'^[A-Za-z0-9_. ()（）!?，。！？、,‘’“”—\u00c0-\u02ff\u0370-\u052f\u3040-\u30ff\u3400-\u9fff-]+$',
              ).hasMatch(value));

bool _keys(Map map, Set<String> allowed) =>
    map.length == allowed.length && map.keys.every(allowed.contains);

class MeshSource {
  const MeshSource._(this.url, this.identity, this.aliases);
  factory MeshSource.local(String url) {
    if (!isSafeMeshSourceUrl(url)) {
      throw const MeshException('当前来源不支持安全的局域网互通');
    }
    return MeshSource._(url, '', const []);
  }

  final String url, identity;
  final List<String> aliases;
  Set<String> get addresses => {url, ...aliases};
  bool matchesAddress(String value) => addresses.contains(value);
  String get stableIdentity => identity.isEmpty ? url : identity;

  Map<String, Object?> toJson() => {
    'url': url,
    'type': 0,
    'syncIdentity': identity.isEmpty ? null : identity,
    'syncAddressAliasesJson': jsonEncode(aliases),
  };

  static MeshSource? tryFromJson(Object? value) {
    try {
      if (value is! Map ||
          !_keys(value, {
            'url',
            'type',
            'syncIdentity',
            'syncAddressAliasesJson',
          }) ||
          value['type'] != 0 ||
          value['type'] is! int) {
        return null;
      }
      final url = value['url'];
      final identity = value['syncIdentity'];
      final aliasesText = value['syncAddressAliasesJson'];
      if (url is! String ||
          !isSafeMeshSourceUrl(url) ||
          identity != null &&
              (identity is! String ||
                  identity.isNotEmpty && !isMeshId(identity)) ||
          aliasesText is! String ||
          aliasesText.length > 65536) {
        return null;
      }
      final aliases = jsonDecode(aliasesText);
      if (aliases is! List ||
          aliases.length > 32 ||
          aliases.any((v) => v is! String || !isSafeMeshSourceUrl(v))) {
        return null;
      }
      return MeshSource._(
        url,
        identity as String? ?? '',
        List<String>.unmodifiable(aliases.cast<String>().toSet()),
      );
    } catch (_) {
      return null;
    }
  }
}

const _historyColumns = {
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
const _keepColumns = {
  'key',
  'siteName',
  'vodName',
  'vodPic',
  'createTime',
  'type',
};

/// Only this typed, positive-whitelist projection can be written to the PC DB.
class MeshRecord {
  MeshRecord._({
    required this.module,
    required this.source,
    required this.siteKey,
    required this.vodId,
    required this.vodName,
    required this.updatedAt,
    this.flag = '',
    this.episodeName = '',
    this.episodeId = '',
    this.positionMs = 0,
    this.durationMs = 0,
    this.siteName = '',
    this.forwardable = false,
  });

  final MeshModule module;
  final MeshSource source;
  final String siteKey, vodId, vodName, flag, episodeName, episodeId, siteName;
  final int updatedAt, positionMs, durationMs;

  /// True only if the ORIGINAL portable bytes contain no discarded private data.
  /// A sanitized received row must never be repackaged as a new local operation.
  final bool forwardable;
  String get historyKey => '$siteKey@@@$vodId';
  String get logicalKey => jsonEncode([module.name, siteKey, vodId]);
  String get valueFingerprint => jsonEncode([
    module.name,
    siteKey,
    vodId,
    vodName,
    updatedAt,
    flag,
    episodeName,
    episodeId,
    positionMs,
    durationMs,
  ]);

  String get key {
    final kind = module == MeshModule.history ? 'History' : 'Keep';
    final identity = <Object?>[
      kind,
      {'type': 0, 'identity': source.stableIdentity},
      historyKey,
      if (module == MeshModule.keep) 0,
    ];
    return 'db/${kind.toLowerCase()}/${sha256.convert(utf8.encode(jsonEncode(identity)))}';
  }

  /// Full Android column set; null posters and opaque episode IDs are deliberate.
  Uint8List get bytes => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'kind': module == MeshModule.history ? 'History' : 'Keep',
        'row': module == MeshModule.history
            ? <String, Object?>{
                'key': historyKey,
                'vodPic': null,
                'wallPic': null,
                'vodName': vodName,
                'vodFlag': flag,
                'vodRemarks': episodeName,
                'episodeUrl': episodeId,
                'revSort': 0,
                'revPlay': 0,
                'createTime': updatedAt,
                'opening': 0,
                'ending': 0,
                'position': positionMs,
                'duration': durationMs,
                'speed': 1.0,
                'scale': 0,
              }
            : <String, Object?>{
                'key': historyKey,
                'siteName': siteName.isEmpty ? null : siteName,
                'vodName': vodName,
                'vodPic': null,
                'createTime': updatedAt,
                'type': 0,
              },
        'source': source.toJson(),
        'cidSuffix': true,
      }),
    ),
  );

  static MeshRecord? history({
    required MeshSource source,
    required String siteKey,
    required String vodId,
    required String vodName,
    required String flag,
    required String episodeName,
    required String episodeId,
    required int positionMs,
    required int durationMs,
    required int updatedAt,
  }) {
    if (!isSafeMeshIdentifier(siteKey) ||
        !isSafeMeshIdentifier(vodId) ||
        !_safeText(vodName, empty: false) ||
        !_safeText(flag, limit: 128) ||
        !_safeText(episodeName) ||
        !_positive(updatedAt) ||
        !_nonnegative(positionMs) ||
        !_nonnegative(durationMs) ||
        episodeId.length > 8192) {
      return null;
    }
    return MeshRecord._(
      module: MeshModule.history,
      source: source,
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      flag: flag,
      episodeName: episodeName,
      episodeId: webDavEpisodeIdDigest(episodeId),
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: updatedAt,
      forwardable: true,
    );
  }

  static MeshRecord? keep({
    required MeshSource source,
    required String siteKey,
    required String vodId,
    required String vodName,
    required int updatedAt,
    String siteName = '',
  }) {
    if (!isSafeMeshIdentifier(siteKey) ||
        !isSafeMeshIdentifier(vodId) ||
        !_safeText(vodName, empty: false) ||
        !_positive(updatedAt)) {
      return null;
    }
    return MeshRecord._(
      module: MeshModule.keep,
      source: source,
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      updatedAt: updatedAt,
      siteName: _safeText(siteName) ? siteName : '',
      forwardable: true,
    );
  }

  static MeshRecord? tryDecode(Uint8List bytes, MeshModule module) {
    try {
      if (bytes.isEmpty || bytes.length > meshMaxRecordBytes) return null;
      final text = utf8.decode(bytes);
      final envelope = jsonDecode(text);
      // A duplicate JSON key can hide private bytes that jsonDecode discards.
      // Only lossless compact JSON may ever be offered under its original hash.
      final losslessJson = jsonEncode(envelope) == text;
      if (envelope is! Map ||
          envelope.keys.any(
            (key) =>
                !const {'kind', 'row', 'source', 'cidSuffix'}.contains(key),
          ) ||
          envelope['kind'] !=
              (module == MeshModule.history ? 'History' : 'Keep') ||
          envelope.containsKey('cidSuffix') && envelope['cidSuffix'] is! bool) {
        return null;
      }
      final source = MeshSource.tryFromJson(envelope['source']);
      final row = envelope['row'];
      if (source == null ||
          row is! Map ||
          !_keys(
            row,
            module == MeshModule.history ? _historyColumns : _keepColumns,
          )) {
        return null;
      }
      final portableKey = row['key'];
      if (portableKey is! String) return null;
      final parts = portableKey.split('@@@');
      if (parts.length != 2 || !parts.every(isSafeMeshIdentifier)) return null;
      final title = row['vodName'];
      final time = row['createTime'];
      if (title is! String ||
          !_safeText(title, empty: false) ||
          !_positive(time) ||
          !_optionalString(row['vodPic'])) {
        return null;
      }
      final cleanPoster = row['vodPic'] == null || row['vodPic'] == '';
      if (module == MeshModule.keep) {
        if (row['type'] is! int ||
            row['type'] != 0 ||
            !_optionalString(row['siteName'])) {
          return null;
        }
        final siteName = row['siteName'] as String? ?? '';
        return MeshRecord._(
          module: module,
          source: source,
          siteKey: parts[0],
          vodId: parts[1],
          vodName: title,
          updatedAt: time as int,
          siteName: _safeText(siteName) ? siteName : '',
          forwardable: losslessJson && cleanPoster && _safeText(siteName),
        );
      }
      if (!_optionalString(row['wallPic']) ||
          !_optionalString(row['episodeUrl']) ||
          !_optionalString(row['vodFlag']) ||
          !_optionalString(row['vodRemarks']) ||
          !_nonnegative(row['position']) ||
          !_nonnegative(row['duration']) ||
          !_optionalBool(row['revSort']) ||
          !_optionalBool(row['revPlay']) ||
          !_optionalNumber(row['opening']) ||
          !_optionalNumber(row['ending']) ||
          !_optionalNumber(row['speed']) ||
          !_optionalNumber(row['scale'])) {
        return null;
      }
      final flag = row['vodFlag'] as String? ?? '';
      final episodeName = row['vodRemarks'] as String? ?? '';
      final episode = row['episodeUrl'] as String? ?? '';
      if (!_safeText(flag, limit: 128) || !_safeText(episodeName)) return null;
      return MeshRecord._(
        module: module,
        source: source,
        siteKey: parts[0],
        vodId: parts[1],
        vodName: title,
        updatedAt: time as int,
        flag: flag,
        episodeName: episodeName,
        episodeId: webDavEpisodeIdDigest(episode),
        positionMs: row['position'] as int,
        durationMs: row['duration'] as int,
        forwardable:
            losslessJson &&
            cleanPoster &&
            row['revSort'] is int &&
            row['revPlay'] is int &&
            (row['wallPic'] == null || row['wallPic'] == '') &&
            (episode.isEmpty || RegExp(r'^[0-9a-f]{64}$').hasMatch(episode)),
      );
    } catch (_) {
      return null;
    }
  }

  bool matchesDeletionScope(MeshHistoryDeletion event) =>
      module == MeshModule.history &&
      updatedAt <= event.deletedAt &&
      (event.scope == 'all' ||
          event.scope == 'site' && event.siteKey == siteKey ||
          event.scope == 'item' &&
              (event.historyKey == historyKey ||
                  event.siteKey == siteKey && event.vodId == vodId));

  bool deletedBy(MeshHistoryDeletion event) =>
      isValidMeshHistoryDeletion(event) &&
      source.identity == event.sourceId &&
      matchesDeletionScope(event);
}

bool _positive(Object? v) => v is int && v > 0 && v <= meshMaxCounter;
bool _nonnegative(Object? v) => v is int && v >= 0 && v <= meshMaxCounter;
bool _optionalString(Object? v) => v == null || v is String && v.length <= 8192;
// Room stores flags as INTEGER; legacy bool/null rows may be imported but must
// not be forwarded byte-for-byte because Android normalizes them on write.
bool _optionalBool(Object? v) =>
    v == null || v is bool || v is int && (v == 0 || v == 1);
bool _optionalNumber(Object? v) =>
    v == null ||
    v is num && v.isFinite && v >= -meshMaxCounter && v <= meshMaxCounter;

bool isValidMeshHistoryDeletion(MeshHistoryDeletion event) {
  if (!isMeshId(event.id) ||
      !isMeshId(event.sourceId) ||
      event.configType != 0 ||
      !_positive(event.deletedAt)) {
    return false;
  }
  bool key(String value) {
    final parts = value.split('@@@');
    return parts.length == 2 && parts.every(isSafeMeshIdentifier);
  }

  switch (event.scope) {
    case 'all':
      return event.historyKey.isEmpty &&
          event.siteKey.isEmpty &&
          event.vodId.isEmpty;
    case 'site':
      return event.historyKey.isEmpty &&
          event.vodId.isEmpty &&
          isSafeMeshIdentifier(event.siteKey);
    case 'item':
      final pair =
          isSafeMeshIdentifier(event.siteKey) &&
          isSafeMeshIdentifier(event.vodId);
      final portable = key(event.historyKey);
      return (pair || portable) &&
          (event.historyKey.isEmpty || portable) &&
          (event.siteKey.isEmpty && event.vodId.isEmpty || pair) &&
          (!pair ||
              !portable ||
              event.historyKey == '${event.siteKey}@@@${event.vodId}');
    default:
      return false;
  }
}

bool isValidMeshVersion(MeshVersion version) =>
    isMeshId(version.id) &&
    version.clock.isNotEmpty &&
    version.clock.length <= meshMaxActors &&
    version.clock.entries.every((e) => isMeshId(e.key) && _positive(e.value)) &&
    _positive(version.modifiedAt) &&
    version.size >= 0 &&
    version.size <= meshMaxRecordBytes &&
    (version.deleted
        ? version.size == 0 && version.inline == null
        : version.hash!.length == 32);

bool meshClockDominates(Map<String, int> a, Map<String, int> b) {
  var greater = false;
  for (final entry in b.entries) {
    final current = a[entry.key] ?? 0;
    if (current < entry.value) return false;
    greater = greater || current > entry.value;
  }
  return greater || a.keys.any((key) => !b.containsKey(key));
}

/// Concurrent deletions suppress only equal/older local rows. No local delete.
bool meshDeletionSuppresses(MeshVersion deleted, MeshVersion live) =>
    deleted.deleted &&
    (meshClockDominates(deleted.clock, live.clock) ||
        !meshClockDominates(live.clock, deleted.clock) &&
            deleted.modifiedAt >= live.modifiedAt);
