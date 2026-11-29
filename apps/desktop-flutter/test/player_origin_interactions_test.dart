import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/ui/origin_panel.dart';
import 'package:webhtv_pc/ui/player_context_menu.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart';
import 'package:webhtv_pc/ui/tokens.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'player_queue_test.dart' show QueueFixture, QueueMediaIO, QueueState;
import 'support/player_page_harness.dart';

const originCaptureKey = ValueKey('player-origin-capture');

class PlayerOriginObserver extends NavigatorObserver {
  final routes = <Route<dynamic>>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.add(route);
  }
}

typedef OriginFixture = ({
  QueueState state,
  QueueMediaIO media,
  QueueFixture? queue,
  PlayerOriginObserver observer,
});

Future<OriginFixture> mountOriginPlayer(
  WidgetTester tester, {
  Brightness brightness = Brightness.dark,
  Size size = const Size(1280, 800),
  double textScale = 1,
  bool reducedMotion = false,
  bool withQueue = false,
}) async {
  final temp = Directory.systemTemp.createTempSync('player-origin');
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
  final queue = withQueue ? QueueFixture() : null;
  final observer = PlayerOriginObserver();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      navigatorObservers: [observer],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reducedMotion,
        ),
        child: RepaintBoundary(key: originCaptureKey, child: child!),
      ),
      home: PlayerPage(
        state: state,
        queue: queue,
        queueItemKey: queue == null ? null : 'opaque-file-A',
        request: PlaybackRequest(
          url: 'http://127.0.0.1:9/fixture.m3u8',
          title: '星空旅程 · 第3集',
          vodName: '星空旅程',
          siteKey: 'fixture',
          vodId: 'origin-demo',
          episodeName: '第3集',
          flag: '线路一',
          episodeIndex: 2,
          playLines: [
            for (final flag in ['线路一', '线路二'])
              VodPlayLine(
                flag: flag,
                episodes: [
                  for (var i = 1; i <= 24; i++)
                    VodEpisode(name: '第$i集', url: 'fixture-$flag-$i'),
                ],
              ),
          ],
        ),
      ),
    ),
  );
  await settlePlayerPage(tester, times: 2);
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  expect(tester.takeException(), isNull);
  return (state: state, media: media!, queue: queue, observer: observer);
}

Finder episodeTrigger() => find.widgetWithText(OutlinedButton, '选集（24）');

Future<void> closeOriginPlayer(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 300));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}

void main() {
  testWidgets(
    'episode trigger captures origin, guards duplicates and restores focus',
    (tester) async {
      final fixture = await mountOriginPlayer(tester);
      final trigger = episodeTrigger();
      final button = tester.widget<OutlinedButton>(trigger);
      expect(
        panelOriginRect(tester.element(trigger), button.key! as GlobalKey),
        tester.getRect(trigger),
      );
      final video = tester.getRect(find.byType(Video));
      final opened = fixture.media.opened.length;
      final playing = fixture.media.state.playing;
      final position = fixture.media.state.position;
      button.onPressed!();
      button.onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(find.byType(Video)), video);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
      await tester.pump(const Duration(milliseconds: 150));
      final routes = fixture.observer.routes.skip(1).toList();
      expect(
        routes,
        hasLength(1),
        reason: 'rapid activation must push one route',
      );
      expect(routes.single, isA<OriginDialogRoute<void>>());
      expect(
        (routes.single as TransitionRoute).transitionDuration,
        AppMotion.base,
      );
      expect(tester.getRect(find.byType(Video)), video);
      expect(fixture.media.opened.length, opened);
      for (var i = 0; i < 16; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final focus = FocusManager.instance.primaryFocus?.context;
        expect(focus, isNotNull);
        expect(ModalRoute.of(focus!), same(routes.single));
      }
      await tester.tap(find.widgetWithText(ChoiceChip, '线路二'));
      await tester.pump();
      expect(fixture.state.targets, isEmpty, reason: 'line chips only preview');
      expect(
        find.byKey(const ValueKey('player-episode-panel')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(AppMotion.fast + const Duration(milliseconds: 1));
      await tester.pump();
      expect(find.byKey(const ValueKey('player-episode-panel')), findsNothing);
      expect(FocusManager.instance.primaryFocus?.context, isNotNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(AppMotion.base);
      expect(
        find.byKey(const ValueKey('player-episode-panel')),
        findsOneWidget,
      );
      expect(fixture.media.opened.length, opened);
      expect(fixture.media.state.playing, playing);
      expect(fixture.media.state.position, position);
      expect(
        windowManagerCalls.where((call) => call.method == 'setFullScreen'),
        isEmpty,
      );
      await closeOriginPlayer(tester);
    },
  );

  testWidgets('queue uses the same bounded origin dialog and duplicate guard', (
    tester,
  ) async {
    final fixture = await mountOriginPlayer(tester, withQueue: true);
    final trigger = find.widgetWithText(OutlinedButton, '选集（2）');
    final button = tester.widget<OutlinedButton>(trigger);
    button.onPressed!();
    button.onPressed!();
    await tester.pump();
    await tester.pump(AppMotion.base);
    expect(fixture.observer.routes.skip(1), hasLength(1));
    expect(
      fixture.observer.routes.last.runtimeType.toString(),
      'OriginDialogRoute<void>',
    );
    expect(find.byKey(const ValueKey('player-queue-panel')), findsOneWidget);
    expect(fixture.queue!.resolvedKeys, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(AppMotion.fast);
    await closeOriginPlayer(tester);
  });

  testWidgets(
    'subtitle button opens near its actual rectangle, scrolls, and reopens',
    (tester) async {
      final fixture = await mountOriginPlayer(
        tester,
        size: const Size(1024, 640),
        textScale: 1.3,
      );
      final trigger = find
          .ancestor(
            of: find.byTooltip('字幕轨'),
            matching: find.byType(IconButton),
          )
          .first;
      final rect = tester.getRect(trigger);
      final video = tester.getRect(find.byType(Video));
      final button = tester.widget<IconButton>(trigger);
      expect(
        panelOriginRect(tester.element(trigger), button.key! as GlobalKey),
        rect,
      );
      button.onPressed!();
      button.onPressed!();
      await tester.pump();
      await tester.pump(AppMotion.base);
      expect(fixture.observer.routes.skip(1), hasLength(1));
      expect(find.byType(BottomSheet), findsNothing);
      final dialog = tester.getRect(find.byType(Dialog));
      expect(dialog.width, lessThanOrEqualTo(480));
      expect(dialog.top, greaterThanOrEqualTo(rect.bottom));
      expect(dialog.right, lessThanOrEqualTo(1024));
      expect(dialog.bottom, lessThanOrEqualTo(640));
      expect(dialog.right, greaterThan(rect.left));
      expect(find.text('搜索字幕…'), findsOneWidget);
      expect(find.text('选择本地字幕文件…'), findsOneWidget);
      expect(tester.getRect(find.byType(Video)), video);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
      expect(
        tester
            .widgetList<GlassPane>(find.byType(GlassPane))
            .every((pane) => !pane.blurBackdrop),
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(AppMotion.fast + const Duration(milliseconds: 1));
      await tester.pump();
      expect(find.text('搜索字幕…'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(AppMotion.base);
      expect(find.text('搜索字幕…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeOriginPlayer(tester);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'speed menu uses app timing and keeps selected and disabled behavior reduced=$reduced',
      (tester) async {
        double? selected;
        final observer = PlayerOriginObserver();
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [observer],
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: Scaffold(
                body: Center(
                  child: PlayerGlassDropdown<double>(
                    value: 1,
                    items: const [
                      DropdownMenuItem(value: .5, child: Text('0.5x')),
                      DropdownMenuItem(value: 1, child: Text('1.0x')),
                      DropdownMenuItem(
                        value: 2,
                        enabled: false,
                        child: Text('2.0x'),
                      ),
                    ],
                    onChanged: (value) => selected = value,
                  ),
                ),
              ),
            ),
          ),
        );
        final popup = tester.widget<PopupMenuButton<double>>(
          find.byType(PopupMenuButton<double>),
        );
        expect(
          popup.popUpAnimationStyle?.duration,
          reduced ? Duration.zero : AppMotion.fast,
        );
        expect(
          popup.popUpAnimationStyle?.reverseDuration,
          reduced ? Duration.zero : null,
        );
        if (!reduced) expect(popup.popUpAnimationStyle?.curve, AppMotion.ease);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(AppMotion.fast);
        final route = observer.routes.last as TransitionRoute;
        expect(
          route.transitionDuration,
          reduced ? Duration.zero : AppMotion.fast,
        );
        expect(
          route.reverseTransitionDuration,
          reduced ? Duration.zero : AppMotion.fast,
        );
        final disabled = tester.widget<MenuItemButton>(
          find.widgetWithText(MenuItemButton, '2.0x'),
        );
        expect(disabled.onPressed, isNull);
        expect(
          tester
              .widget<MenuItemButton>(
                find.widgetWithText(MenuItemButton, '1.0x'),
              )
              .trailingIcon,
          isNotNull,
        );
        await tester.tap(find.text('0.5x'));
        await tester.pump();
        await tester.pump();
        await tester.pump(AppMotion.fast + const Duration(milliseconds: 1));
        await tester.pump();
        expect(find.byType(MenuItemButton), findsNothing);
        expect(selected, .5);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(AppMotion.fast);
        expect(find.byType(MenuItemButton), findsNWidgets(3));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(AppMotion.fast + const Duration(milliseconds: 1));
        expect(find.byType(MenuItemButton), findsNothing);
        expect(selected, .5);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'speed trigger guards synchronous double activation before rebuild',
    (tester) async {
      final observer = PlayerOriginObserver();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: Scaffold(
            body: Center(
              child: PlayerGlassDropdown<double>(
                value: 1,
                items: const [DropdownMenuItem(value: 1, child: Text('1.0x'))],
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      final ink = tester.widget<InkWell>(
        find
            .descendant(
              of: find.byType(PopupMenuButton<double>),
              matching: find.byType(InkWell),
            )
            .first,
      );
      ink.onTap!();
      ink.onTap!();
      await tester.pump();
      expect(observer.routes, hasLength(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'speed native menu blocks keyboard reopen while its route is closing',
    (tester) async {
      final observer = PlayerOriginObserver();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: Scaffold(
            body: Center(
              child: PlayerGlassDropdown<double>(
                value: 1,
                items: const [
                  DropdownMenuItem(value: 1, child: Text('1.0x')),
                  DropdownMenuItem(value: 2, child: Text('2.0x')),
                ],
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(AppMotion.base);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(observer.routes, hasLength(2));
      await tester.pump(AppMotion.fast + const Duration(milliseconds: 1));
      await tester.pump();
      await tester.pump();
      expect(find.byType(MenuItemButton), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(AppMotion.fast);
      expect(find.byType(MenuItemButton), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'episode closing cannot steal focus from a newer subtitle modal',
    (tester) async {
      final fixture = await mountOriginPlayer(tester);
      await tester.tap(episodeTrigger());
      await tester.pump();
      await tester.pump(AppMotion.base);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      tester
          .widget<IconButton>(
            find
                .ancestor(
                  of: find.byTooltip('字幕轨'),
                  matching: find.byType(IconButton),
                )
                .first,
          )
          .onPressed!();
      await tester.pump();
      await tester.pump(AppMotion.base + const Duration(milliseconds: 1));
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus?.context;
      expect(focus, isNotNull);
      expect(ModalRoute.of(focus!), same(fixture.observer.routes.last));
      await closeOriginPlayer(tester);
    },
  );

  testWidgets('disabled speed dropdown never opens or changes selection', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: PlayerGlassDropdown<double>(
              value: 1,
              items: [
                DropdownMenuItem(value: 1, child: Text('1.0x')),
                DropdownMenuItem(value: 2, child: Text('2.0x')),
              ],
              onChanged: null,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('1.0x'));
    await tester.pump();
    expect(find.byType(MenuItemButton), findsNothing);
    expect(
      tester
          .widget<PopupMenuButton<double>>(find.byType(PopupMenuButton<double>))
          .enabled,
      isFalse,
    );
  });

  testWidgets('subtitle guard remains closed through reverse transition', (
    tester,
  ) async {
    final fixture = await mountOriginPlayer(tester);
    final trigger = find
        .ancestor(of: find.byTooltip('字幕轨'), matching: find.byType(IconButton))
        .first;
    final button = tester.widget<IconButton>(trigger);
    button.onPressed!();
    await tester.pump();
    await tester.pump(AppMotion.base);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    button.onPressed!();
    await tester.pump();
    expect(
      fixture.observer.routes.skip(1),
      hasLength(1),
      reason: 'closing route still owns modal interaction',
    );
    await tester.pump(AppMotion.fast + const Duration(milliseconds: 1));
    await tester.pump();
    button.onPressed!();
    await tester.pump();
    await tester.pump(AppMotion.base);
    expect(fixture.observer.routes.skip(1), hasLength(2));
    await closeOriginPlayer(tester);
  });

  testWidgets(
    'non-button subtitle action keeps the zero-argument sheet fallback',
    (tester) async {
      await mountOriginPlayer(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.pump();
      final menu = tester.widget<PlayerContextMenu>(
        find.byType(PlayerContextMenu),
      );
      final action = menu.sections
          .expand((section) => section.items)
          .firstWhere((item) => item.id == 'subtitle_track');
      action.onSelect!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('搜索字幕…'), findsOneWidget);
      await closeOriginPlayer(tester);
    },
  );

  testWidgets('reduced motion episode route has no enter or exit delay', (
    tester,
  ) async {
    final fixture = await mountOriginPlayer(tester, reducedMotion: true);
    await tester.tap(episodeTrigger());
    await tester.pump();
    final route = fixture.observer.routes.last as TransitionRoute;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    expect(find.byKey(const ValueKey('player-episode-panel')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('player-episode-panel')), findsNothing);
    await closeOriginPlayer(tester);
  });

  testWidgets('local subtitle follow-on owns focus after predecessor exit', (
    tester,
  ) async {
    final fixture = await mountOriginPlayer(tester);
    await tester.tap(find.byTooltip('字幕轨'));
    await tester.pump();
    await tester.pump(AppMotion.base);
    await tester.tap(find.text('选择本地字幕文件…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('本地字幕文件'), findsOneWidget);
    expect(fixture.observer.routes.last.isCurrent, isTrue);
    final focus = FocusManager.instance.primaryFocus?.context;
    expect(focus, isNotNull);
    expect(ModalRoute.of(focus!), same(fixture.observer.routes.last));
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      ModalRoute.of(FocusManager.instance.primaryFocus!.context!),
      same(fixture.observer.routes.last),
    );
    await closeOriginPlayer(tester);
  });

  testWidgets(
    'long subtitle track list stays bounded and scrolls to offset controls',
    (tester) async {
      final fixture = await mountOriginPlayer(
        tester,
        size: const Size(1024, 640),
        textScale: 1.3,
      );
      final tracks = Tracks(
        subtitle: [
          for (var i = 1; i <= 30; i++) SubtitleTrack('$i', '字幕$i', 'zh'),
        ],
      );
      fixture.media.state = fixture.media.state.copyWith(tracks: tracks);
      // ignore: invalid_use_of_protected_member
      fixture.media.original.tracksController.add(tracks);
      await tester.pump();
      await tester.tap(find.byTooltip('字幕轨'));
      await tester.pump();
      await tester.pump(AppMotion.base);
      final dialog = tester.getRect(find.byType(Dialog));
      expect(dialog.width, lessThanOrEqualTo(480));
      expect(dialog.bottom, lessThanOrEqualTo(640));
      await tester.dragFrom(dialog.center, const Offset(0, -9000));
      await tester.pump();
      expect(find.text('字幕延迟'), findsOneWidget);
      expect(find.text('音轨延迟'), findsOneWidget);
      await tester.tap(find.byTooltip('字幕延迟 +0.1 秒'));
      await tester.pump();
      expect(fixture.state.playerOptions.subtitleOffsetMs, 100);
      expect(tester.takeException(), isNull);
      await closeOriginPlayer(tester);
    },
  );

  testWidgets('real player fixture opens episode panel', (tester) async {
    await mountOriginPlayer(tester);
    await tester.tap(episodeTrigger());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('player-episode-panel')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 300));
    await closeOriginPlayer(tester);
  });
}
