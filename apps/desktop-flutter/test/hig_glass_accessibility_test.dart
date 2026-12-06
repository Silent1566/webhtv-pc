import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/glass_chrome.dart';
import 'package:webhtv_pc/ui/glass_surface.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'support/test_fonts.dart';

const _viewport = Size(960, 620);
const _surfaceKey = ValueKey('glass');
const _childKey = ValueKey('glass-child');

ThemeData _theme(Brightness brightness) {
  final base = buildAppTheme(brightness);
  return base.copyWith(
    textTheme: base.textTheme.apply(
      fontFamily: 'FixtureCJK',
      fontFamilyFallback: const ['FixtureCJK'],
    ),
  );
}

Widget _host({
  required Brightness brightness,
  required Widget child,
  bool highContrast = false,
  bool disableAnimations = false,
  bool accessibleNavigation = false,
}) => MaterialApp(
  theme: _theme(brightness),
  home: MediaQuery(
    data: MediaQueryData(
      size: _viewport,
      highContrast: highContrast,
      disableAnimations: disableAnimations,
      accessibleNavigation: accessibleNavigation,
      textScaler: TextScaler.noScaling,
    ),
    child: Scaffold(body: Center(child: child)),
  ),
);

List<BoxDecoration> _decorations(Finder root) => find
    .descendant(of: root, matching: find.byType(DecoratedBox))
    .evaluate()
    .map((element) => (element.widget as DecoratedBox).decoration)
    .whereType<BoxDecoration>()
    .toList();

Widget _surface({bool artistic = false, bool lowCost = false}) => GlassSurface(
  key: _surfaceKey,
  blurSigma: lowCost
      ? 0
      : artistic
      ? 40
      : null,
  saturation: lowCost
      ? 1
      : artistic
      ? 2
      : null,
  tintAlpha: artistic ? .08 : null,
  rimAlpha: artistic ? .9 : null,
  sheenAlpha: artistic ? .7 : null,
  borderRadius: const BorderRadius.only(
    topLeft: Radius.circular(24),
    bottomRight: Radius.circular(10),
  ),
  padding: const EdgeInsets.fromLTRB(17, 13, 19, 11),
  child: Semantics(
    label: '播放控制',
    button: true,
    child: const SizedBox(key: _childKey, width: 180, height: 60),
  ),
);

void _expectOpaqueSurface(WidgetTester tester, Brightness brightness) {
  final root = find.byKey(_surfaceKey);
  expect(
    tester
        .widgetList<BackdropFilter>(
          find.descendant(of: root, matching: find.byType(BackdropFilter)),
        )
        .every((filter) => !filter.enabled),
    isTrue,
  );
  expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
  final decorations = _decorations(root);
  expect(decorations, hasLength(1));
  expect(
    decorations.single.color,
    _theme(brightness).colorScheme.surface.withValues(alpha: 1),
  );
  expect(decorations.single.border, isNull);
  expect(decorations.single.gradient, isNull);
}

void main() {
  setUpAll(loadFixtureFonts);

  for (final brightness in Brightness.values) {
    for (final variant in ['default', 'artistic', 'low-cost']) {
      testWidgets(
        'highContrast ${brightness.name} $variant is opaque without effects',
        (tester) async {
          await tester.pumpWidget(
            _host(
              brightness: brightness,
              highContrast: true,
              child: _surface(
                artistic: variant == 'artistic',
                lowCost: variant == 'low-cost',
              ),
            ),
          );
          _expectOpaqueSurface(tester, brightness);
          expect(tester.getSize(find.byKey(_childKey)), const Size(180, 60));
          expect(find.bySemanticsLabel('播放控制'), findsOneWidget);
        },
      );
    }

    testWidgets(
      'normal ${brightness.name} preserves explicit artistic material',
      (tester) async {
        await tester.pumpWidget(
          _host(brightness: brightness, child: _surface(artistic: true)),
        );
        expect(find.byType(BackdropFilter), findsOneWidget);
        final decorations = _decorations(find.byKey(_surfaceKey));
        expect(decorations, hasLength(3));
        expect(decorations.first.color!.a, closeTo(.08, .001));
        expect(decorations.where((d) => d.gradient != null), hasLength(2));
        expect(decorations.where((d) => d.border != null), hasLength(1));
      },
    );

    testWidgets(
      'unrelated preferences ${brightness.name} do not disable transparency',
      (tester) async {
        for (final flags in [(true, false), (false, true), (true, true)]) {
          await tester.pumpWidget(
            _host(
              brightness: brightness,
              disableAnimations: flags.$1,
              accessibleNavigation: flags.$2,
              child: _surface(),
            ),
          );
          expect(find.byType(BackdropFilter), findsOneWidget);
          expect(
            _decorations(find.byKey(_surfaceKey)).first.color!.a,
            lessThan(1),
          );
        }
      },
    );

    testWidgets(
      'highContrast ${brightness.name} preference updates without geometry or semantics changes',
      (tester) async {
        final contrast = ValueNotifier(false);
        addTearDown(contrast.dispose);
        final surface = _surface(artistic: true);
        await tester.pumpWidget(
          _host(
            brightness: brightness,
            child: ValueListenableBuilder<bool>(
              valueListenable: contrast,
              child: surface,
              builder: (context, value, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(highContrast: value),
                child: child!,
              ),
            ),
          ),
        );
        final beforeRect = tester.getRect(find.byKey(_childKey));
        final beforeClip = tester
            .widget<ClipRRect>(find.byType(ClipRRect))
            .borderRadius;
        final beforeSemantics = tester
            .getSemantics(find.bySemanticsLabel('播放控制'))
            .getSemanticsData();
        contrast.value = true;
        await tester.pump();
        _expectOpaqueSurface(tester, brightness);
        expect(tester.getRect(find.byKey(_childKey)), beforeRect);
        expect(
          tester.widget<ClipRRect>(find.byType(ClipRRect)).borderRadius,
          beforeClip,
        );
        final afterSemantics = tester
            .getSemantics(find.bySemanticsLabel('播放控制'))
            .getSemanticsData();
        expect(afterSemantics.label, beforeSemantics.label);
        expect(afterSemantics.flagsCollection, beforeSemantics.flagsCollection);
        expect(afterSemantics.actions, beforeSemantics.actions);
        contrast.value = false;
        await tester.pump();
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(_decorations(find.byKey(_surfaceKey)), hasLength(3));
        expect(tester.getRect(find.byKey(_childKey)), beforeRect);
      },
    );

    testWidgets(
      'normal ${brightness.name} low-cost surface creates no filter',
      (tester) async {
        await tester.pumpWidget(
          _host(brightness: brightness, child: _surface(lowCost: true)),
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      },
    );

    testWidgets(
      'integrated ${brightness.name} chrome background remains noninteractive',
      (tester) async {
        for (final highContrast in [false, true]) {
          var taps = 0;
          await tester.pumpWidget(
            _host(
              brightness: brightness,
              highContrast: highContrast,
              child: SizedBox(
                width: 300,
                height: 100,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => taps++,
                      ),
                    ),
                    const GlassTopBar(
                      key: _surfaceKey,
                      style: GlassTopBarStyle.integrated,
                      child: SizedBox(),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.tapAt(
            tester.getTopLeft(find.byKey(_surfaceKey)) + const Offset(10, 10),
          );
          expect(taps, 1);
        }
      },
    );

    for (final wrapper in ['surface', 'integrated chrome']) {
      testWidgets(
        'highContrast ${brightness.name} $wrapper retains input state',
        (tester) async {
          final contrast = ValueNotifier(false);
          addTearDown(contrast.dispose);
          const input = SizedBox(width: 160, child: TextField());
          final content = wrapper == 'surface'
              ? const GlassSurface(child: input)
              : const GlassTopBar(
                  style: GlassTopBarStyle.integrated,
                  child: input,
                );
          await tester.pumpWidget(
            _host(
              brightness: brightness,
              child: ValueListenableBuilder<bool>(
                valueListenable: contrast,
                child: content,
                builder: (context, value, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(highContrast: value),
                  child: child!,
                ),
              ),
            ),
          );
          await tester.enterText(find.byType(TextField), '保留搜索');
          final before = tester.state<EditableTextState>(
            find.byType(EditableText),
          );
          const selection = TextSelection(baseOffset: 1, extentOffset: 3);
          before.widget.controller.selection = selection;
          await tester.pump();
          contrast.value = true;
          await tester.pump();
          expect(
            tester.state<EditableTextState>(find.byType(EditableText)),
            same(before),
          );
          expect(find.text('保留搜索'), findsOneWidget);
          expect(before.widget.controller.selection, selection);
          expect(before.widget.focusNode.hasFocus, isTrue);
          contrast.value = false;
          await tester.pump();
          expect(
            tester.state<EditableTextState>(find.byType(EditableText)),
            same(before),
          );
          expect(find.text('保留搜索'), findsOneWidget);
          expect(before.widget.controller.selection, selection);
          expect(before.widget.focusNode.hasFocus, isTrue);
        },
      );
    }

    for (final style in GlassTopBarStyle.values) {
      testWidgets(
        'highContrast ${brightness.name} ${style.name} chrome covers content without movement',
        (tester) async {
          final contrast = ValueNotifier(false);
          addTearDown(contrast.dispose);
          final bar = GlassTopBar(
            backdrop: GlassTopBarBackdrop.content,
            style: style,
            child: const Center(child: Text('媒体库', key: _childKey)),
          );
          await tester.pumpWidget(
            _host(
              brightness: brightness,
              child: ValueListenableBuilder<bool>(
                valueListenable: contrast,
                child: bar,
                builder: (context, value, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(highContrast: value),
                  child: child!,
                ),
              ),
            ),
          );
          final before = tester.getRect(find.byKey(_childKey));
          contrast.value = true;
          await tester.pump();
          expect(
            tester
                .widgetList<BackdropFilter>(find.byType(BackdropFilter))
                .every((filter) => !filter.enabled),
            isTrue,
          );
          expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
          final surface = _theme(brightness).colorScheme.surface
              .withValues(alpha: 1);
          final opaqueBoxes =
              _decorations(find.byType(GlassTopBar))
                  .where((d) => d.color == surface)
                  .length +
              find
                  .descendant(
                    of: find.byType(GlassTopBar),
                    matching: find.byType(ColoredBox),
                  )
                  .evaluate()
                  .where((e) => (e.widget as ColoredBox).color == surface)
                  .length;
          expect(opaqueBoxes, 1);
          expect(tester.getRect(find.byKey(_childKey)), before);
          expect(
            tester.getSize(find.byType(GlassTopBar)).height,
            kGlassTopBarHeight,
          );
        },
      );
    }

    for (final highContrast in [false, true]) {
      final preference = highContrast ? 'high-contrast' : 'normal';
      testWidgets('capture ${brightness.name} $preference glass scenario', (
        tester,
      ) async {
        expectFontsAvailableOrSkip();
        tester.view.physicalSize = _viewport;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          _host(
            brightness: brightness,
            highContrast: highContrast,
            child: RepaintBoundary(
              key: boundaryKey,
              child: const _CaptureScenario(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          final phase = Platform.environment['HIG_GLASS_CAPTURE_PHASE']!;
          expect(['before', 'after'], contains(phase));
          final root = Directory(
            '../../.superpowers/sdd/2026-12-05-apple-hig-refinement/glass',
          );
          await root.create(recursive: true);
          final file = File(
            '${root.path}/$phase-${brightness.name}-$preference.png',
          );
          final png = bytes!.buffer.asUint8List();
          if (Platform.environment['HIG_GLASS_VERIFY_CAPTURE'] == '1') {
            expect(
              png,
              orderedEquals(await file.readAsBytes()),
              reason: 'Final rendering must match saved evidence',
            );
          } else {
            expect(
              file.existsSync(),
              isFalse,
              reason: 'Do not overwrite captured evidence',
            );
            await file.writeAsBytes(png);
          }
        });
      }, skip: Platform.environment['HIG_GLASS_CAPTURE_PHASE'] == null);
    }
  }
}

class _CaptureScenario extends StatelessWidget {
  const _CaptureScenario();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.extension<AppSemanticColors>()!.glassInkSecondary;
    Widget panel(String title, {bool artistic = false, bool lowCost = false}) =>
        GlassSurface(
          tintAlpha: artistic ? .08 : null,
          blurSigma: lowCost
              ? 0
              : artistic
              ? 40
              : null,
          saturation: lowCost
              ? 1
              : artistic
              ? 2
              : null,
          rimAlpha: artistic ? .9 : null,
          sheenAlpha: artistic ? .7 : null,
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            height: 230,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleLarge),
                const SizedBox(height: 24),
                Text('继续观看', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(
                  '第 3 集 · 还有 24 分钟',
                  style: theme.textTheme.bodyMedium?.copyWith(color: secondary),
                ),
                const Spacer(),
                Row(
                  children: [
                    Icon(Icons.play_arrow, color: theme.colorScheme.onSurface),
                    const SizedBox(width: 8),
                    Text('播放', style: theme.textTheme.bodyLarge),
                  ],
                ),
              ],
            ),
          ),
        );
    return SizedBox.expand(
      child: Stack(
        children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Color(0xff456cd5),
                    Color(0xffe9b867),
                    Color(0xff519b82),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
            ),
          ),
          Positioned(
            left: 240,
            top: 0,
            bottom: 0,
            width: 160,
            child: ColoredBox(color: Colors.white.withValues(alpha: .6)),
          ),
          Positioned(
            right: 150,
            top: 0,
            bottom: 0,
            width: 90,
            child: ColoredBox(color: Colors.black.withValues(alpha: .5)),
          ),
          Column(
            children: [
              const GlassTopBar(
                style: GlassTopBarStyle.integrated,
                backdrop: GlassTopBarBackdrop.content,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('WebHTV PC · 播放控制'),
                ),
              ),
              const GlassTopBar(
                style: GlassTopBarStyle.floating,
                backdrop: GlassTopBarBackdrop.content,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('返回媒体库                         搜索影片'),
                ),
              ),
              const SizedBox(height: 52),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: panel('默认玻璃')),
                    const SizedBox(width: 20),
                    Expanded(child: panel('显式艺术参数', artistic: true)),
                    const SizedBox(width: 20),
                    Expanded(child: panel('视频低成本材质', lowCost: true)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
