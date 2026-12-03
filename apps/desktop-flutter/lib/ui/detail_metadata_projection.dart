import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../core/protocol.dart';
import '../core/tmdb_detail_model.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_media.dart';

/// A detached, type-sensitive JSON value snapshot, independent of map order.
class DetailValueSnapshot {
  DetailValueSnapshot(Object? value) : _value = _capture(value);

  final Object? _value;

  bool matches(Object? value) => _matches(_value, value);

  List<int>? changedListIndices(List<Object?> values) {
    final saved = _value;
    if (saved is! List || saved.length != values.length ||
        !smallDetailValue(values, 16384, 256 * 1024)) {
      return null;
    }
    return [
      for (var i = 0; i < values.length; i++)
        if (!_matches(saved[i], values[i])) i,
    ];
  }

  bool? matchesIfSmall(
    Object? value, {
    int limit = 512,
    int textLimit = 16 * 1024,
  }) {
    if (!smallDetailValue(value, limit, textLimit)) return null;
    return _matches(_value, value);
  }

  static DetailValueSnapshot? captureIfSmall(
    Object? value, {
    int limit = 512,
    int textLimit = 16 * 1024,
  }) {
    if (!smallDetailValue(value, limit, textLimit)) return null;
    return DetailValueSnapshot(value);
  }

  static Object? _capture(Object? value) {
    if (value is Map) {
      return <(Type, Object?), Object?>{
        for (final entry in value.entries)
          (entry.key.runtimeType, entry.key): _capture(entry.value),
      };
    }
    if (value is List) return [for (final item in value) _capture(item)];
    return (value.runtimeType, value);
  }

  static bool _matches(Object? saved, Object? value) {
    if (saved is Map<(Type, Object?), Object?>) {
      if (value is! Map || saved.length != value.length) return false;
      for (final entry in value.entries) {
        final key = (entry.key.runtimeType, entry.key);
        if (!saved.containsKey(key) || !_matches(saved[key], entry.value)) {
          return false;
        }
      }
      return true;
    }
    if (saved is List) {
      if (value is! List || saved.length != value.length) return false;
      for (var i = 0; i < saved.length; i++) {
        if (!_matches(saved[i], value[i])) return false;
      }
      return true;
    }
    return saved == (value.runtimeType, value);
  }
}

/// Large requests retain only a streamed digest and bounded identity tokens.
class DetailValueFingerprint {
  DetailValueFingerprint._(this._digest, this._identities);

  final Digest _digest;
  final List<(Type, Object?)> _identities;

  bool matches(DetailValueFingerprint other) =>
      _digest == other._digest && listEquals(_identities, other._identities);

  static DetailValueFingerprint? capture(Object? value) {
    final output = _DetailDigestSink();
    final bytes = sha256.startChunkedConversion(output);
    final text = utf8.encoder.startChunkedConversion(bytes);
    final chunk = StringBuffer();
    var chunkLength = 0;
    void addText(String value) {
      chunk.write(value);
      chunkLength += value.length;
      if (chunkLength >= 4096) {
        text.add(chunk.toString());
        chunk.clear();
        chunkLength = 0;
      }
    }
    final identities = <(Type, Object?)>[];
    final active = Set<Object>.identity();
    void write(Object? current, int depth) {
      if (depth > 64) throw const FormatException('detail value too deep');
      if (current is Map) {
        if (!active.add(current)) throw const FormatException('cyclic detail value');
        final keys = current.keys.toList();
        if (keys.any((key) => key is! String)) {
          throw const FormatException('non-JSON detail key');
        }
        keys.sort((a, b) => (a as String).compareTo(b as String));
        addText('m;');
        for (final key in keys) {
          write(key, depth + 1);
          write(current[key], depth + 1);
        }
        addText('e;');
        active.remove(current);
      } else if (current is List) {
        if (!active.add(current)) throw const FormatException('cyclic detail value');
        addText('l;');
        for (final item in current) { write(item, depth + 1); }
        addText('e;');
        active.remove(current);
      } else if (current is String) {
        addText('s ${current.length}:');
        addText(current);
      } else if (current is int) {
        addText('i $current;');
      } else if (current is double) {
        addText('d $current;');
      } else if (current is bool) {
        addText(current ? 't;' : 'f;');
      } else if (current == null) {
        addText('n;');
      } else {
        if (identities.length == 128) {
          throw const FormatException('too many detail identities');
        }
        identities.add((current.runtimeType, current));
        addText('o;');
      }
    }

    try {
      write(value, 0);
    } on FormatException {
      chunk.clear();
      text.close();
      return null;
    }
    if (chunk.isNotEmpty) text.add(chunk.toString());
    text.close();
    return DetailValueFingerprint._(output.digest!, identities);
  }
}

class _DetailDigestSink implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest value) => digest = value;
  @override
  void close() {}
}

bool smallDetailValue(Object? value, [int limit = 64, int textLimit = 16 * 1024]) {
  var remaining = limit;
  var remainingText = textLimit;
  final pending = <(Object?, int)>[(value, 0)];
  while (pending.isNotEmpty) {
    if (--remaining < 0) return false;
    final (current, depth) = pending.removeLast();
    if (depth > 16) return false;
    if (current is String) {
      remainingText -= current.length;
      if (remainingText < 0) return false;
    } else if (current is Map) {
      if (pending.length + current.length * 2 > remaining) return false;
      for (final entry in current.entries) {
        pending.add((entry.key, depth + 1));
        pending.add((entry.value, depth + 1));
      }
    } else if (current is List) {
      if (pending.length + current.length > remaining) return false;
      for (final item in current) {
        pending.add((item, depth + 1));
      }
    }
  }
  return true;
}

List<Object?> detailVodValues(Vod vod) => [
  vod.vodId, vod.vodName, vod.vodPic, vod.vodRemarks, vod.vodContent,
  vod.vodArea, vod.vodYear, vod.vodDirector, vod.vodActor,
  vod.vodPlayFrom, vod.vodPlayUrl, vod.vodTag, vod.extra,
];

List<Object?> detailItemValues(TmdbItem item) => [
  item.tmdbId, item.mediaType, item.title, item.subtitle, item.overview,
  item.posterUrl, item.backdropUrl, item.credit, item.rating,
  item.tmdbRating, item.originalLanguage, item.originCountry,
  item.department, item.genreIds,
];

List<Object?> detailEpisodeValue(TmdbEpisode episode) => [
  episode.number, episode.seasonNumber, episode.tmdbId, episode.title,
  episode.date, episode.overview, episode.stillUrl, episode.runtime,
  episode.voteAverage,
];

// Appended recommendation/video payloads do not feed the detail presentation.
Map<String, Object?>? detailProjectionValues(Map<String, Object?>? detail) =>
    detail == null ? null : <String, Object?>{
      for (final entry in detail.entries)
        if (entry.key != 'recommendations' && entry.key != 'similar' &&
            entry.key != 'videos') entry.key: entry.value,
    };

List<Object?> _detailPresentationValues(TmdbDetailData data) => [
  data.tmdbId, data.mediaType, data.title, data.originalTitle, data.overview,
  data.tagline, data.posterUrl, data.backdropUrls, data.posterUrls,
  data.photoUrls, data.stillUrls,
  for (final season in data.seasons) [
    season.number, season.episodeCount, season.name, season.airDate,
    season.overview, season.posterUrl,
  ],
  for (final people in [data.cast, data.creators, data.crew, data.creatorTeam]) [
    for (final person in people) [
      person.personId, person.name, person.subtitle, person.profileUrl,
      person.knownForDepartment, person.biography, person.ref,
    ],
  ],
  data.directors, data.writers, data.genres, data.countries, data.languages,
  data.networks, data.rating, data.ratingSourceLabel, data.voteCount,
  data.releaseDate, data.runtime, data.seasonCount, data.episodeCount,
  data.status, data.homepage,
];

/// Only the latest conversion and detached inputs survive repeated reads.
class DetailMetadataProjection {
  DetailValueSnapshot? _inputs;
  DetailValueSnapshot? _detail;
  DetailValueFingerprint? _overflowDetail;
  DetailValueFingerprint? _uncapturablePresentation;
  TmdbDetailData? _data;

  void clear() {
    _inputs = null;
    _detail = null;
    _overflowDetail = null;
    _uncapturablePresentation = null;
    _data = null;
  }

  TmdbDetailData? resolve({
    required TmdbItem? item,
    required Map<String, Object?>? detail,
    required String imageBase,
    required String backdropBase,
    required List<TmdbEpisode> episodes,
  }) {
    if (item == null) {
      clear();
      return null;
    }
    final episodeRuntime = detail?['episode_run_time'];
    final hasDetailRuntime = tmdbInt(detail?['runtime']) > 0 ||
        (episodeRuntime is List && episodeRuntime.isNotEmpty &&
            tmdbInt(episodeRuntime.first) > 0);
    final runtime = detail == null || hasDetailRuntime
        ? 0 : tmdbTypicalRuntime(episodes);
    final inputs = <Object?>[
      detailItemValues(item), imageBase, backdropBase, runtime,
    ];
    final values = detailProjectionValues(detail);
    const nodeLimit = 8192;
    const textLimit = 256 * 1024;
    final detailMatches = _detail?.matches(values);
    final detailIsSmall = detailMatches == true ||
        smallDetailValue(values, nodeLimit, textLimit);
    final fingerprint = detailIsSmall
        ? null : DetailValueFingerprint.capture(values);
    if (!detailIsSmall && fingerprint == null) {
      final projected = _project(item, detail, imageBase, backdropBase, runtime);
      final presentation = DetailValueFingerprint.capture(
          _detailPresentationValues(projected));
      if (_data != null && (_inputs?.matches(inputs) ?? false) &&
          presentation != null &&
          (_uncapturablePresentation?.matches(presentation) ?? false)) {
        return _data;
      }
      _inputs = DetailValueSnapshot.captureIfSmall(inputs, limit: 1024);
      _detail = null;
      _overflowDetail = null;
      _uncapturablePresentation = presentation;
      return _data = projected;
    }
    _uncapturablePresentation = null;
    final sameDetail = detailIsSmall
        ? detailMatches ?? false
        : fingerprint != null && (_overflowDetail?.matches(fingerprint) ?? false);
    if (_data != null && (_inputs?.matches(inputs) ?? false) && sameDetail) {
      return _data;
    }
    _inputs = DetailValueSnapshot.captureIfSmall(inputs, limit: 1024);
    _detail = detailIsSmall ? DetailValueSnapshot(values) : null;
    _overflowDetail = fingerprint;
    return _data = _project(item, detail, imageBase, backdropBase, runtime);
  }

  TmdbDetailData _project(
    TmdbItem item,
    Map<String, Object?>? detail,
    String imageBase,
    String backdropBase,
    int runtime,
  ) => detail == null
      ? TmdbDetailData.fromItem(item)
      : TmdbDetailData.fromDetail(
          detail,
          imageBase: imageBase,
          backdropBase: backdropBase,
          item: item,
          runtimeFallback: runtime,
        );
}
