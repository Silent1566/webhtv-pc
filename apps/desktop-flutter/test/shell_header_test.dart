import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/glass_chrome.dart';
import 'package:webhtv_pc/ui/glass_surface.dart';
import 'package:webhtv_pc/ui/shell_header.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

void main() {
  late GlobalKey stationKey;
  late List<String> actions;

  setUpAll(() async {
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });

  setUp(() {
    stationKey = GlobalKey();
    actions = [];
  });

  Widget header({
    String? configName = '本地演示',
    String? siteName = '甲[影视]',
    bool canSelectSite = true,
    String? error,
    String? diagnostics,
    GlassTopBarBackdrop backdrop = GlassTopBarBackdrop.flatSurface,
  }) => ShellHeader(
    brandMark: const SizedBox(
      key: ValueKey('user-brand'),
      width: 30,
      height: 30,
      child: FlutterLogo(),
    ),
    title: '最近观看',
    backdrop: backdrop,
    onOpenConfig: () => actions.add('config'),
    onOpenSitePicker: () => actions.add('site'),
    sitePickerButtonKey: stationKey,
    onOpenPush: () => actions.add('push'),
    canSelectSite: canSelectSite,
    version: '0.1.0',
    configName: configName,
    siteName: siteName,
    webHomeLoadError: error,
    diagnosticsSummary: diagnostics,
  );

  Future<void> pumpHeader(
    WidgetTester tester,
    Widget child, {
    double width = 1280,
    double scale = 1,
    Brightness brightness = Brightness.dark,
    GlobalKey? boundary,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 160);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 160),
            textScaler: TextScaler.linear(scale),
          ),
          child: Scaffold(
            body: RepaintBoundary(
              key: boundary,
              child: Align(alignment: Alignment.topCenter, child: child),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'floating header identifies current page and user brand within 64px',
    (tester) async {
      await pumpHeader(tester, header());
      expect(find.byKey(const ValueKey('user-brand')), findsOneWidget);
      expect(find.text('最近观看'), findsOneWidget);
      expect(find.text('v0.1.0'), findsOneWidget);
      expect(tester.getSize(find.byType(ShellHeader)).height, 64);
      final surface = tester.getRect(find.byType(GlassSurface));
      expect(surface.left, greaterThan(0));
      expect(surface.top, greaterThan(0));
      expect(surface.bottom, lessThan(64));
      final material = tester.widget<GlassSurface>(find.byType(GlassSurface));
      expect(material.radius, greaterThan(0));
      expect(material.rimAlpha, 0);
    },
  );

  testWidgets(
    'config and station retain exact labels tooltips and actual anchor callbacks',
    (tester) async {
      await pumpHeader(tester, header());
      expect(find.widgetWithText(TextButton, '配置：本地演示'), findsOneWidget);
      expect(find.byTooltip('当前配置：本地演示'), findsOneWidget);
      expect(find.byTooltip('站点：甲[影视]'), findsOneWidget);
      expect(stationKey.currentWidget, isA<TextButton>());
      await tester.tap(find.widgetWithText(TextButton, '配置：本地演示'));
      await tester.tap(find.byKey(stationKey));
      await tester.tap(find.byKey(const ValueKey('topbar-push')));
      expect(actions, ['config', 'site', 'push']);
      final actualButton =
          stationKey.currentContext!.findRenderObject() as RenderBox;
      expect(actualButton.size.width, greaterThan(48));
      expect(
        actualButton.localToGlobal(Offset.zero),
        tester.getTopLeft(find.byKey(stationKey)),
      );
    },
  );

  testWidgets(
    'without a config push stays active while station selection is disabled',
    (tester) async {
      await pumpHeader(
        tester,
        header(configName: null, siteName: null, canSelectSite: false),
      );
      expect(find.widgetWithText(TextButton, '导入配置'), findsOneWidget);
      expect(find.byTooltip('未导入配置'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '选择站点'), findsOneWidget);
      expect(
        tester.widget<TextButton>(find.byKey(stationKey)).onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('topbar-push')));
      await tester.tap(find.widgetWithText(TextButton, '导入配置'));
      expect(actions, ['push', 'config']);
    },
  );

  testWidgets(
    'real load error and diagnostics remain discoverable without invented status',
    (tester) async {
      await pumpHeader(
        tester,
        header(
          error: 'fixture HTML parse failure',
          diagnostics: 'fixture diagnostic details',
        ),
      );
      expect(find.byKey(const ValueKey('webhome-load-error')), findsOneWidget);
      expect(find.byTooltip('fixture HTML parse failure'), findsOneWidget);
      expect(find.text('载入HTML源失败'), findsOneWidget);
      expect(find.byTooltip('fixture diagnostic details'), findsOneWidget);
      await pumpHeader(tester, header());
      expect(find.byKey(const ValueKey('webhome-load-error')), findsNothing);
      expect(find.byIcon(Icons.info_outline), findsNothing);
    },
  );

  for (final scale in [1.0, 1.5, 2.2]) {
    testWidgets(
      '480px long names at text scale $scale keep all actions reachable',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpHeader(
          tester,
          header(
            configName: '这是一个特别长的用户配置名称，用于覆盖紧凑宽度',
            siteName: '这是一个特别长的用户站点名称[影视]',
            error: 'fixture error',
            diagnostics: 'fixture diagnostics',
          ),
          width: 480,
          scale: scale,
        );
        expect(tester.takeException(), isNull);
        final buttons = find.byType(TextButton);
        expect(buttons, findsNWidgets(3));
        for (final button in buttons.evaluate()) {
          final finder = find.byWidget(button.widget);
          final rect = tester.getRect(finder);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(480));
          expect(rect.height, greaterThanOrEqualTo(48));
          await tester.tap(finder);
        }
        expect(actions, ['config', 'site', 'push']);
        expect(find.byTooltip('当前配置：这是一个特别长的用户配置名称，用于覆盖紧凑宽度'), findsOneWidget);
        expect(find.byTooltip('站点：这是一个特别长的用户站点名称[影视]'), findsOneWidget);
        expect(
          tester.getSemantics(find.byKey(stationKey)).label,
          contains('站点：这是一个特别长的用户站点名称[影视]'),
        );
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'hover and keyboard preserve the stable station anchor and activate actions',
    (tester) async {
      await pumpHeader(tester, header());
      final before = tester.getRect(find.byKey(stationKey));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getCenter(find.byKey(stationKey)),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(find.byKey(stationKey)), before);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(actions, ['config']);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(actions, ['config', 'site']);
      await mouse.removePointer();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'floating material samples content once and flat surfaces do not sample',
    (tester) async {
      await pumpHeader(tester, header(backdrop: GlassTopBarBackdrop.content));
      expect(find.byType(BackdropFilter), findsOneWidget);
      await pumpHeader(tester, header());
      expect(find.byType(BackdropFilter), findsNothing);
      await pumpHeader(tester, const GlassTopBar(child: SizedBox()));
      expect(tester.getSize(find.byType(GlassTopBar)).height, 64);
      expect(find.byType(GlassSurface), findsNothing);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'header control and diagnostic ink contrast in ${brightness.name}',
      (tester) async {
        await pumpHeader(
          tester,
          header(error: 'fixture error', diagnostics: 'fixture diagnostics'),
          brightness: brightness,
        );
        final theme = Theme.of(tester.element(find.byKey(stationKey)));
        final surface = theme.colorScheme.surface;
        double contrast(Color ink) {
          final foreground = ink.computeLuminance();
          final background = surface.computeLuminance();
          return foreground > background
              ? (foreground + .05) / (background + .05)
              : (background + .05) / (foreground + .05);
        }

        final control = theme.textButtonTheme.style!.foregroundColor!.resolve(
          {},
        )!;
        expect(contrast(control), greaterThanOrEqualTo(4.5));
        expect(
          contrast(theme.colorScheme.onSurfaceVariant),
          greaterThanOrEqualTo(4.5),
        );
        expect(contrast(theme.colorScheme.error), greaterThanOrEqualTo(4.5));
      },
    );
  }

  final captureDir = Platform.environment['SHELL_HEADER_CAPTURE'];
  if (captureDir != null) {
    for (final brightness in Brightness.values) {
      for (final width in [1280.0, 480.0]) {
        testWidgets('capture header ${brightness.name} at $width', (
          tester,
        ) async {
          final boundary = GlobalKey();
          await pumpHeader(
            tester,
            header(
              configName: '本地演示 · 这是一个很长的配置名称',
              siteName: '甲[影视] · 这是一个很长的站点名称',
              error: '本地演示：HTML 源载入失败',
              diagnostics: '本地演示：1 条导入诊断',
            ),
            width: width,
            scale: width == 480 ? 1.5 : 1,
            brightness: brightness,
            boundary: boundary,
          );
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final render =
                boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary;
            final image = await render.toImage();
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              await Directory(captureDir).create(recursive: true);
              await File(
                '$captureDir/header-${brightness.name}-${width.toInt()}-after.png',
              ).writeAsBytes(bytes.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        });
      }
    }
  }
}
