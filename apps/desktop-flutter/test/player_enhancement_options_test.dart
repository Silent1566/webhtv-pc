import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/anime4k.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/voice_enhancement.dart';

void main() {
  test('legacy normalization survives with both new presets off', () {
    for (final enabled in [false, true]) {
      final options = PlayerOptions.fromJson({'audioNormalization': enabled});
      expect(options.voiceEnhancement, VoiceEnhancementPreset.off);
      expect(options.anime4k, Anime4kPreset.off);
      expect(options.audioNormalization, enabled);
      expect(options.mpvProperties['af'], enabled ? 'dynaudnorm' : '');
      expect(options.mpvProperties.containsKey('glsl-shaders'), isFalse);
    }
  });

  test(
    'all preset combinations copy normalize and persist without lost prefs',
    () {
      for (final voice in VoiceEnhancementPreset.values) {
        for (final anime in Anime4kPreset.values) {
          for (final normalize in [false, true]) {
            final options = const PlayerOptions.defaults()
                .copyWith(
                  voiceEnhancement: voice,
                  anime4k: anime,
                  audioNormalization: normalize,
                  cache: false,
                  audioPassthrough: true,
                )
                .normalized();
            final restored = PlayerOptions.fromJson(options.toJson());
            expect(restored, options);
            expect(restored.hashCode, options.hashCode);
            expect(restored.copyWith(autoNext: false).voiceEnhancement, voice);
            expect(restored.copyWith(autoNext: false).anime4k, anime);
            expect(
              restored.mpvProperties['af'],
              voice.audioFilter(normalize: normalize),
            );
            expect(restored.cache, isFalse);
            expect(restored.audioPassthrough, isTrue);
          }
        }
      }
    },
  );

  test(
    'invalid ids default off and preset changes participate in equality',
    () {
      const defaults = PlayerOptions.defaults();
      for (final bad in [
        null,
        true,
        7,
        'unknown',
        <Object>[],
        <String, Object>{},
      ]) {
        final parsed = PlayerOptions.fromJson({
          'voiceEnhancement': bad,
          'anime4k': bad,
        });
        expect(parsed.voiceEnhancement, VoiceEnhancementPreset.off);
        expect(parsed.anime4k, Anime4kPreset.off);
      }
      expect(
        defaults.copyWith(voiceEnhancement: VoiceEnhancementPreset.light),
        isNot(defaults),
      );
      expect(
        defaults.copyWith(anime4k: Anime4kPreset.balanced),
        isNot(defaults),
      );
    },
  );
}
