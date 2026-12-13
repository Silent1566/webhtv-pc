/// 追剧日历多源公开排期协调器（TMDB 公开 / Bangumi 每日放送 / Trakt 排期）。
///
/// 契约：
/// - `CalendarFeedSource.following` 零网络请求，直接返回空结果；
/// - 按 `(provider, weekStart, credentialScope)` 做内存 TTL 缓存（默认 30 分钟），
///   `forceRefresh: true` 绕过缓存；
/// - 任一数据源失败或未配置不拖垮其余数据源，同时返回脱敏后的错误信息与配置提示标记；
/// - 任何异常均不向外抛，保证日历页只读降级。
library;

import '../core/app_error.dart';
import '../core/following_calendar.dart';
import '../core/tmdb_config.dart';
import 'bangumi_calendar_client.dart';
import 'tmdb_calendar_client.dart';
import 'trakt_calendar_client.dart';

typedef CalendarDiscoveryFetcher = Future<List<CalendarDiscoveryEntry>> Function(
  DateTime weekStart,
  bool refresh,
);

class CalendarDiscoveryResult {
  const CalendarDiscoveryResult({
    this.entries = const [],
    this.needsTmdbConfig = false,
    this.needsTraktConfig = false,
    this.errors = const [],
  });

  static const CalendarDiscoveryResult empty = CalendarDiscoveryResult();

  final List<CalendarDiscoveryEntry> entries;
  final bool needsTmdbConfig;
  final bool needsTraktConfig;
  final List<String> errors;

  String get errorSummary => errors.join(' · ');
  bool get hasNotice => needsTmdbConfig || needsTraktConfig || errors.isNotEmpty;
}

class CalendarDiscoveryService {
  // ignore_for_file: prefer_initializing_formals
  CalendarDiscoveryService({
    required TmdbConfig Function() tmdbConfig,
    required String Function() traktClientId,
    required CalendarDiscoveryFetcher fetchTmdbWeek,
    required Future<List<CalendarDiscoveryEntry>> Function(DateTime anchor) fetchBangumiWeek,
    required Future<List<CalendarDiscoveryEntry>> Function(DateTime weekStart, String clientId) fetchTraktWeek,
    DateTime Function()? clock,
    void Function(String message, {bool warning})? log,
    this.cacheTtl = const Duration(minutes: 30),
  }) : _tmdbConfig = tmdbConfig,
       _traktClientId = traktClientId,
       _fetchTmdbWeek = fetchTmdbWeek,
       _fetchBangumiWeek = fetchBangumiWeek,
       _fetchTraktWeek = fetchTraktWeek,
       _clock = clock ?? DateTime.now,
       _log = log;

  factory CalendarDiscoveryService.live({
    required TmdbConfig Function() tmdbConfig,
    required String Function() traktClientId,
    required TmdbCalendarClient tmdbClient,
    BangumiCalendarClient? bangumiClient,
    TraktCalendarClient? traktClient,
    DateTime Function()? clock,
    void Function(String message, {bool warning})? log,
  }) {
    final bangumi = bangumiClient ?? BangumiCalendarClient(clock: clock);
    final trakt = traktClient ?? TraktCalendarClient();
    return CalendarDiscoveryService(
      tmdbConfig: tmdbConfig,
      traktClientId: traktClientId,
      fetchTmdbWeek: (weekStart, refresh) =>
          tmdbClient.fetchWeek(weekStart, refresh: refresh),
      fetchBangumiWeek: (anchor) => bangumi.fetchWeek(today: anchor),
      fetchTraktWeek: trakt.fetchWeek,
      clock: clock,
      log: log,
    );
  }

  final TmdbConfig Function() _tmdbConfig;
  final String Function() _traktClientId;
  final CalendarDiscoveryFetcher _fetchTmdbWeek;
  final Future<List<CalendarDiscoveryEntry>> Function(DateTime anchor)
  _fetchBangumiWeek;
  final Future<List<CalendarDiscoveryEntry>> Function(
    DateTime weekStart,
    String clientId,
  )
  _fetchTraktWeek;
  final DateTime Function() _clock;
  final void Function(String message, {bool warning})? _log;
  final Duration cacheTtl;

  final Map<String, _CacheBucket> _cache = {};

  void clearCache() => _cache.clear();

  /// 返回指定数据源已缓存的全部发现条目（跨周累积，供月视图同时显示已访问周）。
  List<CalendarDiscoveryEntry> cachedEntriesFor(CalendarFeedSource source) {
    if (!source.hasDiscovery) return const [];
    final nowMs = _clock().millisecondsSinceEpoch;
    final tmdbScope = _tmdbScope(_tmdbConfig());
    final traktScope = _traktScope(_traktClientId());
    final out = <CalendarDiscoveryEntry>[];
    for (final entry in _cache.entries) {
      final bucket = entry.value;
      if (bucket.expiresAtMs <= nowMs) continue;
      if (source.includesTmdb && entry.key.startsWith('tmdb|$tmdbScope|')) {
        out.addAll(bucket.entries);
      } else if (source.includesBangumi && entry.key.startsWith('bangumi|')) {
        out.addAll(bucket.entries);
      } else if (source.includesTrakt &&
          traktScope.isNotEmpty &&
          entry.key.startsWith('trakt|$traktScope|')) {
        out.addAll(bucket.entries);
      }
    }
    return out;
  }

  Future<CalendarDiscoveryResult> load({
    required CalendarFeedSource source,
    required DateTime anchor,
    bool forceRefresh = false,
  }) async {
    if (!source.hasDiscovery) return CalendarDiscoveryResult.empty;
    final watch = Stopwatch()..start();
    final weekStart = followingCalendarWeekStart(anchor);
    final weekKey = _dateKey(weekStart);
    final config = _tmdbConfig();
    final traktId = _traktClientId().trim();
    final nowMs = _clock().millisecondsSinceEpoch;

    var needsTmdb = false;
    var needsTrakt = false;
    final errors = <String>[];
    final tasks = <Future<void>>[];
    final fetched = <CalendarDiscoveryEntry>[];

    if (source.includesTmdb) {
      if (!config.isReady) {
        needsTmdb = true;
      } else {
        final key = 'tmdb|${_tmdbScope(config)}|$weekKey';
        final cached = forceRefresh ? null : _readFresh(key, nowMs);
        if (cached != null) {
          fetched.addAll(cached);
        } else {
          tasks.add(() async {
            try {
              final list = await _fetchTmdbWeek(weekStart, forceRefresh);
              _write(key, list);
              fetched.addAll(list);
            } catch (error) {
              errors.add('TMDB: ${redactError(error, config, traktId)}');
            }
          }());
        }
      }
    }

    if (source.includesBangumi) {
      final todayShanghai = BangumiCalendarClient.shanghaiDateOf(_clock());
      final bgmWeekKey = _dateKey(followingCalendarWeekStart(todayShanghai));
      final key = 'bangumi|$bgmWeekKey';
      final cached = forceRefresh ? null : _readFresh(key, nowMs);
      if (cached != null) {
        fetched.addAll(cached);
      } else {
        tasks.add(() async {
          try {
            final list = await _fetchBangumiWeek(todayShanghai);
            _write(key, list);
            fetched.addAll(list);
          } catch (error) {
            errors.add('Bangumi: ${redactError(error, config, traktId)}');
          }
        }());
      }
    }

    if (source.includesTrakt) {
      if (traktId.isEmpty) {
        needsTrakt = true;
      } else {
        final key = 'trakt|${_traktScope(traktId)}|$weekKey';
        final cached = forceRefresh ? null : _readFresh(key, nowMs);
        if (cached != null) {
          fetched.addAll(cached);
        } else {
          tasks.add(() async {
            try {
              final list = await _fetchTraktWeek(weekStart, traktId);
              _write(key, list);
              fetched.addAll(list);
            } catch (error) {
              errors.add('Trakt: ${redactError(error, config, traktId)}');
            }
          }());
        }
      }
    }

    if (tasks.isNotEmpty) {
      await Future.wait(tasks);
    }
    watch.stop();

    // 合并本次结果与已缓存的其余周（让月视图切换多周后保留已加载排期）。
    final merged = cachedEntriesFor(source);
    final entries = merged.isNotEmpty ? merged : fetched;
    final result = CalendarDiscoveryResult(
      entries: entries,
      needsTmdbConfig: needsTmdb,
      needsTraktConfig: needsTrakt,
      errors: List.unmodifiable(errors),
    );
    final missing = <String>[
      if (needsTmdb) 'tmdb',
      if (needsTrakt) 'trakt',
    ];
    final summary = StringBuffer(
      '多源排期加载 source=${source.name} week=$weekKey '
      'entries=${entries.length} cacheHit=${tasks.isEmpty && !needsTmdb && !needsTrakt} '
      'force=$forceRefresh elapsed=${watch.elapsedMilliseconds}ms',
    );
    if (missing.isNotEmpty) summary.write(' missing=${missing.join(',')}');
    if (errors.isNotEmpty) summary.write(' errors=${result.errorSummary}');
    _log?.call(summary.toString(), warning: errors.isNotEmpty);
    return result;
  }

  List<CalendarDiscoveryEntry>? _readFresh(String key, int nowMs) {
    final bucket = _cache[key];
    if (bucket == null || bucket.expiresAtMs <= nowMs) return null;
    return bucket.entries;
  }

  void _write(String key, List<CalendarDiscoveryEntry> entries) {
    _cache[key] = _CacheBucket(
      entries: List.unmodifiable(entries),
      expiresAtMs: _clock().millisecondsSinceEpoch + cacheTtl.inMilliseconds,
    );
  }

  static String redactError(Object error, TmdbConfig config, String traktId) {
    var text = error is AppError ? error.userMessage : '$error';
    text = text.replaceFirst(RegExp(r'^(Exception|HttpException|FormatException):\s*'), '');
    for (final secret in [config.apiKey, config.accessToken, traktId]) {
      final s = secret.trim();
      if (s.isNotEmpty) text = text.replaceAll(s, '<redacted>');
    }
    return text.trim().isEmpty ? '加载失败' : text.trim();
  }

  static String _tmdbScope(TmdbConfig config) =>
      '${config.apiBase}|${config.language}|${config.apiKey.hashCode}|${config.accessToken.hashCode}';

  static String _traktScope(String clientId) =>
      clientId.isEmpty ? '' : '${clientId.length}:${clientId.hashCode}';

  static String _dateKey(DateTime d) => '${d.year}-${d.month}-${d.day}';
}

class _CacheBucket {
  const _CacheBucket({required this.entries, required this.expiresAtMs});

  final List<CalendarDiscoveryEntry> entries;
  final int expiresAtMs;
}
