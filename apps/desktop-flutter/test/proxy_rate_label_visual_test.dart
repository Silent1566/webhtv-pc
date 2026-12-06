import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/osd_config.dart';
import 'package:webhtv_pc/core/osd_style.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/osd_settings_page.dart';
import 'package:webhtv_pc/ui/player_osd.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

final _capturePhase = Platform.environment['PROXY_RATE_CAPTURE'];
const _captureKey = ValueKey('proxy-rate-capture');

Future<void> capture(WidgetTester tester, String name) async {
  if (_capturePhase != 'before' && _capturePhase != 'after') return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final file = File('build/proxy-rate-label/$_capturePhase-$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
  });
}

Widget scene(Widget child, double textScale, Brightness brightness) {
  final theme = buildAppTheme(brightness);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme.copyWith(
      textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
      primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: 'FixtureCJK'),
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
          fontFamily: 'FixtureCJK',
        ),
      ),
      listTileTheme: theme.listTileTheme.copyWith(
        titleTextStyle: theme.listTileTheme.titleTextStyle?.copyWith(
          fontFamily: 'FixtureCJK',
        ),
        subtitleTextStyle: theme.listTileTheme.subtitleTextStyle?.copyWith(
          fontFamily: 'FixtureCJK',
        ),
      ),
    ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: RepaintBoundary(key: _captureKey, child: child!),
    ),
    home: child,
  );
}

void main() {
  setUpAll(loadFixtureFonts);

  for (final (name, viewport, textScale, osdScale, rate, expected) in [
    ('normal-rate', const Size(800, 450), 1.0, 1.0, 62000.0, '62 KB/s'),
    ('small-rate', const Size(360, 240), 1.5, 1.6, 62000.0, '62 KB/s'),
    (
      'small-wide-rate',
      const Size(320, 240),
      1.5,
      1.6,
      12800000.0,
      '12.8 MB/s',
    ),
    ('normal-unknown', const Size(800, 450), 1.0, 1.0, null, '—'),
    ('normal-zero', const Size(800, 450), 1.0, 1.0, 0.0, '0 B/s'),
    ('default-normal-rate', const Size(800, 450), 1.0, 1.0, 62000.0, '62 KB/s'),
    ('default-small-rate', const Size(360, 240), 1.5, 1.6, 62000.0, '62 KB/s'),
  ]) {
    testWidgets('rate labels fit $name', (tester) async {
      expectFontsAvailableOrSkip();
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        scene(
          Scaffold(
            backgroundColor: const Color(0xFF10242E),
            body: Stack(
              children: [
                PlayerOsdLayer(
                  flags: const {OsdFlag.traffic: true, OsdFlag.progress: true},
                  style: OsdStyle(textScale: osdScale),
                  controlsVisible: false,
                  title: '示例剧集',
                  resolution: '1920×1080',
                  position: const Duration(minutes: 2),
                  duration: const Duration(minutes: 10),
                  isLive: false,
                  now: DateTime(2026, 12, 5, 20, 30),
                  bytesPerSecond: rate,
                  diagnostics: const [],
                  environment: const [],
                ),
                PlayerBufferingIndicator(percent: 42, bytesPerSecond: rate),
              ],
            ),
          ),
          textScale,
          Brightness.dark,
        ),
      );
      await tester.pump(const Duration(milliseconds: 240));
      expect(tester.takeException(), isNull);
      final rateText = expected;
      expect(find.text(rateText), findsNWidgets(2));
      final osdRate = find.descendant(
        of: find.byType(PlayerOsdLayer),
        matching: find.text(rateText),
      );
      final bufferingRate = find.descendant(
        of: find.byType(PlayerBufferingIndicator),
        matching: find.text(rateText),
      );
      final osdRect = tester.getRect(osdRate);
      final bufferingRect = tester.getRect(bufferingRate);
      final progressRect = tester.getRect(find.text('02:00 / 10:00'));
      expect(osdRect.overlaps(bufferingRect), isFalse);
      expect(osdRect.left, greaterThanOrEqualTo(progressRect.right));
      for (final rect in [osdRect, bufferingRect]) {
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(viewport.width));
        expect(rect.bottom, lessThanOrEqualTo(viewport.height));
      }
      final rateRender = tester.renderObject<RenderBox>(osdRate);
      final fitScale = osdRect.width / rateRender.size.width;
      if (viewport.width == 800) {
        expect(
          fitScale,
          closeTo(1, 0.001),
          reason: 'normal view keeps the existing type size',
        );
      }
      expect(14 * osdScale * textScale * fitScale, greaterThanOrEqualTo(14));
      await capture(tester, name);
    });
  }

  for (final (name, viewport, textScale, brightness) in [
    ('settings-normal', const Size(800, 700), 1.0, Brightness.dark),
    ('settings-small', const Size(360, 640), 1.5, Brightness.light),
  ]) {
    testWidgets('traffic explanation fits $name', (tester) async {
      expectFontsAvailableOrSkip();
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = AppState(paths: AppPaths.resolve(), log: LogService());
      addTearDown(state.dispose);
      await tester.pumpWidget(
        scene(OsdSettingsPage(state: state), textScale, brightness),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('settings-osd-traffic')),
      );
      await tester.pump(const Duration(milliseconds: 240));
      expect(tester.takeException(), isNull);
      expect(find.text('网速'), findsOneWidget);
      await capture(tester, name);
    });
  }
}
