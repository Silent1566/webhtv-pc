import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/tmdb_cache.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';

http.Response jsonResponse(Map<String, Object?> body, [int status = 200]) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  test(
    'weekly trending emits the paged v3 route and application-key query',
    () async {
      final requests = <http.Request>[];
      final service = TmdbService(
        config: () => const TmdbConfig(
          apiKey: 'fixture-key',
          apiBase: 'https://proxy.invalid/3',
          language: 'en-US',
        ),
        client: MockClient((request) async {
          requests.add(request);
          return jsonResponse({
            'page': 3,
            'total_pages': 8,
            'results': [
              {'id': 7, 'media_type': 'movie', 'title': 'Movie'},
              {'id': 7, 'media_type': 'tv', 'name': 'TV'},
              {'id': 9, 'media_type': 'person', 'name': 'Person'},
            ],
          });
        }),
      );
      addTearDown(service.close);
      final body = await service.trending(page: 3);
      expect(body['page'], 3);
      expect(body['total_pages'], 8);
      expect((body['results'] as List).length, 3);
      expect(requests.single.url.origin, 'https://proxy.invalid');
      expect(requests.single.url.path, '/3/trending/all/week');
      expect(requests.single.url.queryParameters, {
        'page': '3',
        'language': 'en-US',
        'api_key': 'fixture-key',
      });
      expect(requests.single.headers.containsKey('authorization'), isFalse);
    },
  );

  test('trending page cache isolates page, language and same-length bearer changes', () async {
    final directory = Directory.systemTemp.createTempSync(
      'tmdb_trending_test_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    var config = const TmdbConfig(
      accessToken: 'app-token-a',
      apiBase: 'https://proxy.invalid/3',
    );
    final requests = <http.Request>[];
    final service = TmdbService(
      config: () => config,
      cache: TmdbCache(cacheDir: directory.path),
      client: MockClient((request) async {
        requests.add(request);
        return jsonResponse({
          'page': int.parse(request.url.queryParameters['page']!),
          'total_pages': 3,
          'results': [
            {'id': requests.length},
          ],
        });
      }),
    );
    addTearDown(service.close);
    expect((await service.trending())['results'], [
      {'id': 1},
    ]);
    expect((await service.trending())['results'], [
      {'id': 1},
    ]);
    expect((await service.trending(page: 2))['results'], [
      {'id': 2},
    ]);
    config = config.copyWith(accessToken: 'app-token-b');
    expect((await service.trending())['results'], [
      {'id': 3},
    ]);
    config = config.copyWith(language: 'en-US');
    expect((await service.trending())['results'], [
      {'id': 4},
    ]);
    expect(requests.length, 4);
    expect(requests.first.headers['authorization'], 'Bearer app-token-a');
    expect(requests[2].headers['authorization'], 'Bearer app-token-b');
    expect(
      requests.every((r) => !r.url.queryParameters.containsKey('api_key')),
      isTrue,
    );
  });

  test(
    'disabled or missing application credentials makes zero trending requests',
    () async {
      for (final config in [
        const TmdbConfig(),
        const TmdbConfig(enabled: false, apiKey: 'fixture'),
      ]) {
        var requests = 0;
        final service = TmdbService(
          config: () => config,
          client: MockClient((request) async {
            requests++;
            return jsonResponse({'results': []});
          }),
        );
        addTearDown(service.close);
        await expectLater(
          service.trending(),
          throwsA(
            isA<AppError>().having(
              (e) => e.kind,
              'kind',
              AppErrorKind.tmdbNotConfigured,
            ),
          ),
        );
        expect(requests, 0);
      }
    },
  );

  test(
    'trending uses existing automatic route failover without changing the page',
    () async {
      final requests = <Uri>[];
      final service = TmdbService(
        config: () => const TmdbConfig(apiKey: 'fixture'),
        client: MockClient((request) async {
          requests.add(request.url);
          return jsonResponse({
            'page': 2,
            'total_pages': 2,
            'results': [],
          }, requests.length == 1 ? 503 : 200);
        }),
      );
      addTearDown(service.close);
      final body = await service.trending(page: 2);
      expect(body['page'], 2);
      expect(requests.map((r) => r.host), [
        'api.tmdb.org',
        'api.themoviedb.org',
      ]);
      expect(
        requests.every(
          (r) =>
              r.path == '/3/trending/all/week' &&
              r.queryParameters['page'] == '2',
        ),
        isTrue,
      );
    },
  );

  test('cancelled weekly response cannot write a cache entry', () async {
    final directory = Directory.systemTemp.createTempSync(
      'tmdb_trending_cancel_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final service = TmdbService(
      config: () => const TmdbConfig(
        apiKey: 'fixture',
        apiBase: 'https://proxy.invalid/3',
      ),
      cache: TmdbCache(cacheDir: directory.path),
      client: MockClient((request) {
        started.complete();
        return response.future;
      }),
    );
    addTearDown(service.close);
    final cancel = TmdbCancellationToken();
    final operation = service.trending(cancel: cancel);
    await started.future;
    cancel.cancel();
    await expectLater(operation, throwsA(isA<TmdbCancelledException>()));
    response.complete(
      jsonResponse({'results': [], 'page': 1, 'total_pages': 1}),
    );
    await Future<void>.value();
    expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test(
    'trending normalizes invalid page inputs to the upstream paging range',
    () async {
      final pages = <String?>[];
      final service = TmdbService(
        config: () => const TmdbConfig(
          apiKey: 'fixture',
          apiBase: 'https://proxy.invalid/3',
        ),
        client: MockClient((request) async {
          pages.add(request.url.queryParameters['page']);
          return jsonResponse({'results': []});
        }),
      );
      addTearDown(service.close);
      await service.trending(page: 0);
      await service.trending(page: 501);
      expect(pages, ['1', '500']);
    },
  );

  for (final type in TmdbMediaType.values) {
    final wire = type.wireName;
    test(
      'typed $wire trending emits only its dedicated weekly HTTP route',
      () async {
        final requests = <http.Request>[];
        final service = TmdbService(
          config: () => const TmdbConfig(
            apiKey: 'fixture-key',
            apiBase: 'https://proxy.invalid/3',
            language: 'en-US',
          ),
          client: MockClient((request) async {
            requests.add(request);
            return jsonResponse({
              'page': 3,
              'total_pages': 8,
              'results': [
                {'id': 7, 'media_type': wire},
              ],
            });
          }),
        );
        addTearDown(service.close);
        final body = await service.trending(page: 3, mediaType: type);
        expect(body['page'], 3);
        expect(body['results'], [
          {'id': 7, 'media_type': wire},
        ]);
        expect(requests.single.url.path, '/3/trending/$wire/week');
        expect(requests.single.url.queryParameters, {
          'page': '3',
          'language': 'en-US',
          'api_key': 'fixture-key',
        });
      },
    );
  }

  test('all, TV and movie trending caches isolate typed responses for the same page', () async {
    final directory = Directory.systemTemp.createTempSync(
      'tmdb_typed_trending_cache_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final requests = <http.Request>[];
    final service = TmdbService(
      config: () => const TmdbConfig(
        apiKey: 'fixture-key',
        apiBase: 'https://proxy.invalid/3',
      ),
      cache: TmdbCache(cacheDir: directory.path),
      client: MockClient((request) async {
        requests.add(request);
        return jsonResponse({
          'results': [
            {'type': request.url.path.split('/')[3]},
          ],
        });
      }),
    );
    addTearDown(service.close);
    for (final type in [null, TmdbMediaType.tv, TmdbMediaType.movie]) {
      for (var repeat = 0; repeat < 2; repeat++) {
        expect((await service.trending(mediaType: type))['results'], [
          {'type': type?.wireName ?? 'all'},
        ]);
      }
    }
    expect(requests.map((r) => r.url.path), [
      '/3/trending/all/week',
      '/3/trending/tv/week',
      '/3/trending/movie/week',
    ]);
  });

  test(
    'pending trending dedup shares only the same type, page and settings',
    () async {
      var config = const TmdbConfig(
        apiKey: 'fixture-key',
        apiBase: 'https://proxy.invalid/3',
      );
      final requests = <http.Request>[];
      final responses = <Completer<http.Response>>[];
      final started = Completer<void>();
      final service = TmdbService(
        config: () => config,
        client: MockClient((request) {
          requests.add(request);
          final response = Completer<http.Response>();
          responses.add(response);
          if (responses.length == 5) started.complete();
          return response.future;
        }),
      );
      addTearDown(service.close);
      addTearDown(() {
        for (final response in responses) {
          if (!response.isCompleted) {
            response.complete(jsonResponse({'results': []}));
          }
        }
      });
      final operations = <Future<Map<String, Object?>>>[];
      for (final type in [null, TmdbMediaType.tv, TmdbMediaType.movie]) {
        operations.add(service.trending(mediaType: type));
        operations.add(service.trending(mediaType: type));
      }
      operations.add(service.trending(mediaType: TmdbMediaType.tv, page: 2));
      config = config.copyWith(language: 'en-US');
      operations.add(service.trending(mediaType: TmdbMediaType.tv));
      await started.future;
      await Future<void>.value();
      expect(requests.length, 5);
      for (var i = 0; i < responses.length; i++) {
        responses[i].complete(
          jsonResponse({
            'results': [
              {'id': i + 1},
            ],
          }),
        );
      }
      final bodies = await Future.wait(operations);
      expect(bodies.map((body) => (body['results'] as List).single), [
        {'id': 1},
        {'id': 1},
        {'id': 2},
        {'id': 2},
        {'id': 3},
        {'id': 3},
        {'id': 4},
        {'id': 5},
      ]);
    },
  );

  test(
    'same typed trend with separate cancellation owners cannot cancel its peer',
    () async {
      final requests = <http.Request>[];
      final response = Completer<http.Response>();
      final started = Completer<void>();
      final service = TmdbService(
        config: () => const TmdbConfig(
          apiKey: 'fixture-key',
          apiBase: 'https://proxy.invalid/3',
        ),
        client: MockClient((request) {
          requests.add(request);
          if (requests.length == 2) started.complete();
          return response.future;
        }),
      );
      addTearDown(service.close);
      final cancelled = TmdbCancellationToken();
      final healthy = TmdbCancellationToken();
      final first = service.trending(
        mediaType: TmdbMediaType.tv,
        cancel: cancelled,
      );
      final second = service.trending(
        mediaType: TmdbMediaType.tv,
        cancel: healthy,
      );
      final rejected = expectLater(
        first,
        throwsA(isA<TmdbCancelledException>()),
      );
      await started.future;
      cancelled.cancel();
      await rejected;
      response.complete(
        jsonResponse({
          'results': [
            {'id': 7},
          ],
        }),
      );
      expect((await second)['results'], [
        {'id': 7},
      ]);
      expect(requests.length, 2);
    },
  );
}
