import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/playback_queue.dart';
import 'package:webhtv_pc/core/osd_config.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/player_context_menu.dart';
import 'package:webhtv_pc/ui/settings_detail_pages.dart';

import 'player_core_switch_test.dart' show SwitchFixture, SwitchMedia;

class SwitchQueue extends ChangeNotifier implements PlaybackQueue {
  final resolved = <String>[];
  bool fail = false;
  @override
  PlaybackQueueSnapshot get snapshot => PlaybackQueueSnapshot(
    items: const [
      PlaybackQueueItem(key: 'second-id', title: '第2集'),
      PlaybackQueueItem(key: 'third-id', title: '第3集'),
    ],
    hasMore: false,
  );
  @override
  Future<void> loadMore() async {}
  @override
  Future<PlaybackRequest> resolve(
    String itemKey, {
    bool Function()? isCurrent,
  }) async {
    resolved.add(itemKey);
    if (fail) throw StateError('queue unavailable');
    return PlaybackRequest(
      url: 'https://example.test/third.mp4',
      title: '第3集',
      siteKey: 'site',
      vodId: itemKey,
      vodName: '同集测试',
      episodeName: '第3集',
      flag: 'line-a',
      directUrl: true,
    );
  }
}

Future<void> toggleTraffic(WidgetTester tester, SwitchFixture f) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.f10);
  await f.settle(tester);
  final menu = tester.widget<PlayerContextMenu>(find.byType(PlayerContextMenu));
  menu.sections
      .expand((s) => s.items)
      .singleWhere((i) => i.id == 'osd')
      .children
      .singleWhere((i) => i.id == 'osd_traffic')
      .onSelect!();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pump();
}

void main() {
  testWidgets(
    'settings only changes future default without reopening active player',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(tester);
      f.media.single.progress(const Duration(seconds: 52));
      await f.controller(tester).pause();
      final controller = f.controller(tester);
      final navigator = Navigator.of(tester.element(find.byType(PlayerPage)));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => PlaybackOptionsPage(state: f.state),
          ),
        ),
      );
      await f.settle(tester);
      await tester.tap(find.byKey(const ValueKey('settings-player-core-menu')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('MDK').last);
      await f.settle(tester);
      expect(f.state.playerOptions.playbackCore, PlayerCore.mdk);
      expect(f.media, hasLength(1));
      expect(f.media.single.opens, hasLength(1));
      expect(f.media.single.released, isFalse);
      navigator.pop();
      await f.settle(tester);
      expect(f.controller(tester), same(controller));
      expect(f.controller(tester).position, const Duration(seconds: 52));
      expect(f.controller(tester).isPlaying, isFalse);
      expect(find.text('MPV'), findsWidgets);
      await f.close(tester);
    },
  );
  testWidgets(
    'playing VOD retains position and queue identity without resolving another file',
    (tester) async {
      final queue = SwitchQueue();
      final f = SwitchFixture();
      await f.pump(tester, queue: queue, queueItemKey: 'second-id');
      f.media.first.progress(const Duration(seconds: 92));
      await f.settle(tester);
      await f.choose(tester, PlayerCore.mdk);
      expect(f.media, hasLength(2));
      expect(f.media.last.opens.single.play, isTrue);
      expect(
        f.media.last.opens.single.media.start,
        const Duration(seconds: 92),
      );
      expect(queue.resolved, isEmpty);
      expect(find.textContaining('第2集'), findsWidgets);
      await tester.tap(find.byTooltip('下一集（]）'));
      await f.settle(tester);
      expect(queue.resolved, ['third-id']);
      await f.close(tester);
      queue.dispose();
    },
  );

  testWidgets(
    'failed switched open stays on selected core and retry preserves pause intent',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(
        tester,
        setup: (s) async {
          await s.setPlayerOptions(
            s.playerOptions.copyWith(
              failureFallback: PlayerFailureFallback.off,
            ),
          );
        },
      );
      await f.controller(tester).pause();
      f.media.first.progress(const Duration(seconds: 73));
      await f.settle(tester);
      f.configure = (core) => SwitchMedia(core, f.events)..fail = true;
      await f.choose(tester, PlayerCore.mdk);
      expect(f.media.last.core, PlayerCore.mdk);
      expect(find.byKey(const ValueKey('player-error-retry')), findsOneWidget);
      expect(f.media.last.opens.every((open) => !open.play), isTrue);
      f.media.last.fail = false;
      await tester.tap(find.byKey(const ValueKey('player-error-retry')));
      await f.settle(tester);
      expect(find.byKey(const ValueKey('player-error-retry')), findsNothing);
      expect(f.media.last.opens.last.media.start, const Duration(seconds: 73));
      expect(f.media.last.playRequests, isNot(contains(true)));
      expect(f.controller(tester).isPlaying, isFalse);
      await f.close(tester);
    },
  );

  testWidgets(
    'failed switched open retries same queued identity without resolving queue',
    (tester) async {
      final queue = SwitchQueue();
      final f = SwitchFixture();
      await f.pump(tester, queue: queue, queueItemKey: 'second-id');
      await f.controller(tester).pause();
      f.media.first.progress(const Duration(seconds: 73));
      await f.settle(tester);
      f.configure = (core) => SwitchMedia(core, f.events)..fail = true;
      await f.choose(tester, PlayerCore.mdk);
      expect(queue.resolved, isEmpty);
      f.media.last.fail = false;
      await tester.tap(find.byKey(const ValueKey('player-error-retry')));
      await f.settle(tester);
      expect(queue.resolved, isEmpty);
      expect(
        f.media.last.opens.last.media.uri,
        'https://example.test/episode.mp4',
      );
      expect(f.media.last.opens.last.media.start, const Duration(seconds: 73));
      expect(f.controller(tester).isPlaying, isFalse);
      expect(find.textContaining('第2集'), findsWidgets);
      expect(f.state.playerOptions.playbackCore, PlayerCore.mdk);
      await f.close(tester);
    },
  );

  testWidgets(
    'backend creation failure retries intended core with original VOD state',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(tester);
      await f.controller(tester).pause();
      await f.controller(tester).setRate(1.75);
      f.media.first.progress(const Duration(seconds: 81));
      await f.settle(tester);
      f.configure = (_) => throw StateError('backend unavailable');
      await f.choose(tester, PlayerCore.mdk);
      expect(find.byKey(const ValueKey('player-error-retry')), findsOneWidget);
      expect(f.media.single.released, isFalse);
      expect(f.events, contains('mpv:stop'));
      expect(f.state.playerOptions.playbackCore, PlayerCore.mpv);
      f.configure = null;
      await tester.tap(find.byKey(const ValueKey('player-error-retry')));
      await f.settle(tester);
      expect(f.media, hasLength(2));
      expect(f.media.last.core, PlayerCore.mdk);
      expect(
        f.media.last.opens.single.media.start,
        const Duration(seconds: 81),
      );
      expect(f.media.last.opens.single.play, isFalse);
      expect(f.media.last.state.rate, 1.75);
      expect(f.media.first.released, isTrue);
      expect(f.state.playerOptions.playbackCore, PlayerCore.mdk);
      await f.close(tester);
    },
  );

  testWidgets(
    'navigation after failed core construction drops stale core retry',
    (tester) async {
      final queue = SwitchQueue();
      final f = SwitchFixture();
      await f.pump(tester, queue: queue, queueItemKey: 'second-id');
      f.configure = (_) => throw StateError('backend unavailable');
      await f.choose(tester, PlayerCore.mdk);
      f.configure = null;
      queue.fail = true;
      debugRevealPlayerControls(
        tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
      );
      await tester.pump();
      await tester.tap(find.byTooltip('下一集（]）').first);
      await f.settle(tester);
      expect(queue.resolved, ['third-id']);
      queue.fail = false;
      await tester.tap(find.byKey(const ValueKey('player-error-retry')));
      await f.settle(tester);
      expect(queue.resolved, ['third-id', 'third-id']);
      expect(f.media, hasLength(1));
      expect(
        f.media.single.opens.last.media.uri,
        'https://example.test/third.mp4',
      );
      expect(f.state.playerOptions.playbackCore, PlayerCore.mpv);
      await f.close(tester);
    },
  );

  for (final initialOpenPending in [true, false]) {
    testWidgets(
      'core switch preserves unresolved start only while initialOpenPending=$initialOpenPending',
      (tester) async {
        final f = SwitchFixture();
        await f.pump(
          tester,
          blockFirst: initialOpenPending,
          initialStart: const Duration(seconds: 81),
        );
        final old = f.media.single;
        expect(old.opens.single.media.start, const Duration(seconds: 81));
        if (!initialOpenPending) {
          old.progress(Duration.zero);
          await f.settle(tester);
        }
        expect(f.controller(tester).position, Duration.zero);
        await f.choose(tester, PlayerCore.mdk);
        expect(
          f.media.last.opens.single.media.start ?? Duration.zero,
          initialOpenPending ? const Duration(seconds: 81) : Duration.zero,
        );
        old.openGate?.complete();
        await f.settle(tester);
        await f.close(tester);
      },
    );
  }

  for (final pendingStop in [true, false]) {
    for (final resolveFails in [true, false]) {
      testWidgets(
        'queue navigation supersedes core switch pending ${pendingStop ? 'stop' : 'open'} with resolveFails=$resolveFails',
        (tester) async {
          final queue = SwitchQueue();
          final f = SwitchFixture();
          await f.pump(tester, queue: queue, queueItemKey: 'second-id');
          final old = f.media.single;
          await f.controller(tester).pause();
          old.progress(const Duration(seconds: 92));
          await f.settle(tester);
          final gate = Completer<void>();
          if (pendingStop) {
            old.stopGate = gate;
          } else {
            f.configure = (core) => SwitchMedia(core, f.events)
              ..openGate = gate
              ..completeOpenAfterDispose = true;
          }
          tester
              .widget<PopupMenuButton<PlayerCore>>(
                find.byKey(const ValueKey('player-core-menu')),
              )
              .onSelected!(PlayerCore.mdk);
          await f.settle(tester);
          final interrupted = f.controller(tester);
          f.configure = null;
          queue.fail = resolveFails;
          debugRevealPlayerControls(
            tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
          );
          await tester.pump();
          await tester.tap(find.byTooltip('下一集（]）').first);
          await f.settle(tester);
          expect(queue.resolved, ['third-id']);
          expect(f.controller(tester), isNot(same(interrupted)));
          expect(
            f.media
                .where((media) => media != f.media.last)
                .every((media) => media.released),
            isTrue,
          );
          if (!resolveFails) {
            expect(
              f.controller(tester).currentUrl,
              'https://example.test/third.mp4',
            );
            expect(f.controller(tester).isPlaying, isTrue);
            expect(f.controller(tester).position, const Duration(seconds: 1));
          }
          gate.complete();
          await f.settle(tester);
          if (!pendingStop) {
            expect(
              f.events,
              contains('mdk:opened:https://example.test/episode.mp4:92:false'),
            );
          }
          if (resolveFails) {
            queue.fail = false;
            await tester.tap(find.byKey(const ValueKey('player-error-retry')));
            await f.settle(tester);
            expect(queue.resolved, ['third-id', 'third-id']);
          }
          expect(f.controller(tester), isNot(same(interrupted)));
          expect(
            f.controller(tester).currentUrl,
            'https://example.test/third.mp4',
          );
          expect(f.controller(tester).isPlaying, isTrue);
          expect(f.controller(tester).position, const Duration(seconds: 1));
          expect(f.media.last.opens, hasLength(1));
          expect(
            f.media.last.opens.single.media.uri,
            'https://example.test/third.mp4',
          );
          expect(
            f.state.playerOptions.playbackCore,
            pendingStop ? PlayerCore.mpv : PlayerCore.mdk,
          );
          expect(find.textContaining('第3集'), findsWidgets);
          await f.close(tester);
        },
      );
    }
  }

  testWidgets(
    'repeated switch requests during stop are serialized and never dual-open',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(tester);
      final old = f.media.first;
      old.stopGate = Completer<void>();
      final selector = tester.widget<PopupMenuButton<PlayerCore>>(
        find.byKey(const ValueKey('player-core-menu')),
      );
      selector.onSelected!(PlayerCore.mdk);
      selector.onSelected!(PlayerCore.mdk);
      selector.onSelected!(PlayerCore.mpv);
      await f.settle(tester);
      expect(f.media, hasLength(1));
      expect(
        tester
            .widget<PopupMenuButton<PlayerCore>>(
              find.byKey(const ValueKey('player-core-menu')),
            )
            .enabled,
        isFalse,
      );
      old.stopGate!.complete();
      await f.settle(tester);
      expect(f.media, hasLength(2));
      expect(old.released, isTrue);
      expect(
        f.events.indexOf('mpv:stop'),
        lessThan(f.events.indexOf('mdk:open')),
      );
      await f.choose(tester, PlayerCore.mpv);
      expect(f.media, hasLength(3));
      expect(f.media[1].released, isTrue);
      await f.close(tester);
    },
  );

  testWidgets('switch during a pending old open ignores stale completion', (
    tester,
  ) async {
    final f = SwitchFixture();
    await f.pump(tester, blockFirst: true);
    final old = f.media.first;
    await f.choose(tester, PlayerCore.mdk);
    expect(f.media, hasLength(2));
    expect(old.released, isTrue);
    old.openGate!.complete();
    await f.settle(tester);
    expect(f.media.last.core, PlayerCore.mdk);
    expect(f.controller(tester).isLoading, isFalse);
    expect(f.media.last.opens, hasLength(1));
    await f.close(tester);
  });

  testWidgets(
    'page disposal while new open is pending cannot revive playback',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(tester);
      final gate = Completer<void>();
      f.configure = (core) => SwitchMedia(core, f.events)..openGate = gate;
      await f.choose(tester, PlayerCore.mdk);
      expect(f.media.last.opens, hasLength(1));
      await f.close(tester);
      gate.complete();
      await f.settle(tester);
      expect(f.media.every((m) => m.released), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('page disposal during old stop creates no replacement', (
    tester,
  ) async {
    final f = SwitchFixture();
    await f.pump(tester);
    final old = f.media.first;
    old.stopGate = Completer<void>();
    tester
        .widget<PopupMenuButton<PlayerCore>>(
          find.byKey(const ValueKey('player-core-menu')),
        )
        .onSelected!(PlayerCore.mdk);
    await f.settle(tester);
    await f.close(tester);
    old.stopGate!.complete();
    await f.settle(tester);
    expect(f.media, hasLength(1));
    expect(old.released, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'MDK switching preserves intent URL headers history and normal release',
    (tester) async {
      const url = 'https://example.test/episode.mp4';
      final f = SwitchFixture();
      await f.pump(tester, proxyUrl: 'http://127.0.0.1:9978/proxy/unused');
      await f.choose(tester, PlayerCore.mdk);
      expect(f.media.last.opens.single.media.uri, url);
      expect(f.media.last.opens.single.media.httpHeaders, {
        'Authorization': 'test-token',
      });
      expect(f.controller(tester).currentUrl, url);
      expect(f.state.captured.last, url);
      f.state.trafficReads.clear();
      f.media.last.buffering(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(f.state.trafficReads, isNotEmpty);
      expect(f.state.trafficReads.every((value) => value == url), isTrue);
      expect(find.textContaining('代理上游'), findsNothing);
      expect(find.textContaining('第2集'), findsWidgets);
      f.media.last.progress(const Duration(seconds: 94));
      await f.settle(tester);
      await f.close(tester);
      final history = f.state.recentHistory(sourceKey: '').single;
      expect(history.siteKey, 'test');
      expect(history.vodId, 'vod');
      expect(history.flag, 'line-a');
      expect(history.episodeName, '第2集');
      expect(history.episodeId, url);
      expect(history.positionMs, 94000);
      expect(f.state.released.where((value) => value == url), hasLength(1));
    },
  );

  testWidgets('existing proxy sampling remains available to either core', (
    tester,
  ) async {
    for (final core in PlayerCore.values) {
      final f = SwitchFixture();
      const url = 'https://example.test/episode.mp4';
      await f.pump(tester, core: core, proxyUrl: url);
      f.media.single.buffering(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      f.state.receivedBytes += 1000;
      await tester.pump(const Duration(seconds: 1));
      expect(f.controller(tester).bytesPerSecond, greaterThan(0));
      expect(find.textContaining('代理上游'), findsNothing);
      await f.close(tester);
    }
  });

  testWidgets('MDK local files do not sample network traffic', (tester) async {
    final f = SwitchFixture();
    await f.pump(tester, local: true, core: PlayerCore.mdk);
    f.media.single.buffering(true);
    await tester.pump(const Duration(seconds: 2));
    expect(f.controller(tester).bytesPerSecond, isNull);
    expect(f.state.trafficReads, isEmpty);
    await f.close(tester);
  });

  testWidgets(
    'stopping sampling clears baseline while clock ticker stays alive',
    (tester) async {
      final f = SwitchFixture();
      const url = 'https://example.test/episode.mp4';
      await f.pump(
        tester,
        proxyUrl: url,
        setup: (s) async {
          await s.setOsdFlag(OsdFlag.traffic, true);
        },
      );
      await tester.pump(const Duration(seconds: 1));
      f.state.receivedBytes += 1000;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(f.controller(tester).bytesPerSecond, greaterThan(0));
      await toggleTraffic(tester, f);
      expect(
        debugOsdTickerRunning(
          tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
        ),
        isTrue,
      );
      expect(f.controller(tester).bytesPerSecond, isNull);
      f.state.receivedBytes += 100000;
      await toggleTraffic(tester, f);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(f.controller(tester).bytesPerSecond, isNull);
      f.state.receivedBytes += 1000;
      await tester.pump(const Duration(seconds: 1));
      expect(f.controller(tester).bytesPerSecond, greaterThan(0));
      await f.close(tester);
    },
  );

  testWidgets(
    'buffering samples with OSD traffic off then resets when buffering ends',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(
        tester,
        proxyUrl: 'https://example.test/episode.mp4',
        setup: (s) async {
          await s.setOsdFlag(OsdFlag.traffic, false);
        },
      );
      f.media.first.buffering(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      f.state.receivedBytes += 1000;
      await tester.pump(const Duration(seconds: 1));
      expect(f.controller(tester).bytesPerSecond, greaterThan(0));
      f.media.first.buffering(false);
      await tester.pump();
      expect(f.controller(tester).bytesPerSecond, isNull);
      await f.close(tester);
    },
  );

  testWidgets('context menu offers both cores and exposes the selected core', (
    tester,
  ) async {
    final f = SwitchFixture();
    await f.pump(tester, size: const Size(800, 600));
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await f.settle(tester);
    final menu = tester.widget<PlayerContextMenu>(
      find.byType(PlayerContextMenu),
    );
    final core = menu.sections
        .expand((s) => s.items)
        .singleWhere((i) => i.id == 'player_core');
    expect(core.children.map((i) => i.label), ['MPV', 'MDK']);
    expect(core.children.first.selected, isTrue);
    core.children.last.onSelect!();
    await f.settle(tester);
    expect(f.media.last.core, PlayerCore.mdk);
    expect(tester.takeException(), isNull);
    await f.close(tester);
  });
}
