import 'package:flutter/material.dart';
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

Widget wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.dark),
  home: Scaffold(body: Stack(children: [child])),
);

PlayerOsdLayer rateOsd({
  double? rate,
  bool controlsVisible = false,
  bool isLive = false,
  Map<String, bool> flags = const {OsdFlag.traffic: true},
}) => PlayerOsdLayer(
  flags: flags,
  style: OsdStyle.defaults,
  controlsVisible: controlsVisible,
  title: '示例剧集',
  resolution: '1920×1080',
  position: const Duration(minutes: 2),
  duration: const Duration(minutes: 10),
  isLive: isLive,
  now: DateTime(2026, 12, 5, 20, 30),
  bytesPerSecond: rate,
  diagnostics: const [],
  environment: const [],
);

void main() {
  for (final (rate, expected) in [
    (62000.0, '62 KB/s'),
    (null, '—'),
    (0.0, '0 B/s'),
  ]) {
    testWidgets('OSD renders only numeric rate $expected', (tester) async {
      await tester.pumpWidget(wrap(rateOsd(rate: rate)));
      expect(find.text(expected), findsOneWidget);
      expect(find.textContaining('代理上游'), findsNothing);
      expect(tester.widget<Text>(find.text(expected)).maxLines, 1);
      expect(find.byType(FittedBox), findsNothing);
    });

    for (final percent in [null, 42.0]) {
      testWidgets('loading/buffering $percent renders $expected', (
        tester,
      ) async {
        await tester.pumpWidget(
          wrap(
            PlayerBufferingIndicator(
              percent: percent,
              size: percent == null ? 36 : 44,
              bytesPerSecond: rate,
            ),
          ),
        );
        expect(find.text(expected), findsOneWidget);
        expect(find.textContaining('代理上游'), findsNothing);
        expect(
          find.text('42%'),
          percent == null ? findsNothing : findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      });
    }
  }

  testWidgets('rate respects traffic flag and controls visibility', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(rateOsd(rate: 62000, controlsVisible: true)));
    expect(find.text('62 KB/s'), findsNothing);
    await tester.pumpWidget(
      wrap(rateOsd(rate: 62000, flags: const {OsdFlag.time: true})),
    );
    expect(find.text('62 KB/s'), findsNothing);
    expect(find.text('20:30:00'), findsOneWidget);
    await tester.pumpWidget(wrap(rateOsd(rate: 62000, flags: const {})));
    expect(find.text('62 KB/s'), findsNothing);
  });

  testWidgets('live shows numeric rate without mini progress', (tester) async {
    await tester.pumpWidget(
      wrap(
        rateOsd(
          rate: 62000,
          isLive: true,
          flags: const {
            OsdFlag.traffic: true,
            OsdFlag.progress: true,
            OsdFlag.mini: true,
          },
        ),
      ),
    );
    expect(find.text('62 KB/s'), findsOneWidget);
    expect(find.text('02:00 / 10:00'), findsNothing);
    expect(find.byType(PlayerOsdMiniProgress), findsNothing);
  });

  testWidgets('existing traffic help discloses MDK estimate lag', (
    tester,
  ) async {
    final state = AppState(paths: AppPaths.resolve(), log: LogService());
    addTearDown(state.dispose);
    await tester.pumpWidget(wrap(OsdSettingsPage(state: state)));
    expect(find.textContaining('MDK 原生估计可能滞后'), findsOneWidget);
    expect(find.textContaining('取不到时显示 —'), findsOneWidget);
    expect(find.textContaining('代理上游'), findsNothing);
    expect(find.byType(SwitchListTile), findsNWidgets(OsdFlag.values.length));
  });
}
