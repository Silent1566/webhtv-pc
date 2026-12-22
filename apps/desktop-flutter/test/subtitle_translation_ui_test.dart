import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/audio_ai/srt_cues.dart';
import 'package:webhtv_pc/core/subtitle_translation.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/subtitle_translation_service.dart';
import 'package:webhtv_pc/services/subtitle_translation_settings_store.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/glass_dialog.dart';
import 'package:webhtv_pc/ui/subtitle_translation.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

const translationCaptureKey = ValueKey('translation-capture-root');
const translationFixtureDocument = SrtDocument(
  source: 'fixture',
  cues: [
    SrtCue(index: 1, startMs: 0, endMs: 1000, text: 'Hello, captain.'),
    SrtCue(
      index: 2,
      startMs: 2000,
      endMs: 3000,
      text: 'The stars are bright tonight.',
    ),
  ],
);

/// Widget regressions isolate asynchronous platform I/O. Atomic persistence is
/// exercised by subtitle_translation_settings_test.dart with real temporary files.
class _MemoryTranslationStore extends SubtitleTranslationSettingsStore {
  _MemoryTranslationStore({required super.path});
  @override
  Future<void> load() async {}
  @override
  Future<bool> save(SubtitleTranslationSettings next) async {
    settings = next;
    return true;
  }
}

class TranslationFixture {
  TranslationFixture(
    this.root,
    this.state,
    this.store,
    this.session,
    this.sent,
  );
  final Directory root;
  final AppState state;
  final SubtitleTranslationSettingsStore store;
  final SubtitleTranslationSession session;
  final List<int> sent;
  bool current = true;
  String? appliedText, appliedFormat;
  Future<void> apply(String text, String format) async {
    appliedText = text;
    appliedFormat = format;
  }

  void dispose() {
    session.dispose();
    state.dispose();
    if (root.existsSync()) root.deleteSync(recursive: true);
  }
}

Future<TranslationFixture> createTranslationFixture() async {
  final root = Directory.systemTemp.createTempSync(
    'webhtv-subtranslate-ui-test',
  );
  final paths = AppPaths.resolve(
    overrides: {
      'config': '${root.path}/config',
      'data': '${root.path}/data',
      'cache': '${root.path}/cache',
      'state': '${root.path}/logs',
    },
  );
  final store = _MemoryTranslationStore(
    path: '${paths.configDir}/subtitle-translation.json',
  );
  await store.load();
  await store.save(
    SubtitleTranslationSettings(
      selectedServiceId: 'fixture',
      targetLanguage: 'zh-CN',
      services: const [
        SubtitleTranslationServiceConfig(
          id: 'fixture',
          name: '本地翻译服务',
          protocol: SubtitleTranslationProtocol.custom,
          endpoint: 'http://127.0.0.1:9',
          apiKey: 'private-fixture-key',
        ),
      ],
    ),
  );
  final sent = <int>[];
  final session = SubtitleTranslationSession(
    settingsStore: store,
    service: SubtitleTranslationService(
      translateBatch:
          ({
            required service,
            required cues,
            required targetLanguage,
            required cancellation,
          }) async {
            sent.addAll(cues.map((c) => c.index));
            return {
              for (final cue in cues)
                cue.index: cue.index == 1 ? '你好，船长。' : '今晚的星空很明亮。',
            };
          },
      minRequestInterval: Duration.zero,
    ),
  );
  return TranslationFixture(
    root,
    AppState(paths: paths, log: LogService()),
    store,
    session,
    sent,
  );
}

Future<void> mountTranslationFixture(
  WidgetTester tester,
  TranslationFixture fixture, {
  Brightness brightness = Brightness.dark,
  Size size = const Size(1024, 640),
  double textScale = 1,
  Future<String?> Function(String format)? picker,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness).copyWith(
        textTheme: buildAppTheme(brightness).textTheme
            .apply(fontFamily: 'FixtureCJK'),
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: RepaintBoundary(key: translationCaptureKey, child: child!),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () {
                if (picker == null) {
                  showSubtitleTranslationSheet(
                    context,
                    state: fixture.state,
                    session: fixture.session,
                    document: translationFixtureDocument,
                    format: 'srt',
                    renderTranslated:
                        translationFixtureDocument.withTranslations,
                    isCurrent: () => fixture.current,
                    onApply: fixture.apply,
                  );
                } else {
                  showGlassSheet<void>(
                    context: context,
                    builder: (_) => SubtitleTranslationSheet(
                      state: fixture.state,
                      session: fixture.session,
                      store: fixture.store,
                      document: translationFixtureDocument,
                      format: 'srt',
                      renderTranslated:
                          translationFixtureDocument.withTranslations,
                      isCurrent: () => fixture.current,
                      onApply: fixture.apply,
                      pickExportPath: picker,
                    ),
                  );
                }
              },
              child: const Text('打开翻译'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开翻译'));
  await tester.pumpAndSettle();
}

Future<void> startFixtureTranslation(
  WidgetTester tester, {
  bool realtime = false,
}) async {
  await tester.ensureVisible(
    find.byKey(const ValueKey('subtitle-translation-consent')),
  );
  await tester.tap(find.byKey(const ValueKey('subtitle-translation-consent')));
  await tester.pump();
  await tester.tap(
    find.byKey(
      ValueKey(
        realtime
            ? 'subtitle-translation-realtime-start'
            : 'subtitle-translation-track-start',
      ),
    ),
  );
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 10));
}

void main() {
  testWidgets(
    'changing recipient after completion discards the old result and consent',
    (tester) async {
      final fixture = (await tester.runAsync(createTranslationFixture))!;
      addTearDown(fixture.dispose);
      await mountTranslationFixture(tester, fixture);
      await startFixtureTranslation(tester);
      expect(fixture.session.translations, isNotNull);
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('MyMemory（公共）').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(fixture.session.translations, isNull);
      expect(fixture.store.settings.selectedServiceId, 'mymemory');
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('subtitle-translation-consent')),
            )
            .value,
        isFalse,
      );
    },
  );

  setUpAll(() async {
    await loadFixtureFonts();
    await loadFixtureFonts(cjkFamily: 'Roboto');
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
  });
  testWidgets('capture translation sheet at desktop and narrow bright theme', (
    tester,
  ) async {
    final prefix = Platform.environment['WEBHTV_SUBTRANSLATE_CAPTURE'];
    if (prefix == null || prefix.isEmpty) return;
    final dark = (await tester.runAsync(createTranslationFixture))!;
    addTearDown(dark.dispose);
    await mountTranslationFixture(tester, dark, brightness: Brightness.dark);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(translationCaptureKey),
      );
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$prefix-dark-desktop.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    await tester.tap(
      find.byKey(const ValueKey('subtitle-translation-settings')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(translationCaptureKey),
      );
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$prefix-settings-dark.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    final light = (await tester.runAsync(createTranslationFixture))!;
    addTearDown(light.dispose);
    await mountTranslationFixture(
      tester,
      light,
      brightness: Brightness.light,
      size: const Size(400, 620),
      textScale: 1.2,
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(translationCaptureKey),
      );
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$prefix-light-narrow.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    await tester.tap(
      find.byKey(const ValueKey('subtitle-translation-settings')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(translationCaptureKey),
      );
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$prefix-settings-light-narrow.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  });

  testWidgets(
    'opening a translation sheet never sends text before explicit consent',
    (tester) async {
      final fixture = (await tester.runAsync(createTranslationFixture))!;
      addTearDown(fixture.dispose);
      await mountTranslationFixture(tester, fixture);
      expect(fixture.sent, isEmpty);
      expect(find.textContaining('127.0.0.1'), findsWidgets);
      expect(find.textContaining('private-fixture-key'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('subtitle-translation-track-start')),
            )
            .onPressed,
        isNull,
      );
      await startFixtureTranslation(tester);
      expect(fixture.sent, [1, 2]);
      expect(fixture.session.translations, {1: '你好，船长。', 2: '今晚的星空很明亮。'});
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-apply')),
      );
      await tester.pumpAndSettle();
      expect(fixture.appliedText, contains('你好，船长。'));
      expect(fixture.appliedFormat, 'srt');
    },
  );

  testWidgets(
    'closing and reopening the same document keeps realtime active and stoppable',
    (tester) async {
      final fixture = (await tester.runAsync(createTranslationFixture))!;
      addTearDown(fixture.dispose);
      await mountTranslationFixture(tester, fixture);
      await startFixtureTranslation(tester, realtime: true);
      expect(fixture.session.caption.value, '你好，船长。');
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-close')),
      );
      await tester.pumpAndSettle();
      expect(fixture.session.running, isTrue);
      fixture.session.updatePosition(2100);
      await tester.pump();
      expect(fixture.session.caption.value, '今晚的星空很明亮。');
      await tester.tap(find.text('打开翻译'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subtitle-translation-stop')));
      await tester.pump();
      expect(fixture.session.running, isFalse);
      expect(fixture.session.caption.value, '');
    },
  );

  testWidgets(
    'Escape closes the panel without stopping the user-enabled session',
    (tester) async {
      final fixture = (await tester.runAsync(createTranslationFixture))!;
      addTearDown(fixture.dispose);
      await mountTranslationFixture(tester, fixture);
      await startFixtureTranslation(tester, realtime: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleTranslationSheet), findsNothing);
      expect(fixture.session.running, isTrue);
    },
  );

  testWidgets(
    'export picker completion after a track switch never writes old text',
    (tester) async {
      final fixture = (await tester.runAsync(createTranslationFixture))!;
      addTearDown(fixture.dispose);
      final picked = Completer<String?>();
      await mountTranslationFixture(
        tester,
        fixture,
        picker: (_) => picked.future,
      );
      await startFixtureTranslation(tester);
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-export')),
      );
      await tester.pump();
      fixture.current = false;
      fixture.session.stop();
      final target = File(
        '${fixture.root.path}/config/subtitle-translated.srt',
      );
      picked.complete('${fixture.root.path}/config');
      await tester.pump();
      expect(target.existsSync(), isFalse);
    },
  );

  testWidgets(
    'translation service management adds masked independent custom settings',
    (tester) async {
      final fixture = (await tester.runAsync(createTranslationFixture))!;
      addTearDown(fixture.dispose);
      final global = fixture.state.aiConfig.toJson();
      await mountTranslationFixture(tester, fixture);
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-add-service')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('subtitle-translation-service-name')),
        '新服务',
      );
      await tester.enterText(
        find.byKey(const ValueKey('subtitle-translation-service-endpoint')),
        'http://127.0.0.1:9',
      );
      await tester.enterText(
        find.byKey(const ValueKey('subtitle-translation-service-key')),
        'masked-secret',
      );
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('subtitle-translation-service-save')),
            )
            .onPressed,
        isNotNull,
        reason: 'a valid local custom service should be savable',
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('subtitle-translation-service-key')),
            )
            .obscureText,
        isTrue,
      );
      await tester.tap(
        find.byKey(const ValueKey('subtitle-translation-service-save')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('subtitle-translation-service-save')),
        findsNothing,
        reason: 'save must dismiss a valid service editor',
      );
      expect(fixture.store.error, isNull);
      expect(
        fixture.store.settings.services.any(
          (s) => s.name == '新服务' && s.apiKey == 'masked-secret',
        ),
        isTrue,
        reason:
            'stored services: ${fixture.store.settings.services.map((s) => s.name).toList()}',
      );
      expect(fixture.state.aiConfig.toJson(), global);
      expect(fixture.sent, isEmpty);
    },
  );
}
