import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart';

import 'player_origin_interactions_test.dart';
import 'support/test_fonts.dart';

Future<void> saveOriginCapture(WidgetTester tester, String name) async {
  final phase = Platform.environment['ATRIUM_PLAYER_CAPTURE'];
  if (phase != 'before' && phase != 'after') return;
  expectFontsAvailableOrSkip();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(originCaptureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final output = File('../../.local/atrium-evidence/player/$name-$phase.png');
    await output.parent.create(recursive: true);
    if (output.existsSync()) {
      throw StateError('Capture already exists: ${output.path}');
    }
    await output.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  setUpAll(() async {
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });
  for (final brightness in Brightness.values) {
    for (final compact in [false, true]) {
      final size = compact ? const Size(1024, 640) : const Size(1280, 800);
      final scale = compact ? 1.3 : 1.0;
      final scenario =
          '${brightness.name}-${size.width.toInt()}x${size.height.toInt()}-text$scale';
      testWidgets('actual player episode and subtitle $scenario', (
        tester,
      ) async {
        await mountOriginPlayer(
          tester,
          brightness: brightness,
          size: size,
          textScale: scale,
        );
        final videoBounds = tester.getRect(find.byType(Video));
        await tester.tap(episodeTrigger());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final episode = tester.getRect(
          find.byKey(const ValueKey('player-episode-panel')),
        );
        expect(episode.left, greaterThanOrEqualTo(0));
        expect(episode.right, lessThanOrEqualTo(size.width));
        expect(episode.bottom, lessThanOrEqualTo(size.height));
        expect(tester.getRect(find.byType(Video)), videoBounds);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byType(ImageFiltered), findsNothing);
        expect(tester.takeException(), isNull);
        await saveOriginCapture(tester, 'episode-$scenario');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byTooltip('字幕轨'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('搜索字幕…'), findsOneWidget);
        expect(tester.getRect(find.byType(Video)), videoBounds);
        expect(
          tester
              .widgetList<GlassPane>(find.byType(GlassPane))
              .every((pane) => !pane.blurBackdrop),
          isTrue,
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byType(ImageFiltered), findsNothing);
        expect(tester.takeException(), isNull);
        await saveOriginCapture(tester, 'subtitle-$scenario');
        await closeOriginPlayer(tester);
      });
    }
  }
}
