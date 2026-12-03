part of 'browse_pages.dart';

/// Only the last set of value inputs and its projection survive a page rebuild.
class _EpisodeProjectionCache<T extends Object> {
  List<Object?>? _inputs;
  T? _value;

  T resolve(List<Object?> inputs, T Function() project) {
    if (_value != null && listEquals(_inputs, inputs)) return _value!;
    final value = project();
    _inputs = inputs;
    return _value = value;
  }
}

class _EpisodeMapSnapshot {
  _EpisodeMapSnapshot(Map<Object?, Object?> source) {
    for (final entry in source.entries) {
      final tokens = <Object?>[];
      _appendEpisodeValues(tokens, entry.value);
      _fields[(entry.key.runtimeType, entry.key)] = tokens;
    }
  }

  final _fields = <(Type, Object?), List<Object?>>{};

  @override
  bool operator ==(Object other) =>
      other is _EpisodeMapSnapshot &&
      _fields.length == other._fields.length &&
      _fields.entries.every(
        (entry) => listEquals(entry.value, other._fields[entry.key]),
      );

  @override
  int get hashCode => Object.hashAllUnordered(
    _fields.entries.map(
      (entry) => Object.hash(entry.key, Object.hashAll(entry.value)),
    ),
  );
}

void _appendEpisodeValues(List<Object?> values, Object? value) {
  if (value is Map) {
    values.add(_EpisodeMapSnapshot(value));
  } else if (value is List) {
    values.add((List, value.length));
    for (final item in value) {
      _appendEpisodeValues(values, item);
    }
  } else {
    values.add((value.runtimeType, value));
  }
}

Record _metadataEpisodeValue(TmdbEpisode episode) => (
  episode.number,
  episode.seasonNumber,
  episode.tmdbId,
  episode.title,
  episode.date,
  episode.overview,
  episode.stillUrl,
  episode.runtime,
  episode.voteAverage,
);

/// Metadata arrives in separate batches inside one generation, including
/// updates to previously seen seasons. Capture the episode values themselves.
List<Object?> _metadataEpisodeInputs(TmdbState? tmdb) {
  if (tmdb == null) return const [null];
  final metadata = tmdb.episodeMetadataByNumber;
  return [
    tmdb.identity,
    tmdb.vodId,
    tmdb.generation,
    tmdb.metadataGeneration,
    tmdb.detail?['id'],
    tmdb.detail?['media_type'],
    tmdb.sourceLine?.flagKey,
    tmdb.selectedSeason,
    tmdb.seasonEpoch,
    tmdb.availableSeasons.length,
    ...tmdb.availableSeasons,
    tmdb.seasonEpisodeCounts.length,
    for (final e in tmdb.seasonEpisodeCounts.entries) (e.key, e.value),
    tmdb.episodes.length,
    for (final episode in tmdb.episodes) _metadataEpisodeValue(episode),
    metadata.length,
    for (final e in metadata.entries) (e.key, _metadataEpisodeValue(e.value)),
    tmdb.episodesBySeason.length,
    for (final season in tmdb.episodesBySeason.entries) ...[
      (season.key, season.value.length),
      for (final episode in season.value) _metadataEpisodeValue(episode),
    ],
  ];
}

class _RenderedEpisodeLine {
  factory _RenderedEpisodeLine(
    VodPlayLine rawLine,
    List<VodEpisode> full,
    List<VodEpisode> visible,
    bool bound,
  ) {
    final raw = List<VodEpisode>.unmodifiable(rawLine.episodes);
    final fullEpisodes = identical(full, rawLine.episodes)
        ? raw
        : List<VodEpisode>.unmodifiable(full);
    final episodes = identical(visible, full)
        ? fullEpisodes
        : identical(visible, rawLine.episodes)
        ? raw
        : List<VodEpisode>.unmodifiable(visible);
    return _RenderedEpisodeLine._(
      rawLine.copyWith(episodes: raw),
      fullEpisodes,
      episodes,
      bound,
    );
  }

  _RenderedEpisodeLine._(
    this.rawLine,
    this.fullEpisodes,
    this.episodes,
    this.bound,
  );

  final VodPlayLine rawLine;
  final List<VodEpisode> fullEpisodes;
  final List<VodEpisode> episodes;
  final bool bound;
  late final sourceIndices = sourceEpisodeIndices(rawLine.episodes, episodes);
  final heroCardsBySourceIndex = <int, TmdbEpisodeCard?>{};
}

typedef _DetailEpisodeProjection = ({
  List<_RenderedEpisodeLine> lines,
  Map<String, int> counts,
  List<EpisodeGroup> groups,
  List<VodEpisode> ordered,
  List<TmdbEpisodeCard> cards,
  bool hasDuplicates,
  Set<int> manualIndexes,
  Set<int> duplicateIndexes,
  List<int> aiSeasons,
  bool aiSkipped,
});
