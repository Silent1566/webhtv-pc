import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/media_spec.dart';

List<String> labels(List<MediaSpecBadge> specs) =>
    specs.map((s) => s.label).toList();

void main() {
  test('extracts bounded source tokens with deterministic family priority', () {
    expect(
      labels(
        parseSourceMediaSpecs([
          '电影.2160p.HEVC.HDR10+.E-AC-3.5.1.Atmos',
          '4K HDR H.265',
        ]),
      ),
      ['4K', 'HEVC', 'HDR10+', 'E-AC-3', '5.1', 'Atmos'],
    );
  });

  test('specific source inputs take precedence over fallback remarks', () {
    expect(labels(parseSourceMediaSpecs(['1080p AVC', '4K HEVC HDR'])), [
      '1080p',
      'H.264',
      'HDR',
    ]);
  });

  test('malformed URL path escapes do not contribute claims', () {
    expect(mediaSpecFilename('https://example.test/%zz.4K.mkv'), '');
    expect(
      mediaSpecFilename('https://example.test/movie.1080p.mkv?auth=%zz'),
      'movie.1080p.mkv',
    );
  });

  test('recognizes common codec and dynamic-range aliases', () {
    expect(labels(parseSourceMediaSpecs(['1080p AVC Dolby Vision AAC 双声道'])), [
      '1080p',
      'H.264',
      'Dolby Vision',
      'AAC',
      '双声道',
    ]);
    expect(labels(parseSourceMediaSpecs(['720p AV1 HDR10 AC3 7.1'])), [
      '720p',
      'AV1',
      'HDR10',
      'AC-3',
      '7.1',
    ]);
  });

  test(
    'does not infer specifications from generic names, dates, or substrings',
    () {
      expect(
        parseSourceMediaSpecs([
          null,
          '',
          '高清 第1080集 2026-05-01',
          'x264token x265token somethinghdr10extra atmospheric h2640',
          'HEVC AAC',
        ]),
        hasLength(2),
      );
      expect(parseSourceMediaSpecs(['第1集', '蓝光专线', '1080', '265']), isEmpty);
    },
  );

  test('limits untrusted text and never decodes URLs as full descriptions', () {
    expect(parseSourceMediaSpecs(['x' * 1100 + '.4K']), isEmpty);
    expect(
      parseSourceMediaSpecs([for (var i = 0; i < 8; i++) '', '4K']),
      isEmpty,
    );
    expect(labels(parseSourceMediaSpecs(['h.264', 'H264', 'AVC'])), ['H.264']);
  });

  test('only the URL filename contributes hints, without making a request', () {
    expect(
      mediaSpecFilename(
        'https://4k.example/HDR/episode.m3u8?token=2160p&codec=HEVC#Atmos',
      ),
      'episode.m3u8',
    );
    expect(
      mediaSpecFilename('https://example.test/Movie%202160p.HEVC.mkv?auth=1'),
      'Movie 2160p.HEVC.mkv',
    );
    expect(mediaSpecFilename('https://example.test/'), '');
    expect(mediaSpecFilename('opaque-entry-id'), '');
    expect(mediaSpecFilename(null), '');
  });

  test('measured data uses exact dimensions and known actual codec fields', () {
    expect(
      labels(
        measuredMediaSpecs(
          width: 1920,
          height: 800,
          videoCodec: 'h264',
          audioCodec: 'eac3',
          channels: '5.1(side)',
        ),
      ),
      ['1920×800', 'H.264', 'E-AC-3', '5.1'],
    );
    expect(
      labels(
        measuredMediaSpecs(
          width: 3840,
          height: 2160,
          videoCodec: 'hev1',
          audioCodec: 'aac',
          channels: 'stereo',
        ),
      ),
      ['3840×2160', 'HEVC', 'AAC', '双声道'],
    );
  });

  test(
    'invalid or absent real values produce no badge and no HDR/Atmos claims',
    () {
      expect(
        measuredMediaSpecs(
          width: 0,
          height: -1,
          videoCodec: 'unknown',
          audioCodec: 'auto',
          channels: 'unknown',
        ),
        isEmpty,
      );
      expect(measuredMediaSpecs(width: 1920), isEmpty);
      final actual = measuredMediaSpecs(videoCodec: 'hevc', audioCodec: 'eac3');
      expect(actual.any((s) => s.kind == MediaSpecKind.dynamicRange), isFalse);
      expect(labels(actual), isNot(contains('Atmos')));
    },
  );
}
