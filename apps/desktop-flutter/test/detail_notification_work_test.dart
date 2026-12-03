import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/history_aggregation.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';
import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

Vod _vod({
  String title = 'Notification series',
  String overview = 'Original overview',
  Map<String, Object?>? tmdb,
}) => Vod(
  vodId: 'notification-vod',
  vodName: title,
  vodContent: overview,
  vodYear: '2024',
  vodPlayFrom: 'Fixture line',
  vodPlayUrl: r'第1集$https://fixture.invalid/1.mp4#第2集$https://fixture.invalid/2.mp4',
  extra: {
    'type_name': '电视剧',
    'nested': {'a': 1, 'b': ['one', 'two']},
    'tmdb': ?tmdb,
  },
);

class _NotificationState extends AppState with ExternalMetaOff {
  _NotificationState(Directory directory, this.fixtureRecommendations)
      : super(
          paths: AppPaths.resolve(overrides: {
            'config': directory.path,
            'data': directory.path,
            'cache': directory.path,
            'state': directory.path,
          }),
          log: MemoryOnlyLogService(),
          httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
          externalPlayerDetector: () => [],
          warmAutoRoutes: false,
        );

  final DetailRecommendationDependencies fixtureRecommendations;
  int buildLineReads = 0;

  @override
  List<VodPlayLine> playLinesOf(Vod vod) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      buildLineReads++;
    }
    return super.playLinesOf(vod);
  }

  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      fixtureRecommendations;
  @override
  Future<void> loadDetail(Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}
  @override
  Future<void> reloadTmdb({
    List<VodPlayLine>? lines,
    String? selectedLineFlag,
    TmdbSeasonSourceScope? seasonSourceScope,
  }) async {}
  @override
  Future<PlaybackDecision?> resolvePlayback({
    required String episodeTarget,
    String? flag,
    String? vodId,
    bool Function()? isCurrent,
    int? qualityIndex,
    Site? siteOverride,
    String? preferredParseName,
    SiteService? serviceOverride,
  }) async => PlaybackDecision(action: PlaybackAction.direct, url: episodeTarget);
}

// Intercept only the native player route; DetailPage still runs its real push/await/pop path.
class _PlayerFreeNavigator extends Navigator {
  const _PlayerFreeNavigator({super.key, required super.onGenerateRoute});

  @override
  NavigatorState createState() => _PlayerFreeNavigatorState();
}

class _PlayerFreeNavigatorState extends NavigatorState {
  PlayerPage? requestedPlayer;

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (route is MaterialPageRoute<T>) {
      final child = route.builder(context);
      if (child is PlayerPage) {
        requestedPlayer = child;
        return super.push<T>(MaterialPageRoute<T>(
          settings: route.settings,
          builder: (_) => _PlayerCover(player: child),
        ));
      }
    }
    return super.push<T>(route);
  }
}

class _PlayerCover extends StatefulWidget {
  const _PlayerCover({required this.player});
  final PlayerPage player;

  @override
  State<_PlayerCover> createState() => _PlayerCoverState();
}

class _PlayerCoverState extends State<_PlayerCover> {
  @override
  void dispose() {
    widget.player.state.recordProgress(
      vod: _vod(), flag: 'Fixture line', episodeName: '第2集',
      episodeId: 'https://fixture.invalid/2.mp4',
      position: const Duration(seconds: 60),
      duration: const Duration(seconds: 100),
      siteKey: widget.player.request.siteKey,
      sourceKey: widget.player.state.activeSourceKey,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: Text('Player cover')));
}

void main() {
  late Directory directory;
  late _NotificationState state;
  late DetailRecommendationDependencies recommendations;

  setUpAll(loadFixtureFonts);
  setUp(() async {
    directory = Directory.systemTemp.createTempSync('detail-notification-work-');
    recommendations = DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {
        for (final row in RecommendationRow.values)
          row: (_) async => const RecommendationPage(),
      },
    );
    state = _NotificationState(directory, recommendations);
    await bootstrapWithoutExternalMeta(state);
    expect(await state.importConfig(jsonEncode({
      'sites': [
        {'key': 'site-a', 'name': 'Fixture A', 'type': 1,
          'api': 'https://fixture.invalid/a'},
        {'key': 'site-b', 'name': 'Fixture B', 'type': 1,
          'api': 'https://fixture.invalid/b'},
      ],
    })), isTrue);
    await state.selectSite(state.siteByKey('site-a')!);
    state.seedDetailForTest(vod: _vod());
  });
  tearDown(() {
    dismissAllToasts();
    state.tmdb.dispose();
    state.dispose();
    recommendations.close();
    recommendations.feedback.dispose();
    deleteTempDirBestEffortSync(directory);
  });

  Future<void> pumpPage(WidgetTester tester, {Vod? vod}) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      builder: (context, child) => Stack(fit: StackFit.expand, children: [
        child!, const ToastHost(),
      ]),
      home: DetailPage(state: state, vod: vod ?? _vod()),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(TmdbDetailHeader), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  TmdbDetailHeader header(WidgetTester tester) =>
      tester.widget<TmdbDetailHeader>(find.byType(TmdbDetailHeader));

  Finder episodeButton(String line, int index) =>
      find.byKey(ValueKey('tmdb-episode-card-$line-$index'));

  Future<void> showEpisodes(WidgetTester tester, String line) async {
    final card = episodeButton(line, 0);
    final scroll = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
    ).first;
    for (var i = 0; i < 8 && card.hitTestable().evaluate().isEmpty; i++) {
      await tester.drag(scroll, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(card.hitTestable(), findsOneWidget, reason: 'episode sliver for $line must be visible');
    expect(tester.widget<OutlinedButton>(card).onPressed, isNotNull);
  }

  void expectResume(int episode) {
    expect(find.descendant(
      of: find.byKey(const ValueKey('detail-hero-play')),
      matching: find.text('继续播放 · 第$episode集'),
    ), findsOneWidget);
  }

  void writeProgress(int episode, {Vod? vod}) {
    final target = vod ?? _vod();
    state.recordProgress(
      vod: target,
      flag: 'Fixture line',
      episodeName: '第$episode集',
      episodeId: 'https://fixture.invalid/$episode.mp4',
      position: const Duration(seconds: 40),
      duration: const Duration(seconds: 100),
      siteKey: 'site-a',
      sourceKey: state.activeSourceKey,
    );
  }

  testWidgets('unrelated AppState notifications do not repeat full detail work', (tester) async {
    await pumpPage(tester);
    final before = state.buildLineReads;
    final beforeHeader = header(tester);
    expect(before, greaterThan(0));
    state.seedListingForTest([Vod(vodId: 'unrelated', vodName: 'Unrelated listing')]);
    await tester.pumpAndSettle();
    expect(state.buildLineReads, before,
        reason: 'home/listing work does not change this detail page');
    expect(header(tester), same(beforeHeader));
    state.clearNotice();
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(state.buildLineReads, before);
    expect(header(tester).data.overview, 'Original overview');
  });

  testWidgets('equivalent detail replacements do not repeat full detail work', (tester) async {
    await pumpPage(tester);
    final before = state.buildLineReads;
    final beforeHeader = header(tester);
    final replacement = _vod();
    final nested = replacement.extra['nested'] as Map;
    final a = nested.remove('a');
    nested['a'] = a;
    state.seedDetailForTest(vod: replacement);
    await tester.pumpAndSettle();
    expect(state.buildLineReads, before);
    expect(header(tester), same(beforeHeader));
    expect(find.byKey(const ValueKey('detail-hero-play')), findsOneWidget);
  });

  testWidgets('changed detail results still update the visible header and playable lines', (tester) async {
    await pumpPage(tester);
    await showEpisodes(tester, 'Fixture line');
    final before = state.buildLineReads;
    state.seedDetailForTest(vod: Vod(
      vodId: _vod().vodId,
      vodName: 'Changed notification series',
      vodContent: 'Changed overview',
      vodPlayFrom: 'Changed line',
      vodPlayUrl: r'第7集$https://fixture.invalid/new.mp4',
    ));
    await tester.pumpAndSettle();
    expect(state.buildLineReads, greaterThan(before));
    expect(header(tester).data.title, 'Changed notification series');
    expect(header(tester).data.overview, 'Changed overview');
    expect(find.text('Changed overview'), findsWidgets);
    await showEpisodes(tester, 'Changed line');
    expect(episodeButton('Fixture line', 0), findsNothing);
    final tile = tester.widget<TmdbEpisodeCardTile>(find.ancestor(
      of: episodeButton('Changed line', 0), matching: find.byType(TmdbEpisodeCardTile),
    ));
    expect(tile.card.sourceName, '第7集');
    expect(tile.card.number, 7);
  });

  testWidgets('detail loading and error notifications retain visible recovery actions', (tester) async {
    await pumpPage(tester);
    final empty = Vod(vodId: _vod().vodId, vodName: 'Loading fixture');
    state.seedDetailForTest(vod: empty, phase: LoadPhase.loading);
    await tester.pump();
    expect(find.byType(TmdbDetailHeader), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    final error = AppError(AppErrorKind.siteCancelled, 'Fixture detail failure');
    state.seedDetailForTest(vod: _vod(), phase: LoadPhase.failed, error: error);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(TmdbDetailHeader), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-swap-source')), findsOneWidget);
    expect(find.text(error.userMessage), findsOneWidget);
    state.clearDetailError();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('detail-swap-source')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite notifications still update the real detail action', (tester) async {
    await pumpPage(tester);
    expect(find.byTooltip('收藏该影片'), findsOneWidget);
    final before = state.buildLineReads;
    state.toggleFavorite(kind: 'vod', targetId: _vod().vodId, title: _vod().vodName);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消收藏'), findsOneWidget);
    expect(find.byTooltip('收藏该影片'), findsNothing);
    expect(state.buildLineReads, greaterThan(before));
    state.toggleFavorite(kind: 'vod', targetId: _vod().vodId, title: _vod().vodName);
    await tester.pumpAndSettle();
    expect(find.byTooltip('收藏该影片'), findsOneWidget);
  });

  testWidgets('follow notifications still update the real detail action', (tester) async {
    await pumpPage(tester);
    expect(find.byTooltip('追剧'), findsOneWidget);
    final item = state.followFromDetail(site: state.selectedSite!, vod: _vod(),
        flag: 'Fixture line', releasedEpisode: 2);
    expect(item, isNotNull);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消追剧'), findsOneWidget);
    expect(find.byTooltip('追剧'), findsNothing);
    await state.unfollowFollowing(item!);
    await tester.pumpAndSettle();
    expect(find.byTooltip('追剧'), findsOneWidget);
  });

  testWidgets('relevant progress notifications refresh resume UI without unrelated history takeover', (tester) async {
    await pumpPage(tester);
    writeProgress(1);
    await tester.pumpAndSettle();
    expectResume(1);
    final before = state.buildLineReads;
    writeProgress(2);
    await tester.pumpAndSettle();
    expect(state.buildLineReads, greaterThan(before));
    expectResume(2);
    await showEpisodes(tester, 'Fixture line');
    expect(find.byKey(const ValueKey('tmdb-episode-card-Fixture line-recent-1')), findsOneWidget);
    writeProgress(1, vod: Vod(vodId: 'unrelated-progress', vodName: 'Unrelated movie'));
    await tester.pumpAndSettle();
    expectResume(2);
    expect(find.byKey(const ValueKey('tmdb-episode-card-Fixture line-recent-1')), findsOneWidget);
  });

  testWidgets('history aggregation settings refresh visible cross-site progress marks', (tester) async {
    final vod = _vod(tmdb: {
      'schema': 1,
      'id': 42,
      'media_type': 'tv',
      'season_number': 1,
      'language': 'zh-CN',
      'detail': {'id': 42, 'media_type': 'tv', 'name': 'Notification series'},
    });
    state.tmdb.beginLoad(
      siteKey: 'site-a',
      vodId: vod.vodId,
      sourceTitle: vod.vodName,
      vod: vod,
    );
    expect(state.tmdb.identity?.tmdbId, 42);
    expect(state.activeSourceKey, isNotEmpty);
    state.recordProgress(
      vod: Vod(vodId: 'site-b-vod', vodName: 'Different source title', vodYear: '2024'),
      flag: 'Other line', episodeName: '第2集',
      episodeId: 'https://fixture.invalid/other-2.mp4',
      position: const Duration(seconds: 40),
      duration: const Duration(seconds: 100),
      siteKey: 'site-b', sourceKey: state.activeSourceKey,
      tmdbId: 42, mediaType: 'tv',
    );
    state.seedDetailForTest(vod: vod);
    await pumpPage(tester, vod: vod);
    await showEpisodes(tester, 'Fixture line');
    final foreign = find.byKey(const ValueKey('tmdb-episode-card-Fixture line-foreign-1'));
    expect(episodeButton('Fixture line', 1).hitTestable(), findsOneWidget);
    expect(foreign, findsOneWidget);
    expect(find.descendant(of: foreign, matching: find.text('其他源 40%')), findsOneWidget);
    expect(await tester.runAsync(() => state.setHistoryAggregation(UiHistoryAggregation.title)), isTrue);
    await tester.pumpAndSettle();
    expect(episodeButton('Fixture line', 1).hitTestable(), findsOneWidget);
    expect(foreign, findsNothing);
    expect(await tester.runAsync(() => state.setHistoryAggregation(UiHistoryAggregation.tmdb)), isTrue);
    await tester.pumpAndSettle();
    expect(foreign, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('source switching notifications refresh site-scoped detail actions', (tester) async {
    await pumpPage(tester);
    state.toggleFavorite(kind: 'vod', targetId: _vod().vodId, title: _vod().vodName);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消收藏'), findsOneWidget);
    await state.selectSite(state.siteByKey('site-b')!);
    await tester.pumpAndSettle();
    expect(find.byTooltip('收藏该影片'), findsOneWidget);
    expect(find.byTooltip('取消收藏'), findsNothing);
    await state.selectSite(state.siteByKey('site-a')!);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消收藏'), findsOneWidget);
    expect(header(tester).data.title, 'Notification series');
  });

  testWidgets('hidden player progress avoids full detail work and catches up on return', (tester) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final navigatorKey = GlobalKey<_PlayerFreeNavigatorState>();
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: _PlayerFreeNavigator(
        key: navigatorKey,
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => DetailPage(state: state, vod: _vod()),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    writeProgress(1);
    await tester.pumpAndSettle();
    expectResume(1);
    await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
    await tester.pumpAndSettle();
    final requested = navigatorKey.currentState!.requestedPlayer;
    expect(requested, isNotNull);
    expect(requested!.request.episodeTarget, 'https://fixture.invalid/1.mp4');
    expect(requested.request.startPosition, const Duration(seconds: 40));
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.text('Player cover'), findsOneWidget);
    final hiddenWork = state.buildLineReads;
    writeProgress(2);
    await tester.pump();
    expect(state.buildLineReads, hiddenWork);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expectResume(2);
    expect(state.buildLineReads, greaterThan(hiddenWork));
    await showEpisodes(tester, 'Fixture line');
    expect(find.byKey(const ValueKey('tmdb-episode-card-Fixture line-recent-1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('covered detail catches up with relevant notifications when its route returns', (tester) async {
    await pumpPage(tester);
    writeProgress(1);
    await tester.pumpAndSettle();
    expectResume(1);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(navigator.push<void>(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Center(child: Text('Covered route'))),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Covered route'), findsOneWidget);
    writeProgress(2);
    state.toggleFavorite(kind: 'vod', targetId: _vod().vodId, title: _vod().vodName);
    state.seedDetailForTest(vod: _vod(overview: 'Updated while covered'));
    await tester.pump();
    navigator.pop();
    await tester.pumpAndSettle();
    expectResume(2);
    expect(find.byTooltip('取消收藏'), findsOneWidget);
    expect(header(tester).data.overview, 'Updated while covered');
    expect(tester.takeException(), isNull);
  });
}
