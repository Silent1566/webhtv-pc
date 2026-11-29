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

RecommendationPage personalPage() => const RecommendationPage(
  items: [
    RecommendationEntry(
      item: TmdbItem(
        tmdbId: 10,
        mediaType: TmdbMediaType.movie,
        title: 'legacy-personal',
      ),
      source: RecommendationSource.tmdb,
    ),
  ],
);

class _Provider implements TmdbHomeRecommendationProvider {
  final calls = <TmdbHomeRecommendationKind>[];
  Future<RecommendationPage> Function(TmdbHomeRecommendationKind)? response;
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) {
    calls.add(kind);
    return response?.call(kind) ??
        Future.value(
          kind == TmdbHomeRecommendationKind.personal
              ? personalPage()
              : const RecommendationPage(),
        );
  }

  @override
  void close() {}
}

void main() {
  const config = TmdbConfig(apiKey: 'app-key', accessToken: 'app-read-token');
  late _Provider provider;
  late TmdbAccountService account;
  late TmdbHomeRecommendationState state;
  setUp(() async {
    provider = _Provider();
    account = TmdbAccountService(
      config: () => config,
      client: MockClient(
        (r) async => http.Response(
          r.url.path.endsWith('/request_token')
              ? '{"request_token":"r"}'
              : '{"account_id":"a","access_token":"u"}',
          200,
        ),
      ),
    );
    await account.beginAuthorization();
    await account.completeAuthorization();
    state = TmdbHomeRecommendationState(
      provider: provider,
      account: account,
      config: () => config,
      history: () => [
        const RecommendationSeed(
          title: 'history',
          tmdbId: 5,
          mediaType: TmdbMediaType.tv,
        ),
      ],
    );
  });
  tearDown(() {
    state.dispose();
    account.dispose();
  });
  test('successful empty account loads and displays original personal recommendations', () async {
    await state.refresh();
    expect(state.recommendationKind, TmdbHomeRecommendationKind.personal);
    expect(
      state.row(TmdbHomeRecommendationKind.personal).items.single.item.title,
      'legacy-personal',
    );
    expect(
      provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.account)
          .length,
      1,
    );
    expect(
      provider.calls
          .where((k) => k == TmdbHomeRecommendationKind.personal)
          .length,
      1,
    );
  });
  test(
    'pending account does not claim empty before its first response arrives',
    () async {
      final gate = Completer<RecommendationPage>();
      provider.response = (kind) => kind == TmdbHomeRecommendationKind.account
          ? gate.future
          : Future.value(personalPage());
      final loading = state.refresh();
      expect(state.recommendationKind, TmdbHomeRecommendationKind.account);
      expect(
        provider.calls,
        isNot(contains(TmdbHomeRecommendationKind.personal)),
      );
      gate.complete(const RecommendationPage());
      await loading;
      expect(state.recommendationKind, TmdbHomeRecommendationKind.personal);
    },
  );
  test(
    'account revalidation restores account content',
    () async {
      await state.refresh();
      provider.response = (kind) async =>
          kind == TmdbHomeRecommendationKind.account
          ? const RecommendationPage(
              items: [
                RecommendationEntry(
                  item: TmdbItem(
                    tmdbId: 20,
                    mediaType: TmdbMediaType.tv,
                    title: 'account-content',
                  ),
                  source: RecommendationSource.tmdb,
                ),
              ],
            )
          : personalPage();
      await state.refresh(force: true);
      expect(state.recommendationKind, TmdbHomeRecommendationKind.account);
      expect(
        state.row(TmdbHomeRecommendationKind.account).items.single.item.title,
        'account-content',
      );
    },
  );
  test(
    'an account request error is not mistaken for a successful empty response',
    () async {
      provider.response = (kind) async {
        if (kind == TmdbHomeRecommendationKind.account) {
          throw StateError('offline');
        }
        return const RecommendationPage();
      };
      await state.refresh();
      expect(state.recommendationKind, TmdbHomeRecommendationKind.account);
      expect(state.row(TmdbHomeRecommendationKind.account).error, isNotNull);
      expect(
        provider.calls,
        isNot(contains(TmdbHomeRecommendationKind.personal)),
      );
    },
  );
}
