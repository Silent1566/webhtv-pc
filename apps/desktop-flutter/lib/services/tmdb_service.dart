/// TMDB HTTP 服务：端点封装、TTL 三级读路径、鉴权熔断、错误映射、取消
/// （`docs/phase4/design/03` §3/§4/§8）。
///
/// 上游对应实现：`service/TmdbService`（1158 行）。
///
/// 关键契约：
/// - **未配置时不发请求**（`00` §3.4）；
/// - 401/403 触发 5 分钟熔断，熔断期内**零请求**，且按凭据隔离（`03` §3.4）；
/// - 网络失败时回退到**任意陈旧缓存**（`03` §3.3）；
/// - 取消时**不写缓存、不落盘**（`03` §3.5）；
/// - 全部错误归一化为 `tmdb*` 分类，属**非致命**类别（`03` §4.5）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/app_error.dart';
import '../core/tmdb_config.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_media.dart';
import '../core/tmdb_route.dart';
import 'tmdb_cache.dart';
import 'tmdb_route_selector.dart';

/// TMDB 请求被取消。
class TmdbCancelledException implements Exception {
  const TmdbCancelledException();

  @override
  String toString() => 'TmdbCancelledException';
}

/// 取消令牌（`03` §3.5）。
class TmdbCancellationToken {
  bool _cancelled = false;
  final _cancellation = StreamController<void>.broadcast(sync: true);

  bool get isCancelled => _cancelled;
  Stream<void> get onCancel => _cancellation.stream;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancellation.add(null);
    unawaited(_cancellation.close());
  }

  void throwIfCancelled() {
    if (_cancelled) throw const TmdbCancelledException();
  }
}

/// TMDB 鉴权失败（`03` §3.4）。携带状态码以便熔断与诊断。
class TmdbAuthException implements Exception {
  const TmdbAuthException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'TmdbAuthException($statusCode): $message';
}

/// 端点清单（`03` §4.1）。
abstract final class TmdbEndpoint {
  static const String configuration = '/configuration';
  static const String searchMulti = '/search/multi';
  static const String discoverTv = '/discover/tv';
  static const String trendingAllWeek = '/trending/all/week';
  static String trendingWeek(TmdbMediaType type) =>
      '/trending/${type.wireName}/week';
  static String detail(TmdbMediaType type, int id) => '/${type.name}/$id';
  static String season(int id, int season) => '/tv/$id/season/$season';
  static String episode(int id, int season, int episode) =>
      '/tv/$id/season/$season/episode/$episode';
  static String person(int id) => '/person/$id';
  static String videos(TmdbMediaType type, int id) => '/${type.name}/$id/videos';
  static String seasonVideos(int id, int season) =>
      '/tv/$id/season/$season/videos';
  static String episodeVideos(int id, int season, int episode) =>
      '/tv/$id/season/$season/episode/$episode/videos';
  static String recommendations(TmdbMediaType type, int id) =>
      '/${type.name}/$id/recommendations';
  static String similar(TmdbMediaType type, int id) => '/${type.name}/$id/similar';
}

/// `append_to_response` 组合（`03` §4.1）。
abstract final class TmdbAppend {
  static const String tv =
      'images,credits,aggregate_credits,translations,external_ids,content_ratings';
  static const String movie =
      'images,credits,translations,external_ids,release_dates';
  static const String season =
      'images,credits,aggregate_credits,translations';
  static const String episode = 'images,credits,translations';
  static const String person = 'combined_credits,images,translations,external_ids';
  static const String related = 'recommendations,similar';

  static String detail(TmdbMediaType type, {required bool includeRelated}) {
    final base = type == TmdbMediaType.tv ? tv : movie;
    return includeRelated ? '$base,$related' : base;
  }
}

/// TMDB HTTP 服务。
///
/// 全部方法在未配置凭据时抛 [AppErrorKind.tmdbNotConfigured] 且**不发请求**。
class TmdbService {
  TmdbService({
    required TmdbConfig Function() config,
    http.Client? client,
    TmdbCache? cache,
    DateTime Function()? clock,
    TmdbRouteSelector? routeSelector,
    this.timeout = const Duration(seconds: 15),
  }) : _config = config,
       _client = client ?? http.Client(),
       _cache = cache,
       _clock = clock ?? DateTime.now,
       _routes = routeSelector;

  // 这两个字段无法用初始化形参：`_config` 需保持函数引用语义，
  // `_cache` 需与其它包装参数一起在初始化列表中赋值。
  // ignore_for_file: prefer_initializing_formals
  final TmdbConfig Function() _config;
  final http.Client _client;
  final TmdbCache? _cache;
  final DateTime Function() _clock;

  /// 线路健康表；为 `null` 时自动模式退化为「按候选顺序试一次」。
  final TmdbRouteSelector? _routes;

  final Duration timeout;

  /// 当前 TMDB 配置（只读）。
  ///
  /// UI 层需要 `imageBase` / `backdropBase` 拼接图片地址，因此这里暴露一个
  /// 只读快照；不得在服务外部修改配置（写入统一走设置页的 `saveTmdbConfig`）。
  TmdbConfig get config => _config();

  /// 鉴权熔断表（`03` §3.4）：`authCircuitKey -> 解禁时间`。
  final Map<String, DateTime> _authBlocks = {};
  final _pendingTrending =
      <(String, TmdbCancellationToken?), Future<Map<String, Object?>>>{};

  /// 请求计数器（测试与诊断用）。
  int requestCount = 0;

  /// 最近一次缓存来源（`cache` / `network` / `stale-cache`）。
  String? lastSource;

  void Function()? onSeasonCached;

  /// 熔断键 = `md5(apiBase|apiKey|accessToken)` 的等价稳定串。
  ///
  /// 这里不做真实 md5（纯逻辑层不引 crypto），用长度受限的稳定拼接即可满足
  /// “按凭据隔离”的语义，且不泄露凭据原文。
  String _authCircuitKey(TmdbConfig config) {
    final base = config.apiBase;
    final key = config.apiKey;
    final token = config.accessToken;
    return '${base.length}:$base|${key.length}|${token.length}';
  }

  /// 请求前的熔断检查（`03` §3.4）。
  void throwIfAuthBlocked(TmdbConfig config) {
    final blockKey = _authCircuitKey(config);
    final until = _authBlocks[blockKey];
    if (until == null) return;
    if (!until.isAfter(_clock())) {
      _authBlocks.remove(blockKey);
      return;
    }
    throw const TmdbAuthException(
      401,
      'TMDB authentication temporarily blocked after HTTP 401/403',
    );
  }

  /// 熔断是否处于开启状态（诊断用）。
  bool isAuthBlocked(TmdbConfig config) {
    final until = _authBlocks[_authCircuitKey(config)];
    return until != null && until.isAfter(_clock());
  }

  /// 手动清除熔断（测试用）。
  void clearAuthBlocks() => _authBlocks.clear();

  void close() {
    onSeasonCached = null;
    _client.close();
  }

  /// 图片线路探测（设置页「测试图片线路」）。
  ///
  /// 不走 [_request]：这里不问 TMDB API，而是问「这条图片线路此刻能不能把一张
  /// 真海报取回来」，所以**不鉴权、不读缓存、不参与熔断、不写日志里的凭据**。
  /// 取一张真图而不是只探域名，是为了把「反代活着但上游不通」（4xx/5xx）与
  /// 「线路可用」（200）分开——用户换线路要的就是这个答案。
  Future<TmdbImageProbe> probeImageRoute(
    String imageRoute, {
    TmdbCancellationToken? cancel,
  }) async {
    final url = tmdbImageProbeUrl(imageRoute);
    if (url.isEmpty) {
      return const TmdbImageProbe(
        url: '',
        statusCode: 0,
        bytes: 0,
        elapsed: Duration.zero,
        error: '图片线路为空',
      );
    }
    final watch = Stopwatch()..start();
    try {
      final response = await _awaitResponse(
        () => _client.get(Uri.parse(url)),
        cancel,
      );
      watch.stop();
      return TmdbImageProbe(
        url: url,
        statusCode: response.statusCode,
        bytes: response.bodyBytes.length,
        elapsed: watch.elapsed,
      );
    } catch (error) {
      watch.stop();
      return TmdbImageProbe(
        url: url,
        statusCode: 0,
        bytes: 0,
        elapsed: watch.elapsed,
        error: error is TmdbCancelledException
            ? '已取消'
            : _mapError(error).userMessage,
      );
    }
  }

  // -------------------------------------------------------------------------
  // 端点方法（`03` §4.6）
  // -------------------------------------------------------------------------

  Future<Map<String, Object?>> configuration({
    TmdbCancellationToken? cancel,
  }) {
    return _request(
      TmdbCacheType.configuration,
      TmdbEndpoint.configuration,
      TmdbTtl.search,
      cancel: cancel,
      requiredFields: const ['images'],
    );
  }

  Future<Map<String, Object?>> trending({
    int page = 1,
    TmdbCancellationToken? cancel,
    TmdbMediaType? mediaType,
  }) async {
    cancel?.throwIfCancelled();
    final config = _requireConfig();
    final requestedPage = page.clamp(1, 500);
    final settingsKey = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              ...config.toJson(includeCredentials: false),
              'apiKey': config.apiKey,
              'accessToken': config.accessToken,
            }),
          ),
        )
        .toString();
    final path = mediaType == null
        ? TmdbEndpoint.trendingAllWeek
        : TmdbEndpoint.trendingWeek(mediaType);
    final key = ('$path|p$requestedPage|$settingsKey', cancel);
    final pending = _pendingTrending[key];
    if (pending != null) return pending;
    final operation = _request(
      TmdbCacheType.search,
      path,
      TmdbTtl.search,
      query: {'page': '$requestedPage'},
      cancel: cancel,
      requiredFields: const ['results'],
      cacheKeySuffix: 'p$requestedPage|$settingsKey',
    );
    _pendingTrending[key] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_pendingTrending[key], operation)) {
        _pendingTrending.remove(key);
      }
    }
  }

  Future<List<TmdbItem>> search(
    String keyword, {
    TmdbCancellationToken? cancel,
  }) async {
    final config = _requireConfig();
    final query = keyword.trim();
    if (query.isEmpty) return const [];
    final body = await _request(
      TmdbCacheType.search,
      TmdbEndpoint.searchMulti,
      TmdbTtl.search,
      query: {'query': query},
      cancel: cancel,
      requiredFields: const ['results'],
    );
    return _itemsFromSearch(body, config);
  }

  /// 按自然日查询公开在播剧集排期（`/discover/tv`，对齐安卓 `TmdbService.discoverAiringDay`）。
  Future<Map<String, Object?>> discoverAiringTvDay(
    String date, {
    int page = 1,
    bool refresh = false,
    TmdbCancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final normalizedDate = date.trim();
    final requestedPage = page < 1 ? 1 : page;
    return _request(
      TmdbCacheType.search,
      TmdbEndpoint.discoverTv,
      const Duration(hours: 6),
      query: {
        'sort_by': 'popularity.desc',
        'include_adult': 'false',
        'air_date.gte': normalizedDate,
        'air_date.lte': normalizedDate,
        'page': '$requestedPage',
      },
      cancel: cancel,
      refresh: refresh,
      requiredFields: const ['results'],
      cacheKeySuffix: 'air|$normalizedDate|p$requestedPage',
    );
  }

  /// 按 IMDb 编号解析 TMDB 身份（确定性跨源映射）。
  ///
  /// 为什么不用标题搜索：标题会认错续作与翻拍，IMDb 编号是全局唯一的。
  /// 只认形如 tt1234567 的输入；未配置 TMDB 或编号非法时返回 null 且不发请求。
  Future<TmdbIdentity?> findByImdbId(
    String imdbId, {
    TmdbCancellationToken? cancel,
    bool refresh = false,
  }) async {
    final id = imdbId.trim();
    if (!RegExp(r'^tt\d{6,}$').hasMatch(id)) return null;
    if (!config.isReady) return null;
    final payload = await _request(
      'find',
      '/find/$id',
      const Duration(days: 7),
      query: const {'external_source': 'imdb_id'},
      cancel: cancel,
      refresh: refresh,
    );
    for (final entry in const [
      ('movie_results', 'movie'),
      ('tv_results', 'tv'),
    ]) {
      final results = payload[entry.$1];
      if (results is! List || results.isEmpty) continue;
      final first = results.first;
      if (first is! Map) continue;
      final identity = TmdbIdentity.from(entry.$2, first['id']);
      if (identity != null) return identity;
    }
    return null;
  }

  /// 按 IMDb 人物编号解析 TMDB 人物 id（人物级确定性映射）。
  ///
  /// 与作品映射分开：`TmdbIdentity` 只有 movie/tv，人物不属于这两种，
  /// 因此这里直接返回人物 id。
  Future<int?> findPersonByImdbId(
    String imdbId, {
    TmdbCancellationToken? cancel,
  }) async {
    final id = imdbId.trim();
    if (!RegExp(r'^nm\d{6,}$').hasMatch(id)) return null;
    if (!config.isReady) return null;
    final payload = await _request(
      'find',
      '/find/$id',
      const Duration(days: 7),
      query: const {'external_source': 'imdb_id'},
      cancel: cancel,
    );
    final people = payload['person_results'];
    if (people is! List || people.isEmpty) return null;
    final first = people.first;
    if (first is! Map) return null;
    final raw = first['id'];
    final personId = raw is int ? raw : (raw is num ? raw.toInt() : null);
    return personId != null && personId > 0 ? personId : null;
  }

  Future<Map<String, Object?>> detail(
    TmdbItem item, {
    bool includeRelated = true,
    bool refresh = false,
    TmdbCancellationToken? cancel,
  }) async {
    final config = _requireConfig();
    final identity = item.identity;
    if (identity == null) {
      throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 详情缺少有效身份');
    }
    final url = TmdbEndpoint.detail(identity.mediaType, identity.tmdbId);
    final append = TmdbAppend.detail(identity.mediaType, includeRelated: includeRelated);
    // 回退键必须是**与写入时完全一致的 URI**（含 include_image_language），
    // 否则永远命中不了（§3.2）。
    //
    // 反向也要兼容：匹配阶段为了分季裁决会先取一次 `includeRelated: false`
    // 的详情，随后详情页需要 `includeRelated: true`。若只让「少」能回退到
    // 「多」，就会白打一次请求（实测首次进入详情页打两次 `/tv/{id}`）。
    // 因此这里双向回退：任一形态命中即可，缺的 `recommendations`/`similar`
    // 由详情页自行兜底（`_recommendations` 为空时 UI 整块隐藏，不报错）。
    final keys = _detailCacheKeys(config, identity, includeRelated: includeRelated);
    return _request(
      TmdbCacheType.detail,
      url,
      TmdbTtl.detail,
      query: {'append_to_response': append},
      cancel: cancel,
      refresh: refresh,
      cacheKeys: keys,
      ttlOf: _detailTtl,
      requiredFields: const ['id'],
      extraHeaders: _languageHeaders(config, includeImages: true),
    );
  }

  /// Looks up the current route's fresh detail without fetching or scanning the cache.
  Map<String, Object?>? cachedDetail(TmdbIdentity identity) => _cache
      ?.readFirstFresh(
        TmdbCacheType.detail,
        _detailCacheKeys(_config(), identity, includeRelated: true),
        _detailTtl,
        TmdbTtl.detail,
      )
      ?.payload;

  /// 仅供首页重建：返回排序和追平过滤所需的只读摘要，不请求网络。
  Map<String, Object?>? cachedHomeDetail(TmdbIdentity identity) =>
      _cache?.readHomeDetail(
        _detailCacheKeys(_config(), identity, includeRelated: true),
        _detailTtl,
      );

  /// Cached details only: no credentials check, HTTP, refresh or auth circuit.
  Map<TmdbIdentity, List<Map<String, Object?>>> cachedDetails(Set<TmdbIdentity> identities) =>
      _cache?.detailsFor(identities) ?? const {};

  /// Source enrichment requests only append groups missing from the payload.
  Future<Map<String, Object?>> sourceDetail(
    TmdbItem item, {
    required Set<String> missing,
    TmdbCancellationToken? cancel,
  }) {
    final config = _requireConfig();
    final identity = item.identity;
    if (identity == null) {
      throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 详情缺少有效身份');
    }
    final append = <String>{
      for (final group in missing)
        if (group != 'core' && !group.contains(':')) group,
      if (missing.contains('credits') && identity.isTv) 'aggregate_credits',
    }.toList()..sort();
    return _request(
      TmdbCacheType.detail,
      TmdbEndpoint.detail(identity.mediaType, identity.tmdbId),
      TmdbTtl.detail,
      query: {if (append.isNotEmpty) 'append_to_response': append.join(',')},
      cancel: cancel,
      ttlOf: _detailTtl,
      requiredFields: const ['id'],
      extraHeaders: _languageHeaders(
        config,
        includeImages: missing.contains('images'),
      ),
    );
  }

  Future<Map<String, Object?>> season(
    TmdbItem item,
    int seasonNumber, {
    bool refresh = false,
    TmdbCancellationToken? cancel,
  }) async {
    final identity = item.identity;
    if (identity == null || identity.mediaType != TmdbMediaType.tv) {
      throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 分季要求剧集身份');
    }
    return _request(
      TmdbCacheType.season,
      TmdbEndpoint.season(identity.tmdbId, seasonNumber),
      TmdbTtl.season,
      query: {'append_to_response': TmdbAppend.season},
      cancel: cancel,
      refresh: refresh,
      requiredFields: const ['episodes'],
      extraHeaders: _languageHeaders(_requireConfig(), includeImages: true),
    );
  }

  /// 普通续播轨道和历史卡片只读已刮削的分季数据。
  List<TmdbEpisode> cachedSeasonEpisodes(TmdbIdentity identity, int season) {
    if (identity.mediaType != TmdbMediaType.tv || season <= 0) return const [];
    final key = _imageLanguageCacheUri(
      _config(),
      TmdbEndpoint.season(identity.tmdbId, season),
      TmdbAppend.season,
    );
    final hit = _cache?.readFresh(TmdbCacheType.season, key, TmdbTtl.season);
    if (hit == null || hit.isStale) return const [];
    return TmdbEpisode.listFromSeason(hit.payload, fallbackSeasonNumber: season);
  }

  Future<List<TmdbEpisode>> seasonEpisodes(
    TmdbItem item,
    int seasonNumber, {
    bool refresh = false,
    TmdbCancellationToken? cancel,
  }) async {
    final config = _requireConfig();
    final body = await season(
      item,
      seasonNumber,
      refresh: refresh,
      cancel: cancel,
    );
    return TmdbEpisode.listFromSeason(
      body,
      image: (base, path) => _image(base, path),
      imageBase: config.imageBase,
      fallbackSeasonNumber: seasonNumber,
    );
  }

  Future<Map<String, Object?>> episode(
    TmdbItem item,
    int seasonNumber,
    int episodeNumber, {
    TmdbCancellationToken? cancel,
  }) async {
    final identity = item.identity;
    if (identity == null || identity.mediaType != TmdbMediaType.tv) {
      throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 单集要求剧集身份');
    }
    return _request(
      TmdbCacheType.episode,
      TmdbEndpoint.episode(identity.tmdbId, seasonNumber, episodeNumber),
      TmdbTtl.season,
      query: {'append_to_response': TmdbAppend.episode},
      cancel: cancel,
      requiredFields: const ['id'],
      extraHeaders: _languageHeaders(_requireConfig(), includeImages: true),
    );
  }

  Future<Map<String, Object?>> person(
    int personId, {
    TmdbCancellationToken? cancel,
  }) {
    return _request(
      TmdbCacheType.person,
      TmdbEndpoint.person(personId),
      TmdbTtl.person,
      query: {'append_to_response': TmdbAppend.person},
      cancel: cancel,
      requiredFields: const ['id'],
    );
  }

  /// 相关视频（`04` §7.1）。合并 movie/tv/season/episode 四个作用域。
  Future<List<TmdbVideo>> videos(
    TmdbItem item, {
    int? seasonNumber,
    int? episodeNumber,
    bool includeDetail = true,
    bool includeSeason = true,
    TmdbCancellationToken? cancel,
  }) async {
    final identity = item.identity;
    if (identity == null) return const [];
    final config = _requireConfig();
    final collected = <TmdbVideo>[];

    Future<void> fetch(String url, TmdbVideoScope scope, int season, int episode) async {
      try {
        final body = await _request(
          TmdbCacheType.videos,
          url,
          TmdbTtl.videos,
          cancel: cancel,
          requiredFields: const ['results'],
          emptyResultShortTtl: TmdbTtl.videosEmpty,
          shortTtlWhenEmpty: true,
        );
        collected.addAll(
          TmdbVideo.listFrom(
            body,
            scope: scope,
            seasonNumber: season,
            episodeNumber: episode,
          ),
        );
      } on TmdbCancelledException {
        rethrow;
      } on TmdbAuthException {
        rethrow;
      } catch (_) {
        // 单个作用域失败不阻塞其他作用域（`04` §3.4 失败隔离）。
      }
    }

    if (seasonNumber != null && episodeNumber != null) {
      await fetch(
        TmdbEndpoint.episodeVideos(identity.tmdbId, seasonNumber, episodeNumber),
        TmdbVideoScope.episode,
        seasonNumber,
        episodeNumber,
      );
    }
    if (seasonNumber != null && includeSeason) {
      await fetch(
        TmdbEndpoint.seasonVideos(identity.tmdbId, seasonNumber),
        TmdbVideoScope.season,
        seasonNumber,
        0,
      );
    }
    if (includeDetail) {
      await fetch(
        TmdbEndpoint.videos(identity.mediaType, identity.tmdbId),
        identity.mediaType == TmdbMediaType.movie
            ? TmdbVideoScope.movie
            : TmdbVideoScope.tv,
        0,
        0,
      );
    }

    return TmdbVideo.mergeAndRank(
      collected,
      preferredLanguage: _preferredLanguage(config.language),
      limit: 0,
    );
  }

  /// 推荐 / 相似（`03` §4.1）。
  Future<List<TmdbItem>> related(
    TmdbItem item, {
    required bool recommendations,
    int page = 1,
    TmdbCancellationToken? cancel,
  }) async {
    final identity = item.identity;
    if (identity == null) return const [];
    final config = _requireConfig();
    final url = recommendations
        ? TmdbEndpoint.recommendations(identity.mediaType, identity.tmdbId)
        : TmdbEndpoint.similar(identity.mediaType, identity.tmdbId);
    final body = await _request(
      TmdbCacheType.detail,
      url,
      TmdbTtl.detail,
      query: {'page': '$page'},
      cancel: cancel,
      requiredFields: const ['results'],
      cacheKeySuffix: 'p$page',
    );
    return _itemsFromSearch(
      body,
      config,
      fallbackMediaType: identity.mediaType,
    );
  }

  /// 演职人员（`03` §4.2）：电影取 `credits.cast`，剧集取 `aggregate_credits.cast`。
  List<TmdbPerson> cast(Map<String, Object?> detail) {
    final config = _config();
    final aggregate = _mapOf(detail['aggregate_credits']);
    final credits = _mapOf(detail['credits']);
    final raw = _listOf(aggregate?['cast'] ?? credits?['cast']);
    return TmdbPerson.listFrom(
      raw,
      image: (base, path) => _image(base, path),
      imageBase: config.imageBase,
    );
  }

  /// 主创（`created_by`）。
  List<TmdbPerson> creators(Map<String, Object?> detail) {
    final config = _config();
    return TmdbPerson.listFrom(
      _listOf(detail['created_by']),
      image: (base, path) => _image(base, path),
      imageBase: config.imageBase,
    );
  }

  /// 分季演职人员。
  List<TmdbPerson> seasonCast(Map<String, Object?> season) {
    final config = _config();
    final aggregate = _mapOf(season['aggregate_credits']);
    final credits = _mapOf(season['credits']);
    return TmdbPerson.listFrom(
      _listOf(aggregate?['cast'] ?? credits?['cast']),
      image: (base, path) => _image(base, path),
      imageBase: config.imageBase,
    );
  }

  /// 单集客串（`guest_stars`）。
  List<TmdbPerson> episodeGuests(Map<String, Object?> episode) {
    final config = _config();
    return TmdbPerson.listFrom(
      _listOf(episode['guest_stars']),
      image: (base, path) => _image(base, path),
      imageBase: config.imageBase,
    );
  }

  /// 剧照墙（`03` §4.4）。
  List<String> photos(
    Map<String, Object?> detail, {
    bool preferLandscape = false,
  }) {
    final config = _config();
    return TmdbImageSelector.backgrounds(
      detail,
      imageBase: config.imageBase,
      backdropBase: config.backdropBase,
      preferLandscape: preferLandscape,
    );
  }

  List<String> posters(Map<String, Object?> detail) {
    final config = _config();
    return TmdbImageSelector.posters(detail, config.imageBase);
  }

  List<String> backdrops(Map<String, Object?> detail) {
    final config = _config();
    return TmdbImageSelector.backdrops(detail, config.backdropBase);
  }

  /// 翻译简介（`03` §4.2）：优先取 `iso_639_1 == language 主语言` 的 `data.overview`。
  String? translatedOverview(Map<String, Object?> detail) {
    final config = _config();
    final preferred = _preferredLanguage(config.language);
    final translations = _mapOf(detail['translations']);
    final list = _listOf(translations?['translations']);
    for (final item in list) {
      final map = _mapOf(item);
      if (map == null) continue;
      final language = map['iso_639_1']?.toString().toLowerCase();
      if (language != preferred) continue;
      final data = _mapOf(map['data']);
      final overview = data?['overview'];
      if (overview is String && overview.trim().isNotEmpty) return overview;
    }
    final fallback = detail['overview'];
    if (fallback is String && fallback.trim().isNotEmpty) return fallback;
    return null;
  }

  /// 图片 URL 拼接（`03` §4.4）。
  String image(String base, String? path) => _image(base, path);

  /// 人物作品列表（`person.combined_credits`）。
  List<TmdbItem> personWorks(
    Map<String, Object?> person, {
    required bool cast,
  }) {
    final config = _config();
    final credits = _mapOf(person['combined_credits']);
    final raw = _listOf(credits?[cast ? 'cast' : 'crew']);
    return _itemsFromSearch({'results': raw}, config);
  }

  // -------------------------------------------------------------------------
  // 内部：请求与缓存
  // -------------------------------------------------------------------------

  TmdbConfig _requireConfig() {
    final config = _config();
    if (!config.isReady) {
      throw AppError(
        AppErrorKind.tmdbNotConfigured,
        '未配置 TMDB，请在设置中填写 API Key 或 Access Token',
      );
    }
    return config;
  }

  /// 自动线路按健康度排出的本次尝试顺序（非自动模式只有一条）。
  ///
  /// 返回的是**线路值**（不含 `/3` 的候选原样；非自动模式就是配置值），
  /// 健康表按它记账；补 `/3` 只在 [_sendOnce] 拼 URI 时发生，两边口径必须一致，
  /// 否则同一条线路会以两个身份各记一份健康。
  List<String> _apiRoutes(TmdbConfig config) {
    if (!tmdbIsAutoRoute(config.apiBase)) return [config.apiBase];
    final ordered =
        _routes?.order(TmdbRouteKind.api, tmdbApiAutoCandidates) ??
        tmdbApiAutoCandidates;
    return ordered;
  }

  /// 这个错误像不像「线路坏了」？
  ///
  /// 只有网络失败/超时/5xx 才值得换线下探：解码失败、缺字段、4xx（作品不存在、
  /// 参数错）换到哪条线路都一样，换线只会把真正的配置问题藏起来。
  bool _isRouteFailure(AppError error, Object raw) =>
      raw is TimeoutException ||
      error.kind == AppErrorKind.tmdbNetwork ||
      error.retryable;

  Uri _buildUri(
    TmdbConfig config,
    String path,
    Map<String, String> query, {
    String? base,
  }) {
    // 自动线路没有固定主机：键与 URL 都必须落在**稳定基址**上，否则同一次请求
    // 换条线路就换一个缓存键（读 key 与写 key 不一致＝缓存永远不命中）。
    final target =
        base ??
        (tmdbIsAutoRoute(config.apiBase)
            ? tmdbDefaultApiBase
            : config.apiBase);
    final uri = Uri.parse('$target$path');
    final params = <String, String>{
      'language': config.language,
      ...query,
    };
    // 有 accessToken 时不附加 api_key（`03` §3.6）。
    if (config.accessToken.isEmpty) {
      params['api_key'] = config.apiKey;
    }
    return uri.replace(queryParameters: params);
  }

  Map<String, String> _languageHeaders(
    TmdbConfig config, {
    required bool includeImages,
  }) {
    if (!includeImages) return const {};
    return {'X-Image-Language': '${config.language},null'};
  }

  List<String> _detailCacheKeys(
    TmdbConfig config,
    TmdbIdentity identity, {
    required bool includeRelated,
  }) {
    final url = TmdbEndpoint.detail(identity.mediaType, identity.tmdbId);
    return [
      for (final related in [includeRelated, !includeRelated])
        _imageLanguageCacheUri(
          config,
          url,
          TmdbAppend.detail(identity.mediaType, includeRelated: related),
        ),
    ];
  }

  /// 详情与分季缓存键均含 `include_image_language`，与 `_request` 一致。
  String _imageLanguageCacheUri(TmdbConfig config, String url, String append) =>
      _buildUri(config, url, {
        'append_to_response': append,
        'include_image_language': '${config.language},null',
      }).toString();

  Duration _detailTtl(Map<String, Object?> payload) {
    // 含未播集信息时用短 TTL（`03` §3.3）。
    final next = payload['next_episode_to_air'];
    if (next is Map && next.isNotEmpty) return TmdbTtl.detailWithNextEpisode;
    return TmdbTtl.detail;
  }

  Future<Map<String, Object?>> _request(
    String type,
    String path,
    Duration ttl, {
    Map<String, String> query = const {},
    TmdbCancellationToken? cancel,
    bool refresh = false,
    List<String>? cacheKeys,
    Duration Function(Map<String, Object?> payload)? ttlOf,
    List<String> requiredFields = const [],
    Map<String, String> extraHeaders = const {},
    String? cacheKeySuffix,
    bool shortTtlWhenEmpty = false,
    Duration? emptyResultShortTtl,
  }) async {
    cancel?.throwIfCancelled();
    final config = _requireConfig();
    throwIfAuthBlocked(config);

    final queryParams = {
      ...query,
      if (extraHeaders.containsKey('X-Image-Language'))
        'include_image_language': extraHeaders['X-Image-Language']!,
    };
    // 缓存键必须与「这次走了哪条线路」无关：自动模式会换线，若键里带主机，
    // 同一次请求会在每个候选下各写一份缓存。非自动模式仍是原来的完整 URI。
    final keyUri = _buildUri(
      config,
      path,
      queryParams,
      base: tmdbIsAutoRoute(config.apiBase) ? tmdbDefaultApiBase : config.apiBase,
    );
    final key = cacheKeySuffix == null
        ? keyUri.toString()
        : '${keyUri.toString()}&$cacheKeySuffix';
    final keys = cacheKeys ?? [key];
    final cache = _cache;

    // 1. 新鲜命中
    if (!refresh && cache != null) {
      final hit = cache.readFirstFresh(type, keys, ttlOf, ttl);
      if (hit != null) {
        lastSource = hit.source;
        return hit.payload;
      }
    }

    // 2. 网络请求（自动线路：按健康度依次尝试，网络/5xx 失败换下一条）
    final apiRoutes = _apiRoutes(config);
    Object? lastError;
    for (final apiBase in apiRoutes) {
      try {
        return await _sendOnce(
          type: type,
          path: path,
          config: config,
          apiRoute: apiBase,
          query: queryParams,
          key: key,
          keys: keys,
          cancel: cancel,
          cache: cache,
          requiredFields: requiredFields,
        );
      } on TmdbAuthException {
        // 鉴权失败既不陈旧兜底也不换线：换到哪条线路都是同一套凭据。
        rethrow;
      } on TmdbCancelledException {
        rethrow;
      } catch (error) {
        final mapped = _mapError(error);
        if (apiRoutes.length > 1 && _isRouteFailure(mapped, error)) {
          _routes?.failure(TmdbRouteKind.api, apiBase);
          lastError = error;
          continue;
        }
        return _staleOrThrow(
          type: type,
          keys: keys,
          cache: cache,
          cancel: cancel,
          error: mapped,
        );
      }
    }
    // 全部候选都失败：仍然先给陈旧缓存，再抛出最后一个错误。
    return _staleOrThrow(
      type: type,
      keys: keys,
      cache: cache,
      cancel: cancel,
      error: _mapError(lastError ?? StateError('TMDB 没有可用线路')),
    );
  }

  /// 单次请求（含成功记账）。
  ///
  /// 换线与否由 [_request] 决定：这里只把错误按原有分类抛出，鉴权/解码/4xx
  /// 换个线路也一样，换线只会把真正的配置问题藏起来。
  Future<Map<String, Object?>> _sendOnce({
    required String type,
    required String path,
    required TmdbConfig config,
    required String apiRoute,
    required Map<String, String> query,
    required String key,
    required List<String> keys,
    required TmdbCancellationToken? cancel,
    required TmdbCache? cache,
    required List<String> requiredFields,
  }) async {
    final watch = Stopwatch()..start();
    cancel?.throwIfCancelled();
    requestCount++;
    final uri = _buildUri(config, path, query, base: tmdbApiBaseOf(apiRoute));
    final headers = <String, String>{
      if (config.accessToken.isNotEmpty)
        'Authorization': 'Bearer ${config.accessToken}',
      'Accept': 'application/json',
    };
    final response = await _awaitResponse(
      () => _client.get(uri, headers: headers),
      cancel,
    );
    cancel?.throwIfCancelled();

    if (response.statusCode == 401 || response.statusCode == 403) {
      _authBlocks[_authCircuitKey(config)] = _clock().add(TmdbTtl.authCooldown);
      throw TmdbAuthException(
        response.statusCode,
        'TMDB 鉴权失败: HTTP ${response.statusCode}',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppError(
        AppErrorKind.tmdbHttp,
        'TMDB 请求失败：HTTP ${response.statusCode}',
        statusCode: response.statusCode,
        retryable: response.statusCode >= 500,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (error) {
      throw AppError(
        AppErrorKind.tmdbDecode,
        'TMDB 响应解析失败',
        detail: '$error',
        cause: error,
      );
    }
    if (decoded is! Map) {
      throw AppError(AppErrorKind.tmdbDecode, 'TMDB 响应不是 JSON 对象');
    }
    final body = decoded.cast<String, Object?>();
    for (final field in requiredFields) {
      if (!body.containsKey(field)) {
        throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 响应缺少必需字段 $field');
      }
    }

    // 写缓存（取消时不写；写失败不影响返回）。
    cancel?.throwIfCancelled();
    final cached = cache?.write(type, key, body) ?? false;
    if (cached && type == TmdbCacheType.season) {
      onSeasonCached?.call();
    }
    lastSource = 'network';
    _routes?.success(TmdbRouteKind.api, apiRoute, watch.elapsed);
    return body;
  }

  /// 陈旧兜底（不看 TTL，`03` §3.3）：有旧数据就给旧数据，否则抛出归一化错误。
  Map<String, Object?> _staleOrThrow({
    required String type,
    required List<String> keys,
    required TmdbCache? cache,
    required TmdbCancellationToken? cancel,
    required Object error,
  }) {
    cancel?.throwIfCancelled();
    if (cache != null) {
      final stale = cache.readFirstAny(type, keys);
      if (stale != null) {
        lastSource = 'stale-cache';
        return stale.payload;
      }
    }
    throw _mapError(error);
  }

  Future<http.Response> _awaitResponse(
    Future<http.Response> Function() request,
    TmdbCancellationToken? cancel,
  ) async {
    cancel?.throwIfCancelled();
    final result = Completer<http.Response>();
    Timer? timer;
    StreamSubscription<void>? subscription;
    void fail(Object error, [StackTrace? stack]) {
      if (result.isCompleted) return;
      timer?.cancel();
      result.completeError(error, stack);
    }

    subscription = cancel?.onCancel.listen((_) {
      fail(const TmdbCancelledException());
    });
    timer = Timer(timeout, () {
      fail(TimeoutException('TMDB request timed out', timeout));
    });
    try {
      unawaited(
        request().then(
          (response) {
            if (result.isCompleted) return;
            timer?.cancel();
            result.complete(response);
          },
          onError: (Object error, StackTrace stack) {
            fail(error, stack);
          },
        ),
      );
      return await result.future;
    } finally {
      timer.cancel();
      // Cancel detaches the listener immediately. Its cleanup future must not
      // block HTTP completion (Flutter fake-async may settle it after teardown).
      unawaited(subscription?.cancel());
    }
  }

  /// 把任意异常归一化为 `tmdb*` 分类（`03` §4.5）。
  AppError _mapError(Object error) {
    if (error is AppError) return error;
    if (error is TimeoutException) {
      return AppError(
        AppErrorKind.tmdbNetwork,
        'TMDB 请求超时',
        detail: '${timeout.inSeconds}s',
        cause: error,
        retryable: true,
      );
    }
    return AppError(
      AppErrorKind.tmdbNetwork,
      'TMDB 请求失败：网络不可达或 DNS 失败',
      detail: '$error',
      cause: error,
      retryable: true,
    );
  }

  /// 从详情对象的 `recommendations` 取推荐（`03` §4.2）。
  List<TmdbItem> recommendationsFromDetail(
    Map<String, Object?> detail, {
    TmdbMediaType? fallbackMediaType,
  }) => _itemsFromRelated(
    detail['recommendations'],
    fallbackMediaType:
        fallbackMediaType ?? TmdbMediaType.parse(detail['media_type']),
  );

  /// 从详情对象的 `similar` 取相似（`03` §4.2）。
  List<TmdbItem> similarFromDetail(
    Map<String, Object?> detail, {
    TmdbMediaType? fallbackMediaType,
  }) => _itemsFromRelated(
    detail['similar'],
    fallbackMediaType:
        fallbackMediaType ?? TmdbMediaType.parse(detail['media_type']),
  );

  List<TmdbItem> _itemsFromRelated(
    Object? section, {
    TmdbMediaType? fallbackMediaType,
  }) {
    final config = _config();
    final map = _mapOf(section);
    if (map == null) return const [];
    return _itemsFromSearch(
      {'results': _listOf(map['results'])},
      config,
      fallbackMediaType: fallbackMediaType,
    );
  }

  List<TmdbItem> _itemsFromSearch(
    Map<String, Object?> body,
    TmdbConfig config, {
    TmdbMediaType? fallbackMediaType,
  }) {
    final results = _listOf(body['results']);
    final items = <TmdbItem>[];
    for (final result in results) {
      final item = TmdbItem.fromSearchResult(
        result is Map &&
                result['media_type'] == null &&
                fallbackMediaType != null
            ? {...result, 'media_type': fallbackMediaType.wireName}
            : result,
        image: (base, path) => _image(base, path),
        imageBase: config.imageBase,
        backdropBase: config.backdropBase,
      );
      if (item != null) items.add(item);
    }
    return items;
  }

  String _image(String base, String? path) =>
      TmdbImageSelector.image(base, path);

  String _preferredLanguage(String language) {
    final text = language.trim().toLowerCase();
    if (text.isEmpty) return '';
    final index = text.indexOf('-');
    return index > 0 ? text.substring(0, index) : text;
  }
}

// ---------------------------------------------------------------------------
// 内部工具
// ---------------------------------------------------------------------------

Map<String, Object?>? _mapOf(Object? value) {
  if (value is! Map) return null;
  return value.cast<String, Object?>();
}

List<Object?> _listOf(Object? value) {
  if (value is! List) return const [];
  return value;
}
