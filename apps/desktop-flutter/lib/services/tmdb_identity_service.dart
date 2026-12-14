/// TMDB 媒体身份匹配编排（`docs/phase4/design/01` §4/§5/§7）。
///
/// 把纯逻辑（`tmdb_title` / `tmdb_identity` / `tmdb_config`）与 `TmdbService`
/// 串成一条可测的匹配流程，并负责缓存的持久化读写。
///
/// 关键契约：
/// - 未配置 / 站点禁用时**零网络请求**（`01` §4 步骤 0）；
/// - 手动结论**不被自动匹配覆盖**（`01` §2.5）；
/// - 匹配失败**不抛异常**，返回结构化 `TmdbMatchMiss`（`01` §4 约束）；
/// - 鉴权失败与取消**向上传播**（`01` §4 约束）。
library;

import '../core/app_error.dart';
import '../core/protocol.dart';
import '../core/tmdb_config.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_match_policy.dart';
import '../core/tmdb_media.dart';
import '../core/tmdb_title.dart';
import 'tmdb_service.dart';

/// 站点身份（供站点策略判定，`01` §6.3）。
class TmdbSiteRef {
  const TmdbSiteRef({required this.key, this.name = ''});

  final String key;
  final String name;

  bool get isEmpty => key.isEmpty && name.isEmpty;
}

/// 匹配缓存持久化接口（由 `TmdbMatchStore` 或内存实现提供）。
abstract interface class TmdbMatchStore {
  /// 读取匹配记录（三层键，按顺序）。未命中返回 `null`。
  TmdbMatchRecord? find({
    required String siteKey,
    required String vodId,
    String? sourceTitle,
  });

  /// 写入自动结论。
  void putAuto({
    required String siteKey,
    required String vodId,
    required TmdbItem item,
    String? sourceTitle,
    required int matchedAt,
  });

  /// 写入手动结论（含全部别名）。
  void putManual({
    required String siteKey,
    required String vodId,
    required List<String> sourceTitles,
    required TmdbItem item,
    required int matchedAt,
  });

  /// 搜索前记下请求可读的自动证据；调用返回的函数只会删除未变的记录。
  void Function() prepareAutomaticDiscard({
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required bool Function(TmdbMatchRecord) rejects,
    bool preserveGlobalTitle = false,
  });

  /// 删除条目的全部键。
  void remove({required String siteKey, required String vodId});
}

/// 内存实现（单测与降级用）。
class InMemoryTmdbMatchStore implements TmdbMatchStore {
  InMemoryTmdbMatchStore({TmdbMatchCache? cache})
    : _cache = cache ?? TmdbMatchCache();

  final TmdbMatchCache _cache;

  TmdbMatchCache get cache => _cache;

  @override
  TmdbMatchRecord? find({
    required String siteKey,
    required String vodId,
    String? sourceTitle,
  }) => _cache.findScoped(siteKey, vodId, sourceTitle);

  @override
  void putAuto({
    required String siteKey,
    required String vodId,
    required TmdbItem item,
    String? sourceTitle,
    required int matchedAt,
  }) => _cache.put(
    siteKey,
    vodId,
    item,
    sourceTitle: sourceTitle,
    matchedAt: matchedAt,
  );

  @override
  void putManual({
    required String siteKey,
    required String vodId,
    required List<String> sourceTitles,
    required TmdbItem item,
    required int matchedAt,
  }) => _cache.putManual(
    siteKey,
    vodId,
    sourceTitles,
    item,
    matchedAt: matchedAt,
  );

  @override
  void Function() prepareAutomaticDiscard({
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required bool Function(TmdbMatchRecord) rejects,
    bool preserveGlobalTitle = false,
  }) => _cache.prepareAutomaticDiscard(
    siteKey,
    vodId,
    sourceTitle,
    rejects,
    preserveGlobalTitle: preserveGlobalTitle,
  );

  @override
  void remove({required String siteKey, required String vodId}) =>
      _cache.remove(siteKey, vodId);
}

/// 匹配输入（`01` §4）。
class TmdbMatchRequest {
  const TmdbMatchRequest({
    required this.siteKey,
    required this.vodId,
    required this.sourceTitle,
    this.siteName = '',
    this.searchKeyword,
    this.vodName,
    this.vodRemarks,
    this.vodYear,
    this.vodTypeName,
    this.vodArea,
    this.vodActor,
    this.vodDirector,
    this.vodContent,
    this.playLines = const [],
    this.preDetail = false,
    this.expectedMediaType,
  });

  final String siteKey;
  final String vodId;
  final String sourceTitle;
  final String siteName;
  final String? searchKeyword;
  final String? vodName;
  final String? vodRemarks;
  final String? vodYear;
  final String? vodTypeName;
  final String? vodArea;
  final String? vodActor;
  final String? vodDirector;
  final String? vodContent;
  final List<VodPlayLine> playLines;

  /// 详情并行预拉取阶段：站源完整详情尚未返回时为 `true`，遇同名平局延迟锁死。
  final bool preDetail;
  final TmdbMediaType? expectedMediaType;

  /// 匹配时用于判定分季变体的源文本（`01` §5.4）。
  String get matchSourceText =>
      [?searchKeyword, sourceTitle, ?vodName, ?vodRemarks].join(' ');

  bool get hasSourceContext =>
      (vodName ?? '').trim().isNotEmpty ||
      (vodRemarks ?? '').trim().isNotEmpty ||
      (vodTypeName ?? '').trim().isNotEmpty ||
      (vodArea ?? '').trim().isNotEmpty ||
      (vodActor ?? '').trim().isNotEmpty ||
      (vodDirector ?? '').trim().isNotEmpty ||
      playLines.isNotEmpty;

  bool get hasSourcePeople =>
      (vodActor ?? '').trim().isNotEmpty ||
      (vodDirector ?? '').trim().isNotEmpty ||
      (vodContent ?? '').trim().isNotEmpty;

  SourceKind sourceKindFor(String keyword) => detectSourceKind(
    typeName: vodTypeName,
    title: vodName ?? sourceTitle,
    remarks: vodRemarks,
    keyword: keyword,
  );

  SourceEpisodeEvidence episodeEvidenceFor(String keyword) =>
      extractSourceEpisodeEvidence(
        keyword: keyword,
        title: vodName ?? sourceTitle,
        remarks: vodRemarks,
        playLines: playLines,
      );
}

/// 匹配编排结果（含诊断字段）。
class TmdbMatchOutcome {
  const TmdbMatchOutcome({
    required this.result,
    this.level,
    this.queryCount = 0,
    this.requestCount = 0,
  });

  final TmdbMatchResult result;

  /// 命中的选择级别（`strict` / `containedYear` / `smart`）。
  ///
  /// 年份拆分重试命中时加 `split.` 前缀（如 `split.strict`），便于诊断。
  final String? level;

  /// 实际使用的候选查询词数量（上限 3，`01` §4）。
  final int queryCount;

  /// 实际发出的网络请求数（用于断言"未配置/禁用时零请求"）。
  final int requestCount;

  TmdbItem? get item => switch (result) {
    TmdbMatchHit(:final record) => record.toItem(),
    _ => null,
  };
}

/// 媒体身份匹配服务。
class TmdbIdentityService {
  TmdbIdentityService({
    required TmdbConfig Function() config,
    required TmdbService service,
    required TmdbMatchStore store,
    DateTime Function()? clock,
    this.maxQueries = 3,
  }) : _config = config,
       _service = service,
       _store = store,
       _clock = clock ?? DateTime.now;

  // ignore_for_file: prefer_initializing_formals
  final TmdbConfig Function() _config;
  final TmdbService _service;
  final TmdbMatchStore _store;
  final DateTime Function() _clock;

  /// 候选查询词数量上限（`01` §4）。
  final int maxQueries;

  /// Read a valid manual anchor without search or network.
  TmdbMatchRecord? cachedManual({
    required String siteKey,
    required String vodId,
    required String sourceTitle,
  }) {
    final record = _store.find(
      siteKey: siteKey,
      vodId: vodId,
      sourceTitle: sourceTitle,
    );
    return record?.isManual == true ? record : null;
  }

  /// 执行匹配（`01` §4）。
  ///
  /// 不抛网络异常：失败返回 `TmdbMatchMiss`。
  /// 但**鉴权失败与取消向上传播**（`01` §4 约束）。
  Future<TmdbMatchOutcome> match(
    TmdbMatchRequest request, {
    bool Function()? isCurrent,
    bool revalidateAutomaticCache = false,
  }) async {
    bool live() => isCurrent?.call() ?? true;
    final config = _config();

    // 步骤 0：前置检查（零请求）
    if (!config.isReady) {
      return const TmdbMatchOutcome(
        result: TmdbMatchDisabled(TmdbMissReason.notConfigured),
      );
    }
    if (!config.isSiteEnabled(request.siteKey, request.siteName)) {
      return const TmdbMatchOutcome(
        result: TmdbMatchDisabled(TmdbMissReason.siteDisabled),
      );
    }

    // 步骤 1：缓存查询
    TmdbMatchRecord? readCache() => _store.find(
      siteKey: request.siteKey,
      vodId: request.vodId,
      sourceTitle: request.sourceTitle,
    );
    final details = _MatchDetailRequests(_service, live);
    final cached = readCache();
    final revalidate =
        cached != null &&
        revalidateAutomaticCache &&
        !cached.isManual &&
        _automaticCacheNeedsRevalidation(cached, request);
    var discardRejected = revalidate
        ? _store.prepareAutomaticDiscard(
            siteKey: request.siteKey,
            vodId: request.vodId,
            sourceTitle: request.sourceTitle,
            rejects: (record) =>
                record.sameIdentity(cached) &&
                _automaticCacheNeedsRevalidation(record, request),
          )
        : null;
    if (cached != null && !revalidate) {
      if (!revalidateAutomaticCache && !cached.isManual) {
        final cachedItem = cached.toItem();
        final cachedDetail = await _fetchDisambiguationDetail(
          cachedItem,
          details,
        );
        if (!live()) throw const TmdbCancelledException();
        final latest = readCache();
        if (latest != null &&
            !identical(latest, cached) &&
            (latest.isManual ||
                !latest.sameIdentity(cached) ||
                latest.matchedAt != cached.matchedAt)) {
          return TmdbMatchOutcome(
            result: TmdbMatchHit(latest),
            level: latest.isManual ? 'manual' : 'cache',
          );
        }
        final unwantedSplit =
            cachedDetail != null &&
            isUnwantedSplitSeasonVariant(
              request.matchSourceText,
              _detailTitle(cachedDetail),
            );
        final cacheKeyword = request.searchKeyword ?? request.sourceTitle;
        final incompatible = isAutoMatchIncompatible(
          sourceKind: request.sourceKindFor(cacheKeyword),
          episodeEvidence: request.episodeEvidenceFor(cacheKeyword),
          item: cachedItem,
          detail: cachedDetail,
        );
        if (unwantedSplit || incompatible) {
          final discard = _store.prepareAutomaticDiscard(
            siteKey: request.siteKey,
            vodId: request.vodId,
            sourceTitle: request.sourceTitle,
            rejects: (record) => record.sameIdentity(cached),
            preserveGlobalTitle: true,
          );
          discard();
          discardRejected = null;
        } else {
          return TmdbMatchOutcome(
            result: TmdbMatchHit(cached),
            level: 'cache',
            requestCount: 0,
          );
        }
      } else {
        return TmdbMatchOutcome(
          result: TmdbMatchHit(cached),
          level: cached.isManual ? 'manual' : 'cache',
          requestCount: 0,
        );
      }
    }

    // 步骤 2/3：标题清洗 + 候选查询词（上限 3）
    final queries = _candidateQueries(request);

    var requests = 0;
    var searchFailed = false;
    var sawAmbiguous = false;
    // 记录最后一次可恢复错误，用于区分「无候选」与「网络失败」（`01` §8）。
    AppError? lastError;

    void incompleteEvidence(Object error) {
      if (error is AppError) {
        if (error.kind == AppErrorKind.tmdbNotConfigured) throw error;
        lastError = error;
      } else {
        searchFailed = true;
      }
    }

    /// 单次搜索：计数 + 可恢复错误返回 `null`（鉴权失败与取消向上传播）。
    Future<List<TmdbItem>?> search(String query) async {
      if (!live()) throw const TmdbCancelledException();
      requests++;
      try {
        final result = await _service.search(query);
        if (!live()) throw const TmdbCancelledException();
        return result;
      } on TmdbAuthException {
        rethrow;
      } on TmdbCancelledException {
        rethrow;
      } catch (error) {
        incompleteEvidence(error);
        return null;
      }
    }

    Future<({TmdbItem item, String level})?> choose(
      List<TmdbItem> items,
      String keyword, {
      int? yearOverride,
    }) async {
      final year =
          yearOverride ??
          sourceYear(
            vodYear: request.vodYear,
            sourceTitle: request.sourceTitle,
            keyword: keyword,
          );
      final groups = revalidateAutomaticCache && items.length > 1
          ? _historyCandidateGroups(items, request.sourceTitle, year, config)
          : [items];
      for (final group in groups) {
        final picked = await _chooseBest(
          group,
          keyword,
          request,
          year,
          details,
          onSeasonError: revalidateAutomaticCache ? incompleteEvidence : null,
          onAmbiguous: () => sawAmbiguous = true,
        );
        if (picked != null) return picked;
      }
      return null;
    }

    TmdbMatchOutcome cacheHit(TmdbMatchRecord record) => TmdbMatchOutcome(
      result: TmdbMatchHit(record),
      level: record.isManual ? 'manual' : 'cache',
      queryCount: queries.length,
      requestCount: requests,
    );

    // 搜索期间可能有手动绑定或更新的自动证据；旧请求不能覆盖它或返回旧结论。
    TmdbMatchOutcome? interveningHit() {
      final latest = readCache();
      if (latest?.isManual == true) return cacheHit(latest!);
      if (!revalidateAutomaticCache) return null;
      if (latest == null) return null;
      final unchanged =
          !latest.isManual &&
          latest.sameIdentity(cached) &&
          latest.matchedAt == cached?.matchedAt &&
          latest.title == cached?.title &&
          latest.subtitle == cached?.subtitle;
      return unchanged ? null : cacheHit(latest);
    }

    /// 命中即落盘并返回（步骤 6，不覆盖手动）。
    TmdbMatchOutcome hitOf(({TmdbItem item, String level}) picked) {
      // 失效请求不得落盘：否则下一轮读历史会捡起这条陈旧身份并回写。
      if (!live()) throw const TmdbCancelledException();
      final newer = interveningHit();
      if (newer != null) return newer;
      _store.putAuto(
        siteKey: request.siteKey,
        vodId: request.vodId,
        item: picked.item,
        sourceTitle: request.sourceTitle,
        matchedAt: _clock().millisecondsSinceEpoch,
      );
      return TmdbMatchOutcome(
        result: TmdbMatchHit(
          TmdbMatchRecord.fromItem(
            picked.item,
            manual: false,
            matchedAt: _clock().millisecondsSinceEpoch,
          ),
        ),
        level: picked.level,
        queryCount: queries.length,
        requestCount: requests,
      );
    }

    for (final candidate in queries) {
      var results = await search(candidate.query);
      if (results == null) continue;
      // 清洗后一个结果都没有时，用**原始关键词**再搜一次（上游 `search(keyword, vod)`）。
      if (results.isEmpty &&
          candidate.raw.isNotEmpty &&
          candidate.raw != candidate.query) {
        results = await search(candidate.raw) ?? const <TmdbItem>[];
      }

      // 步骤 4：过滤媒体类型
      final filtered = _filterByMediaType(results, request.expectedMediaType);
      if (filtered.isEmpty) continue;

      // 步骤 5：三级选择
      final picked = await choose(filtered, candidate.query);
      if (picked == null) continue;
      return hitOf(picked);
    }

    // 步骤 5 收尾：年份拆分重试（§5.5）。候选查询**全部**失败后只做一次，
    // 且不受「智能匹配」开关影响——开关只管 smart 一级，不管是否重试。
    final primary = queries.isEmpty
        ? (
            query: cleanTitle(request.sourceTitle),
            raw: request.sourceTitle.trim(),
          )
        : queries.first;
    // 站源年份优先；但如果它与标题里的年份冲突（站源填了更新年份/当前年份），
    // 第一轮会返回 null，此时退回「只用标题年份」再算一次——两者只搜索一次，
    // 请求预算不变，但不会因为站源年份脏而整条重试消失。
    final splitSource = request.vodName ?? request.sourceTitle;
    final split =
        splitYearQuery(
          keyword: primary.query,
          sourceTitle: splitSource,
          expectedYear: firstYear(request.vodYear),
        ) ??
        splitYearQuery(keyword: primary.query, sourceTitle: splitSource);
    // 拆分结果与已搜过的查询词相同时不重复请求：源年份本就取自同一组信号，
    // 重跑结果不会变，白花一次请求。
    final alreadySearched =
        split != null && queries.any((entry) => entry.query == split.query);
    if (split != null && !alreadySearched) {
      final retried = await search(split.query);
      final filtered = _filterByMediaType(
        retried ?? const <TmdbItem>[],
        request.expectedMediaType,
      );
      if (filtered.isNotEmpty) {
        final picked = await choose(
          filtered,
          split.query,
          yearOverride: split.year,
        );
        if (picked != null) {
          return hitOf((item: picked.item, level: 'split.${picked.level}'));
        }
      }
    }

    // 全部失败 → 区分「网络失败」与「无候选」（`01` §8）
    final recoverable = lastError;
    final noCandidates = !searchFailed && recoverable == null;
    if (revalidateAutomaticCache && !live()) {
      throw const TmdbCancelledException();
    }
    final newer = interveningHit();
    if (newer != null) return newer;
    if (discardRejected != null && noCandidates && requests > 0) {
      discardRejected();
      if (revalidateAutomaticCache) {
        final fallback = readCache();
        if (fallback != null &&
            (fallback.isManual ||
                !_automaticCacheNeedsRevalidation(fallback, request))) {
          return cacheHit(fallback);
        }
      }
    }
    return TmdbMatchOutcome(
      result: noCandidates
          ? TmdbMatchMiss(
              sawAmbiguous
                  ? TmdbMissReason.ambiguous
                  : TmdbMissReason.noCandidates,
            )
          : TmdbMatchMiss(
              TmdbMissReason.networkFailure,
              detail: recoverable?.detail ?? 'TMDB title search failed',
            ),
      queryCount: queries.length,
      requestCount: requests,
    );
  }

  /// 用户手动匹配（`01` §7）。
  Future<TmdbMatchOutcome> matchManual({
    required TmdbMatchRequest request,
    required TmdbItem item,
    List<String>? aliases,
  }) async {
    final config = _config();
    if (!config.isReady) {
      return const TmdbMatchOutcome(
        result: TmdbMatchDisabled(TmdbMissReason.notConfigured),
      );
    }
    if (!config.isSiteEnabled(request.siteKey, request.siteName)) {
      return const TmdbMatchOutcome(
        result: TmdbMatchDisabled(TmdbMissReason.siteDisabled),
      );
    }
    final titles =
        aliases ??
        [
          request.sourceTitle,
          if (request.searchKeyword != null) request.searchKeyword!,
          if (request.vodName != null) request.vodName!,
        ];
    _store.putManual(
      siteKey: request.siteKey,
      vodId: request.vodId,
      sourceTitles: titles,
      item: item,
      matchedAt: _clock().millisecondsSinceEpoch,
    );
    return TmdbMatchOutcome(
      result: TmdbMatchHit(
        TmdbMatchRecord.fromItem(
          item,
          manual: true,
          manualTitles: titles
              .map(TmdbCacheKey.normalizeSourceTitle)
              .where((t) => t.isNotEmpty)
              .toList(),
          matchedAt: _clock().millisecondsSinceEpoch,
        ),
      ),
      level: 'manual',
    );
  }

  /// Provider ID 直达（`01` §7.2）。
  ///
  /// 支持 `tmdb:12345` / `movie:12345` / `tv:12345`。
  Future<TmdbItem?> resolveProviderId(String input) async {
    final text = input.trim();
    final match = RegExp(
      r'^(tmdb|movie|tv)\s*[:：]\s*(\d+)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (match == null) return null;
    final kind = match.group(1)!.toLowerCase();
    final id = int.tryParse(match.group(2)!);
    if (id == null || id <= 0) return null;

    TmdbMediaType? type = switch (kind) {
      'movie' => TmdbMediaType.movie,
      'tv' => TmdbMediaType.tv,
      _ => null,
    };

    if (type == null) {
      // 类型未知：先按 tv 查，失败再按 movie 查（对齐 Jellyfin 的"分步搜索"）。
      for (final candidate in [TmdbMediaType.tv, TmdbMediaType.movie]) {
        final item = await _fetchById(candidate, id);
        if (item != null) return item;
      }
      return null;
    }
    return _fetchById(type, id);
  }

  /// 手动匹配时搜索候选（`01` §7.2）。
  Future<List<TmdbItem>> searchCandidates(String keyword) async {
    final config = _config();
    if (!config.isReady) return const [];
    try {
      final raw = keyword.trim();
      final cleaned = cleanTitle(raw);
      var results = await _service.search(cleaned);
      // 清洗后没有结果时用原始关键词再搜一次（上游 `search(keyword, vod)`）。
      if (results.isEmpty && raw.isNotEmpty && raw != cleaned) {
        results = await _service.search(raw);
      }
      _sortSearchResults(results, raw.isEmpty ? cleaned : raw, config);
      return results;
    } on TmdbAuthException {
      rethrow;
    } on TmdbCancelledException {
      rethrow;
    } catch (_) {
      return const [];
    }
  }

  bool _automaticCacheNeedsRevalidation(
    TmdbMatchRecord cached,
    TmdbMatchRequest request,
  ) {
    final item = cached.toItem();
    if (request.expectedMediaType != null &&
        request.expectedMediaType != item.mediaType) {
      return true;
    }
    final sourceYearValue = sourceYear(
      vodYear: request.vodYear,
      sourceTitle: request.sourceTitle,
      keyword: request.searchKeyword ?? request.sourceTitle,
    );
    final titleScore = titleSimilarityScore(
      item.title,
      request.sourceTitle,
      titleYear: item.year,
    );
    if (titleScore < 1000) return true;
    if (sourceYearValue <= 0) return false;
    return item.year != sourceYearValue;
  }

  /// 先比源标题相似度，再比年份距离；同一档内仍用原有的分季与三级选择规则。
  Iterable<List<TmdbItem>> _historyCandidateGroups(
    List<TmdbItem> items,
    String title,
    int year,
    TmdbConfig config,
  ) {
    final ordered = List.of(items);
    _sortSearchResults(ordered, title, config, sourceYearOverride: year);
    final groups = <(int, int), List<TmdbItem>>{};
    for (final item in ordered) {
      final rank = (
        titleSimilarityScore(item.title, title, titleYear: item.year),
        yearDistance(item.year, year),
      );
      (groups[rank] ??= []).add(item);
    }
    return groups.values;
  }

  /// 搜索列表排序（`01` §5.6）。
  void _sortSearchResults(
    List<TmdbItem> items,
    String keyword,
    TmdbConfig config, {
    int? sourceYearOverride,
  }) {
    if (items.length < 2) return;
    final sourceYearValue = sourceYearOverride ?? firstYear(keyword);
    final preferredLanguage = preferredLanguageOf(config.language);
    final preferredCountry = preferredCountryOf(config.language);
    items.sort((a, b) {
      // 相似度先剥年份：查询「尚公主2026」时 TMDB 的「尚公主」才是第一名。
      var compare = titleSimilarityScore(
        b.title,
        keyword,
        titleYear: b.year,
      ).compareTo(titleSimilarityScore(a.title, keyword, titleYear: a.year));
      if (compare != 0) return compare;
      // 年份二次加权：先比与源年份的距离，再让已知年份的新作品排前面。
      compare = yearDistance(
        a.year,
        sourceYearValue,
      ).compareTo(yearDistance(b.year, sourceYearValue));
      if (compare != 0) return compare;
      compare = (b.year > 0 ? b.year : -1).compareTo(a.year > 0 ? a.year : -1);
      if (compare != 0) return compare;
      compare =
          localePreferenceScore(
            originalLanguage: b.originalLanguage,
            originCountry: b.originCountry,
            preferredLanguage: preferredLanguage,
            preferredCountry: preferredCountry,
          ).compareTo(
            localePreferenceScore(
              originalLanguage: a.originalLanguage,
              originCountry: a.originCountry,
              preferredLanguage: preferredLanguage,
              preferredCountry: preferredCountry,
            ),
          );
      if (compare != 0) return compare;
      return b.rating.compareTo(a.rating);
    });
  }

  // -------------------------------------------------------------------------
  // 内部
  // -------------------------------------------------------------------------

  Future<TmdbItem?> _fetchById(TmdbMediaType type, int id) async {
    try {
      final detail = await _service.detail(
        TmdbItem(tmdbId: id, mediaType: type, title: ''),
        includeRelated: false,
      );
      final config = _config();
      final title = type == TmdbMediaType.movie
          ? _string(detail['title']) ?? _string(detail['name']) ?? ''
          : _string(detail['name']) ?? _string(detail['title']) ?? '';
      if (title.isEmpty) return null;
      final vote = _double(detail['vote_average']);
      final date = type == TmdbMediaType.movie
          ? _string(detail['release_date'])
          : _string(detail['first_air_date']);
      return TmdbItem(
        tmdbId: id,
        mediaType: type,
        title: title,
        subtitle: TmdbItem.buildSubtitle(date, vote),
        overview: _string(detail['overview']),
        posterUrl: TmdbImageSelector.image(
          config.imageBase,
          _string(detail['poster_path']),
        ),
        backdropUrl: TmdbImageSelector.image(
          config.backdropBase,
          _string(detail['backdrop_path']),
        ),
        rating: vote,
        tmdbRating: vote,
        originalLanguage: _string(detail['original_language']) ?? '',
      );
    } on TmdbAuthException {
      rethrow;
    } on TmdbCancelledException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// 候选查询词（`01` §4 步骤 3，上限 [maxQueries]）。
  ///
  /// 每条都带原始输入：清洗后一个结果都没有时，还要用原始关键词再搜一次
  /// （上游 `TmdbMatcher.search(keyword, vod)`）。
  List<({String query, String raw})> _candidateQueries(
    TmdbMatchRequest request,
  ) {
    final queries = <({String query, String raw})>[];
    void add(String? input) {
      if (queries.length >= maxQueries) return;
      final raw = (input ?? '').trim();
      final cleaned = cleanTitle(raw);
      if (cleaned.isEmpty) return;
      if (queries.any((entry) => entry.query == cleaned)) return;
      queries.add((query: cleaned, raw: raw));
    }

    add(request.searchKeyword);
    add(request.sourceTitle);
    add(request.vodName);
    add(request.vodRemarks);
    return queries;
  }

  List<TmdbItem> _filterByMediaType(
    List<TmdbItem> items,
    TmdbMediaType? expected,
  ) {
    if (expected == null) return items;
    return items.where((item) => item.mediaType == expected).toList();
  }

  /// 三级选择（`01` §5.3 + 同名真人/动漫与集数消歧）。
  ///
  /// [sourceYearValue] 包含年份拆分重试的覆盖值：重试查询已不含年份，必须用拆分出的年份
  /// 做年份裁决（上游把 `split.year` 作为 `sourceYear` 传入 `chooseTmdbMatch`）。
  Future<({TmdbItem item, String level})?> _chooseBest(
    List<TmdbItem> items,
    String keyword,
    TmdbMatchRequest request,
    int sourceYearValue,
    _MatchDetailRequests details, {
    void Function(Object)? onSeasonError,
    void Function()? onAmbiguous,
  }) async {
    final config = _config();
    final matchText = request.matchSourceText;
    final sourceKind = request.sourceKindFor(keyword);
    final episodeEvidence = request.episodeEvidenceFor(keyword);

    final exactMatches = await _collectExactMatches(
      items,
      keyword,
      matchText,
      sourceYearValue,
      details,
      onSeasonError: onSeasonError,
    );
    if (exactMatches.length == 1) {
      final single = exactMatches.first;
      final detail = await _fetchDisambiguationDetail(single, details);
      if (isAutoMatchIncompatible(
        sourceKind: sourceKind,
        episodeEvidence: episodeEvidence,
        item: single,
        detail: detail,
      )) {
        if (sourceYearValue > 0 && config.smartMatch) {
          final older = await _matchOlderSeries(
            items,
            keyword,
            request,
            sourceYearValue,
            details,
            onAmbiguous: onAmbiguous,
          );
          if (older != null) return (item: older, level: 'smart');
        }
        return null;
      }
      if (detail != null &&
          isUnwantedSplitSeasonVariant(matchText, _detailTitle(detail))) {
        return null;
      }
      return (item: single, level: 'strict');
    }
    if (exactMatches.length > 1) {
      final chosen = await _chooseFromMultipleMatches(
        exactMatches,
        keyword,
        request,
        details,
        broadcastYear: 0,
        smartMode: config.smartMatch,
        onAmbiguous: onAmbiguous,
      );
      if (chosen != null) return (item: chosen, level: 'strict');
      if (sourceYearValue > 0 && config.smartMatch) {
        final older = await _matchOlderSeries(
          items,
          keyword,
          request,
          sourceYearValue,
          details,
          onAmbiguous: onAmbiguous,
        );
        if (older != null) return (item: older, level: 'smart');
      }
      return null;
    }

    if (sourceYearValue > 0 && request.hasSourceContext && config.smartMatch) {
      final older = await _matchOlderSeries(
        items,
        keyword,
        request,
        sourceYearValue,
        details,
        onAmbiguous: onAmbiguous,
      );
      if (older != null) return (item: older, level: 'smart');
    }

    final contained = await _chooseContainedYear(
      items,
      keyword,
      request,
      sourceYearValue,
      details,
    );
    if (contained != null) return (item: contained, level: 'containedYear');

    if (!config.smartMatch) return null;

    final smart = await _chooseSmart(
      items,
      keyword,
      request,
      sourceYearValue,
      details,
      onAmbiguous: onAmbiguous,
    );
    if (smart != null) return (item: smart, level: 'smart');
    return null;
  }

  Future<List<TmdbItem>> _collectExactMatches(
    List<TmdbItem> items,
    String keyword,
    String matchText,
    int sourceYearValue,
    _MatchDetailRequests details, {
    void Function(Object)? onSeasonError,
  }) async {
    final normalized = normalizeTitle(keyword);
    final season = sourceSeasonNumber(matchText);
    final matches = <TmdbItem>[];
    for (final item in items) {
      if (normalizeTitle(item.title) != normalized) continue;
      if (sourceYearValue <= 0) {
        matches.add(item);
        continue;
      }
      final itemYear = item.year;
      if (itemYear == sourceYearValue) {
        matches.add(item);
        continue;
      }
      if (await _seasonYearMatches(
        item,
        season,
        sourceYearValue,
        onSeasonError,
        details,
      )) {
        matches.add(item);
      }
    }
    return matches;
  }

  /// 智能模式下找回早于更新年份首播但仍在播的长篇连载剧（如 2020 首播、2025/2026 更新年番）。
  Future<TmdbItem?> _matchOlderSeries(
    List<TmdbItem> items,
    String keyword,
    TmdbMatchRequest request,
    int sourceYearValue,
    _MatchDetailRequests details, {
    void Function()? onAmbiguous,
  }) async {
    final sameTitle = await _collectExactMatches(
      items,
      keyword,
      request.matchSourceText,
      0,
      details,
    );
    if (sameTitle.isEmpty) return null;
    final conflict = hasAnimationVsLiveActionConflict(sameTitle);
    final sourceKind = request.sourceKindFor(keyword);
    final episodeEvidence = request.episodeEvidenceFor(keyword);
    final older = <TmdbItem>[];
    for (final item in sameTitle) {
      if (shouldRetainOlderTvCandidate(
        sourceYear: sourceYearValue,
        itemYear: item.year,
        item: item,
        sourceKind: sourceKind,
        episodeEvidence: episodeEvidence,
        hasAnimationConflict: conflict,
        hasSourceContext: request.hasSourceContext,
      )) {
        older.add(item);
      }
    }
    if (older.isEmpty) return null;
    return _chooseFromMultipleMatches(
      older,
      keyword,
      request,
      details,
      broadcastYear: sourceYearValue,
      smartMode: true,
      onAmbiguous: onAmbiguous,
    );
  }

  /// 2 级：containedYear（`01` §5.3）。
  Future<TmdbItem?> _chooseContainedYear(
    List<TmdbItem> items,
    String keyword,
    TmdbMatchRequest request,
    int sourceYearValue,
    _MatchDetailRequests details,
  ) async {
    if (sourceYearValue <= 0) return null;
    final normalized = normalizeTitle(keyword);
    if (normalized.length < 4) return null;
    final matchText = request.matchSourceText;
    final sourceKind = request.sourceKindFor(keyword);
    final episodeEvidence = request.episodeEvidenceFor(keyword);
    for (final item in items) {
      final itemYear = item.year;
      if (itemYear != sourceYearValue) continue;
      final title = normalizeTitle(removeYearFromTitle(item.title, itemYear));
      if (title.length < 4 || normalized.length < 4) continue;
      if (!title.contains(normalized) && !normalized.contains(title)) continue;
      final detail = await _fetchDisambiguationDetail(item, details);
      if ((detail != null &&
              isUnwantedSplitSeasonVariant(matchText, _detailTitle(detail))) ||
          isAutoMatchIncompatible(
            sourceKind: sourceKind,
            episodeEvidence: episodeEvidence,
            item: item,
            detail: detail,
          )) {
        continue;
      }
      return item;
    }
    return null;
  }

  /// 3 级：smart（`01` §5.3 + 同级候选统一消歧）。
  Future<TmdbItem?> _chooseSmart(
    List<TmdbItem> items,
    String keyword,
    TmdbMatchRequest request,
    int sourceYearValue,
    _MatchDetailRequests details, {
    void Function()? onAmbiguous,
  }) async {
    final normalized = normalizeTitle(keyword);
    if (normalized.isEmpty) return null;
    final exactYear = <TmdbItem>[];
    final closeYear = <TmdbItem>[];
    final sameTitle = <TmdbItem>[];
    for (final item in items) {
      final title = normalizeTitle(item.title);
      if (title.isEmpty) continue;
      final itemYear = item.year;
      final titleMatch = title == normalized;
      final cleanedMatch =
          normalizeTitle(removeYearFromTitle(item.title, itemYear)) ==
          normalized;
      if (!titleMatch && !cleanedMatch) continue;
      if (sourceYearValue <= 0) {
        sameTitle.add(item);
        continue;
      }
      if (itemYear == sourceYearValue) {
        exactYear.add(item);
      } else if (itemYear > 0 && (itemYear - sourceYearValue).abs() <= 1) {
        closeYear.add(item);
      }
    }
    if (exactYear.isNotEmpty) {
      return _resolveSmartCandidates(
        exactYear,
        keyword,
        request,
        details,
        onAmbiguous: onAmbiguous,
      );
    }
    if (closeYear.isNotEmpty) {
      return _resolveSmartCandidates(
        closeYear,
        keyword,
        request,
        details,
        onAmbiguous: onAmbiguous,
      );
    }
    if (sourceYearValue <= 0 && sameTitle.isNotEmpty) {
      return _resolveSmartCandidates(
        sameTitle,
        keyword,
        request,
        details,
        onAmbiguous: onAmbiguous,
      );
    }
    return null;
  }

  Future<TmdbItem?> _resolveSmartCandidates(
    List<TmdbItem> matches,
    String keyword,
    TmdbMatchRequest request,
    _MatchDetailRequests details, {
    void Function()? onAmbiguous,
  }) async {
    if (matches.isEmpty) return null;
    if (matches.length == 1) {
      final single = matches.first;
      final detail = await _fetchDisambiguationDetail(single, details);
      if ((detail != null &&
              isUnwantedSplitSeasonVariant(
                request.matchSourceText,
                _detailTitle(detail),
              )) ||
          isAutoMatchIncompatible(
            sourceKind: request.sourceKindFor(keyword),
            episodeEvidence: request.episodeEvidenceFor(keyword),
            item: single,
            detail: detail,
          )) {
        return null;
      }
      return single;
    }
    return _chooseFromMultipleMatches(
      matches,
      keyword,
      request,
      details,
      broadcastYear: 0,
      smartMode: true,
      onAmbiguous: onAmbiguous,
    );
  }

  /// 多同名候选统一消歧：分季 + 动画/真人 + 集数分层 + 演职人员 + 显式地区 + 在播年。
  Future<TmdbItem?> _chooseFromMultipleMatches(
    List<TmdbItem> matches,
    String keyword,
    TmdbMatchRequest request,
    _MatchDetailRequests detailRequests, {
    required int broadcastYear,
    required bool smartMode,
    void Function()? onAmbiguous,
  }) async {
    if (request.preDetail &&
        matches.length > 1 &&
        request.sourceKindFor(keyword) == SourceKind.unknown &&
        !request.episodeEvidenceFor(keyword).hasSignal &&
        !request.hasSourcePeople &&
        shouldDeferPreVodExactTie(matches[0], matches[1])) {
      onAmbiguous?.call();
      return null;
    }
    const maxCandidates = 6;
    final count = matches.length < maxCandidates
        ? matches.length
        : maxCandidates;
    final pool = matches.sublist(0, count);
    final details = await _fetchDisambiguationDetails(pool, detailRequests);
    final matchText = request.matchSourceText;
    final sourceKind = request.sourceKindFor(keyword);
    final episodeEvidence = request.episodeEvidenceFor(keyword);
    final completeDetails = details.every((detail) => detail != null);

    const minScore = -1 << 30;
    TmdbItem? best;
    var bestScore = minScore;
    var secondScore = minScore;
    var validCount = 0;
    for (var i = 0; i < count; i++) {
      final item = pool[i];
      final detail = details[i];
      if (detail != null &&
          isUnwantedSplitSeasonVariant(matchText, _detailTitle(detail))) {
        continue;
      }
      final scoringDetail = completeDetails ? detail : null;
      final splitScore = scoringDetail == null
          ? 0
          : splitSeasonDetailScore(matchText, _detailTitle(scoringDetail));
      final animScore = animationKindScore(
        sourceKind,
        isTmdbAnimation(item, detail),
      );
      final epScore = episodeCountScore(episodeEvidence, item, scoringDetail);
      final yearScore = activeBroadcastYearBonus(
        broadcastYear,
        item,
        scoringDetail,
      );
      if (animScore < 0 || epScore <= -55) continue;
      if (broadcastYear > 0 && yearScore == 0) continue;
      final peopleScore = peopleMatchScore(
        scoringDetail,
        actor: request.vodActor,
        director: request.vodDirector,
        content: request.vodContent,
      );
      final countryScore = explicitCountryMatchScore(
        scoringDetail,
        area: request.vodArea,
        typeName: request.vodTypeName,
        remarks: request.vodRemarks,
        title: request.vodName ?? request.sourceTitle,
      );
      final typeScore = sourceMediaTypeScore(
        typeName: request.vodTypeName,
        remarks: request.vodRemarks,
        mediaType: item.mediaType,
      );
      validCount++;
      final score =
          splitScore +
          animScore +
          epScore +
          yearScore +
          peopleScore +
          countryScore +
          typeScore;
      if (score > bestScore) {
        secondScore = bestScore;
        bestScore = score;
        best = item;
      } else if (score > secondScore) {
        secondScore = score;
      }
    }
    if (best == null) return null;
    if (validCount == 1) return best;
    final minGap = smartMode ? 25 : 50;
    final gap = secondScore == minScore ? bestScore : bestScore - secondScore;
    if (bestScore >= 0 && gap >= minGap) return best;
    onAmbiguous?.call();
    return null;
  }

  /// `detailTitle` = `name + original_name + title + original_title`（`01` §5.4）。
  String _detailTitle(Map<String, Object?> detail) => [
    _string(detail['name']) ?? '',
    _string(detail['original_name']) ?? '',
    _string(detail['title']) ?? '',
    _string(detail['original_title']) ?? '',
  ].join(' ');

  Future<List<Map<String, Object?>?>> _fetchDisambiguationDetails(
    List<TmdbItem> pool,
    _MatchDetailRequests requests,
  ) async {
    const concurrency = 3;
    final details = List<Map<String, Object?>?>.filled(pool.length, null);
    for (var start = 0; start < pool.length; start += concurrency) {
      final end = start + concurrency < pool.length
          ? start + concurrency
          : pool.length;
      final batch = await Future.wait([
        for (var i = start; i < end; i++)
          _fetchDisambiguationDetail(pool[i], requests),
      ]);
      for (var i = 0; i < batch.length; i++) {
        details[start + i] = batch[i];
      }
    }
    return details;
  }

  Future<Map<String, Object?>?> _fetchDisambiguationDetail(
    TmdbItem item,
    _MatchDetailRequests requests,
  ) async {
    try {
      return await requests.load(item);
    } on TmdbAuthException {
      rethrow;
    } on TmdbCancelledException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// 分季 `air_date` 年份是否等于源年份（`01` §5.3 的 strict 分支）。
  Future<bool> _seasonYearMatches(
    TmdbItem item,
    int seasonNumber,
    int sourceYearValue,
    void Function(Object)? onError,
    _MatchDetailRequests requests,
  ) async {
    if (item.mediaType != TmdbMediaType.tv ||
        seasonNumber <= 0 ||
        sourceYearValue <= 0) {
      return false;
    }
    try {
      final detail = await requests.load(item);
      final seasons = detail?['seasons'];
      if (seasons is! List) return false;
      for (final raw in seasons) {
        if (raw is! Map) continue;
        final map = raw.cast<String, Object?>();
        if (_int(map['season_number']) != seasonNumber) continue;
        final year = firstYear(_string(map['air_date']));
        return year == sourceYearValue;
      }
      return false;
    } on TmdbAuthException {
      rethrow;
    } on TmdbCancelledException {
      rethrow;
    } catch (error) {
      onError?.call(error);
      return false;
    }
  }
}

// ---------------------------------------------------------------------------
// 内部工具
// ---------------------------------------------------------------------------

class _MatchDetailRequests {
  _MatchDetailRequests(this.service, this.isCurrent);

  final TmdbService service;
  final bool Function() isCurrent;
  final _requests = <String, Future<Map<String, Object?>?>>{};

  Future<Map<String, Object?>?> load(TmdbItem item) async {
    if (!isCurrent()) throw const TmdbCancelledException();
    final key = item.identity?.key;
    if (key == null) return null;
    final existing = _requests[key];
    if (existing != null) return existing;
    if (_requests.length >= 6) return null;
    return _requests[key] = _fetch(item);
  }

  Future<Map<String, Object?>?> _fetch(TmdbItem item) async {
    final result = await service.detail(item, includeRelated: false);
    if (!isCurrent()) throw const TmdbCancelledException();
    return result;
  }
}

String? _string(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  return value.toString();
}

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

double _double(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? 0;
  return 0;
}
