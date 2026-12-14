import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/subtitle_provider.dart';
import '../../core/subtitle_settings.dart';
import '../subtitle_asset_store.dart';
import 'provider.dart';

class SubtisSubtitleProvider extends SubtitleProvider {
  SubtisSubtitleProvider({http.Client? client, this.cacheDir = ''})
    : _client = _NoRedirectClient(client ?? http.Client());

  static final _base = Uri.parse('https://api.subt.is/v1/');
  final http.Client _client;
  final String cacheDir;

  @override
  String get name => subtitleProviderLabel(id);

  @override
  String get id => 'subtis';

  @override
  Future<List<SubtitleCandidate>> search(
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    final title = query.title.trim();
    if (!settings.hasSubtis || title.isEmpty || title == '.' || title == '..') {
      return const [];
    }
    final titles = await _results(['v1', 'titles', 'search', title]);
    for (final row in titles) {
      if (row is! Map || row['type'] != 'movie') continue;
      final slug = row['slug'];
      if (slug is! String ||
          slug.trim().isEmpty ||
          slug.trim() == '.' ||
          slug.trim() == '..') {
        continue;
      }
      final results = await _results(['v1', 'subtitles', 'movie', slug.trim()]);
      final items = <SubtitleCandidate>[];
      for (final result in results) {
        if (result is! Map) continue;
        final subtitle = result['subtitle'];
        if (subtitle is! Map) continue;
        final uri = _downloadUri(subtitle['subtitle_link']);
        if (uri == null) continue;
        final file = subtitle['subtitle_file_name'];
        final name = file is String ? file.trim() : '';
        var format = inferSubtitleFormatFromUrl(name);
        if (format.isEmpty) format = inferSubtitleFormatFromUrl(uri.path);
        if (format.isEmpty &&
            !name.toLowerCase().endsWith('.zip') &&
            !uri.path.toLowerCase().endsWith('.zip')) {
          continue;
        }
        items.add(
          SubtitleCandidate(
            providerId: id,
            assetId: uri.path,
            title: name.isEmpty ? uri.pathSegments.last : name,
            language: '',
            format: format,
            url: uri.toString(),
            requiresResolve: true,
          ),
        );
      }
      return items;
    }
    return const [];
  }

  Future<List<dynamic>> _results(List<String> path) async {
    final uri = _base.replace(pathSegments: path);
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(const Duration(seconds: 8));
    } catch (_) {
      throw const SubtitleProviderException('network');
    }
    if (response.statusCode == 404) return const [];
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const SubtitleProviderException('http_error');
    }
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const SubtitleProviderException('invalid_response');
    }
    if (body is! Map) throw const SubtitleProviderException('invalid_response');
    final results = body['results'];
    return results is List ? results : const [];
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
        fallbackFormat:
            SubtitleAssetStore.subtitleExtensions.contains(candidate.format)
            ? candidate.format
            : '',
      );
    } catch (_) {
      throw const SubtitleProviderException('download_failed');
    }
  }

  static Uri? _downloadUri(Object? value) {
    if (value is! String || value.trim().isEmpty) return null;
    final link = Uri.tryParse(value.trim());
    if (link == null) return null;
    final uri = _base.resolveUri(link);
    if (uri.scheme != 'https' ||
        uri.host != 'api.subt.is' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !uri.path.startsWith('/v1/subtitle/link/')) {
      return null;
    }
    try {
      return uri.pathSegments.last.isEmpty ? null : uri;
    } on FormatException {
      return null;
    }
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
