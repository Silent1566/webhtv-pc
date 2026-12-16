import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/subtitle_provider.dart';
import '../../core/subtitle_settings.dart';
import '../subtitle_asset_store.dart';
import 'provider.dart';

class SubdlSubtitleProvider extends SubtitleProvider {
  SubdlSubtitleProvider({
    required String apiKey,
    http.Client? client,
    this.cacheDir = '',
  }) : _apiKey = apiKey.trim(),
       _client = _NoRedirectClient(client ?? http.Client());

  static final _base = Uri.parse('https://dl.subdl.com/');
  final String _apiKey;
  final http.Client _client;
  final String cacheDir;

  @override
  String get name => subtitleProviderLabel(id);

  @override
  String get id => 'subdl';

  @override
  Future<List<SubtitleCandidate>> search(
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    final title = query.title.trim();
    if (!settings.hasSubdl || _apiKey.isEmpty || title.isEmpty) return const [];
    final episode = query.episode;
    final uri = Uri.https('api.subdl.com', '/api/v1/subtitles', {
      'api_key': _apiKey,
      'subs_per_page': '30',
      'client': 'custom_integration',
      'film_name': title,
      if (episode != null && episode > 0) ...{
        'type': 'tv',
        'season_number': (query.season ?? 1).toString(),
        'episode_number': episode.toString(),
      },
    });
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(const Duration(seconds: 8));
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
      throw const SubtitleProviderException('invalid_response');
    }
    if (body is! Map || (body['status'] != true && body['status'] != 'true')) {
      throw const SubtitleProviderException('invalid_response');
    }
    final rows = body['subtitles'];
    if (rows is! List) return const [];
    final items = <SubtitleCandidate>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final uri = _downloadUri(row['url']);
      if (uri == null) continue;
      final name = _text(row['name']);
      final release = _text(row['release_name']);
      final title = release.isNotEmpty
          ? release
          : (name.isNotEmpty ? name : uri.pathSegments.last);
      final format = inferSubtitleFormatFromUrl(title);
      items.add(
        SubtitleCandidate(
          providerId: id,
          assetId: uri.path,
          title: title,
          language: _text(row['language']),
          format: format.isEmpty ? inferSubtitleFormatFromUrl(name) : format,
          url: uri.toString(),
          requiresResolve: true,
        ),
      );
    }
    return items;
  }

  @override
  Future<SubtitleResolvedAsset> resolve(
    SubtitleCandidate candidate,
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    final uri = _downloadUri(candidate.url);
    if (uri == null || candidate.providerId != id) {
      throw const SubtitleProviderException('invalid_url');
    }
    try {
      return await SubtitleAssetStore(
        client: _client,
        cacheDir: cacheDir,
      ).download(
        url: uri.toString(),
        nameHint: candidate.title,
        fallbackFormat: '',
      );
    } catch (_) {
      throw const SubtitleProviderException('download_failed');
    }
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  Uri? _downloadUri(Object? value) {
    if (value is! String || value.trim().isEmpty) return null;
    final link = Uri.tryParse(value.trim());
    if (link == null) return null;
    final uri = _base.resolveUri(link);
    if (uri.scheme != 'https' ||
        uri.host != 'dl.subdl.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !uri.path.toLowerCase().endsWith('.zip')) {
      return null;
    }
    try {
      final query = uri.queryParametersAll;
      if (uri.pathSegments.last.isEmpty ||
          query.containsKey('api_key') ||
          query.values.any((values) => values.contains(_apiKey))) {
        return null;
      }
    } on FormatException {
      return null;
    }
    return uri;
  }
}

class _NoRedirectClient extends http.BaseClient {
  _NoRedirectClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return _inner.send(request);
  }
}
