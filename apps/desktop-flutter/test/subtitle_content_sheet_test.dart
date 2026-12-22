import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/audio_ai/srt_cues.dart';
import 'package:webhtv_pc/ui/subtitle_content_sheet.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

ThemeData _captureTheme(Brightness brightness) {
  final theme = buildAppTheme(brightness);
  final text = theme.textTheme.apply(fontFamily: 'FixtureCJK');
  final button = WidgetStatePropertyAll(text.labelLarge);
  return theme.copyWith(
    primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: 'FixtureCJK'),
    textTheme: text,
    inputDecorationTheme: theme.inputDecorationTheme.copyWith(
      labelStyle: text.bodyMedium,
      hintStyle: text.bodyMedium,
      floatingLabelStyle: text.bodySmall,
    ),
    textButtonTheme: TextButtonThemeData(
      style: theme.textButtonTheme.style?.copyWith(textStyle: button),
    ),
    chipTheme: theme.chipTheme.copyWith(
      labelStyle: theme.chipTheme.labelStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
      secondaryLabelStyle: theme.chipTheme.secondaryLabelStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
    ),
  );
}

const _primary = SrtDocument(
  source: '',
  cues: [
    SrtCue(index: 1, startMs: 3000, endMs: 3500, text: 'Short hi!'),
    SrtCue(index: 2, startMs: 1000, endMs: 9000, text: 'Long Hi line'),
    SrtCue(index: 3, startMs: 9500, endMs: 10000, text: 'Last line'),
  ],
);
const _secondary = SrtDocument(
  source: '',
  cues: [
    SrtCue(index: 1, startMs: 1000, endMs: 2000, text: '次轨第一句'),
    SrtCue(index: 2, startMs: 2000, endMs: 4000, text: '次轨第二句'),
  ],
);
Finder _part(String suffix) => find.byKey(ValueKey('subtitle-content-$suffix'));

void main() {
  late ValueNotifier<Duration> position;
  late List<Duration> seeks;
  setUp(() {
    position = ValueNotifier(Duration.zero);
    seeks = [];
    addTearDown(position.dispose);
  });
  Future<void> showSheet(
    WidgetTester tester, {
    SrtDocument? primary = _primary,
    SrtDocument? secondary = _secondary,
    int offset = 0,
    Brightness brightness = Brightness.dark,
    ValueNotifier<Duration>? playback,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        home: Scaffold(
          body: SubtitleContentSheet(
            primary: primary,
            secondary: secondary,
            positionListenable: playback ?? position,
            durationMs: 10000,
            timeOffsetMs: offset,
            onSeek: seeks.add,
            dismissOnSeek: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'merges equal starts and filters primary, secondary and keyword',
    (tester) async {
      await showSheet(tester);
      expect(find.text('共 4 行'), findsOneWidget);
      expect(
        find.descendant(
          of: _part('row-0'),
          matching: find.text('Long Hi line'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _part('row-0'), matching: find.text('次轨第一句')),
        findsOneWidget,
      );
      await tester.tap(find.text('主轨'));
      await tester.pumpAndSettle();
      expect(find.text('共 3 行'), findsOneWidget);
      expect(find.text('次轨第一句'), findsNothing);
      await tester.tap(find.text('次轨'));
      await tester.pumpAndSettle();
      expect(find.text('共 2 行'), findsOneWidget);
      expect(find.text('Long Hi line'), findsNothing);
      await tester.tap(find.text('双轨'));
      await tester.enterText(_part('search'), ' HI ');
      await tester.pumpAndSettle();
      expect(find.text('2 / 4 行'), findsOneWidget);
      final text = tester.widget<Text>(find.text('Long Hi line'));
      final spans = (text.textSpan! as TextSpan).children!
          .whereType<TextSpan>();
      expect(
        spans.where((s) => s.style?.backgroundColor != null).map((s) => s.text),
        ['Hi'],
      );
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      expect(find.text('共 4 行'), findsOneWidget);
    },
  );

  testWidgets(
    'overlap remains active after a newer short cue ends and gaps clear',
    (tester) async {
      await showSheet(tester, offset: 2000);
      bool active(int i) =>
          tester.widget<Semantics>(_part('row-$i')).properties.selected!;
      position.value = const Duration(milliseconds: 5200);
      await tester.pumpAndSettle();
      expect(active(0), isTrue);
      expect(active(2), isTrue);
      position.value = const Duration(milliseconds: 6200);
      await tester.pumpAndSettle();
      expect(active(0), isTrue);
      expect(active(2), isFalse);
      position.value = const Duration(milliseconds: 11200);
      await tester.pumpAndSettle();
      expect(active(0), isFalse);
      expect(active(3), isFalse);
      expect(find.text('偏移 +2.0s'), findsOneWidget);
    },
  );

  testWidgets('Unicode case matching retains original safe highlight ranges', (
    tester,
  ) async {
    const text = '😀İSTANBUL 中文 Σ ẞ 𐐀xİ';
    const document = SrtDocument(
      source: '',
      cues: [SrtCue(index: 1, startMs: 1000, endMs: 2000, text: text)],
    );
    await showSheet(tester, primary: document, secondary: null);
    final cases = <String, List<String>>{
      'i': ['İ', 'İ'],
      'σ': ['Σ'],
      'ß': ['ẞ'],
      '𐐨': ['𐐀'],
      '中文': ['中文'],
      'xi': ['xİ'],
    };
    for (final item in cases.entries) {
      await tester.enterText(_part('search'), item.key);
      await tester.pumpAndSettle();
      expect(find.text('1 / 1 行'), findsOneWidget);
      final rendered = tester.widget<Text>(find.text(text));
      final spans = (rendered.textSpan! as TextSpan).children!
          .whereType<TextSpan>();
      expect(
        spans
            .where((span) => span.style?.backgroundColor != null)
            .map((span) => span.text),
        item.value,
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('offset seeks clamp to zero and duration without dismissing', (
    tester,
  ) async {
    await showSheet(tester, offset: 2000);
    await tester.tap(_part('row-0'));
    await tester.tap(_part('row-3'));
    await showSheet(tester, offset: -2000);
    await tester.tap(_part('row-0'));
    expect(seeks, [
      const Duration(seconds: 3),
      const Duration(seconds: 10),
      Duration.zero,
    ]);
    expect(_part('sheet'), findsOneWidget);
  });

  testWidgets('empty tracks and no matches have distinct recovery copy', (
    tester,
  ) async {
    await showSheet(tester, primary: null, secondary: null);
    expect(find.text('当前没有可浏览的外挂文本字幕'), findsOneWidget);
    expect(find.textContaining('SRT、ASS、SSA、VTT'), findsOneWidget);
    await showSheet(tester);
    await tester.enterText(_part('search'), 'not present');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的字幕'), findsOneWidget);
    expect(find.text('0 / 4 行'), findsOneWidget);
  });

  testWidgets('rebinds listeners and leaves no listener after disposal', (
    tester,
  ) async {
    final replacement = ValueNotifier(const Duration(milliseconds: 3200));
    addTearDown(replacement.dispose);
    await showSheet(tester);
    await showSheet(tester, playback: replacement);
    position.value = const Duration(seconds: 10);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Semantics>(_part('row-2')).properties.selected,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    replacement.value = Duration.zero;
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'virtualized follow pauses on manual scroll and can be restored',
    (tester) async {
      final document = SrtDocument(
        source: '',
        cues: List.generate(
          1000,
          (i) => SrtCue(
            index: i + 1,
            startMs: i * 1000,
            endMs: (i + 1) * 1000,
            text: 'line $i',
          ),
        ),
      );
      position.value = const Duration(milliseconds: 400500);
      await showSheet(tester, primary: document, secondary: null);
      expect(_part('row-400').hitTestable(), findsOneWidget);
      expect(_part('row-0'), findsNothing);
      await tester.drag(_part('list'), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.text('跟随播放'), findsOneWidget);
      final scroll = tester.widget<ListView>(_part('list')).controller!;
      final paused = scroll.offset;
      position.value = const Duration(milliseconds: 800500);
      await tester.pumpAndSettle();
      expect(scroll.offset, paused);
      await tester.tap(_part('follow'));
      await tester.pumpAndSettle();
      expect(_part('row-800').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('glass API supports keyboard seek, dismissal and close', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSubtitleContentSheet(
                context,
                primary: _primary,
                secondary: _secondary,
                positionListenable: position,
                durationMs: 10000,
                timeOffsetMs: 0,
                onSeek: seeks.add,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final text = find.descendant(
      of: _part('row-0'),
      matching: find.text('Long Hi line'),
    );
    Focus.of(tester.element(text)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(seeks, [const Duration(seconds: 1)]);
    expect(_part('sheet'), findsNothing);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(_part('sheet'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'new panel captures ${brightness.name} at narrow width without overflow',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final captureDir = Platform.environment['SUBTITLE_CONTENT_CAPTURE'];
        if (captureDir != null) {
          await tester.runAsync(() => loadFixtureFonts());
          expectFontsAvailableOrSkip();
        }
        final root = GlobalKey();
        final theme = captureDir == null
            ? buildAppTheme(brightness)
            : _captureTheme(brightness);
        position.value = const Duration(milliseconds: 1500);
        await tester.pumpWidget(
          RepaintBoundary(
            key: root,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme,
              home: Scaffold(
                backgroundColor: theme.colorScheme.surface,
                body: Builder(
                  builder: (context) => Center(
                    child: TextButton(
                      onPressed: () => showSubtitleContentSheet(
                        context,
                        primary: _primary,
                        secondary: _secondary,
                        positionListenable: position,
                        durationMs: 10000,
                        timeOffsetMs: 0,
                        onSeek: seeks.add,
                      ),
                      child: const Text('打开字幕内容'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('打开字幕内容'));
        await tester.pumpAndSettle();
        expect(_part('search').hitTestable(), findsOneWidget);
        expect(find.text('双轨').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (captureDir != null) {
          await tester.runAsync(() async {
            final boundary =
                root.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage();
            try {
              final data = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              File('$captureDir/subtitle-content-${brightness.name}-after.png')
                ..parent.createSync(recursive: true)
                ..writeAsBytesSync(
                  data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  ),
                );
            } finally {
              image.dispose();
            }
          });
        }
      },
    );
  }
}
