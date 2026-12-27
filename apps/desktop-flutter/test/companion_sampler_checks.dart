import 'dart:io';
import 'dart:typed_data';

import 'package:webhtv_pc/services/companion/subtitle_sampler.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Uint8List scene({int width = 320, int height = 64, int shift = 0, bool dark = true}) {
  final pixels = Uint8List(width * height);
  if (!dark) pixels.fillRange(0, pixels.length, 220);
  for (var glyph = 0; glyph < 3; glyph++) {
    final left = 36 + glyph * 18 + shift;
    for (var y = 20; y < 42; y++) {
      for (var x = left; x < left + 8; x++) {
        if (x >= 0 && x < width && ((x + y + glyph) % 4 != 0)) pixels[y * width + x] = 245;
      }
    }
  }
  return pixels;
}

void main() {
  final sampler = SubtitleSampler();
  check(sampler.accept(320, scene(), 1000), 'first subtitle glyph should be eligible');
  check(!sampler.accept(320, scene(), 2500), 'unchanged glyph should be suppressed');
  check(sampler.accept(320, scene(shift: 12), 2600), 'new glyph should be eligible after cadence');
  check(!sampler.accept(320, scene(shift: 24), 3700), 'closely spaced change must be throttled');
  check(sampler.accept(320, scene(shift: 24), 3900), 'throttled change should be delivered later');
  check(!sampler.accept(320, scene(shift: 24), 5400), 'delivered glyph should then be duplicate');
  sampler.reset();
  check(sampler.accept(320, scene(shift: 24), 100), 'reset should clear history and cadence');
  check(sampler.accept(320, scene(shift: 30), 50), 'playback rewind should clear history and cadence');
  check(!sampler.accept(320, Uint8List(320 * 64), 2000), 'dark plane should be ignored');
  final bright = Uint8List(320 * 64)..fillRange(0, 320 * 64, 255);
  check(!sampler.accept(320, bright, 4000), 'bright plane should be ignored');
  check(!sampler.accept(320, scene(dark: false), 6000), 'bright background plane must be ignored');
  check(!sampler.accept(319, scene(), 8000), 'too narrow strip should be ignored');
  check(!sampler.accept(320, Uint8List(320 * 23), 10000), 'too short strip should be ignored');
  check(!sampler.accept(320, Uint8List(320 * 289), 12000), 'oversized strip should be ignored');
  check(!sampler.accept(0, Uint8List(5), 14000), 'zero width should be ignored');
  check(!sampler.accept(320, Uint8List(320 * 64 + 1), 16000), 'partial row should be ignored');
  stdout.writeln('companion sampler checks passed');
}
