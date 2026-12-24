/// 详情页「外部评分」查询：豆瓣 + MDBList + OMDb + IMDb 直连合流（见 `core/detail_ratings.dart`）。
///
/// 边界：
/// - **不抛异常**：评分是详情页的增强信息，任何失败都退化成空值，详情页不能
///   因为评分请求失败而变成错误页。
/// - **并行与补缺**：豆瓣与外部评分管线并行发起；有 MDBList Key 且启用了任意
///   MDBList 覆盖平台时优先走 MDBList，仅当已启用的 OMDb 三家（IMDb / 烂番茄 /
///   Metacritic）仍有缺失时才调一次 OMDb 补缺（MDBList 优先，OMDb 只补缺）；
///   未走 MDBList 时直接并行调 OMDb（保持原有零延迟）；前序未拿到 IMDb 分且
///   IMDb 启用时再补一次免 Key IMDb 直连。
/// - **逐平台开关**：受 `enabledRatingSources`（与兼容的 `imdbEnabled`）共同控制，
///   已关闭平台既不额外触发对应查询，也会通过 `filterByEnabled` 清零分值与票数。
/// - **缓存隔离**：内存缓存键包含作品身份、OMDb/MDBList Key（仅驻内存，不记日志）
///   与启用的平台集合稳定排序键，改 Key 或切开关互不污染；空结果与请求期间
///   开关变更均不写入缓存。
library;

import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/detail_ratings.dart';
import 'douban_recommendation_service.dart';
import 'imdb_rating_service.dart';
import 'log_service.dart';
import 'mdblist_service.dart';
import 'omdb_service.dart';

/// 豆瓣评分查询的函数式接口（测试注入假实现，避免真实网络与磁盘）。
typedef DoubanRatings = Future<double> Function({
  required String title,
  required String mediaType,
  required int year,
});

/// 一次外部评分查询；按启用平台合流豆瓣、MDBList、OMDb 与免 Key IMDb 直连。
class DetailRatingService {
  DetailRatingService({
    OmdbService? omdb,
    MdblistService? mdblist,
    ImdbRatingService? imdb,
    DoubanRatings? douban,
    bool Function()? imdbEnabled,
    Set<RatingSource> Function()? enabledRatingSources,
    this.cacheTtl = const Duration(days: 7),
    LogService? log,
  }) : // 具名参数不能作为初始化形参绑定到私有字段。
       // ignore: prefer_initializing_formals
       _omdb = omdb,
       // ignore: prefer_initializing_formals
       _mdblist = mdblist,
       // ignore: prefer_initializing_formals
       _imdb = imdb,
       // ignore: prefer_initializing_formals
       _douban = douban,
       // ignore: prefer_initializing_formals
       _imdbEnabled = imdbEnabled,
       // ignore: prefer_initializing_formals
       _enabledRatingSources = enabledRatingSources,
       _onClose = null,
       // 注入模式下的豆瓣实现由调用方拥有，本服务无权取消它的间隔。
       _doubanOwner = null,
       // ignore: prefer_initializing_formals
       _log = log;

  DetailRatingService._owned({
    required OmdbService omdb,
    required MdblistService mdblist,
    required bool closeMdblist,
    required ImdbRatingService imdb,
    required bool closeImdb,
    required DoubanRecommendationService douban,
    bool Function()? imdbEnabled,
    Set<RatingSource> Function()? enabledRatingSources,
    LogService? log,
  }) : cacheTtl = const Duration(days: 7),
       // ignore: prefer_initializing_formals
       _omdb = omdb,
       // ignore: prefer_initializing_formals
       _mdblist = mdblist,
       // ignore: prefer_initializing_formals
       _imdb = imdb,
       // 复用豆瓣服务自己的队列/缓存/冷却，因此直接绑它的 lookupRating。
       _douban = douban.lookupRating,
       _doubanOwner = douban,
       // ignore: prefer_initializing_formals
       _imdbEnabled = imdbEnabled,
       // ignore: prefer_initializing_formals
       _enabledRatingSources = enabledRatingSources,
       _onClose = _closeServices(
         omdb,
         mdblist,
         douban,
         imdb,
         closeMdblist: closeMdblist,
         closeImdb: closeImdb,
       ),
       // ignore: prefer_initializing_formals
       _log = log;

  /// 供 app_state 用的便捷构造：自建 OMDb、MDBList、IMDb 与豆瓣查询（`close()` 一并释放）。
  ///
  /// 注入的 [client] 只被借用：子服务均不拥有它，`close()` 不会关掉调用方
  /// 的客户端；外部传入的 [mdblist] 与 [imdb] 同样只借用不关闭。
  factory DetailRatingService.fromServices({
    http.Client? client,
    Directory? cacheDirectory,
    LogService? log,
    MdblistService? mdblist,
    ImdbRatingService? imdb,
    bool Function()? imdbEnabled,
    Set<RatingSource> Function()? enabledRatingSources,
  }) {
    return DetailRatingService._owned(
      omdb: OmdbService(client: client, log: log),
      mdblist: mdblist ?? MdblistService(client: client, log: log),
      closeMdblist: mdblist == null,
      imdb: imdb ?? ImdbRatingService(client: client, log: log),
      closeImdb: imdb == null,
      imdbEnabled: imdbEnabled,
      enabledRatingSources: enabledRatingSources,
      douban: DoubanRecommendationService(
        client: client,
        cacheDirectory: cacheDirectory == null
            ? null
            : Directory(
                '${cacheDirectory.path}${Platform.pathSeparator}'
                'douban_ratings',
              ),
      ),
      log: log,
    );
  }

  /// 内存缓存条目的存活时间（同一部作品在 TTL 内只查一次）。
  final Duration cacheTtl;

  /// 缓存条数上限：详情页走过的作品数远小于这个量级。
  static const int maxCacheEntries = 64;

  static final RegExp _imdbIdPattern = RegExp(r'^tt\d+$');

  final OmdbService? _omdb;
  final MdblistService? _mdblist;

  /// IMDb 直连：前序（MDBList / OMDb）未给出 IMDb 分时的免 Key 补缺来源。
  /// 可能是自建实例，也可能是 [fromServices] 借用的共享实例。
  final ImdbRatingService? _imdb;

  /// 兼容的 IMDb 开关（未注入时按 true 处理）；每次 [fetch] 都重新读取。
  final bool Function()? _imdbEnabled;

  /// 逐平台启用开关集合；每次 [fetch] 都重新读取。
  final Set<RatingSource> Function()? _enabledRatingSources;

  /// 实际使用的 IMDb 直连实例（借用或自建），供接线与测试观察。
  ImdbRatingService? get imdb => _imdb;

  /// 实际使用的 MDBList 实例（借用或自建），供接线与测试观察。
  MdblistService? get mdblist => _mdblist;

  Set<RatingSource> get _enabledSources {
    final custom = _enabledRatingSources?.call();
    final sources = custom != null
        ? Set<RatingSource>.of(custom)
        : RatingSource.values.toSet();
    if (_imdbEnabled != null && !_imdbEnabled.call()) {
      sources.remove(RatingSource.imdb);
    }
    return sources;
  }

  final DoubanRatings? _douban;
  final LogService? _log;

  /// 只在 [DetailRatingService.fromServices] 里有值：`close()` 释放自建的子服务。
  final void Function()? _onClose;

  /// 同样只在自建模式下有值：页面关闭时用来取消**正在等待的**限速间隔。
  final DoubanRecommendationService? _doubanOwner;

  final _cache = <String, _CacheEntry>{};
  bool _closed = false;

  /// 查询外部评分。**必须不抛异常**：任何失败都返回已有的/空的
  /// [DetailRatingValues]。
  Future<DetailRatingValues> fetch(
    DetailRatingRequest request, {
    required String omdbApiKey,
    String mdblistApiKey = '',
  }) async {
    if (_closed || (request.isEmpty && request.tmdbId <= 0)) {
      return DetailRatingValues.empty;
    }
    final enabledAtStart = _enabledSources;
    if (enabledAtStart.isEmpty) return DetailRatingValues.empty;

    final omdbKey = omdbApiKey.trim();
    final mdblistKey = mdblistApiKey.trim();
    final imdbId = request.imdbId.trim();
    final validImdbId = _imdbIdPattern.hasMatch(imdbId);
    final imdbOn = enabledAtStart.contains(RatingSource.imdb);
    final direct = imdbOn && _imdb != null && validImdbId;
    final key =
        '${request.cacheKey}|omdb(${omdbKey.length}):$omdbKey'
        '|mdblist(${mdblistKey.length}):$mdblistKey'
        '|sources:${_sourcesCacheKey(enabledAtStart)}|direct-$direct';
    final cached = _read(key);
    if (cached != null) return cached;

    final useDouban =
        enabledAtStart.contains(RatingSource.douban) &&
        _douban != null &&
        request.title.trim().isNotEmpty;
    final enabledMdblist = enabledAtStart.intersection(
      RatingSource.mdblistSupplied,
    );
    final enabledOmdb = enabledAtStart.intersection(
      RatingSource.omdbSupplied,
    );
    final useMdblist =
        mdblistKey.isNotEmpty &&
        _mdblist != null &&
        enabledMdblist.isNotEmpty &&
        (request.tmdbId > 0 || validImdbId);
    final canUseOmdb =
        omdbKey.isNotEmpty &&
        _omdb != null &&
        validImdbId &&
        enabledOmdb.isNotEmpty;

    // 「豆瓣」与「MDBList / OMDb / IMDb 直连管线」互不依赖，并行发起；
    // 每个分支自己兜住异常，一半失败不影响另一半。
    final halves = <Future<DetailRatingValues>>[
      if (useDouban) _doubanHalf(request),
      if (useMdblist || canUseOmdb || direct)
        _externalPipeline(
          request: request,
          imdbId: imdbId,
          omdbKey: omdbKey,
          mdblistKey: mdblistKey,
          useMdblist: useMdblist,
          canUseOmdb: canUseOmdb,
          canUseImdbDirect: direct,
          enabledOmdb: enabledOmdb,
        ),
    ];
    var values = DetailRatingValues.empty;
    for (final half in await Future.wait(halves)) {
      values = values.merge(half);
    }

    final enabledAtEnd = _enabledSources;
    final effectiveEnabled = enabledAtStart.intersection(enabledAtEnd);
    values = values.filterByEnabled(effectiveEnabled);

    // 开关在请求期间变化时不把过滤后的结果写进原先的启用缓存。
    if (_closed || !_sameSources(enabledAtStart, enabledAtEnd)) return values;
    // 空的也进缓存等于把一次网络抽风钉死 [cacheTtl]（对齐豆瓣服务「不缓存 0」）。
    if (!values.isEmpty) _write(key, values);
    return values;
  }

  /// 页面关掉了：取消还在等限速间隔的那次请求。
  ///
  /// 只影响「等待中」的那一枪——缓存、冷却与已完成的请求都不动，服务继续可用。
  void cancelPending() => _doubanOwner?.cancelPendingSpacing();

  void close() {
    if (_closed) return;
    _closed = true;
    _cache.clear();
    _onClose?.call();
  }

  Future<DetailRatingValues> _externalPipeline({
    required DetailRatingRequest request,
    required String imdbId,
    required String omdbKey,
    required String mdblistKey,
    required bool useMdblist,
    required bool canUseOmdb,
    required bool canUseImdbDirect,
    required Set<RatingSource> enabledOmdb,
  }) async {
    var values = DetailRatingValues.empty;
    if (useMdblist) {
      values = await _mdblistHalf(
        request: request,
        imdbId: imdbId,
        apiKey: mdblistKey,
      );
      if (_closed) return DetailRatingValues.empty;
      if (canUseOmdb) {
        final liveEnabledOmdb = _enabledSources.intersection(enabledOmdb);
        if (_needsOmdbFallback(values, liveEnabledOmdb)) {
          // MDBList 优先，OMDb 只补缺。
          values = values.merge(await _omdbHalf(imdbId, omdbKey));
        }
      }
    } else if (canUseOmdb) {
      values = await _omdbHalf(imdbId, omdbKey);
    }
    if (_closed) return DetailRatingValues.empty;
    final imdb = _imdb;
    if (canUseImdbDirect &&
        imdb != null &&
        _enabledSources.contains(RatingSource.imdb) &&
        values.imdb.isEmpty) {
      values = values.merge(await _imdbHalf(imdbId, imdb));
    }
    return values;
  }

  Future<DetailRatingValues> _doubanHalf(DetailRatingRequest request) async {
    final douban = _douban;
    final title = request.title.trim();
    if (douban == null || title.isEmpty) return DetailRatingValues.empty;
    try {
      final rating = await douban(
        title: title,
        mediaType: request.mediaType.name,
        year: request.year,
      );
      if (!rating.isFinite || rating <= 0) return DetailRatingValues.empty;
      return DetailRatingValues(doubanRating: rating);
    } catch (error) {
      _warn('豆瓣评分查询失败：$error');
      return DetailRatingValues.empty;
    }
  }

  Future<DetailRatingValues> _mdblistHalf({
    required DetailRatingRequest request,
    required String imdbId,
    required String apiKey,
  }) async {
    final mdblist = _mdblist;
    if (mdblist == null) return DetailRatingValues.empty;
    try {
      final values = await mdblist.fetch(
        apiKey: apiKey,
        tmdbId: request.tmdbId,
        imdbId: imdbId,
        mediaType: request.mediaType,
      );
      if (_closed) return DetailRatingValues.empty;
      return values;
    } catch (error) {
      _warn('MDBList 评分查询失败：${error.runtimeType}');
      return DetailRatingValues.empty;
    }
  }

  Future<DetailRatingValues> _omdbHalf(String imdbId, String apiKey) async {
    final omdb = _omdb;
    if (omdb == null) return DetailRatingValues.empty;
    try {
      final json = await omdb.fetch(imdbId: imdbId, apiKey: apiKey);
      if (_closed || json.isEmpty) return DetailRatingValues.empty;
      // 归一与投票数压缩都在 core 层（[parseOmdbRatings]），这一层不再重复实现。
      return parseOmdbRatings(json);
    } catch (error) {
      _warn('OMDb 评分解析失败：$error');
      return DetailRatingValues.empty;
    }
  }

  Future<DetailRatingValues> _imdbHalf(
    String imdbId,
    ImdbRatingService imdb,
  ) async {
    try {
      final rating = await imdb.byImdbId(imdbId);
      if (_closed || rating.isEmpty) return DetailRatingValues.empty;
      return DetailRatingValues(imdb: rating.value, imdbVotes: rating.votes);
    } catch (error) {
      _warn('IMDb 评分请求失败：$error');
      return DetailRatingValues.empty;
    }
  }

  static bool _needsOmdbFallback(
    DetailRatingValues values,
    Set<RatingSource> enabledOmdb,
  ) {
    if (enabledOmdb.contains(RatingSource.imdb) && values.imdb.isEmpty) {
      return true;
    }
    if (enabledOmdb.contains(RatingSource.rottenTomatoes) &&
        values.rottenTomatoes.isEmpty) {
      return true;
    }
    if (enabledOmdb.contains(RatingSource.metacritic) &&
        values.metacritic.isEmpty) {
      return true;
    }
    return false;
  }

  static String _sourcesCacheKey(Set<RatingSource> sources) {
    final sorted = sources.toList()..sort((a, b) => a.index.compareTo(b.index));
    return sorted.map((source) => source.key).join(',');
  }

  static bool _sameSources(Set<RatingSource> a, Set<RatingSource> b) =>
      a.length == b.length && a.containsAll(b);

  void _warn(String message) => _log?.warning(message, scope: 'tmdb');

  DetailRatingValues? _read(String key) {
    final entry = _cache[key];
    if (entry == null) return null;
    final age = DateTime.now().difference(entry.at);
    if (age.isNegative || age >= cacheTtl) {
      _cache.remove(key);
      return null;
    }
    return entry.values;
  }

  void _write(String key, DetailRatingValues values) {
    if (_closed) return;
    _cache[key] = _CacheEntry(DateTime.now(), values);
    if (_cache.length > maxCacheEntries) _cache.remove(_cache.keys.first);
  }
}

void Function() _closeServices(
  OmdbService omdb,
  MdblistService mdblist,
  DoubanRecommendationService douban,
  ImdbRatingService imdb, {
  required bool closeMdblist,
  required bool closeImdb,
}) => () {
  omdb.close();
  // 借用的共享实例归调用方所有，详情页关掉时不替别人释放。
  if (closeMdblist) mdblist.close();
  if (closeImdb) imdb.close();
  douban.close();
};

class _CacheEntry {
  const _CacheEntry(this.at, this.values);
  final DateTime at;
  final DetailRatingValues values;
}
