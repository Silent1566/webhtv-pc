// ignore_for_file: invalid_use_of_protected_member

import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/player_tracks.dart';
import 'package:webhtv_pc/services/mdk/mdk_engine.dart';
import 'package:webhtv_pc/services/mdk_player.dart';
import 'package:webhtv_pc/services/texture_playback_backend.dart';
import 'package:webhtv_pc/ui/player_controller.dart';

import 'support/mdk/fake_engine.dart';

class _TextureMedia extends PlatformPlayer implements TexturePlaybackBackend {
  _TextureMedia() : super(configuration: const PlayerConfiguration());

  @override
  final ValueNotifier<int?> textureId = ValueNotifier<int?>(null);
  @override
  final ValueNotifier<Size?> videoSize = ValueNotifier<Size?>(null);
  int? subtitleOffset;
  int? audioOffset;
  bool rejectOffsets = false;
  PlayerOptions? options;
  Future<void>? disposal;

  @override
  Future<void> applyOptions(PlayerOptions options) async {
    this.options = options;
  }

  @override
  Future<void> setSubtitleOffset(int milliseconds) async {
    if (rejectOffsets) throw StateError('offset rejected');
    subtitleOffset = milliseconds;
  }

  @override
  Future<void> setAudioOffset(int milliseconds) async {
    if (rejectOffsets) throw StateError('offset rejected');
    audioOffset = milliseconds;
  }

  // super.dispose() 在 [_dispose] 里执行（第一次 dispose 才真正关闭流），
  // 所以覆盖方法自身不直接调用它。
  @override
  // ignore: must_call_super
  Future<void> dispose() => disposal ??= _dispose();

  Future<void> _dispose() async {
    await super.dispose();
    textureId.dispose();
    videoSize.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  (_TextureMedia, PlayerController) fixture() {
    final backend = _TextureMedia();
    final controller = PlayerController(
      player: Player(platformPlayer: backend),
    );
    addTearDown(() async {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      await backend.dispose();
    });
    return (backend, controller);
  }

  test(
    'subtitle offset reaches the selected texture backend in milliseconds',
    () async {
      final (backend, controller) = fixture();
      final applied = await controller.setTrackOffset(
        TrackOffset(kind: TrackOffsetKind.subtitle, milliseconds: 250),
      );
      expect(applied, isTrue);
      expect(backend.subtitleOffset, 250);
      expect(backend.audioOffset, isNull);
    },
  );

  test(
    'audio offset reaches the selected texture backend without MPV properties',
    () async {
      final (backend, controller) = fixture();
      final applied = await controller.setTrackOffset(
        TrackOffset(kind: TrackOffsetKind.audio, milliseconds: -500),
      );
      expect(applied, isTrue);
      expect(backend.audioOffset, -500);
      expect(backend.subtitleOffset, isNull);
    },
  );

  test(
    'playback options reach a texture backend without MPV property injection',
    () async {
      final (backend, controller) = fixture();
      final options = const PlayerOptions(
        playbackCore: PlayerCore.mdk,
        hardwareDecoding: false,
        subtitleOffsetMs: 250,
      );
      expect(await controller.applyPlayerOptions(options), isTrue);
      expect(backend.options, options);
    },
  );

  test('texture playback does not expose an unusable MPV video controller', () {
    final (_, controller) = fixture();
    expect(() => controller.videoController, throwsStateError);
  });

  test(
    'a rejected texture-backend offset is not reported as applied',
    () async {
      final (backend, controller) = fixture();
      backend.rejectOffsets = true;
      expect(
        await controller.setTrackOffset(
          TrackOffset(kind: TrackOffsetKind.subtitle, milliseconds: 250),
        ),
        isFalse,
      );
      expect(backend.subtitleOffset, isNull);
    },
  );
  test(
    'MDK diagnostic does not mistake clock progress for a rendered frame',
    () async {
      final engine = FakeMdkEngine()
        ..info = const MdkMediaInfo(durationMs: 10000)
        ..positionValue = 600
        ..prepareResult = 600;
      MdkEngineProvider.factory = () => engine;
      final backend = MdkPlatformPlayer();
      final controller = PlayerController(
        player: Player(platformPlayer: backend),
      );
      addTearDown(() async {
        controller.dispose();
        await backend.dispose();
        MdkEngineProvider.factory = FvpMdkEngine.create;
      });
      final opened = await controller.open(
        'https://example.invalid/frame.mp4',
        firstFrameTimeout: const Duration(milliseconds: 30),
      );
      expect(opened.succeeded, isTrue);
      expect(opened.firstFrame, isNull);
    },
  );
}
