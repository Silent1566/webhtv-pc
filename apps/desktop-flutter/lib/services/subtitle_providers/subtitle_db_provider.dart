import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/subtitle_provider.dart';
import '../../core/subtitle_settings.dart';
import '../subtitle_asset_store.dart';
import 'provider.dart';

const String _host = 'api.thesubtitledb.org';
const Set<String> _formats = {'ass', 'ssa', 'srt', 'vtt', 'sub'};
const Duration _timeout = Duration(seconds: 8);

class _NoRedirectClient extends http.BaseClient {
  _NoRedirectClient(this._delegate);

  final http.Client _delegate;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return _delegate.send(request);
  }
}

class SubtitleDbProvider extends SubtitleProvider {
  SubtitleDbProvider({http.Client? client, this.cacheDir = ''})
    : _client = _NoRedirectClient(client ?? http.Client());

  final http.Client _client;
  final String cacheDir;

  @override
  String get id => 'subtitledb';

  @override
  String get name => 'SubtitleDB';

  @override
  Future<List<SubtitleCandidate>> search(
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    final title = query.title;
    if (!settings.hasSubtitleDb || title.trim().isEmpty) return const [];

    final segments = <String>['v1', 'by-title'];
    if (query.season != null &&
        query.season! > 0 &&
        query.episode != null &&
        query.episode! > 0) {
      segments.addAll([
        'season',
        '${query.season}',
        'episode',
        '${query.episode}',
      ]);
    }
    final uri = Uri(
      scheme: 'https',
      host: _host,
      pathSegments: segments,
      queryParameters: {'q': title, 'limit': '30', 'offset': '0'},
    );
    final response = await _get(uri);
    if (response.statusCode == 404) return const [];
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const SubtitleProviderException('http_error');
    }

    final root = _decodeObject(response.bodyBytes);
    final subtitles = root['subtitles'];
    if (subtitles is! Map || subtitles['items'] is! List) {
      throw const SubtitleProviderException('invalid_response');
    }
    final results = <SubtitleCandidate>[];
    for (final raw in subtitles['items'] as List) {
      if (raw is! Map) continue;
      final download = _providerLink(_text(raw['download_url']), '/get/');
      if (download == null) continue;
      final release = _text(raw['release_name']).trim();
      final suppliedFormat = _text(raw['format']).trim();
      final title = _withFormat(
        release.isEmpty ? query.title : release,
        suppliedFormat,
      );
      final detected = _supportedFormat(suppliedFormat, title, download.path);
      if (detected == null) continue;
      results.add(
        SubtitleCandidate(
          providerId: id,
          assetId: _text(raw['id']).trim().isNotEmpty
              ? _text(raw['id']).trim()
              : download.toString(),
          title: title,
          language: _text(raw['language']),
          format: detected == 'zip' ? 'srt' : detected,
          url: download.toString(),
          season: query.season,
          episode: query.episode,
          requiresResolve: true,
        ),
      );
    }
    return results;
  }

  @override
  Future<SubtitleResolvedAsset?> resolve(
    SubtitleCandidate candidate,
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    if (candidate.providerId != id) return null;
    final download = _providerLink(candidate.url, '/get/');
    if (download == null) {
      throw const SubtitleProviderException('invalid_download_url');
    }
    return SubtitleAssetStore(cacheDir: cacheDir, client: _client).download(
      url: download.toString(),
      nameHint: candidate.title,
      fallbackFormat: candidate.format,
    );
  }

  Future<http.Response> _get(Uri uri) async {
    try {
      return await _client.get(uri).timeout(_timeout);
    } on TimeoutException {
      throw const SubtitleProviderException('network_error');
    } on http.ClientException {
      throw const SubtitleProviderException('network_error');
    } catch (_) {
      throw const SubtitleProviderException('network_error');
    }
  }

  Map _decodeObject(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) return decoded;
    } on FormatException {
      throw const SubtitleProviderException('invalid_response');
    }
    throw const SubtitleProviderException('invalid_response');
  }

  Uri? _providerLink(String value, String prefix) {
    final raw = value.trim();
    if (raw.isEmpty) return null;
    final parsed = Uri.tryParse(raw);
    if (parsed == null) return null;
    final uri = Uri(scheme: 'https', host: _host, path: '/').resolveUri(parsed);
    if (uri.scheme != 'https' ||
        uri.host != _host ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !uri.path.startsWith(prefix) ||
        uri.pathSegments.length < 2 ||
        uri.pathSegments.first != 'get' ||
        uri.pathSegments.last.trim().isEmpty ||
        uri.pathSegments.any((segment) => segment.trim().isEmpty)) {
      return null;
    }
    return uri;
  }

  String? _supportedFormat(String supplied, String title, String path) {
    final normalizedSupplied = supplied.trim().toLowerCase().replaceFirst(
      RegExp(r'^\.+'),
      '',
    );
    final candidates = <String>[
      normalizedSupplied,
      _extension(title),
      _extension(path),
    ];
    for (final extension in candidates) {
      if (_formats.contains(extension) || extension == 'zip') return extension;
    }
    return null;
  }

  String _extension(String value) {
    final name = value.toLowerCase().split(RegExp(r'[?#]')).first;
    final basename = name.substring(name.lastIndexOf('/') + 1);
    final dot = basename.lastIndexOf('.');
    return dot < 0 ? '' : basename.substring(dot + 1);
  }

  String _withFormat(String name, String format) {
    final normalized = format.trim().replaceFirst(RegExp(r'^\.+'), '');
    if (normalized.isEmpty ||
        name.toLowerCase().endsWith('.${normalized.toLowerCase()}')) {
      return name;
    }
    return '$name.$normalized';
  }

  String _text(Object? value) => value is String ? value : '';
}
