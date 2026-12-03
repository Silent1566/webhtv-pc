part of 'navigation_playback_target.dart';

Set<int> navigationKnownRegularSeasons(Object? seasons) => {
  if (seasons is List)
    for (final raw in seasons)
      if (raw is Map)
        if (_seasonInt(raw['season_number']) case final season? when season > 0)
          season,
};

/// A missing score never invalidates reliable work identity or exact playback.
double? navigationSourceCompleteness(
  NavigationPlaybackTarget target,
  Vod vod,
  Iterable<VodPlayLine> lines, {
  int? seasonNumber,
}) {
  if (target.isMovie || target.identity?.isMovie == true) return null;
  final counts = target.expectedEpisodeCounts;
  final regularSeasons = target.knownRegularSeasonNumbers
      .where((season) => season > 0)
      .toSet();
  final season =
      seasonNumber ??
      target.seasonNumber ??
      target.resumeSeasonNumber ??
      (regularSeasons.length == 1 ? regularSeasons.single : null);
  final expected = counts[season];
  if (season == null || expected == null || expected <= 0) return null;

  final vodSeasons = _candidateSeasons(vod);
  final declared = _seasonInt(vod.extra['tmdb_season_number']);
  if (declared != null) vodSeasons.add(declared);
  if (vodSeasons.length > 1) return null;
  double? best;
  for (final line in lines) {
    if (_ancillary(line.flag) || _ancillary(line.playbackFlag)) continue;
    final lineSeasons = navigationSeasonSignals([line.flag, line.playbackFlag]);
    if (lineSeasons.length > 1) continue;
    final hints = {...vodSeasons, ...lineSeasons};
    if (hints.length > 1) continue;
    final hint = hints.firstOrNull;
    final episodeSeasons = {
      for (final episode in line.episodes)
        if (!_ancillary(episode.name) && episode.url.trim().isNotEmpty) ...{
          ..._namedSeasons(episode.name),
          ?_seasonInt(episode.extra['tmdb_season_number']),
        },
    };
    final canInferMissingSeason =
        hints.isEmpty &&
        regularSeasons.length == 1 &&
        regularSeasons.single == season &&
        episodeSeasons.every((value) => value == season);
    final numbers = <int>{};
    var hasKnownSeason = false;
    for (final episode in line.episodes) {
      if (_ancillary(episode.name) || episode.url.trim().isEmpty) continue;
      final metadataSeason = _seasonInt(episode.extra['tmdb_season_number']);
      final namedSeasons = _namedSeasons(episode.name);
      if (namedSeasons.length > 1) continue;
      final namedSeason = namedSeasons.firstOrNull;
      if (metadataSeason != null &&
          namedSeason != null &&
          metadataSeason != namedSeason) {
        continue;
      }
      final episodeSeason =
          metadataSeason ??
          namedSeason ??
          hint ??
          (canInferMissingSeason ? season : null);
      if (episodeSeason == null || hint != null && hint != episodeSeason) {
        continue;
      }
      hasKnownSeason = true;
      if (episodeSeason != season) continue;
      final metadataNumber = _positiveInt(episode.extra['tmdb_episode_number']);
      final namedNumber = _positiveInt(sourceEpisodeNumber(episode.name));
      if (metadataNumber != null &&
          namedNumber != null &&
          metadataNumber != namedNumber) {
        continue;
      }
      final number = metadataNumber ?? namedNumber;
      if (number != null && number <= expected) numbers.add(number);
    }
    if (!hasKnownSeason) continue;
    final score = numbers.length / expected;
    if (best == null || score > best) best = score;
    if (best == 1) return best;
  }
  return best;
}

Map<int, int> navigationExpectedEpisodeCounts({
  required Map<int, int> seasonCounts,
  Map<int, List<TmdbEpisode>> episodesBySeason = const {},
  Object? lastAiredEpisode,
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final today = DateTime.utc(clock.year, clock.month, clock.day);
  final counts = {
    for (final entry in seasonCounts.entries)
      if (entry.key >= 0 && entry.value >= 0) entry.key: entry.value,
  };
  for (final entry in episodesBySeason.entries) {
    final total = counts[entry.key];
    if (total == null) continue;
    final byNumber = <int, DateTime>{};
    for (final episode in entry.value) {
      final date = DateTime.tryParse(episode.date);
      if (episode.seasonNumber == entry.key &&
          episode.number > 0 &&
          episode.number <= total &&
          date != null) {
        byNumber[episode.number] = date;
      }
    }
    if (byNumber.length != total) continue;
    final aired = byNumber.values.where((date) => !date.isAfter(today)).length;
    if (aired > 0) counts[entry.key] = aired;
  }
  if (lastAiredEpisode is Map) {
    final season = _seasonInt(lastAiredEpisode['season_number']);
    final number = _positiveInt(lastAiredEpisode['episode_number']);
    final rawDate = lastAiredEpisode['air_date'];
    final date = rawDate is String ? DateTime.tryParse(rawDate) : null;
    final total = seasonCounts[season];
    if (season != null &&
        number != null &&
        (total == null || total <= 0 || number <= total) &&
        (rawDate == null || date != null && !date.isAfter(today))) {
      counts[season] = number;
    }
  }
  return counts;
}
