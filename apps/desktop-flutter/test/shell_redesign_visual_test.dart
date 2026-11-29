import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/desktop_window_frame.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/wallpaper_backdrop.dart';

import 'site_picker_origin_visual_test.dart'
    show StationFixture, loadStationFonts;
import 'support/test_fonts.dart';
import 'support/widget_settle.dart';

const shellEvidence = '../../.local/atrium-shell-evidence/integration';

Future<GlobalKey> mountShellRoot(
  WidgetTester tester,
  StationFixture fixture, {
  Brightness brightness = Brightness.dark,
  Size size = const Size(1280, 800),
  double textScale = 1,
  bool reducedMotion = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('window_manager'),
    (call) async => switch (call.method) {
      'isFullScreen' || 'isMaximized' => false,
      _ => null,
    },
  );
  final boundary = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(brightness),
      builder: (context, child) => RepaintBoundary(
        key: boundary,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reducedMotion,
          ),
          child: WallpaperBackdrop(
            url: fixture.state.config?.wallpaper,
            builder: (context, _) => DesktopWindowFrame(child: child!),
          ),
        ),
      ),
      home: AppShell(state: fixture.state, startup: const StartupArguments()),
    ),
  );
  await settle(tester);
  return boundary;
}

Future<void> captureShellRoot(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) async {
  await tester.runAsync(() async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await render.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final file = File('$shellEvidence/$name.png');
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await file.writeAsBytes(Uint8List.sublistView(bytes));
    } finally {
      image.dispose();
    }
  });
}

void main() {
  final phase = Platform.environment['ATRIUM_SHELL_CAPTURE_PHASE'];
  setUpAll(loadStationFonts);
  for (final brightness in Brightness.values) {
    for (final size in [const Size(1280, 800), const Size(1024, 640)]) {
      testWidgets(
        'actual shell root ${brightness.name} ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          final fixture = (await tester.runAsync(StationFixture.create))!;
          addTearDown(fixture.dispose);
          final boundary = await mountShellRoot(
            tester,
            fixture,
            brightness: brightness,
            size: size,
          );
          expect(find.byType(AppShell), findsOneWidget);
          expect(find.byType(DesktopWindowFrame), findsOneWidget);
          expect(find.byTooltip('关闭'), findsOneWidget);
          expect(find.widgetWithText(TextButton, '站点：甲[影视]'), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (phase != null) {
            expect(phase, anyOf('before', 'after'));
            final name =
                '$phase-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}';
            await captureShellRoot(tester, boundary, name);
            if (!File('$shellEvidence/$name.txt').existsSync()) {
              await tester.runAsync(
                () => File('$shellEvidence/$name.txt').writeAsString(
                  'Actual AppShell + DesktopWindowFrame; $size; ${brightness.name}; DPR=1; scale=1\n'
                  '${describeFixtureFonts()}\n'
                  'StationFixture deterministic local config; mocked empty HTTP list; no external content.\n',
                ),
              );
            }
          }
        },
      );
    }
  }
  testWidgets('actual root hover and keyboard focus remain in stable boxes', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(StationFixture.create))!;
    addTearDown(fixture.dispose);
    fixture.state.database!.upsertFollowing(
      Following(
        seriesKey: 'fixture-unread',
        season: 0,
        siteKey: 'alpha',
        vodId: 'unread',
        vodName: '本地追剧示例',
        latestReleasedEpisode: 3,
      ),
    );
    final boundary = await mountShellRoot(tester, fixture);
    final item = find.byKey(const ValueKey('shell-dock-item-6'));
    final before = tester.getRect(item);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(item));
    await mouse.moveTo(tester.getCenter(item));
    await tester.pumpAndSettle();
    expect(tester.getRect(item), before);
    expect(fixture.state.followingUpdateCount, 1);
    if (phase == 'after') {
      await captureShellRoot(
        tester,
        boundary,
        'after-dark-hover-badge-1280x800',
      );
    }
    await mouse.removePointer();
    final focus = find.descendant(of: item, matching: find.byType(Focus)).first;
    tester.widget<Focus>(focus).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(tester.getRect(item), before);
    if (phase == 'after') {
      await captureShellRoot(tester, boundary, 'after-dark-focus-1280x800');
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(tester.widget<ShellDock>(find.byType(ShellDock)).selectedIndex, 7);
    expect(tester.takeException(), isNull);
  }, skip: phase == 'before');

  for (final scenario in [
    'longnames',
    'no-config',
    'large-text',
    'small-width',
  ]) {
    testWidgets('actual root $scenario', (tester) async {
      final fixture = (await tester.runAsync(
        () => StationFixture.create(empty: scenario == 'no-config'),
      ))!;
      addTearDown(fixture.dispose);
      if (scenario == 'longnames') {
        await tester.runAsync(() async {
          final id = fixture.state.database!.saveConfig(
            name: '本地演示配置名称很长用于验证完整提示与省略行为',
            origin: 'https://fixture.test/long.json',
            json: {
              'sites': [
                {
                  'key': 'long',
                  'name': '本地站点名称很长用于验证站点选择按钮可达性[影视]',
                  'type': 0,
                  'api': 'https://fixture.test/long',
                },
              ],
            },
            siteCount: 1,
            makeActive: false,
          );
          expect(await fixture.state.activateConfigRecord(id), isTrue);
        });
      }
      final boundary = await mountShellRoot(
        tester,
        fixture,
        size: scenario == 'small-width'
            ? const Size(480, 640)
            : const Size(1024, 640),
        textScale: scenario == 'large-text' ? 1.4 : 1,
        reducedMotion: scenario == 'large-text',
      );
      expect(find.byType(ShellDock), findsOneWidget);
      expect(find.byKey(const ValueKey('topbar-push')), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (phase == 'after') {
        await captureShellRoot(tester, boundary, 'after-dark-$scenario');
      }
    }, skip: phase == 'before');
  }
}
