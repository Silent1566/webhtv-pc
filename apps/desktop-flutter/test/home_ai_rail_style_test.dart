import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/ai_config.dart';
import 'package:webhtv_pc/core/ai_content/recommendation.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/ai_content/ai_content_completion.dart';
import 'package:webhtv_pc/services/ai_completion_client.dart';
import 'package:webhtv_pc/services/ai_integration.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/ai_content/ai_recommendation_section.dart';
import 'package:webhtv_pc/ui/ai_content/home_ai_recommendation_section.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/home_cards.dart';
import 'package:webhtv_pc/ui/layout_scale.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

const _payload =
    '{"items":[{"title":"Matched card","mediaType":"movie","year":2022},'
    '{"title":"Title only","mediaType":"tv","year":2023},'
    '{"title":"Cached card","mediaType":"movie","year":2021},'
    '{"title":"Fourth card","mediaType":"tv","year":2020}]}';
const _captureKey = ValueKey('home-ai-style-capture');
const _aiKey = ValueKey('home-ai-style-section');
const _referenceKey = ValueKey('home-ai-style-reference');
const _reference = HomeRail(
  kind: HomeRailKind.recommendTmdb,
  title: 'Adjacent homepage reference',
  items: [
    HomeItem(
      kind: HomeItemKind.recommend,
      key: 'movie:501',
      title: 'Matched card',
      subtitle: '2022 · 8.2',
      overview: 'Fixture overview',
    ),
    HomeItem(
      kind: HomeItemKind.recommend,
      key: 'tv:title-only',
      title: 'Title only',
      subtitle: '2023',
    ),
    HomeItem(
      kind: HomeItemKind.recommend,
      key: 'movie:cached-card',
      title: 'Cached card',
      subtitle: '2021',
    ),
    HomeItem(
      kind: HomeItemKind.recommend,
      key: 'tv:fourth-card',
      title: 'Fourth card',
      subtitle: '2020',
    ),
  ],
);

class _StyleState extends AppState {
  _StyleState({required super.paths}) : super(log: LogService());

  int completions = 0;
  int enrichments = 0;
  bool matchTitleOnly = false;
  AiIntegration? _integration;

  @override
  AiIntegration get aiIntegration => _integration ??= AiIntegration(
    paths: paths,
    config: () => aiConfig,
    titleEnabled: () => aiTitleExtractionEnabled,
    log: log,
    watched: recommendationDependencies.watched,
    completion: AiContentCompletion(
      complete:
          ({
            required AiConfig config,
            required String prompt,
            Duration timeout = Duration.zero,
          }) async {
            completions++;
            return const AiCompletionResult(
              ok: true,
              statusCode: 200,
              text: _payload,
              message: '',
            );
          },
    ),
    enricher: (items) async {
      enrichments++;
      return [
        for (final item in items)
          if (item.title == 'Matched card' ||
              (matchTitleOnly && item.title == 'Title only'))
            const RecommendationEnrichment(
              tmdbId: 501,
              mediaType: RecommendationMediaType.movie,
              overview: 'Fixture overview',
              rating: 8.2,
            )
          else
            null,
      ];
    },
  );

  void signalUnrelatedChange() => notifyListeners();
}

Finder _aiCards() => find.descendant(
  of: find.byKey(_aiKey),
  matching: find.byType(HomePosterCard),
);
Finder _referenceCards() => find.descendant(
  of: find.byKey(_referenceKey),
  matching: find.byType(HomePosterCard),
);
Finder _poster(Finder card) => find.descendant(
  of: card,
  matching: find.byKey(HomePosterCard.posterFrameKey),
);

Future<void> _mount(
  WidgetTester tester,
  _StyleState state, {
  Brightness brightness = Brightness.dark,
  double width = 1100,
  double height = 900,
  bool referenceFirst = true,
  bool includeReference = true,
  ValueChanged<TmdbItem>? onOpenItem,
  ValueChanged<String>? onSearchTitle,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  final theme = buildAppTheme(brightness);
  final reference = HomeRailView(
    key: _referenceKey,
    rail: _reference,
    onTap: (_) {},
  );
  final ai = HomeAiRecommendationSection(
    key: _aiKey,
    state: state,
    onOpenItem: onOpenItem,
    onSearchTitle: onSearchTitle,
  );
  await tester.runAsync(() async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
        ),
        builder: (context, child) =>
            Stack(fit: StackFit.expand, children: [child!, const ToastHost()]),
        home: Scaffold(
          body: RepaintBoundary(
            key: _captureKey,
            child: ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: CustomScrollView(
                slivers: [
                  if (includeReference && referenceFirst)
                    SliverToBoxAdapter(
                      key: const ValueKey('home-ai-reference-sliver'),
                      child: reference,
                    ),
                  SliverToBoxAdapter(
                    key: const ValueKey('home-ai-sliver'),
                    child: ai,
                  ),
                  if (includeReference && !referenceFirst)
                    SliverToBoxAdapter(
                      key: const ValueKey('home-ai-reference-sliver'),
                      child: reference,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (find.text('AI 推荐').evaluate().isEmpty ||
        find
            .descendant(
              of: find.byKey(_aiKey),
              matching: find.text('Matched card'),
            )
            .evaluate()
            .isEmpty) {
      if (DateTime.now().isAfter(deadline)) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
  expect(
    find.descendant(
      of: find.byKey(_aiKey),
      matching: find.text('Matched card'),
    ),
    findsOneWidget,
  );
  expect(tester.takeException(), isNull);
}

Future<void> _capture(WidgetTester tester, Brightness brightness) async {
  final output = Platform.environment['HOME_AI_STYLE_CAPTURE_DIR'];
  if (output == null || output.isEmpty) return;
  final phase = Platform.environment['HOME_AI_STYLE_CAPTURE_PHASE'] ?? 'after';
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_captureKey),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final directory = Directory(output);
    await directory.create(recursive: true);
    await File('$output/home-ai-style-$phase-${brightness.name}.png')
        .writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFixtureFonts);

  late Directory temp;
  late _StyleState state;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('home-ai-rail-style-');
    state = _StyleState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/state',
        },
      ),
    );
    await state.bootstrap();
    await state.saveAiConfig(
      const AiConfig(
        enabled: true,
        apiKey: 'fixture-only',
        endpoint: 'https://example.test/v1',
        model: 'fixture',
      ),
    );
  });
  tearDown(() async {
    dismissAllToasts();
    state.dispose();
    await deleteTempDirBestEffort(temp);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'captures populated AI beside common reference in $brightness',
      (tester) async {
        expectFontsAvailableOrSkip();
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await _mount(tester, state, brightness: brightness);
        await _capture(tester, brightness);
        expect(state.completions, 1);
        expect(state.enrichments, 1);
      },
    );

    for (final viewport in [const Size(1100, 900), const Size(1600, 1100)]) {
      testWidgets(
        'home AI matches common rail geometry at $viewport in $brightness',
        (tester) async {
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await _mount(
            tester,
            state,
            brightness: brightness,
            width: viewport.width,
            height: viewport.height,
          );
          final aiCards = _aiCards();
          final referenceCards = _referenceCards();
          expect(
            aiCards,
            findsNWidgets(4),
            reason: 'home AI must use the actual common HomePosterCard',
          );
          final aiFirst = tester.getRect(aiCards.at(0));
          final aiSecond = tester.getRect(aiCards.at(1));
          final referenceFirst = tester.getRect(referenceCards.at(0));
          final referenceSecond = tester.getRect(referenceCards.at(1));
          final cardContext = tester.element(referenceCards.first);
          expect(aiFirst.width, referenceFirst.width);
          expect(aiFirst.width, LayoutScale.cardWidth(cardContext));
          expect(aiFirst.height, referenceFirst.height);
          expect(
            tester.getSize(_poster(aiCards.first)),
            tester.getSize(_poster(referenceCards.first)),
          );
          expect(
            tester.getSize(_poster(aiCards.first)).aspectRatio,
            closeTo(2 / 3, 0.0001),
          );
          final aiGutter = aiSecond.left - aiFirst.right;
          expect(aiGutter, referenceSecond.left - referenceFirst.right);
          expect(aiGutter, closeTo(LayoutScale.gutter(cardContext), 0.000001));
          expect(aiFirst.left, referenceFirst.left);
          expect(referenceFirst.left, 24);
          final aiHeader = find.descendant(
            of: find.byKey(_aiKey),
            matching: find.byType(SectionHeader),
          );
          final referenceHeader = find.descendant(
            of: find.byKey(_referenceKey),
            matching: find.byType(SectionHeader),
          );
          expect(
            tester.getTopLeft(aiHeader).dx,
            tester.getTopLeft(referenceHeader).dx,
          );
          expect(tester.getTopLeft(aiHeader).dx, aiFirst.left);
          expect(tester.getSize(aiHeader), tester.getSize(referenceHeader));
          debugPrint(
            'home-ai geometry viewport=$viewport theme=$brightness '
            'card=${tester.getSize(aiCards.first)} '
            'poster=${tester.getSize(_poster(aiCards.first))} '
            'gutter=$aiGutter firstX=${aiFirst.left} '
            'header=${tester.getRect(aiHeader)} '
            'reference=${tester.getSize(referenceCards.first)}',
          );
          expect(
            aiFirst.top - tester.getRect(aiHeader).bottom,
            referenceFirst.top - tester.getRect(referenceHeader).bottom,
          );
          expect(
            tester
                .widget<Text>(
                  find.descendant(
                    of: aiCards.first,
                    matching: find.text('Matched card'),
                  ),
                )
                .style,
            tester
                .widget<Text>(
                  find.descendant(
                    of: referenceCards.first,
                    matching: find.text('Matched card'),
                  ),
                )
                .style,
          );
          final projected = tester.widget<HomePosterCard>(aiCards.first).item;
          expect(projected.kind, HomeItemKind.recommend);
          expect(projected.title, 'Matched card');
          expect(projected.subtitle, '2022 · 8.2');
          expect(projected.overview, 'Fixture overview');
          expect(
            projected.entry,
            isNull,
            reason: 'an AI card must not pretend to be a local TMDB feed entry',
          );
          expect(
            tester
                .widget<HomeRailView>(
                  find.descendant(
                    of: find.byKey(_aiKey),
                    matching: find.byType(HomeRailView),
                  ),
                )
                .rail
                .kind
                .name,
            'recommendAi',
          );
          expect(state.completions, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'enriched aliases keep original title callbacks and distinct home identity',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      state.matchTitleOnly = true;
      final opened = <TmdbItem>[];
      await _mount(tester, state, onOpenItem: opened.add);
      await tester.tap(_aiCards().at(0));
      await tester.tap(_aiCards().at(1));
      expect(opened.map((item) => item.title).toList(), [
        'Matched card',
        'Title only',
      ]);
      expect(opened.map((item) => item.tmdbId).toList(), [501, 501]);
      expect(
        tester
            .widgetList<HomePosterCard>(_aiCards())
            .map((card) => card.item.key)
            .toSet(),
        hasLength(4),
      );
      expect(state.completions, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'async adjacent rail insertion preserves AI state and card identity',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _mount(tester, state, includeReference: false);
      expect(_aiCards(), findsNWidgets(4));
      final section = tester.state(find.byType(AiRecommendationSection));
      final keys = tester
          .widgetList<HomePosterCard>(_aiCards())
          .map((card) => card.item.key)
          .toList();
      expect(keys.toSet(), hasLength(4));
      await _mount(tester, state, referenceFirst: true);
      state.signalUnrelatedChange();
      await tester.pumpAndSettle();
      expect(
        identical(tester.state(find.byType(AiRecommendationSection)), section),
        isTrue,
      );
      expect(
        tester
            .widgetList<HomePosterCard>(_aiCards())
            .map((card) => card.item.key)
            .toList(),
        keys,
      );
      expect(state.completions, 1);
      expect(state.enrichments, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
