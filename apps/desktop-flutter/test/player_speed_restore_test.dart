import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'player_queue_test.dart' show QueueState;
import 'support/player_page_harness.dart' show installWindowManagerMocks;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';
import 'package:webhtv_pc/ui/player_controller.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/core/player_options.dart';

import 'player_core_switch_test.dart' show SwitchFixture, SwitchMedia;

class RateMedia extends SwitchMedia {
  RateMedia(super.core, super.events);
  final rates = <double>[];
  Completer<void>? rateGate;
  int rateFailures = 0;
  void emitRate(double rate) => rateController.add(rate);
  @override
  Future<void> setRate(double rate) async {
    rates.add(rate);
    final gate = rateGate;
    rateGate = null;
    if (gate != null) await gate.future;
    if (rateFailures > 0) {
      rateFailures--;
      throw StateError('rate write failed');
    }
    await super.setRate(rate);
  }
}

Future<TestGesture> hold(WidgetTester tester, SwitchFixture f) async {
  final gesture = await tester.startGesture(
    const Offset(400, 300),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
  await f.settle(tester);
  expect(f.controller(tester).rate, 3);
  expect(f.media.last.state.rate, 3);
  return gesture;
}

void switchCore(WidgetTester tester) {
  tester
      .widget<PopupMenuButton<PlayerCore>>(
        find.byKey(const ValueKey('player-core-menu')),
      )
      .onSelected!(PlayerCore.mdk);
}

class FallbackMedia extends RateMedia {
  FallbackMedia(super.core, super.events);
  bool failNext = false;
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (failNext) {
      failNext = false;
      throw StateError('HTTP 404 Not Found');
    }
    await super.open(playable, play: play);
  }
}

void main() {
  testWidgets(
    'automatic fallback must not restore temporary speed after mouse release',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('speed-lifecycle-');
      final state = QueueState(
        paths: AppPaths.resolve(
          overrides: {
            'config': temp.path,
            'data': temp.path,
            'cache': '${temp.path}/cache',
            'state': temp.path,
          },
        ),
        log: LogService(),
      );
      addTearDown(() {
        state.dispose();
        temp.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await state.bootstrap();
        await state.setPlayerOptions(
          state.playerOptions.copyWith(
            playbackCore: PlayerCore.mdk,
            autoNext: false,
            preloadNext: false,
            failureFallback: PlayerFailureFallback.line,
          ),
        );
      });
      installWindowManagerMocks(tester);
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final requests = ValueNotifier(
        PlaybackRequest(
          url: 'https://media.test/a1',
          title: 'Diagnostic',
          siteKey: 'fixture',
          vodId: 'vod',
          vodName: 'Diagnostic',
          episodeName: 'Episode 1',
          episodeTarget: 'a1',
          flag: 'line-a',
          episodeIndex: 0,
          playLines: [
            VodPlayLine(
              flag: 'line-a',
              episodes: [VodEpisode(name: 'Episode 1', url: 'a1')],
            ),
            VodPlayLine(
              flag: 'line-b',
              episodes: [VodEpisode(name: 'Episode 1', url: 'b1')],
            ),
          ],
        ),
      );
      addTearDown(requests.dispose);
      final media = <FallbackMedia>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<PlaybackRequest>(
            valueListenable: requests,
            builder: (_, request, _) => PlayerPage(
              state: state,
              request: request,
              playerFactory: (core) {
                final backend = FallbackMedia(core, []);
                media.add(backend);
                return Player(platformPlayer: backend);
              },
            ),
          ),
        ),
      );
      final settle = SwitchFixture().settle;
      await settle(tester);
      expect(media, hasLength(1));
      final backend = media.single;
      expect(backend.opens, hasLength(1));
      final gesture = await tester.startGesture(
        const Offset(400, 300),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await settle(tester);
      expect(backend.state.rate, 3);
      final gate = Completer<void>();
      backend.openGate = gate;
      backend.failNext = true;
      requests.value = requests.value.copyWith(
        url: 'https://media.test/expired',
      );
      await settle(tester);
      expect(state.targets.last.target, 'b1');
      expect(backend.opens, hasLength(2));
      await gesture.up();
      await settle(tester);
      expect(
        backend.state.rate,
        1,
        reason: 'mouse release actually restored backend',
      );
      gate.complete();
      await settle(tester);
      final controller = debugPlayerController(
        tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
      );
      final finalRate = backend.state.rate;
      final controllerRate = controller.rate;
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
      expect(
        finalRate,
        1,
        reason: 'automatic fallback must not persist temporary long press',
      );
      expect(controllerRate, 1);
    },
  );
  testWidgets('control ordinary release restores actual rate', (tester) async {
    final f = SwitchFixture();
    f.configure = (core) => RateMedia(core, f.events);
    await f.pump(tester);
    (f.media.single as RateMedia).rates.clear();
    final g = await hold(tester, f);
    await g.up();
    await f.settle(tester);
    final backend = f.media.single as RateMedia;
    expect(backend.rates, [3, 1]);
    expectRate(f, tester, 1);
    await f.close(tester);
  });

  for (final releaseBeforeOpen in [true, false]) {
    testWidgets(
      'core switch releaseBeforeOpen=$releaseBeforeOpen restores original rate',
      (tester) async {
        final f = SwitchFixture();
        f.configure = (core) => RateMedia(core, f.events);
        await f.pump(tester);
        final g = await hold(tester, f);
        final gate = Completer<void>();
        f.configure = (core) => RateMedia(core, f.events)..openGate = gate;
        switchCore(tester);
        await f.settle(tester);
        expect(f.media, hasLength(2));
        final next = f.media.last as RateMedia;
        expect(next.opens, hasLength(1));
        if (releaseBeforeOpen) {
          await g.up();
          await f.settle(tester);
          expect(
            next.state.rate,
            1,
            reason: 'core replacement must keep stable user rate',
          );
        }
        gate.complete();
        await f.settle(tester);
        if (!releaseBeforeOpen) {
          await g.up();
          await f.settle(tester);
        }
        final finalRate = next.state.rate;
        final controllerRate = f.controller(tester).rate;
        await f.close(tester);
        expect(
          finalRate,
          1,
          reason: 'temporary long press must not survive release and completed core switch',
        );
        expect(controllerRate, 1);
      },
    );
  }
  for (final baseline in [1.5, 2.0]) {
    testWidgets('repeated mouse holds restore user speed $baseline', (
      tester,
    ) async {
      final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
      await f.pump(tester);
      await f.controller(tester).setRate(baseline);
      for (var i = 0; i < 2; i++) {
        final g = await hold(tester, f);
        await g.up();
        await f.settle(tester);
        expectRate(f, tester, baseline);
      }
      await f.close(tester);
    });
  }

  for (final ending in ['cancel', 'window-blur', 'app-inactive']) {
    testWidgets('$ending restores speed without mouse up', (tester) async {
      final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
      await f.pump(tester);
      await f.controller(tester).setRate(1.5);
      final g = await hold(tester, f);
      if (ending == 'cancel') {
        await g.cancel();
      } else if (ending == 'window-blur') {
        (tester.state(find.byType(PlayerPage)) as WindowListener)
            .onWindowBlur();
      } else {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      }
      await f.settle(tester);
      expectRate(f, tester, 1.5);
      if (ending != 'cancel') await g.up();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await f.close(tester);
    });
  }

  for (final failures in [1, 2]) {
    testWidgets('restore retries at most once after $failures failures', (
      tester,
    ) async {
      final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
      await f.pump(tester);
      await f.controller(tester).setRate(2);
      final g = await hold(tester, f);
      final backend = f.media.single as RateMedia;
      backend.rates.clear();
      backend.rateFailures = failures;
      await g.up();
      await f.settle(tester);
      expect(backend.rates, [2, 2]);
      expectRate(f, tester, failures == 1 ? 2 : 3);
      expect(f.controller(tester).preferredRate, 2);
      expect(tester.takeException(), isNull);
      expect(
        f.state.log.entries.any((entry) => entry.message.contains('播放倍速应用失败')),
        failures == 2,
      );
      final next = await hold(tester, f);
      await next.up();
      await f.settle(tester);
      expectRate(f, tester, 2);
      await f.close(tester);
    });
  }

  testWidgets('delayed write and rapid holds preserve newest stable intent', (
    tester,
  ) async {
    final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
    await f.pump(tester);
    final controller = f.controller(tester);
    final backend = f.media.single as RateMedia;
    await controller.setRate(1.5);
    final gate = Completer<void>();
    backend.rateGate = gate;
    final oldBegin = controller.beginTemporaryRate(3);
    await tester.pump();
    final oldEnd = controller.endTemporaryRate();
    final newerBegin = controller.beginTemporaryRate(4);
    final newPreference = controller.setRate(2);
    gate.complete();
    await Future.wait([oldBegin, oldEnd, newerBegin, newPreference]);
    await f.settle(tester);
    expectRate(f, tester, 4);
    await controller.endTemporaryRate();
    await f.settle(tester);
    expectRate(f, tester, 2);
    await f.close(tester);
  });

  testWidgets('delayed engine rate event cannot become user preference', (
    tester,
  ) async {
    final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
    await f.pump(tester);
    final controller = f.controller(tester);
    final backend = f.media.single as RateMedia;
    await controller.setRate(1.5);
    await controller.beginTemporaryRate(3);
    await controller.endTemporaryRate();
    backend.emitRate(3);
    await f.settle(tester);
    expect(controller.preferredRate, 1.5);
    expectRate(f, tester, 1.5);
    await backend.setRate(2);
    await f.settle(tester);
    expectRate(f, tester, 2);
    expect(controller.preferredRate, 1.5);
    await controller.beginTemporaryRate(4);
    await controller.endTemporaryRate();
    await f.settle(tester);
    expectRate(f, tester, 1.5);
    await f.close(tester);
  });

  for (final newHold in [false, true]) {
    testWidgets('open completion preserves new user speed and hold=$newHold', (
      tester,
    ) async {
      final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
      await f.pump(tester);
      await f.controller(tester).setRate(1.5);
      final gate = Completer<void>();
      f.configure = (core) => RateMedia(core, [])..openGate = gate;
      switchCore(tester);
      await f.settle(tester);
      final controller = f.controller(tester);
      await controller.setRate(2);
      final gesture = newHold ? await hold(tester, f) : null;
      gate.complete();
      await f.settle(tester);
      expectRate(f, tester, newHold ? 3 : 2);
      if (gesture != null) await gesture.up();
      await f.settle(tester);
      expectRate(f, tester, 2);
      await f.close(tester);
    });
  }

  for (final loss in ['window-blur', 'app-inactive']) {
    for (final resumeBeforeTimeout in [false, true]) {
      testWidgets(
        '$loss before recognition cancels old press; resumeEarly=$resumeBeforeTimeout',
        (tester) async {
          final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
          await f.pump(tester);
          await f.controller(tester).setRate(1.5);
          final gesture = await tester.startGesture(
            const Offset(400, 300),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump(const Duration(milliseconds: 100));
          final listener =
              tester.state(find.byType(PlayerPage)) as WindowListener;
          void resume() {
            if (loss == 'window-blur') {
              listener.onWindowFocus();
            } else {
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              );
            }
          }

          if (loss == 'window-blur') {
            listener.onWindowBlur();
          } else {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
          }
          if (resumeBeforeTimeout) resume();
          await tester.pump(
            kLongPressTimeout + const Duration(milliseconds: 50),
          );
          await f.settle(tester);
          expectRate(f, tester, 1.5);
          if (!resumeBeforeTimeout) resume();
          await f.settle(tester);
          expectRate(f, tester, 1.5);
          await gesture.up();
          final fresh = await hold(tester, f);
          await fresh.up();
          await f.settle(tester);
          expectRate(f, tester, 1.5);
          await f.close(tester);
        },
      );
    }
  }

  testWidgets('speed dropdown remains a persistent user choice', (
    tester,
  ) async {
    final f = SwitchFixture()..configure = (core) => RateMedia(core, []);
    await f.pump(tester);
    final menu = tester.widget<PlayerGlassDropdown<double>>(
      find.byWidgetPredicate((widget) => widget is PlayerGlassDropdown<double>),
    );
    menu.onChanged!(2);
    await f.settle(tester);
    expectRate(f, tester, 2);
    final g = await hold(tester, f);
    await g.up();
    await f.settle(tester);
    expectRate(f, tester, 2);
    await f.close(tester);
  });

  testWidgets(
    'disposed controller discards queued restore and pending result',
    (tester) async {
      final backend = RateMedia(PlayerCore.mdk, []);
      final controller = PlayerController(
        player: Player(platformPlayer: backend),
      );
      final gate = Completer<void>();
      backend.rateGate = gate;
      final begin = controller.beginTemporaryRate(3);
      await tester.pump();
      final end = controller.endTemporaryRate();
      controller.dispose();
      gate.complete();
      await Future.wait([begin, end]);
      expect(backend.rates, [3]);
      expect(controller.rate, 1);
    },
  );
}

void expectRate(SwitchFixture fixture, WidgetTester tester, double expected) {
  expect(fixture.controller(tester).rate, expected);
  expect(fixture.media.last.state.rate, expected);
}
