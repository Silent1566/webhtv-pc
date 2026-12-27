import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/mdblist_service.dart';

Map<String, Object?> sampleMdblistBody() => {
  'title': 'Inception',
  'score': 86,
  'ids': {'imdb': 'tt1375666', 'trakt': 16662, 'mal': 5114},
  'ratings': [
    {'source': 'imdb', 'value': 8.8, 'votes': 2500000},
    {'source': 'tomatoes', 'value': 87, 'votes': 360, 'url': '/m/inception'},
    {'source': 'popcorn', 'value': 91, 'votes': 250000},
    {'source': 'metacritic', 'value': 74, 'votes': 42, 'url': 'inception'},
    {'source': 'trakt', 'value': 84, 'votes': 85000, 'url': 'inception-2010'},
    {'source': 'letterboxd', 'value': 4.2, 'votes': 1200000, 'url': '/film/inception/'},
    {'source': 'myanimelist', 'value': 8.5, 'votes': 12000, 'url': '5114'},
    {'source': 'rogerebert', 'value': 4.0, 'url': 'inception-2010'},
  ],
};

http.Response jsonResponse(
  Object body, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8', ...headers},
);

class _TrackingClient extends http.BaseClient {
  _TrackingClient(this._handler);
  final Future<http.Response> Function(http.Request request) _handler;
  bool closed = false;
  final requests = <http.Request>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    requests.add(req);
    final res = await _handler(req);
    return http.StreamedResponse(
      Stream.value(res.bodyBytes),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

void main() {
  test('同一作品并发取数合并，电影和剧集不串用', () async {
    var calls = 0;
    final service = MdblistService(client: MockClient((_) async {
      calls++;
      return jsonResponse(sampleMdblistBody());
    }));
    addTearDown(service.close);
    final results = await Future.wait([
      for (final type in [TmdbMediaType.movie, TmdbMediaType.movie, TmdbMediaType.tv])
        service.fetch(apiKey: 'k', tmdbId: 78, mediaType: type),
    ]);
    expect(results.map((r) => r.imdb), ['8.8', '8.8', '8.8']);
    expect(calls, 2);
  });

  test('空 key 或无效 ID 时不发请求直接返回空', () async {
    final requests = <http.Request>[];
    final service = MdblistService(
      client: MockClient((request) async {
        requests.add(request);
        return jsonResponse(sampleMdblistBody());
      }),
    );
    addTearDown(service.close);

    expect(
      (await service.fetch(
        apiKey: '   ',
        tmdbId: 27205,
        imdbId: 'tt1375666',
        mediaType: TmdbMediaType.movie,
      )).isEmpty,
      isTrue,
    );
    expect(
      (await service.fetch(
        apiKey: 'secret',
        tmdbId: 0,
        imdbId: 'invalid-id',
        mediaType: TmdbMediaType.movie,
      )).isEmpty,
      isTrue,
    );
    expect(
      (await service.fetch(
        apiKey: 'secret',
        tmdbId: 0,
        imdbId: '',
        mediaType: TmdbMediaType.tv,
      )).isEmpty,
      isTrue,
    );
    expect(requests, isEmpty);
  });

  test('tmdbId 优先于 imdbId，按 movie/show 拼接路径并解析多平台评分', () async {
    final requests = <http.Request>[];
    final service = MdblistService(
      client: MockClient((request) async {
        requests.add(request);
        return jsonResponse(sampleMdblistBody());
      }),
    );
    addTearDown(service.close);

    final movie = await service.fetch(
      apiKey: 'my-key',
      tmdbId: 27205,
      imdbId: 'tt1375666',
      mediaType: TmdbMediaType.movie,
    );
    final show = await service.fetch(
      apiKey: 'my-key',
      tmdbId: 1399,
      imdbId: 'tt0944947',
      mediaType: TmdbMediaType.tv,
    );

    expect(requests, hasLength(2));
    expect(
      requests[0].url.toString(),
      'https://api.mdblist.com/tmdb/movie/27205?apikey=my-key',
    );
    expect(
      requests[1].url.toString(),
      'https://api.mdblist.com/tmdb/show/1399?apikey=my-key',
    );
    expect(movie.imdb, '8.8');
    expect(movie.imdbVotes, '2.5M');
    expect(movie.rottenTomatoes, '87%');
    expect(movie.rottenTomatoesAudience, '91%');
    expect(movie.metacritic, '74/100');
    expect(movie.trakt, '84%');
    expect(movie.letterboxd, '4.2/5');
    expect(movie.myAnimeList, '8.5');
    expect(movie.rogerEbert, '4/4');
    expect(movie.mdblist, '8.6');
    expect(show.traktUrl, 'https://trakt.tv/shows/inception-2010');
  });

  test('无 tmdbId 但有合法 imdbId 时按 imdb/{movie|show}/{id} 查询', () async {
    final requests = <http.Request>[];
    final service = MdblistService(
      baseUrl: 'https://proxy.example/mdblist/',
      client: MockClient((request) async {
        requests.add(request);
        return jsonResponse(sampleMdblistBody());
      }),
    );
    addTearDown(service.close);

    final values = await service.fetch(
      apiKey: 'k1',
      imdbId: ' tt1375666 ',
      mediaType: TmdbMediaType.tv,
    );

    expect(values.imdb, '8.8');
    expect(
      requests.single.url.toString(),
      'https://proxy.example/mdblist/imdb/show/tt1375666?apikey=k1',
    );
  });

  test('非 2xx / 非 JSON Map / 超大响应体 / 网络异常 / 超时均返回空且不泄露 API Key', () async {
    final logs = LogService();
    const secretKey = 'super-secret-mdblist-key';

    Future<void> runCase(Future<http.Response> Function(http.Request) fn) async {
      final service = MdblistService(
        client: MockClient(fn),
        timeout: const Duration(milliseconds: 20),
        log: logs,
      );
      addTearDown(service.close);
      final values = await service.fetch(
        apiKey: secretKey,
        tmdbId: 42,
        mediaType: TmdbMediaType.movie,
      );
      expect(values.isEmpty, isTrue);
    }

    await runCase((_) async => http.Response('unauthorized', 401));
    await runCase((_) async => http.Response('server error', 500));
    await runCase((_) async => http.Response('[1,2,3]', 200));
    await runCase((_) async => http.Response('not json', 200));
    await runCase(
      (_) async => http.Response('a' * (MdblistService.maxBytes + 1), 200),
    );
    await runCase(
      (request) async =>
          throw http.ClientException('boom', request.url),
    );
    await runCase((_) => Completer<http.Response>().future);

    expect(logs.entries, isNotEmpty);
    for (final entry in logs.entries) {
      expect(entry.message, isNot(contains(secretKey)));
    }
  });

  test('HTTP 429 解析 Retry-After 进入冷却期，冷却期内不发请求且到期恢复', () async {
    var clock = DateTime.utc(2026, 5, 1, 12, 0, 0);
    var calls = 0;
    final service = MdblistService(
      now: () => clock,
      client: MockClient((_) async {
        calls++;
        if (calls == 1) {
          return http.Response(
            'rate limited',
            429,
            headers: {'Retry-After': '120'},
          );
        }
        return jsonResponse(sampleMdblistBody());
      }),
    );
    addTearDown(service.close);

    final first = await service.fetch(
      apiKey: 'key',
      tmdbId: 42,
      mediaType: TmdbMediaType.movie,
    );
    expect(first.isEmpty, isTrue);
    expect(calls, 1);
    expect(service.cooldownUntil, clock.add(const Duration(seconds: 120)));

    clock = clock.add(const Duration(seconds: 119));
    final during = await service.fetch(
      apiKey: 'key',
      tmdbId: 42,
      mediaType: TmdbMediaType.movie,
    );
    expect(during.isEmpty, isTrue);
    expect(calls, 1);

    clock = clock.add(const Duration(seconds: 1));
    final after = await service.fetch(
      apiKey: 'key',
      tmdbId: 42,
      mediaType: TmdbMediaType.movie,
    );
    expect(after.imdb, '8.8');
    expect(calls, 2);
  });

  test('HTTP 429 缺失 Retry-After 默认 60s，超大值与 HTTP-date 均受 600s 上限约束', () async {
    final base = DateTime.utc(2026, 5, 1, 12, 0, 0);

    final missing = MdblistService(
      now: () => base,
      client: MockClient((_) async => http.Response('429', 429)),
    );
    addTearDown(missing.close);
    await missing.fetch(
      apiKey: 'k',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
    );
    expect(missing.cooldownUntil, base.add(const Duration(seconds: 60)));

    final capped = MdblistService(
      now: () => base,
      client: MockClient(
        (_) async => http.Response('429', 429, headers: {'retry-after': '9999'}),
      ),
    );
    addTearDown(capped.close);
    await capped.fetch(
      apiKey: 'k',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
    );
    expect(capped.cooldownUntil, base.add(const Duration(seconds: 600)));

    final httpDate = MdblistService(
      now: () => base,
      client: MockClient(
        (_) async => http.Response(
          '429',
          429,
          headers: {
            'Retry-After': HttpDate.format(
              base.add(const Duration(seconds: 180)),
            ),
          },
        ),
      ),
    );
    addTearDown(httpDate.close);
    await httpDate.fetch(
      apiKey: 'k',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
    );
    expect(httpDate.cooldownUntil, base.add(const Duration(seconds: 180)));
  });

  test('借用外部 client 时 close 不关闭它，且关闭后不再发起请求', () async {
    final client = _TrackingClient((_) async => jsonResponse(sampleMdblistBody()));
    final service = MdblistService(client: client);

    service.close();
    expect(client.closed, isFalse);

    final values = await service.fetch(
      apiKey: 'k',
      tmdbId: 42,
      mediaType: TmdbMediaType.movie,
    );
    expect(values.isEmpty, isTrue);
    expect(client.requests, isEmpty);
    client.close();
  });
}
