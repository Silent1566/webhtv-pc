import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/subtitle_provider.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_asset_store.dart';
import 'package:webhtv_pc/services/subtitle_providers/provider.dart';
import 'package:webhtv_pc/services/subtitle_providers/gestdown_provider.dart';

SubtitleQuery queryOf(String title, {int? season, int? episode}) =>
    SubtitleQuery(
      title: title,
      season: season,
      episode: episode,
      siteKey: 'site',
      vodId: 'vod-1',
      episodeName: 'episode',
    );
SubtitleSettings enabled() => SubtitleSettings(gestdownEnabled: true);
http.Response jsonResponse(Object? body, {int status = 200}) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status);

void main() {
  test(
    'requires an episode and a title of at least three characters',
    () async {
      var count = 0;
      final provider = GestdownSubtitleProvider(
        client: MockClient((_) async {
          count++;
          return jsonResponse({'shows': []});
        }),
      );
      for (final query in [
        queryOf('Example Show'),
        queryOf('Example Show', season: 0, episode: 1),
        queryOf('Example Show', season: 1, episode: -1),
        queryOf('AB', season: 1, episode: 1),
      ]) {
        expect(await provider.search(query, enabled()), isEmpty);
      }
      expect(count, 0);
    },
  );

  test(
    'looks up a unique show and requests its English episode subtitles',
    () async {
      final requests = <http.Request>[];
      final provider = GestdownSubtitleProvider(
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.pathSegments[1] == 'search') {
            return jsonResponse({
              'shows': [
                {'name': 'Example Show', 'id': 'show-123'},
              ],
            });
          }
          return jsonResponse({
            'matchingSubtitles': [
              {
                'completed': 'true',
                'version': 'WEB-DL',
                'downloadUri': '/subtitles/download/one.srt',
              },
              {
                'completed': true,
                'version': 'unfinished',
                'downloadUri': '/subtitles/download/two.srt',
              },
              {
                'completed': 'false',
                'version': 'failed',
                'downloadUri': '/subtitles/download/three.srt',
              },
              {
                'completed': 'true',
                'version': 'off-host',
                'downloadUri': 'https://evil.test/subtitles/download/four.srt',
              },
              {
                'completed': 'true',
                'version': 'wrong-path',
                'downloadUri': '/elsewhere/five.srt',
              },
            ],
          });
        }),
      );
      final results = await provider.search(
        queryOf('Example Show', season: 2, episode: 7),
        enabled(),
      );
      expect(requests, hasLength(2));
      expect(requests[0].method, 'GET');
      expect(requests[0].url.scheme, 'https');
      expect(requests[0].url.host, 'api.gestdown.info');
      expect(requests[0].url.pathSegments, ['shows', 'search', 'Example Show']);
      expect(requests[1].url.pathSegments, [
        'subtitles',
        'get',
        'show-123',
        '2',
        '7',
        'en',
      ]);
      expect(results, hasLength(2));
      expect(results.first.providerId, 'gestdown');
      expect(results.first.title, 'Example Show S2E7 WEB-DL.srt');
      expect(results.first.language, 'en');
      expect(results.first.format, 'srt');
      expect(
        results.first.url,
        'https://api.gestdown.info/subtitles/download/one.srt',
      );
      expect(results.first.season, 2);
      expect(results.first.episode, 7);
      expect(results.first.requiresResolve, isTrue);
      expect(
        results.map((result) => result.title),
        contains('Example Show S2E7 unfinished.srt'),
      );
    },
  );

  test('strips a trailing year and refuses ambiguous show ids', () async {
    final requests = <http.Request>[];
    final provider = GestdownSubtitleProvider(
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.pathSegments[1] == 'search') {
          return jsonResponse({
            'shows': [
              {'name': 'Example Show (2020)', 'id': 'show-2020'},
            ],
          });
        }
        return jsonResponse({'matchingSubtitles': []});
      }),
    );
    final query = queryOf('Example Show', season: 1, episode: 2);
    expect(await provider.search(query, enabled()), isEmpty);
    expect(requests, hasLength(2));
    expect(requests.last.url.pathSegments[2], 'show-2020');
    requests.clear();
    final ambiguous = GestdownSubtitleProvider(
      client: MockClient((request) async {
        requests.add(request);
        return jsonResponse({
          'shows': [
            {'name': 'Example Show', 'id': 'one'},
            {'name': 'Example Show', 'id': 'two'},
          ],
        });
      }),
    );
    expect(await ambiguous.search(query, enabled()), isEmpty);
    expect(requests, hasLength(1));
  });

  test('404 and empty subtitle lists produce no results', () async {
    final missing = GestdownSubtitleProvider(
      client: MockClient((_) async => jsonResponse({}, status: 404)),
    );
    final empty = GestdownSubtitleProvider(
      client: MockClient(
        (request) async => request.url.pathSegments[1] == 'search'
            ? jsonResponse({
                'shows': [
                  {'name': 'Example Show', 'id': 'show-1'},
                ],
              })
            : jsonResponse({'matchingSubtitles': []}),
      ),
    );
    final query = queryOf('Example Show', season: 1, episode: 1);
    expect(await missing.search(query, enabled()), isEmpty);
    expect(await empty.search(query, enabled()), isEmpty);
  });

  test('resolves a selected download through SubtitleAssetStore', () async {
    final directory = await Directory.systemTemp.createTemp('gestdown-');
    addTearDown(() => directory.delete(recursive: true));
    final provider = GestdownSubtitleProvider(
      cacheDir: directory.path,
      client: MockClient((request) async {
        if (request.url.pathSegments[1] == 'search') {
          return jsonResponse({
            'shows': [
              {'name': 'Example Show', 'id': 'show-1'},
            ],
          });
        }
        if (request.url.pathSegments[1] == 'get') {
          return jsonResponse({
            'matchingSubtitles': [
              {
                'completed': 'true',
                'version': 'WEB',
                'downloadUri': '/subtitles/download/one.srt',
              },
            ],
          });
        }
        expect(request.followRedirects, isFalse);
        return http.Response('subtitle body', 200);
      }),
    );
    final query = queryOf('Example Show', season: 1, episode: 1);
    final candidate = (await provider.search(query, enabled())).single;
    final asset = await provider.resolve(candidate, query, enabled());
    expect(asset, isA<SubtitleResolvedAsset>());
    expect(asset!.format, 'srt');
    expect(await File(asset.path).readAsString(), 'subtitle body');
  });

  test(
    'status, JSON, and transport failures use fixed safe reason codes',
    () async {
      final providers = [
        GestdownSubtitleProvider(
          client: MockClient(
            (_) async => http.Response('private response', 500),
          ),
        ),
        GestdownSubtitleProvider(
          client: MockClient(
            (_) async => http.Response('private response', 200),
          ),
        ),
        GestdownSubtitleProvider(
          client: MockClient(
            (request) async =>
                throw http.ClientException('private failure', request.url),
          ),
        ),
      ];
      for (final provider in providers) {
        await expectLater(
          provider.search(
            queryOf('Private Title', season: 1, episode: 1),
            enabled(),
          ),
          throwsA(
            isA<SubtitleProviderException>().having(
              (error) => error.reason,
              'reason',
              anyOf('http_error', 'invalid_response', 'network_error'),
            ),
          ),
        );
      }
    },
  );

  test('disabled source does not send requests', () async {
    var count = 0;
    final provider = GestdownSubtitleProvider(
      client: MockClient((_) async {
        count++;
        return jsonResponse({'shows': []});
      }),
    );
    expect(
      await provider.search(
        queryOf('Example Show', season: 1, episode: 1),
        SubtitleSettings(gestdownEnabled: false),
      ),
      isEmpty,
    );
    expect(count, 0);
  });

  test('resolve rejects unsafe selected download URLs', () async {
    var count = 0;
    final provider = GestdownSubtitleProvider(
      client: MockClient((_) async {
        count++;
        return http.Response('subtitle', 200);
      }),
    );
    final query = queryOf('Example Show', season: 1, episode: 1);
    for (final url in [
      'https://evil.test/subtitles/download/subtitle.srt',
      'https://api.gestdown.info/other/subtitle.srt',
    ]) {
      final candidate = SubtitleCandidate(
        providerId: 'gestdown',
        assetId: 'unsafe',
        title: 'subtitle.srt',
        language: 'en',
        format: 'srt',
        url: url,
      );
      await expectLater(
        provider.resolve(candidate, query, enabled()),
        throwsA(
          isA<SubtitleProviderException>().having(
            (error) => error.reason,
            'reason',
            'invalid_download_url',
          ),
        ),
      );
    }
    expect(count, 0);
  });

  test('does not follow off-host redirects from selected downloads', () async {
    final directory = await Directory.systemTemp.createTemp(
      'gestdown-redirect-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final requests = <http.Request>[];
    final provider = GestdownSubtitleProvider(
      cacheDir: directory.path,
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.pathSegments[1] == 'search') {
          return jsonResponse({
            'shows': [
              {'name': 'Example Show', 'id': 'show-1'},
            ],
          });
        }
        if (request.url.pathSegments[1] == 'get') {
          return jsonResponse({
            'matchingSubtitles': [
              {
                'completed': 'true',
                'version': 'WEB',
                'downloadUri': '/subtitles/download/one.srt',
              },
            ],
          });
        }
        return http.Response(
          '',
          302,
          headers: {'location': 'https://evil.test/payload.srt'},
        );
      }),
    );
    final query = queryOf('Example Show', season: 1, episode: 1);
    final candidate = (await provider.search(query, enabled())).single;

    await expectLater(
      provider.resolve(candidate, query, enabled()),
      throwsA(
        isA<SubtitleResolveException>().having(
          (error) => error.code,
          'code',
          'http_302',
        ),
      ),
    );
    expect(requests, hasLength(3));
    expect(requests.last.url.host, 'api.gestdown.info');
    expect(requests.last.followRedirects, isFalse);
  });
}
