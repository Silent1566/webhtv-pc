// ignore_for_file: invalid_use_of_protected_member

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'player_queue_test.dart' show QueueMediaIO, QueueState;
import 'support/player_page_harness.dart';
import 'support/test_fonts.dart';

const _captureKey = ValueKey('subtitle-mgmt-capture');

Future<void> _saveCapture(WidgetTester tester, String name) async {
  final phase = Platform.environment['SUBTITLE_MGMT_CAPTURE'];
  if (phase != 'before' && phase != 'after') return;
  expectFontsAvailableOrSkip();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final output = File('../../.local/subtitle-management/$name-$phase.png');
    await output.parent.create(recursive: true);
    await output.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

Future<void> _mountAndCapture(
  WidgetTester tester, {
  required Brightness brightness,
  required Size size,
  required double textScale,
}) async {
  final temp = Directory.systemTemp.createTempSync('subtitle-mgmt-visual');
  final state = QueueState(
    paths: AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/logs',
      },
    ),
    log: LogService(),
  );
  addTearDown(() {
    state.dispose();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });
  await tester.runAsync(state.bootstrap);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  installMediaKitMocks(tester);
  installWindowManagerMocks(tester);
  QueueMediaIO? media;
  var active = true;
  final attached = <Player>{};
  addTearDown(() => active = false);
  tester.binding.addPersistentFrameCallback((_) {
    if (!active || find.byType(Video).evaluate().isEmpty) return;
    final player = tester.widget<Video>(find.byType(Video)).controller.player;
    if (!attached.add(player)) return;
    media = QueueMediaIO(player.platform!);
    player.platform = media;
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: RepaintBoundary(key: _captureKey, child: child!),
      ),
      home: PlayerPage(
        state: state,
        request: const PlaybackRequest(
          url: 'http://127.0.0.1:9/fixture.m3u8',
          title: '星空旅程 · 第3集',
          vodName: '星空旅程',
          siteKey: 'fixture',
          vodId: 'sub-visual',
          episodeName: '第3集',
          flag: '线路一',
          subtitles: [
            SubtitleInfo(
              url: 'http://127.0.0.1:9/zh.srt',
              name: '中英双语',
              lang: 'zh-Hans',
              format: 'srt',
            ),
            SubtitleInfo(
              url: 'http://127.0.0.1:9/en.ass',
              name: 'English',
              lang: 'en',
              format: 'ass',
            ),
          ],
        ),
      ),
    ),
  );
  await settlePlayerPage(tester, times: 2);
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  final tracks = const Tracks(
    subtitle: [
      SubtitleTrack('1', '简体中文', 'zh'),
      SubtitleTrack('2', 'English', 'en'),
    ],
  );
  media!.state = media!.state.copyWith(
    tracks: tracks,
    track: const Track(subtitle: SubtitleTrack('1', '简体中文', 'zh')),
  );
  media!.original.tracksController.add(tracks);
  media!.original.trackController.add(
    const Track(subtitle: SubtitleTrack('1', '简体中文', 'zh')),
  );
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();

  await tester.tap(find.byTooltip('字幕轨'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  expect(find.text('搜索字幕…'), findsOneWidget);
  expect(
    tester
        .widgetList<GlassPane>(find.byType(GlassPane))
        .every((pane) => !pane.blurBackdrop),
    isTrue,
  );
  expect(tester.takeException(), isNull);
  final scenario =
      '${brightness.name}-${size.width.toInt()}x${size.height.toInt()}-text$textScale';
  await _saveCapture(tester, 'subtitle-menu-$scenario');
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 300));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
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
      testWidgets('subtitle menu visual $scenario', (tester) async {
        await _mountAndCapture(
          tester,
          brightness: brightness,
          size: size,
          textScale: scale,
        );
      });
    }
  }
}
