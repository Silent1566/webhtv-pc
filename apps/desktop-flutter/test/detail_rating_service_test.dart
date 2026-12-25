import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_ratings.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/detail_rating_service.dart';
import 'package:webhtv_pc/services/imdb_rating_service.dart';
import 'package:webhtv_pc/services/mdblist_service.dart';
import 'package:webhtv_pc/services/omdb_service.dart';

const movie = DetailRatingRequest(
  tmdbId: 42,
  title: '示例电影',
  year: 2020,
  mediaType: TmdbMediaType.movie,
  imdbId: 'tt1234567',
);

Map<String, Object?> omdbSuccessBody() => {
  'Response': 'true',
  'Title': 'Example Movie',
  'imdbRating': '8.4',
  'imdbVotes': '1,234,567',
  'Metascore': '78',
  'Ratings': [
    {'Source': 'Rotten Tomatoes', 'Value': '87%'},
    {'Source': 'Metacritic', 'Value': '78/100'},
  ],
};

http.Response jsonResponse(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// 假豆瓣 + 计数 MockClient（OMDb），互不依赖，便于断言「谁发了几个请求」。
class Harness {
  Harness({this.doubanRating = 8.6});

  double doubanRating;
  bool doubanFails = false;
  bool networkFails = false;
  Object? omdbResponse;
  final requests = <http.Request>[];
  int doubanCalls = 0;
  ({String title, String mediaType, int year})? lastDouban;

  Future<double> douban({
    required String title,
    required String mediaType,
    required int year,
  }) async {
    doubanCalls++;
    lastDouban = (title: title, mediaType: mediaType, year: year);
    if (doubanFails) throw const SocketException('offline');
    return doubanRating;
  }

  MockClient client() => MockClient((request) async {
    requests.add(request);
    if (networkFails) throw const SocketException('offline');
    return jsonResponse(omdbResponse ?? omdbSuccessBody());
  });

  DetailRatingService service() => DetailRatingService(
    omdb: OmdbService(client: client()),
    douban: douban,
  );
}

const imdbPage = '''
<html><head><script type="application/ld+json">
{"@context":"https://schema.org","@type":"Movie","name":"X",
 "aggregateRating":{"@type":"AggregateRating","ratingValue":8.1,"ratingCount":12345}}
</script></head><body></body></html>''';

/// IMDb 直连 + OMDb 双通道：两条线分开计数，才能断言「该直连时恰一枪、
/// 不该直连时零枪」。
class ImdbHarness {
  ImdbHarness({this.doubanRating = 8.6});

  double doubanRating;
  Object? omdbResponse;

  /// IMDb 直连开关；默认开，保持既有用例契约。
  bool enabled = true;
  http.Response Function(http.Request request) onImdb = (request) =>
      jsonResponse({
        'data': {
          'title': {
            'ratingsSummary': {'aggregateRating': 8.1, 'voteCount': 12345},
          },
        },
      });

  final omdbRequests = <http.Request>[];
  final imdbRequests = <http.Request>[];

  Future<double> douban({
    required String title,
    required String mediaType,
    required int year,
  }) async => doubanRating;

  DetailRatingService service() => DetailRatingService(
    omdb: OmdbService(
      client: MockClient((request) async {
        omdbRequests.add(request);
        return jsonResponse(omdbResponse ?? omdbSuccessBody());
      }),
    ),
    imdb: ImdbRatingService(
      client: MockClient((request) async {
        imdbRequests.add(request);
        return onImdb(request);
      }),
    ),
    douban: douban,
    imdbEnabled: () => enabled,
  );
}

/// 记录 GraphQL 请求数的真实 ImdbRatingService（借用/自有释放测试用）。
class SharedImdb {
  int requests = 0;

  MockClient client() => MockClient((request) async {
    requests++;
    return jsonResponse({
      'data': {
        'title': {
          'ratingsSummary': {'aggregateRating': 7.6, 'voteCount': 1234},
        },
      },
    });
  });
}

void main() {
  test('没有 OMDb Key 时只查豆瓣，OMDb 一次都不请求', () async {
    final harness = Harness();
    final values = await harness.service().fetch(movie, omdbApiKey: '');

    expect(values.doubanRating, 8.6);
    expect(values.imdb, isEmpty);
    expect(harness.requests, isEmpty);
    expect(harness.doubanCalls, 1);
    expect(harness.lastDouban?.title, '示例电影');
    expect(harness.lastDouban?.mediaType, 'movie');
    expect(harness.lastDouban?.year, 2020);
  });

  test('有 imdbId 与 Key 时解析 OMDb 的 imdb / 烂番茄 / Metacritic', () async {
    final harness = Harness(doubanRating: 0);
    final values = await harness.service().fetch(movie, omdbApiKey: 'key');

    expect(values.doubanRating, 0);
    expect(values.imdb, '8.4');
    expect(values.imdbVotes, '1.2M');
    expect(values.rottenTomatoes, '87%');
    expect(values.metacritic, '78/100');
    expect(harness.requests, hasLength(1));
    final url = harness.requests.single.url;
    expect(url.host, 'www.omdbapi.com');
    expect(url.queryParameters['i'], 'tt1234567');
    expect(url.queryParameters['apikey'], 'key');
  });

  test('"N/A" 与 Response=false 都按未取得处理', () async {
    final na = Harness(doubanRating: 0)
      ..omdbResponse = {
        'Response': 'true',
        'imdbRating': 'N/A',
        'imdbVotes': 'N/A',
        'Metascore': 'N/A',
        'Ratings': [
          {'Source': 'Rotten Tomatoes', 'Value': 'N/A'},
          {'Source': 'Metacritic', 'Value': 'N/A'},
        ],
      };
    final naValues = await na.service().fetch(movie, omdbApiKey: 'key');
    expect(naValues.isEmpty, isTrue);
    expect(naValues.imdb, isEmpty);
    expect(naValues.imdbVotes, isEmpty);
    expect(naValues.rottenTomatoes, isEmpty);
    expect(naValues.metacritic, isEmpty);

    final failed = Harness(doubanRating: 0)
      ..omdbResponse = {'Response': 'false', 'Error': 'Movie not found!'};
    final failedValues = await failed.service().fetch(movie, omdbApiKey: 'key');
    expect(failedValues.isEmpty, isTrue);
    expect(failedValues.imdb, isEmpty);
    expect(failedValues.metacritic, isEmpty);
  });

  test('豆瓣与 OMDb 同时成功时合成一份结果', () async {
    final harness = Harness();
    final values = await harness.service().fetch(movie, omdbApiKey: 'key');

    expect(values.doubanRating, 8.6);
    expect(values.imdb, '8.4');
    expect(values.imdbVotes, '1.2M');
    expect(values.rottenTomatoes, '87%');
    expect(values.metacritic, '78/100');
    expect(harness.requests, hasLength(1));
    expect(harness.doubanCalls, 1);
  });

  test('网络异常时退回空值且不抛异常', () async {
    final harness = Harness()
      ..networkFails = true
      ..doubanFails = true;
    final values = await harness.service().fetch(movie, omdbApiKey: 'key');

    expect(values.isEmpty, isTrue);
    expect(values.doubanRating, 0);
    expect(values.imdb, isEmpty);
  });

  test('缓存：同一请求只查一次，换 Key 后必须重新请求', () async {
    final harness = Harness();
    final service = harness.service();

    final first = await service.fetch(movie, omdbApiKey: '');
    expect(first.doubanRating, 8.6);
    final second = await service.fetch(movie, omdbApiKey: '');
    expect(second.doubanRating, 8.6);
    expect(harness.requests, isEmpty);
    expect(harness.doubanCalls, 1);

    final withKey = await service.fetch(movie, omdbApiKey: 'key');
    expect(withKey.imdb, '8.4');
    expect(harness.requests, hasLength(1));
    expect(harness.doubanCalls, 2);

    await service.fetch(movie, omdbApiKey: 'key');
    expect(harness.requests, hasLength(1));
    expect(harness.doubanCalls, 2);
    service.close();
  });

  test('request.isEmpty 时一个请求都不发', () async {
    final harness = Harness();
    final values = await harness.service().fetch(
      const DetailRatingRequest(),
      omdbApiKey: 'key',
    );

    expect(values.isEmpty, isTrue);
    expect(harness.requests, isEmpty);
    expect(harness.doubanCalls, 0);
  });

  test('没有 imdbId 时即使有 Key 也不打 OMDb', () async {
    final harness = Harness();
    final values = await harness.service().fetch(
      const DetailRatingRequest(tmdbId: 7, title: '另一部电影', year: 2021),
      omdbApiKey: 'key',
    );

    expect(values.doubanRating, 8.6);
    expect(harness.requests, isEmpty);
  });

  test('无 Key + 有效 imdbId：直连 IMDb 一次并合入评分', () async {
    final harness = ImdbHarness();
    final values = await harness.service().fetch(movie, omdbApiKey: '');

    expect(values.doubanRating, 8.6);
    expect(values.imdb, '8.1');
    expect(values.imdbVotes, '12,345');
    expect(harness.imdbRequests, hasLength(1));
    expect(
      harness.imdbRequests.single.url.toString(),
      'https://api.graphql.imdb.com/',
    );
    expect(harness.omdbRequests, isEmpty);
    expect(harness.imdbRequests.single.method, 'POST');
    expect(
      jsonDecode(harness.imdbRequests.single.body)['query'],
      contains('title(id: "tt1234567")'),
    );
  });

  test('OMDb 已给出 IMDb 分时不再直连 IMDb', () async {
    final harness = ImdbHarness();
    final values = await harness.service().fetch(movie, omdbApiKey: 'key');

    expect(values.imdb, '8.4');
    expect(values.imdbVotes, '1.2M');
    expect(harness.omdbRequests, hasLength(1));
    expect(harness.imdbRequests, isEmpty);
  });

  test('OMDb 200 但没有 IMDb 分时补一次直连', () async {
    final harness = ImdbHarness(doubanRating: 0)
      ..omdbResponse = {
        'Response': 'true',
        'imdbRating': 'N/A',
        'imdbVotes': 'N/A',
        'Metascore': 'N/A',
        'Ratings': [],
      };
    final values = await harness.service().fetch(movie, omdbApiKey: 'key');

    expect(values.imdb, '8.1');
    expect(values.imdbVotes, '12,345');
    expect(harness.omdbRequests, hasLength(1));
    expect(harness.imdbRequests, hasLength(1));
  });

  test('OMDb 返回 Response=false 时同样补一次直连', () async {
    final harness = ImdbHarness(doubanRating: 0)
      ..omdbResponse = {'Response': 'false', 'Error': 'Movie not found!'};
    final values = await harness.service().fetch(movie, omdbApiKey: 'key');

    expect(values.imdb, '8.1');
    expect(harness.imdbRequests, hasLength(1));
  });

  test('imdbId 为空或不合法时一次 IMDb 请求都不发', () async {
    final harness = ImdbHarness();
    final service = harness.service();

    final noId = await service.fetch(
      const DetailRatingRequest(tmdbId: 7, title: '另一部电影', year: 2021),
      omdbApiKey: '',
    );
    expect(noId.doubanRating, 8.6);
    expect(harness.imdbRequests, isEmpty);

    for (final id in ['xyz', 'tt12']) {
      await service.fetch(
        DetailRatingRequest(tmdbId: 7, title: '另一部电影', year: 2021, imdbId: id),
        omdbApiKey: '',
      );
    }
    expect(harness.imdbRequests, isEmpty);
  });

  test('IMDb 403 时退回空值，豆瓣分照常返回', () async {
    final harness = ImdbHarness()
      ..onImdb = ((request) => http.Response('blocked', 403));
    final values = await harness.service().fetch(movie, omdbApiKey: '');

    expect(values.doubanRating, 8.6);
    expect(values.imdb, isEmpty);
    expect(values.imdbVotes, isEmpty);
    expect(harness.imdbRequests, hasLength(2));
    expect(harness.imdbRequests.map((r) => r.method), ['POST', 'GET']);
  });

  test('缓存：命中后只发一次 IMDb 请求', () async {
    final harness = ImdbHarness();
    final service = harness.service();

    final first = await service.fetch(movie, omdbApiKey: '');
    final second = await service.fetch(movie, omdbApiKey: '');

    expect(first.imdb, '8.1');
    expect(second.imdb, '8.1');
    expect(harness.imdbRequests, hasLength(1));
    service.close();
  });

  test('IMDb 空结果不进缓存：两次调用各发 POST 与 GET', () async {
    final harness = ImdbHarness(doubanRating: 0)
      ..onImdb = ((request) => http.Response('blocked', 403));
    final service = harness.service();

    expect((await service.fetch(movie, omdbApiKey: '')).isEmpty, isTrue);
    expect((await service.fetch(movie, omdbApiKey: '')).isEmpty, isTrue);
    expect(harness.imdbRequests, hasLength(4));
    expect(harness.imdbRequests.map((r) => r.method), [
      'POST',
      'GET',
      'POST',
      'GET',
    ]);
  });

  test('禁用 IMDb：不发直连请求，OMDb 的 IMDb 分与人数也被滤掉，其它分照常', () async {
    final harness = ImdbHarness()..enabled = false;
    final service = harness.service();

    final noKey = await service.fetch(movie, omdbApiKey: '');
    expect(noKey.doubanRating, 8.6);
    expect(noKey.imdb, isEmpty);
    expect(harness.imdbRequests, isEmpty);

    final withKey = await service.fetch(movie, omdbApiKey: 'key');
    expect(withKey.imdb, isEmpty);
    expect(withKey.imdbVotes, isEmpty);
    expect(withKey.rottenTomatoes, '87%');
    expect(withKey.metacritic, '78/100');
    expect(withKey.doubanRating, 8.6);
    expect(harness.omdbRequests, hasLength(1));
    expect(harness.imdbRequests, isEmpty);
  });

  test('enabled→disabled→enabled：结果与计数，缓存键互不污染', () async {
    final harness = ImdbHarness();
    final service = harness.service();

    final on = await service.fetch(movie, omdbApiKey: '');
    expect(on.imdb, '8.1');
    expect(on.imdbVotes, '12,345');
    expect(harness.imdbRequests, hasLength(1));

    harness.enabled = false;
    final off = await service.fetch(movie, omdbApiKey: '');
    expect(off.imdb, isEmpty);
    expect(off.imdbVotes, isEmpty);
    expect(off.doubanRating, 8.6);
    expect(harness.imdbRequests, hasLength(1));

    harness.enabled = true;
    final back = await service.fetch(movie, omdbApiKey: '');
    expect(back.imdb, '8.1');
    expect(harness.imdbRequests, hasLength(1));
    service.close();
  });

  test('fromServices 借用共享实例：close 不关掉它，之后仍能取分', () async {
    final shared = SharedImdb();
    final imdb = ImdbRatingService(client: shared.client());
    final service = DetailRatingService.fromServices(
      client: shared.client(),
      imdb: imdb,
    );

    service.close();

    final rating = await imdb.byImdbId('tt1234567');
    expect(rating.value, '7.6');
    expect(shared.requests, 1);
    imdb.close();
  });

  test('fromServices 无注入时自建实例，并由 close 关闭', () async {
    final shared = SharedImdb();
    final service = DetailRatingService.fromServices(client: shared.client());
    final owned = service.imdb;

    expect(owned, isNotNull);
    service.close();

    expect((await owned!.byImdbId('tt1234567')).isEmpty, isTrue);
    expect(shared.requests, 0);
  });

  Map<String, Object?> mdblistFullBody() => {
    'score': 86,
    'ratings': [
      {'source': 'imdb', 'value': 8.2, 'votes': 900000},
      {'source': 'tomatoes', 'value': 92, 'votes': 310},
      {'source': 'popcorn', 'value': 89, 'votes': 120000},
      {'source': 'metacritic', 'value': 81, 'votes': 45},
      {'source': 'trakt', 'value': 85, 'votes': 42000},
      {'source': 'letterboxd', 'value': 4.1, 'votes': 600000},
      {'source': 'myanimelist', 'value': 8.7, 'votes': 50000},
      {'source': 'rogerebert', 'value': 3.5},
    ],
  };

  test('MDBList 已补齐三家 OMDb 平台时不再请求 OMDb 与 IMDb 直连', () async {
    final mdblistRequests = <http.Request>[];
    final omdbRequests = <http.Request>[];
    final imdbRequests = <http.Request>[];
    var doubanCalls = 0;
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((request) async {
          mdblistRequests.add(request);
          return jsonResponse(mdblistFullBody());
        }),
      ),
      omdb: OmdbService(
        client: MockClient((request) async {
          omdbRequests.add(request);
          return jsonResponse(omdbSuccessBody());
        }),
      ),
      imdb: ImdbRatingService(
        client: MockClient((request) async {
          imdbRequests.add(request);
          return jsonResponse({'data': {}});
        }),
      ),
      douban: ({required title, required mediaType, required year}) async {
        doubanCalls++;
        return 8.6;
      },
    );
    addTearDown(service.close);

    final values = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );

    expect(values.doubanRating, 8.6);
    expect(values.imdb, '8.2');
    expect(values.rottenTomatoes, '92%');
    expect(values.rottenTomatoesAudience, '89%');
    expect(values.metacritic, '81/100');
    expect(values.trakt, '85%');
    expect(values.letterboxd, '4.1/5');
    expect(values.myAnimeList, '8.7');
    expect(values.rogerEbert, '3.5/4');
    expect(values.mdblist, '8.6');
    expect(doubanCalls, 1);
    expect(mdblistRequests, hasLength(1));
    expect(omdbRequests, isEmpty);
    expect(imdbRequests, isEmpty);
  });

  test('MDBList 缺已启用的 Metacritic 时调一次 OMDb 补缺，且 MDBList 优先', () async {
    final mdblistRequests = <http.Request>[];
    final omdbRequests = <http.Request>[];
    final imdbRequests = <http.Request>[];
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((request) async {
          mdblistRequests.add(request);
          return jsonResponse({
            'ratings': [
              {'source': 'imdb', 'value': 8.2, 'votes': 900000},
              {'source': 'tomatoes', 'value': 92},
              {'source': 'trakt', 'value': 85},
            ],
          });
        }),
      ),
      omdb: OmdbService(
        client: MockClient((request) async {
          omdbRequests.add(request);
          return jsonResponse(omdbSuccessBody());
        }),
      ),
      imdb: ImdbRatingService(
        client: MockClient((request) async {
          imdbRequests.add(request);
          return jsonResponse({'data': {}});
        }),
      ),
    );
    addTearDown(service.close);

    final values = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );

    expect(values.imdb, '8.2');
    expect(values.rottenTomatoes, '92%');
    expect(values.metacritic, '78/100');
    expect(values.trakt, '85%');
    expect(mdblistRequests, hasLength(1));
    expect(omdbRequests, hasLength(1));
    expect(imdbRequests, isEmpty);
  });

  test('MDBList 缺的 OMDb 平台已关闭时不触发 OMDb 补缺', () async {
    final mdblistRequests = <http.Request>[];
    final omdbRequests = <http.Request>[];
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((request) async {
          mdblistRequests.add(request);
          return jsonResponse({
            'ratings': [
              {'source': 'imdb', 'value': 8.2},
              {'source': 'metacritic', 'value': 81},
            ],
          });
        }),
      ),
      omdb: OmdbService(
        client: MockClient((request) async {
          omdbRequests.add(request);
          return jsonResponse(omdbSuccessBody());
        }),
      ),
      enabledRatingSources: () => const {
        RatingSource.imdb,
        RatingSource.metacritic,
      },
    );
    addTearDown(service.close);

    final values = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );

    expect(values.imdb, '8.2');
    expect(values.metacritic, '81/100');
    expect(values.rottenTomatoes, isEmpty);
    expect(mdblistRequests, hasLength(1));
    expect(omdbRequests, isEmpty);
  });

  test('MDBList 无 IMDb 分且无 OMDb Key 时补一次 IMDb 直连', () async {
    final mdblistRequests = <http.Request>[];
    final imdbRequests = <http.Request>[];
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((request) async {
          mdblistRequests.add(request);
          return jsonResponse({
            'ratings': [
              {'source': 'trakt', 'value': 85},
            ],
          });
        }),
      ),
      imdb: ImdbRatingService(
        client: MockClient((request) async {
          imdbRequests.add(request);
          return jsonResponse({
            'data': {
              'title': {
                'ratingsSummary': {'aggregateRating': 8.1, 'voteCount': 12345},
              },
            },
          });
        }),
      ),
    );
    addTearDown(service.close);

    final values = await service.fetch(
      movie,
      omdbApiKey: '',
      mdblistApiKey: 'mdb-key',
    );

    expect(values.trakt, '85%');
    expect(values.imdb, '8.1');
    expect(mdblistRequests, hasLength(1));
    expect(imdbRequests, hasLength(1));
  });

  test('逐平台开关过滤分值并跳过未启用的上游查询', () async {
    var enabled = <RatingSource>{RatingSource.trakt, RatingSource.letterboxd};
    final mdblistRequests = <http.Request>[];
    final omdbRequests = <http.Request>[];
    final imdbRequests = <http.Request>[];
    var doubanCalls = 0;
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((request) async {
          mdblistRequests.add(request);
          return jsonResponse(mdblistFullBody());
        }),
      ),
      omdb: OmdbService(
        client: MockClient((request) async {
          omdbRequests.add(request);
          return jsonResponse(omdbSuccessBody());
        }),
      ),
      imdb: ImdbRatingService(
        client: MockClient((request) async {
          imdbRequests.add(request);
          return jsonResponse({'data': {}});
        }),
      ),
      douban: ({required title, required mediaType, required year}) async {
        doubanCalls++;
        return 8.6;
      },
      enabledRatingSources: () => enabled,
    );
    addTearDown(service.close);

    final partial = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );
    expect(partial.doubanRating, 0);
    expect(partial.imdb, isEmpty);
    expect(partial.imdbVotes, isEmpty);
    expect(partial.rottenTomatoes, isEmpty);
    expect(partial.metacritic, isEmpty);
    expect(partial.mdblist, isEmpty);
    expect(partial.trakt, '85%');
    expect(partial.letterboxd, '4.1/5');
    expect(doubanCalls, 0);
    expect(mdblistRequests, hasLength(1));
    expect(omdbRequests, isEmpty);
    expect(imdbRequests, isEmpty);

    // 切到仅豆瓣：不触发 MDBList/OMDb/IMDb，也不复用上次缓存。
    enabled = {RatingSource.douban};
    final doubanOnly = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );
    expect(doubanOnly.doubanRating, 8.6);
    expect(doubanOnly.trakt, isEmpty);
    expect(doubanCalls, 1);
    expect(mdblistRequests, hasLength(1));
    expect(omdbRequests, isEmpty);
    expect(imdbRequests, isEmpty);

    // 全关闭：不发任何请求。
    enabled = {};
    final none = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );
    expect(none.isEmpty, isTrue);
    expect(doubanCalls, 1);
    expect(mdblistRequests, hasLength(1));
  });

  test('缓存键隔离 mdblistApiKey 与 enabledRatingSources，改 Key 立即重查', () async {
    var calls = 0;
    var enabled = <RatingSource>{RatingSource.trakt, RatingSource.letterboxd};
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((_) async {
          calls++;
          return jsonResponse(mdblistFullBody());
        }),
      ),
      enabledRatingSources: () => enabled,
    );
    addTearDown(service.close);

    await service.fetch(movie, omdbApiKey: '', mdblistApiKey: 'k1');
    await service.fetch(movie, omdbApiKey: '', mdblistApiKey: 'k1');
    expect(calls, 1);

    await service.fetch(movie, omdbApiKey: '', mdblistApiKey: 'k2');
    expect(calls, 2);

    enabled = {RatingSource.trakt};
    final traktOnly = await service.fetch(
      movie,
      omdbApiKey: '',
      mdblistApiKey: 'k2',
    );
    expect(traktOnly.trakt, '85%');
    expect(traktOnly.letterboxd, isEmpty);
    // 平台开关只改变评分过滤结果，不必重取同一 Key 的作品响应。
    expect(calls, 2);
    enabled = {RatingSource.letterboxd};
    final letterboxdOnly = await service.fetch(movie, omdbApiKey: '', mdblistApiKey: 'k2');
    expect(letterboxdOnly.trakt, isEmpty);
    expect(letterboxdOnly.letterboxd, isNotEmpty);
    expect(calls, 2);
  });

  test('fromServices 借用 MdblistService 时不关闭它，自建时随 close 释放', () async {
    var sharedCalls = 0;
    final sharedClient = MockClient((_) async {
      sharedCalls++;
      return jsonResponse(mdblistFullBody());
    });
    final borrowedMdblist = MdblistService(client: sharedClient);
    final borrowedService = DetailRatingService.fromServices(
      client: sharedClient,
      mdblist: borrowedMdblist,
    );
    borrowedService.close();

    final afterBorrowedClose = await borrowedMdblist.fetch(
      apiKey: 'k',
      tmdbId: 42,
      mediaType: TmdbMediaType.movie,
    );
    expect(afterBorrowedClose.trakt, '85%');
    expect(sharedCalls, 1);
    borrowedMdblist.close();

    var ownedCalls = 0;
    final ownedService = DetailRatingService.fromServices(
      client: MockClient((_) async {
        ownedCalls++;
        return jsonResponse(mdblistFullBody());
      }),
    );
    final ownedMdblist = ownedService.mdblist;
    expect(ownedMdblist, isNotNull);
    ownedService.close();

    final afterOwnedClose = await ownedMdblist!.fetch(
      apiKey: 'k',
      tmdbId: 42,
      mediaType: TmdbMediaType.movie,
    );
    expect(afterOwnedClose.isEmpty, isTrue);
    expect(ownedCalls, 0);
  });

  test('MDBList 失败时回落到 OMDb 与 IMDb 直连，且 imdbEnabled=false 额外移除 IMDb', () async {
    final omdbRequests = <http.Request>[];
    final imdbRequests = <http.Request>[];
    var imdbEnabled = true;
    final service = DetailRatingService(
      mdblist: MdblistService(
        client: MockClient((_) async => http.Response('err', 500)),
      ),
      omdb: OmdbService(
        client: MockClient((request) async {
          omdbRequests.add(request);
          return jsonResponse({
            'Response': 'true',
            'imdbRating': 'N/A',
            'Metascore': '78',
            'Ratings': [
              {'Source': 'Rotten Tomatoes', 'Value': '87%'},
            ],
          });
        }),
      ),
      imdb: ImdbRatingService(
        client: MockClient((request) async {
          imdbRequests.add(request);
          return jsonResponse({
            'data': {
              'title': {
                'ratingsSummary': {'aggregateRating': 8.1, 'voteCount': 12345},
              },
            },
          });
        }),
      ),
      enabledRatingSources: () => const {
        RatingSource.imdb,
        RatingSource.rottenTomatoes,
        RatingSource.metacritic,
      },
      imdbEnabled: () => imdbEnabled,
    );
    addTearDown(service.close);

    final withImdb = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );
    expect(withImdb.rottenTomatoes, '87%');
    expect(withImdb.metacritic, '78/100');
    expect(withImdb.imdb, '8.1');
    expect(omdbRequests, hasLength(1));
    expect(imdbRequests, hasLength(1));

    imdbEnabled = false;
    final withoutImdb = await service.fetch(
      movie,
      omdbApiKey: 'omdb-key',
      mdblistApiKey: 'mdb-key',
    );
    expect(withoutImdb.imdb, isEmpty);
    expect(withoutImdb.rottenTomatoes, '87%');
    expect(withoutImdb.metacritic, '78/100');
    expect(omdbRequests, hasLength(2));
    expect(imdbRequests, hasLength(1));
  });
}
