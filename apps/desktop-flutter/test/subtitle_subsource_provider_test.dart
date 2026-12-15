import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/subtitle_provider.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_providers/provider.dart';
import 'package:webhtv_pc/services/subtitle_providers/subsource_provider.dart';

const _key = 'subsource-fixture';
final _settings = SubtitleSettings(
  subSourceEnabled: true,
  subSourceToken: _key,
);
const _movie = SubtitleQuery(
  title: 'My Movie',
  siteKey: 'site',
  vodId: '1',
  episodeName: '',
);
const _episode = SubtitleQuery(
  title: 'My Show',
  season: 2,
  episode: 5,
  siteKey: 'site',
  vodId: '2',
  episodeName: 'E05',
);

http.Response _page(List<Object?> rows) => http.Response.bytes(
  utf8.encode(jsonEncode({'success': true, 'data': rows})),
  200,
);

SubtitleCandidate _candidate(String url) => SubtitleCandidate(
  providerId: 'subsource',
  assetId: '7',
  title: 'My Movie',
  language: 'en',
  format: 'srt',
  url: url,
  requiresResolve: true,
);

Matcher _failsWith(String reason) => throwsA(
  isA<SubtitleProviderException>().having(
    (e) => e.toString(),
    'reason',
    reason,
  ),
);

void main() {
  final requests = <http.Request>[];
  setUp(requests.clear);

  SubSourceSubtitleProvider provider(
    http.Response Function(http.Request) respond, {
    String apiKey = _key,
    String cacheDir = '',
  }) => SubSourceSubtitleProvider(
    apiKey: apiKey,
    cacheDir: cacheDir,
    client: MockClient((request) async {
      requests.add(request);
      return respond(request);
    }),
  );

  test('TV lookup selects the series and checks season and episode on every release', () async {
    final source = provider((request) {
      if (request.url.path.endsWith('/movies/search')) {
        return _page([
          {'movieId': 11, 'type': 'movie'},
          {'movieId': 12, 'type': 'tvseries'},
        ]);
      }
      return _page([
        {
          'subtitleId': 21,
          'releaseInfo': ['Other', 'Show.S02E005_HD'],
          'language': 'English',
        },
        {
          'subtitleId': '22',
          'releaseInfo': ['Show s2-e5 720p'],
        },
        {
          'subtitleId': 23,
          'releaseInfo': ['Show.S01E05'],
        },
        {
          'subtitleId': 24,
          'releaseInfo': ['Show.S02E050'],
        },
        {
          'subtitleId': 25,
          'releaseInfo': ['Show.S02E05extra'],
        },
        {'subtitleId': 26},
        {
          'releaseInfo': ['Show.S02E05'],
        },
      ]);
    });
    final candidates = await source.search(_episode, _settings);
    expect(requests, hasLength(2));
    expect(requests.first.url.path, '/api/v1/movies/search');
    expect(requests.first.url.queryParameters, {
      'searchType': 'text',
      'q': 'My Show',
      'season': '2',
    });
    expect(requests.last.url.path, '/api/v1/subtitles');
    expect(requests.last.url.queryParameters, {'movieId': '12', 'limit': '30'});
    for (final request in requests) {
      expect(request.method, 'GET');
      expect(request.url.origin, 'https://api.subsource.net');
      expect(request.headers['X-API-Key'], _key);
      expect(request.followRedirects, isFalse);
    }
    expect(candidates.map((c) => c.assetId), ['21', '22']);
    final first = candidates.first;
    expect(first.providerId, 'subsource');
    expect(first.language, 'English');
    expect(first.title, contains('Other Show.S02E005_HD'));
    expect(first.season, 2);
    expect(first.episode, 5);
    expect(first.requiresResolve, isTrue);
    expect(first.url, 'https://api.subsource.net/api/v1/subtitles/21/download');
    expect(first.headers, isEmpty);
    expect(encodeSubtitleCandidate(first), isNot(contains(_key)));
  });

  test('movie lookup skips series and resolves an authenticated ZIP through the store', () async {
    final dir = await Directory.systemTemp.createTemp('subsource-');
    addTearDown(() => dir.delete(recursive: true));
    final source = provider((request) {
      if (request.url.path.endsWith('/movies/search')) {
        return _page([
          {'movieId': 31, 'type': 'tvseries'},
          {'movieId': 32, 'type': 'movie'},
        ]);
      }
      if (request.url.path.endsWith('/subtitles')) {
        return _page([
          {'subtitleId': 45, 'language': '简体'},
        ]);
      }
      final archive = Archive()
        ..addFile(ArchiveFile.string('folder/movie.ass', 'subtitle text'));
      return http.Response.bytes(ZipEncoder().encode(archive), 200);
    }, cacheDir: dir.path);
    final result = (await source.search(_movie, _settings)).single;
    expect(requests.first.url.queryParameters, {
      'searchType': 'text',
      'q': 'My Movie',
    });
    expect(requests.last.url.queryParameters['movieId'], '32');
    expect(result.title, contains('My Movie 45'));
    expect(result.language, '简体');
    final asset = await source.resolve(result, _movie, _settings);
    expect(requests, hasLength(3));
    expect(
      requests.last.url.toString(),
      'https://api.subsource.net/api/v1/subtitles/45/download',
    );
    expect(requests.last.headers['X-API-Key'], _key);
    expect(requests.last.followRedirects, isFalse);
    expect(asset.format, 'ass');
    expect(asset.path, endsWith('.ass'));
    expect(await File(asset.path).readAsString(), 'subtitle text');
  });

  test(
    'no matching type stops after lookup, blank key never starts it',
    () async {
      final source = provider(
        (_) => _page([
          {'type': 'movie', 'movieId': 9},
        ]),
      );
      expect(await source.search(_episode, _settings), isEmpty);
      final disabled = provider((_) => _page([]), apiKey: '   ');
      expect(await disabled.search(_movie, _settings), isEmpty);
      await expectLater(
        disabled.resolve(_candidate(''), _movie, _settings),
        _failsWith('missing_key'),
      );
      expect(requests, hasLength(1));
    },
  );

  test(
    'disabled settings make no search request even with non-empty apiKey',
    () async {
      final source = provider((_) => http.Response('', 500));
      expect(await source.search(_movie, SubtitleSettings()), isEmpty);
      expect(
        await source.search(
          _movie,
          SubtitleSettings(subSourceEnabled: false, subSourceToken: _key),
        ),
        isEmpty,
      );
      expect(requests, isEmpty);
    },
  );

  test('does not follow an authenticated ZIP download redirect', () async {
    final source = provider((request) {
      return http.Response(
        '',
        302,
        headers: {'location': 'https://other.example.test/file'},
      );
    }, cacheDir: Directory.systemTemp.path);
    final candidate = _candidate(
      'https://api.subsource.net/api/v1/subtitles/7/download',
    );
    await expectLater(
      source.resolve(candidate, _movie, _settings),
      _failsWith('download_failed'),
    );
    expect(requests.single.headers['X-API-Key'], _key);
    expect(requests.single.followRedirects, isFalse);
  });

  test(
    'resolve rejects candidates from other providers without requests',
    () async {
      const foreign = SubtitleCandidate(
        providerId: 'opensubtitles',
        assetId: '7',
        title: 'My Movie',
        language: 'en',
        format: 'srt',
        url: 'https://api.subsource.net/api/v1/subtitles/7/download',
        requiresResolve: true,
      );
      final source = provider((_) => http.Response('', 500));
      await expectLater(
        source.resolve(foreign, _movie, _settings),
        _failsWith('invalid_candidate'),
      );
      expect(requests, isEmpty);
    },
  );

  test(
    'rejects off-origin or malformed download paths before sending a key',
    () async {
      final source = provider((_) => http.Response('', 500));
      const path = '/api/v1/subtitles/7/download';
      for (final url in [
        'http://api.subsource.net$path',
        'https://api.subsource.net.invalid$path',
        'https://api.subsource.net:8443$path',
        'https://user@api.subsource.net$path',
        'https://api.subsource.net/other$path',
        'https://api.subsource.net/api/v1/subtitles/7/extra/download',
        'https://api.subsource.net/api/v1/subtitles/7',
      ]) {
        await expectLater(
          source.resolve(_candidate(url), _movie, _settings),
          _failsWith('invalid_download_url'),
        );
      }
      expect(requests, isEmpty);
    },
  );

  test('reports only fixed codes on transport, status, JSON and service failures', () async {
    const leaked =
        'https://api.example.test/?token=$_key&api_key=$_key Api-Key: $_key X-API-Key: $_key';
    final failures = <String, http.Response Function(http.Request)>{
      'network': (_) => throw http.ClientException(leaked),
      'http_error': (_) => http.Response(leaked, 401),
      'invalid_json': (_) => http.Response(leaked, 200),
      'unavailable': (_) =>
          http.Response(jsonEncode({'success': false, 'message': leaked}), 200),
    };
    for (final failure in failures.entries) {
      final source = provider(failure.value);
      await expectLater(
        source.search(_movie, _settings),
        _failsWith(failure.key),
      );
    }
  });
}
