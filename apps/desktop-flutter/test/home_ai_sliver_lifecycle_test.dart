import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/ai_config.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/ai_content/ai_content_completion.dart';
import 'package:webhtv_pc/services/ai_completion_client.dart';
import 'package:webhtv_pc/services/ai_integration.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/ai_content/ai_recommendation_section.dart';
import 'package:webhtv_pc/ui/home_page.dart';

RecommendationPage page(int id) => RecommendationPage(
  items: [
    RecommendationEntry(
      item: TmdbItem(tmdbId: id, mediaType: TmdbMediaType.movie, title: 'rail'),
      source: RecommendationSource.tmdb,
    ),
  ],
);

class _Provider implements TmdbHomeRecommendationProvider {
  _Provider(this.delayed, this.gate);
  final bool delayed;
  final Completer<RecommendationPage> gate;
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) async {
    if (kind == TmdbHomeRecommendationKind.personal) {
      return delayed ? gate.future : page(11);
    }
    return page(kind == TmdbHomeRecommendationKind.trendingTv ? 21 : 31);
  }

  @override
  void close() {}
}

class _State extends AppState {
  _State(AppPaths paths, _Provider provider, this.dependencies)
    : super(
        paths: paths,
        warmAutoRoutes: false,
        externalPlayerDetector: () => [],
        tmdbHomeRecommendations: provider,
        tmdbService: TmdbService(
          config: () => const TmdbConfig(enabled: false),
          client: MockClient((_) async => http.Response('{}', 200)),
        ),
      );
  final DetailRecommendationDependencies dependencies;
  final pending = <Completer<AiCompletionResult>>[];
  int completions = 0;
  late final completion = AiContentCompletion(
    complete:
        ({
          required AiConfig config,
          required String prompt,
          Duration timeout = Duration.zero,
        }) async {
          completions++;
          final gate = Completer<AiCompletionResult>();
          pending.add(gate);
          return gate.future;
        },
  );
  AiIntegration? _integration;
  @override
  AiIntegration get aiIntegration => _integration ??= AiIntegration(
    paths: paths,
    config: () => aiConfig,
    titleEnabled: () => false,
    log: log,
    completion: completion,
    watched: recommendationDependencies.watched,
    enricher: (items) async => List.filled(items.length, null),
  );
  @override
  AiConfig get aiConfig => const AiConfig(
    enabled: true,
    endpoint: 'https://example.test/v1',
    apiKey: 'fixture-key',
    model: 'fixture-model',
  );
  @override
  TmdbConfig get tmdbConfig => const TmdbConfig(apiKey: 'fixture-key');
  @override
  List<Following> get followings => [];
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) => [
    PlaybackHistory(
      id: 1,
      siteKey: 'site',
      vodId: 'history',
      vodName: 'history',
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
  bool get externalMetaEnabled => false;
  @override
  Future<List<SearchSuggestItem>> searchHotRank(
    HotRankCategory category,
  ) async => [];
  @override
  void dispose() {
    for (final gate in pending) {
      if (!gate.isCompleted) {
        gate.complete(
          const AiCompletionResult(
            ok: false,
            text: '',
            statusCode: 500,
            message: 'test cleanup',
          ),
        );
      }
    }
    completion.close();
    super.dispose();
  }
}

Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (!predicate() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  await tester.pump();
  expect(predicate(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final delayedPersonal in [true, false]) {
    testWidgets(
      'unchanged pending AI survives delayed ${delayedPersonal ? 'personal' : 'Douban'} rail insertion',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('home-ai-sliver-');
        final gate = Completer<RecommendationPage>();
        final dependencies = DetailRecommendationDependencies(
          feedback: RecommendationFeedbackStore(),
          loaders: {
            RecommendationRow.douban: (_) async =>
                delayedPersonal ? page(41) : gate.future,
          },
        );
        final state = _State(
          AppPaths.resolve(
            overrides: {
              'config': dir.path,
              'data': dir.path,
              'cache': dir.path,
              'state': dir.path,
            },
          ),
          _Provider(delayedPersonal, gate),
          dependencies,
        );
        addTearDown(() {
          state.dispose();
          dir.deleteSync(recursive: true);
        });
        await tester.runAsync(() => state.bootstrap());
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(
          () => tester.pumpWidget(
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
          ),
        );
        await tester.drag(
          find.byKey(const ValueKey('home-scroll')),
          const Offset(0, -1200),
        );
        await waitFor(tester, () => state.completions == 1);
        expect(state.completions, 1);
        final before = tester.element(
          find.byType(AiRecommendationSection, skipOffstage: false),
        );
        gate.complete(page(delayedPersonal ? 11 : 41));
        await waitFor(
          tester,
          () => state.homeHeroSession
              .project(headerRules: [])
              .rails
              .any(
                (r) => r.items.any(
                  (i) => i.entry?.item.tmdbId == (delayedPersonal ? 11 : 41),
                ),
              ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pump();
        });
        expect(state.completions, 1);
        expect(
          identical(
            before,
            tester.element(
              find.byType(AiRecommendationSection, skipOffstage: false),
            ),
          ),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
