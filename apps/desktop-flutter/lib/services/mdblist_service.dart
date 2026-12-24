/// MDBList 多平台评分查询服务。
///
/// 一次请求聚合 IMDb / 烂番茄 / 爆米花 / Metacritic / Trakt / Letterboxd /
/// MyAnimeList / RogerEbert / MDBList 综合评分。没有 Key 或没有有效作品 ID
/// 时一次都不发请求；任何网络/状态码/格式错误只记日志并返回空值，绝不抛异常。
/// 遇 HTTP 429 时按 `Retry-After` 进入内存冷却期，避免继续消耗限额。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/detail_ratings.dart';
import '../core/tmdb_identity.dart';
import 'log_service.dart';

class MdblistService {
  MdblistService({
    http.Client? client,
    this.baseUrl = defaultBaseUrl,
    this.timeout = const Duration(seconds: 8),
    DateTime Function()? now,
    LogService? log,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _now = now ?? DateTime.now,
       // 具名参数 `log` 不能作为初始化形参绑定到私有字段。
       // ignore: prefer_initializing_formals
       _log = log;

  static const String defaultBaseUrl = 'https://api.mdblist.com';

  /// 响应体上限：单作品详情 JSON 通常数 KB，超过此上限视为异常页。
  static const int maxBytes = 512 * 1024;

  /// HTTP 429 未携带或携带非法 `Retry-After` 时的默认冷却时长。
  static const Duration defaultCooldown = Duration(seconds: 60);

  /// HTTP 429 冷却时长上限，避免服务端异常头把服务钉死过久。
  static const Duration maxCooldown = Duration(seconds: 600);

  static final RegExp _imdbIdPattern = RegExp(r'^tt\d+$');
  static final RegExp _apiKeyQueryPattern = RegExp(
    r'apikey=[^&\s)]+',
    caseSensitive: false,
  );

  final String baseUrl;
  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _now;
  final LogService? _log;

  DateTime? _cooldownUntil;
  bool _closed = false;

  /// 当前内存冷却截止时刻（供诊断或测试观察）。
  DateTime? get cooldownUntil => _cooldownUntil;

  /// 查询单部作品的多平台评分。无 Key、无有效 ID、冷却中或失败时返回空值。
  Future<DetailRatingValues> fetch({
    required String apiKey,
    int tmdbId = 0,
    String imdbId = '',
    required TmdbMediaType mediaType,
  }) async {
    if (_closed) return DetailRatingValues.empty;
    final key = apiKey.trim();
    final rawBase = baseUrl.trim();
    if (key.isEmpty || rawBase.isEmpty) return DetailRatingValues.empty;

    final mediaSegment = mediaType == TmdbMediaType.tv ? 'show' : 'movie';
    final String relativePath;
    if (tmdbId > 0) {
      relativePath = 'tmdb/$mediaSegment/$tmdbId';
    } else {
      final cleanImdb = imdbId.trim();
      if (!_imdbIdPattern.hasMatch(cleanImdb)) {
        return DetailRatingValues.empty;
      }
      relativePath = 'imdb/$mediaSegment/$cleanImdb';
    }

    final current = _now();
    final until = _cooldownUntil;
    if (until != null) {
      if (current.isBefore(until)) return DetailRatingValues.empty;
      _cooldownUntil = null;
    }

    final base = Uri.tryParse(rawBase);
    if (base == null ||
        !base.hasAuthority ||
        (base.scheme != 'http' && base.scheme != 'https')) {
      return DetailRatingValues.empty;
    }
    final basePath = base.path.endsWith('/') ? base.path : '${base.path}/';
    final url = base.replace(
      path: '$basePath$relativePath',
      queryParameters: {...base.queryParameters, 'apikey': key},
    );

    try {
      final response = await _client.get(url).timeout(timeout);
      if (_closed) return DetailRatingValues.empty;
      if (response.statusCode == 429) {
        final now = _now();
        final delay = _parseRetryAfter(
          _headerValue(response.headers, 'retry-after'),
          now,
        );
        _cooldownUntil = now.add(delay);
        _log?.warning(
          'MDBList 触发限流（HTTP 429），冷却 ${delay.inSeconds}s',
          scope: 'tmdb',
        );
        return DetailRatingValues.empty;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _log?.warning('MDBList 返回 HTTP ${response.statusCode}', scope: 'tmdb');
        return DetailRatingValues.empty;
      }
      if (response.bodyBytes.length > maxBytes) {
        _log?.warning(
          'MDBList 响应体超出上限（${response.bodyBytes.length} > $maxBytes）',
          scope: 'tmdb',
        );
        return DetailRatingValues.empty;
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) {
        _log?.warning('MDBList 响应体不是 JSON 对象', scope: 'tmdb');
        return DetailRatingValues.empty;
      }
      return parseMdblistRatings(
        decoded.cast<String, Object?>(),
        mediaType: mediaType,
      );
    } catch (error) {
      _log?.warning(
        'MDBList 请求失败：${_redactApiKey(error, key)}',
        scope: 'tmdb',
      );
      return DetailRatingValues.empty;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }

  static String? _headerValue(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }

  static Duration _parseRetryAfter(String? raw, DateTime now) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty) return defaultCooldown;
    final seconds = int.tryParse(text);
    if (seconds != null) {
      if (seconds <= 0) return defaultCooldown;
      final capped = seconds > maxCooldown.inSeconds
          ? maxCooldown.inSeconds
          : seconds;
      return Duration(seconds: capped);
    }
    try {
      final target = HttpDate.parse(text);
      final diff = target.difference(now);
      if (diff <= Duration.zero) return defaultCooldown;
      return diff > maxCooldown ? maxCooldown : diff;
    } catch (_) {
      return defaultCooldown;
    }
  }

  static String _redactApiKey(Object error, String apiKey) {
    var text = '$error';
    if (apiKey.isNotEmpty) {
      text = text.replaceAll(apiKey, '***');
      final encoded = Uri.encodeQueryComponent(apiKey);
      if (encoded != apiKey) {
        text = text.replaceAll(encoded, '***');
      }
    }
    return text.replaceAll(_apiKeyQueryPattern, 'apikey=***');
  }
}
