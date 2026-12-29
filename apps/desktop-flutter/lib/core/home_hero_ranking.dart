library;

import 'dart:math' as math;

import '../services/storage.dart';
import 'following.dart';
import 'home_feed.dart';
import 'home_recommendation_signal.dart';
import 'skip_segments.dart';
import 'tmdb_identity.dart';
import 'viewing_metadata.dart';

/// 单个大推荐候选的画像特征（纯数据，不触发网络）。
class HomeHeroItemFeatures {
  const HomeHeroItemFeatures({
    this.mediaType,
    this.genres = const [],
    this.countries = const [],
    this.rating = 0,
    this.origin,
  });

  final TmdbMediaType? mediaType;
  final List<String> genres;
  final List<String> countries;
  final double rating;
  final HomeRecommendationOrigin? origin;
}

/// 从用户历史、追剧、元数据与点击/播放来源推导的个性化偏好画像。
class HomeUserPreferenceProfile {
  const HomeUserPreferenceProfile({
    this.tvAffinity = 0.5,
    this.movieAffinity = 0.5,
    this.mediaTypeConfidence = 0,
    this.countryWeights = const {},
    this.genreWeights = const {},
    this.originWeights = const {},
  });

  static const empty = HomeUserPreferenceProfile();

  /// 剧集偏好比例（0..1）；电影偏好 = 1 - tvAffinity。
  final double tvAffinity;
  final double movieAffinity;

  /// 媒体类型偏好置信度（0..1），样本越充分越接近 1。
  final double mediaTypeConfidence;

  /// 国家/地区偏好权重（标准 ISO 代码 → 0..1）。
  final Map<String, double> countryWeights;

  /// 题材标签偏好权重（标准题材桶 → 0..1）。
  final Map<String, double> genreWeights;

  /// 推荐来源偏好权重（用户点击查看详情 / 点击播放的来源 → 0..1）。
  final Map<HomeRecommendationOrigin, double> originWeights;

  bool get hasPreferences =>
      mediaTypeConfidence > 0 ||
      countryWeights.isNotEmpty ||
      genreWeights.isNotEmpty ||
      originWeights.isNotEmpty;

  static const double _halfLifeDays = 21.0;

  static double _recencyDecay(int timestampMs, int nowMs) {
    if (timestampMs <= 0 || nowMs <= 0) return 0.75;
    final ageMs = nowMs - timestampMs;
    if (ageMs <= 0) return 1.0;
    final ageDays = ageMs / Duration.millisecondsPerDay;
    return math.exp(-math.ln2 * ageDays / _halfLifeDays).clamp(0.15, 1.0);
  }

  factory HomeUserPreferenceProfile.fromSignals({
    required List<PlaybackHistory> history,
    HomeHeroHistory? preparedHistory,
    Map<int, ViewingMetadata> metadataByHistoryId = const {},
    List<Following> followings = const [],
    List<HomeInteractionSignal> interactions = const [],
    Map<TmdbIdentity, Map<String, Object?>> cachedDetails = const {},
    DateTime? now,
  }) {
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var tvScore = 0.0;
    var movieScore = 0.0;
    final countries = <String, double>{};
    final genres = <String, double>{};
    final origins = <HomeRecommendationOrigin, double>{};

    void addMedia(TmdbMediaType? type, double w) {
      if (type == null || w <= 0) return;
      if (type == TmdbMediaType.tv) {
        tvScore += w;
      } else {
        movieScore += w;
      }
    }

    void addCountries(Iterable<String> rawCountries, double w) {
      final seen = <String>{};
      for (final raw in rawCountries) {
        final code = normalizeOriginCountry(raw);
        if (code.isNotEmpty && seen.add(code)) {
          countries[code] = (countries[code] ?? 0) + w;
        }
      }
    }

    void addGenres(Iterable<String> rawGenres, double w) {
      final seen = <String>{};
      for (final raw in rawGenres) {
        for (final tag in normalizeGenreTags(raw)) {
          if (seen.add(tag)) {
            genres[tag] = (genres[tag] ?? 0) + w;
          }
        }
      }
    }

    // 1) 按作品聚合观看历史，避免同一部剧的多集把其他维度淹没。
    final sortedHistory =
        preparedHistory?.newestFirst ?? newestHeroHistory(history);
    final historyWorkCount = <String, int>{};
    final representativeRows = <String, PlaybackHistory>{};
    for (final row in sortedHistory) {
      final workKey = _historyWorkIdentity(row);
      if (workKey.isEmpty) continue;
      historyWorkCount[workKey] = (historyWorkCount[workKey] ?? 0) + 1;
      representativeRows.putIfAbsent(workKey, () => row);
    }
    for (final entry in representativeRows.entries) {
      final row = entry.value;
      final episodes = historyWorkCount[entry.key] ?? 1;
      final meta = metadataByHistoryId[row.id];
      final identity = TmdbIdentity.from(row.mediaType, row.tmdbId);
      final detail = identity == null ? null : cachedDetails[identity];
      final engagement = 1.0 + math.min(episodes - 1, 8) * 0.25;
      final weight = _recencyDecay(row.updatedAt, nowMs) * engagement;

      final mediaType =
          identity?.mediaType ??
          TmdbMediaType.parse(meta?.mediaType) ??
          (heroEpisodeNumber(row.episodeName) > 0
              ? TmdbMediaType.tv
              : inferMediaTypeFromLabels(meta?.genres ?? const []));
      addMedia(mediaType, weight);

      final countryCandidates = <String>[
        ...?meta?.areas,
        ...?meta?.genres,
        if (detail != null) ...extractTmdbDetailCountries(detail),
      ];
      addCountries(countryCandidates, weight);

      final genreCandidates = <String>[
        ...?meta?.genres,
        if (detail != null) ...extractTmdbDetailGenres(detail),
      ];
      addGenres(genreCandidates, weight);
    }

    // 2) 追剧列表本身代表用户对剧集的强烈持续兴趣。
    for (final following in followings) {
      final ts = following.updatedAtMs > 0
          ? following.updatedAtMs
          : following.createdAtMs;
      final weight = _recencyDecay(ts, nowMs) * 1.4;
      addMedia(TmdbMediaType.tv, weight);
    }

    // 3) 点击查看详情 / 点击播放来源信号。
    for (final signal in interactions) {
      final weight = _recencyDecay(signal.timestampMs, nowMs) * signal.action.weight;
      if (signal.origin.isDiscoverySource) {
        origins[signal.origin] = (origins[signal.origin] ?? 0) + weight;
      }
      final mediaType =
          signal.parsedMediaType ??
          inferMediaTypeFromLabels(signal.genres) ??
          switch (signal.origin) {
            HomeRecommendationOrigin.trendingTmdbTv ||
            HomeRecommendationOrigin.hotTv ||
            HomeRecommendationOrigin.hotVariety ||
            HomeRecommendationOrigin.following => TmdbMediaType.tv,
            HomeRecommendationOrigin.trendingTmdb ||
            HomeRecommendationOrigin.hotMovie => TmdbMediaType.movie,
            _ => null,
          };
      addMedia(mediaType, weight);
      addCountries([...signal.countries, ...signal.genres], weight);
      addGenres(signal.genres, weight);
    }

    final totalMedia = tvScore + movieScore;
    final tvAffinity = totalMedia <= 0 ? 0.5 : (tvScore / totalMedia);
    final movieAffinity = totalMedia <= 0 ? 0.5 : (movieScore / totalMedia);
    final mediaConfidence = (totalMedia / 4.0).clamp(0.0, 1.0);

    return HomeUserPreferenceProfile(
      tvAffinity: tvAffinity,
      movieAffinity: movieAffinity,
      mediaTypeConfidence: mediaConfidence,
      countryWeights: _normalizeMap(countries),
      genreWeights: _normalizeMap(genres),
      originWeights: _normalizeOriginMap(origins),
    );
  }

  static Map<String, double> _normalizeMap(Map<String, double> raw) {
    if (raw.isEmpty) return const {};
    final maxValue = raw.values.reduce(math.max);
    if (maxValue <= 0) return const {};
    return Map.unmodifiable({
      for (final entry in raw.entries)
        entry.key: (entry.value / maxValue).clamp(0.0, 1.0),
    });
  }

  static Map<HomeRecommendationOrigin, double> _normalizeOriginMap(
    Map<HomeRecommendationOrigin, double> raw,
  ) {
    if (raw.isEmpty) return const {};
    final maxValue = raw.values.reduce(math.max);
    if (maxValue <= 0) return const {};
    return Map.unmodifiable({
      for (final entry in raw.entries)
        entry.key: (entry.value / maxValue).clamp(0.0, 1.0),
    });
  }
}

String _historyWorkIdentity(PlaybackHistory row) {
  if (row.hasTmdbIdentity) return '${row.mediaType}:${row.tmdbId}';
  final title = homeWorkKey(row.vodName);
  if (title.isNotEmpty) return 'title:$title';
  return homeHistoryKey(row);
}

/// 找到用户最近一次观看且尚未全集看完的点播记录。
///
/// 覆盖两类典型场景：
/// 1. 电影或单集看到一半（0 < progress < 0.95 且未临近片尾）；
/// 2. 剧集刚看完某一集（即使该集进度 >= 95% 或已标记 completed），只要尚未追平
///    最新已播集/全剧最后一集，仍属于「未全集看完」，应置于首个大推荐位。
PlaybackHistory? findMostRecentUnfinishedHistory({
  required Iterable<PlaybackHistory> history,
  Iterable<Following> followings = const [],
  HomeAiredEpisode? Function(TmdbIdentity)? lastAiredEpisodeFor,
  SkipSegments Function(PlaybackHistory)? skipSegmentsFor,
  HomeHeroHistory? preparedHistory,
}) {
  final rows = preparedHistory?.newestFirst ?? newestHeroHistory(history);
  final shows = preparedHistory?.followings ?? followings;
  final seenWorks = <String>{};
  for (final row in rows) {
    final workId = _historyWorkIdentity(row);
    if (workId.isEmpty || !seenWorks.add(workId)) continue;
    if (preparedHistory?.isLatestEpisode(row) ??
        isLatestAiredHeroEpisode(row, shows, lastAiredEpisodeFor)) {
      continue;
    }
    final episode = heroEpisodeNumber(row.episodeName);
    final hasFollowing = shows.any(
      (f) => f.siteKey == row.siteKey && f.vodId == row.vodId,
    );
    final isTv =
        row.mediaType == 'tv' || episode > 0 || hasFollowing;
    final isMovie =
        row.mediaType == 'movie' || (!isTv && row.mediaType.isEmpty);
    if (isMovie) {
      if (preparedHistory?.isFinishedMovie(row) ??
          isNearHeroContentEnd(row, skipSegmentsFor)) {
        continue;
      }
      if (row.durationMs > 0 &&
          row.positionMs > 0 &&
          row.positionMs / row.durationMs < 0.95) {
        return row;
      }
      continue;
    }
    // 剧集：未追平最新已播集，只要有观看进度或刚看完非终集即视为「未全集看完」。
    final inProgress =
        row.durationMs > 0 &&
        row.positionMs > 0 &&
        row.positionMs / row.durationMs < 0.95;
    final finishedMidSeriesEpisode =
        episode > 0 && (row.completed || row.positionMs > 0);
    if (inProgress || finishedMidSeriesEpisode) {
      return row;
    }
  }
  return null;
}

/// 对大推荐位候选执行个性化重排：
/// 1. 首个推荐位优先放置「最近一次观看但未全集看完」的作品；
/// 2. 推荐/发现池按影视类型偏好、剧集所属国家、题材标签、点击/播放来源加权与评分综合排序；
/// 3. 当用户对剧集或电影有明显偏好时，按偏好比例保障头部推荐位资源配比。
List<HomeItem> rankHomeHeroCandidates({
  required List<HomeItem> candidates,
  required HomeUserPreferenceProfile profile,
  Iterable<PlaybackHistory> history = const [],
  Iterable<Following> followings = const [],
  HomeAiredEpisode? Function(TmdbIdentity)? lastAiredEpisodeFor,
  SkipSegments Function(PlaybackHistory)? skipSegmentsFor,
  HomeHeroHistory? preparedHistory,
  HomeHeroItemFeatures Function(HomeItem item)? featuresFor,
  int maxCandidates = 120,
}) {
  final recentUnfinished = findMostRecentUnfinishedHistory(
    history: history,
    followings: followings,
    lastAiredEpisodeFor: lastAiredEpisodeFor,
    preparedHistory: preparedHistory,
    skipSegmentsFor: skipSegmentsFor,
  );

  HomeItem? pinnedFirst;
  if (recentUnfinished != null) {
    for (final item in candidates) {
      if (matchesHeroHistory(item, recentUnfinished)) {
        pinnedFirst = item;
        break;
      }
    }
    pinnedFirst ??= buildUnfinishedHistoryHeroItem(recentUnfinished);
  }

  if (!profile.hasPreferences) {
    if (pinnedFirst == null) return candidates.take(maxCandidates).toList();
    final claimer = HomeWorkClaimer();
    final result = <HomeItem>[];
    if (claimer.claim(pinnedFirst)) result.add(pinnedFirst);
    for (final item in candidates) {
      if (result.length >= maxCandidates) break;
      if (claimer.claim(item)) result.add(item);
    }
    return result;
  }

  final claimer = HomeWorkClaimer();
  final pinned = <HomeItem>[];
  if (pinnedFirst != null && claimer.claim(pinnedFirst)) {
    pinned.add(pinnedFirst);
  }

  final continuity = <HomeItem>[];
  final discovery = <HomeItem>[];
  for (final item in candidates) {
    if (!claimer.claim(item)) continue;
    if (item.kind == HomeItemKind.resume || item.kind == HomeItemKind.following) {
      continuity.add(item);
    } else {
      discovery.add(item);
    }
  }

  final scoredDiscovery = <_ScoredCandidate>[];
  for (var i = 0; i < discovery.length; i++) {
    final item = discovery[i];
    final features = featuresFor?.call(item) ?? defaultFeaturesForHeroItem(item);
    scoredDiscovery.add(
      _ScoredCandidate(
        item: item,
        features: features,
        originalIndex: i,
        baseScore: scoreHeroDiscoveryCandidate(
          features: features,
          profile: profile,
          originalIndex: i,
        ),
      ),
    );
  }

  final rankedDiscovery = _diversifiedSelect(scoredDiscovery, profile);

  // 头部 12 槽构成：#1 为最近未看完作品，其余保留最多 4 条续看/追剧更新，
  // 让个性化推荐（AI / TMDB / 豆瓣 / 热门）在首屏轮播中拥有充分展示位。
  const maxLeadContinuity = 4;
  final leadContinuity = continuity.take(maxLeadContinuity).toList();
  final tailContinuity = continuity.skip(maxLeadContinuity).toList();
  final headDiscoveryBudget = math.max(0, 12 - pinned.length - leadContinuity.length);
  final leadDiscovery = rankedDiscovery.take(headDiscoveryBudget).toList();
  final tailDiscovery = rankedDiscovery.skip(headDiscoveryBudget).toList();

  return <HomeItem>[
    ...pinned,
    ...leadContinuity,
    ...leadDiscovery,
    ...tailContinuity,
    ...tailDiscovery,
  ].take(maxCandidates).toList();
}

/// 计算单条推荐/发现候选的个性化得分（纯函数，便于单测直接断言各维度权重）。
double scoreHeroDiscoveryCandidate({
  required HomeHeroItemFeatures features,
  required HomeUserPreferenceProfile profile,
  int originalIndex = 0,
}) {
  final positionScore = 14.0 / (1.0 + 0.08 * originalIndex);

  var mediaTypeScore = 0.0;
  if (features.mediaType != null && profile.mediaTypeConfidence > 0) {
    final affinity = features.mediaType == TmdbMediaType.tv
        ? profile.tvAffinity
        : profile.movieAffinity;
    mediaTypeScore = (affinity - 0.5) * 2.0 * 28.0 * profile.mediaTypeConfidence;
  }

  var countryScore = 0.0;
  if (profile.countryWeights.isNotEmpty && features.countries.isNotEmpty) {
    final matched = <double>[];
    for (final raw in features.countries) {
      final code = normalizeOriginCountry(raw);
      final w = profile.countryWeights[code];
      if (w != null && w > 0) matched.add(w);
    }
    if (matched.isNotEmpty) {
      matched.sort((a, b) => b.compareTo(a));
      countryScore = matched.first * 24.0 +
          (matched.length > 1 ? matched[1] * 4.0 : 0.0);
    }
  }

  var genreScore = 0.0;
  if (profile.genreWeights.isNotEmpty && features.genres.isNotEmpty) {
    final seen = <String>{};
    final matched = <double>[];
    for (final raw in features.genres) {
      for (final tag in normalizeGenreTags(raw)) {
        if (!seen.add(tag)) continue;
        final w = profile.genreWeights[tag];
        if (w != null && w > 0) matched.add(w);
      }
    }
    if (matched.isNotEmpty) {
      matched.sort((a, b) => b.compareTo(a));
      final topAvg = matched.length == 1
          ? matched.first
          : (matched[0] * 0.65 + matched[1] * 0.35);
      genreScore = topAvg * 22.0;
    }
  }

  var originScore = 0.0;
  if (features.origin != null && profile.originWeights.isNotEmpty) {
    originScore = (profile.originWeights[features.origin] ?? 0.0) * 26.0;
  }

  final ratingScore = features.rating <= 0
      ? 0.0
      : ((features.rating - 5.5) / 4.0).clamp(0.0, 1.0) * 8.0;

  return positionScore +
      mediaTypeScore +
      countryScore +
      genreScore +
      originScore +
      ratingScore;
}

/// 从 [HomeItem] 本身提取默认特征（不查外部库）。
HomeHeroItemFeatures defaultFeaturesForHeroItem(
  HomeItem item, {
  HomeRecommendationOrigin? origin,
}) {
  final tmdb = item.entry?.item;
  final mediaType =
      tmdb?.mediaType ??
      TmdbMediaType.parse(item.history?.mediaType) ??
      (item.following != null ? TmdbMediaType.tv : null) ??
      _inferMediaTypeFromKey(item.key);
  final genres = <String>[
    ...item.tags,
    if (tmdb != null)
      for (final id in tmdb.genreIds) ...normalizeTmdbGenreId(id),
  ];
  final countries = <String>[
    if (tmdb != null && tmdb.originCountry.isNotEmpty) tmdb.originCountry,
    if (tmdb != null &&
        tmdb.originCountry.isEmpty &&
        tmdb.originalLanguage.isNotEmpty)
      countryFromLanguage(tmdb.originalLanguage),
  ].where((c) => c.isNotEmpty).toList();
  final rating = math.max(
    tmdb?.tmdbRating ?? 0,
    math.max(tmdb?.rating ?? 0, item.entry?.doubanRating ?? 0),
  );
  return HomeHeroItemFeatures(
    mediaType: mediaType,
    genres: genres,
    countries: countries,
    rating: rating,
    origin: origin,
  );
}

TmdbMediaType? _inferMediaTypeFromKey(String key) {
  if (key.startsWith('hot:movie:')) return TmdbMediaType.movie;
  if (key.startsWith('hot:series:') || key.startsWith('hot:variety:')) {
    return TmdbMediaType.tv;
  }
  if (key.startsWith('movie:')) return TmdbMediaType.movie;
  if (key.startsWith('tv:')) return TmdbMediaType.tv;
  return null;
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.item,
    required this.features,
    required this.originalIndex,
    required this.baseScore,
  });

  final HomeItem item;
  final HomeHeroItemFeatures features;
  final int originalIndex;
  final double baseScore;
}

List<HomeItem> _diversifiedSelect(
  List<_ScoredCandidate> pool,
  HomeUserPreferenceProfile profile,
) {
  if (pool.length <= 1) return [for (final c in pool) c.item];
  final remaining = [...pool];
  final selected = <HomeItem>[];
  final originCounts = <HomeRecommendationOrigin, int>{};
  HomeRecommendationOrigin? lastOrigin;
  var consecutiveOrigin = 0;

  while (remaining.isNotEmpty) {
    var bestIndex = 0;
    var bestScore = double.negativeInfinity;
    for (var i = 0; i < remaining.length; i++) {
      final candidate = remaining[i];
      var effective = candidate.baseScore;
      final origin = candidate.features.origin;
      if (origin != null) {
        final count = originCounts[origin] ?? 0;
        // 温和多样性约束：同一来源连续超过 3 条时轻微降温，避免单源霸屏，
        // 但仍允许高偏好来源（如 AI 推荐）占据明显更高比重。
        if (origin == lastOrigin && consecutiveOrigin >= 3) {
          effective -= 5.0;
        }
        if (count >= 4) {
          effective -= (count - 3) * 1.8;
        }
      }
      final better = effective > bestScore + 1e-6 ||
          ((effective - bestScore).abs() <= 1e-6 &&
              candidate.originalIndex < remaining[bestIndex].originalIndex);
      if (better) {
        bestScore = effective;
        bestIndex = i;
      }
    }
    final picked = remaining.removeAt(bestIndex);
    selected.add(picked.item);
    final origin = picked.features.origin;
    if (origin != null) {
      originCounts[origin] = (originCounts[origin] ?? 0) + 1;
      if (origin == lastOrigin) {
        consecutiveOrigin++;
      } else {
        lastOrigin = origin;
        consecutiveOrigin = 1;
      }
    } else {
      lastOrigin = null;
      consecutiveOrigin = 0;
    }
  }
  return selected;
}
