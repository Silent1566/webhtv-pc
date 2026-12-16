import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/subtitle_provider.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_asset_store.dart';
import 'package:webhtv_pc/services/subtitle_providers/provider.dart';
import 'package:webhtv_pc/services/subtitle_providers/subtitle_db_provider.dart';

SubtitleQuery queryOf(String title, {int? season, int? episode}) =>
    SubtitleQuery(
      title: title,
      season: season,
      episode: episode,
      siteKey: 'site',
      vodId: 'vod-1',
      episodeName: 'episode',
    );
SubtitleSettings enabled() => SubtitleSettings(subtitleDbEnabled: true);
http.Response jsonResponse(Object? body, {int status = 200}) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status);

void main() {
  test('requests the title route with Android query parameters', () async {
    late http.Request request;
    final provider = SubtitleDbProvider(
      client: MockClient((value) async {
        request = value;
        return jsonResponse({
          'subtitles': {'items': []},
        });
      }),
    );
    expect(await provider.search(queryOf('Example Show'), enabled()), isEmpty);
    expect(request.method, 'GET');
    expect(request.url.scheme, 'https');
    expect(request.url.host, 'api.thesubtitledb.org');
    expect(request.url.path, '/v1/by-title');
    expect(request.url.queryParameters, {
      'q': 'Example Show',
      'limit': '30',
      'offset': '0',
    });
  });

  test('adds season and episode path segments', () async {
    late http.Request request;
    final provider = SubtitleDbProvider(
      client: MockClient((value) async {
        request = value;
        return jsonResponse({
          'subtitles': {'items': []},
        });
      }),
    );
    await provider.search(
      queryOf('Example Show', season: 2, episode: 7),
      enabled(),
    );
    expect(request.url.pathSegments, [
      'v1',
      'by-title',
      'season',
      '2',
      'episode',
      '7',
    ]);
  });

  test(
    'maps results and rejects insecure, off-host, and wrong-path URLs',
    () async {
      final provider = SubtitleDbProvider(
        client: MockClient(
          (_) async => jsonResponse({
            'subtitles': {
              'items': [
                {
                  'release_name': 'Example.Show.S02E07',
                  'format': 'srt',
                  'language': 'zh',
                  'download_url': '/get/one.srt',
                },
                {
                  'release_name': 'off host',
                  'format': 'srt',
                  'download_url': 'https://evil.test/get/two.srt',
                },
                {
                  'release_name': 'wrong path',
                  'format': 'srt',
                  'download_url': '/elsewhere/three.srt',
                },
                {
                  'release_name': 'insecure',
                  'format': 'srt',
                  'download_url': 'http://api.thesubtitledb.org/get/four.srt',
                },
                {
                  'release_name': 'bare get path.srt',
                  'format': 'srt',
                  'download_url': '/get/',
                },
              ],
            },
          }),
        ),
      );
      final results = await provider.search(
        queryOf('Example Show', season: 2, episode: 7),
        enabled(),
      );
      expect(results, hasLength(1));
      expect(results.single.providerId, 'subtitledb');
      expect(results.single.title, 'Example.Show.S02E07.srt');
      expect(results.single.language, 'zh');
      expect(results.single.format, 'srt');
      expect(results.single.url, 'https://api.thesubtitledb.org/get/one.srt');
      expect(results.single.season, 2);
      expect(results.single.episode, 7);
      expect(results.single.requiresResolve, isTrue);
    },
  );

  test('404 and an empty items array produce no results', () async {
    final empty = SubtitleDbProvider(
      client: MockClient(
        (_) async => jsonResponse({
          'subtitles': {'items': []},
        }),
      ),
    );
    final missing = SubtitleDbProvider(
      client: MockClient((_) async => jsonResponse({}, status: 404)),
    );
    expect(await empty.search(queryOf('Example Show'), enabled()), isEmpty);
    expect(await missing.search(queryOf('Example Show'), enabled()), isEmpty);
  });

  test('resolves a selected download through SubtitleAssetStore', () async {
    final directory = await Directory.systemTemp.createTemp('subtitle-db-');
    addTearDown(() => directory.delete(recursive: true));
    final provider = SubtitleDbProvider(
      cacheDir: directory.path,
      client: MockClient((request) async {
        if (request.url.path == '/v1/by-title') {
          return jsonResponse({
            'subtitles': {
              'items': [
                {
                  'release_name': 'Example.Show',
                  'format': 'srt',
                  'download_url': '/get/example.srt',
                },
              ],
            },
          });
        }
        expect(request.followRedirects, isFalse);
        return http.Response('subtitle body', 200);
      }),
    );
    final query = queryOf('Example Show');
    final candidate = (await provider.search(query, enabled())).single;
    final asset = await provider.resolve(candidate, query, enabled());
    expect(asset, isA<SubtitleResolvedAsset>());
    expect(asset!.format, 'srt');
    expect(await File(asset.path).readAsString(), 'subtitle body');
  });

  test(
    'maps and resolves extensionless /get/<id> URLs using supplied format',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'subtitle-db-extensionless-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final provider = SubtitleDbProvider(
        cacheDir: directory.path,
        client: MockClient((request) async {
          if (request.url.path == '/v1/by-title') {
            return jsonResponse({
              'subtitles': {
                'items': [
                  {
                    'release_name': 'Example.Show',
                    'format': 'srt',
                    'language': 'en',
                    'download_url': '/get/12345',
                  },
                ],
              },
            });
          }
          expect(
            request.url.toString(),
            'https://api.thesubtitledb.org/get/12345',
          );
          expect(request.followRedirects, isFalse);
          return http.Response(
            '1\n00:00:01,000 --> 00:00:02,000\nHello\n',
            200,
          );
        }),
      );
      final query = queryOf('Example Show');
      final results = await provider.search(query, enabled());
      expect(results, hasLength(1));
      final candidate = results.single;
      expect(candidate.title, 'Example.Show.srt');
      expect(candidate.format, 'srt');
      expect(candidate.url, 'https://api.thesubtitledb.org/get/12345');

      final asset = await provider.resolve(candidate, query, enabled());
      expect(asset, isA<SubtitleResolvedAsset>());
      expect(asset!.format, 'srt');
      expect(asset.path, endsWith('.srt'));
      expect(await File(asset.path).readAsString(), contains('Hello'));
    },
  );

  test('disabled source does not send requests', () async {
    var count = 0;
    final provider = SubtitleDbProvider(
      client: MockClient((_) async {
        count++;
        return jsonResponse({
          'subtitles': {'items': []},
        });
      }),
    );
    expect(
      await provider.search(
        queryOf('Example Show'),
        SubtitleSettings(subtitleDbEnabled: false),
      ),
      isEmpty,
    );
    expect(count, 0);
  });

  test('resolve rejects unsafe selected download URLs', () async {
    var count = 0;
    final provider = SubtitleDbProvider(
      client: MockClient((_) async {
        count++;
        return http.Response('subtitle', 200);
      }),
    );
    final candidate = SubtitleCandidate(
      providerId: 'subtitledb',
      assetId: 'unsafe',
      title: 'subtitle.srt',
      language: 'en',
      format: 'srt',
      url: 'https://evil.test/get/subtitle.srt',
    );
    await expectLater(
      provider.resolve(candidate, queryOf('Example Show'), enabled()),
      throwsA(
        isA<SubtitleProviderException>().having(
          (error) => error.reason,
          'reason',
          'invalid_download_url',
        ),
      ),
    );
    for (final badUrl in ['https://api.thesubtitledb.org/get/', '/get/']) {
      final bare = SubtitleCandidate(
        providerId: 'subtitledb',
        assetId: 'bare',
        title: 'subtitle.srt',
        language: 'en',
        format: 'srt',
        url: badUrl,
      );
      await expectLater(
        provider.resolve(bare, queryOf('Example Show'), enabled()),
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
      'subtitle-db-redirect-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final requests = <http.Request>[];
    final provider = SubtitleDbProvider(
      cacheDir: directory.path,
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/v1/by-title') {
          return jsonResponse({
            'subtitles': {
              'items': [
                {
                  'release_name': 'Example.Show',
                  'format': 'srt',
                  'download_url': '/get/example.srt',
                },
              ],
            },
          });
        }
        return http.Response(
          '',
          302,
          headers: {'location': 'https://evil.test/payload.srt'},
        );
      }),
    );
    final query = queryOf('Example Show');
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
    expect(requests, hasLength(2));
    expect(requests.last.url.host, 'api.thesubtitledb.org');
    expect(requests.last.followRedirects, isFalse);
  });

  test(
    'status, JSON, and transport failures use fixed safe reason codes',
    () async {
      final providers = [
        SubtitleDbProvider(
          client: MockClient(
            (_) async => http.Response('private response', 500),
          ),
        ),
        SubtitleDbProvider(
          client: MockClient(
            (_) async => http.Response('private response', 200),
          ),
        ),
        SubtitleDbProvider(
          client: MockClient(
            (request) async =>
                throw http.ClientException('private failure', request.url),
          ),
        ),
      ];
      for (final provider in providers) {
        await expectLater(
          provider.search(queryOf('Private Title'), enabled()),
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
}
