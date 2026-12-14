import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';

void main() {
  test('header-credential sources require printable ASCII keys', () {
    final invalid = SubtitleSettings(
      openSubtitlesEnabled: true,
      openSubtitlesToken: '密钥',
      subSourceEnabled: true,
      subSourceToken: 'bad\nkey',
    );
    final valid = SubtitleSettings(
      openSubtitlesEnabled: true,
      openSubtitlesToken: 'open-key',
      subSourceEnabled: true,
      subSourceToken: 'source-key',
    );

    expect(invalid.hasOpenSubtitles, isFalse);
    expect(invalid.hasSubSource, isFalse);
    expect(valid.hasOpenSubtitles, isTrue);
    expect(valid.hasSubSource, isTrue);
  });
}
