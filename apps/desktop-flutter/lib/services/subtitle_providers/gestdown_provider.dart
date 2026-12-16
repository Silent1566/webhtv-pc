import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/subtitle_provider.dart';
import '../../core/subtitle_settings.dart';
import '../subtitle_asset_store.dart';
import 'provider.dart';

const String _host = 'api.gestdown.info';
const Duration _timeout = Duration(seconds: 8);
final RegExp _trailingYear = RegExp(r' \([0-9]{4}\)$');

class _NoRedirectClient extends http.BaseClient {
  _NoRedirectClient(this._delegate);

  final http.Client _delegate;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return _delegate.send(request);
  }
}

class GestdownSubtitleProvider extends SubtitleProvider {
  GestdownSubtitleProvider({http.Client? client, this.cacheDir = ''})
    : _client = _NoRedirectClient(client ?? http.Client());

  final http.Client _client;
  final String cacheDir;

  @override
  String get id => 'gestdown';

  @override
  String get name => 'Gestdown';

  @override
  Future<List<SubtitleCandidate>> search(
    SubtitleQuery query,
    SubtitleSettings settings,
  ) async {
    final title = query.title.trim();
    final season = query.season;
    final episode = query.episode;
    if (!settings.hasGestdown ||
        title.length < 3 ||
        season == null ||
        episode == null ||
        season < 1 ||
        season > 99 ||
        episode < 1 ||
        episode > 999) {
      return const [];
    }

    final lookup = Uri(
      scheme: 'https',
      host: _host,
      pathSegments: ['shows', 'search', title],
    );
    final lookupResponse = await _get(lookup);
    if (lookupResponse.statusCode == 404) return const [];
    _checkStatus(lookupResponse);
    final lookupRoot = _decodeObject(lookupResponse.bodyBytes);
    final shows = lookupRoot['shows'];
    final showId = _uniqueShowId(shows is List ? shows : const [], title);
    if (showId.isEmpty) return const [];

    final subtitlesUri = Uri(
      scheme: 'https',
      host: _host,
      pathSegments: ['subtitles', 'get', showId, '$season', '$episode', 'en'],
    );
    final subtitlesResponse = await _get(subtitlesUri);
    if (subtitlesResponse.statusCode == 404) return const [];
    _checkStatus(subtitlesResponse);
    final subtitlesRoot = _decodeObject(subtitlesResponse.bodyBytes);
    final rows = subtitlesRoot['matchingSubtitles'];
    if (rows is! List) return const [];

    final results = <SubtitleCandidate>[];
    for (final raw in rows) {
      if (raw is! Map ||
          (raw['completed'] != 'true' && raw['completed'] != true)) {
        continue;
      }
      final download = _providerLink(_text(raw['downloadUri']));
      if (download == null) continue;
      final version = _text(raw['version']).trim();
      final name =
          '$title S${season}E$episode${version.isEmpty ? '' : ' $version'}';
      results.add(
        SubtitleCandidate(
          providerId: id,
          assetId: download.toString(),
          title: _withSrt(name),
          language: 'en',
          format: 'srt',
          url: download.toString(),
          season: season,
          episode: episode,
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
    final download = _providerLink(candidate.url);
    if (download == null) {
      throw const SubtitleProviderException('invalid_download_url');
    }
    return SubtitleAssetStore(cacheDir: cacheDir, client: _client).download(
      url: download.toString(),
      nameHint: candidate.title,
      fallbackFormat: 'srt',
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

  void _checkStatus(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const SubtitleProviderException('http_error');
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

  String _uniqueShowId(Object? rawShows, String title) {
    if (rawShows is! List) return '';
    final exact = _findShow(rawShows, title, stripYear: false);
    return exact.isNotEmpty
        ? exact
        : _findShow(rawShows, title, stripYear: true);
  }

  String _findShow(List shows, String title, {required bool stripYear}) {
    var match = '';
    for (final raw in shows) {
      if (raw is! Map) continue;
      var name = _text(raw['name']).trim();
      if (stripYear) name = name.replaceFirst(_trailingYear, '');
      if (name.toLowerCase() != title.toLowerCase()) continue;
      final id = _text(raw['id']).trim();
      if (id.isEmpty) continue;
      if (match.isNotEmpty && match != id) return '';
      match = id;
    }
    return match;
  }

  Uri? _providerLink(String value) {
    final raw = value.trim();
    if (raw.isEmpty) return null;
    final parsed = Uri.tryParse(raw);
    if (parsed == null) return null;
    final uri = Uri(scheme: 'https', host: _host, path: '/').resolveUri(parsed);
    if (uri.scheme != 'https' ||
        uri.host != _host ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !uri.path.startsWith('/subtitles/download/') ||
        uri.pathSegments.length < 3 ||
        uri.pathSegments[0] != 'subtitles' ||
        uri.pathSegments[1] != 'download') {
      return null;
    }
    return uri;
  }

  String _withSrt(String name) =>
      name.toLowerCase().endsWith('.srt') ? name : '$name.srt';

  String _text(Object? value) => value is String ? value : '';
}
