import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/home_cards.dart';
import 'package:webhtv_pc/ui/home_page.dart';

RecommendationEntry entry(int id, TmdbMediaType type, String title) =>
    RecommendationEntry(
      item: TmdbItem(tmdbId: id, mediaType: type, title: title),
      source: RecommendationSource.tmdb,
    );

class _Provider implements TmdbHomeRecommendationProvider {
  final calls = <TmdbHomeRecommendationKind>[];
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) async {
    calls.add(kind);
    return RecommendationPage(
      items: switch (kind) {
        TmdbHomeRecommendationKind.account => [],
        TmdbHomeRecommendationKind.personal => [
          entry(11, TmdbMediaType.movie, 'local-personal'),
        ],
        TmdbHomeRecommendationKind.trendingTv => [
          entry(21, TmdbMediaType.tv, 'tv-trend'),
        ],
        TmdbHomeRecommendationKind.trending => [
          entry(31, TmdbMediaType.movie, 'movie-trend'),
        ],
      },
    );
  }

  @override
  void close() {}
}

class _State extends AppState {
  _State(
    Directory dir,
    TmdbAccountService account,
    _Provider provider,
    this.dependencies,
  ) : super(
        paths: AppPaths.resolve(
          overrides: {
            'config': dir.path,
            'data': dir.path,
            'cache': dir.path,
            'state': dir.path,
          },
        ),
        tmdbAccount: account,
        tmdbHomeRecommendations: provider,
        warmAutoRoutes: false,
        externalPlayerDetector: () => [],
        tmdbService: TmdbService(
          config: () => const TmdbConfig(enabled: false),
          client: MockClient((_) async => http.Response('{}', 200)),
        ),
      );
  final DetailRecommendationDependencies dependencies;
  @override
  TmdbConfig get tmdbConfig => const TmdbConfig(apiKey: 'application-key');
  @override
  List<Following> get followings => [];
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) => [
    PlaybackHistory(
      id: 1,
      siteKey: 'site',
      vodId: 'watched',
      vodName: 'watched',
      flag: 'line',
      episodeName: 'one',
      episodeId: 'one',
      positionMs: 100,
      durationMs: 100,
      updatedAt: 1,
      completed: true,
    ),
  ];
  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      dependencies;
  @override
  bool get aiReady => false;
  @override
  bool get externalMetaEnabled => false;
  @override
  Future<List<SearchSuggestItem>> searchHotRank(
    HotRankCategory category,
  ) async => [
    SearchSuggestItem(
      title: category == HotRankCategory.series
          ? 'hot-tv'
          : category == HotRankCategory.movie
          ? 'hot-movie'
          : 'hot-variety',
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late TmdbAccountService account;
  late _Provider provider;
  late _State state;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('home-v2-integration-');
    provider = _Provider();
    account = TmdbAccountService(
      config: () => const TmdbConfig(accessToken: 'app-read-token'),
      client: MockClient(
        (r) async => http.Response(
          r.url.path.endsWith('/request_token')
              ? '{"request_token":"request"}'
              : '{"account_id":"account-a","access_token":"user-token"}',
          200,
        ),
      ),
    );
    final dependencies = DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {
        RecommendationRow.douban: (_) async => RecommendationPage(
          items: [entry(41, TmdbMediaType.movie, 'douban')],
        ),
      },
    );
    state = _State(dir, account, provider, dependencies);
  });
  tearDown(() {
    state.dispose();
    dir.deleteSync(recursive: true);
  });
  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomePage(
            state: state,
            onOpenBrowse: () {},
            onOpenHistory: () {},
            onOpenFollowing: () {},
            onImportConfig: () {},
            onSearch: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'anonymous homepage uses original personal recommendation rather than hiding TMDB',
    (tester) async {
      await pump(tester);
      final projection = state.homeHeroSession.project(headerRules: []);
      final row = projection.rails.firstWhere(
        (r) => r.kind == HomeRailKind.recommendTmdb,
      );
      expect(row.title, '个性推荐 · TMDB');
      expect(row.items.single.title, 'local-personal');
      expect(
        provider.calls,
        isNot(contains(TmdbHomeRecommendationKind.account)),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'logged-in zero-result account shows original TMDB personal recommendations',
    (tester) async {
      await account.beginAuthorization();
      await account.completeAuthorization();
      await pump(tester);
      expect(
        state.homeHeroSession.tmdbHome
            .row(TmdbHomeRecommendationKind.account)
            .hasLoaded,
        isTrue,
      );
      await tester.drag(
        find.byKey(const ValueKey('home-scroll')),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-tmdb-account-empty')),
        findsNothing,
      );
      expect(provider.calls, contains(TmdbHomeRecommendationKind.personal));
      final row = state.homeHeroSession
          .project(headerRules: [])
          .rails
          .firstWhere((r) => r.kind == HomeRailKind.recommendTmdb);
      expect(row.title, '个性推荐 · TMDB');
      expect(row.items.single.title, 'local-personal');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'AI slot follows Douban and TV/movie trends immediately precede existing hot TV',
    (tester) async {
      await pump(tester);
      final scroll = tester.widget<CustomScrollView>(
        find.byKey(const ValueKey('home-scroll')),
      );
      final names = <String>[];
      for (final sliver in scroll.slivers) {
        if (sliver is SliverToBoxAdapter) {
          final child = sliver.child;
          if (child is HomeRailView) names.add(child.rail.kind.name);
          if (child?.key == const ValueKey('home-ai-recommendations')) {
            names.add('ai');
          }
        }
      }
      expect(names, [
        'ai',
        'recommendDouban',
        'recommendTmdb',
        'hotTv',
        'trendingTmdbTv',
        'hotMovie',
        'trendingTmdb',
        'hotVariety',
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
