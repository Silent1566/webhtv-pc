/// MDK 适配器行为测试（真实适配器 + 窄引擎假件）。
///
/// 这里断言的是**适配器自己的契约**：header 每次重置、`Media.start` 走
/// prepare 而不是二次 seek、失败不伪装成功、过期 open 不污染新片、纹理与
/// 尺寸来自引擎、状态/轨道/控制量翻译。真实 libmdk 的验证在
/// `mdk_native_playback_test.dart`（opt-in）。
library;

import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/mdk/mdk_engine.dart';
import 'package:webhtv_pc/services/mdk_player.dart';

import 'support/mdk/fake_engine.dart';

void main() {
  late FakeMdkEngine engine;
  late MdkPlatformPlayer adapter;

  setUp(() {
    engine = FakeMdkEngine();
    MdkEngineProvider.factory = () => engine;
    adapter = MdkPlatformPlayer();
  });

  tearDown(() async {
    MdkEngineProvider.factory = FvpMdkEngine.create;
    await adapter.dispose();
  });

  /// 让引擎的 broadcast 事件走完一轮微任务。
  Future<void> pump() => Future<void>.delayed(Duration.zero);

  group('open', () {
    test('每次打开都重置 avio.headers，且媒体 header 先于 setMedia', () async {
      await adapter.open(
        Media(
          'https://example.invalid/a.m3u8',
          httpHeaders: const {
            'Referer': 'https://site.invalid/',
            'User-Agent': 'UA/1',
          },
        ),
      );
      expect(
        engine.properties['avio.headers'],
        'Referer: https://site.invalid/\r\nUser-Agent: UA/1\r\n',
      );

      await adapter.open(Media('https://example.invalid/b.mp4'));
      // 上一片的 Referer 绝不能漏到下一片。
      expect(engine.properties['avio.headers'], '');
      expect(engine.mediaUri, 'https://example.invalid/b.mp4');

      // 只看**这一次**打开的三个调用：第一次打开的同类调用还在流水里。
      final headerIndex = engine.calls.lastIndexWhere(
        (call) => call.startsWith('setProperty:avio.headers='),
      );
      final mediaIndex = engine.calls.lastIndexWhere(
        (call) => call == 'setMedia:https://example.invalid/b.mp4',
      );
      final prepareIndex = engine.calls.lastIndexWhere(
        (call) => call.startsWith('prepare:'),
      );
      expect(headerIndex, isNonNegative);
      expect(headerIndex, lessThan(mediaIndex));
      expect(mediaIndex, lessThan(prepareIndex));
    });

    test('Media.start 通过 MDK prepare 落点，不做打开后的第二次连接 seek', () async {
      engine.prepareResult = 90000;
      await adapter.open(
        Media(
          'https://example.invalid/c.mp4',
          start: const Duration(minutes: 1, seconds: 30),
        ),
      );

      expect(engine.preparePositions, [90000]);
      expect(engine.seekPositions, isEmpty);
      expect(adapter.state.position, const Duration(minutes: 1, seconds: 30));
    });

    test('prepare 失败时 open 被拒绝、错误进流、状态不伪装成功', () async {
      engine.prepareResult = -1;
      final errors = <String>[];
      final sub = adapter.stream.error.listen(errors.add);

      await expectLater(
        adapter.open(Media('https://example.invalid/bad.mp4')),
        throwsA(isA<StateError>()),
      );
      await pump();

      expect(errors, hasLength(1));
      expect(errors.single, contains('bad.mp4'));
      expect(adapter.state.playing, isFalse);
      expect(adapter.state.duration, Duration.zero);
      expect(adapter.state.position, Duration.zero);
      expect(engine.playbackState, MdkPlaybackState.stopped);
      await sub.cancel();
    });

    test('被替换的打开在迟到失败时不污染新媒体', () async {
      engine.holdPrepare = true;
      final errors = <String>[];
      final sub = adapter.stream.error.listen(errors.add);

      final stale = adapter.open(Media('https://example.invalid/old.mp4'));
      await pump();
      expect(engine.pendingPrepares, hasLength(1));

      engine.holdPrepare = false;
      await adapter.open(Media('https://example.invalid/new.mp4'));
      expect(adapter.state.playing, isTrue);

      engine.pendingPrepares.single.complete(-1);
      await stale;
      await pump();

      expect(errors, isEmpty);
      expect(engine.mediaUri, 'https://example.invalid/new.mp4');
      expect(adapter.state.playing, isTrue);
      await sub.cancel();
    });

    test('Playlist 打开当前索引并暴露队列，next 切到下一片', () async {
      await adapter.open(
        Playlist([
          Media('https://example.invalid/e1.mp4'),
          Media('https://example.invalid/e2.mp4'),
        ], index: 1),
      );
      expect(engine.mediaUri, 'https://example.invalid/e2.mp4');
      expect(adapter.state.playlist.index, 1);
      expect(adapter.state.playlist.medias, hasLength(2));

      await adapter.next();
      expect(adapter.state.playlist.index, 0);
      expect(engine.mediaUri, 'https://example.invalid/e1.mp4');
    });
  });

  group('媒体信息与轨道', () {
    setUp(() {
      engine.info = const MdkMediaInfo(
        durationMs: 65000,
        format: 'matroska',
        video: [
          MdkStreamInfo(index: 0, codec: 'h264', width: 1920, height: 1080),
          MdkStreamInfo(
            index: 1,
            codec: 'hevc',
            width: 1080,
            height: 1920,
            rotation: 90,
          ),
        ],
        audio: [
          MdkStreamInfo(
            index: 2,
            codec: 'aac',
            language: 'jpn',
            channels: 2,
            sampleRate: 48000,
          ),
          MdkStreamInfo(
            index: 3,
            codec: 'ac3',
            language: 'chi',
            channels: 6,
            sampleRate: 48000,
          ),
        ],
        subtitle: [MdkStreamInfo(index: 4, codec: 'ass', language: 'chi')],
      );
    });

    test('时长/分辨率/轨道条数与引擎一致', () async {
      await adapter.open(Media('https://example.invalid/d.mkv'));

      expect(adapter.state.duration, const Duration(seconds: 65));
      // 取最大视频流，rotation 90 交换宽高。
      expect(adapter.state.width, 1920);
      expect(adapter.state.height, 1080);
      expect(adapter.state.tracks.video, hasLength(4));
      expect(adapter.state.tracks.audio, hasLength(4));
      expect(adapter.state.tracks.subtitle, hasLength(3));
      expect(adapter.state.tracks.audio[2].language, 'jpn');
      expect(adapter.state.tracks.audio[3].codec, 'ac3');
    });

    test('选轨把引擎轨道号发下去，no 关闭该类型', () async {
      await adapter.open(Media('https://example.invalid/d.mkv'));

      await adapter.setAudioTrack(const AudioTrack('3', null, 'chi'));
      expect(engine.activeTracks[MdkMediaType.audio], [3]);
      expect(adapter.state.track.audio.id, '3');

      await adapter.setVideoTrack(VideoTrack.no());
      expect(engine.activeTracks[MdkMediaType.video], isEmpty);
      expect(adapter.state.track.video.id, 'no');
    });

    test('外挂字幕走引擎的 subtitle 媒体通道', () async {
      await adapter.open(Media('https://example.invalid/d.mkv'));
      await adapter.setSubtitleTrack(
        SubtitleTrack.uri('C:/tmp/sub.srt', title: '外挂'),
      );

      expect(engine.externalMedia, [
        (uri: 'C:/tmp/sub.srt', type: MdkMediaType.subtitle),
      ]);
      expect(adapter.state.track.subtitle.id, 'C:/tmp/sub.srt');
    });
  });

  group('状态翻译', () {
    test('playing/paused/end 驱动 playing 与 completed', () async {
      await adapter.open(Media('https://example.invalid/f.mp4'));
      expect(adapter.state.playing, isTrue);
      expect(engine.playbackState, MdkPlaybackState.playing);

      engine.emitState(MdkPlaybackState.paused);
      await pump();
      expect(adapter.state.playing, isFalse);

      engine.emitStatus(const MdkMediaStatus(end: true));
      await pump();
      expect(adapter.state.completed, isTrue);
      expect(adapter.state.playing, isFalse);
    });

    test('open reports the decoded landing without a second seek or invented target', () async {
      engine.prepareResult = 89520;
      engine.positionValue = 89520;
      await adapter.open(
        Media(
          'https://example.invalid/j.mp4',
          start: const Duration(milliseconds: 90000),
        ),
      );
      expect(engine.seekPositions, isEmpty);
      expect(adapter.state.position, const Duration(milliseconds: 89520));
    });

    test(
      'zero decoded landing is not replaced with the requested resume position',
      () async {
        engine.prepareResult = 0;
        await adapter.open(
          Media(
            'https://example.invalid/j.mp4',
            start: const Duration(milliseconds: 90000),
          ),
        );
        expect(adapter.state.position, Duration.zero);
      },
    );

    test('落点已经在请求位置上时不额外 seek', () async {
      engine.prepareResult = 90000;
      engine.positionValue = 90000;
      await adapter.open(
        Media(
          'https://example.invalid/k.mp4',
          start: const Duration(milliseconds: 90000),
        ),
      );
      expect(engine.seekPositions, isEmpty);
      expect(adapter.state.position, const Duration(milliseconds: 90000));
    });

    test('位置超过总长时钳在总长上，不让界面显示 47:42 / 47:32', () async {
      // duration 必须在 open 时就已知，钳位才有比较基准。
      engine.info = const MdkMediaInfo(durationMs: 2852040);
      await adapter.open(Media('https://example.invalid/l.mp4'));
      engine.positionValue = 2852074;
      engine.emitStatus(const MdkMediaStatus(loaded: true));
      await pump();
      expect(adapter.state.position, const Duration(milliseconds: 2852040));
    });

    test(
      'EOF keeps the final position without issuing a decoder-unload command',
      () async {
        await adapter.open(Media('https://example.invalid/h.mp4'));
        final before = engine.calls.length;
        engine.positionValue = 5981;
        engine.emitStatus(const MdkMediaStatus(end: true));
        await pump();
        expect(
          engine.calls.skip(before),
          isNot(contains('setPlaybackState:stopped')),
        );
        expect(adapter.state.position, const Duration(milliseconds: 5981));
        expect(adapter.state.completed, isTrue);
        engine.emitState(MdkPlaybackState.stopped);
        await pump();
        expect(adapter.state.playing, isFalse);
      },
    );

    test('播完后再次 play 视为重播本集：completed 复位且位置回零', () async {
      await adapter.open(Media('https://example.invalid/i.mp4'));
      engine.positionValue = 5981;
      engine.emitStatus(const MdkMediaStatus(end: true));
      await pump();
      expect(adapter.state.completed, isTrue);

      await adapter.play();
      await pump();

      expect(adapter.state.completed, isFalse, reason: '复用同一播放器时必须能再次触发连播');
      expect(adapter.state.position, Duration.zero);
      expect(adapter.state.playing, isTrue);
      expect(engine.playbackState, MdkPlaybackState.playing);
    });

    test('引擎事件刷新位置与缓冲，不为 0 就不上报假播放', () async {
      await adapter.open(Media('https://example.invalid/g.mp4'));
      engine.positionValue = 4200;
      engine.bufferedValue = 9000;

      engine.emitStatus(const MdkMediaStatus(loaded: true));
      await pump();

      expect(adapter.state.position, const Duration(milliseconds: 4200));
      expect(adapter.state.buffer, const Duration(milliseconds: 13200));
      expect(adapter.state.duration, Duration.zero);
    });

    test('缓冲状态翻译到 buffering 流', () async {
      await adapter.open(Media('https://example.invalid/h.mp4'));
      final buffering = <bool>[];
      final sub = adapter.stream.buffering.listen(buffering.add);

      engine.emitStatus(const MdkMediaStatus(buffering: true));
      await pump();
      engine.emitStatus(const MdkMediaStatus());
      await pump();

      expect(buffering, [true, false]);
      await sub.cancel();
    });

    test('引擎错误事件进 error 流', () async {
      final errors = <String>[];
      final sub = adapter.stream.error.listen(errors.add);
      await adapter.open(Media('https://example.invalid/i.mp4'));

      engine.emitEvent(1, 'avformat', 'connection reset');
      await pump();

      expect(errors, hasLength(1));
      expect(errors.single, contains('connection reset'));
      await sub.cancel();
    });
  });

  group('控制', () {
    test('volume 换算成 0..1 并同步 mute', () async {
      await adapter.open(Media('https://example.invalid/j.mp4'));

      await adapter.setVolume(50);
      expect(engine.volume, 0.5);
      expect(adapter.state.volume, 50);

      await adapter.setVolume(0);
      expect(engine.volume, 0);
      expect(engine.mute, isTrue);

      await adapter.setVolume(80);
      expect(engine.mute, isFalse);
    });

    test('rate 与 seek 转发到引擎', () async {
      await adapter.open(Media('https://example.invalid/k.mp4'));

      await adapter.setRate(1.5);
      expect(engine.rate, 1.5);
      expect(adapter.state.rate, 1.5);

      await adapter.seek(const Duration(seconds: 30));
      expect(engine.seekPositions, [30000]);
    });

    test('stop 清掉位置与播放态', () async {
      await adapter.open(Media('https://example.invalid/l.mp4'));
      engine.emitState(MdkPlaybackState.playing);

      await adapter.stop();
      expect(adapter.state.playing, isFalse);
      expect(adapter.state.position, Duration.zero);
      expect(adapter.state.completed, isFalse);
    });
  });

  group('设置与偏移', () {
    test('关硬解只给软件解码器，开硬解保留 FFmpeg 兜底', () async {
      await adapter.applyOptions(const PlayerOptions(hardwareDecoding: false));
      expect(engine.videoDecoders, isNotNull);
      expect(
        engine.videoDecoders!.any(
          (name) => name.startsWith('D3D11') || name.startsWith('MFT'),
        ),
        isFalse,
      );

      await adapter.applyOptions(const PlayerOptions(hardwareDecoding: true));
      expect(engine.videoDecoders, contains('FFmpeg'));
      expect(engine.videoDecoders!.first, isNot('FFmpeg'));
    });

    test('缓存开关注入 buffer 区间，不做 MiB 级假装', () async {
      await adapter.applyOptions(const PlayerOptions(cache: false));
      expect(engine.bufferRanges.last.min, 0);

      await adapter.applyOptions(const PlayerOptions(cache: true));
      expect(engine.bufferRanges.last.min, -1);
      expect(engine.bufferRanges.last.max, -1);
    });

    test('字幕/音轨偏移只记录，不往引擎塞 MPV 专有属性', () async {
      await adapter.applyOptions(
        const PlayerOptions(subtitleOffsetMs: 1500, audioOffsetMs: -250),
      );
      await adapter.setSubtitleOffset(1800);
      await adapter.setAudioOffset(300);

      expect(adapter.subtitleOffsetMs, 1800);
      expect(adapter.audioOffsetMs, 300);
      expect(
        engine.properties.keys.where(
          (key) => key.contains('delay') || key.contains('offset'),
        ),
        isEmpty,
      );
    });
  });

  group('纹理', () {
    test('有视频时发布尺寸与纹理 id', () async {
      engine.videoSize = const Size(1920, 1080);
      await adapter.open(Media('https://example.invalid/m.mp4'));
      await pump();
      await pump();

      expect(adapter.videoSize.value, const Size(1920, 1080));
      expect(adapter.textureId.value, 7);
      expect(engine.updateTextureCalls, 1);
    });

    test('纯音频不会等纹理，也不发布尺寸', () async {
      engine.hasVideo = false;
      engine.info = const MdkMediaInfo(
        durationMs: 3000,
        audio: [MdkStreamInfo(index: 0, codec: 'aac')],
      );
      engine.textureSizeHangs = true;

      await adapter
          .open(Media('https://example.invalid/audio.m4a'))
          .timeout(const Duration(seconds: 2));

      await pump();
      expect(adapter.textureId.value, isNull);
      expect(adapter.videoSize.value, isNull);
      expect(adapter.state.width, isNull);
      expect(engine.updateTextureCalls, 0);
    });

    test('换片释放旧纹理', () async {
      await adapter.open(Media('https://example.invalid/n1.mp4'));
      await pump();
      await pump();

      await adapter.open(Media('https://example.invalid/n2.mp4'));
      await pump();
      await pump();

      expect(engine.releaseTextureCalls, greaterThanOrEqualTo(1));
      expect(adapter.textureId.value, 7);
    });
  });

  group('生命周期', () {
    test('重复 dispose 安全，且关闭后不再向流里塞事件', () async {
      await adapter.open(Media('https://example.invalid/o.mp4'));
      engine.emitState(MdkPlaybackState.playing);

      await adapter.dispose();
      expect(engine.disposed, isTrue);

      // 关闭后引擎再报事件不能抛（向已关闭的 controller add 会 throw）。
      engine.emitState(MdkPlaybackState.stopped);
      engine.emitStatus(const MdkMediaStatus(end: true));
      engine.emitEvent(1, 'avformat', 'late');
      await pump();

      await adapter.dispose();
    });

    test('dispose 停掉位置采样定时器', () async {
      await adapter.open(Media('https://example.invalid/p.mp4'));
      await adapter.dispose();
      // 定时器若没取消，flutter_test 会在测试结束时报 pending timer。
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
  });
  test('play or seek after stop prepares the retained media again', () async {
    final media = Media(
      'https://example.invalid/retained.mp4',
      start: const Duration(seconds: 9),
    );
    await adapter.open(media);
    await adapter.stop();
    await adapter.play();
    expect(engine.preparePositions, [9000, 0]);
    expect(adapter.state.playing, isTrue);
    await adapter.stop();
    await adapter.seek(const Duration(seconds: 4));
    expect(engine.preparePositions, [9000, 0, 4000]);
    expect(adapter.state.playing, isFalse);
  });
}
