import 'tmdb_detail_model.dart';
import 'tmdb_identity.dart';
import 'tmdb_media.dart';

/// MDBList 的作品快照只提供展示字段。评分走独立的评分规则，编号不参与绑定。
TmdbDetailData parseMdblistMetadata(
  Map<String, Object?> json,
  TmdbMediaType mediaType,
) {
  final poster = _url(json['poster']) ?? _url(json['poster_en']);
  final backdrop = _url(json['backdrop']);
  final spoken = _names(json['spoken_languages'] ?? json['spoken_language']);
  final released = _text(json['released']);
  final year = _positive(json['year']);
  final tv = mediaType == TmdbMediaType.tv;
  return TmdbDetailData(
    mediaType: mediaType,
    title: _text(json['title']) ?? _text(json['title_en']) ?? '',
    originalTitle: _text(json['original_title']) ?? _text(json['title_en']) ?? '',
    overview: _text(json['description']) ?? _text(json['description_en']),
    posterUrl: poster,
    posterUrls: [?poster],
    backdropUrls: [?backdrop],
    genres: _names(json['genres'] ?? json['genre']),
    countries: _names(json['countries'] ?? json['country']).map((s) => s.length == 2 ? s.toUpperCase() : s).toSet().toList(),
    languages: spoken.isEmpty ? _names(json['language']) : spoken,
    releaseDate: released ?? (year >= 1000 && year <= 9999 ? '$year' : ''),
    runtime: _positive(json['runtime']),
    status: _text(json['status']) ?? '',
    seasonCount: tv ? _positive(json['seasons'] ?? json['season_count']) : 0,
    episodeCount: tv ? _positive(json['episodes'] ?? json['episode_count']) : 0,
    networks: { ..._names(json['streams']), ..._names(json['watch_providers']) }.take(2).toList(),
  );
}

String? _text(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty || text == 'N/A' || text == 'null' ? null : text;
}

int _positive(Object? value) {
  final result = int.tryParse('$value') ?? 0;
  return result > 0 ? result : 0;
}

List<String> _names(Object? value) {
  final items = value is String ? value.split(RegExp(r'[,|/]')) : value;
  if (items is! List) return const [];
  return {
    for (final item in items)
      if (_text(item is Map ? item['name'] : item) case final String name) name,
  }.toList();
}

String? _url(Object? value) {
  final text = _text(value);
  if (text == null) return null;
  final uri = Uri.tryParse(text);
  return uri != null && uri.host.isNotEmpty && uri.userInfo.isEmpty && (uri.scheme == 'https' || uri.scheme == 'http') ? text : null;
}

/// 仅接受受支持的 YouTube 链接，沿用 TmdbVideo 的 key 校验和播放地址。
List<TmdbVideo> parseMdblistTrailer(Object? value, TmdbMediaType mediaType) {
  final url = _url(value);
  if (url == null) return const [];
  final uri = Uri.parse(url);
  final key = switch (uri.host) {
    'youtube.com' || 'www.youtube.com' || 'm.youtube.com' when uri.path == '/watch' => uri.queryParameters['v'],
    'youtu.be' when uri.pathSegments.length == 1 => uri.pathSegments.first,
    _ => null,
  };
  if (key == null || !tmdbVideoSafeKey.hasMatch(key)) return const [];
  return [TmdbVideo(
    id: key, key: key, site: 'YouTube', name: '预告片', type: 'Trailer',
    scope: mediaType == TmdbMediaType.tv ? TmdbVideoScope.tv : TmdbVideoScope.movie,
  )];
}
