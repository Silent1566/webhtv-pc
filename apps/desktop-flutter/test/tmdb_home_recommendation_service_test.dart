import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/services/tmdb_home_recommendation_service.dart';
import 'package:webhtv_pc/services/tmdb_recommendation_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';

const accountKind = TmdbHomeRecommendationKind.account;
const trendingKind = TmdbHomeRecommendationKind.trending;
const trendingTvKind = TmdbHomeRecommendationKind.trendingTv;

Map<String, Object?> movie(int id, [String? title]) => {
  'id': id,
  'media_type': 'movie',
  'title': title ?? 'Movie $id',
  'release_date': '2024-05-02',
  'vote_average': 7.5,
  'poster_path': '/poster.jpg',
  'backdrop_path': '/backdrop.jpg',
};
Map<String, Object?> tv(int id, [String? title]) => {
  'id': id,
  'media_type': 'tv',
  'name': title ?? 'TV $id',
  'first_air_date': '2023-04-03',
  'vote_average': 8.1,
};
http.Response jsonResponse(Map<String, Object?> body, [int status = 200]) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
http.Response page(List<Object?> results, {int number = 1, int? total = 1}) =>
    jsonResponse({'results': results, 'page': number, 'total_pages': ?total});
List<String> keys(RecommendationPage page) =>
    page.items.map((e) => e.key).toList();

class Fixture {
  Fixture({Directory? cacheDirectory}) {
    client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/4/auth/request_token') {
        return jsonResponse({
          'request_token': 'synthetic-request',
          'expires_at': now.add(const Duration(minutes: 15)).toIso8601String(),
        });
      }
      if (request.method == 'DELETE') return jsonResponse({'success': true});
      if (request.url.path == '/4/auth/access_token') {
        return jsonResponse({
          'success': true,
          'account_id': accountId,
          'access_token': userToken,
        });
      }
      return route(request);
    });
    tmdb = TmdbService(config: () => config, client: client, clock: () => now);
    account = TmdbAccountService(
      config: () => config,
      client: client,
      clock: () => now,
    );
    provider = TmdbHomeRecommendationService(
      service: tmdb,
      account: account,
      clock: () => now,
      history: () => history,
      cacheDirectory: cacheDirectory,
    );
    addTearDown(() {
      provider.close();
      account.dispose();
      tmdb.close();
    });
  }
  TmdbConfig config = const TmdbConfig(
    apiKey: 'synthetic-key',
    accessToken: 'synthetic-app-token',
    apiBase: 'https://proxy.invalid/3',
    imageBase: 'https://images.invalid/t/p/w342',
    backdropBase: 'https://images.invalid/t/p/w1280',
  );
  DateTime now = DateTime.utc(2026, 11, 28, 12);
  String accountId = 'account-a';
  String userToken = 'synthetic-user-a';
  List<RecommendationSeed> history = [];
  final requests = <http.Request>[];
  late final MockClient client;
  late final TmdbService tmdb;
  late final TmdbAccountService account;
  late final TmdbHomeRecommendationService provider;
  FutureOr<http.Response> Function(http.Request) route = (request) => page([]);
  List<http.Request> get feeds =>
      requests.where((r) => r.method == 'GET').toList();
  List<int> pagesFor(String suffix) => feeds
      .where((r) => r.url.path.endsWith(suffix))
      .map((r) => int.parse(r.url.queryParameters['page']!))
      .toList();
  Future<void> connect() async {
    expect(await account.beginAuthorization(), isNotNull);
    expect(await account.completeAuthorization(), isTrue);
  }
}

RecommendationSeed seed(int id, {TmdbMediaType type = TmdbMediaType.movie}) =>
    RecommendationSeed(title: 'Watched $id', tmdbId: id, mediaType: type);

http.Response seedDetail(
  int id,
  List<Object?> recommendations, {
  List<Object?> similar = const [],
}) => jsonResponse({
  'id': id,
  'title': 'Watched $id',
  'name': 'Watched $id',
  'recommendations': {'results': recommendations},
  'similar': {'results': similar},
});

Object pageSnapshot(RecommendationPage result) => [
  for (final entry in result.items)
    [entry.key, entry.item.title, entry.reason, entry.source],
  result.nextOffset,
  result.hasMore,
  result.poolCount,
  result.retryable,
  result.endReason,
];

void main() {
  for (final mode in [trendingKind, trendingTvKind]) {
    final type = mode == trendingKind ? 'movie' : 'tv';
    test(
      'cold-start $type trends filter invalid and mismatched identities',
      () async {
        final f = Fixture();
        f.route = (r) => page([
          movie(7, '真实电影'),
          tv(7, '真实剧集'),
          movie(7, 'duplicate'),
          tv(7, 'duplicate'),
          {'id': 10, 'media_type': 'person', 'name': 'Person'},
          {...movie(11), 'adult': true},
          {...tv(11), 'adult': true},
          movie(0),
          tv(0),
          movie(-1),
          tv(-1),
          {...movie(12), 'id': 1.5},
          {...tv(12), 'id': 1.5},
          {...movie(13), 'id': '13'},
          {...tv(13), 'id': '13'},
          {...movie(14), 'title': ' '},
          {...tv(14), 'name': ' '},
          {
            'id': 15,
            'media_type': 'unknown',
            'title': 'Unknown',
            'name': 'Unknown',
          },
          {'id': 16, 'title': 'Untyped', 'name': 'Untyped'},
          'invalid',
        ]);
        final result = await f.provider.load(kind: mode);
        expect(keys(result), ['$type:7', '$type:16']);
        expect(
          result.items.first.item.title,
          type == 'movie' ? '真实电影' : '真实剧集',
        );
        if (type == 'movie') {
          expect(result.items.first.item.subtitle, '2024 · 7.5');
          expect(
            result.items.first.item.posterUrl,
            'https://images.invalid/t/p/w342/poster.jpg',
          );
          expect(
            result.items.first.item.backdropUrl,
            'https://images.invalid/t/p/w1280/backdrop.jpg',
          );
        }
        expect(
          result.items.every(
            (e) =>
                e.source == RecommendationSource.tmdb &&
                e.reason.contains('本周趋势') &&
                !e.reason.contains('历史'),
          ),
          isTrue,
        );
        expect(result.nextOffset, 2);
        expect(result.hasMore, isFalse);
        expect(result.retryable, isFalse);
        expect(f.account.isConnected, isFalse);
        expect(f.feeds.single.url.path, '/3/trending/$type/week');
      },
    );
  }

  test('disconnected account row makes no network request and does not block trends', () async {
    final f = Fixture();
    f.route = (r) => page([movie(1)]);
    final account = await f.provider.load(kind: accountKind);
    expect(account.items, isEmpty);
    expect(account.hasMore, isFalse);
    expect(account.retryable, isFalse);
    expect(f.feeds, isEmpty);
    expect(keys(await f.provider.load(kind: trendingKind)), ['movie:1']);
  });

  test('disabled or credential-less application blocks both rows even with a stored user', () async {
    for (final disabled in [false, true]) {
      final f = Fixture();
      await f.connect();
      f.config = disabled
          ? f.config.copyWith(enabled: false)
          : f.config.copyWith(apiKey: '', accessToken: '');
      for (final kind in [accountKind, trendingKind]) {
        final result = await f.provider.load(kind: kind);
        expect(result.items, isEmpty);
        expect(result.hasMore, isFalse);
        expect(result.retryable, isFalse);
      }
      expect(f.feeds, isEmpty);
    }
  });

  test('cached pool offsets consume blocked titles without refetching or skipping retained items', () async {
    final f = Fixture();
    f.route = (r) => page([
      movie(1, 'Blocked · Title'),
      movie(2),
      movie(3),
      movie(4),
      movie(5),
    ]);
    final first = await f.provider.load(
      kind: trendingKind,
      pageSize: 2,
      blockedTitles: {'blockedtitle'},
    );
    expect(keys(first), ['movie:2', 'movie:3']);
    expect(first.nextOffset, 3);
    expect(first.hasMore, isTrue);
    final second = await f.provider.load(
      kind: trendingKind,
      offset: first.nextOffset,
      pageSize: 2,
    );
    expect(keys(second), ['movie:4', 'movie:5']);
    expect(second.nextOffset, 5);
    expect(second.hasMore, isFalse);
    expect(f.pagesFor('/trending/movie/week'), [1]);
    expect(keys(await f.provider.load(kind: trendingKind, pageSize: 1)), [
      'movie:1',
    ]);
    expect(f.pagesFor('/trending/movie/week'), [1]);
  });

  test('known total pages cross a fully filtered typed page', () async {
    final f = Fixture();
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      return switch (number) {
        1 => page(
          [
            {'id': 9, 'media_type': 'person', 'name': 'Person'},
            {...movie(9), 'adult': true},
          ],
          number: 1,
          total: 3,
        ),
        2 => page([movie(1)], number: 2, total: 3),
        _ => page([movie(2)], number: 3, total: 3),
      };
    };
    final result = await f.provider.load(kind: trendingKind, pageSize: 2);
    expect(keys(result), ['movie:1', 'movie:2']);
    expect(result.nextOffset, 2);
    expect(result.hasMore, isFalse);
    expect(f.pagesFor('/trending/movie/week'), [1, 2, 3]);
  });

  test('overlapping duplicate pages deduplicate identities and continue through total_pages', () async {
    final f = Fixture();
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      return switch (number) {
        1 => page([movie(1), movie(2)], number: 1, total: 3),
        2 => page([movie(2), movie(1)], number: 2, total: 3),
        _ => page([movie(4), movie(3)], number: 3, total: 3),
      };
    };
    final result = await f.provider.load(kind: trendingKind, pageSize: 4);
    expect(keys(result), ['movie:1', 'movie:2', 'movie:4', 'movie:3']);
    expect(result.hasMore, isFalse);
    expect(f.pagesFor('/trending/movie/week'), [1, 2, 3]);
  });

  test(
    'exact repeated upstream pages terminate rather than load forever',
    () async {
      final f = Fixture();
      f.route = (r) => page(
        [movie(1)],
        number: int.parse(r.url.queryParameters['page']!),
        total: 999,
      );
      final first = await f.provider.load(kind: trendingKind, pageSize: 3);
      expect(keys(first), ['movie:1']);
      expect(first.hasMore, isFalse);
      expect(first.retryable, isFalse);
      expect(first.nextOffset, 1);
      expect(
        (await f.provider.load(kind: trendingKind, offset: 1)).items,
        isEmpty,
      );
      expect(f.pagesFor('/trending/movie/week'), [1, 2]);
    },
  );

  test('unknown-total unproductive pages exhaust safely while productive pages remain pageable', () async {
    final f = Fixture();
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      return page(
        number == 1
            ? [movie(1)]
            : [
                {'id': 2, 'media_type': 'person', 'name': 'Person'},
              ],
        number: number,
        total: null,
      );
    };
    final first = await f.provider.load(kind: trendingKind, pageSize: 1);
    expect(first.hasMore, isTrue);
    final second = await f.provider.load(
      kind: trendingKind,
      offset: first.nextOffset,
    );
    expect(second.items, isEmpty);
    expect(second.nextOffset, 1);
    expect(second.hasMore, isFalse);
    expect(second.retryable, isFalse);
    await f.provider.load(kind: trendingKind, offset: second.nextOffset);
    expect(f.pagesFor('/trending/movie/week'), [1, 2]);
  });

  test(
    'valid upstream paging is not stopped by a visible-item hardcap',
    () async {
      final f = Fixture();
      f.route = (r) {
        final number = int.parse(r.url.queryParameters['page']!);
        return page(
          List.generate(20, (i) => movie((number - 1) * 20 + i + 1)),
          number: number,
          total: 25,
        );
      };
      var offset = 0;
      final seen = <String>[];
      for (var batch = 0; batch < 20; batch++) {
        final result = await f.provider.load(
          kind: trendingKind,
          offset: offset,
          pageSize: 25,
        );
        seen.addAll(keys(result));
        offset = result.nextOffset;
        expect(result.hasMore, batch < 19);
      }
      expect(offset, 500);
      expect(seen.length, 500);
      expect(seen.toSet().length, 500);
      expect(seen.last, 'movie:500');
      expect(
        f.pagesFor('/trending/movie/week'),
        List.generate(25, (i) => i + 1),
      );
    },
  );

  test(
    'weekly network failure retries the same page without advancing the offset',
    () async {
      final f = Fixture();
      var failures = 1;
      f.route = (r) => failures-- > 0
          ? jsonResponse({'message': 'synthetic-server-secret'}, 503)
          : page([movie(1)]);
      final first = await f.provider.load(kind: trendingKind);
      expect(first.items, isEmpty);
      expect(first.nextOffset, 0);
      expect(first.hasMore, isTrue);
      expect(first.retryable, isTrue);
      expect(first.endReason, isNot(contains('synthetic-server-secret')));
      final retry = await f.provider.load(
        kind: trendingKind,
        offset: first.nextOffset,
      );
      expect(keys(retry), ['movie:1']);
      expect(retry.retryable, isFalse);
      expect(retry.hasMore, isFalse);
      expect(f.pagesFor('/trending/movie/week'), [1, 1]);
    },
  );

  test('account parses fallback media types and interleaves retained upstream order', () async {
    final f = Fixture();
    await f.connect();
    f.route = (r) => r.url.path.endsWith('/movie/recommendations')
        ? page([
            {...movie(7, 'Movie first')}..remove('media_type'),
            {...movie(9), 'adult': true},
            {'id': 10, 'media_type': 'person', 'name': 'Person'},
            tv(99),
            movie(8, 'Movie second'),
            movie(7, 'Duplicate'),
            movie(0),
            movie(10, 'Movie third'),
          ])
        : page([
            {...tv(7, 'TV first')}..remove('media_type'),
            tv(8, 'TV second'),
            movie(98),
          ]);
    final result = await f.provider.load(kind: accountKind);
    expect(keys(result), ['movie:7', 'tv:7', 'movie:8', 'tv:8', 'movie:10']);
    expect(result.items.map((e) => e.item.title), [
      'Movie first',
      'TV first',
      'Movie second',
      'TV second',
      'Movie third',
    ]);
    expect(
      result.items.every(
        (e) =>
            e.reason.contains('账户推荐') &&
            !e.reason.contains('历史') &&
            !e.reason.contains('本周趋势'),
      ),
      isTrue,
    );
    expect(result.hasMore, isFalse);
    expect(f.feeds.map((r) => r.url.path).toSet(), {
      '/4/account/account-a/movie/recommendations',
      '/4/account/account-a/tv/recommendations',
    });
    expect(
      f.feeds.every(
        (r) =>
            r.url.host == 'api.themoviedb.org' &&
            r.headers['authorization'] == 'Bearer synthetic-user-a',
      ),
      isTrue,
    );
  });

  for (final failedType in ['movie', 'tv']) {
    test(
      'partial account failure retains the good $failedType peer and retries only the failed cursor',
      () async {
        final f = Fixture();
        await f.connect();
        var failures = 1;
        f.route = (r) {
          final type = r.url.path.endsWith('/movie/recommendations')
              ? 'movie'
              : 'tv';
          if (type == failedType && failures-- > 0) {
            return jsonResponse({'message': 'failed'}, 503);
          }
          return page(type == 'movie' ? [movie(1), movie(2)] : [tv(1), tv(2)]);
        };
        final first = await f.provider.load(kind: accountKind, pageSize: 1);
        final goodType = failedType == 'movie' ? 'tv' : 'movie';
        expect(keys(first), ['$goodType:1']);
        expect(first.nextOffset, 1);
        expect(first.retryable, isTrue);
        expect(first.hasMore, isTrue);
        final second = await f.provider.load(
          kind: accountKind,
          offset: first.nextOffset,
          pageSize: 4,
        );
        expect(keys(second), ['$goodType:2', '$failedType:1', '$failedType:2']);
        expect(second.nextOffset, 4);
        expect(second.retryable, isFalse);
        expect(second.hasMore, isFalse);
        expect(f.pagesFor('/$goodType/recommendations'), [1]);
        expect(f.pagesFor('/$failedType/recommendations'), [1, 1]);
      },
    );
  }

  test('one failed account page two does not skip either successful or failed stream pages', () async {
    final f = Fixture();
    await f.connect();
    var failures = 1;
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      final isMovie = r.url.path.endsWith('/movie/recommendations');
      if (isMovie && number == 2 && failures-- > 0) {
        return jsonResponse({'message': 'failed'}, 503);
      }
      return page(
        [isMovie ? movie(number) : tv(number)],
        number: number,
        total: isMovie ? 3 : 2,
      );
    };
    final first = await f.provider.load(kind: accountKind, pageSize: 2);
    expect(keys(first), ['movie:1', 'tv:1']);
    final partial = await f.provider.load(
      kind: accountKind,
      offset: first.nextOffset,
      pageSize: 2,
    );
    expect(keys(partial), ['tv:2']);
    expect(partial.nextOffset, 3);
    expect(partial.retryable, isTrue);
    final retry = await f.provider.load(
      kind: accountKind,
      offset: partial.nextOffset,
      pageSize: 1,
    );
    expect(keys(retry), ['movie:2']);
    expect(retry.retryable, isFalse);
    expect(retry.hasMore, isTrue);
    final last = await f.provider.load(
      kind: accountKind,
      offset: retry.nextOffset,
    );
    expect(keys(last), ['movie:3']);
    expect(last.hasMore, isFalse);
    expect(f.pagesFor('/movie/recommendations'), [1, 2, 2, 3]);
    expect(f.pagesFor('/tv/recommendations'), [1, 2]);
  });

  test('account switch and same-account token replacement clear only the account cache', () async {
    final f = Fixture();
    await f.connect();
    f.route = (r) => page(
      r.url.path.endsWith('/trending/movie/week')
          ? [movie(99)]
          : [
              r.url.path.endsWith('/movie/recommendations')
                  ? movie(f.userToken == 'synthetic-user-a' ? 1 : 2)
                  : tv(f.userToken == 'synthetic-user-a' ? 1 : 2),
            ],
    );
    expect(keys(await f.provider.load(kind: accountKind)), ['movie:1', 'tv:1']);
    expect(keys(await f.provider.load(kind: trendingKind)), ['movie:99']);
    await f.account.disconnect();
    expect((await f.provider.load(kind: accountKind)).items, isEmpty);
    f.userToken = 'synthetic-user-b';
    await f.connect();
    expect(keys(await f.provider.load(kind: accountKind)), ['movie:2', 'tv:2']);
    expect(keys(await f.provider.load(kind: trendingKind)), ['movie:99']);
    expect(f.pagesFor('/trending/movie/week'), [1]);
    expect(f.feeds.where((r) => r.url.path.contains('/account/')).length, 4);
    f.accountId = 'account-b';
    f.userToken = 'synthetic-user-c';
    await f.account.disconnect();
    await f.connect();
    expect(keys(await f.provider.load(kind: accountKind)), ['movie:2', 'tv:2']);
    expect(
      f.feeds.where((r) => r.url.path.contains('/account/account-b/')).length,
      2,
    );
  });

  for (final reconnect in [false, true]) {
    test(
      'late account responses cannot restore stale rows reconnect=$reconnect',
      () async {
        final f = Fixture();
        await f.connect();
        final started = Completer<void>();
        final responses = <Completer<http.Response>>[];
        f.route = (r) {
          final response = Completer<http.Response>();
          responses.add(response);
          if (responses.length == 2) started.complete();
          return response.future;
        };
        final pending = f.provider.load(kind: accountKind);
        await started.future;
        await f.account.disconnect();
        if (reconnect) {
          f.accountId = 'account-b';
          f.userToken = 'synthetic-user-b';
          await f.connect();
        }
        responses[0].complete(page([movie(1)]));
        responses[1].complete(page([tv(1)]));
        final stale = await pending;
        expect(stale.items, isEmpty);
        expect(stale.hasMore, isFalse);
        expect(stale.retryable, isFalse);
        f.route = (r) => page([
          r.url.path.endsWith('/movie/recommendations') ? movie(2) : tv(2),
        ]);
        final current = await f.provider.load(kind: accountKind);
        expect(keys(current), reconnect ? ['movie:2', 'tv:2'] : <String>[]);
      },
    );
  }

  test('an unauthorized account stream invalidates the entire row, not just its failed half', () async {
    final f = Fixture();
    await f.connect();
    f.route = (r) => r.url.path.endsWith('/movie/recommendations')
        ? page([movie(1)])
        : jsonResponse({'message': 'synthetic-secret'}, 401);
    final result = await f.provider.load(kind: accountKind);
    expect(result.items, isEmpty);
    expect(result.hasMore, isFalse);
    expect(result.retryable, isFalse);
    expect(f.account.isConnected, isFalse);
    expect(result.endReason, isNot(contains('synthetic-secret')));
  });

  test(
    'application settings changes invalidate cached pools for both rows',
    () async {
      final f = Fixture();
      await f.connect();
      f.route = (r) {
        final id = r.url.queryParameters['language'] == 'en-US' ? 2 : 1;
        return page([
          r.url.path.endsWith('/tv/recommendations') ? tv(id) : movie(id),
        ]);
      };
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:1']);
      expect(keys(await f.provider.load(kind: accountKind)), [
        'movie:1',
        'tv:1',
      ]);
      f.config = f.config.copyWith(
        language: 'en-US',
        imageBase: 'https://new.invalid/w342',
      );
      final trending = await f.provider.load(kind: trendingKind);
      expect(keys(trending), ['movie:2']);
      expect(
        trending.items.single.item.posterUrl,
        'https://new.invalid/w342/poster.jpg',
      );
      expect(keys(await f.provider.load(kind: accountKind)), [
        'movie:2',
        'tv:2',
      ]);
      f.config = f.config.copyWith(accessToken: 'synthetic-new-app-token');
      await f.provider.load(kind: trendingKind);
      await f.provider.load(kind: accountKind);
      expect(f.pagesFor('/trending/movie/week'), [1, 1, 1]);
      expect(f.pagesFor('/movie/recommendations'), [1, 1, 1]);
      expect(f.pagesFor('/tv/recommendations'), [1, 1, 1]);
      expect(
        f.feeds
            .where((r) => r.url.path.endsWith('/trending/movie/week'))
            .last
            .headers['authorization'],
        'Bearer synthetic-new-app-token',
      );
    },
  );

  test(
    'settings changed during an in-flight response drop stale parsed items',
    () async {
      final f = Fixture();
      final started = Completer<void>();
      final response = Completer<http.Response>();
      f.route = (r) {
        started.complete();
        return response.future;
      };
      final pending = f.provider.load(kind: trendingKind);
      await started.future;
      f.config = f.config.copyWith(language: 'en-US');
      response.complete(page([movie(1)]));
      expect((await pending).items, isEmpty);
      f.route = (r) => page([movie(2)]);
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:2']);
      expect(f.pagesFor('/trending/movie/week'), [1, 1]);
    },
  );

  test(
    'row cache expiry restarts its cursor using the supplied clock',
    () async {
      final f = Fixture();
      var id = 1;
      f.route = (r) => page([movie(id)]);
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:1']);
      id = 2;
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:1']);
      f.now = f.now.add(const Duration(days: 2));
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:2']);
      expect(f.pagesFor('/trending/movie/week'), [1, 1]);
    },
  );

  test('concurrent loads share one row request while account and trends remain independent', () async {
    final f = Fixture();
    await f.connect();
    final started = Completer<void>();
    final response = Completer<http.Response>();
    f.route = (r) {
      if (r.url.path.endsWith('/trending/movie/week')) {
        if (!started.isCompleted) started.complete();
        return response.future;
      }
      return page([
        r.url.path.endsWith('/movie/recommendations') ? movie(2) : tv(2),
      ]);
    };
    final first = f.provider.load(kind: trendingKind, pageSize: 1);
    await started.future;
    final duplicate = f.provider.load(kind: trendingKind, pageSize: 1);
    expect(keys(await f.provider.load(kind: accountKind)), ['movie:2', 'tv:2']);
    response.complete(page([movie(1)]));
    expect(keys(await first), ['movie:1']);
    expect(keys(await duplicate), ['movie:1']);
    expect(f.pagesFor('/trending/movie/week'), [1]);
  });

  test('close cancels pending trending, rejects future loads and leaves shared account/service owned by caller', () async {
    final f = Fixture();
    await f.connect();
    final started = Completer<void>();
    final response = Completer<http.Response>();
    f.route = (r) {
      started.complete();
      return response.future;
    };
    final pending = f.provider.load(kind: trendingKind);
    await started.future;
    f.provider.close();
    final closed = await pending;
    expect(closed.items, isEmpty);
    expect(closed.hasMore, isFalse);
    expect(closed.retryable, isFalse);
    response.complete(page([movie(1)]));
    expect((await f.provider.load(kind: trendingKind)).items, isEmpty);
    expect((await f.provider.load(kind: accountKind)).items, isEmpty);
    expect(f.account.isConnected, isTrue);
    f.route = (r) => r.url.path.endsWith('/configuration')
        ? jsonResponse({'images': {}})
        : page([movie(2)]);
    expect((await f.tmdb.configuration())['images'], {});
    expect(f.pagesFor('/trending/movie/week'), [1]);
  });

  test('persistent failure retries its page while the healthy account stream continues paging', () async {
    final f = Fixture();
    await f.connect();
    var failures = 2;
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      if (r.url.path.endsWith('/tv/recommendations')) {
        if (failures-- > 0) {
          return jsonResponse({'message': 'offline'}, 503);
        }
        return page([tv(1)], total: 1);
      }
      return page([movie(number)], number: number, total: 3);
    };
    final first = await f.provider.load(kind: accountKind, pageSize: 1);
    expect(keys(first), ['movie:1']);
    expect(first.retryable, isTrue);
    final second = await f.provider.load(
      kind: accountKind,
      offset: first.nextOffset,
      pageSize: 1,
    );
    expect(keys(second), ['movie:2']);
    expect(second.retryable, isTrue);
    expect(second.nextOffset, 2);
    final third = await f.provider.load(
      kind: accountKind,
      offset: second.nextOffset,
      pageSize: 2,
    );
    expect(keys(third), ['movie:3', 'tv:1']);
    expect(third.hasMore, isFalse);
    expect(third.retryable, isFalse);
    expect(f.pagesFor('/movie/recommendations'), [1, 2, 3]);
    expect(f.pagesFor('/tv/recommendations'), [1, 1, 1]);
  });

  test('known totals safely cross an empty intermediate page', () async {
    final f = Fixture();
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      return page(number == 1 ? [] : [movie(1)], number: number, total: 2);
    };
    final result = await f.provider.load(kind: trendingKind);
    expect(keys(result), ['movie:1']);
    expect(result.hasMore, isFalse);
    expect(f.pagesFor('/trending/movie/week'), [1, 2]);
  });

  test(
    'malformed results retry without committing the failed upstream cursor',
    () async {
      final f = Fixture();
      var malformed = true;
      f.route = (r) => malformed
          ? jsonResponse({
              'results': {'not': 'a list'},
            })
          : page([movie(1)]);
      final failed = await f.provider.load(kind: trendingKind);
      expect(failed.items, isEmpty);
      expect(failed.nextOffset, 0);
      expect(failed.retryable, isTrue);
      malformed = false;
      final retry = await f.provider.load(
        kind: trendingKind,
        offset: failed.nextOffset,
      );
      expect(keys(retry), ['movie:1']);
      expect(retry.retryable, isFalse);
      expect(f.pagesFor('/trending/movie/week'), [1, 1]);
    },
  );

  test('invalid visible page inputs normalize without disabling upstream continuation', () async {
    final f = Fixture();
    f.route = (r) => page([movie(1), movie(2)]);
    final result = await f.provider.load(
      kind: trendingKind,
      offset: -10,
      pageSize: 0,
    );
    expect(keys(result), ['movie:1']);
    expect(result.nextOffset, 1);
    expect(result.hasMore, isTrue);
  });

  test('scan budget resets per call without banking unused batches', () async {
    final f = Fixture();
    f.route = (r) {
      final number = int.parse(r.url.queryParameters['page']!);
      return page(
        [
          {...movie(number), 'adult': number > 1 && number < 10},
        ],
        number: number,
        total: 10,
      );
    };
    final first = await f.provider.load(kind: trendingKind, pageSize: 1);
    expect(keys(first), ['movie:1']);
    expect(first.nextOffset, 1);
    expect(f.pagesFor('/trending/movie/week'), [1]);
    final second = await f.provider.load(
      kind: trendingKind,
      offset: first.nextOffset,
    );
    expect(second.items, isEmpty);
    expect(second.nextOffset, 1);
    expect(second.hasMore, isTrue);
    expect(second.endReason, 'scan_budget');
    expect(second.retryable, isFalse);
    expect(f.pagesFor('/trending/movie/week'), [1, 2, 3, 4, 5, 6, 7, 8, 9]);
    final third = await f.provider.load(
      kind: trendingKind,
      offset: second.nextOffset,
    );
    expect(keys(third), ['movie:10']);
    expect(third.nextOffset, 2);
    expect(third.hasMore, isFalse);
    expect(f.pagesFor('/trending/movie/week'), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
  });

  test(
    'scan budget counts paired account requests as one upstream batch',
    () async {
      final f = Fixture();
      await f.connect();
      f.route = (r) {
        final number = int.parse(r.url.queryParameters['page']!);
        final item = r.url.path.endsWith('/movie/recommendations')
            ? movie(number)
            : tv(number);
        return page(
          [
            {...item, 'adult': number <= 8},
          ],
          number: number,
          total: 9,
        );
      };
      final first = await f.provider.load(kind: accountKind);
      expect(first.items, isEmpty);
      expect(first.nextOffset, 0);
      expect(first.hasMore, isTrue);
      expect(first.endReason, 'scan_budget');
      expect(first.retryable, isFalse);
      expect(f.feeds.length, 16);
      expect(f.pagesFor('/movie/recommendations'), [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(f.pagesFor('/tv/recommendations'), [1, 2, 3, 4, 5, 6, 7, 8]);
      final second = await f.provider.load(
        kind: accountKind,
        offset: first.nextOffset,
      );
      expect(keys(second), ['movie:9', 'tv:9']);
      expect(second.nextOffset, 2);
      expect(second.hasMore, isFalse);
      expect(f.pagesFor('/movie/recommendations'), [1, 2, 3, 4, 5, 6, 7, 8, 9]);
      expect(f.pagesFor('/tv/recommendations'), [1, 2, 3, 4, 5, 6, 7, 8, 9]);
    },
  );

  test(
    'scan budget includes the retry preamble in its per-load batch count',
    () async {
      final f = Fixture();
      var failOnce = true;
      f.route = (r) {
        final number = int.parse(r.url.queryParameters['page']!);
        if (failOnce) {
          failOnce = false;
          return jsonResponse({'message': 'offline'}, 503);
        }
        return page(
          [
            {...movie(number), 'adult': number <= 8},
          ],
          number: number,
          total: 9,
        );
      };
      final failed = await f.provider.load(kind: trendingKind);
      expect(failed.retryable, isTrue);
      expect(failed.nextOffset, 0);
      final retry = await f.provider.load(
        kind: trendingKind,
        offset: failed.nextOffset,
      );
      expect(retry.items, isEmpty);
      expect(retry.nextOffset, 0);
      expect(retry.hasMore, isTrue);
      expect(retry.endReason, 'scan_budget');
      expect(retry.retryable, isFalse);
      expect(f.pagesFor('/trending/movie/week'), [1, 1, 2, 3, 4, 5, 6, 7, 8]);
      final resumed = await f.provider.load(
        kind: trendingKind,
        offset: retry.nextOffset,
      );
      expect(keys(resumed), ['movie:9']);
      expect(resumed.nextOffset, 1);
      expect(resumed.hasMore, isFalse);
      expect(f.pagesFor('/trending/movie/week'), [
        1,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
        9,
      ]);
    },
  );

  test(
    'scan budget yields retained items without imposing a visible-item hardcap',
    () async {
      final f = Fixture();
      f.route = (r) {
        final number = int.parse(r.url.queryParameters['page']!);
        return page([movie(number)], number: number, total: 20);
      };
      final first = await f.provider.load(kind: trendingKind, pageSize: 30);
      expect(keys(first), [
        'movie:1',
        'movie:2',
        'movie:3',
        'movie:4',
        'movie:5',
        'movie:6',
        'movie:7',
        'movie:8',
      ]);
      expect(first.nextOffset, 8);
      expect(first.hasMore, isTrue);
      expect(first.endReason, 'scan_budget');
      expect(first.retryable, isFalse);
      final second = await f.provider.load(
        kind: trendingKind,
        offset: first.nextOffset,
        pageSize: 30,
      );
      expect(keys(second), [
        'movie:9',
        'movie:10',
        'movie:11',
        'movie:12',
        'movie:13',
        'movie:14',
        'movie:15',
        'movie:16',
      ]);
      expect(second.nextOffset, 16);
      expect(second.hasMore, isTrue);
      expect(second.endReason, 'scan_budget');
      final third = await f.provider.load(
        kind: trendingKind,
        offset: second.nextOffset,
        pageSize: 30,
      );
      expect(keys(third), ['movie:17', 'movie:18', 'movie:19', 'movie:20']);
      expect(third.nextOffset, 20);
      expect(third.hasMore, isFalse);
      expect(third.endReason, 'exhausted');
      expect(
        f.pagesFor('/trending/movie/week'),
        List.generate(20, (i) => i + 1),
      );
    },
  );

  test(
    'close drops a pending account batch when HTTP cannot be cancelled',
    () async {
      final f = Fixture();
      await f.connect();
      final started = Completer<void>();
      final responses = <Completer<http.Response>>[];
      f.route = (r) {
        final response = Completer<http.Response>();
        responses.add(response);
        if (responses.length == 2) started.complete();
        return response.future;
      };
      final pending = f.provider.load(kind: accountKind);
      await started.future;
      f.provider.close();
      responses[0].complete(page([movie(1)]));
      responses[1].complete(page([tv(1)]));
      final result = await pending;
      expect(result.items, isEmpty);
      expect(result.hasMore, isFalse);
      expect(result.retryable, isFalse);
    },
  );

  test(
    'typed TV and movie trends keep independent cursors and numeric identities',
    () async {
      final f = Fixture();
      f.route = (r) {
        final number = int.parse(r.url.queryParameters['page']!);
        final isTv = r.url.path.endsWith('/trending/tv/week');
        return page(
          [isTv ? tv(number) : movie(number)],
          number: number,
          total: 2,
        );
      };
      final movieFirst = await f.provider.load(kind: trendingKind, pageSize: 1);
      final tvFirst = await f.provider.load(kind: trendingTvKind, pageSize: 1);
      expect(keys(movieFirst), ['movie:1']);
      expect(keys(tvFirst), ['tv:1']);
      expect(movieFirst.nextOffset, 1);
      expect(tvFirst.nextOffset, 1);
      final tvLast = await f.provider.load(
        kind: trendingTvKind,
        offset: tvFirst.nextOffset,
        pageSize: 1,
      );
      final movieLast = await f.provider.load(
        kind: trendingKind,
        offset: movieFirst.nextOffset,
        pageSize: 1,
      );
      expect(keys(tvLast), ['tv:2']);
      expect(keys(movieLast), ['movie:2']);
      expect(tvLast.hasMore, isFalse);
      expect(movieLast.hasMore, isFalse);
      expect(f.pagesFor('/trending/tv/week'), [1, 2]);
      expect(f.pagesFor('/trending/movie/week'), [1, 2]);
      expect(f.feeds.length, 4);
    },
  );

  test(
    'a TV scan budget and retry do not spend or advance the movie cursor',
    () async {
      final f = Fixture();
      var failOnce = true;
      f.route = (r) {
        if (r.url.path.endsWith('/trending/movie/week')) {
          return page([movie(99)]);
        }
        final number = int.parse(r.url.queryParameters['page']!);
        if (failOnce) {
          failOnce = false;
          return jsonResponse({'message': 'offline'}, 503);
        }
        return page(
          [
            {...tv(number), 'adult': number <= 8},
          ],
          number: number,
          total: 9,
        );
      };
      expect((await f.provider.load(kind: trendingTvKind)).retryable, isTrue);
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:99']);
      final budget = await f.provider.load(kind: trendingTvKind);
      expect(budget.items, isEmpty);
      expect(budget.nextOffset, 0);
      expect(budget.endReason, 'scan_budget');
      expect(budget.hasMore, isTrue);
      expect(budget.retryable, isFalse);
      expect(f.pagesFor('/trending/tv/week'), [1, 1, 2, 3, 4, 5, 6, 7, 8]);
      expect(
        keys(
          await f.provider.load(
            kind: trendingTvKind,
            offset: budget.nextOffset,
          ),
        ),
        ['tv:9'],
      );
      expect(keys(await f.provider.load(kind: trendingKind)), ['movie:99']);
      expect(f.pagesFor('/trending/movie/week'), [1]);
    },
  );

  test('personal without supplied seeds makes no network request', () async {
    final f = Fixture();
    final result = await f.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      offset: 5,
    );
    expect(result.items, isEmpty);
    expect(result.nextOffset, 5);
    expect(result.hasMore, isFalse);
    expect(result.retryable, isFalse);
    expect(f.feeds, isEmpty);
  });

  test('personal delegates the first four seeds with legacy ranking, reasons and visible paging', () async {
    final f = Fixture();
    f.history = [
      seed(1),
      seed(2, type: TmdbMediaType.tv),
      seed(3),
      seed(4, type: TmdbMediaType.tv),
      seed(5),
    ];
    f.route = (r) => switch (r.url.path) {
      '/3/movie/1' => seedDetail(
        1,
        [
          movie(101, 'Anchor'),
          movie(102, 'Blocked current'),
          movie(1, 'Alias current'),
        ],
        similar: [movie(103, 'Similar anchor')],
      ),
      '/3/tv/2' => seedDetail(2, [
        tv(201, 'History TV'),
        tv(202, 'Blocked history'),
        tv(2, 'Alias watched'),
      ]),
      '/3/movie/3' => seedDetail(3, [movie(301, 'History movie')]),
      '/3/tv/4' => seedDetail(4, [tv(401, 'Older TV')]),
      _ => page([]),
    };
    const blocked = {'blockedcurrent', 'blockedhistory'};
    final first = await f.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      pageSize: 3,
      blockedTitles: blocked,
    );
    expect(keys(first), ['tv:201', 'movie:301', 'tv:401']);
    expect(first.items.map((e) => e.reason), [
      '因为你看过《Watched 2》',
      '因为你看过《Watched 3》',
      '因为你看过《Watched 4》',
    ]);
    expect(first.nextOffset, 3);
    expect(first.hasMore, isTrue);
    expect(f.feeds.map((r) => r.url.path), [
      '/3/movie/1',
      '/3/tv/2',
      '/3/movie/3',
      '/3/tv/4',
    ]);
    expect(
      f.feeds.every(
        (r) => r.url.queryParameters['append_to_response']!.contains('credits'),
      ),
      isTrue,
    );
    final second = await f.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      offset: first.nextOffset,
      pageSize: 2,
      blockedTitles: blocked,
    );
    expect(keys(second), ['movie:101', 'movie:103']);
    expect(second.items.every((e) => e.reason == '与《Watched 1》相关'), isTrue);
    expect(second.nextOffset, 5);
    final legacy = TmdbRecommendationService(f.tmdb, clock: () => f.now);
    addTearDown(legacy.close);
    final legacyFirst = await legacy.personal(
      current: f.history.first,
      history: f.history.skip(1).take(3).toList(),
      pageSize: 3,
      blockedTitles: blocked,
    );
    final legacySecond = await legacy.personal(
      current: f.history.first,
      history: f.history.skip(1).take(3).toList(),
      offset: legacyFirst.nextOffset,
      pageSize: 2,
      blockedTitles: blocked,
    );
    expect(pageSnapshot(first), pageSnapshot(legacyFirst));
    expect(pageSnapshot(second), pageSnapshot(legacySecond));
    expect(
      f.feeds.any(
        (r) =>
            r.url.path.contains('/account/') ||
            r.url.path.contains('/trending/') ||
            r.url.path == '/3/movie/5',
      ),
      isFalse,
    );
  });

  test('personal feedback is reversible and equivalent seed objects or fifth seed changes keep the pool', () async {
    final f = Fixture();
    f.history = [seed(1), seed(2), seed(3), seed(4), seed(5)];
    f.route = (r) {
      final match = RegExp(r'^/3/movie/([0-9]+)$').firstMatch(r.url.path);
      if (match == null) return page([]);
      final id = int.parse(match[1]!);
      return seedDetail(id, [movie(id * 100, 'Candidate $id')]);
    };
    final first = await f.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      pageSize: 4,
      blockedTitles: {'candidate2'},
    );
    expect(keys(first), ['movie:300', 'movie:400', 'movie:100']);
    final count = f.feeds.length;
    f.history = [seed(1), seed(2), seed(3), seed(4), seed(6)];
    final restored = await f.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      pageSize: 4,
    );
    expect(keys(restored), [
      'movie:200',
      'movie:300',
      'movie:400',
      'movie:100',
    ]);
    expect(f.feeds.length, count);
  });

  test('personal preserves the legacy seven-day disk cache and stale-offline fallback', () async {
    final directory = Directory.systemTemp.createTempSync(
      'home_personal_cache_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final initial = Fixture(cacheDirectory: directory);
    initial.history = [seed(1)];
    initial.route = (r) => seedDetail(1, [movie(101, 'Original')]);
    final first = await initial.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      pageSize: 1,
    );
    expect(keys(first), ['movie:101']);
    expect(
      directory.listSync().whereType<File>().single.path,
      contains('tmdb-recommendation-'),
    );
    initial.provider.close();
    final restored = Fixture(cacheDirectory: directory);
    restored.history = [seed(1)];
    restored.route = (r) => jsonResponse({'message': 'offline'}, 503);
    expect(
      pageSnapshot(
        await restored.provider.load(
          kind: TmdbHomeRecommendationKind.personal,
          pageSize: 1,
        ),
      ),
      pageSnapshot(first),
    );
    expect(restored.feeds, isEmpty);
    restored.now = restored.now.add(const Duration(days: 8));
    final stale = await restored.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      pageSize: 1,
    );
    expect(stale.items.single.item.title, 'Original');
    expect(stale.retryable, isFalse);
    expect(restored.feeds, isNotEmpty);
  });

  final historyChanges = <String, RecommendationSeed>{
    'title': const RecommendationSeed(
      title: 'Changed',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
    ),
    'year': const RecommendationSeed(
      title: 'Watched 1',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
      year: '2025',
    ),
    'type': const RecommendationSeed(
      title: 'Watched 1',
      tmdbId: 1,
      mediaType: TmdbMediaType.tv,
    ),
    'id': const RecommendationSeed(
      title: 'Watched 1',
      tmdbId: 2,
      mediaType: TmdbMediaType.movie,
    ),
    'audio': const RecommendationSeed(
      title: 'Watched 1',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
      isAudio: true,
    ),
    'short drama': const RecommendationSeed(
      title: 'Watched 1',
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
      isShortDrama: true,
    ),
  };
  for (final change in historyChanges.entries) {
    test(
      'personal rejects a late response after semantic ${change.key} history change',
      () async {
        final f = Fixture();
        f.history = [seed(1)];
        final started = Completer<void>();
        final response = Completer<http.Response>();
        f.route = (r) {
          started.complete();
          return response.future;
        };
        final pending = f.provider.load(
          kind: TmdbHomeRecommendationKind.personal,
        );
        await started.future;
        f.history = [change.value];
        response.complete(seedDetail(1, [movie(101, 'Stale')]));
        final stale = await pending;
        expect(stale.items, isEmpty);
        expect(stale.hasMore, isFalse);
        expect(stale.retryable, isFalse);
        expect(stale.endReason, 'cancelled');
      },
    );
  }

  test('new personal history owns its lifetime while a previous request is pending', () async {
    final f = Fixture();
    f.history = [seed(1)];
    final started = Completer<void>();
    final response = Completer<http.Response>();
    f.route = (r) {
      if (r.url.path == '/3/movie/1') {
        started.complete();
        return response.future;
      }
      return seedDetail(2, [movie(202, 'Current')]);
    };
    final old = f.provider.load(kind: TmdbHomeRecommendationKind.personal);
    await started.future;
    f.history = [seed(2)];
    final current = await f.provider.load(
      kind: TmdbHomeRecommendationKind.personal,
      pageSize: 1,
    );
    expect(keys(current), ['movie:202']);
    expect((await old).items, isEmpty);
    response.complete(seedDetail(1, [movie(101, 'Stale')]));
    expect(
      keys(
        await f.provider.load(
          kind: TmdbHomeRecommendationKind.personal,
          pageSize: 1,
        ),
      ),
      ['movie:202'],
    );
    expect(f.feeds.map((r) => r.url.path), ['/3/movie/1', '/3/movie/2']);
  });

  test('closing personal cancels its owned legacy operation without closing shared TMDB or account', () async {
    final directory = Directory.systemTemp.createTempSync(
      'home_personal_close_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final f = Fixture(cacheDirectory: directory);
    await f.connect();
    f.history = [seed(1), seed(2)];
    final started = Completer<void>();
    final response = Completer<http.Response>();
    f.route = (r) {
      started.complete();
      return response.future;
    };
    final pending = f.provider.load(kind: TmdbHomeRecommendationKind.personal);
    await started.future;
    f.provider.close();
    f.provider.close();
    final closed = await pending;
    expect(closed.items, isEmpty);
    expect(closed.endReason, 'closed');
    response.complete(seedDetail(1, [movie(101)]));
    expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(
      (await f.provider.load(kind: TmdbHomeRecommendationKind.personal)).items,
      isEmpty,
    );
    expect(f.account.isConnected, isTrue);
    f.route = (r) => jsonResponse({'images': {}});
    expect((await f.tmdb.configuration())['images'], {});
    expect(
      f.feeds
          .where((r) => r.url.path != '/3/configuration')
          .map((r) => r.url.path),
      ['/3/movie/1'],
    );
  });

  test('account change drops pending personal but leaves both typed trend pools intact', () async {
    final f = Fixture();
    f.history = [seed(1)];
    final started = Completer<void>();
    final response = Completer<http.Response>();
    f.route = (r) {
      if (r.url.path == '/3/movie/1') {
        started.complete();
        return response.future;
      }
      return page([
        r.url.path.endsWith('/trending/tv/week') ? tv(99) : movie(99),
      ]);
    };
    expect(keys(await f.provider.load(kind: trendingKind)), ['movie:99']);
    expect(keys(await f.provider.load(kind: trendingTvKind)), ['tv:99']);
    final personal = f.provider.load(kind: TmdbHomeRecommendationKind.personal);
    await started.future;
    await f.connect();
    expect((await personal).items, isEmpty);
    response.complete(seedDetail(1, [movie(101)]));
    expect(keys(await f.provider.load(kind: trendingKind)), ['movie:99']);
    expect(keys(await f.provider.load(kind: trendingTvKind)), ['tv:99']);
    expect(f.pagesFor('/trending/movie/week'), [1]);
    expect(f.pagesFor('/trending/tv/week'), [1]);
  });

  for (final changed in [false, true]) {
    test(
      'personal auth completion preserves current failures and rejects stale history changed=$changed',
      () async {
        final f = Fixture();
        f.history = [seed(1)];
        final started = Completer<void>();
        final response = Completer<http.Response>();
        f.route = (r) {
          started.complete();
          return response.future;
        };
        final pending = f.provider.load(
          kind: TmdbHomeRecommendationKind.personal,
        );
        await started.future;
        if (changed) f.history = [];
        response.complete(jsonResponse({'message': 'offline'}, 401));
        if (changed) {
          final stale = await pending;
          expect(stale.items, isEmpty);
          expect(stale.endReason, 'cancelled');
          expect(stale.retryable, isFalse);
        } else {
          await expectLater(pending, throwsA(isA<TmdbAuthException>()));
        }
      },
    );
  }
}
