import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/subtitle_provider.dart';
import '../../core/subtitle_settings.dart';
import '../subtitle_asset_store.dart';
import 'provider.dart';

class SubSourceSubtitleProvider extends SubtitleProvider {
  SubSourceSubtitleProvider({
    required String apiKey,
    http.Client? client,
    this.cacheDir = '',
  }) : _client = _SubSourceClient(client ?? http.Client(), apiKey.trim());

  static const _host = 'api.subsource.net';
  static final _idPattern = RegExp(r'^[a-zA-Z0-9_-]+$');
  static final _episodePattern = RegExp(
    r'^.+?[ ._-]+S([0-9]{1,2})[ ._-]*E([0-9]{1,3})(?:\b|_)',
    caseSensitive: false,
  );
  final _SubSourceClient _client;
  final String cacheDir;

  @override
  String get id => 'subsource';

  @override
  String get name => 'SubSource';

  Future<Iterable<Map>> _get(String path, Map<String, String> params) async {
    final http.Response response;
    try {
      response = await _client
          .get(Uri.https(_host, '/api/v1/$path', params))
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      throw const SubtitleProviderException('network');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const SubtitleProviderException('http_error');
    }
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const SubtitleProviderException('invalid_json');
    }
    if (body is! Map) throw const SubtitleProviderException('invalid_response');
    if ('${body['success']}' != 'true') {
      throw const SubtitleProviderException('unavailable');
    }
    final data = body['data'];
    if (data is! List) {
      throw const SubtitleProviderException('invalid_response');
    }
    return data.whereType<Map>();
  }

  @override
  Future<List<SubtitleCandidate>> search(
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    if (!settings.hasSubSource) return const [];
    final title = query.title.trim();
    if (_client.apiKey.isEmpty || title.isEmpty) return const [];
    final episode = query.episode;
    final season = episode == null ? null : query.season ?? 1;
    final movies = await _get('movies/search', {
      'searchType': 'text',
      'q': title,
      if (season != null) 'season': '$season',
    });
    final type = episode == null ? 'movie' : 'tvseries';
    final movieId = movies
        .where((row) => row['type'] == type)
        .map((row) => _id(row['movieId']))
        .where((value) => value.isNotEmpty)
        .firstOrNull;
    if (movieId == null) return const [];

    final results = await _get('subtitles', {
      'movieId': movieId,
      'limit': '30',
    });
    final candidates = <SubtitleCandidate>[];
    for (final row in results) {
      final subtitleId = _id(row['subtitleId']);
      if (subtitleId.isEmpty) continue;
      final info = row['releaseInfo'];
      final releases = info is List
          ? info.whereType<String>()
          : const <String>[];
      if (episode != null &&
          !releases.any((release) {
            final match = _episodePattern.firstMatch(release);
            return match != null &&
                int.parse(match[1]!) == season &&
                int.parse(match[2]!) == episode;
          })) {
        continue;
      }
      final name = releases.isEmpty ? '$title $subtitleId' : releases.join(' ');
      candidates.add(
        SubtitleCandidate(
          providerId: id,
          assetId: subtitleId,
          title: name.toLowerCase().endsWith('.zip') ? name : '$name.zip',
          language: row['language'] is String ? row['language'] : '',
          format: 'srt',
          url: _downloadUrl(subtitleId),
          season: season,
          episode: episode,
          requiresResolve: true,
        ),
      );
    }
    return candidates;
  }

  static String _id(Object? value) {
    if (value is! int && value is! String) return '';
    final id = '$value'.trim();
    return _idPattern.hasMatch(id) ? id : '';
  }

  static String _downloadUrl(String id) =>
      'https://$_host/api/v1/subtitles/$id/download';

  @override
  Future<SubtitleResolvedAsset> resolve(
    SubtitleCandidate candidate,
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    if (candidate.providerId != id) {
      throw const SubtitleProviderException('invalid_candidate');
    }
    if (_client.apiKey.isEmpty) {
      throw const SubtitleProviderException('missing_key');
    }
    final subtitleId = _id(candidate.assetId);
    if (subtitleId.isEmpty || candidate.url != _downloadUrl(subtitleId)) {
      throw const SubtitleProviderException('invalid_download_url');
    }
    try {
      return await SubtitleAssetStore(
        cacheDir: cacheDir,
        client: _client,
      ).download(url: candidate.url, nameHint: candidate.title);
    } catch (_) {
      throw const SubtitleProviderException('download_failed');
    }
  }
}

class _SubSourceClient extends http.BaseClient {
  _SubSourceClient(this._inner, this.apiKey);

  final http.Client _inner;
  final String apiKey;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    request.headers['X-API-Key'] = apiKey;
    return _inner.send(request);
  }
}
