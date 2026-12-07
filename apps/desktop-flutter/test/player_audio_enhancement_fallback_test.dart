// ignore_for_file: invalid_use_of_protected_member
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/voice_enhancement.dart';
import 'package:webhtv_pc/ui/player_controller.dart';

import 'support/player_navigation_fixture.dart';

class _FilterIO extends NavigationNativeIO {
  final writes = <(String, String)>[];
  bool reject = false;
  bool throwOnWrite = false;
  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    writes.add((property, value));
    if (property == 'af' && value.isNotEmpty) {
      if (throwOnWrite) throw StateError('filter unsupported');
      if (reject) {
        properties[property] = 'unavailable';
        return;
      }
    }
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
  late _FilterIO io;
  late PlayerController controller;
  final af = VoiceEnhancementPreset.standard.audioFilter(normalize: false);
  setUp(() {
    io = _FilterIO();
    controller = PlayerController(player: Player(platformPlayer: io));
  });
  tearDown(() async {
    controller.dispose();
    await pumpEventQueue();
  });

  test(
    'native rejection and throw restore the unfiltered audio path',
    () async {
      for (final throwing in [false, true]) {
        io.reject = !throwing;
        io.throwOnWrite = throwing;
        expect(await controller.applyMpvProperties({'af': af}), isFalse);
        expect(io.writes.last, ('af', ''));
        expect(io.properties['af'], '');
      }
    },
  );

  test(
    'passthrough skips PCM filter recovery but decoded errors still clear',
    () async {
      await controller.applyMpvProperties({'af': audioNormalizationAf});
      io.properties['audio-out-params/format'] = 'spdif-ac3';
      io.media.logController.add(
        PlayerLog(
          prefix: 'af',
          level: 'error',
          text: 'Disabling filter dynaudnorm.00 because it has failed.',
        ),
      );
      await pumpEventQueue();
      expect(io.properties['af'], audioNormalizationAf);
      expect(controller.audioEnhancementFailureRevision, 0);
      expect(controller.playbackErrorRevision, 0);
      io.properties['audio-out-params/format'] = 's16';
      io.media.errorController.add('Audio filter initialized failed');
      await pumpEventQueue();
      expect(io.properties['af'], isEmpty);
      expect(controller.audioEnhancementFailureRevision, 1);
      expect(controller.playbackErrorRevision, 0);
    },
  );

  test('arbitrary graph rejection never writes or clears af', () async {
    expect(
      await controller.applyMpvProperties({'af': 'lavfi=[volume=0]'}),
      isFalse,
    );
    expect(io.writes, isEmpty);
  });

  test('delayed audio filter failure clears filters without triggering episode fallback', () async {
    expect(await controller.applyMpvProperties({'af': af}), isTrue);
    io.media.logController.add(
      const PlayerLog(
        prefix: 'af',
        level: 'error',
        text: 'Audio filter initialized failed',
      ),
    );
    io.media.errorController.add('Audio filter initialized failed');
    await pumpEventQueue();
    expect(io.properties['af'], '');
    expect(controller.playbackErrorRevision, 0);
    expect(controller.audioEnhancementFailureRevision, 1);
    expect(controller.audioEnhancementFailureMessage, contains('原声'));
    io.media.errorController.add('Connection reset');
    await pumpEventQueue();
    expect(controller.playbackErrorRevision, 1);
  });
}
