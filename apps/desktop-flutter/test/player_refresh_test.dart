import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_swap.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'live_playback_session_test.dart' as live;
import 'player_core_switch_test.dart' show SwitchMedia;
import 'support/player_page_harness.dart' show installWindowManagerMocks;
import 'player_history_lines_test.dart'
    show
        closeHistory,
        historyLines,
        historyRequest,
        mountHistory,
        settleHistory;

Future<void> _refreshFromToolbar(WidgetTester tester) async {
  final refresh = find.byTooltip('刷新播放');
  expect(refresh, findsOneWidget);
  await tester.tap(refresh);
  await tester.pump();
}

Future<void> _refreshFromMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(300, 260), buttons: kSecondaryButton);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('player-menu-item-section:播放')));
  await tester.pump();
  final row = find.byKey(const ValueKey('player-menu-item-refresh'));
  expect(find.descendant(of: row, matching: find.text('刷新播放')), findsOneWidget);
  await tester.ensureVisible(row);
  await tester.tap(row);
  await tester.pump();
}

void main() {
  for (final paused in [true, false]) {
    final playback = paused ? 'paused' : 'playing';
    testWidgets(
      'toolbar refresh resolves the $playback VOD episode and its selected quality',
      (tester) async {
        final request = historyRequest().copyWith(
          episodeTarget: '9@40001',
          url: 'https://media.test/expired.m3u8',
          headers: {'X-Expired': 'do-not-forward'},
          lineRoutes: const {
            '线路一': SwapLineRoute(
              siteKey: 'episode-site',
              siteName: '测试站',
              vodId: 'episode-vod',
            ),
          },
          qualities: const [
            PlaybackQuality(name: '高清', url: 'https://candidate.test/hd'),
            PlaybackQuality(name: '原画', url: 'https://candidate.test/original'),
          ],
          qualityIndex: 1,
        );
        final f = await mountHistory(
          tester,
          request: request,
          hydrationEnabled: false,
        );
        expect(f.media.opened.single.uri, 'https://media.test/expired.m3u8');
        f.media.progress(84);
        await tester.pump();
        if (paused) {
          await tester.tap(find.byTooltip('暂停（空格）'));
          await tester.pump();
        }
        expect(f.media.state.playing, !paused);
        final playing = <bool>[];
        final subscription = f.media.stream.playing.listen(playing.add);
        addTearDown(subscription.cancel);

        final resolve = f.state.resolveGate = Completer<PlaybackDecision?>();
        if (paused) {
          // Both taps reach the old enabled button before the next frame.
          await tester.tap(find.byTooltip('刷新播放'));
        }
        await _refreshFromToolbar(tester);
        expect(f.state.targets, hasLength(1));
        expect(f.state.forSource.single, (
          sourceKey: 'original-config',
          siteKey: 'episode-site',
          vodId: 'episode-vod',
          flag: 'original-backend',
          target: '9@40001',
        ));
        expect(f.state.targets.single.quality, 1);
        expect(f.media.opened, hasLength(1));
        expect(
          f.media.state.playing,
          isFalse,
          reason: 'The old stream must be quiet while resolution is pending.',
        );
        resolve.complete(
          PlaybackDecision(
            action: PlaybackAction.direct,
            url: 'https://media.test/renewed.m3u8',
            headers: HeaderMap({'Authorization': 'renewed-token'}),
            qualities: request.qualities,
            qualityIndex: 1,
          ),
        );
        await settleHistory(tester);

        expect(f.media.opened, hasLength(2));
        expect(f.media.opened.last.uri, 'https://media.test/renewed.m3u8');
        expect(f.media.opened.last.httpHeaders, {
          'Authorization': 'renewed-token',
        });
        expect(f.media.state.position, const Duration(seconds: 84));
        expect(f.media.state.playing, !paused);
        if (paused) {
          expect(
            playing,
            isNot(contains(true)),
            reason: 'Refreshing a paused stream must not briefly play it.',
          );
        }
        await closeHistory(tester);
      },
    );

    testWidgets(
      'error Retry after a failed refresh restores the $playback VOD at the saved position',
      (tester) async {
        final f = await mountHistory(
          tester,
          request: historyRequest().copyWith(
            startPosition: const Duration(seconds: 8),
          ),
          hydrationEnabled: false,
        );
        f.media.progress(73);
        await tester.pump();
        if (paused) {
          await tester.tap(find.byTooltip('暂停（空格）'));
          await tester.pump();
        }
        expect(f.media.state.playing, !paused);

        final failed = f.state.resolveGate = Completer<PlaybackDecision?>();
        await _refreshFromToolbar(tester);
        failed.complete(null);
        await settleHistory(tester);
        final retry = find.byKey(const ValueKey('player-error-retry'));
        expect(retry, findsOneWidget);
        expect(
          f.media.state.playing,
          isFalse,
          reason: 'The old stream must not play behind the error panel.',
        );
        expect(f.state.targets.map((call) => call.target), ['target-2']);
        expect(f.media.opened, hasLength(1));

        // A stopped engine can report zero while the error panel is visible.
        f.media.progress(0, playing: false);
        await tester.pump();
        final renewed = f.state.resolveGate = Completer<PlaybackDecision?>();
        await tester.tap(retry);
        await tester.pump();
        expect(f.state.targets.map((call) => call.target), [
          'target-2',
          'target-2',
        ]);
        renewed.complete(
          const PlaybackDecision(
            action: PlaybackAction.direct,
            url: 'https://media.test/recovered.m3u8',
          ),
        );
        await settleHistory(tester);
        expect(retry, findsNothing);
        expect(f.media.opened.map((media) => media.uri), [
          'https://media.test/resolved-2.m3u8',
          'https://media.test/recovered.m3u8',
        ]);
        expect(f.media.state.position, const Duration(seconds: 73));
        expect(f.media.state.playing, !paused);
        await closeHistory(tester);
      },
    );
  }

  const direct = PlaybackRequest(
    url: 'https://media.test/direct.mp4',
    title: '直连视频',
    siteKey: 'webhome:test',
    vodId: 'test',
    vodName: '直连视频',
    episodeName: '视频',
    flag: '',
    directUrl: true,
    headers: {'Referer': 'https://media.test/'},
  );
  for (final request in [
    direct,
    PlaybackRequest.localFile(path: '/tmp/refresh-local.mp4'),
  ]) {
    final source = request.isLocal ? 'local file' : 'direct URL';
    testWidgets('refresh reconnects the playing $source without resolving', (
      tester,
    ) async {
      final f = await mountHistory(
        tester,
        request: request,
        hydrationEnabled: false,
      );
      final original = f.media.opened.single;
      f.media.progress(42);
      await tester.pump();
      if (request.isLocal) {
        await _refreshFromToolbar(tester);
      } else {
        await _refreshFromMenu(tester);
      }
      await settleHistory(tester);
      expect(f.state.targets, isEmpty);
      expect(f.media.opened, hasLength(2));
      expect(f.media.opened.last.uri, original.uri);
      expect(f.media.opened.last.httpHeaders, original.httpHeaders);
      expect(f.media.state.position, const Duration(seconds: 42));
      expect(f.media.state.playing, isTrue);
      await closeHistory(tester);
    });
  }

  testWidgets('toolbar refresh reconnects live without a VOD seek', (
    tester,
  ) async {
    final f = live.fixture();
    await tester.runAsync(f.state.bootstrap);
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    installWindowManagerMocks(tester);
    late SwitchMedia media;
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          state: f.state,
          request: f.session.request,
          liveSession: f.session,
          playerFactory: (core) =>
              Player(platformPlayer: media = SwitchMedia(core, [])),
        ),
      ),
    );
    await settleHistory(tester);
    expect(media.opens.single.media.uri, 'https://fixture.test/b');
    media.progress(const Duration(minutes: 6));
    await tester.pump();
    await _refreshFromToolbar(tester);
    await settleHistory(tester);
    expect(media.opens, hasLength(2));
    expect(media.opens.last.media.uri, 'https://fixture.test/b');
    expect(media.opens.last.media.httpHeaders, {
      'User-Agent': 'channel-agent',
      'Referer': 'https://fixture.test/',
    });
    expect(media.opens.last.media.start, isNull);
    expect(media.seeks, isEmpty);
    expect(media.state.playing, isTrue);
    await closeHistory(tester);
  });

  testWidgets('a late refresh cannot reopen the previous episode', (
    tester,
  ) async {
    final f = await mountHistory(
      tester,
      request: historyRequest(playLines: historyLines)
          .copyWith(episodeIndex: 1),
    );
    final resolve = f.state.resolveGate = Completer<PlaybackDecision?>();
    await _refreshFromToolbar(tester);
    expect(f.state.targets.single.target, 'target-2');
    await tester.tap(find.byTooltip('下一集（]）'));
    await settleHistory(tester);
    expect(f.state.targets.last.target, 'target-3');
    expect(f.media.opened.last.uri, 'https://proxy.test/target-3/q0.m3u8');

    resolve.complete(
      const PlaybackDecision(
        action: PlaybackAction.direct,
        url: 'https://media.test/stale.m3u8',
      ),
    );
    await settleHistory(tester);
    expect(f.media.opened.map((m) => m.uri), [
      'https://media.test/resolved-2.m3u8',
      'https://proxy.test/target-3/q0.m3u8',
    ]);
    final current = f.state.resolveGate = Completer<PlaybackDecision?>();
    await _refreshFromToolbar(tester);
    expect(f.state.targets.map((call) => call.target), [
      'target-2',
      'target-3',
      'target-3',
    ]);
    current.complete(
      const PlaybackDecision(
        action: PlaybackAction.direct,
        url: 'https://media.test/renewed-3.m3u8',
      ),
    );
    await settleHistory(tester);
    expect(f.media.opened.last.uri, 'https://media.test/renewed-3.m3u8');
    expect(tester.takeException(), isNull);
    await closeHistory(tester);
  });
}
