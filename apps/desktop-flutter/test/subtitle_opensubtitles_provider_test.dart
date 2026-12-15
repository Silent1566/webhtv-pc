import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/subtitle_provider.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_providers/opensubtitles_provider.dart';
import 'package:webhtv_pc/services/subtitle_providers/provider.dart';

const _key = 'opensubtitles-fixture';
final _settings = SubtitleSettings(
  openSubtitlesEnabled: true,
  openSubtitlesToken: _key,
);

SubtitleQuery _query({int? season, int? episode}) => SubtitleQuery(
  title: 'My Show',
  season: season,
  episode: episode,
  siteKey: 'site',
  vodId: '1',
  episodeName: '',
);

const _candidate = SubtitleCandidate(
  providerId: 'opensubtitles',
  assetId: '42',
  title: 'My Show',
  language: 'en',
  format: 'srt',
  url: '',
  requiresResolve: true,
);

http.Response _json(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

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

  OpenSubtitlesProvider provider(
    http.Response Function(http.Request) respond, {
    String apiKey = _key,
    String cacheDir = '',
  }) => OpenSubtitlesProvider(
    apiKey: apiKey,
    cacheDir: cacheDir,
    client: MockClient((request) async {
      requests.add(request);
      return respond(request);
    }),
  );

  test('movie query is lowercase and maps each positive file ID', () async {
    final source = provider(
      (_) => _json({
        'data': [
          {
            'attributes': {
              'language': 'en',
              'release': 'My Show HD',
              'files': [
                {'file_id': 42, 'file_name': 'My Show.srt'},
                {'file_id': '43'},
                {'file_id': 0},
                {'file_id': -1},
                {'file_id': 'bad'},
                null,
              ],
            },
          },
          {
            'attributes': {
              'files': [
                {'file_id': 44},
              ],
            },
          },
          {},
        ],
      }),
    );
    final candidates = await source.search(_query(), _settings);
    final request = requests.single;
    expect(request.method, 'GET');
    expect(
      request.url.toString(),
      'https://api.opensubtitles.com/api/v1/subtitles?query=my+show',
    );
    expect(request.headers['Api-Key'], _key);
    expect(request.headers['User-Agent'], contains('WebHTV'));
    expect(request.headers['Accept'], 'application/json');
    expect(request.followRedirects, isFalse);
    expect(candidates.map((c) => c.assetId), ['42', '43', '44']);
    expect(candidates.map((c) => c.title), [
      'My Show.srt',
      'My Show HD',
      'My Show',
    ]);
    final first = candidates.first;
    expect(first.providerId, 'opensubtitles');
    expect(first.language, 'en');
    expect(first.format, 'srt');
    expect(first.requiresResolve, isTrue);
    expect(first.url, isEmpty);
    expect(first.headers, isEmpty);
    expect(encodeSubtitleCandidate(first), isNot(contains(_key)));
  });

  test(
    'episode query includes season and type, defaulting season to one',
    () async {
      final source = provider((_) => _json({'data': []}));
      for (final season in [2, null]) {
        expect(
          await source.search(_query(season: season, episode: 7), _settings),
          isEmpty,
        );
        expect(requests.last.url.queryParameters, {
          'query': 'my show',
          'episode_number': '7',
          'season_number': (season ?? 1).toString(),
          'type': 'episode',
        });
      }
    },
  );

  test(
    'resolve posts a numeric file ID and never forwards the key to the CDN',
    () async {
      final dir = await Directory.systemTemp.createTemp('opensubtitles-');
      addTearDown(() => dir.delete(recursive: true));
      const link = 'https://download.example.test/file?signature=fixture';
      final source = provider((request) {
        if (request.method == 'POST') {
          return _json({'link': link, 'file_name': 'My Show HD.srt'});
        }
        return http.Response('subtitle text', 200);
      }, cacheDir: dir.path);
      final asset = await source.resolve(_candidate, _query(), _settings);
      expect(requests, hasLength(2));
      final post = requests.first;
      expect(post.method, 'POST');
      expect(
        post.url.toString(),
        'https://api.opensubtitles.com/api/v1/download',
      );
      expect(post.headers['Api-Key'], _key);
      expect(post.headers['User-Agent'], contains('WebHTV'));
      expect(post.headers['Content-Type'], startsWith('application/json'));
      expect(post.followRedirects, isFalse);
      expect(jsonDecode(post.body), {'file_id': 42, 'sub_format': 'srt'});
      expect(requests.last.method, 'GET');
      expect(requests.last.url.toString(), link);
      expect(requests.last.headers.containsKey('Api-Key'), isFalse);
      expect(asset.format, 'srt');
      expect(asset.fileName, startsWith('My Show HD'));
      expect(await File(asset.path).readAsString(), 'subtitle text');
    },
  );

  test(
    'resolve rejects insecure or hostless links before downloading',
    () async {
      for (final link in [
        'http://example.test/sub.srt',
        'https:/file',
        '',
        '/relative',
      ]) {
        final source = provider((_) => _json({'link': link}));
        await expectLater(
          source.resolve(_candidate, _query(), _settings),
          _failsWith('invalid_download_url'),
        );
      }
      expect(requests, hasLength(4));
      expect(requests.every((r) => r.method == 'POST'), isTrue);
    },
  );

  test(
    'does not follow redirects or expose signed URLs on download failure',
    () async {
      const signedUrl = 'https://cdn.example.test/file?token=$_key';
      final source = provider((request) {
        if (request.method == 'POST') return _json({'link': signedUrl});
        return http.Response(
          '',
          302,
          headers: {'location': 'https://other.example.test/file'},
        );
      }, cacheDir: Directory.systemTemp.path);
      await expectLater(
        source.resolve(_candidate, _query(), _settings),
        _failsWith('download_failed'),
      );
      expect(requests, hasLength(2));
      expect(requests.last.url.toString(), signedUrl);
      expect(requests.last.followRedirects, isFalse);
      expect(requests.last.headers.containsKey('Api-Key'), isFalse);
    },
  );

  test(
    'resolve rejects candidates from other providers without requests',
    () async {
      const foreign = SubtitleCandidate(
        providerId: 'subsource',
        assetId: '42',
        title: 'My Show',
        language: 'en',
        format: 'srt',
        url: '',
        requiresResolve: true,
      );
      final source = provider((_) => http.Response('', 500));
      await expectLater(
        source.resolve(foreign, _query(), _settings),
        _failsWith('invalid_candidate'),
      );
      expect(requests, isEmpty);
    },
  );

  test('blank key makes no request', () async {
    final source = provider((_) => http.Response('', 500), apiKey: '  ');
    expect(await source.search(_query(), _settings), isEmpty);
    await expectLater(
      source.resolve(_candidate, _query(), _settings),
      _failsWith('missing_key'),
    );
    expect(requests, isEmpty);
  });

  test(
    'disabled settings make no search request even with non-empty apiKey',
    () async {
      final source = provider((_) => http.Response('', 500));
      expect(await source.search(_query(), SubtitleSettings()), isEmpty);
      expect(
        await source.search(
          _query(),
          SubtitleSettings(
            openSubtitlesEnabled: false,
            openSubtitlesToken: _key,
          ),
        ),
        isEmpty,
      );
      expect(requests, isEmpty);
    },
  );

  test('search and resolve report fixed codes for failed requests and invalid JSON', () async {
    const leaked =
        'https://api.example.test/?token=$_key&api_key=$_key Api-Key: $_key X-API-Key: $_key';
    final failures = <String, http.Response Function(http.Request)>{
      'network': (_) => throw http.ClientException(leaked),
      'http_error': (_) => http.Response(leaked, 503),
      'invalid_json': (_) => http.Response(leaked, 200),
    };
    for (final failure in failures.entries) {
      final source = provider(failure.value);
      await expectLater(
        source.search(_query(), _settings),
        _failsWith(failure.key),
      );
      await expectLater(
        source.resolve(_candidate, _query(), _settings),
        _failsWith(failure.key),
      );
    }
  });
}
