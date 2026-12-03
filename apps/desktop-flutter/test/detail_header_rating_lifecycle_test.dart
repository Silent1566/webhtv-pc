import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/external_detail_meta.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/common.dart' show TagChip;
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart' show TmdbDetailHeader;

import 'support/detail_test_seams.dart';
import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

final _vod = Vod(
  vodId: 'rating-lifecycle-a',
  vodName: '评分生命周期测试片',
  vodContent: '来源简介',
  vodPlayFrom: '测试线路',
  vodPlayUrl: r'第1集$https://fixture.test/a.mp4',
);

final _replacementVod = Vod(
  vodId: 'rating-lifecycle-b',
  vodName: '替换后的测试片',
  vodContent: '来源简介',
  vodPlayFrom: '测试线路',
  vodPlayUrl: r'第1集$https://fixture.test/b.mp4',
);

final _site = Site(
  key: 'rating-lifecycle-site',
  name: '测试站',
  type: 1,
  api: 'https://fixture.test/api',
);

class _ControlledExternalMetaService extends ExternalMetaService {
  _ControlledExternalMetaService() : super(enabled: () => true);

  final List<Future<Map<MetaSourceKind, double>> Function()> _ratingResponses =
      [];
  final List<MetaQuery> ratingQueries = [];
  MetaFieldSnapshots fields = const MetaFieldSnapshots();

  void enqueue(Future<Map<MetaSourceKind, double>> response) {
    _ratingResponses.add(() => response);
  }

  @override
  Future<Map<MetaSourceKind, double>> ratingsByTitle(MetaQuery query) {
    ratingQueries.add(query);
    if (_ratingResponses.isEmpty) {
      return Future.value(const <MetaSourceKind, double>{});
    }
    return _ratingResponses.removeAt(0)();
  }

  @override
  Future<MetaFieldSnapshots> resolveFields(
    MetaQuery query, {
    required Vod source,
    required MetaPipeline pipeline,
    TmdbDetailData? tmdb,
    MetaIdentity? tmdbIdentity,
    MetaIdentity? pinned,
  }) async => fields;

  @override
  Future<ExternalCommentPage> commentsByTitle(
    MetaQuery query, {
    int offset = 0,
    int limit = 5,
  }) async => const ExternalCommentPage();
}

class _LifecycleAppState extends AppState {
  _LifecycleAppState(
    Directory directory,
    this.fixtureMeta,
    this.fixtureRecommendations,
  ) : super(
        paths: AppPaths.resolve(
          overrides: {
            'config': directory.path,
            'data': directory.path,
            'cache': directory.path,
            'state': directory.path,
          },
        ),
        log: MemoryOnlyLogService(),
        externalMetaService: fixtureMeta,
        warmAutoRoutes: false,
      );

  final _ControlledExternalMetaService fixtureMeta;
  final DetailRecommendationDependencies fixtureRecommendations;
  bool enabled = true;

  @override
  bool get externalMetaEnabled => enabled;

  @override
  Site? get selectedSite => _site;

  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      fixtureRecommendations;

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}
}

class _DetailLauncher extends StatelessWidget {
  const _DetailLauncher({required this.state, required this.vod});

  final _LifecycleAppState state;
  final Vod vod;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        key: const ValueKey('open-detail'),
        onPressed: () => unawaited(
          Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => DetailPage(state: state, vod: vod),
            ),
          ),
        ),
        child: const Text('Open detail'),
      ),
    ),
  );
}

void main() {
  late Directory directory;
  late _ControlledExternalMetaService meta;
  late DetailRecommendationDependencies recommendations;
  late _LifecycleAppState state;

  setUpAll(loadFixtureFonts);

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('detail-header-rating');
    meta = _ControlledExternalMetaService();
    recommendations = DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {
        for (final row in RecommendationRow.values)
          row: (_) async => const RecommendationPage(),
      },
    );
    state = _LifecycleAppState(directory, meta, recommendations);
    await state.bootstrap();
    state.seedDetailForTest(vod: _vod);
  });

  tearDown(() {
    state.tmdb.dispose();
    state.dispose();
    recommendations.close();
    recommendations.feedback.dispose();
    deleteTempDirBestEffortSync(directory);
  });

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1280, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
        ),
        home: home,
      ),
    );
  }

  void expectRealHeader(WidgetTester tester, {String? title}) {
    expect(find.byType(TmdbDetailHeader), findsOneWidget);
    expect(find.byKey(const ValueKey('tmdb-detail-title')), findsOneWidget);
    expect(find.text(title ?? _vod.vodName), findsWidgets);
  }

  List<String> pipelineTagKeys(WidgetTester tester) => [
    for (final chip in tester.widgetList<TagChip>(find.byType(TagChip)))
      if (chip.keyValue?.startsWith('detail-pipeline-rating-') ?? false)
        chip.keyValue!,
  ];

  testWidgets(
    'immediate empty rating result keeps the real first-frame header',
    (tester) async {
      meta.enqueue(Future.value(const <MetaSourceKind, double>{}));

      await pumpApp(tester, DetailPage(state: state, vod: _vod));

      expectRealHeader(tester);
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(pipelineTagKeys(tester), isEmpty);
      expect(
        find.byKey(const ValueKey('detail-external-rating')),
        findsNothing,
      );
    },
  );

  testWidgets('pending empty result leaves a visible header until it settles', (
    tester,
  ) async {
    final pending = Completer<Map<MetaSourceKind, double>>();
    meta.enqueue(pending.future);

    await pumpApp(tester, DetailPage(state: state, vod: _vod));

    expectRealHeader(tester);
    expect(pipelineTagKeys(tester), isEmpty);
    expect(tester.takeException(), isNull);
    pending.complete(const <MetaSourceKind, double>{});
    await tester.pumpAndSettle();

    expectRealHeader(tester);
    expect(pipelineTagKeys(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'immediate nonempty results keep rating source order and labels',
    (tester) async {
      meta.enqueue(
        Future.value({
          MetaSourceKind.douban: 8.6,
          MetaSourceKind.bangumi: 7.5,
          MetaSourceKind.imdb: 8.9,
        }),
      );

      await pumpApp(tester, DetailPage(state: state, vod: _vod));
      await tester.pumpAndSettle();

      expectRealHeader(tester);
      expect(pipelineTagKeys(tester), const [
        'detail-pipeline-rating-douban',
        'detail-pipeline-rating-bangumi',
        'detail-pipeline-rating-imdb',
      ]);
      expect(find.text('豆瓣 8.6'), findsOneWidget);
      expect(find.text('Bangumi 7.5'), findsOneWidget);
      expect(find.text('IMDb 8.9'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pending nonempty results render in priority order after completion',
    (tester) async {
      final pending = Completer<Map<MetaSourceKind, double>>();
      meta.enqueue(pending.future);

      await pumpApp(tester, DetailPage(state: state, vod: _vod));
      expectRealHeader(tester);
      expect(pipelineTagKeys(tester), isEmpty);

      pending.complete({
        MetaSourceKind.douban: 8.4,
        MetaSourceKind.bangumi: 7.2,
      });
      await tester.pumpAndSettle();

      expect(pipelineTagKeys(tester), const [
        'detail-pipeline-rating-douban',
        'detail-pipeline-rating-bangumi',
      ]);
      expect(find.text('豆瓣 8.4'), findsOneWidget);
      expect(find.text('Bangumi 7.2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'external primary rating is not duplicated by its pipeline result',
    (tester) async {
      final identity = MetaIdentity.of(
        MetaSourceKind.bangumi,
        TmdbMediaType.movie,
        42,
      )!;
      final primaryData = TmdbDetailData(
        mediaType: TmdbMediaType.movie,
        title: _vod.vodName,
        rating: 7.7,
        ratingSourceLabel: 'Bangumi',
      );
      meta.fields = MetaFieldSnapshots(
        providers: {MetaSourceKind.bangumi: primaryData},
        primary: ExternalDetail(identity: identity, data: primaryData),
      );
      meta.enqueue(
        Future.value({MetaSourceKind.douban: 8.2, MetaSourceKind.bangumi: 7.3}),
      );

      await pumpApp(tester, DetailPage(state: state, vod: _vod));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('detail-external-rating')),
        findsOneWidget,
      );
      expect(find.text('Bangumi 7.7'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('detail-pipeline-rating-bangumi')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('detail-pipeline-rating-douban')),
        findsOneWidget,
      );
      expect(find.text('豆瓣 8.2'), findsOneWidget);
    },
  );

  testWidgets('refresh discards its old result and commits the fresh result', (
    tester,
  ) async {
    final oldResult = Completer<Map<MetaSourceKind, double>>();
    final freshResult = Completer<Map<MetaSourceKind, double>>();
    meta
      ..enqueue(oldResult.future)
      ..enqueue(freshResult.future);

    await pumpApp(tester, DetailPage(state: state, vod: _vod));
    expect(meta.ratingQueries, hasLength(1));
    await tester.tap(find.byTooltip('刷新详情'));
    await tester.pump();
    state.notifyListeners();
    await tester.pump();
    expect(meta.ratingQueries, hasLength(2));

    oldResult.complete({MetaSourceKind.douban: 1.1});
    await tester.pump();
    expect(find.text('豆瓣 1.1'), findsNothing);
    freshResult.complete({MetaSourceKind.douban: 8.8});
    await tester.pumpAndSettle();

    expect(find.text('豆瓣 8.8'), findsOneWidget);
    expect(find.text('豆瓣 1.1'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabling external metadata drops a pending rating result', (
    tester,
  ) async {
    final pending = Completer<Map<MetaSourceKind, double>>();
    meta.enqueue(pending.future);

    await pumpApp(tester, DetailPage(state: state, vod: _vod));
    expectRealHeader(tester);
    state.enabled = false;
    state.notifyListeners();
    await tester.pump();
    pending.complete({MetaSourceKind.douban: 8.8});
    await tester.pumpAndSettle();

    expectRealHeader(tester);
    expect(pipelineTagKeys(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'replaced and popped routes discard late ratings before re-entry',
    (tester) async {
      final first = Completer<Map<MetaSourceKind, double>>();
      final replaced = Completer<Map<MetaSourceKind, double>>();
      final reentered = Completer<Map<MetaSourceKind, double>>();
      meta
        ..enqueue(first.future)
        ..enqueue(replaced.future)
        ..enqueue(reentered.future);

      await pumpApp(tester, _DetailLauncher(state: state, vod: _vod));
      await tester.tap(find.byKey(const ValueKey('open-detail')));
      await tester.pumpAndSettle();
      expectRealHeader(tester);
      expect(meta.ratingQueries, hasLength(1));

      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      unawaited(
        navigator.pushReplacement<void, void>(
          MaterialPageRoute<void>(
            builder: (_) => DetailPage(state: state, vod: _replacementVod),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expectRealHeader(tester, title: _replacementVod.vodName);
      expect(meta.ratingQueries, hasLength(2));

      first.complete({MetaSourceKind.douban: 1.1});
      await tester.pumpAndSettle();
      expect(find.text('豆瓣 1.1'), findsNothing);

      navigator.pop();
      await tester.pumpAndSettle();
      replaced.complete({MetaSourceKind.douban: 2.2});
      await tester.pumpAndSettle();
      expect(find.byType(TmdbDetailHeader), findsNothing);

      await tester.tap(find.byKey(const ValueKey('open-detail')));
      await tester.pumpAndSettle();
      expectRealHeader(tester);
      expect(meta.ratingQueries, hasLength(3));
      reentered.complete({MetaSourceKind.douban: 8.8});
      await tester.pumpAndSettle();
      expect(find.text('豆瓣 8.8'), findsOneWidget);
      expect(find.text('豆瓣 1.1'), findsNothing);
      expect(find.text('豆瓣 2.2'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'service-map retirement is a separate defensive ownership regression',
    (tester) async {
      final ownedResult = <MetaSourceKind, double>{
        MetaSourceKind.douban: 8.4,
        MetaSourceKind.bangumi: 7.2,
      };
      meta.enqueue(Future.value(ownedResult));

      await pumpApp(tester, DetailPage(state: state, vod: _vod));
      await tester.pumpAndSettle();
      expect(find.text('豆瓣 8.4'), findsOneWidget);
      expect(find.text('Bangumi 7.2'), findsOneWidget);

      // Deliberately mutate the service-owned response after completion. This
      // checks committed snapshot ownership only; it does not model the native fault.
      ownedResult[MetaSourceKind.douban] = 1.1;
      ownedResult.remove(MetaSourceKind.bangumi);
      state.notifyListeners();
      await tester.pumpAndSettle();

      expect(find.text('豆瓣 8.4'), findsOneWidget);
      expect(find.text('豆瓣 1.1'), findsNothing);
      expect(find.text('Bangumi 7.2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
