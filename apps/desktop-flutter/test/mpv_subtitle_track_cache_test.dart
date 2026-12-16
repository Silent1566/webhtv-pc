import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/mpv_subtitle_track_cache.dart';

void main() {
  test('remembers numeric MPV ids by source identity', () {
    final cache = MpvSubtitleTrackCache();
    cache.remember('https://subs.test/a.srt', '4');
    expect(cache.trackFor('https://subs.test/a.srt'), '4');
    expect(cache.trackFor('https://subs.test/b.srt'), isNull);
  });

  test('normalizes URL scheme, host case, and surrounding whitespace', () {
    final cache = MpvSubtitleTrackCache();
    cache.remember('  HTTPS://SUBS.TEST/a.srt?token=AbC  ', '7');
    expect(cache.trackFor('https://subs.test/a.srt?token=AbC'), '7');
    expect(cache.trackFor('https://subs.test/a.srt?token=abc'), isNull);
  });

  test('ignores nonnumeric, zero, and negative track ids', () {
    for (final id in ['', 'auto', 'no', '0', '-1', 'unknown']) {
      final cache = MpvSubtitleTrackCache();
      cache.remember('https://subs.test/a.srt', id);
      expect(cache.trackFor('https://subs.test/a.srt'), isNull, reason: id);
    }
  });

  test('clear drops all session entries', () {
    final cache = MpvSubtitleTrackCache();
    cache.remember('https://subs.test/a.srt', '2');
    cache.clear();
    expect(cache.trackFor('https://subs.test/a.srt'), isNull);
  });
}
