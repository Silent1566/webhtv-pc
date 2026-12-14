import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/subtitle_provider.dart';
import '../../core/subtitle_settings.dart';
import '../subtitle_asset_store.dart';
import 'provider.dart';

class OpenSubtitlesProvider extends SubtitleProvider {
  OpenSubtitlesProvider({
    required String apiKey,
    http.Client? client,
    this.cacheDir = '',
  }) : _apiKey = apiKey.trim(),
       _client = _NoRedirectClient(client ?? http.Client());

  static const _host = 'api.opensubtitles.com';
  final String _apiKey;
  final http.Client _client;
  final String cacheDir;

  @override
  String get id => 'opensubtitles';

  @override
  String get name => 'OpenSubtitles';

  Future<Map<String, dynamic>> _request(Uri url, {int? fileId}) async {
    final headers = {
      'Api-Key': _apiKey,
      'User-Agent': 'WebHTV-PC v0.1.0',
      'Accept': 'application/json',
    };
    final http.Response response;
    try {
      final request = fileId == null
          ? _client.get(url, headers: headers)
          : _client.post(
              url,
              headers: {...headers, 'Content-Type': 'application/json'},
              body: jsonEncode({'file_id': fileId, 'sub_format': 'srt'}),
            );
      response = await request.timeout(const Duration(seconds: 15));
    } catch (_) {
      throw const SubtitleProviderException('network');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const SubtitleProviderException('http_error');
    }
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map<String, dynamic>) return body;
    } on FormatException {
      throw const SubtitleProviderException('invalid_json');
    }
    throw const SubtitleProviderException('invalid_response');
  }

  @override
  Future<List<SubtitleCandidate>> search(
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    if (!settings.hasOpenSubtitles) return const [];
    final title = query.title.trim();
    if (_apiKey.isEmpty || title.isEmpty) return const [];
    final episode = query.episode;
    final season = episode == null ? null : query.season ?? 1;
    final response = await _request(
      Uri.https(_host, '/api/v1/subtitles', {
        if (episode != null) 'episode_number': '$episode',
        'query': title.toLowerCase(),
        if (season != null) 'season_number': '$season',
        if (episode != null) 'type': 'episode',
      }),
    );
    final data = response['data'];
    if (data is! List) {
      throw const SubtitleProviderException('invalid_response');
    }

    final candidates = <SubtitleCandidate>[];
    for (final row in data.whereType<Map>()) {
      final attributes = row['attributes'];
      if (attributes is! Map) continue;
      final files = attributes['files'];
      if (files is! List) continue;
      final release = _text(attributes['release'], title);
      for (final file in files.whereType<Map>()) {
        final fileId = int.tryParse('${file['file_id']}', radix: 10);
        if (fileId == null || fileId <= 0) continue;
        candidates.add(
          SubtitleCandidate(
            providerId: id,
            assetId: '$fileId',
            title: _text(file['file_name'], release),
            language: _text(attributes['language'], ''),
            format: 'srt',
            url: '',
            season: season,
            episode: episode,
            requiresResolve: true,
          ),
        );
      }
    }
    return candidates;
  }

  @override
  Future<SubtitleResolvedAsset> resolve(
    SubtitleCandidate candidate,
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    if (candidate.providerId != id) {
      throw const SubtitleProviderException('invalid_candidate');
    }
    if (_apiKey.isEmpty) throw const SubtitleProviderException('missing_key');
    final fileId = int.tryParse(candidate.assetId, radix: 10);
    if (fileId == null || fileId <= 0) {
      throw const SubtitleProviderException('invalid_file_id');
    }
    final response = await _request(
      Uri.https(_host, '/api/v1/download'),
      fileId: fileId,
    );
    final link = Uri.tryParse(_text(response['link'], ''));
    if (link == null ||
        link.scheme != 'https' ||
        link.host.isEmpty ||
        link.userInfo.isNotEmpty) {
      throw const SubtitleProviderException('invalid_download_url');
    }
    final name = _text(response['file_name'], candidate.title);
    try {
      return await SubtitleAssetStore(
        cacheDir: cacheDir,
        client: _client,
      ).download(
        url: link.toString(),
        nameHint: name.toLowerCase().endsWith('.srt') ? name : '$name.srt',
      );
    } catch (_) {
      throw const SubtitleProviderException('download_failed');
    }
  }
}

String _text(Object? value, String fallback) =>
    value is String && value.trim().isNotEmpty ? value.trim() : fallback;

class _NoRedirectClient extends http.BaseClient {
  _NoRedirectClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return _inner.send(request);
  }
}
