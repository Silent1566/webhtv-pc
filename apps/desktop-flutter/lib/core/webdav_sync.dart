import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'protocol.dart' show isSensitiveHeaderKey, redactLogText;
import 'proxy_policy.dart' show ProxyTargetPolicy;
import 'source_key.dart';

/// WebDAV 同步文档允许的最大字节数（4 MiB），防止异常远端文档耗尽内存。
const int webDavMaxDocumentBytes = 4 * 1024 * 1024;

/// PC WebDAV 同步文档格式标识与版本。
const String webDavSyncDocumentFormat = 'webhtv-pc-sync';
const int webDavSyncSchemaVersion = 2;
const String webDavSubscriptionContentType = 'webdav-subscription';

enum WebDavProtocolMode { v2Plain, v3Plain, v3Encrypted }

extension WebDavProtocolModeName on WebDavProtocolMode {
  String get label => switch (this) {
    WebDavProtocolMode.v2Plain => 'PC v2（明文）',
    WebDavProtocolMode.v3Plain => 'Android v3（明文）',
    WebDavProtocolMode.v3Encrypted => 'Android v3（加密）',
  };
  String get namespace => switch (this) {
    WebDavProtocolMode.v2Plain => 'webhtv-pc-sync-v1.json',
    WebDavProtocolMode.v3Plain => 'dottyback-plain-v3',
    WebDavProtocolMode.v3Encrypted => 'dottyback-encrypted-v3',
  };
  bool get isV3 => this != WebDavProtocolMode.v2Plain;
  bool get isEncrypted => this == WebDavProtocolMode.v3Encrypted;
}

class WebDavSyncSelection {
  const WebDavSyncSelection({
    this.history = true,
    this.favorites = true,
    this.subscriptions = false,
    this.preferences = false,
  });
  final bool history;
  final bool favorites;
  final bool subscriptions;
  final bool preferences;
  bool get any => history || favorites || subscriptions || preferences;
  WebDavSyncSelection copyWith({
    bool? history,
    bool? favorites,
    bool? subscriptions,
    bool? preferences,
  }) => WebDavSyncSelection(
    history: history ?? this.history,
    favorites: favorites ?? this.favorites,
    subscriptions: subscriptions ?? this.subscriptions,
    preferences: preferences ?? this.preferences,
  );
  Map<String, Object?> toJson() => {
    'history': history,
    'favorites': favorites,
    'subscriptions': subscriptions,
    'preferences': preferences,
  };
  factory WebDavSyncSelection.fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    bool read(String key, bool fallback) =>
        map[key] is bool ? map[key] as bool : fallback;
    return WebDavSyncSelection(
      history: read('history', true),
      favorites: read('favorites', true),
      subscriptions: read('subscriptions', false),
      preferences: read('preferences', false),
    );
  }
}

bool isSafeWebDavSubscriptionUrl(String value) {
  try {
    if (value.isEmpty ||
        value.trim() != value ||
        RegExp(r'[\x00-\x20\x7f\\]').hasMatch(value)) {
      return false;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !const ['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      return false;
    }
    var host = uri.host.toLowerCase();
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (host.endsWith('.local') ||
        host.endsWith('.internal') ||
        !host.contains('.') && !host.contains(':')) {
      return false;
    }
    if (RegExp(r'^(0x|[0-9.]+$)', caseSensitive: false).hasMatch(host) &&
        !RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(host)) {
      return false;
    }
    if (!const ProxyTargetPolicy()
        .evaluateStatic(uri.replace(host: host))
        .allowed) {
      return false;
    }
    if (uri.queryParameters.keys.any(isSensitiveHeaderKey)) return false;
    if (redactLogText(value) != value) return false;
    return true;
  } catch (_) {
    return false;
  }
}

class WebDavSubscriptionItem {
  const WebDavSubscriptionItem({
    required this.url,
    required this.name,
    required this.updatedAt,
  });
  final String url;
  final String name;
  final int updatedAt;
  String get sourceDigest => webDavSourceDigest(LocalSourceKey.of(url));
  String get matchKey => sourceDigest;
  Map<String, Object?> toJson() => {
    'url': url,
    'name': name,
    'updatedAt': updatedAt,
  };
  factory WebDavSubscriptionItem.fromJson(Object? raw) {
    if (raw is! Map ||
        raw.length != 3 ||
        raw.keys.any(
          (key) => !const ['url', 'name', 'updatedAt'].contains(key),
        )) {
      throw const FormatException('INVALID_SUBSCRIPTION_FIELDS');
    }
    final url = raw['url'];
    final name = raw['name'];
    final timestamp = raw['updatedAt'];
    if (url is! String ||
        !isSafeWebDavSubscriptionUrl(url) ||
        name is! String ||
        name.trim().isEmpty ||
        timestamp is! int ||
        timestamp <= 0) {
      throw const FormatException('INVALID_SUBSCRIPTION');
    }
    return WebDavSubscriptionItem(url: url, name: name, updatedAt: timestamp);
  }
}

class WebDavPreferences {
  const WebDavPreferences({
    required this.enabled,
    required this.textScale,
    required this.opacity,
    required this.updatedAt,
  });
  final bool enabled;
  final double textScale;
  final double opacity;
  final int updatedAt;
  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'textScale': textScale,
    'opacity': opacity,
    'updatedAt': updatedAt,
  };
  factory WebDavPreferences.fromJson(Object? raw) {
    if (raw is! Map ||
        raw.length != 4 ||
        raw.keys.any(
          (key) => !const [
            'enabled',
            'textScale',
            'opacity',
            'updatedAt',
          ].contains(key),
        )) {
      throw const FormatException('INVALID_PREFERENCES_FIELDS');
    }
    final enabled = raw['enabled'];
    final scale = raw['textScale'];
    final opacity = raw['opacity'];
    final timestamp = raw['updatedAt'];
    if (enabled is! bool ||
        scale is! num ||
        !scale.isFinite ||
        scale < 0.5 ||
        scale > 2.5 ||
        opacity is! num ||
        !opacity.isFinite ||
        opacity < 0.1 ||
        opacity > 1 ||
        timestamp is! int ||
        timestamp <= 0) {
      throw const FormatException('INVALID_PREFERENCES');
    }
    return WebDavPreferences(
      enabled: enabled,
      textScale: scale.toDouble(),
      opacity: opacity.toDouble(),
      updatedAt: timestamp,
    );
  }
}

/// 同步文档严禁出现的凭据或整站配置键名（防止误把账号密码或配置文件当同步文档读写）。
const Set<String> _forbiddenCredentialKeys = <String>{
  'username',
  'password',
  'secret',
  'authorization',
  'authtoken',
  'token',
  'accesstoken',
  'apikey',
  'accesskey',
  'webdav',
  'sites',
  'spider',
  'config',
};

void _rejectCredentialFields(Object? value) {
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString().toLowerCase().replaceAll(
        RegExp(r'[^a-z0-9]'),
        '',
      );
      if (_forbiddenCredentialKeys.contains(key)) {
        throw FormatException('FORBIDDEN_SYNC_KEY:$key');
      }
      _rejectCredentialFields(entry.value);
    }
  } else if (value is Iterable) {
    for (final item in value) {
      _rejectCredentialFields(item);
    }
  }
}

/// 归一化用于 WebDAV 来源隔离的稳定摘要（SHA-256 64 位小写 hex）。
/// 不上传原始 `sourceKey`（可能含私有 URL token），只上传不可逆摘要。
String webDavSourceDigest(String sourceKey) =>
    sha256.convert(utf8.encode(sourceKey.trim())).toString();

/// Portable episode identity: hide signed episode URLs while remaining idempotent for Android/WebDAV SHA-256 values.
String webDavEpisodeIdDigest(String episodeId) {
  final value = episodeId.trim();
  if (value.isEmpty) return '';
  if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value)) return value.toLowerCase();
  return sha256.convert(utf8.encode(value)).toString();
}

bool _isValidDigest(String value) =>
    value.length == 64 && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

String _encodePart(String value) => base64Url.encode(utf8.encode(value));

/// 构造无歧义的五段历史同步键（不依赖分隔符转义，避免原始 URL 含控制符或 `|`）。
String buildWebDavHistoryMatchKey({
  required String sourceDigest,
  required String siteKey,
  required String vodId,
  required String flag,
  required String episodeId,
}) =>
    '${_encodePart(sourceDigest)}:${_encodePart(siteKey)}:${_encodePart(vodId)}:${_encodePart(flag)}:${_encodePart(webDavEpisodeIdDigest(episodeId))}';

/// 构造无歧义的收藏同步键。
String buildWebDavFavoriteMatchKey({
  required String kind,
  required String siteKey,
  required String targetId,
}) => '${_encodePart(kind)}:${_encodePart(siteKey)}:${_encodePart(targetId)}';

String _normalizeMediaType(String raw) {
  final value = raw.trim().toLowerCase();
  return value == 'movie' || value == 'tv' ? value : '';
}

/// WebDAV 条件同步异常（携带稳定机器码，便于上层分类提示与重试）。
class WebDavSyncException implements Exception {
  const WebDavSyncException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() => message == null
      ? 'WebDavSyncException($code)'
      : 'WebDavSyncException($code: $message)';
}

/// PC 专用观看历史条目；wire episodeId 与来源均为摘要。
class WebDavHistoryItem {
  const WebDavHistoryItem({
    required this.sourceDigest,
    required this.siteKey,
    required this.vodId,
    required this.vodName,
    this.vodPic,
    required this.flag,
    required this.episodeName,
    required this.episodeId,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
    this.completed,
    this.vodYear = '',
    this.tmdbId = 0,
    this.mediaType = '',
  });

  final String sourceDigest;
  final String siteKey;
  final String vodId;
  final String vodName;
  final String? vodPic;
  final String flag;
  final String episodeName;
  final String episodeId;
  final int positionMs;
  final int durationMs;
  final int updatedAt;
  final bool? completed;
  final String vodYear;
  final int tmdbId;
  final String mediaType;

  bool get isCompleted =>
      completed ?? (durationMs > 0 && positionMs >= durationMs - 5000);

  String get matchKey => buildWebDavHistoryMatchKey(
    sourceDigest: sourceDigest,
    siteKey: siteKey,
    vodId: vodId,
    flag: flag,
    episodeId: webDavEpisodeIdDigest(episodeId),
  );
}

/// PC 专用收藏条目。
class WebDavFavoriteItem {
  const WebDavFavoriteItem({
    required this.kind,
    required this.siteKey,
    required this.targetId,
    required this.title,
    this.subtitle,
    this.vodPic = '',
    this.sourceDigest = '',
    required this.updatedAt,
  });

  final String kind;
  final String siteKey;
  final String targetId;
  final String title;
  final String? subtitle;
  final String vodPic;
  final String sourceDigest;
  final int updatedAt;

  String get matchKey => buildWebDavFavoriteMatchKey(
    kind: kind,
    siteKey: siteKey,
    targetId: targetId,
  );
}

/// 所选类别的本地快照与并发保护信息。
class WebDavSyncSnapshot {
  const WebDavSyncSnapshot({
    this.history = const <WebDavHistoryItem>[],
    this.favorites = const <WebDavFavoriteItem>[],
    this.knownHistorySourceDigests = const <String>{},
    this.knownHistorySourceUrls = const <String, String>{},
    this.knownHistorySourceClearTimes = const <String, int>{},
    this.historyRowIds = const <String, int>{},
    this.historyRowFingerprints = const <int, String>{},
    this.historyDeletions = const <String, int>{},
    this.subscriptions = const <WebDavSubscriptionItem>[],
    this.preferences,
    this.subscriptionRowIds = const <String, int>{},
    this.skippedSubscriptions = 0,
  });

  final List<WebDavHistoryItem> history;
  final List<WebDavFavoriteItem> favorites;
  final Set<String> knownHistorySourceDigests;

  /// Safe source URLs keyed by the portable source digest; never serialized.
  final Map<String, String> knownHistorySourceUrls;

  /// Explicit local source-wide clear intent; no per-episode widening.
  final Map<String, int> knownHistorySourceClearTimes;
  final Map<String, int> historyRowIds;
  final Map<int, String> historyRowFingerprints;
  final Map<String, int> historyDeletions;
  final List<WebDavSubscriptionItem> subscriptions;
  final WebDavPreferences? preferences;
  final Map<String, int> subscriptionRowIds;
  final int skippedSubscriptions;
}

/// 同步落地后的结果，用于决定哪些键可以安全更新基准指纹。
class WebDavApplyResult {
  const WebDavApplyResult({required this.after, required this.settledKeys});

  final WebDavSyncSnapshot after;
  final Set<String> settledKeys;
}

/// PC同步文档：历史、收藏、安全订阅和偏好，严禁包含连接凭据或配置缓存。
class WebDavSyncDocument {
  WebDavSyncDocument({
    Map<String, WebDavHistoryItem> history =
        const <String, WebDavHistoryItem>{},
    Map<String, WebDavFavoriteItem> favorites =
        const <String, WebDavFavoriteItem>{},
    Map<String, int> historyTombstones = const <String, int>{},
    Map<String, int> favoriteTombstones = const <String, int>{},
    Map<String, WebDavSubscriptionItem> subscriptions =
        const <String, WebDavSubscriptionItem>{},
    this.preferences,
  }) : subscriptions = Map<String, WebDavSubscriptionItem>.unmodifiable(
         subscriptions,
       ),
       history = Map<String, WebDavHistoryItem>.unmodifiable(history),
       favorites = Map<String, WebDavFavoriteItem>.unmodifiable(favorites),
       historyTombstones = Map<String, int>.unmodifiable(historyTombstones),
       favoriteTombstones = Map<String, int>.unmodifiable(favoriteTombstones);

  factory WebDavSyncDocument.empty() => WebDavSyncDocument();

  final Map<String, WebDavHistoryItem> history;
  final Map<String, WebDavFavoriteItem> favorites;
  final Map<String, int> historyTombstones;
  final Map<String, int> favoriteTombstones;
  final Map<String, WebDavSubscriptionItem> subscriptions;
  final WebDavPreferences? preferences;

  bool get isEmpty =>
      history.isEmpty &&
      favorites.isEmpty &&
      historyTombstones.isEmpty &&
      favoriteTombstones.isEmpty &&
      subscriptions.isEmpty &&
      preferences == null;

  String encode() => jsonEncode(toJson());

  Map<String, Object?> toJson() {
    final subscriptionKeys = subscriptions.keys.toList()..sort();
    final historyKeys = history.keys.toList()..sort();
    final favoriteKeys = favorites.keys.toList()..sort();
    final historyTombKeys = historyTombstones.keys.toList()..sort();
    final favoriteTombKeys = favoriteTombstones.keys.toList()..sort();
    return <String, Object?>{
      'format': webDavSyncDocumentFormat,
      'version': webDavSyncSchemaVersion,
      'subscriptions': {
        for (final key in subscriptionKeys) key: subscriptions[key]!.toJson(),
      },
      'preferences': preferences?.toJson(),
      'history': <String, Object?>{
        for (final key in historyKeys) key: _encodeHistory(history[key]!),
      },
      'favorites': <String, Object?>{
        for (final key in favoriteKeys) key: _encodeFavorite(favorites[key]!),
      },
      'historyTombstones': <String, int>{
        for (final key in historyTombKeys) key: historyTombstones[key]!,
      },
      'favoriteTombstones': <String, int>{
        for (final key in favoriteTombKeys) key: favoriteTombstones[key]!,
      },
    };
  }

  static WebDavSyncDocument decode(String raw) {
    final bytes = utf8.encode(raw);
    if (bytes.length > webDavMaxDocumentBytes) {
      throw const FormatException('WEBDAV_DOC_TOO_LARGE');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('WEBDAV_DOC_NOT_OBJECT');
    }
    _rejectCredentialFields(decoded);
    final format = decoded['format'];
    if (format != webDavSyncDocumentFormat) {
      throw FormatException('UNSUPPORTED_WEBDAV_FORMAT:$format');
    }
    final version = decoded['version'];
    if (version is! int ||
        (version != 1 && version != webDavSyncSchemaVersion)) {
      throw FormatException('UNSUPPORTED_WEBDAV_VERSION:$version');
    }

    final allowedKeys = {
      'format',
      'version',
      'history',
      'favorites',
      'historyTombstones',
      'favoriteTombstones',
      if (version == 2) ...['subscriptions', 'preferences'],
    };
    if (decoded.keys.any((key) => !allowedKeys.contains(key))) {
      throw const FormatException('UNKNOWN_WEBDAV_FIELD');
    }
    final subscriptions = <String, WebDavSubscriptionItem>{};
    WebDavPreferences? preferences;
    if (version == 2) {
      final rawSubscriptions = decoded['subscriptions'];
      if (rawSubscriptions is! Map || !decoded.containsKey('preferences')) {
        throw const FormatException('INVALID_WEBDAV_V2');
      }
      for (final entry in rawSubscriptions.entries) {
        final item = WebDavSubscriptionItem.fromJson(entry.value);
        if (entry.key != item.matchKey) {
          throw const FormatException('SUBSCRIPTION_KEY_MISMATCH');
        }
        subscriptions[item.matchKey] = item;
      }
      if (decoded['preferences'] != null) {
        preferences = WebDavPreferences.fromJson(decoded['preferences']);
      }
    }
    final rawHistory = decoded['history'];
    if (rawHistory is! Map) {
      throw const FormatException('INVALID_HISTORY');
    }
    final history = <String, WebDavHistoryItem>{};
    for (final entry in rawHistory.entries) {
      final item = _decodeHistory(entry.value);
      if (item.matchKey != entry.key.toString()) {
        throw const FormatException('HISTORY_KEY_MISMATCH');
      }
      history[item.matchKey] = item;
    }

    final rawFavorites = decoded['favorites'];
    if (rawFavorites is! Map) {
      throw const FormatException('INVALID_FAVORITES');
    }
    final favorites = <String, WebDavFavoriteItem>{};
    for (final entry in rawFavorites.entries) {
      final item = _decodeFavorite(entry.value);
      if (item.matchKey != entry.key.toString()) {
        throw const FormatException('FAVORITE_KEY_MISMATCH');
      }
      favorites[item.matchKey] = item;
    }

    final historyTombstones = _decodeTombstones(
      decoded['historyTombstones'],
      required: true,
    );
    final favoriteTombstones = _decodeTombstones(
      decoded['favoriteTombstones'],
      required: true,
    );
    return WebDavSyncDocument(
      history: history,
      favorites: favorites,
      subscriptions: subscriptions,
      preferences: preferences,
      historyTombstones: historyTombstones,
      favoriteTombstones: favoriteTombstones,
    );
  }

  static Map<String, int> _decodeTombstones(
    Object? raw, {
    required bool required,
  }) {
    if (raw == null) {
      if (required) throw const FormatException('MISSING_TOMBSTONES');
      return const <String, int>{};
    }
    if (raw is! Map) throw const FormatException('INVALID_TOMBSTONES');
    final result = <String, int>{};
    for (final entry in raw.entries) {
      final key = entry.key.toString();
      if (key.isEmpty) {
        throw const FormatException('INVALID_TOMBSTONE_KEY');
      }
      final ts = entry.value;
      if (ts is! int || ts <= 0) {
        throw const FormatException('INVALID_TOMBSTONE_TIMESTAMP');
      }
      result[key] = ts;
    }
    return result;
  }

  static Map<String, Object?> _encodeHistory(
    WebDavHistoryItem item,
  ) => <String, Object?>{
    'sourceDigest': item.sourceDigest,
    'siteKey': item.siteKey,
    'vodId': item.vodId,
    'vodName': item.vodName,
    'flag': item.flag,
    'episodeName': item.episodeName,
    'episodeId': webDavEpisodeIdDigest(item.episodeId),
    'positionMs': item.positionMs,
    'durationMs': item.durationMs,
    'updatedAt': item.updatedAt,
    'completed': item.isCompleted,
    if (item.vodPic != null && item.vodPic!.isNotEmpty) 'vodPic': item.vodPic,
    if (item.vodYear.isNotEmpty) 'vodYear': item.vodYear,
    if (item.tmdbId > 0) 'tmdbId': item.tmdbId,
    if (item.mediaType.isNotEmpty) 'mediaType': item.mediaType,
  };

  static WebDavHistoryItem _decodeHistory(Object? raw) {
    if (raw is! Map) throw const FormatException('INVALID_HISTORY_ITEM');
    String requiredString(String key) {
      final value = raw[key];
      if (value is! String) throw FormatException('INVALID_HISTORY_FIELD:$key');
      return value;
    }

    int requiredNonNegativeInt(String key, {bool positive = false}) {
      final value = raw[key];
      if (value is! int || value < 0 || (positive && value <= 0)) {
        throw FormatException('INVALID_HISTORY_FIELD:$key');
      }
      return value;
    }

    final sourceDigest = requiredString('sourceDigest');
    final siteKey = requiredString('siteKey');
    final vodId = requiredString('vodId');
    final vodName = requiredString('vodName');
    final flag = requiredString('flag');
    final episodeName = requiredString('episodeName');
    final episodeId = requiredString('episodeId');
    if (!_isValidDigest(sourceDigest) ||
        (episodeId.isNotEmpty && !_isValidDigest(episodeId)) ||
        siteKey.isEmpty ||
        vodId.isEmpty ||
        vodName.isEmpty) {
      throw const FormatException('INVALID_HISTORY_IDENTITY');
    }

    final vodPicRaw = raw['vodPic'];
    if (vodPicRaw != null && vodPicRaw is! String) {
      throw const FormatException('INVALID_HISTORY_FIELD:vodPic');
    }
    final completedRaw = raw['completed'];
    if (completedRaw != null && completedRaw is! bool) {
      throw const FormatException('INVALID_HISTORY_FIELD:completed');
    }
    final vodYearRaw = raw['vodYear'];
    if (vodYearRaw != null && vodYearRaw is! String) {
      throw const FormatException('INVALID_HISTORY_FIELD:vodYear');
    }
    final tmdbIdRaw = raw['tmdbId'];
    if (tmdbIdRaw != null && (tmdbIdRaw is! int || tmdbIdRaw < 0)) {
      throw const FormatException('INVALID_HISTORY_FIELD:tmdbId');
    }
    final mediaTypeRaw = raw['mediaType'];
    if (mediaTypeRaw != null && mediaTypeRaw is! String) {
      throw const FormatException('INVALID_HISTORY_FIELD:mediaType');
    }

    return WebDavHistoryItem(
      sourceDigest: sourceDigest,
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      flag: flag,
      episodeName: episodeName,
      episodeId: episodeId,
      positionMs: requiredNonNegativeInt('positionMs'),
      durationMs: requiredNonNegativeInt('durationMs'),
      updatedAt: requiredNonNegativeInt('updatedAt', positive: true),
      completed: completedRaw as bool?,
      vodPic: vodPicRaw as String?,
      vodYear: (vodYearRaw as String?)?.trim() ?? '',
      tmdbId: (tmdbIdRaw as int?) ?? 0,
      mediaType: mediaTypeRaw == null ? '' : _normalizeMediaType(mediaTypeRaw),
    );
  }

  static Map<String, Object?> _encodeFavorite(WebDavFavoriteItem item) =>
      <String, Object?>{
        'kind': item.kind,
        'siteKey': item.siteKey,
        'targetId': item.targetId,
        'title': item.title,
        if (item.subtitle != null) 'subtitle': item.subtitle,
        if (item.vodPic.isNotEmpty) 'vodPic': item.vodPic,
        'updatedAt': item.updatedAt,
      };

  static WebDavFavoriteItem _decodeFavorite(Object? raw) {
    if (raw is! Map) throw const FormatException('INVALID_FAVORITE_ITEM');
    String requiredString(String key) {
      final value = raw[key];
      if (value is! String) {
        throw FormatException('INVALID_FAVORITE_FIELD:$key');
      }
      return value;
    }

    final updatedAt = raw['updatedAt'];
    if (updatedAt is! int || updatedAt <= 0) {
      throw const FormatException('INVALID_FAVORITE_FIELD:updatedAt');
    }
    final kind = requiredString('kind');
    final siteKey = requiredString('siteKey');
    final targetId = requiredString('targetId');
    final title = requiredString('title');
    if (kind.isEmpty || siteKey.isEmpty || targetId.isEmpty || title.isEmpty) {
      throw const FormatException('INVALID_FAVORITE_IDENTITY');
    }
    final subtitle = raw['subtitle'];
    if (subtitle != null && subtitle is! String) {
      throw const FormatException('INVALID_FAVORITE_FIELD:subtitle');
    }
    final vodPic = raw['vodPic'];
    if (vodPic != null && vodPic is! String) {
      throw const FormatException('INVALID_FAVORITE_FIELD:vodPic');
    }
    return WebDavFavoriteItem(
      kind: kind,
      siteKey: siteKey,
      targetId: targetId,
      title: title,
      subtitle: subtitle as String?,
      vodPic: (vodPic as String?) ?? '',
      updatedAt: updatedAt,
    );
  }
}

/// 本地持久化同步日志（Journal）：保存上次已同步基准指纹与待推送合并文档。
class WebDavSyncJournal {
  WebDavSyncJournal({
    required this.document,
    Map<String, String> historyFingerprints = const {},
    Map<String, String> favoriteFingerprints = const {},
    Map<String, String> subscriptionFingerprints = const {},
    this.preferencesFingerprint,
  }) : historyFingerprints = Map.unmodifiable(historyFingerprints),
       favoriteFingerprints = Map.unmodifiable(favoriteFingerprints),
       subscriptionFingerprints = Map.unmodifiable(subscriptionFingerprints);
  factory WebDavSyncJournal.empty() =>
      WebDavSyncJournal(document: WebDavSyncDocument.empty());
  final WebDavSyncDocument document;
  final Map<String, String> historyFingerprints;
  final Map<String, String> favoriteFingerprints;
  final Map<String, String> subscriptionFingerprints;
  final String? preferencesFingerprint;
  WebDavSyncJournal withDocument(WebDavSyncDocument next) => WebDavSyncJournal(
    document: next,
    historyFingerprints: historyFingerprints,
    favoriteFingerprints: favoriteFingerprints,
    subscriptionFingerprints: subscriptionFingerprints,
    preferencesFingerprint: preferencesFingerprint,
  );
  Map<String, Object?> toJson() => {
    'format': webDavSyncDocumentFormat,
    'version': webDavSyncSchemaVersion,
    'document': document.toJson(),
    'historyFingerprints': historyFingerprints,
    'favoriteFingerprints': favoriteFingerprints,
    'subscriptionFingerprints': subscriptionFingerprints,
    'preferencesFingerprint': preferencesFingerprint,
  };
  static WebDavSyncJournal fromJson(Map<String, Object?> raw) {
    final version = raw['version'];
    if (raw['format'] != webDavSyncDocumentFormat ||
        version is! int ||
        (version != 1 && version != 2)) {
      throw const FormatException('UNSUPPORTED_WEBDAV_JOURNAL_VERSION');
    }
    final document = raw['document'];
    if (document is! Map) {
      throw const FormatException('INVALID_WEBDAV_JOURNAL_DOCUMENT');
    }
    Map<String, String> fingerprints(String key) {
      final value = raw[key];
      if (value is! Map) {
        throw const FormatException('INVALID_WEBDAV_JOURNAL_FINGERPRINTS');
      }
      final result = <String, String>{};
      for (final entry in value.entries) {
        if (entry.key is! String || entry.value is! String) {
          throw const FormatException(
            'INVALID_WEBDAV_JOURNAL_FINGERPRINT_VALUE',
          );
        }
        result[entry.key as String] = entry.value as String;
      }
      return result;
    }

    final preference = raw['preferencesFingerprint'];
    if (preference != null && preference is! String) {
      throw const FormatException('INVALID_WEBDAV_JOURNAL_FINGERPRINT_VALUE');
    }
    return WebDavSyncJournal(
      document: WebDavSyncDocument.decode(jsonEncode(document)),
      historyFingerprints: fingerprints('historyFingerprints'),
      favoriteFingerprints: fingerprints('favoriteFingerprints'),
      subscriptionFingerprints: version == 1
          ? const {}
          : fingerprints('subscriptionFingerprints'),
      preferencesFingerprint: preference as String?,
    );
  }
}

/// 纯 Dart WebDAV 合并与变更捕获引擎。
abstract final class WebDavSyncEngine {
  static String historyFingerprint(WebDavHistoryItem item) =>
      jsonEncode(<Object?>[
        webDavEpisodeIdDigest(item.episodeId),
        item.vodName,
        item.episodeName,
        item.positionMs,
        item.durationMs,
        item.updatedAt,
        item.isCompleted,
        item.vodPic ?? '',
        item.vodYear,
        item.tmdbId,
        item.mediaType,
      ]);

  static String favoriteFingerprint(WebDavFavoriteItem item) => jsonEncode(
    <Object?>[item.title, item.subtitle ?? '', item.vodPic, item.updatedAt],
  );

  /// 对比当前快照与上次已结算指纹，捕获本地新增、更新与离线删除（生成墓碑）。
  ///
  /// 关键不变式：
  /// - 空设备首次同步时 `historyFingerprints` 为空，因此不会产生任何删除墓碑；
  /// - 已有墓碑在重试时保留原删除时间，绝不凭 `nowMs` 不断抬高；
  /// - 删除同时间（`updatedAt <= tombAt`）删除优先。
  static WebDavSyncJournal captureLocalChanges({
    required WebDavSyncJournal journal,
    required WebDavSyncSnapshot snapshot,
    required int nowMs,
    WebDavSyncSelection selection = const WebDavSyncSelection(),
  }) {
    final nextHistory = Map<String, WebDavHistoryItem>.from(
      journal.document.history,
    );
    final nextHistoryTombs = _mergeTombstones(
      journal.document.historyTombstones,
      selection.history ? snapshot.historyDeletions : const {},
    );
    final currentHistoryKeys = <String>{};
    final observedHistory = Map<String, String>.from(
      journal.historyFingerprints,
    );

    for (final item
        in selection.history ? snapshot.history : const <WebDavHistoryItem>[]) {
      final key = item.matchKey;
      currentHistoryKeys.add(key);
      final prevFp = journal.historyFingerprints[key];
      final curFp = historyFingerprint(item);
      observedHistory[key] = curFp;
      final existing = nextHistory[key];
      if (prevFp != curFp) {
        nextHistory[key] = existing == null
            ? item
            : _pickHistory(item, existing);
      }
      final tombAt = nextHistoryTombs[key];
      if (tombAt != null) {
        if (item.updatedAt > tombAt) {
          nextHistoryTombs.remove(key);
        } else {
          nextHistory.remove(key);
        }
      }
    }
    for (final knownKey
        in selection.history
            ? journal.historyFingerprints.keys
            : const <String>[]) {
      if (!currentHistoryKeys.contains(knownKey) &&
          _keyBelongsToKnownSource(
            knownKey,
            snapshot.knownHistorySourceDigests,
          )) {
        observedHistory.remove(knownKey);
        nextHistory.remove(knownKey);
        if (!nextHistoryTombs.containsKey(knownKey)) {
          nextHistoryTombs[knownKey] = nowMs > 0 ? nowMs : 1;
        }
      }
    }

    final nextFav = Map<String, WebDavFavoriteItem>.from(
      journal.document.favorites,
    );
    final nextFavTombs = Map<String, int>.from(
      journal.document.favoriteTombstones,
    );
    final currentFavKeys = <String>{};
    final observedFavorites = Map<String, String>.from(
      journal.favoriteFingerprints,
    );

    for (final item
        in selection.favorites
            ? snapshot.favorites
            : const <WebDavFavoriteItem>[]) {
      final key = item.matchKey;
      currentFavKeys.add(key);
      final prevFp = journal.favoriteFingerprints[key];
      final curFp = favoriteFingerprint(item);
      observedFavorites[key] = curFp;
      final existing = nextFav[key];
      if (prevFp != curFp) {
        nextFav[key] = existing == null ? item : _pickFavorite(item, existing);
      }
      final tombAt = nextFavTombs[key];
      if (tombAt != null) {
        if (item.updatedAt > tombAt) {
          nextFavTombs.remove(key);
        } else {
          nextFav.remove(key);
        }
      }
    }
    for (final knownKey
        in selection.favorites
            ? journal.favoriteFingerprints.keys
            : const <String>[]) {
      if (!currentFavKeys.contains(knownKey)) {
        observedFavorites.remove(knownKey);
        nextFav.remove(knownKey);
        if (!nextFavTombs.containsKey(knownKey)) {
          nextFavTombs[knownKey] = nowMs > 0 ? nowMs : 1;
        }
      }
    }

    final subscriptions = Map<String, WebDavSubscriptionItem>.from(
      journal.document.subscriptions,
    );
    final subscriptionFps = Map<String, String>.from(
      journal.subscriptionFingerprints,
    );
    if (selection.subscriptions) {
      for (final item in snapshot.subscriptions) {
        WebDavSubscriptionItem.fromJson(item.toJson());
        final fingerprint = subscriptionFingerprint(item);
        if (journal.subscriptionFingerprints[item.matchKey] != fingerprint) {
          final old = subscriptions[item.matchKey];
          subscriptions[item.matchKey] = old == null
              ? item
              : _pickSubscription(item, old);
        }
        subscriptionFps[item.matchKey] = fingerprint;
      }
    }
    var preferences = journal.document.preferences;
    var preferenceFp = journal.preferencesFingerprint;
    if (selection.preferences && snapshot.preferences != null) {
      final item = WebDavPreferences.fromJson(snapshot.preferences!.toJson());
      final fingerprint = preferencesFingerprint(item);
      if (fingerprint != preferenceFp) {
        preferences = _pickPreferences(preferences, item);
      }
      preferenceFp = fingerprint;
    }
    return WebDavSyncJournal(
      document: WebDavSyncDocument(
        subscriptions: subscriptions,
        preferences: preferences,
        history: nextHistory,
        favorites: nextFav,
        historyTombstones: nextHistoryTombs,
        favoriteTombstones: nextFavTombs,
      ),
      historyFingerprints: observedHistory,
      favoriteFingerprints: observedFavorites,
      subscriptionFingerprints: subscriptionFps,
      preferencesFingerprint: preferenceFp,
    );
  }

  /// 合并两个文档（确定性 LWW + 删除同时间优先）。
  static WebDavSyncDocument mergeDocuments(
    WebDavSyncDocument local,
    WebDavSyncDocument remote, {
    WebDavSyncSelection selection = const WebDavSyncSelection(),
  }) {
    final historyTombs = _mergeTombstones(
      local.historyTombstones,
      remote.historyTombstones,
    );
    final history = <String, WebDavHistoryItem>{};
    for (final key in <String>{...local.history.keys, ...remote.history.keys}) {
      final a = local.history[key];
      final b = remote.history[key];
      final winner = a == null ? b! : (b == null ? a : _pickHistory(a, b));
      final tombAt = historyTombs[key];
      if (tombAt != null && winner.updatedAt <= tombAt) {
        continue;
      }
      history[key] = winner;
      if (tombAt != null && winner.updatedAt > tombAt) {
        historyTombs.remove(key);
      }
    }

    final favTombs = _mergeTombstones(
      local.favoriteTombstones,
      remote.favoriteTombstones,
    );
    final favorites = <String, WebDavFavoriteItem>{};
    for (final key in <String>{
      ...local.favorites.keys,
      ...remote.favorites.keys,
    }) {
      final a = local.favorites[key];
      final b = remote.favorites[key];
      final winner = a == null ? b! : (b == null ? a : _pickFavorite(a, b));
      final tombAt = favTombs[key];
      if (tombAt != null && winner.updatedAt <= tombAt) {
        continue;
      }
      favorites[key] = winner;
      if (tombAt != null && winner.updatedAt > tombAt) {
        favTombs.remove(key);
      }
    }

    final subscriptions = Map<String, WebDavSubscriptionItem>.from(
      remote.subscriptions,
    );
    if (selection.subscriptions) {
      for (final entry in local.subscriptions.entries) {
        final previous = subscriptions[entry.key];
        subscriptions[entry.key] = previous == null
            ? entry.value
            : _pickSubscription(entry.value, previous);
      }
    }
    return WebDavSyncDocument(
      history: selection.history ? history : remote.history,
      favorites: selection.favorites ? favorites : remote.favorites,
      historyTombstones: selection.history
          ? historyTombs
          : remote.historyTombstones,
      favoriteTombstones: selection.favorites
          ? favTombs
          : remote.favoriteTombstones,
      subscriptions: subscriptions,
      preferences: selection.preferences
          ? _pickPreferences(local.preferences, remote.preferences)
          : remote.preferences,
    );
  }

  /// 落库后只对 `settledKeys` 更新基准指纹；被并发修改或未知来源跳过的记录保留旧指纹。
  static WebDavSyncJournal settleJournal({
    required WebDavSyncDocument merged,
    required WebDavSyncJournal previous,
    required WebDavApplyResult applied,
    WebDavSyncSelection selection = const WebDavSyncSelection(),
  }) {
    final nextHistFp = Map<String, String>.from(previous.historyFingerprints);
    final nextFavFp = Map<String, String>.from(previous.favoriteFingerprints);
    final subscriptionFps = Map<String, String>.from(
      previous.subscriptionFingerprints,
    );
    // after is a live snapshot: writes during async apply were never uploaded.
    // Settle only the immutable values confirmed in this round's merged document.
    if (selection.history) {
      for (final entry in merged.history.entries) {
        if (applied.settledKeys.contains('h:${entry.key}')) {
          nextHistFp[entry.key] = historyFingerprint(entry.value);
        }
      }
      for (final key in merged.historyTombstones.keys) {
        if (!merged.history.containsKey(key) &&
            applied.settledKeys.contains('h:$key')) {
          nextHistFp.remove(key);
        }
      }
    }
    if (selection.favorites) {
      for (final entry in merged.favorites.entries) {
        if (applied.settledKeys.contains('f:${entry.key}')) {
          nextFavFp[entry.key] = favoriteFingerprint(entry.value);
        }
      }
      for (final key in merged.favoriteTombstones.keys) {
        if (!merged.favorites.containsKey(key) &&
            applied.settledKeys.contains('f:$key')) {
          nextFavFp.remove(key);
        }
      }
    }
    if (selection.subscriptions) {
      for (final entry in merged.subscriptions.entries) {
        if (applied.settledKeys.contains('s:${entry.key}')) {
          subscriptionFps[entry.key] = subscriptionFingerprint(entry.value);
        }
      }
    }
    return WebDavSyncJournal(
      document: replaceSelected(
        previous.document,
        merged,
        selection: selection,
      ),
      historyFingerprints: nextHistFp,
      favoriteFingerprints: nextFavFp,
      subscriptionFingerprints: subscriptionFps,
      preferencesFingerprint:
          selection.preferences &&
              applied.settledKeys.contains('p') &&
              merged.preferences != null
          ? preferencesFingerprint(merged.preferences!)
          : previous.preferencesFingerprint,
    );
  }

  static WebDavSyncDocument replaceSelected(
    WebDavSyncDocument base,
    WebDavSyncDocument selected, {
    required WebDavSyncSelection selection,
  }) => WebDavSyncDocument(
    history: selection.history ? selected.history : base.history,
    favorites: selection.favorites ? selected.favorites : base.favorites,
    historyTombstones: selection.history
        ? selected.historyTombstones
        : base.historyTombstones,
    favoriteTombstones: selection.favorites
        ? selected.favoriteTombstones
        : base.favoriteTombstones,
    subscriptions: selection.subscriptions
        ? selected.subscriptions
        : base.subscriptions,
    preferences: selection.preferences
        ? selected.preferences
        : base.preferences,
  );
  static String subscriptionFingerprint(WebDavSubscriptionItem item) =>
      jsonEncode([item.url, item.name, item.updatedAt]);
  static String preferencesFingerprint(WebDavPreferences item) =>
      jsonEncode(item.toJson());
  static WebDavSubscriptionItem _pickSubscription(
    WebDavSubscriptionItem a,
    WebDavSubscriptionItem b,
  ) {
    if (a.updatedAt != b.updatedAt) return a.updatedAt > b.updatedAt ? a : b;
    return subscriptionFingerprint(a).compareTo(subscriptionFingerprint(b)) >= 0
        ? a
        : b;
  }

  static WebDavPreferences? _pickPreferences(
    WebDavPreferences? a,
    WebDavPreferences? b,
  ) {
    if (a == null) return b;
    if (b == null) return a;
    if (a.updatedAt != b.updatedAt) return a.updatedAt > b.updatedAt ? a : b;
    return preferencesFingerprint(a).compareTo(preferencesFingerprint(b)) >= 0
        ? a
        : b;
  }

  static bool documentsEqual(WebDavSyncDocument a, WebDavSyncDocument b) =>
      a.encode() == b.encode();

  static Map<String, int> _mergeTombstones(
    Map<String, int> a,
    Map<String, int> b,
  ) {
    final out = Map<String, int>.from(a);
    for (final entry in b.entries) {
      final prev = out[entry.key];
      if (prev == null || entry.value > prev) {
        out[entry.key] = entry.value;
      }
    }
    return out;
  }

  static bool _keyBelongsToKnownSource(String key, Set<String> digests) {
    for (final digest in digests) {
      if (key.startsWith('${_encodePart(digest)}:')) return true;
    }
    return false;
  }

  static WebDavHistoryItem _pickHistory(
    WebDavHistoryItem a,
    WebDavHistoryItem b,
  ) {
    if (a.updatedAt != b.updatedAt) {
      return a.updatedAt > b.updatedAt ? a : b;
    }
    return historyFingerprint(a).compareTo(historyFingerprint(b)) >= 0 ? a : b;
  }

  static WebDavFavoriteItem _pickFavorite(
    WebDavFavoriteItem a,
    WebDavFavoriteItem b,
  ) {
    if (a.updatedAt != b.updatedAt) {
      return a.updatedAt > b.updatedAt ? a : b;
    }
    return favoriteFingerprint(a).compareTo(favoriteFingerprint(b)) >= 0
        ? a
        : b;
  }
}
