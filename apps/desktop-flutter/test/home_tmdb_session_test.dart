import 'support/test_fonts.dart';

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/state/home_hero_session.dart';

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
    if (kind == TmdbHomeRecommendationKind.trendingTv) {
      return const RecommendationPage(
        items: [
          RecommendationEntry(
            item: TmdbItem(
              tmdbId: 200,
              mediaType: TmdbMediaType.tv,
              title: 'tv-200',
            ),
            source: RecommendationSource.tmdb,
          ),
        ],
      );
    }
    if (kind == TmdbHomeRecommendationKind.trending) {
      return const RecommendationPage(
        items: [
          RecommendationEntry(
            item: TmdbItem(
              tmdbId: 200,
              mediaType: TmdbMediaType.movie,
              title: 'movie-200',
            ),
            source: RecommendationSource.tmdb,
          ),
        ],
      );
    }
    return const RecommendationPage(
      items: [
        RecommendationEntry(
          item: TmdbItem(
            tmdbId: 100,
            mediaType: TmdbMediaType.movie,
            title: 'movie-100',
          ),
          source: RecommendationSource.tmdb,
        ),
        RecommendationEntry(
          item: TmdbItem(
            tmdbId: 100,
            mediaType: TmdbMediaType.tv,
            title: 'tv-100',
          ),
          source: RecommendationSource.tmdb,
        ),
      ],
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
        searchSuggestService: SearchSuggestService(
          client: MockClient((_) async => http.Response('{}', 200)),
        ),
      );
  final DetailRecommendationDependencies dependencies;
  int homeProviderReads = 0;
  @override
  TmdbHomeRecommendationProvider get tmdbHomeRecommendations {
    homeProviderReads++;
    return super.tmdbHomeRecommendations;
  }

  @override
  TmdbConfig get tmdbConfig => const TmdbConfig(
    apiKey: 'application-key',
    accessToken: 'application-token',
  );
  @override
  List<Following> get followings => [];
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) =>
      [];
  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      dependencies;
  @override
  bool get externalMetaEnabled => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late TmdbAccountService account;
  late _Provider provider;
  late _State state;
  late HomeHeroSession session;
  var legacyCalls = 0;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('home-tmdb-session-');
    provider = _Provider();
    legacyCalls = 0;
    account = TmdbAccountService(
      config: () => const TmdbConfig(accessToken: 'application-token'),
      client: MockClient(
        (r) async => http.Response(
          r.url.path.endsWith('/request_token')
              ? '{"request_token":"request-value"}'
              : '{"account_id":"account-a","access_token":"user-token"}',
          200,
        ),
      ),
    );
    final dependencies = DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {
        RecommendationRow.tmdb: (_) async {
          legacyCalls++;
          return const RecommendationPage();
        },
        RecommendationRow.douban: (_) async => const RecommendationPage(),
      },
    );
    state = _State(dir, account, provider, dependencies);
    session = HomeHeroSession(state)..attach();
  });
  tearDown(() {
    session.dispose();
    state.dispose();
    dir.deleteSync(recursive: true);
  });
  test('API-key cold start actually projects trends without requesting legacy local TMDB recommendations', () async {
    session.project(headerRules: []);
    session.startBackgroundLoads();
    await session.tmdbHome.refresh();
    final projection = session.project(headerRules: []);
    expect(
      projection.rails
          .where((r) => r.kind == HomeRailKind.trendingTmdb)
          .single
          .items
          .length,
      1,
    );
    expect(
      projection.rails.any((r) => r.kind == HomeRailKind.recommendTmdb),
      isFalse,
    );
    expect(provider.calls, [
      TmdbHomeRecommendationKind.trendingTv,
      TmdbHomeRecommendationKind.trending,
    ]);
    expect(legacyCalls, 0);
  });
  test('authorized homepage has two mixed rows and logout removes only account data', () async {
    await account.beginAuthorization();
    await account.completeAuthorization();
    session.project(headerRules: []);
    await session.tmdbHome.refresh();
    var projection = session.project(headerRules: []);
    expect(
      projection.rails.map((r) => r.kind),
      containsAll([HomeRailKind.recommendTmdb, HomeRailKind.trendingTmdb]),
    );
    expect(
      projection.rails
          .firstWhere((r) => r.kind == HomeRailKind.recommendTmdb)
          .items
          .length,
      2,
    );
    await account.disconnect();
    projection = session.project(headerRules: []);
    expect(
      projection.rails.any((r) => r.kind == HomeRailKind.recommendTmdb),
      isFalse,
    );
    expect(
      projection.rails
          .firstWhere((r) => r.kind == HomeRailKind.trendingTmdb)
          .items
          .length,
      1,
    );
    expect(legacyCalls, 0);
  });
  test('reading home state repeatedly does not duplicate the session notification subscription', () async {
    final home = session.tmdbHome;
    await home.refresh();
    for (var i = 0; i < 10; i++) {
      expect(identical(home, session.tmdbHome), isTrue);
    }
    var notifications = 0;
    session.addListener(() => notifications++);
    home.filtersChanged();
    expect(notifications, 1);
  });

  testWidgets(
    'homepage visibly renders separate account and weekly-trending movie/TV rows',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      await tester.runAsync(() async {
        expectFontsAvailableOrSkip();
        await loadFixtureFonts(cjkFamily: 'FixtureCJK');
        await loadFixtureFonts(cjkFamily: 'Roboto');
      });
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await account.beginAuthorization();
      await account.completeAuthorization();
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark).copyWith(
            textTheme: buildAppTheme(Brightness.dark).textTheme
                .apply(fontFamily: 'FixtureCJK'),
            primaryTextTheme: buildAppTheme(Brightness.dark).primaryTextTheme
                .apply(fontFamily: 'FixtureCJK'),
          ),
          home: RepaintBoundary(
            key: capture,
            child: Scaffold(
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
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const ValueKey('home-scroll')),
        const Offset(0, -850),
      );
      await tester.pumpAndSettle();
      expect(find.text('我的推荐 · TMDB'), findsOneWidget);
      expect(find.text('热门剧集 · TMDB'), findsOneWidget);
      expect(find.text('热门电影 · TMDB'), findsOneWidget);
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = File('../../.local/home-v2-after.png');
        output.parent.createSync(recursive: true);
        output.writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  test(
    'a closed home session ignores late paging without initializing a provider',
    () async {
      session.dispose();
      await session.loadMoreRecommendations(RecommendationRow.tmdb);
      expect(state.homeProviderReads, 0);
      expect(provider.calls, isEmpty);
    },
  );
}
