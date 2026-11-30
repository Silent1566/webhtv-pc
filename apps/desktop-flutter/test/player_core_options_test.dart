import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/player_options.dart';

void main() {
  group('playback core preference', () {
    test('new preferences serialize the existing MPV default', () {
      expect(const PlayerOptions.defaults().toJson()['playbackCore'], 'mpv');
    });

    test('old preferences retain decoding values and default to MPV', () {
      final options = PlayerOptions.fromJson({'hardwareDecoding': false});
      expect(options.toJson()['playbackCore'], 'mpv');
      expect(options.hardwareDecoding, isFalse);
    });

    test('MDK survives serialization and reload', () {
      final options = PlayerOptions.fromJson({
        'playbackCore': 'mdk',
        'hardwareDecoding': false,
      });
      final restored = PlayerOptions.fromJson(options.toJson());
      expect(restored.toJson()['playbackCore'], 'mdk');
      expect(restored.hardwareDecoding, isFalse);
    });

    test('saved core IDs tolerate surrounding whitespace and case', () {
      final options = PlayerOptions.fromJson({'playbackCore': ' MDK '});
      expect(options.toJson()['playbackCore'], 'mdk');
    });

    test(
      'invalid saved core IDs fall back without dropping other settings',
      () {
        for (final id in <Object?>[null, '', 'other', 1, false, <String>[]]) {
          final options = PlayerOptions.fromJson({
            'playbackCore': id,
            'cache': false,
            'audioOffsetMs': 250,
          });
          expect(options.toJson()['playbackCore'], 'mpv', reason: '$id');
          expect(options.cache, isFalse);
          expect(options.audioOffsetMs, 250);
        }
      },
    );

    test('changing an unrelated option retains the selected MDK core', () {
      final options = PlayerOptions.fromJson({'playbackCore': 'mdk'});
      final changed = options.copyWith(cache: false);
      expect(changed.toJson()['playbackCore'], 'mdk');
      expect(changed.cache, isFalse);
    });

    test('normalization retains the selected core while clamping settings', () {
      final options = PlayerOptions.fromJson({
        'playbackCore': 'mdk',
        'audioOffsetMs': 90000,
      }).normalized();
      expect(options.toJson()['playbackCore'], 'mdk');
      expect(options.audioOffsetMs, 60000);
    });

    test('core changes are observable to preference change detection', () {
      final mpv = PlayerOptions.fromJson({'playbackCore': 'mpv'});
      final mdk = PlayerOptions.fromJson({'playbackCore': 'mdk'});
      expect(mdk, isNot(mpv));
      expect({mpv, mdk}, hasLength(2));
    });
  });
}
