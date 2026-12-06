import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/mdk/mdk_engine.dart';
import 'package:webhtv_pc/services/mdk_player.dart';
import 'package:webhtv_pc/ui/player_controller.dart';

import 'support/mdk/fake_engine.dart';

class _UnavailableEngine extends FakeMdkEngine {
  bool unavailable = false;

  @override
  MdkMediaInfo get mediaInfo {
    if (unavailable) throw StateError('Native media info unavailable');
    return super.mediaInfo;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _UnavailableEngine engine;
  late MdkPlatformPlayer adapter;
  late PlayerController controller;

  setUp(() {
    engine = _UnavailableEngine();
    MdkEngineProvider.factory = () => engine;
    adapter = MdkPlatformPlayer();
    controller = PlayerController(
      core: PlayerCore.mdk,
      player: Player(platformPlayer: adapter),
    );
  });

  tearDown(() async {
    controller.dispose();
    await Future<void>.delayed(Duration.zero);
    MdkEngineProvider.factory = FvpMdkEngine.create;
  });

  test('samples fresh native bit rate in bytes per second', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    expect(await controller.sampleNetworkRate(), 1000);
    expect(controller.bytesPerSecond, 1000);
    engine.info = const MdkMediaInfo(bitRate: 16000);
    expect(await controller.sampleNetworkRate(), 2000);
    expect(controller.bytesPerSecond, 2000);
    expect(await controller.sampleNetworkRate(), 2000);
  });

  test(
    'unknown and negative rates are unavailable but true zero is valid',
    () async {
      await adapter.open(Media('https://example.invalid/video.mp4'));
      for (final (bits, expected) in <(int?, double?)>[
        (null, null),
        (-1, null),
        (0, 0),
        (8001, 1000.125),
      ]) {
        engine.info = MdkMediaInfo(bitRate: bits);
        expect(await controller.sampleNetworkRate(), expected);
        expect(controller.bytesPerSecond, expected);
      }
    },
  );

  test(
    'pause preserves native estimate instead of manufacturing zero',
    () async {
      engine.info = const MdkMediaInfo(bitRate: 8000);
      await adapter.open(Media('https://example.invalid/video.mp4'));
      await adapter.pause();
      expect(await controller.sampleNetworkRate(), 1000);
      engine.info = const MdkMediaInfo(bitRate: 0);
      expect(await controller.sampleNetworkRate(), 0);
    },
  );

  test('not opened, stopped and disposed players have no rate', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    expect(await controller.sampleNetworkRate(), isNull);
    expect(adapter.hasEngine, isFalse);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    expect(await controller.sampleNetworkRate(), 1000);
    await adapter.stop();
    expect(await controller.sampleNetworkRate(), isNull);
    await adapter.dispose();
    expect(await controller.sampleNetworkRate(), isNull);
  });

  test('native stop makes the rate unavailable', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    expect(await controller.sampleNetworkRate(), 1000);
    engine.emitState(MdkPlaybackState.stopped);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), isNull);
  });

  test('unavailable native media info is not a zero rate', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    engine.unavailable = true;
    expect(await controller.sampleNetworkRate(), isNull);
    engine.unavailable = false;
    expect(await controller.sampleNetworkRate(), 1000);
  });

  for (final uri in [
    'file:///var/tmp/video.mp4',
    '/var/tmp/video.mp4',
    r'C:\video.mp4',
    'C:/video.mp4',
    r'\\server\share\video.mp4',
    '//server/share/video.mp4',
  ]) {
    test('local media $uri never reports a network rate', () async {
      engine.info = const MdkMediaInfo(bitRate: 8000);
      await adapter.open(Media(uri));
      expect(await controller.sampleNetworkRate(), isNull);
    });
  }

  test('explicit stop then pause cannot revive the previous rate', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    await adapter.stop();
    await adapter.pause();
    engine.emitState(MdkPlaybackState.paused);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), isNull);
    await adapter.play();
    expect(await controller.sampleNetworkRate(), 1000);
    await adapter.pause();
    engine.emitState(MdkPlaybackState.paused);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), 1000);
  });

  test('native stop then pause cannot revive the previous rate', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    engine.emitState(MdkPlaybackState.stopped);
    await Future<void>.delayed(Duration.zero);
    await adapter.pause();
    engine.emitState(MdkPlaybackState.paused);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), isNull);
  });

  test('native stopped replay restores fresh download estimates', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    engine.emitStatus(const MdkMediaStatus(end: true));
    await Future<void>.delayed(Duration.zero);
    expect(adapter.state.completed, isTrue);
    engine.emitState(MdkPlaybackState.stopped);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), isNull);
    await adapter.play();
    engine.emitState(MdkPlaybackState.playing);
    await Future<void>.delayed(Duration.zero);
    engine.info = const MdkMediaInfo(bitRate: 16000);
    expect(await controller.sampleNetworkRate(), 2000);
    await adapter.pause();
    engine.emitState(MdkPlaybackState.paused);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), 2000);
  });

  test('opening paused still exposes the native download estimate', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'), play: false);
    expect(await controller.sampleNetworkRate(), 1000);
    await adapter.play();
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), 1000);
    await adapter.pause();
    engine.emitState(MdkPlaybackState.paused);
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sampleNetworkRate(), 1000);
  });

  test('failed replacement does not expose previous native rate', () async {
    engine.info = const MdkMediaInfo(bitRate: 8000);
    await adapter.open(Media('https://example.invalid/video.mp4'));
    engine.prepareResult = -1;
    await expectLater(
      adapter.open(Media('https://example.invalid/bad.mp4')),
      throwsStateError,
    );
    expect(await controller.sampleNetworkRate(), isNull);
  });
}
