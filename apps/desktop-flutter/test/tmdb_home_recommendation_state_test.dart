import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/state/tmdb_home_recommendation_state.dart';

class _Provider implements TmdbHomeRecommendationProvider {
  final calls = <TmdbHomeRecommendationKind>[];
  Future<RecommendationPage> Function(TmdbHomeRecommendationKind, int)? respond;
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) {
    if (kind == TmdbHomeRecommendationKind.trendingTv) {
      return Future.value(const RecommendationPage());
    }
    calls.add(kind);
    return respond?.call(kind, offset) ??
        Future.value(const RecommendationPage());
  }

  @override
  void close() {}
}

RecommendationEntry item(int id, [TmdbMediaType type = TmdbMediaType.movie]) =>
    RecommendationEntry(
      item: TmdbItem(
        tmdbId: id,
        mediaType: type,
        title: [type.name, id].join('-'),
      ),
      source: RecommendationSource.tmdb,
    );

void main() {
  const config = TmdbConfig(
    apiKey: 'application-key',
    accessToken: 'application-token',
  );
  late TmdbAccountService account;
  late _Provider provider;
  late TmdbHomeRecommendationState state;
  final blocked = <String>{};
  setUp(() {
    blocked.clear();
    provider = _Provider();
    account = TmdbAccountService(
      config: () => config,
      client: MockClient(
        (r) async => http.Response(
          r.url.path.endsWith('/request_token')
              ? '{"request_token":"request-value"}'
              : '{"account_id":"account-a","access_token":"user-token"}',
          200,
        ),
      ),
    );
    state = TmdbHomeRecommendationState(
      provider: provider,
      account: account,
      config: () => config,
      blockedTitles: () => blocked,
    );
  });
  tearDown(() {
    state.dispose();
    account.dispose();
  });
  Future<void> connect() async {
    await account.beginAuthorization();
    await account.completeAuthorization();
  }

  test('cold start loads trending with no history and does not request account data', () async {
    provider.respond = (_, _) async =>
        RecommendationPage(items: [item(1), item(2, TmdbMediaType.tv)]);
    await state.refresh();
    expect(provider.calls, [TmdbHomeRecommendationKind.trending]);
    expect(
      state.row(TmdbHomeRecommendationKind.trending).items.map((e) => e.key),
      ['movie:1', 'tv:2'],
    );
    expect(state.row(TmdbHomeRecommendationKind.account).items, isEmpty);
  });
  test('connected account and trending rows finish independently', () async {
    await connect();
    final trend = Completer<RecommendationPage>();
    provider.respond = (kind, _) => kind == TmdbHomeRecommendationKind.trending
        ? trend.future
        : Future.value(RecommendationPage(items: [item(3, TmdbMediaType.tv)]));
    final loading = state.refresh();
    await Future<void>.delayed(Duration.zero);
    expect(
      state.row(TmdbHomeRecommendationKind.account).items.single.key,
      'tv:3',
    );
    expect(state.row(TmdbHomeRecommendationKind.account).loading, isFalse);
    expect(state.row(TmdbHomeRecommendationKind.trending).loading, isTrue);
    trend.complete(RecommendationPage(items: [item(4)]));
    await loading;
    expect(
      state.row(TmdbHomeRecommendationKind.trending).items.single.key,
      'movie:4',
    );
  });
  test(
    'logout removes account items immediately and discards a late page',
    () async {
      await connect();
      final pending = Completer<RecommendationPage>();
      provider.respond = (kind, offset) {
        if (kind == TmdbHomeRecommendationKind.trending) {
          return Future.value(RecommendationPage(items: [item(8)]));
        }
        if (offset > 0) return pending.future;
        return Future.value(
          RecommendationPage(
            items: List.generate(12, (i) => item(100 + i)),
            nextOffset: 12,
            hasMore: true,
          ),
        );
      };
      await state.refresh();
      final more = state.loadMore(TmdbHomeRecommendationKind.account);
      await account.disconnect();
      expect(state.row(TmdbHomeRecommendationKind.account).items, isEmpty);
      pending.complete(RecommendationPage(items: [item(6)], nextOffset: 2));
      await more;
      expect(state.row(TmdbHomeRecommendationKind.account).items, isEmpty);
      expect(
        state.row(TmdbHomeRecommendationKind.trending).items.single.key,
        'movie:8',
      );
    },
  );
  test('one row failure does not discard the other row', () async {
    await connect();
    provider.respond = (kind, _) async {
      if (kind == TmdbHomeRecommendationKind.account) {
        throw StateError('network failure');
      }
      return RecommendationPage(items: [item(7)]);
    };
    await state.refresh();
    expect(state.row(TmdbHomeRecommendationKind.account).error, isNotNull);
    expect(state.row(TmdbHomeRecommendationKind.trending).error, isNull);
    expect(
      state.row(TmdbHomeRecommendationKind.trending).items.single.key,
      'movie:7',
    );
  });
  test(
    'filters hide candidates and paging continues past filtered data',
    () async {
      blocked.add('movie1');
      provider.respond = (_, offset) async => offset == 0
          ? RecommendationPage(items: [item(1)], nextOffset: 1, hasMore: true)
          : RecommendationPage(items: [item(2)], nextOffset: 2);
      await state.refresh();
      expect(
        state.row(TmdbHomeRecommendationKind.trending).items.single.key,
        'movie:2',
      );
      blocked.add('movie2');
      state.filtersChanged();
      expect(state.row(TmdbHomeRecommendationKind.trending).items, isEmpty);
    },
  );
  test('disabled TMDB settings do not start either row', () async {
    state.dispose();
    state = TmdbHomeRecommendationState(
      provider: provider,
      account: account,
      config: () => const TmdbConfig(enabled: false, apiKey: 'key'),
    );
    await state.refresh();
    expect(provider.calls, isEmpty);
  });
  test('an unfiltered short page stays a single request until horizontal paging asks for more', () async {
    provider.respond = (_, offset) async => RecommendationPage(
      items: [item(40 + offset)],
      nextOffset: offset + 1,
      hasMore: offset < 15,
    );
    await state.refresh();
    expect(provider.calls.length, 1);
    expect(state.row(TmdbHomeRecommendationKind.trending).items.length, 1);
    await state.loadMore(TmdbHomeRecommendationKind.trending);
    expect(provider.calls.length, 2);
  });

  test('scan-budget pause retains a zero cursor continuation without showing a network error', () async {
    var requests = 0;
    provider.respond = (_, _) async {
      requests++;
      return requests == 1
          ? const RecommendationPage(
              nextOffset: 0,
              hasMore: true,
              endReason: 'scan_budget',
            )
          : RecommendationPage(items: [item(99)], nextOffset: 1);
    };
    await state.refresh();
    final row = state.row(TmdbHomeRecommendationKind.trending);
    expect(row.hasMore, isTrue);
    expect(row.error, isNull);
    expect(requests, 1);
    await state.loadMore(TmdbHomeRecommendationKind.trending);
    expect(row.items.single.key, 'movie:99');
  });
  test('an empty first page with a forward cursor continues until a usable row exists', () async {
    provider.respond = (_, offset) async => offset == 0
        ? const RecommendationPage(nextOffset: 20, hasMore: true)
        : RecommendationPage(items: [item(71)], nextOffset: 40);
    await state.refresh();
    expect(
      state.row(TmdbHomeRecommendationKind.trending).items.single.key,
      'movie:71',
    );
    expect(provider.calls.length, 2);
  });
  test('a failed refresh retries after the one-minute backoff instead of waiting for the fresh-data TTL', () async {
    var now = DateTime.utc(2026, 11, 28);
    state.dispose();
    state = TmdbHomeRecommendationState(
      provider: provider,
      account: account,
      config: () => config,
      clock: () => now,
    );
    provider.respond = (_, _) async => throw StateError('offline');
    await state.refresh();
    now = now.add(const Duration(seconds: 30));
    await state.refresh();
    expect(provider.calls.length, 1);
    now = now.add(const Duration(minutes: 2));
    await state.refresh();
    expect(provider.calls.length, 2);
  });
  test('disabling TMDB clears rows and notifies listeners even when no replacement request starts', () async {
    var current = config;
    state.dispose();
    state = TmdbHomeRecommendationState(
      provider: provider,
      account: account,
      config: () => current,
    );
    provider.respond = (_, _) async => RecommendationPage(items: [item(72)]);
    await state.refresh();
    var notifications = 0;
    state.addListener(() => notifications++);
    current = const TmdbConfig(enabled: false, apiKey: 'application-key');
    await state.refresh();
    expect(state.row(TmdbHomeRecommendationKind.trending).items, isEmpty);
    expect(notifications, greaterThan(0));
  });

  test('an empty continuation yields with existing visible cards until the next deliberate advance', () async {
    provider.respond = (_, offset) async {
      if (offset == 0) {
        return RecommendationPage(
          items: [item(81), item(82)],
          nextOffset: 1,
          hasMore: true,
        );
      }
      if (offset == 1) {
        return const RecommendationPage(nextOffset: 2, hasMore: true);
      }
      return RecommendationPage(items: [item(83)], nextOffset: 3);
    };
    await state.refresh();
    await state.loadMore(TmdbHomeRecommendationKind.trending);
    expect(provider.calls.length, 2);
    expect(state.row(TmdbHomeRecommendationKind.trending).items.length, 2);
    await state.loadMore(TmdbHomeRecommendationKind.trending);
    expect(provider.calls.length, 3);
    expect(state.row(TmdbHomeRecommendationKind.trending).items.length, 3);
  });
}
