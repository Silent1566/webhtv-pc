/// MDBList 多平台评分纯函数解析（不依赖 Flutter 或网络）。
///
/// 负责把 MDBList `/tmdb/{movie,show}/{id}` 或 `/imdb/{movie,show,any}/{id}`
/// 返回体中的 `ratings`、`score`、`ids` 与各平台 `url` 归一为 [DetailRatingValues]：
/// - 量纲归一：IMDb/MAL 十分制（`8.1`）、烂番茄/爆米花/Trakt 百分制（`97%`）、
///   Metacritic 百分数（`87/100`）、Letterboxd 五分制（`4.0/5`）、RogerEbert 四分制
///   （`3.5/4`）、MDBList 综合分十分制（`8.6`，兼容旧版 0~100 自动除以 10）；
/// - 缺值、0、负值或超量程一律当未取得（不占位）；
/// - 解析各平台有效直达链接（仅返回安全 `https://` URL，不编造死链）。
library;

import 'detail_ratings.dart';
import 'tmdb_identity.dart';

/// 把 MDBList 单作品详情响应解析为 [DetailRatingValues]。
DetailRatingValues parseMdblistRatings(
  Map<String, Object?> json, {
  required TmdbMediaType mediaType,
}) {
  if (json.isEmpty) return DetailRatingValues.empty;
  final rawRatings = json['ratings'];
  final rawIds = json['ids'];
  final ids = rawIds is Map ? rawIds : const <Object?, Object?>{};
  final isTv = mediaType == TmdbMediaType.tv;

  var imdb = '';
  var imdbVotes = '';
  var rottenTomatoes = '';
  var rottenTomatoesVotes = '';
  var rottenTomatoesUrl = '';
  var rottenTomatoesAudience = '';
  var rottenTomatoesAudienceVotes = '';
  var metacritic = '';
  var metacriticVotes = '';
  var metacriticUrl = '';
  var trakt = '';
  var traktVotes = '';
  var traktUrl = '';
  var letterboxd = '';
  var letterboxdVotes = '';
  var letterboxdUrl = '';
  var myAnimeList = '';
  var myAnimeListVotes = '';
  var myAnimeListUrl = '';
  var rogerEbert = '';
  var rogerEbertUrl = '';
  var mdblistScore = '';
  var mdblistUrl = '';

  if (rawRatings is List) {
    for (final entry in rawRatings) {
      if (entry is! Map) continue;
      final source = '${entry['source'] ?? ''}'.trim().toLowerCase();
      if (source.isEmpty) continue;
      final value = _asDouble(entry['value']);
      final score = _asDouble(entry['score']);
      final votes = _formatVotes(entry['votes']);
      final rawUrl = entry['url'];

      switch (source) {
        case 'imdb':
          final parsed = _tenths(value, score: score);
          if (parsed.isNotEmpty) {
            imdb = parsed;
            if (votes.isNotEmpty) imdbVotes = votes;
          }
        case 'tomatoes':
          final parsed = _percent(value, score: score);
          if (parsed.isNotEmpty) {
            rottenTomatoes = parsed;
            if (votes.isNotEmpty) rottenTomatoesVotes = votes;
          }
          final url = _rottenUrl(rawUrl);
          if (url.isNotEmpty) rottenTomatoesUrl = url;
        case 'popcorn':
        case 'tomatoesaudience':
        case 'audience':
        case 'rtaudience':
          final parsed = _percent(value, score: score);
          if (parsed.isNotEmpty) {
            rottenTomatoesAudience = parsed;
            if (votes.isNotEmpty) rottenTomatoesAudienceVotes = votes;
          }
          if (rottenTomatoesUrl.isEmpty) {
            final url = _rottenUrl(rawUrl);
            if (url.isNotEmpty) rottenTomatoesUrl = url;
          }
        case 'metacritic':
          final parsed = _outOfHundred(value, score: score);
          if (parsed.isNotEmpty) {
            metacritic = parsed;
            if (votes.isNotEmpty) metacriticVotes = votes;
          }
          final url = _metacriticUrl(rawUrl, isTv: isTv);
          if (url.isNotEmpty) metacriticUrl = url;
        case 'trakt':
          final parsed = _percent(value, score: score);
          if (parsed.isNotEmpty) {
            trakt = parsed;
            if (votes.isNotEmpty) traktVotes = votes;
          }
          final url = _traktUrl(rawUrl, isTv: isTv);
          if (url.isNotEmpty) traktUrl = url;
        case 'letterboxd':
          final parsed = _outOfFive(value, score: score);
          if (parsed.isNotEmpty) {
            letterboxd = parsed;
            if (votes.isNotEmpty) letterboxdVotes = votes;
          }
          final url = _letterboxdUrl(rawUrl);
          if (url.isNotEmpty) letterboxdUrl = url;
        case 'myanimelist':
        case 'mal':
          final parsed = _tenths(value, score: score);
          if (parsed.isNotEmpty) {
            myAnimeList = parsed;
            if (votes.isNotEmpty) myAnimeListVotes = votes;
          }
          final url = _malUrl(rawUrl);
          if (url.isNotEmpty) myAnimeListUrl = url;
        case 'rogerebert':
          final parsed = _outOfFour(value);
          if (parsed.isNotEmpty) {
            rogerEbert = parsed;
          }
          final url = _rogerEbertUrl(rawUrl);
          if (url.isNotEmpty) rogerEbertUrl = url;
        case 'mdblist':
          final parsed = _mdblistScore(value, score: score);
          if (parsed.isNotEmpty) mdblistScore = parsed;
          final url = _mdblistUrl(rawUrl, isTv: isTv);
          if (url.isNotEmpty) mdblistUrl = url;
      }
    }
  }

  if (mdblistScore.isEmpty) {
    final topScore = _asDouble(json['score']) ?? _asDouble(json['score_average']);
    mdblistScore = _mdblistScore(topScore);
  }

  // 从 ids 补全直达链接（仅在 ratings 项未提供有效 url 时）。
  if (traktUrl.isEmpty) {
    traktUrl = _traktIdUrl(ids['trakt'], isTv: isTv);
  }
  if (myAnimeListUrl.isEmpty) {
    myAnimeListUrl = _malIdUrl(ids['mal']);
  }
  if (mdblistUrl.isEmpty) {
    final imdbId = _cleanId(ids['imdb']) ?? _cleanId(json['imdb_id']);
    if (imdbId != null && _imdbIdPattern.hasMatch(imdbId)) {
      mdblistUrl = mdblistTitleUrl(mediaType, imdbId);
    } else {
      final slug = _cleanId(ids['mdblist']);
      if (slug != null && _safePathSegment.hasMatch(slug)) {
        mdblistUrl = mdblistTitleUrl(mediaType, slug);
      }
    }
  }

  return DetailRatingValues(
    imdb: imdb,
    imdbVotes: imdbVotes,
    rottenTomatoes: rottenTomatoes,
    rottenTomatoesVotes: rottenTomatoesVotes,
    rottenTomatoesUrl: rottenTomatoesUrl,
    rottenTomatoesAudience: rottenTomatoesAudience,
    rottenTomatoesAudienceVotes: rottenTomatoesAudienceVotes,
    metacritic: metacritic,
    metacriticVotes: metacriticVotes,
    metacriticUrl: metacriticUrl,
    trakt: trakt,
    traktVotes: traktVotes,
    traktUrl: traktUrl,
    letterboxd: letterboxd,
    letterboxdVotes: letterboxdVotes,
    letterboxdUrl: letterboxdUrl,
    myAnimeList: myAnimeList,
    myAnimeListVotes: myAnimeListVotes,
    myAnimeListUrl: myAnimeListUrl,
    rogerEbert: rogerEbert,
    rogerEbertUrl: rogerEbertUrl,
    mdblist: mdblistScore,
    mdblistUrl: mdblistUrl,
  );
}

final RegExp _imdbIdPattern = RegExp(r'^tt\d+$', caseSensitive: false);
final RegExp _safePathSegment = RegExp(r'^[A-Za-z0-9._-]+$');
final RegExp _positiveIntPattern = RegExp(r'^[1-9]\d*$');

double? _asDouble(Object? raw) {
  if (raw is num) {
    final v = raw.toDouble();
    return v.isFinite ? v : null;
  }
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final v = double.tryParse(text);
    return v != null && v.isFinite ? v : null;
  }
  return null;
}

String _formatVotes(Object? raw) {
  if (raw is num) {
    if (!raw.isFinite || raw <= 0) return '';
    return compactVoteCount(raw.round().toString());
  }
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return compactVoteCount(trimmed);
  }
  return '';
}

String? _cleanId(Object? raw) {
  if (raw == null) return null;
  final text = '$raw'.trim();
  return text.isEmpty ? null : text;
}

String _tenths(double? value, {double? score}) {
  if (value != null && value > 0 && value <= 10) {
    return value.toStringAsFixed(1);
  }
  if (score != null && score > 0 && score <= 100) {
    return (score / 10).toStringAsFixed(1);
  }
  return '';
}

String _percent(double? value, {double? score}) {
  final raw = (value != null && value > 0 && value <= 100)
      ? value
      : (score != null && score > 0 && score <= 100 ? score : null);
  if (raw == null) return '';
  return '${raw.round()}%';
}

String _outOfHundred(double? value, {double? score}) {
  final raw = (value != null && value > 0 && value <= 100)
      ? value
      : (score != null && score > 0 && score <= 100 ? score : null);
  if (raw == null) return '';
  return '${raw.round()}/100';
}

/// Letterboxd 原始为 5 分制；历史 MDBList 样本中也出现过 10 分制 value（如 8 / score 80），
/// 这里统一换算成 5 分制文案（`x.x/5`）。
String _outOfFive(double? value, {double? score}) {
  if (value != null && value > 0 && value <= 5) {
    return '${value.toStringAsFixed(1)}/5';
  }
  if (value != null && value > 5 && value <= 10) {
    return '${(value / 2).toStringAsFixed(1)}/5';
  }
  if (score != null && score > 0 && score <= 100) {
    return '${(score / 20).toStringAsFixed(1)}/5';
  }
  return '';
}

String _outOfFour(double? value) {
  if (value == null || value <= 0 || value > 4) return '';
  final rounded = (value * 2).round() / 2;
  final label = rounded == rounded.roundToDouble()
      ? rounded.toStringAsFixed(0)
      : rounded.toStringAsFixed(1);
  return '$label/4';
}

/// MDBList Score：支持 2026-07 后的 0~10 十分制与旧版 0~100 百分制，均归一为十分制。
String _mdblistScore(double? value, {double? score}) {
  final raw = (value != null && value > 0) ? value : score;
  if (raw == null || raw <= 0 || raw > 100) return '';
  final normalized = raw <= 10 ? raw : raw / 10;
  return normalized.toStringAsFixed(1);
}

String _safeHttpsUrl(Object? raw, String hostPrefix) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty) return '';
  if (text.startsWith('https://') || text.startsWith('http://')) {
    final uri = Uri.tryParse(text);
    if (uri == null || !uri.hasAuthority) return '';
    return uri.scheme == 'http' ? uri.replace(scheme: 'https').toString() : uri.toString();
  }
  if (text.startsWith('//') ||
      text.contains(':') ||
      text.contains('..') ||
      text.contains(' ')) {
    return '';
  }
  final path = text.startsWith('/') ? text : '/$text';
  return '$hostPrefix$path';
}

String _rottenUrl(Object? raw) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  return _safeHttpsUrl(text, 'https://www.rottentomatoes.com');
}

String _metacriticUrl(Object? raw, {required bool isTv}) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return _safeHttpsUrl(text, 'https://www.metacritic.com');
  }
  if (text.startsWith('/movie/') || text.startsWith('/tv/')) {
    return _safeHttpsUrl(text, 'https://www.metacritic.com');
  }
  final slug = text.startsWith('/') ? text.substring(1) : text;
  if (slug.isEmpty || !_safePathSegment.hasMatch(slug)) return '';
  return 'https://www.metacritic.com/${isTv ? 'tv' : 'movie'}/$slug/';
}

String _traktUrl(Object? raw, {required bool isTv}) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return _safeHttpsUrl(text, 'https://trakt.tv');
  }
  if (text.startsWith('/movies/') || text.startsWith('/shows/')) {
    return _safeHttpsUrl(text, 'https://trakt.tv');
  }
  final slug = text.startsWith('/') ? text.substring(1) : text;
  if (slug.isEmpty || !_safePathSegment.hasMatch(slug)) return '';
  return 'https://trakt.tv/${isTv ? 'shows' : 'movies'}/$slug';
}

String _traktIdUrl(Object? raw, {required bool isTv}) {
  final id = _cleanId(raw);
  if (id == null || !_positiveIntPattern.hasMatch(id)) return '';
  return 'https://trakt.tv/${isTv ? 'shows' : 'movies'}/$id';
}

String _letterboxdUrl(Object? raw) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  return _safeHttpsUrl(text, 'https://letterboxd.com');
}

String _malUrl(Object? raw) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return _safeHttpsUrl(text, 'https://myanimelist.net');
  }
  if (_positiveIntPattern.hasMatch(text)) {
    return 'https://myanimelist.net/anime/$text';
  }
  return _safeHttpsUrl(text, 'https://myanimelist.net');
}

String _malIdUrl(Object? raw) {
  final id = _cleanId(raw);
  if (id == null || !_positiveIntPattern.hasMatch(id)) return '';
  return 'https://myanimelist.net/anime/$id';
}

String _rogerEbertUrl(Object? raw) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return _safeHttpsUrl(text, 'https://www.rogerebert.com');
  }
  if (text.startsWith('/reviews/')) {
    return _safeHttpsUrl(text, 'https://www.rogerebert.com');
  }
  final slug = text.startsWith('/') ? text.substring(1) : text;
  if (slug.isEmpty || !_safePathSegment.hasMatch(slug)) return '';
  return 'https://www.rogerebert.com/reviews/$slug';
}

String _mdblistUrl(Object? raw, {required bool isTv}) {
  if (raw is! String) return '';
  final text = raw.trim();
  if (text.isEmpty || text == 'null') return '';
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return _safeHttpsUrl(text, 'https://mdblist.com');
  }
  if (text.startsWith('/movie/') || text.startsWith('/show/')) {
    return _safeHttpsUrl(text, 'https://mdblist.com');
  }
  final slug = text.startsWith('/') ? text.substring(1) : text;
  if (slug.isEmpty || !_safePathSegment.hasMatch(slug)) return '';
  return 'https://mdblist.com/${isTv ? 'show' : 'movie'}/$slug';
}
