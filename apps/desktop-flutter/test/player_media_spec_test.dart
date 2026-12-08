// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/media_spec.dart';
import 'package:webhtv_pc/core/playback_queue.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_swap.dart';
import 'package:webhtv_pc/ui/player_episode_panel.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/texture_playback_backend.dart';
import 'package:webhtv_pc/ui/media_spec_badges.dart';
import 'package:webhtv_pc/ui/player_controller.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'support/test_fonts.dart';

import 'player_core_switch_test.dart'
    show SwitchFixture, SwitchMedia, captureCoreSwitch;
import 'player_core_switch_lifecycle_test.dart' show SwitchQueue;

class _Media extends PlatformPlayer implements TexturePlaybackBackend {
  _Media() : super(configuration: const PlayerConfiguration());
  @override
  final textureId = ValueNotifier<int?>(null);
  @override
  final videoSize = ValueNotifier<Size?>(null);
  @override
  Future<void> applyOptions(PlayerOptions options) async {}
  @override
  Future<void> setSubtitleOffset(int milliseconds) async {}
  @override
  Future<void> setAudioOffset(int milliseconds) async {}

  Completer<void>? opening;
  Object? failure;

  void metadata({int width = 1920, String codec = 'h264'}) {
    final video = VideoTrack('1', null, null, codec: codec);
    const audio = AudioTrack('2', null, null, codec: 'aac');
    state = state.copyWith(
      width: width,
      height: 1080,
      videoParams: VideoParams(dw: width, dh: 1080),
      audioParams: const AudioParams(channels: 'stereo'),
      tracks: Tracks(video: [video], audio: [audio]),
      track: Track(video: video, audio: audio),
    );
    videoParamsController.add(state.videoParams);
    audioParamsController.add(state.audioParams);
    widthController.add(state.width);
    heightController.add(state.height);
    tracksController.add(state.tracks);
    trackController.add(state.track);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await opening?.future;
    if (failure != null) throw failure!;
    state = PlayerState().copyWith(duration: const Duration(minutes: 20));
    tracksController.add(state.tracks);
    trackController.add(state.track);
    videoParamsController.add(state.videoParams);
    widthController.add(state.width);
    heightController.add(state.height);
    durationController.add(state.duration);
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> dispose() async {
    await super.dispose();
  }
}

class _DelayedQueue extends SwitchQueue {
  final gate = Completer<void>();
  @override
  PlaybackQueueSnapshot get snapshot => PlaybackQueueSnapshot(
    items: const [
      PlaybackQueueItem(key: 'second-id', title: '第2集'),
      PlaybackQueueItem(key: 'third-id', title: '第3集'),
      PlaybackQueueItem(key: 'fourth-id', title: '第4集'),
    ],
    hasMore: false,
  );
  @override
  Future<PlaybackRequest> resolve(
    String key, {
    bool Function()? isCurrent,
  }) async {
    if (key == 'third-id') {
      return (await super.resolve(key, isCurrent: isCurrent)).copyWith(
        url: 'https://example.test/episode.1080p.HDR.mkv',
        flag: '4K',
        playLines: const [
          VodPlayLine(flag: '4K', sourceFlag: 'Atmos', episodes: []),
        ],
      );
    }
    await gate.future;
    return super.resolve(key, isCurrent: isCurrent);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadFixtureFonts(cjkFamily: 'Roboto'));

  for (final startExternal in [true, false]) {
    testWidgets(
      'external line excludes original-title claims startExternal=$startExternal',
      (tester) async {
        final f = SwitchFixture();
        await f.pump(tester);
        await f.close(tester);
        final original = VodPlayLine(
          flag: 'original',
          episodes: [
            VodEpisode(name: '第1集', url: 'https://example.test/original.mkv'),
          ],
        );
        final external = VodPlayLine(
          flag: 'external AAC',
          sourceFlag: 'DTS',
          episodes: [
            VodEpisode(
              name: '第1集 HEVC',
              url: 'https://example.test/external.DV.mkv',
            ),
          ],
        );
        final initial = startExternal ? external : original;
        final media = SwitchMedia(PlayerCore.mpv, f.events);
        await tester.pumpWidget(
          MaterialApp(
            home: PlayerPage(
              state: f.state,
              request: PlaybackRequest(
                url: initial.episodes.first.url,
                title: 'Original 4K HDR',
                vodName: 'Original Atmos',
                siteKey: 'original-site',
                vodId: 'original-vod',
                episodeName: initial.episodes.first.name,
                flag: initial.flag,
                directUrl: true,
                playLines: [original, external],
                lineRoutes: const {
                  'external AAC': SwapLineRoute(
                    siteKey: 'external-site',
                    siteName: 'External',
                    vodId: 'external-vod',
                  ),
                },
              ),
              playerFactory: (_) => Player(platformPlayer: media),
            ),
          ),
        );
        await f.settle(tester);
        debugRevealPlayerControls(
          tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
        );
        await tester.pump();
        if (!startExternal) {
          expect(find.text('4K'), findsOneWidget);
          expect(find.text('HDR'), findsOneWidget);
          expect(find.text('Atmos'), findsOneWidget);
          await tester.tap(find.text('选集（1）'));
          await f.settle(tester);
          final panel = tester.widget<PlayerEpisodePanel>(
            find.byType(PlayerEpisodePanel),
          );
          Navigator.of(tester.element(find.byType(PlayerEpisodePanel))).pop();
          panel.onSelectEpisode(external.flag, 0);
          await f.settle(tester);
          debugRevealPlayerControls(
            tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
          );
          await tester.pump();
        }
        expect(find.text('当前实测'), findsNothing);
        expect(find.text('来源标注'), findsOneWidget);
        expect(find.text('4K'), findsNothing);
        expect(find.text('HDR'), findsNothing);
        expect(find.text('Atmos'), findsNothing);
        expect(find.text('HEVC'), findsOneWidget);
        expect(find.text('Dolby Vision'), findsOneWidget);
        expect(find.text('AAC'), findsOneWidget);
        await f.close(tester);
      },
    );
  }

  for (final width in [1280.0, 440.0]) {
    testWidgets(
      'player badges visible and cleared during queue resolution $width',
      (tester) async {
        final f = SwitchFixture();
        final queue = _DelayedQueue();
        await f.pump(
          tester,
          queue: queue,
          queueItemKey: 'second-id',
          size: Size(width, 720),
        );
        await tester.tap(find.byTooltip('下一集（]）').first);
        await f.settle(tester);
        expect(find.text('1080p'), findsOneWidget);
        expect(find.text('4K'), findsNothing);
        expect(find.text('HDR'), findsOneWidget);
        expect(find.text('Atmos'), findsOneWidget);
        final backend = f.media.single;
        const video = VideoTrack('1', null, null, codec: 'h264');
        const audio = AudioTrack('2', null, null, codec: 'aac');
        backend.state = backend.state.copyWith(
          width: 1920,
          height: 1080,
          videoParams: const VideoParams(dw: 1920, dh: 1080),
          audioParams: const AudioParams(channels: 'stereo'),
          tracks: const Tracks(video: [video], audio: [audio]),
          track: const Track(video: video, audio: audio),
        );
        backend.tracksController.add(backend.state.tracks);
        backend.trackController.add(backend.state.track);
        backend.videoParamsController.add(backend.state.videoParams);
        backend.audioParamsController.add(backend.state.audioParams);
        backend.widthController.add(backend.state.width);
        backend.heightController.add(backend.state.height);
        debugRevealPlayerControls(
          tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
        );
        await f.settle(tester);
        expect(find.byType(MediaSpecBadges), findsOneWidget);
        expect(find.text('当前实测'), findsOneWidget);
        expect(find.text('1920×1080'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await captureCoreSwitch(
          tester,
          'player-media-spec-after-${width.toInt()}',
        );
        await tester.tap(find.byTooltip('下一集（]）').first);
        await f.settle(tester);
        expect(find.text('当前实测'), findsNothing);
        backend.videoParamsController.add(
          const VideoParams(dw: 3840, dh: 2160),
        );
        backend.audioParamsController.add(const AudioParams(channels: '7.1'));
        await f.settle(tester);
        expect(find.byType(MediaSpecBadges), findsNothing);
        queue.fail = true;
        queue.gate.complete();
        await f.settle(tester);
        expect(find.text('当前实测'), findsNothing);
        expect(tester.takeException(), isNull);
        await f.close(tester);
        queue.dispose();
      },
    );
  }

  testWidgets('active values override source; HDR and Atmos stay source-only', (
    tester,
  ) async {
    final media = _Media();
    final controller = PlayerController(player: Player(platformPlayer: media));
    addTearDown(controller.dispose);
    await tester.runAsync(() async {
      await controller.open(
        'https://example.test/a.mkv',
        awaitFirstFrame: false,
      );
      media.metadata();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaSpecBadges(
            source: parseSourceMediaSpecs(['4K HEVC DTS 7.1 HDR Atmos']),
            measured: controller.currentMediaSpecs,
          ),
        ),
      ),
    );
    for (final label in [
      '1920×1080',
      'H.264',
      'AAC',
      '双声道',
      'HDR',
      'Atmos',
      '当前实测',
      '来源标注',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    for (final label in ['4K', 'HEVC', 'DTS', '7.1']) {
      expect(find.text(label), findsNothing);
    }
  });

  test(
    'resolve, pending open, failure and next open isolate metadata',
    () async {
      final media = _Media();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
      );
      addTearDown(controller.dispose);
      await controller.open(
        'https://example.test/a.mkv',
        awaitFirstFrame: false,
      );
      media.metadata();
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, hasLength(4));
      controller.invalidateMediaSpecs();
      media.metadata(width: 3840, codec: 'hevc');
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, isEmpty);
      media.opening = Completer<void>();
      final next = controller.open(
        'https://example.test/b.mkv',
        awaitFirstFrame: false,
      );
      await Future<void>.delayed(Duration.zero);
      media.metadata(width: 3840, codec: 'hevc');
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, isEmpty);
      media.opening!.complete();
      expect((await next).succeeded, isTrue);
      expect(controller.currentMediaSpecs, isEmpty);
      media.metadata(width: 1280);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs.first.label, '1280×1080');
      media.videoParamsController.add(const VideoParams(dw: 3840, dh: 2160));
      media.widthController.add(3840);
      media.heightController.add(2160);
      media.audioParamsController.add(const AudioParams(channels: '7.1'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs.first.label, '1280×1080');
      expect(controller.currentMediaSpecs.last.label, '双声道');

      media.failure = StateError('open failed');
      expect(
        (await controller.open(
          'https://example.test/c.mkv',
          awaitFirstFrame: false,
        )).succeeded,
        isFalse,
      );
      media.metadata();
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, isEmpty);
      media.failure = null;
      expect(
        (await controller.open(
          'https://example.test/d.mkv',
          awaitFirstFrame: false,
        )).succeeded,
        isTrue,
      );
      expect(controller.currentMediaSpecs, isEmpty);
    },
  );

  test(
    'superseded pending open cannot re-enable old measured badges',
    () async {
      final media = _Media();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
      );
      addTearDown(controller.dispose);
      media.opening = Completer<void>();
      final pending = controller.open(
        'https://example.test/old.mkv',
        awaitFirstFrame: false,
      );
      await Future<void>.delayed(Duration.zero);
      controller.invalidateMediaSpecs();
      media.opening!.complete();
      await pending;
      media.metadata();
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, isEmpty);
      await controller.open(
        'https://example.test/new.mkv',
        awaitFirstFrame: false,
      );
      media.metadata();
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, hasLength(4));
      media.errorController.add('Playback failed');
      await Future<void>.delayed(Duration.zero);
      media.metadata(width: 3840);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentMediaSpecs, isEmpty);
    },
  );

  test('filename source specs beat generic line labels', () {
    final specs = parseSourceMediaSpecs([
      'episode.1080p.HDR.mkv',
      '4K',
      'Atmos',
    ]);
    expect(specs.map((spec) => spec.label), contains('1080p'));
    expect(specs.map((spec) => spec.label), isNot(contains('4K')));
    expect(specs.map((spec) => spec.label), contains('HDR'));
    expect(specs.map((spec) => spec.label), contains('Atmos'));
  });

  test(
    'raw video params retain dimensions when display dimensions are absent',
    () async {
      final media = _Media();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
      );
      addTearDown(controller.dispose);
      await controller.open(
        'https://example.test/a.mkv',
        awaitFirstFrame: false,
      );
      media.state = PlayerState().copyWith(
        duration: const Duration(minutes: 20),
        videoParams: const VideoParams(w: 720, h: 576),
        track: Track(video: VideoTrack('1', null, null, codec: 'h264')),
        tracks: const Tracks(
          video: [VideoTrack('1', null, null, codec: 'h264')],
        ),
      );
      expect(controller.currentMediaSpecs.first.label, '720×576');
    },
  );

  test(
    'auto ambiguity hides codecs but preserves current dimensions and channels',
    () async {
      final media = _Media();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
      );
      addTearDown(controller.dispose);
      await controller.open(
        'https://example.test/a.mkv',
        awaitFirstFrame: false,
      );
      const aac = AudioTrack('1', null, null, codec: 'aac');
      const ac3 = AudioTrack('2', null, null, codec: 'ac3');
      media.state = media.state.copyWith(
        track: Track(video: VideoTrack.auto(), audio: AudioTrack.auto()),
        tracks: Tracks(audio: [AudioTrack.auto(), AudioTrack.no(), aac]),
        audioParams: const AudioParams(channels: 'stereo'),
      );
      expect(controller.currentMediaSpecs.map((b) => b.label), contains('AAC'));
      media.state = PlayerState().copyWith(
        tracks: Tracks(audio: [AudioTrack.auto(), AudioTrack.no(), aac]),
      );
      expect(controller.currentMediaSpecs, isEmpty);
      media.state = media.state.copyWith(
        audioParams: const AudioParams(channels: 'stereo'),
      );
      media.state = media.state.copyWith(
        tracks: Tracks(audio: [AudioTrack.auto(), AudioTrack.no(), aac, ac3]),
      );
      expect(
        controller.currentMediaSpecs.map((b) => b.label),
        isNot(contains('AAC')),
      );
      expect(controller.currentMediaSpecs.map((b) => b.label), contains('双声道'));
      media.state = media.state.copyWith(track: Track(audio: AudioTrack.no()));
      expect(controller.currentMediaSpecs, isEmpty);
      expect(
        controller.currentMediaSpecs.map((b) => b.label),
        isNot(contains('AAC')),
      );
      const h264 = VideoTrack('1', null, null, codec: 'h264');
      const hevc = VideoTrack('2', null, null, codec: 'hevc');
      media.state = PlayerState().copyWith(
        tracks: Tracks(video: [VideoTrack.auto(), VideoTrack.no(), h264]),
      );
      expect(controller.currentMediaSpecs, isEmpty);
      media.state = media.state.copyWith(
        videoParams: const VideoParams(w: 720, h: 576),
      );
      expect(
        controller.currentMediaSpecs.map((b) => b.label),
        contains('H.264'),
      );
      media.state = media.state.copyWith(
        tracks: Tracks(video: [VideoTrack.auto(), VideoTrack.no(), h264, hevc]),
      );
      expect(
        controller.currentMediaSpecs.map((b) => b.label),
        contains('720×576'),
      );
      expect(
        controller.currentMediaSpecs.map((b) => b.kind),
        isNot(contains(MediaSpecKind.videoCodec)),
      );
      media.state = media.state.copyWith(track: Track(video: VideoTrack.no()));
      expect(controller.currentMediaSpecs, isEmpty);
      media.state = media.state.copyWith(
        track: Track(video: VideoTrack('unknown', null, null)),
      );
      expect(controller.currentMediaSpecs, isEmpty);
    },
  );

  test('disabled or missing tracks hide specs; unambiguous active auto tracks remain visible', () async {
    final media = _Media();
    final controller = PlayerController(player: Player(platformPlayer: media));
    addTearDown(controller.dispose);
    await controller.open('https://example.test/a.mkv', awaitFirstFrame: false);
    media.metadata();
    await Future<void>.delayed(Duration.zero);
    media.state = media.state.copyWith(
      track: Track(video: VideoTrack.no(), audio: AudioTrack.no()),
    );
    media.trackController.add(media.state.track);
    await Future<void>.delayed(Duration.zero);
    expect(controller.currentMediaSpecs, isEmpty);
    media.state = media.state.copyWith(track: Track());
    media.trackController.add(media.state.track);
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.currentMediaSpecs.map((b) => b.kind),
      contains(MediaSpecKind.videoCodec),
    );
    expect(
      controller.currentMediaSpecs.map((b) => b.kind),
      contains(MediaSpecKind.audioCodec),
    );
    media.state = media.state.copyWith(tracks: const Tracks());
    media.tracksController.add(media.state.tracks);
    await Future<void>.delayed(Duration.zero);
    expect(controller.currentMediaSpecs, isEmpty);
  });
}
