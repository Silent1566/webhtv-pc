import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/mpv_properties.dart';
import 'package:webhtv_pc/core/voice_enhancement.dart' show VoiceEnhancementPreset;

void main() {
  test('preset IDs round-trip and malformed stored values stay off', () {
    const ids = {
      'off': VoiceEnhancementPreset.off,
      'light': VoiceEnhancementPreset.light,
      'standard': VoiceEnhancementPreset.standard,
      'cinemaDialogue': VoiceEnhancementPreset.cinemaDialogue,
    };
    for (final entry in ids.entries) {
      expect(VoiceEnhancementPreset.fromId(entry.key), entry.value);
      expect(VoiceEnhancementPreset.fromId(entry.value.id), entry.value);
      expect(
        VoiceEnhancementPreset.fromId(' ${entry.key.toUpperCase()} '),
        entry.value,
      );
    }
    for (final invalid in [
      null,
      '',
      'unknown',
      'cinema',
      1,
      true,
      {},
      [],
      VoiceEnhancementPreset.light,
    ]) {
      expect(
        VoiceEnhancementPreset.fromId(invalid),
        VoiceEnhancementPreset.off,
      );
    }
    expect(VoiceEnhancementPreset.off.label, '关闭');
    for (final preset in VoiceEnhancementPreset.values) {
      expect(preset.label, matches(RegExp(r'[一-鿿]')));
    }
  });

  test('voice off retains exact legacy normalization behavior', () {
    expect(VoiceEnhancementPreset.off.audioFilter(normalize: false), '');
    expect(
      VoiceEnhancementPreset.off.audioFilter(normalize: true),
      'dynaudnorm',
    );
    expect(audioNormalizationAf, 'dynaudnorm');
  });

  test(
    'all eight generated af chains are distinct and exactly allowlisted',
    () {
      final chains = <String>{};
      for (final preset in VoiceEnhancementPreset.values) {
        final unnormalized = preset.audioFilter(normalize: false);
        for (final normalize in [false, true]) {
          final af = preset.audioFilter(normalize: normalize);
          expect(
            chains.add(af),
            isTrue,
            reason: 'duplicate ${preset.id}/$normalize',
          );
          final result = filterMpvProperties({'af': af});
          expect(result.accepted, {'af': af});
          expect(result.rejected, isEmpty);
          if (preset != VoiceEnhancementPreset.off) {
            expect(
              af.split(',').where((f) => f == 'dynaudnorm'),
              hasLength(normalize ? 1 : 0),
            );
            expect(af, normalize ? '$unnormalized,dynaudnorm' : unnormalized);
            expect(af, contains('equalizer='));
            expect(af, isNot(contains('lavfi')));
            for (final altered in [
              '$af,anull',
              'lavfi=[$af]',
              '@user:$af',
              af.toUpperCase(),
              af.replaceFirst('equalizer=f=', 'equalizer=f=1'),
              af.replaceFirst('t=q', 't=o'),
              af.split(',').reversed.join(','),
              af.replaceFirst(',', ',movie=/tmp/audio.wav,'),
            ]) {
              expect(
                filterMpvProperties({'af': altered}).accepted,
                isEmpty,
                reason: altered,
              );
            }
          }
        }
      }
      expect(chains, hasLength(8));
      expect(mpvPropertyRule('af')!.verifiable, isTrue);
      expect(mpvPropertyRule('vf')!.verifiable, isFalse);
    },
  );

  test('af allows exact app-owned strings, not similar filter chains', () {
    const light =
        'highpass=f=76:p=2:r=f64,'
        'equalizer=f=180:t=q:w=%3%0.8:g=%4%-0.8,'
        'equalizer=f=360:t=q:w=%3%1.0:g=%4%-0.9,'
        'equalizer=f=1300:t=q:w=%3%1.1:g=%3%1.2,'
        'equalizer=f=2400:t=q:w=%3%0.9:g=%3%1.8,'
        'equalizer=f=3500:t=q:w=%3%0.9:g=%3%1.4,'
        'equalizer=f=6600:t=q:w=%3%1.0:g=%4%-0.3';
    for (final chain in ['', 'dynaudnorm', light, '$light,dynaudnorm']) {
      expect(filterMpvProperties({'af': chain}).accepted, {'af': chain});
    }
    for (final chain in [
      ' $light',
      '$light ',
      'lavfi=[$light]',
      '$light,anull',
      'dynaudnorm,$light',
      light.replaceFirst('g=%3%1.8', 'g=%3%1.9'),
      'dynaudnorm=g=3',
      'equalizer=f=2400:t=q:w=%3%0.9:g=%3%1.8',
    ]) {
      final result = filterMpvProperties({'af': chain});
      expect(result.accepted, isEmpty, reason: chain);
      expect(result.rejected.single.key, 'af');
    }
  });
}
