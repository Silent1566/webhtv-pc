import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/state/tmdb_home_recommendation_state.dart';

class _Provider implements TmdbHomeRecommendationProvider {
  final calls = <TmdbHomeRecommendationKind>[];
  Future<RecommendationPage> Function(TmdbHomeRecommendationKind, int)?
  response;
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) {
    calls.add(kind);
    return response?.call(kind, offset) ??
        Future.value(
          RecommendationPage(
            items: [
              RecommendationEntry(
                item: TmdbItem(
                  tmdbId: 77,
                  mediaType: TmdbMediaType.movie,
                  title: 'candidate',
                ),
                source: RecommendationSource.tmdb,
              ),
            ],
            nextOffset: 1,
          ),
        );
  }

  @override
  void close() {}
}

void main() {
  const config = TmdbConfig(apiKey: 'app-key', accessToken: 'app-read-token');
  late TmdbAccountService account;
  late TmdbHomeRecommendationState state;
  late _Provider provider;
  late List<RecommendationSeed> history;
  final diagnostics = <String>[];
  setUp(() {
    history = [
      const RecommendationSeed(
        title: 'watched',
        tmdbId: 10,
        mediaType: TmdbMediaType.tv,
      ),
    ];
    diagnostics.clear();
    provider = _Provider();
    account = TmdbAccountService(
      config: () => config,
      client: MockClient(
        (r) async => http.Response(
          r.url.path.endsWith('/request_token')
              ? '{"request_token":"request"}'
              : '{"account_id":"account-a","access_token":"user-token"}',
          200,
        ),
      ),
    );
    state = TmdbHomeRecommendationState(
      provider: provider,
      account: account,
      config: () => config,
      history: () => history,
      diagnostic: diagnostics.add,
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

  test('anonymous users select original personal TMDB recommendations and independent TV/movie trends', () async {
    await state.refresh();
    expect(state.recommendationKind, TmdbHomeRecommendationKind.personal);
    expect(provider.calls, [
      TmdbHomeRecommendationKind.personal,
      TmdbHomeRecommendationKind.trendingTv,
      TmdbHomeRecommendationKind.trending,
    ]);
    expect(
      state.row(TmdbHomeRecommendationKind.personal).items.single.key,
      'movie:77',
    );
    expect(state.row(TmdbHomeRecommendationKind.account).items, isEmpty);
  });
  test('authorized empty account is loaded and falls back to original personal recommendations', () async {
    await connect();
    provider.response = (_, _) async => const RecommendationPage();
    await state.refresh();
    expect(state.recommendationKind, TmdbHomeRecommendationKind.personal);
    expect(state.row(TmdbHomeRecommendationKind.account).hasLoaded, isTrue);
    expect(state.row(TmdbHomeRecommendationKind.account).items, isEmpty);
    expect(
      provider.calls,
      contains(TmdbHomeRecommendationKind.personal),
    );
    expect(diagnostics.join(' '), isNot(contains('user-token')));
    expect(diagnostics.join(' '), contains('account'));
  });
  test('login clears personal data and rejects its late result without restarting trends', () async {
    final personal = Completer<RecommendationPage>();
    provider.response = (kind, _) => kind == TmdbHomeRecommendationKind.personal
        ? personal.future
        : Future.value(kind == TmdbHomeRecommendationKind.account
            ? const RecommendationPage(items: [RecommendationEntry(
                item: TmdbItem(tmdbId: 80, mediaType: TmdbMediaType.movie, title: 'valid-account'),
                source: RecommendationSource.tmdb)])
            : const RecommendationPage());
    final refreshing = state.refresh();
    await connect();
    personal.complete(
      RecommendationPage(
        items: [
          RecommendationEntry(
            item: TmdbItem(
              tmdbId: 99,
              mediaType: TmdbMediaType.movie,
              title: 'old-personal',
            ),
            source: RecommendationSource.tmdb,
          ),
        ],
      ),
    );
    await refreshing;
    await Future<void>.delayed(Duration.zero);
    expect(state.row(TmdbHomeRecommendationKind.personal).items, isEmpty);
    expect(state.recommendationKind, TmdbHomeRecommendationKind.account);
    expect(
      provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.trendingTv)
          .length,
      1,
    );
    expect(
      provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.trending)
          .length,
      1,
    );
  });
  test(
    'logout immediately restores personal mode while preserving loaded trends',
    () async {
      await connect();
      await state.refresh();
      final trendCalls = provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.trending)
          .length;
      await account.disconnect();
      await Future<void>.delayed(Duration.zero);
      expect(state.recommendationKind, TmdbHomeRecommendationKind.personal);
      expect(state.row(TmdbHomeRecommendationKind.account).items, isEmpty);
      expect(state.row(TmdbHomeRecommendationKind.personal).items, isNotEmpty);
      expect(
        provider.calls
            .where((k) => k == TmdbHomeRecommendationKind.trending)
            .length,
        trendCalls,
      );
    },
  );
  test('changing local history refreshes personal mode only and does not refresh logged-in account data', () async {
    await state.refresh();
    history = [
      const RecommendationSeed(
        title: 'new-show',
        tmdbId: 20,
        mediaType: TmdbMediaType.tv,
      ),
    ];
    await state.refresh();
    expect(
      provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.personal)
          .length,
      2,
    );
    expect(
      provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.trendingTv)
          .length,
      1,
    );
    await connect();
    await Future<void>.delayed(Duration.zero);
    final count = provider.calls.length;
    history = [
      const RecommendationSeed(
        title: 'another',
        tmdbId: 30,
        mediaType: TmdbMediaType.movie,
      ),
    ];
    await state.refresh();
    expect(provider.calls.length, count);
  });
  test(
    'unchanged semantic history does not request recommendations again',
    () async {
      await state.refresh();
      final count = provider.calls.length;
      history = [
        const RecommendationSeed(
          title: 'watched',
          tmdbId: 10,
          mediaType: TmdbMediaType.tv,
        ),
      ];
      await state.refresh();
      expect(provider.calls.length, count);
    },
  );
}
