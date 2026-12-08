// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/ui/player_controller.dart';

import 'support/player_navigation_fixture.dart';

class _ShaderIO extends NavigationNativeIO {
  final writes = <(String, String)>[];
  Completer<void>? clearGate;
  Completer<void>? applyGate;
  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    writes.add((property, value));
    if (property == 'glsl-shaders' && value.isEmpty) await clearGate?.future;
    if (property == 'glsl-shaders' && value.isNotEmpty) await applyGate?.future;
    properties[property] = value;
  }

  @override
  Future<void> observeProperty(
    String property,
    Future<void> Function(String) listener, {
    bool waitForInitialization = true,
  }) async {}
  @override
  Future<void> unobserveProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _ShaderIO io;
  late PlayerController controller;
  setUp(() {
    io = _ShaderIO();
    controller = PlayerController(player: Player(platformPlayer: io));
  });
  tearDown(() async {
    controller.dispose();
    await pumpEventQueue();
  });

  test('unsupported backend keeps Anime4K off without a false failure', () async {
    final media = NavigationMediaIO();
    final unsupported = PlayerController(player: Player(platformPlayer: media));
    try {
      expect(await unsupported.applyAnime4kShaderPaths([]), isTrue);
      expect(
        await unsupported.applyAnime4kShaderPaths([
          '/cache/Anime4K_Clamp_Highlights.glsl',
        ]),
        isFalse,
      );
      expect(unsupported.anime4kFailureRevision, 0);
      expect(unsupported.anime4kFailureMessage, isNull);
    } finally {
      unsupported.dispose();
      await pumpEventQueue();
    }
  });

  test(
    'dedicated shader writes never change LUT, volume, mute or af',
    () async {
      expect(
        await controller.applyAnime4kShaderPaths([
          '/cache/Anime4K_Clamp_Highlights.glsl',
        ]),
        isTrue,
      );
      expect(io.writes, [
        ('glsl-shaders', '/cache/Anime4K_Clamp_Highlights.glsl'),
      ]);
      expect(await controller.applyAnime4kShaderPaths([]), isTrue);
      expect(io.writes.last, ('glsl-shaders', ''));
      final count = io.writes.length;
      expect(
        await controller.applyAnime4kShaderPaths(['/tmp/untrusted.glsl']),
        isFalse,
      );
      expect(io.writes.length, count);
    },
  );

  test('runtime shader errors clear shaders once and do not become playback errors', () async {
    expect(
      await controller.applyAnime4kShaderPaths([
        '/cache/Anime4K_Clamp_Highlights.glsl',
      ]),
      isTrue,
    );
    io.media.logController.add(
      const PlayerLog(
        prefix: 'vo/libmpv',
        level: 'error',
        text: 'Error compiling user shader',
      ),
    );
    io.media.errorController.add('Error compiling user shader');
    await pumpEventQueue();
    expect(controller.anime4kFailureRevision, 1);
    expect(controller.anime4kFailureMessage, contains('恢复原画'));
    expect(controller.playbackErrorRevision, 0);
    expect(controller.playbackErrorMessage, isNull);
    expect(io.writes.last, ('glsl-shaders', ''));
    io.media.errorController.add('HTTP error 503');
    await pumpEventQueue();
    expect(controller.playbackErrorRevision, 1);
    expect(controller.playbackErrorMessage, 'HTTP error 503');
  });

  test('late shader failure clear cannot overwrite a newer preset', () async {
    await controller.applyAnime4kShaderPaths([
      '/cache/Anime4K_Clamp_Highlights.glsl',
    ]);
    io.clearGate = Completer<void>();
    io.media.errorController.add('user shader failed');
    await pumpEventQueue();
    final retry = controller.applyAnime4kShaderPaths([
      '/cache/Anime4K_Restore_CNN_M.glsl',
    ]);
    await pumpEventQueue();
    io.clearGate!.complete();
    expect(await retry, isTrue);
    await pumpEventQueue();
    expect(io.properties['glsl-shaders'], '/cache/Anime4K_Restore_CNN_M.glsl');
  });

  test(
    'late failure cannot clear a newer shader write already queued',
    () async {
      final gate = Completer<void>();
      io.applyGate = gate;
      final first = controller.applyAnime4kShaderPaths([
        '/cache/Anime4K_Restore_CNN_S.glsl',
      ]);
      await pumpEventQueue();
      final newer = controller.applyAnime4kShaderPaths([
        '/cache/Anime4K_Restore_CNN_M.glsl',
      ]);
      io.media.errorController.add('user shader failed');
      await pumpEventQueue();
      gate.complete();
      await first;
      expect(await newer, isTrue);
      await pumpEventQueue();
      expect(
        io.properties['glsl-shaders'],
        '/cache/Anime4K_Restore_CNN_M.glsl',
      );
      expect(controller.anime4kFailureRevision, 0);
    },
  );

  test(
    'native user hook and allocation failures clear only active enhancement',
    () async {
      var revision = 0;
      for (final message in [
        'Hook tried changing size of unscalable texture MAIN!',
        'Hook tried to align unresizable texture MAIN!',
        'Error: framebuffer completeness check failed (error=36054).',
        'Error: texture could not be created.',
        'Failed creating uniform buffer!',
      ]) {
        expect(
          await controller.applyAnime4kShaderPaths([
            '/cache/Anime4K_Restore_CNN_S.glsl',
          ]),
          isTrue,
        );
        io.media.logController.add(
          PlayerLog(prefix: 'libmpv_render', level: 'error', text: message),
        );
        io.media.errorController.add(message);
        await pumpEventQueue();
        expect(io.properties['glsl-shaders'], isEmpty);
        expect(controller.anime4kFailureRevision, ++revision);
        expect(controller.playbackErrorRevision, 0);
      }
    },
  );

  test(
    'inactive renderer errors retain ordinary playback error handling',
    () async {
      io.media.errorController.add('Error: texture could not be created.');
      await pumpEventQueue();
      expect(io.writes, isEmpty);
      expect(controller.anime4kFailureRevision, 0);
      expect(controller.playbackErrorRevision, 1);
    },
  );

  test(
    'new apply permits retry and unknown errors retain normal handling',
    () async {
      io.media.errorController.add('shader failed before Anime4K was used');
      await pumpEventQueue();
      expect(controller.playbackErrorRevision, 1);
      expect(
        await controller.applyAnime4kShaderPaths([
          '/cache/Anime4K_Clamp_Highlights.glsl',
        ]),
        isTrue,
      );
      io.media.errorController.add('failed compiling shader');
      await pumpEventQueue();
      expect(controller.anime4kFailureRevision, 1);
      expect(
        await controller.applyAnime4kShaderPaths([
          '/cache/Anime4K_Clamp_Highlights.glsl',
        ]),
        isTrue,
      );
      expect(controller.anime4kFailureMessage, isNull);
      io.media.errorController.add('user shader failed');
      await pumpEventQueue();
      expect(controller.anime4kFailureRevision, 2);
      expect(controller.playbackErrorRevision, 1);
    },
  );
}
