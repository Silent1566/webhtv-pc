library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/detail_recommendation.dart';
import '../core/home_feed.dart';
import '../core/home_recommendation_signal.dart';
import '../core/tmdb_identity.dart';

/// 下次启动预热包中的单条大推荐完整资源描述（文本、标签、简介、海报与可点击身份）。
class PrewarmedHomeHeroEntry {
  const PrewarmedHomeHeroEntry({
    required this.key,
    required this.bindingKey,
    required this.kind,
    required this.title,
    required this.backdropUrl,
    this.origin,
    this.subtitle = '',
    this.overview = '',
    this.tags = const [],
    this.reason = '',
    this.episodeLabel = '',
    this.posterUrl,
    this.posterFile,
    this.tmdbId = 0,
    this.mediaType = '',
    this.rating = 0,
    this.originCountry = '',
    this.genreIds = const [],
    this.recommendationSource = '',
    this.doubanId,
    this.doubanRating = 0,
    this.credit,
  });

  final String key;
  final String bindingKey;
  final HomeItemKind kind;
  final HomeRecommendationOrigin? origin;
  final String title;
  final String subtitle;
  final String overview;
  final List<String> tags;
  final String reason;
  final String episodeLabel;
  final String backdropUrl;
  final String? posterUrl;
  final String? posterFile;
  final int tmdbId;
  final String mediaType;
  final double rating;
  final String originCountry;
  final List<int> genreIds;
  final String recommendationSource;
  final String? doubanId;
  final double doubanRating;
  final String? credit;

  TmdbIdentity? get tmdbIdentity =>
      TmdbIdentity.of(TmdbMediaType.parse(mediaType), tmdbId);

  /// 为尚未回来的异步推荐/热门条目直接构造可展示且可点击的冷启动 [HomeItem]。
  HomeItem toColdStartItem({
    required String localBackdropUri,
    String? localPosterUri,
  }) {
    final effectivePoster = localPosterUri ?? posterUrl;
    RecommendationEntry? entry;
    if (kind == HomeItemKind.recommend) {
      final parsedType = TmdbMediaType.parse(mediaType) ?? TmdbMediaType.tv;
      final source = recommendationSource == 'douban'
          ? RecommendationSource.douban
          : RecommendationSource.tmdb;
      entry = RecommendationEntry(
        item: TmdbItem(
          tmdbId: tmdbId,
          mediaType: parsedType,
          title: title,
          subtitle: subtitle,
          overview: overview.isEmpty ? null : overview,
          posterUrl: effectivePoster,
          backdropUrl: backdropUrl,
          credit: credit,
          rating: rating,
          tmdbRating: rating,
          originCountry: originCountry,
          genreIds: genreIds,
        ),
        source: source,
        reason: reason,
        doubanId: doubanId,
        doubanRating: doubanRating,
      );
    }
    return HomeItem(
      kind: kind,
      key: key,
      title: title,
      poster: effectivePoster,
      backdrop: localBackdropUri,
      subtitle: subtitle,
      overview: overview,
      tags: tags,
      reason: reason,
      episodeLabel: episodeLabel,
      entry: entry,
    );
  }

  Map<String, Object?> toJson() => {
    'key': key,
    'bindingKey': bindingKey,
    'kind': kind.name,
    if (origin != null) 'origin': origin!.wireName,
    'title': title,
    'subtitle': subtitle,
    'overview': overview,
    'tags': tags,
    'reason': reason,
    'episodeLabel': episodeLabel,
    'backdropUrl': backdropUrl,
    if (posterUrl != null) 'posterUrl': posterUrl,
    if (posterFile != null) 'posterFile': posterFile,
    if (tmdbId > 0) 'tmdbId': tmdbId,
    if (mediaType.isNotEmpty) 'mediaType': mediaType,
    if (rating > 0) 'rating': rating,
    if (originCountry.isNotEmpty) 'originCountry': originCountry,
    if (genreIds.isNotEmpty) 'genreIds': genreIds,
    if (recommendationSource.isNotEmpty)
      'recommendationSource': recommendationSource,
    if (doubanId != null) 'doubanId': doubanId,
    if (doubanRating > 0) 'doubanRating': doubanRating,
    if (credit != null) 'credit': credit,
  };

  static PrewarmedHomeHeroEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'];
    final bindingKey = raw['bindingKey'];
    final kindRaw = raw['kind'];
    final title = raw['title'];
    final backdropUrl = raw['backdropUrl'];
    if (key is! String ||
        key.isEmpty ||
        key.length > 256 ||
        bindingKey is! String ||
        bindingKey.isEmpty ||
        bindingKey.length > 256 ||
        kindRaw is! String ||
        title is! String ||
        title.isEmpty ||
        title.length > 256 ||
        backdropUrl is! String) {
      return null;
    }
    final kind = HomeItemKind.values
        .where((value) => value.name == kindRaw)
        .firstOrNull;
    if (kind == null) return null;
    final safeBackdrop = HomeHeroPrewarmStore.sanitizePublicUrl(backdropUrl);
    if (safeBackdrop == null) return null;
    final rawPosterUrl = raw['posterUrl'];
    final safePosterUrl = rawPosterUrl is String
        ? HomeHeroPrewarmStore.sanitizePublicUrl(rawPosterUrl)
        : null;
    final rawPosterFile = raw['posterFile'];
    final safePosterFile =
        rawPosterFile is String &&
            HomeHeroPrewarmStore.isValidPosterFileName(rawPosterFile)
        ? rawPosterFile
        : null;
    final rawTags = raw['tags'];
    final tags = rawTags is List
        ? [
            for (final tag in rawTags.take(3))
              if (tag is String && tag.trim().isNotEmpty)
                HomeHeroPrewarmStore.clip(tag.trim(), 64),
          ]
        : const <String>[];
    final rawGenreIds = raw['genreIds'];
    final genreIds = rawGenreIds is List
        ? [for (final id in rawGenreIds.take(10)) if (id is int) id]
        : const <int>[];
    return PrewarmedHomeHeroEntry(
      key: key,
      bindingKey: bindingKey,
      kind: kind,
      origin: HomeRecommendationOrigin.parse(raw['origin']),
      title: HomeHeroPrewarmStore.clip(title, 256),
      subtitle: raw['subtitle'] is String
          ? HomeHeroPrewarmStore.clip(raw['subtitle']! as String, 128)
          : '',
      overview: raw['overview'] is String
          ? HomeHeroPrewarmStore.clip(raw['overview']! as String, 2000)
          : '',
      tags: List<String>.unmodifiable(tags),
      reason: raw['reason'] is String
          ? HomeHeroPrewarmStore.clip(raw['reason']! as String, 256)
          : '',
      episodeLabel: raw['episodeLabel'] is String
          ? HomeHeroPrewarmStore.clip(raw['episodeLabel']! as String, 128)
          : '',
      backdropUrl: safeBackdrop,
      posterUrl: safePosterUrl,
      posterFile: safePosterFile,
      tmdbId: raw['tmdbId'] is int ? raw['tmdbId']! as int : 0,
      mediaType: raw['mediaType'] is String ? raw['mediaType']! as String : '',
      rating: raw['rating'] is num ? (raw['rating']! as num).toDouble() : 0,
      originCountry: raw['originCountry'] is String
          ? HomeHeroPrewarmStore.clip(raw['originCountry']! as String, 16)
          : '',
      genreIds: List<int>.unmodifiable(genreIds),
      recommendationSource: raw['recommendationSource'] is String
          ? raw['recommendationSource']! as String
          : '',
      doubanId: raw['doubanId'] is String
          ? HomeHeroPrewarmStore.clip(raw['doubanId']! as String, 64)
          : null,
      doubanRating: raw['doubanRating'] is num
          ? (raw['doubanRating']! as num).toDouble()
          : 0,
      credit: raw['credit'] is String
          ? HomeHeroPrewarmStore.clip(raw['credit']! as String, 128)
          : null,
    );
  }
}

/// 首页大推荐全量（最多 12 条）下次启动预热包存储。
///
/// 与 `home-hero-startup-v1` / `home-hero-session-v1` 独立隔离，互不干扰；
/// 全部读写均在后台 Isolate 原子执行，不阻塞 UI 线程。
class HomeHeroPrewarmStore {
  HomeHeroPrewarmStore({
    required Directory directory,
    DateTime Function()? clock,
  }) : _directory = Directory(
         p.join(p.absolute(directory.path), 'home-hero-prewarm-v1'),
       ),
       _clock = clock ?? DateTime.now {
    _writer = _writers.putIfAbsent(p.normalize(_directory.path), _PrewarmWriter.new);
  }

  static const int maxEntries = 12;
  static const int maxBundleBytes = 256 * 1024;
  static const int maxPosterBytes = 1024 * 1024;
  static const Duration ttl = Duration(days: 7);
  static final _posterFilePattern = RegExp(r'^[a-f0-9]{64}\.(png|jpg|webp)$');
  static final _tempPattern = RegExp(
    r'^(bundle\.json|[a-f0-9]{64}\.(png|jpg|webp))\.\d+\.tmp$',
  );

  final Directory _directory;
  final DateTime Function() _clock;
  late final _PrewarmWriter _writer;
  static final _writers = <String, _PrewarmWriter>{};

  String posterPathFor(String posterFile) =>
      p.join(_directory.path, posterFile);

  /// 在后台 Isolate 中读取指定 scope 下未过期的预热包。
  Future<List<PrewarmedHomeHeroEntry>> readAsync(String scope) {
    final generation = _writer.generation;
    final dirPath = _directory.path;
    final nowMs = _clock().millisecondsSinceEpoch;
    Future<List<PrewarmedHomeHeroEntry>> runRead() async {
      if (generation != _writer.generation || !_validScope(scope)) {
        return <PrewarmedHomeHeroEntry>[];
      }
      final rawList = await _runReadBundle(dirPath, scope, nowMs);
      if (generation != _writer.generation) return <PrewarmedHomeHeroEntry>[];
      return [
        for (final raw in rawList)
          ?PrewarmedHomeHeroEntry.fromJson(raw),
      ];
    }

    final prev = _writer.tail;
    final reading = prev == null ? runRead() : prev.then((_) => runRead());
    final nextTail = reading.then<void>((_) {}, onError: (Object _) {});
    _writer.tail = nextTail;
    nextTail.whenComplete(() {
      if (identical(_writer.tail, nextTail)) _writer.tail = null;
    });
    return reading.catchError((Object _) => <PrewarmedHomeHeroEntry>[]);
  }

  /// 异步原子写入全量预热包与可选的本地海报缓存，并自动清理孤儿文件。
  Future<void> save(
    String scope,
    Iterable<PrewarmedHomeHeroEntry> entries, {
    Map<String, Uint8List> postersByUrl = const {},
    Iterable<String> retainedPosterFiles = const [],
  }) {
    final retained = retainedPosterFiles
        .where(isValidPosterFileName)
        .toSet()
        .take(maxEntries)
        .toSet();
    final generation = ++_writer.generation;
    final nowMs = _clock().millisecondsSinceEpoch;
    return _enqueue(() async {
      if (generation != _writer.generation || !_validScope(scope)) return;
      final sanitized = <Map<String, Object?>>[];
      final seen = <String>{};
      final posterTransfers = <String, TransferableTypedData>{};
      for (final entry in entries) {
        if (sanitized.length >= maxEntries) break;
        if (!seen.add(entry.key)) continue;
        final safeBackdrop = sanitizePublicUrl(entry.backdropUrl);
        if (safeBackdrop == null) continue;
        final safePoster = entry.posterUrl == null
            ? null
            : sanitizePublicUrl(entry.posterUrl!);
        String? posterFile = entry.posterFile;
        if (safePoster != null) {
          final bytes = postersByUrl[entry.posterUrl] ?? postersByUrl[safePoster];
          if (bytes != null && bytes.isNotEmpty && bytes.length <= maxPosterBytes) {
            final format = _detectImageFormat(bytes);
            if (format != null) {
              final digest = sha256.convert(bytes).toString();
              posterFile = '$digest.$format';
              posterTransfers.putIfAbsent(
                posterFile,
                () => TransferableTypedData.fromList([bytes]),
              );
            }
          }
        }
        final normalized = PrewarmedHomeHeroEntry(
          key: clip(entry.key, 256),
          bindingKey: clip(entry.bindingKey, 256),
          kind: entry.kind,
          origin: entry.origin,
          title: clip(entry.title, 256),
          subtitle: clip(entry.subtitle, 128),
          overview: clip(entry.overview, 2000),
          tags: [for (final t in entry.tags.take(3)) clip(t, 64)],
          reason: clip(entry.reason, 256),
          episodeLabel: clip(entry.episodeLabel, 128),
          backdropUrl: safeBackdrop,
          posterUrl: safePoster,
          posterFile: posterFile != null && isValidPosterFileName(posterFile)
              ? posterFile
              : null,
          tmdbId: entry.tmdbId,
          mediaType: entry.mediaType,
          rating: entry.rating,
          originCountry: clip(entry.originCountry, 16),
          genreIds: entry.genreIds.take(10).toList(),
          recommendationSource: entry.recommendationSource,
          doubanId: entry.doubanId == null ? null : clip(entry.doubanId!, 64),
          doubanRating: entry.doubanRating,
          credit: entry.credit == null ? null : clip(entry.credit!, 128),
        );
        sanitized.add(normalized.toJson());
      }
      if (sanitized.isEmpty || generation != _writer.generation) return;
      final serial = _writer.serial;
      _writer.serial += maxEntries + 2;
      final dirPath = _directory.path;
      await _runCommitBundle(
        dirPath,
        scope,
        nowMs,
        sanitized,
        posterTransfers,
        serial,
        retained,
      );
    });
  }

  Future<void> clear() {
    ++_writer.generation;
    final dirPath = _directory.path;
    return _enqueue(() => _runClearBundle(dirPath));
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final prev = _writer.tail;
    final future = prev == null ? action() : prev.then((_) => action());
    final nextTail = future.catchError((Object _) {});
    _writer.tail = nextTail;
    nextTail.whenComplete(() {
      if (identical(_writer.tail, nextTail)) _writer.tail = null;
    });
    return nextTail;
  }

  static bool isValidPosterFileName(String name) =>
      _posterFilePattern.hasMatch(name) && p.basename(name) == name;

  static bool _validScope(String scope) =>
      scope.isNotEmpty &&
      scope.length <= 256 &&
      RegExp(r'^[A-Za-z0-9._:-]+$').hasMatch(scope) &&
      !scope.contains('..');

  static String? sanitizePublicUrl(String source) {
    if (source.length > 4096 || RegExp(r'[\x00-\x20\x7f]').hasMatch(source)) {
      return null;
    }
    final uri = Uri.tryParse(source);
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    for (final key in uri.queryParametersAll.keys) {
      final normalized = key.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
      if (RegExp(
            r'auth|token|secret|password|passwd|credential|signature|session|cookie|apikey|accesskey|privatekey',
          ).hasMatch(normalized) ||
          ['key', 'sig', 'jwt', 'policy', 'code'].contains(normalized)) {
        return null;
      }
    }
    return uri.removeFragment().toString();
  }

  static String clip(String value, int limit) {
    if (value.length <= limit) return value;
    var end = limit;
    if (value.codeUnitAt(end - 1) >= 0xd800 &&
        value.codeUnitAt(end - 1) <= 0xdbff) {
      end--;
    }
    return value.substring(0, end);
  }

  static String? _detectImageFormat(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 137 &&
        bytes[1] == 80 &&
        bytes[2] == 78 &&
        bytes[3] == 71) {
      return 'png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return 'jpg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 82 &&
        bytes[1] == 73 &&
        bytes[2] == 70 &&
        bytes[3] == 70 &&
        bytes[8] == 87 &&
        bytes[9] == 69 &&
        bytes[10] == 66 &&
        bytes[11] == 80) {
      return 'webp';
    }
    return null;
  }
}

class _PrewarmWriter {
  Future<void>? tail;
  int generation = 0;
  int serial = 0;
}

Future<List<Map<String, Object?>>> _runReadBundle(
  String dirPath,
  String scope,
  int nowMs,
) => Isolate.run(() => _readBundleSync(dirPath, scope, nowMs));

Future<void> _runCommitBundle(
  String dirPath,
  String scope,
  int nowMs,
  List<Map<String, Object?>> entries,
  Map<String, TransferableTypedData> posters,
  int startSerial,
  Set<String> retainedPosterFiles,
) => Isolate.run(
  () => _commitBundleSync(
    dirPath, scope, nowMs, entries, posters, startSerial, retainedPosterFiles,
  ),
);

Future<void> _runClearBundle(String dirPath) =>
    Isolate.run(() => _clearBundleSync(dirPath));

bool _isSafeDirectory(Directory directory, {required bool create}) {
  var current = p.normalize(p.absolute(directory.path));
  while (true) {
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      return false;
    }
    final parent = p.dirname(current);
    if (parent == current) break;
    current = parent;
  }
  if (create) directory.createSync(recursive: true);
  return FileSystemEntity.typeSync(directory.path, followLinks: false) ==
      FileSystemEntityType.directory;
}

List<Map<String, Object?>> _readBundleSync(
  String dirPath,
  String scope,
  int nowMs,
) {
  try {
    final directory = Directory(dirPath);
    if (!_isSafeDirectory(directory, create: false)) return const [];
    final file = File(p.join(dirPath, 'bundle.json'));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return const [];
    }
    final stat = file.statSync();
    if (stat.size <= 0 || stat.size > HomeHeroPrewarmStore.maxBundleBytes) {
      return const [];
    }
    final raw = jsonDecode(utf8.decode(file.readAsBytesSync()));
    if (raw is! Map) return const [];
    final scopeHash = sha256.convert(utf8.encode(scope)).toString();
    final generatedAtMs = raw['generatedAtMs'];
    if (raw['version'] != 1 ||
        raw['scope'] != scopeHash ||
        generatedAtMs is! int ||
        raw['entries'] is! List) {
      return const [];
    }
    final age = nowMs - generatedAtMs;
    if (age < 0 || age > HomeHeroPrewarmStore.ttl.inMilliseconds) {
      return const [];
    }
    final result = <Map<String, Object?>>[];
    for (final item in (raw['entries'] as List).take(HomeHeroPrewarmStore.maxEntries)) {
      if (item is Map) {
        final map = Map<String, Object?>.from(item.cast<Object?, Object?>());
        final posterFile = map['posterFile'];
        if (posterFile is String &&
            HomeHeroPrewarmStore.isValidPosterFileName(posterFile)) {
          final target = File(p.join(dirPath, posterFile));
          if (FileSystemEntity.typeSync(target.path, followLinks: false) !=
              FileSystemEntityType.file) {
            map.remove('posterFile');
          }
        } else {
          map.remove('posterFile');
        }
        result.add(map);
      }
    }
    return result;
  } catch (_) {
    return const [];
  }
}

void _commitBundleSync(
  String dirPath,
  String scope,
  int nowMs,
  List<Map<String, Object?>> entries,
  Map<String, TransferableTypedData> posters,
  int startSerial,
  Set<String> retainedPosterFiles,
) {
  try {
    final directory = Directory(dirPath);
    if (!_isSafeDirectory(directory, create: true)) return;
    var serial = startSerial;
    void atomicWrite(String name, List<int> bytes) {
      final target = File(p.join(dirPath, name));
      final type = FileSystemEntity.typeSync(target.path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const FileSystemException('Unsafe prewarm target');
      }
      final tmp = File(p.join(dirPath, '$name.${++serial}.tmp'));
      try {
        tmp.createSync(exclusive: true);
        tmp.writeAsBytesSync(bytes, flush: true);
        tmp.renameSync(target.path);
      } finally {
        if (FileSystemEntity.typeSync(tmp.path, followLinks: false) ==
            FileSystemEntityType.file) {
          tmp.deleteSync();
        }
      }
    }

    final keepPosters = <String>{...retainedPosterFiles};
    for (final entry in entries) {
      final posterFile = entry['posterFile'];
      if (posterFile is String &&
          HomeHeroPrewarmStore.isValidPosterFileName(posterFile)) {
        final transfer = posters[posterFile];
        if (transfer != null) {
          final bytes = transfer.materialize().asUint8List();
          if (bytes.isNotEmpty && bytes.length <= HomeHeroPrewarmStore.maxPosterBytes) {
            atomicWrite(posterFile, bytes);
            keepPosters.add(posterFile);
            continue;
          }
        }
        final existing = File(p.join(dirPath, posterFile));
        if (FileSystemEntity.typeSync(existing.path, followLinks: false) ==
            FileSystemEntityType.file) {
          keepPosters.add(posterFile);
        } else {
          entry.remove('posterFile');
        }
      }
    }

    final scopeHash = sha256.convert(utf8.encode(scope)).toString();
    final payload = utf8.encode(
      jsonEncode({
        'version': 1,
        'scope': scopeHash,
        'generatedAtMs': nowMs,
        'entries': entries,
      }),
    );
    if (payload.length > HomeHeroPrewarmStore.maxBundleBytes) return;
    atomicWrite('bundle.json', payload);
    _prunePrewarmFiles(directory, keepPosters);
  } catch (_) {
    // Best effort: preserve existing valid bundle on write failure.
  }
}

void _clearBundleSync(String dirPath) {
  try {
    final directory = Directory(dirPath);
    if (!_isSafeDirectory(directory, create: false)) return;
    final bundle = File(p.join(dirPath, 'bundle.json'));
    if (FileSystemEntity.typeSync(bundle.path, followLinks: false) ==
        FileSystemEntityType.file) {
      bundle.deleteSync();
    }
    _prunePrewarmFiles(directory, const {});
  } catch (_) {}
}

void _prunePrewarmFiles(Directory directory, Set<String> keepPosters) {
  for (final entity in directory.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    final isOrphanPoster =
        HomeHeroPrewarmStore.isValidPosterFileName(name) &&
        !keepPosters.contains(name);
    final isTemp = HomeHeroPrewarmStore._tempPattern.hasMatch(name);
    if ((isOrphanPoster || isTemp) &&
        FileSystemEntity.typeSync(entity.path, followLinks: false) ==
            FileSystemEntityType.file) {
      try {
        File(entity.path).deleteSync();
      } catch (_) {}
    }
  }
}
