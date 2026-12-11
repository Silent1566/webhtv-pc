import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/ai_config.dart';
import 'package:webhtv_pc/core/ai_content/recommendation.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/ai_content/ai_content_completion.dart';
import 'package:webhtv_pc/services/ai_completion_client.dart';
import 'package:webhtv_pc/services/ai_integration.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/ai_content/ai_recommendation_section.dart';
import 'package:webhtv_pc/ui/ai_content/home_ai_recommendation_section.dart';
import 'package:webhtv_pc/ui/home_cards.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

const _payload =
    '{"items":[{"title":"Matched card","mediaType":"movie","year":2022},'
    '{"title":"Title only","mediaType":"tv","year":2023},'
    '{"title":"Cached card","mediaType":"movie","year":2021}]}';
const _historyRequest = RecommendationRequest(
  source: RecommendationSource.history,
  contexts: [
    WatchContextItem(
      title: 'History A',
      mediaType: RecommendationMediaType.movie,
      year: 2020,
    ),
  ],
);

AiConfig _readyConfig({
  String protocol = AiProtocol.defaultProtocol,
  String endpoint = 'https://example.test/v1',
  String model = 'm',
  String apiKey = 'k',
  String userAgent = '',
  String? prompt,
  int timeoutSeconds = AiConfig.defaultTimeoutSeconds,
}) => AiConfig(
  enabled: true,
  protocol: protocol,
  endpoint: endpoint,
  apiKey: apiKey,
  model: model,
  customUserAgent: userAgent,
  recommendPrompt: prompt ?? const AiConfig().recommendPrompt,
  timeoutSeconds: timeoutSeconds,
);

class _Completion {
  int calls = 0;
  bool fail = false;
  String payload = _payload;
  Completer<AiCompletionResult>? gate;
  final pending = <Completer<AiCompletionResult>>[];

  late final service = AiContentCompletion(
    complete:
        ({
          required AiConfig config,
          required String prompt,
          Duration timeout = Duration.zero,
        }) async {
          calls++;
          final current = gate;
          gate = null;
          if (current != null) {
            pending.add(current);
            return current.future;
          }
          return AiCompletionResult(
            ok: !fail,
            statusCode: fail ? 500 : 200,
            text: fail ? '' : payload,
            message: fail ? '服务不可用' : '',
          );
        },
  );

  void finishPending() {
    for (final request in pending) {
      if (!request.isCompleted) {
        request.complete(
          const AiCompletionResult(
            ok: false,
            statusCode: 500,
            text: '',
            message: '服务不可用',
          ),
        );
      }
    }
    service.close();
  }
}

class _IntegrationState extends AppState {
  _IntegrationState({required super.paths, required this.completion})
    : super(log: LogService());

  final _Completion completion;
  int enrichments = 0;
  AiIntegration? _integration;

  @override
  AiIntegration get aiIntegration => _integration ??= AiIntegration(
    paths: paths,
    config: () => aiConfig,
    titleEnabled: () => aiTitleExtractionEnabled,
    log: log,
    completion: completion.service,
    watched: recommendationDependencies.watched,
    enricher: (items) async {
      enrichments++;
      return [
        for (final item in items)
          if (item.title == 'Matched card')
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

  void writeHistory({
    String id = 'a',
    String title = 'History A',
    String year = '2020',
    String type = 'movie',
    int updatedAt = 100,
    int positionMs = 1000,
  }) {
    database!.upsertHistory(
      siteKey: 'k',
      vodId: id,
      vodName: title,
      vodYear: year,
      mediaType: type,
      flag: 'line',
      episodeName: '第1集',
      episodeId: id,
      positionMs: positionMs,
      durationMs: 120000,
      updatedAt: updatedAt,
    );
    notifyListeners();
  }

  void signalUnrelatedChange() => notifyListeners();
}

Finder _card(String title) => find.byWidgetPredicate(
  (widget) => widget is HomePosterCard && widget.item.title == title,
);

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  await tester.pump();
  expect(condition(), isTrue, reason: 'real cache/completion IO must finish');
}

Future<void> _mount(
  WidgetTester tester,
  AppState state, {
  Brightness brightness = Brightness.dark,
  ValueChanged<TmdbItem>? onOpenItem,
  ValueChanged<String>? onSearchTitle,
}) async {
  await tester.runAsync(
    () => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness, fontFamily: 'FixtureCJK'),
        builder: (context, child) =>
            Stack(fit: StackFit.expand, children: [child!, const ToastHost()]),
        home: Scaffold(
          body: SingleChildScrollView(
            child: HomeAiRecommendationSection(
              key: const ValueKey('home-ai-recommendations'),
              state: state,
              onOpenItem: onOpenItem,
              onSearchTitle: onSearchTitle,
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _expireCache(_IntegrationState state) async {
  final files = await Directory(state.paths.cacheDir)
      .list(recursive: true)
      .where(
        (entry) =>
            entry is File &&
            entry.path.replaceAll('\\', '/').split('/').last.startsWith('rec_'),
      )
      .cast<File>()
      .toList();
  expect(files, isNotEmpty);
  for (final file in files) {
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    json['generatedAtMs'] = DateTime.now()
        .subtract(const Duration(days: 8))
        .millisecondsSinceEpoch;
    await file.writeAsString(jsonEncode(json));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFixtureFonts);

  late Directory temp;
  late _Completion completion;
  late _IntegrationState state;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('home-ai-v2-');
    completion = _Completion();
    state = _IntegrationState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/state',
        },
      ),
      completion: completion,
    );
    await state.bootstrap();
    await state.saveAiConfig(_readyConfig());
    state.writeHistory();
  });

  tearDown(() async {
    dismissAllToasts();
    state.dispose();
    completion.finishPending();
    await deleteTempDirBestEffort(temp);
  });

  Future<void> primeCache() async {
    final result = await state.aiIntegration.recommendation.recommend(
      request: _historyRequest,
    );
    expect(result.ok, isTrue);
    completion.calls = 0;
    state.enrichments = 0;
  }

  void configureView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  testWidgets('readiness false to true starts history recommendations once', (
    tester,
  ) async {
    configureView(tester);
    await tester.runAsync(() => state.saveAiConfig(const AiConfig()));
    await _mount(tester, state);
    expect(
      find.byKey(const ValueKey('recommendation-section-ai')),
      findsNothing,
    );
    expect(completion.calls, 0);
    expect(state.enrichments, 0);

    await tester.runAsync(() => state.saveAiConfig(_readyConfig()));
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    expect(completion.calls, 1);
    final section = tester.widget<AiRecommendationSection>(
      find.byType(AiRecommendationSection),
    );
    expect(section.seedTitle, isEmpty);
    state.signalUnrelatedChange();
    await tester.pump();
    expect(completion.calls, 1);
    expect(find.byType(AiRecommendationSection), findsOneWidget);
  });

  testWidgets('fresh matching history cache uses no paid completion', (
    tester,
  ) async {
    configureView(tester);
    await tester.runAsync(primeCache);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    expect(completion.calls, 0);
    expect(state.enrichments, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Title only').evaluate().isNotEmpty);
    expect(completion.calls, 0);
  });

  testWidgets('timestamp and playback progress retain the mounted section', (
    tester,
  ) async {
    configureView(tester);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    final sectionState = tester.state(find.byType(AiRecommendationSection));

    state.writeHistory(updatedAt: 200, positionMs: 60000);
    await tester.pump();
    state.signalUnrelatedChange();
    await tester.pump();
    expect(
      tester.state(find.byType(AiRecommendationSection)),
      same(sectionState),
    );
    expect(completion.calls, 1);
    expect(_card('Matched card'), findsOneWidget);
  });

  testWidgets('history title year and type each refresh exactly once', (
    tester,
  ) async {
    configureView(tester);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);

    for (final change in <({String title, String year, String type})>[
      (title: 'History B', year: '2020', type: 'movie'),
      (title: 'History B', year: '2021', type: 'movie'),
      (title: 'History B', year: '2021', type: 'tv'),
    ]) {
      final before = completion.calls;
      final old = tester.state(find.byType(AiRecommendationSection));
      state.writeHistory(
        title: change.title,
        year: change.year,
        type: change.type,
      );
      await _waitFor(
        tester,
        () =>
            completion.calls == before + 1 &&
            _card('Matched card').evaluate().isNotEmpty,
      );
      expect(
        tester.state(find.byType(AiRecommendationSection)),
        isNot(same(old)),
      );
      final current = tester.state(find.byType(AiRecommendationSection));
      state.signalUnrelatedChange();
      await tester.pump();
      expect(tester.state(find.byType(AiRecommendationSection)), same(current));
      expect(completion.calls, before + 1);
    }
  });

  testWidgets('history addition and semantic order changes refresh once', (
    tester,
  ) async {
    configureView(tester);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    state.writeHistory(id: 'b', title: 'History B', updatedAt: 200);
    await _waitFor(
      tester,
      () =>
          completion.calls == 2 && _card('Matched card').evaluate().isNotEmpty,
    );
    state.writeHistory(updatedAt: 300);
    await _waitFor(
      tester,
      () =>
          completion.calls == 3 && _card('Matched card').evaluate().isNotEmpty,
    );
    final current = tester.state(find.byType(AiRecommendationSection));
    state.writeHistory(updatedAt: 400, positionMs: 80000);
    await tester.pump();
    expect(tester.state(find.byType(AiRecommendationSection)), same(current));
    expect(completion.calls, 3);
  });

  testWidgets('same provider keeps cache despite key and timeout updates', (
    tester,
  ) async {
    configureView(tester);
    await tester.runAsync(primeCache);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    final current = tester.state(find.byType(AiRecommendationSection));
    await tester.runAsync(
      () => state.saveAiConfig(
        _readyConfig(
          apiKey: ' k ',
          endpoint: ' https://example.test/v1 ',
          model: ' m ',
          timeoutSeconds: 600,
        ),
      ),
    );
    await tester.pump();
    expect(tester.state(find.byType(AiRecommendationSection)), same(current));
    expect(completion.calls, 0);
  });

  testWidgets('meaningful provider settings refresh once per new signature', (
    tester,
  ) async {
    configureView(tester);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    for (final config in [
      _readyConfig(model: 'm2'),
      _readyConfig(endpoint: 'https://example.test/v2', model: 'm2'),
      _readyConfig(protocol: AiProtocol.openAiChat),
      _readyConfig(userAgent: 'fixture-agent'),
      _readyConfig(prompt: 'Fixture recommendation prompt'),
    ]) {
      final calls = completion.calls;
      await tester.runAsync(() => state.saveAiConfig(config));
      await _waitFor(
        tester,
        () =>
            completion.calls == calls + 1 &&
            _card('Matched card').evaluate().isNotEmpty,
      );
      final current = tester.state(find.byType(AiRecommendationSection));
      state.signalUnrelatedChange();
      await tester.pump();
      expect(tester.state(find.byType(AiRecommendationSection)), same(current));
      expect(completion.calls, calls + 1);
    }
  });

  testWidgets(
    'selected local site changes recommendation input without live IO',
    (tester) async {
      configureView(tester);
      await _mount(tester, state);
      await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
      await tester.runAsync(
        () => state.selectSite(
          Site(
            key: 'web-home:fixture',
            name: 'Fixture',
            type: 3,
            api: 'web-home:fixture',
          ),
        ),
      );
      await _waitFor(
        tester,
        () =>
            completion.calls == 2 &&
            _card('Matched card').evaluate().isNotEmpty,
      );
      expect(state.selectedSite!.key, 'web-home:fixture');
    },
  );

  testWidgets('stale cache refreshes once and failure keeps cached cards', (
    tester,
  ) async {
    configureView(tester);
    await tester.runAsync(primeCache);
    await tester.runAsync(() => _expireCache(state));
    completion.fail = true;
    await _mount(tester, state);
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey('recommendation-ai-message'))
          .evaluate()
          .isNotEmpty,
    );
    expect(completion.calls, 1);
    expect(_card('Matched card'), findsOneWidget);
    expect(find.text('服务不可用'), findsOneWidget);
    state.signalUnrelatedChange();
    await tester.pump();
    expect(completion.calls, 1);
  });

  testWidgets('readiness loss cancels pending result and reuses old cache', (
    tester,
  ) async {
    configureView(tester);
    await tester.runAsync(primeCache);
    final gate = Completer<AiCompletionResult>();
    completion.gate = gate;
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    state.writeHistory(title: 'History B');
    await _waitFor(
      tester,
      () =>
          completion.calls == 1 && _card('Matched card').evaluate().isNotEmpty,
    );
    await tester.runAsync(() => state.saveAiConfig(const AiConfig()));
    await tester.pump();
    expect(find.byType(AiRecommendationSection), findsNothing);
    expect(
      find.byKey(const ValueKey('recommendation-section-ai')),
      findsNothing,
    );

    await tester.runAsync(() async {
      gate.complete(
        const AiCompletionResult(
          ok: true,
          statusCode: 200,
          text: '{"items":[{"title":"Late card","mediaType":"movie"}]}',
          message: '',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await state.saveAiConfig(_readyConfig());
    });
    completion.fail = true;
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey('recommendation-ai-message'))
          .evaluate()
          .isNotEmpty,
    );
    expect(_card('Matched card'), findsOneWidget);
    expect(_card('Late card'), findsNothing);
    expect(completion.calls, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'history change cancels late work without replacing newer cards',
    (tester) async {
      configureView(tester);
      final gate = Completer<AiCompletionResult>();
      completion.gate = gate;
      await _mount(tester, state);
      await _waitFor(tester, () => completion.calls == 1);
      completion.payload =
          '{"items":[{"title":"Current card","mediaType":"tv"}]}';
      state.writeHistory(title: 'History B');
      await _waitFor(tester, () => _card('Current card').evaluate().isNotEmpty);
      await tester.runAsync(() async {
        gate.complete(
          const AiCompletionResult(
            ok: true,
            statusCode: 200,
            text: '{"items":[{"title":"Late card","mediaType":"movie"}]}',
            message: '',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(_card('Current card'), findsOneWidget);
      expect(_card('Late card'), findsNothing);
      expect(completion.calls, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('dispose ignores late completion and does not cache it', (
    tester,
  ) async {
    configureView(tester);
    final gate = Completer<AiCompletionResult>();
    completion.gate = gate;
    await _mount(tester, state);
    await _waitFor(tester, () => completion.calls == 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      gate.complete(
        const AiCompletionResult(
          ok: true,
          statusCode: 200,
          text: _payload,
          message: '',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(tester.takeException(), isNull);
    expect(state.enrichments, 0);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    expect(completion.calls, 2);
  });

  testWidgets('watched hides and undo restores without another completion', (
    tester,
  ) async {
    configureView(tester);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Matched card').evaluate().isNotEmpty);
    await tester.longPress(_card('Matched card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标记已看'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_card('Matched card'), findsNothing);
    expect(completion.calls, 1);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(_card('Matched card'), findsOneWidget);
    expect(completion.calls, 1);
  });

  testWidgets('not interested keeps shared dialog and persisted feedback', (
    tester,
  ) async {
    configureView(tester);
    await _mount(tester, state);
    await _waitFor(tester, () => _card('Title only').evaluate().isNotEmpty);
    await tester.longPress(_card('Title only'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => tester.tap(find.byKey(const ValueKey('recommendation-info-hide'))),
    );
    await _waitFor(tester, () => _card('Title only').evaluate().isEmpty);
    await tester.pumpAndSettle();
    final feedback = await tester.runAsync(
      state.aiIntegration.recommendation.loadFeedback,
    );
    expect(
      feedback!.entries.any((entry) => entry.title == 'Title only'),
      isTrue,
    );
    expect(
      find.byKey(const ValueKey('recommendation-info-dialog')),
      findsNothing,
    );
    expect(_card('Matched card'), findsOneWidget);
    expect(completion.calls, 1);
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'primary callbacks retain title-only items and keyboard works in $brightness',
      (tester) async {
        configureView(tester);
        final opened = <TmdbItem>[];
        final searched = <String>[];
        await _mount(
          tester,
          state,
          brightness: brightness,
          onOpenItem: opened.add,
          onSearchTitle: searched.add,
        );
        await _waitFor(
          tester,
          () => _card('Matched card').evaluate().isNotEmpty,
        );
        await tester.tap(_card('Matched card'));
        await tester.tap(_card('Title only'));
        expect(opened.map((item) => item.tmdbId), [501, 0]);
        expect(opened.first.mediaType, TmdbMediaType.movie);
        expect(opened.last.title, 'Title only');
        expect(opened.last.identity, isNull);
        expect(searched, isEmpty);
        opened.clear();
        searched.clear();

        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(opened.single.title, 'Matched card');
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(opened.map((item) => item.title), [
          'Matched card',
          'Title only',
        ]);
        expect(opened.last.identity, isNull);
        expect(searched, isEmpty);
        expect(completion.calls, 1);
        expect(find.byType(AiRecommendationSection), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
