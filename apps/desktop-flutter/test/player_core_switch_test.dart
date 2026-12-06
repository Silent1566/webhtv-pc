// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/proxy_policy.dart';
import 'package:webhtv_pc/core/playback_queue.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/texture_playback_backend.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/player_controller.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/player_page_harness.dart' show installWindowManagerMocks;

class SwitchMedia extends PlatformPlayer implements TexturePlaybackBackend {
  SwitchMedia(this.core, this.events)
    : super(configuration: const PlayerConfiguration());
  final PlayerCore core;
  final List<String> events;
  final opens = <({Media media, bool play})>[];
  final seeks = <Duration>[];
  final playRequests = <bool>[];
  PlayerOptions? options;
  Completer<void>? openGate;
  Completer<void>? stopGate;
  bool fail = false;
  bool released = false;
  bool completeOpenAfterDispose = false;
  Future<void>? disposal;
  @override
  final ValueNotifier<int?> textureId = ValueNotifier<int?>(null);
  @override
  final ValueNotifier<Size?> videoSize = ValueNotifier<Size?>(null);
  @override
  Future<void> applyOptions(PlayerOptions value) async => options = value;
  @override
  Future<void> setSubtitleOffset(int milliseconds) async {}
  void buffering(bool value) {
    state = state.copyWith(buffering: value);
    bufferingController.add(value);
  }

  @override
  Future<void> setAudioOffset(int milliseconds) async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final media = playable as Media;
    final gate = openGate;
    events.add('${core.name}:open');
    opens.add((media: media, play: play));
    playRequests.add(play);
    await gate?.future;
    if (released && !completeOpenAfterDispose) return;
    if (fail) throw StateError('unsupported media');
    state = state.copyWith(
      duration: const Duration(minutes: 10),
      position: media.start ?? const Duration(seconds: 1),
      playing: play,
    );
    durationController.add(state.duration);
    positionController.add(state.position);
    playingController.add(play);
    events.add(
      '${core.name}:opened:${media.uri}:${state.position.inSeconds}:$play',
    );
  }

  void progress(Duration position) {
    state = state.copyWith(position: position);
    positionController.add(position);
  }

  @override
  Future<void> stop() async {
    events.add('${core.name}:stop');
    await stopGate?.future;
    state = state.copyWith(playing: false);
    if (!released) playingController.add(false);
  }

  @override
  Future<void> play() async {
    playRequests.add(true);
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> pause() async {
    playRequests.add(false);
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> setRate(double rate) async {
    state = state.copyWith(rate: rate);
    rateController.add(rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    state = state.copyWith(volume: volume);
    volumeController.add(volume);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    progress(position);
  }

  @override
  Future<void> setPlaylistMode(PlaylistMode mode) async {}
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {}
  @override
  Future<void> setAudioTrack(AudioTrack track) async {}
  @override
  Future<void> dispose() {
    if (disposal != null) return disposal!;
    released = true;
    events.add('${core.name}:dispose');
    final gate = completeOpenAfterDispose ? openGate : null;
    return disposal = (gate?.future ?? Future<void>.value())
        .then((_) => super.dispose())
        .then((_) {
          textureId.dispose();
          videoSize.dispose();
        });
  }
}

class SwitchAppState extends AppState {
  SwitchAppState({required super.paths, required super.log});
  final captured = <String>[];
  final released = <String>[];
  final trafficReads = <String>[];
  String? proxyUrl;
  int receivedBytes = 0;

  @override
  VoidCallback captureProxySessionRelease(String mediaUrl) {
    captured.add(mediaUrl);
    return () => released.add(mediaUrl);
  }

  @override
  ProxyTrafficSnapshot? proxyTrafficFor(String playbackUrl) {
    trafficReads.add(playbackUrl);
    return playbackUrl == proxyUrl
        ? (sessionId: 'proxy-test', receivedBytes: receivedBytes)
        : null;
  }
}

class SwitchFixture {
  final media = <SwitchMedia>[];
  final events = <String>[];
  late SwitchAppState state;
  SwitchMedia Function(PlayerCore)? configure;
  PlayerController controller(WidgetTester tester) => debugPlayerController(
    tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
  );
  Future<void> pump(
    WidgetTester tester, {
    bool live = false,
    PlaybackQueue? queue,
    String? queueItemKey,
    bool blockFirst = false,
    Duration? initialStart,
    bool local = false,
    PlayerCore core = PlayerCore.mpv,
    String? proxyUrl,
    Future<void> Function(SwitchAppState)? setup,
    Size size = const Size(1280, 720),
  }) async {
    final temp = Directory.systemTemp.createTempSync('core-switch');
    state = SwitchAppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': temp.path,
          'data': temp.path,
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/state',
        },
      ),
      log: LogService(),
    );
    await tester.runAsync(() async {
      await state.bootstrap();
      await state.setPlayerOptions(
        state.playerOptions.copyWith(preloadNext: false, playbackCore: core),
      );
      state.proxyUrl = proxyUrl;
      await setup?.call(state);
    });
    installWindowManagerMocks(tester);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() async {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      state.dispose();
      for (final backend in media) {
        unawaited(backend.dispose());
      }
      temp.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('core-switch-capture'),
        child: MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: PlayerPage(
            state: state,
            queue: queue,
            queueItemKey: queueItemKey,
            request: PlaybackRequest(
              url: local
                  ? '/tmp/episode.mp4'
                  : 'https://example.test/episode.mp4',
              title: '同集测试',
              sourceKind: local
                  ? PlaybackSourceKind.local
                  : PlaybackSourceKind.remote,
              siteKey: 'test',
              vodId: 'vod',
              vodName: '同集测试',
              flag: 'line-a',
              episodeName: '第2集',
              episodeIndex: 1,
              headers: const {'Authorization': 'test-token'},
              isLive: live,
              startPosition: initialStart,
              directUrl: true,
            ),
            playerFactory: (core) {
              final backend =
                  configure?.call(core) ?? SwitchMedia(core, events);
              if (blockFirst && media.isEmpty) {
                backend.openGate = Completer<void>();
              }
              media.add(backend);
              return Player(platformPlayer: backend);
            },
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  Future<void> choose(WidgetTester tester, PlayerCore core) async {
    debugRevealPlayerControls(
      tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('player-core-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(ValueKey('player-core-${core.name}')));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  }
}

Future<void> captureCoreSwitch(WidgetTester tester, String name) async {
  final directory = Platform.environment['CORE_SWITCH_CAPTURE_DIR'];
  if (directory == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('core-switch-capture')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(directory).createSync(recursive: true);
      File('$directory/$name.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    final font = Platform.environment['CORE_SWITCH_CJK_FONT'];
    if (font == null) return;
    await (FontLoader('Roboto')..addFont(
          Future.value(ByteData.sublistView(File(font).readAsBytesSync())),
        ))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final size in [const Size(1280, 720), const Size(800, 600)]) {
    testWidgets('core switch renders selector and menus at $size', (
      tester,
    ) async {
      final f = SwitchFixture();
      await f.pump(tester, size: size);
      await f.choose(tester, PlayerCore.mdk);
      debugRevealPlayerControls(
        tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final tag = '${size.width.toInt()}x${size.height.toInt()}-dark';
      await captureCoreSwitch(tester, 'after-$tag-player');
      await tester.tap(find.byKey(const ValueKey('player-core-menu')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('player-core-mdk')), findsOneWidget);
      await captureCoreSwitch(tester, 'after-$tag-core-menu');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await f.settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('player-menu-item-section:播放')),
      );
      await f.settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('player-menu-item-player_core')),
      );
      await f.settle(tester);
      expect(
        find.byKey(const ValueKey('player-menu-item-player_core_mdk')),
        findsOneWidget,
      );
      await captureCoreSwitch(tester, 'after-$tag-context-menu');
      expect(tester.takeException(), isNull);
      await f.close(tester);
    });
  }
  testWidgets(
    'visible core selector renders and selecting current core is no-op',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(tester);
      expect(find.byKey(const ValueKey('player-core-menu')), findsOneWidget);
      expect(find.text('MPV'), findsWidgets);
      await f.choose(tester, PlayerCore.mpv);
      expect(f.media, hasLength(1));
      expect(f.media.single.opens, hasLength(1));
      expect(f.state.playerOptions.playbackCore, PlayerCore.mpv);
      await f.close(tester);
    },
  );
  testWidgets(
    'switch preserves paused position rate muted resume volume and headers',
    (tester) async {
      final f = SwitchFixture();
      await f.pump(tester);
      final old = f.media.single;
      old.progress(const Duration(seconds: 84));
      await f.controller(tester).setRate(1.5);
      await f.controller(tester).setVolume(37);
      await f.controller(tester).toggleMute();
      await f.controller(tester).pause();
      await f.settle(tester);
      await f.choose(tester, PlayerCore.mdk);
      final next = f.media.last;
      expect(f.media, hasLength(2));
      expect(old.released, isTrue);
      expect(
        f.events.indexOf('mpv:stop'),
        lessThan(f.events.indexOf('mdk:open')),
      );
      expect(next.opens.single.media.uri, old.opens.single.media.uri);
      expect(next.opens.single.media.httpHeaders, {
        'Authorization': 'test-token',
      });
      expect(next.opens.single.media.start, const Duration(seconds: 84));
      expect(next.opens.single.play, isFalse);
      expect(next.playRequests, isNot(contains(true)));
      expect(next.state.rate, 1.5);
      expect(f.controller(tester).volume, 0);
      await f.controller(tester).toggleMute();
      expect(f.controller(tester).volume, 37);
      expect(f.state.playerOptions.playbackCore, PlayerCore.mdk);
      final reloaded = AppState(paths: f.state.paths, log: LogService());
      await tester.runAsync(() => reloaded.bootstrap());
      expect(reloaded.playerOptions.playbackCore, PlayerCore.mdk);
      reloaded.dispose();
      expect(next.options?.playbackCore, PlayerCore.mdk);
      expect(find.textContaining('第2集'), findsWidgets);
      await f.close(tester);
    },
  );
  testWidgets('live switch reopens without an old time or seek', (
    tester,
  ) async {
    final f = SwitchFixture();
    await f.pump(tester, live: true);
    f.media.single.progress(const Duration(minutes: 6));
    await f.settle(tester);
    await f.choose(tester, PlayerCore.mdk);
    expect(f.media, hasLength(2));
    expect(f.media.last.core, PlayerCore.mdk);
    expect(f.media.last.opens.single.media.start, isNull);
    expect(f.media.last.seeks, isEmpty);
    expect(f.media.last.opens.single.play, isTrue);
    await f.close(tester);
  });
}
