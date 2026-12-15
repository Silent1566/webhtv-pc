import 'history_cross_site.dart';
import 'history_view.dart';
import 'protocol.dart';
import 'resume_matching.dart';
import 'source_swap.dart';
import 'tmdb_identity.dart';
import 'tmdb_title.dart';
import 'tmdb_media.dart';

part 'navigation_source_quality.dart';

/// An immutable playback intent captured from one navigation selection.
class NavigationPlaybackTarget {
  NavigationPlaybackTarget({
    required this.vod,
    String? searchTitle,
    this.identity,
    this.seasonNumber,
    this.episodeNumber,
    this.resumeSeed,
    this.resumeSeasonNumber,
    this.isMovie = false,
    Map<int, int> expectedEpisodeCounts = const {},
    Set<int> knownRegularSeasonNumbers = const {},
  }) : searchTitle = searchTitle ?? vod.vodName,
       expectedEpisodeCounts = Map.unmodifiable(expectedEpisodeCounts),
       knownRegularSeasonNumbers = Set.unmodifiable(knownRegularSeasonNumbers);

  final Vod vod;

  /// 找源和候选校验共用。保留原始 [vod]，以便从站源名称识别季号。
  final String searchTitle;
  final TmdbIdentity? identity;
  final int? seasonNumber;
  final int? episodeNumber;
  final ResumeSeed? resumeSeed;
  final int? resumeSeasonNumber;
  final bool isMovie;
  final Map<int, int> expectedEpisodeCounts;
  final Set<int> knownRegularSeasonNumbers;
}

/// Reliable work identity and source lines, without a claimed target episode.
class NavigationSourceCollection {
  NavigationSourceCollection({
    required this.site,
    required this.vod,
    required List<VodPlayLine> lines,
    required this.confidence,
    Map<String, SwapLineRoute> routes = const {},
  }) : lines = List.unmodifiable(lines),
       routes = Map.unmodifiable(routes);

  final Site site;
  final Vod vod;
  final List<VodPlayLine> lines;
  final String confidence;
  final Map<String, SwapLineRoute> routes;
}

NavigationSourceCollection? collectNavigationSources({
  required NavigationPlaybackTarget target,
  required Site site,
  required Vod vod,
  required List<VodPlayLine> lines,
  Map<String, SwapLineRoute> routes = const {},
}) {
  final confidence = navigationTitleConfidence(target, vod);
  if (!MatchConfidence.canAutoPlay(confidence)) return null;
  final playable = [
    for (final line in lines)
      if (!_ancillary(line.flag) &&
          !_ancillary(line.playbackFlag) &&
          line.episodes.any(
            (episode) =>
                episode.url.trim().isNotEmpty && !_ancillary(episode.name),
          ))
        line,
  ];
  if (playable.isEmpty) return null;
  return NavigationSourceCollection(
    site: site,
    vod: vod,
    lines: playable,
    confidence: confidence,
    routes: routes,
  );
}

/// One source's reliable mapping to the target episode.
class NavigationPlaybackMatch {
  NavigationPlaybackMatch({
    required this.site,
    required this.vod,
    required List<VodPlayLine> lines,
    required this.line,
    required this.episodeIndex,
    required this.confidence,
    this.seasonNumber,
    this.episodeNumber,
    Map<String, SwapLineRoute> routes = const {},
  }) : lines = List.unmodifiable(lines),
       routes = Map.unmodifiable(routes);

  final Site site;
  final Vod vod;
  final List<VodPlayLine> lines;
  final VodPlayLine line;
  final int episodeIndex;
  final String confidence;
  final int? seasonNumber;
  final int? episodeNumber;
  final Map<String, SwapLineRoute> routes;

  String get key =>
      '${site.key.length}:${site.key}${vod.vodId.length}:${vod.vodId}${line.flag.length}:${line.flag}';
  VodEpisode get episode => line.episodes[episodeIndex];
}

/// Find a confidently identified source item and its exact target episode.
/// This function is pure; details and search results must be supplied by caller.
NavigationPlaybackMatch? matchNavigationPlayback({
  required NavigationPlaybackTarget target,
  required Site site,
  required Vod vod,
  required List<VodPlayLine> lines,
  bool preferCompleteSources = false,
}) {
  final targetIdentity =
      target.identity ??
      target.vod.tmdb?.identity ??
      _identityInExtra(target.vod);
  final candidateIdentity = vod.tmdb?.identity ?? _identityInExtra(vod);
  if (_candidateSeasons(target.vod).length > 1 ||
      _candidateSeasons(vod).length > 1 ||
      _seedSeasons(target).length > 1) {
    return null;
  }
  final season =
      target.seasonNumber ??
      _seedSeason(target) ??
      _candidateSeason(target.vod);
  final episode =
      target.episodeNumber ??
      _seedEpisode(target.resumeSeed) ??
      (season != null && target.resumeSeed == null ? 1 : null);
  final targetTypes = _mediaTypes(target.vod)
    ..addAll([
      if (targetIdentity != null) targetIdentity.mediaType,
      if (target.isMovie) TmdbMediaType.movie,
    ]);
  final candidateTypes = _mediaTypes(vod);
  if (targetTypes.length > 1 || candidateTypes.length > 1) return null;
  final isMovie = targetTypes.contains(TmdbMediaType.movie);
  final isTv =
      targetTypes.contains(TmdbMediaType.tv) ||
      (season != null && season >= 0) ||
      (episode != null && episode > 0);

  final targetVodSeason = _candidateSeason(target.vod);
  final targetSeedSeason = _seedSeason(target);
  if (season != null &&
      (targetVodSeason != null && targetVodSeason != season ||
          targetSeedSeason != null && targetSeedSeason != season)) {
    return null;
  }
  if (isMovie && isTv) return null;
  if (!isMovie && !isTv) return null;
  if (!isMovie && season == null) return null;
  final sourceEpisode = _seedEpisode(target.resumeSeed);
  if (!isMovie && sourceEpisode != null && episode != sourceEpisode) {
    return null;
  }
  if (targetIdentity != null &&
      candidateIdentity != null &&
      targetIdentity.mediaType != candidateIdentity.mediaType) {
    return null;
  }
  if (isMovie && candidateTypes.contains(TmdbMediaType.tv) ||
      isTv && candidateTypes.contains(TmdbMediaType.movie)) {
    return null;
  }

  final confidence = navigationTitleConfidence(target, vod);
  if (!MatchConfidence.canAutoPlay(confidence)) return null;

  NavigationPlaybackMatch? best;
  double? bestCoverage;
  for (final line in lines) {
    if (_ancillary(line.flag) || _ancillary(line.playbackFlag)) continue;
    final index = isMovie
        ? _mainFeatureIndex(line)
        : _targetEpisodeIndex(
            vod,
            target,
            line,
            seasonNumber: season,
            episodeNumber: episode,
            allowUniqueRegularSeasonFromMetadata: _hasOnlyRegularSeason(
              target.knownRegularSeasonNumbers,
              season,
            ),
          );
    if (index != null) {
      final coverage = preferCompleteSources && !isMovie
          ? navigationSourceCompleteness(target, vod, [
              line,
            ], seasonNumber: season)
          : null;
      if (best != null &&
          (coverage == null ||
              bestCoverage != null && coverage <= bestCoverage)) {
        continue;
      }
      bestCoverage = coverage;
      best = NavigationPlaybackMatch(
        site: site,
        vod: vod,
        lines: lines,
        line: line,
        episodeIndex: index,
        confidence: confidence,
        seasonNumber: isMovie ? null : season,
        episodeNumber: isMovie
            ? null
            : episode ??
                  _positiveInt(
                    line.episodes[index].extra['tmdb_episode_number'],
                  ) ??
                  _positiveInt(sourceEpisodeNumber(line.episodes[index].name)),
      );
      if (!preferCompleteSources || isMovie || coverage == 1) return best;
    }
  }
  return best;
}

Set<TmdbMediaType> _mediaTypes(Vod vod) => {
  ?vod.tmdb?.mediaType,
  ?TmdbMediaType.parse(vod.extra['media_type']),
};

String navigationTitleConfidence(NavigationPlaybackTarget target, Vod vod) {
  final targetIdentity =
      target.identity ??
      target.vod.tmdb?.identity ??
      _identityInExtra(target.vod);
  final candidateIdentity = vod.tmdb?.identity ?? _identityInExtra(vod);
  final targetTypes = _mediaTypes(target.vod)
    ..addAll([
      if (targetIdentity != null) targetIdentity.mediaType,
      if (target.isMovie) TmdbMediaType.movie,
      if (target.seasonNumber != null || target.episodeNumber != null)
        TmdbMediaType.tv,
    ]);
  final candidateTypes = _mediaTypes(vod);
  if (targetTypes.length > 1 ||
      candidateTypes.length > 1 ||
      targetTypes.isNotEmpty &&
          candidateTypes.isNotEmpty &&
          targetTypes.single != candidateTypes.single) {
    return MatchConfidence.rejected;
  }
  final targetYear = (target.vod.vodYear ?? '').trim();
  final candidateYear = (vod.vodYear ?? '').trim();
  if (targetYear.isNotEmpty &&
      candidateYear.isNotEmpty &&
      targetYear != candidateYear) {
    return MatchConfidence.rejected;
  }

  return rateCandidate(
    ResumeRequest(
      vodName: target.searchTitle,
      vodYear: target.vod.vodYear ?? '',
      tmdbId: targetIdentity?.tmdbId ?? 0,
      mediaType: targetIdentity?.mediaType.name ?? '',
    ),
    ResumeCandidate(
      siteKey: '',
      siteName: '',
      vodId: vod.vodId,
      vodName: vod.vodName,
      vodYear: vod.vodYear ?? '',
      tmdbId: candidateIdentity?.tmdbId ?? 0,
      mediaType: candidateIdentity?.mediaType.name ?? '',
    ),
  );
}

TmdbIdentity? _identityInExtra(Vod vod) {
  final mediaType = vod.extra['media_type'];
  final tmdbId = vod.extra['tmdb_id'];
  return TmdbIdentity.from(mediaType, tmdbId);
}

Set<int> navigationSeasonSignals(Iterable<String?> names) => {
  for (final name in names) ..._namedSeasons(name),
};

Set<int> _seedSeasons(NavigationPlaybackTarget target) {
  final seed = target.resumeSeed;
  if (seed == null) return {};
  return {
    ...navigationSeasonSignals([seed.episodeName, seed.flag]),
    if (target.resumeSeasonNumber case final season? when season >= 0) season,
  };
}

int? _seedSeason(NavigationPlaybackTarget target) {
  final seasons = _seedSeasons(target);
  return seasons.length == 1 ? seasons.single : null;
}

/// Rebind progress only when the previous season is independently known.
ResumeSeed? navigationResumeSeedForMatch(
  NavigationPlaybackTarget target,
  NavigationPlaybackMatch match,
) {
  final seed = target.resumeSeed;
  if (seed == null) return null;
  final season = match.seasonNumber;
  if (season != null && _seedSeason(target) != season) return null;
  if (season != null) {
    final episode = match.episode;
    final explicitSeasons = {
      ..._candidateSeasons(match.vod),
      ...navigationSeasonSignals([
        match.line.flag,
        match.line.playbackFlag,
        episode.name,
      ]),
      ?_seasonInt(episode.extra['tmdb_season_number']),
    };
    if (explicitSeasons.length != 1 || explicitSeasons.single != season) {
      return null;
    }
  }
  return ResumeSeed(
    flag: match.line.playbackFlag,
    episodeId: match.episode.url,
    episodeName: match.episode.name,
    positionMs: seed.positionMs,
    durationMs: seed.durationMs,
    completed: seed.completed,
  );
}

int? _seedEpisode(ResumeSeed? seed) {
  final episode = sourceEpisodeNumber(seed?.episodeName);
  return episode > 0 ? episode : null;
}

int? _mainFeatureIndex(VodPlayLine line) {
  final eligible = <int>[];
  final marked = <int>[];
  for (var i = 0; i < line.episodes.length; i++) {
    final episode = line.episodes[i];
    final name = episode.name;
    if (_ancillary(name) || episode.url.trim().isEmpty) continue;
    eligible.add(i);
    if (RegExp(
      r'正片|全片|电影|main[ ._-]*feature|full[ ._-]*movie|feature[ ._-]*film',
      caseSensitive: false,
    ).hasMatch(name)) {
      marked.add(i);
    }
  }
  if (marked.length == 1) return marked.single;
  if (eligible.length == 1) return eligible.single;
  return null;
}

int? _targetEpisodeIndex(
  Vod vod,
  NavigationPlaybackTarget target,
  VodPlayLine line, {
  required int? seasonNumber,
  required int? episodeNumber,
  bool allowUniqueRegularSeasonFromMetadata = false,
}) {
  final seedName = target.resumeSeed?.episodeName.trim();
  final wantedName = seedName == null || seedName.isEmpty
      ? null
      : TmdbCacheKey.normalizeSourceTitle(seedName);
  if (episodeNumber == null && wantedName == null) return null;

  final vodSeason = _candidateSeason(vod);
  if (_namedSeasons(line.flag).length > 1) return null;
  final lineSeason = _namedSeason(line.flag);
  if (seasonNumber != null &&
      (vodSeason != null && vodSeason != seasonNumber ||
          lineSeason != null && lineSeason != seasonNumber)) {
    return null;
  }
  final seasonHint = lineSeason ?? vodSeason;
  final lineEpisodesSeasons = {
    for (final episode in line.episodes)
      if (!_ancillary(episode.name) && episode.url.trim().isNotEmpty) ...{
        ..._namedSeasons(episode.name),
        ?_seasonInt(episode.extra['tmdb_season_number']),
      },
  };
  final canInferMissingSeason =
      allowUniqueRegularSeasonFromMetadata &&
      lineEpisodesSeasons.every((value) => value == seasonNumber);
  final matches = <int>[];
  for (var i = 0; i < line.episodes.length; i++) {
    final current = line.episodes[i];
    if (_ancillary(current.name) || current.url.trim().isEmpty) continue;
    final metadataSeason = _seasonInt(current.extra['tmdb_season_number']);
    if (_namedSeasons(current.name).length > 1) continue;
    final namedSeason = _namedSeason(current.name);
    final episodeSeason =
        metadataSeason ??
        namedSeason ??
        seasonHint ??
        (canInferMissingSeason ? seasonNumber : null);
    if (metadataSeason != null &&
        namedSeason != null &&
        metadataSeason != namedSeason) {
      continue;
    }
    if (seasonNumber != null) {
      if (episodeSeason == null || episodeSeason != seasonNumber) continue;
    } else if (episodeSeason != null) {
      // The source's season cannot be equated with an unknown target season.
      continue;
    }

    final metadataEpisode = _positiveInt(current.extra['tmdb_episode_number']);
    final namedEpisode = sourceEpisodeNumber(current.name);
    if (episodeNumber != null &&
        (metadataEpisode ?? namedEpisode) != episodeNumber) {
      continue;
    }
    if (episodeNumber == null &&
        TmdbCacheKey.normalizeSourceTitle(current.name) != wantedName) {
      continue;
    }
    if (metadataEpisode != null &&
        namedEpisode > 0 &&
        metadataEpisode != namedEpisode) {
      continue;
    }
    matches.add(i);
  }
  return matches.length == 1 ? matches.single : null;
}

bool _hasOnlyRegularSeason(Set<int> knownRegularSeasonNumbers, int? season) {
  if (season == null || season <= 0) return false;
  final regular = knownRegularSeasonNumbers
      .where((number) => number > 0)
      .toSet();
  return regular.length == 1 && regular.single == season;
}

int? _candidateSeason(Vod vod) {
  final seasons = _candidateSeasons(vod);
  return seasons.length == 1 ? seasons.single : null;
}

Set<int> _candidateSeasons(Vod vod) {
  final seasons = <int>{};
  seasons.addAll(_namedSeasons(vod.vodName));
  final payload = vod.tmdb;
  final rawPayload = vod.extra['tmdb'];
  if (payload?.mediaType == TmdbMediaType.tv && rawPayload is Map) {
    final explicitSeason = _seasonInt(rawPayload['season_number']);
    if (explicitSeason != null) seasons.add(explicitSeason);
  }
  return seasons;
}

Set<int> _namedSeasons(String? input) {
  final seasons = <int>{};
  final parsed = sourceSeasonNumber(input);
  if (parsed >= 0) seasons.add(parsed);
  for (final match in sourceSeasonPattern.allMatches(input ?? '')) {
    for (var group = 1; group <= 3; group++) {
      final raw = match.group(group);
      if (raw == null || raw.isEmpty) continue;
      final number = parseChineseNumber(raw);
      if (number != null && number >= 0) seasons.add(number);
    }
  }
  return seasons;
}

int? _namedSeason(String? input) {
  final seasons = _namedSeasons(input);
  return seasons.length == 1 ? seasons.single : null;
}

bool _ancillary(String name) =>
    isExtraEpisodeName(name) || isAncillaryEpisode(name);

int? _seasonInt(Object? value) => value is int && value >= 0 ? value : null;

int? _positiveInt(Object? value) => value is int && value > 0 ? value : null;

NavigationPlaybackTarget navigationTargetFor(
  Vod vod, {
  String? searchTitle,
  TmdbIdentity? identity,
  int? seasonNumber,
  int? episodeNumber,
  ResumeSeed? resumeSeed,
  int? resumeSeasonNumber,
  bool? isMovie,
  Map<int, int> expectedEpisodeCounts = const {},
  Set<int> knownRegularSeasonNumbers = const {},
}) {
  final resolved =
      identity ??
      vod.tmdb?.identity ??
      TmdbIdentity.from(vod.extra['media_type'], vod.extra['tmdb_id']);
  final mediaType =
      resolved?.mediaType ?? TmdbMediaType.parse(vod.extra['media_type']);
  final namedSeason = sourceSeasonNumber(vod.vodName);
  final metadataSeason = vod.tmdb?.seasonNumber;
  return NavigationPlaybackTarget(
    vod: vod,
    searchTitle: searchTitle,
    identity: resolved,
    seasonNumber:
        seasonNumber ??
        (namedSeason > 0
            ? namedSeason
            : metadataSeason != null && metadataSeason > 0
            ? metadataSeason
            : null),
    episodeNumber:
        episodeNumber ??
        ((mediaType == TmdbMediaType.tv || namedSeason > 0) &&
                resumeSeed == null
            ? 1
            : null),
    resumeSeed: resumeSeed,
    resumeSeasonNumber: resumeSeasonNumber,
    isMovie: isMovie ?? (mediaType == TmdbMediaType.movie),
    expectedEpisodeCounts: expectedEpisodeCounts,
    knownRegularSeasonNumbers: knownRegularSeasonNumbers,
  );
}
