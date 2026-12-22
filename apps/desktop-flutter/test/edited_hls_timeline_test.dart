import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/edited_hls_timeline.dart';

final _a = Uri.parse('https://fixture.invalid/first.ts');
final _b = Uri.parse('https://fixture.invalid/after-cut.ts');

EditedHlsTimeline _clock() => EditedHlsTimeline([
  (uri: _a, startMs: 0, durationMs: 2000),
  (uri: _b, startMs: 2000, durationMs: 2000),
]);

// Three aligned packets, with a PES video PTS in the second packet.
Uint8List _transport(int pts) {
  final data = Uint8List(188 * 3);
  for (var i = 0; i < 3; i++) {
    data[i * 188] = 0x47;
  }
  data[189] = 0x41;
  data[191] = 0x10;
  data.setRange(192, 201, [0, 0, 1, 0xe0, 0, 0, 0x80, 0x80, 5]);
  data.setRange(201, 206, [
    0x21 | ((pts >> 29) & 0x0e),
    (pts >> 22) & 0xff,
    1 | ((pts >> 14) & 0xfe),
    (pts >> 7) & 0xff,
    1 | ((pts << 1) & 0xfe),
  ]);
  return data;
}

void main() {
  test('exposes only explicitly edited interior cut boundaries', () {
    final edited = EditedHlsTimeline(
      [
        (uri: _a, startMs: 0, durationMs: 2000),
        (uri: _b, startMs: 2000, durationMs: 2000),
      ],
      editCutBoundariesMs: [0, 2000, 4000, 2000],
    );
    expect(edited.editCutBoundariesMs, [2000]);
    expect(_clock().editCutBoundariesMs, isEmpty);
  });
  test(
    'uses segment timestamps, not requested positions or removed duration',
    () {
      final clock = _clock();
      final first = _transport(1400 * 90);
      final witness = clock.capture(_a)!;
      witness(first.sublist(0, 201));
      expect(clock.positionForTimestamp(1400), isNull);
      witness(first.sublist(201));
      clock.capture(_b)!(_transport(17000 * 90));
      expect(clock.durationMs, 4000);
      expect(clock.positionForTimestamp(18500), 3500);
      expect(clock.timestampForPosition(3500), 18500);
      expect(clock.timestampForPosition(4000), isNull);
      expect(clock.positionForTimestamp(16995), 2000);
      expect(clock.positionForTimestamp(19010), 4000);
      expect(clock.positionForTimestamp(10000), isNull);
      expect(clock.capture(_b), isNull);
      expect(
        clock.capture(Uri.parse('https://fixture.invalid/removed.ts')),
        isNull,
      );
    },
  );

  test('does not choose between overlapping timestamp ranges', () {
    final clock = _clock();
    clock.capture(_a)!(_transport(2000 * 90));
    clock.capture(_b)!(_transport(2600 * 90));
    expect(clock.positionForTimestamp(3000), isNull);
  });

  test('matches the same MPEG-TS wrap epoch', () {
    final clock = _clock();
    const wrappedPts = (1 << 33) - 90000;
    clock.capture(_b)!(_transport(wrappedPts));
    expect(clock.positionForTimestamp(-500), 2500);
  });

  test('ignores non-TS and only scans a bounded segment prefix', () {
    final clock = _clock();
    final probe = clock.capture(_b)!;
    probe(Uint8List(48 * 1024));
    probe(_transport(1400 * 90));
    expect(clock.positionForTimestamp(1400), isNull);
  });
  test(
    'repeated segments are excluded without hiding unique timing evidence',
    () {
      final clock = EditedHlsTimeline([
        (uri: _a, startMs: 0, durationMs: 2000),
        (uri: _b, startMs: 2000, durationMs: 2000),
        (uri: _a, startMs: 4000, durationMs: 2000),
      ], wasEdited: false);
      expect(clock.capture(_a), isNull);
      clock.capture(_b)!(_transport(17000 * 90));
      expect(clock.durationMs, 6000);
      expect(clock.timestampForPosition(4500), isNull);
      expect(clock.timestampForPosition(2500), 17500);
      expect(clock.positionForTimestamp(17500), 2500);
    },
  );
}
