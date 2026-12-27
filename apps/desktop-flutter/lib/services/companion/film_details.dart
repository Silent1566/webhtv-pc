import '../../core/tmdb_identity.dart';
import 'playback.dart';

/// Projects only credits and rating from a cached TMDB work, never from a title
/// match or an episode record. Normal TMDB detail responses omit media_type.
Map<String, Object>? companionFilmDetails(
  CompanionPlayback playback,
  Map<String, Object?>? cached,
) {
  final id = playback.tmdbId;
  if (id == null ||
      id <= 0 ||
      cached == null ||
      cached['id'] is! int ||
      cached['id'] != id) {
    return null;
  }
  final type = cached.containsKey('media_type')
      ? TmdbMediaType.parse(cached['media_type'])
      : switch ((cached['name'], cached['title'])) {
          (String(), null) => TmdbMediaType.tv,
          (null, String()) => TmdbMediaType.movie,
          _ => null,
        };
  final expected = playback.isTv ? TmdbMediaType.tv : TmdbMediaType.movie;
  if (type != expected) return null;
  final date = cached[playback.isTv ? 'first_air_date' : 'release_date'];
  final year = date is String
      ? int.tryParse(_tmdbDate.firstMatch(date)?.group(1) ?? '')
      : null;
  final playbackYear = playback.year;
  if (year != null &&
      year > 0 &&
      playbackYear != null &&
      playbackYear > 0 &&
      year != playbackYear) {
    return null;
  }

  final credits = cached['credits'];
  final aggregate = playback.isTv ? cached['aggregate_credits'] : null;
  final cast = <Map<String, String>>[];
  final actors = <(String, String?)>{};
  for (final row in _rows(
    aggregate,
    'cast',
  ).followedBy(_rows(credits, 'cast'))) {
    final name = _creditLabel(row['name']);
    if (name == null) continue;
    var role = _creditLabel(row['character']);
    if (role == null) {
      for (final part in _rows(row, 'roles')) {
        role = _creditLabel(part['character']);
        if (role != null) break;
      }
    }
    if (!actors.add((name, role))) continue;
    cast.add({'name': name, 'role': ?role});
    if (cast.length == 12) break;
  }

  final directors = <String>{}, writers = <String>{};
  void addJob(String name, Object? raw) {
    if (raw is! String) return;
    switch (raw.trim().toLowerCase()) {
      case 'director':
        if (directors.length < 4) directors.add(name);
      case 'writer' || 'screenplay' || 'teleplay' || 'story':
        if (writers.length < 4) writers.add(name);
    }
  }

  for (final row in _rows(
    credits,
    'crew',
  ).followedBy(_rows(aggregate, 'crew'))) {
    final name = _creditLabel(row['name']);
    if (name == null) continue;
    addJob(name, row['job']);
    for (final job in _rows(row, 'jobs')) {
      addJob(name, job['job']);
    }
    if (directors.length == 4 && writers.length == 4) break;
  }
  final vote = cached['vote_average'];
  final rating = vote is num && vote.isFinite && vote >= 0 && vote <= 10
      ? vote
      : null;
  if (cast.isEmpty && directors.isEmpty && writers.isEmpty && rating == null) {
    return null;
  }
  return {
    'media_type': expected.wireName,
    'tmdb_id': id,
    if (year != null && year > 0) 'year': year,
    if (cast.isNotEmpty) 'cast': cast,
    if (directors.isNotEmpty) 'directors': directors.toList(),
    if (writers.isNotEmpty) 'writers': writers.toList(),
    'rating': ?rating,
  };
}

Iterable<Map<Object?, Object?>> _rows(Object? raw, String field) {
  final rows = raw is Map ? raw[field] : null;
  return rows is List ? rows.whereType<Map<Object?, Object?>>() : const [];
}

final _tmdbDate = RegExp(r'^(\d{4})(?:-\d{2}-\d{2})?$');
// Credit records can be malformed. Drop recognizable paths, URLs and tokens
// before clipping so a truncated credential cannot become a label.
final _unsafeCredit = RegExp(
  r'[/\\<>@=\x00-\x1f\x7f]|\w+:\S|\.[a-z]{2,}(?:\b|[.:?#])|'
  r'\b(?:bearer|api[_ -]?key|token|secret)\s*[: ]|\b(?:sk|pk)[_-][a-z0-9_-]{8,}|[a-z0-9_-]{28,}',
  caseSensitive: false,
);

String? _creditLabel(Object? raw) {
  if (raw is! String || _unsafeCredit.hasMatch(raw)) return null;
  final value = raw.trim();
  return value.isEmpty
      ? null
      : String.fromCharCodes(value.runes.take(45)).trimRight();
}
