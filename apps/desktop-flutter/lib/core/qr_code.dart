import 'dart:convert';

/// Byte-mode ISO-18004 QR with M error correction, versions 1 through 12.
/// Zero dependencies; useful for offline LAN Mesh invites and browser QR links.
final class QrCode {
  QrCode._(this.version, this.bits);
  final int version;
  final List<List<bool>> bits;
  int get size => bits.length;

  static QrCode encode(String text, {int? mask}) {
    if (text.isEmpty) {
      throw ArgumentError.value(text, 'text', 'QR content must not be empty');
    }
    if (mask != null && (mask < 0 || mask > 7)) {
      throw ArgumentError.value(mask, 'mask', 'Mask must be from 0 through 7');
    }
    final source = utf8.encode(text);
    var version = 1;
    while (version <= 12 && source.length > _capacityM(version)) {
      version++;
    }
    if (version > 12) {
      throw ArgumentError.value(
        source.length,
        'text',
        'Payload exceeds QR version 12-M capacity',
      );
    }
    final countBits = version < 10 ? 8 : 16;
    final capacity = _dataCodewords[version]! * 8;
    final buffer = _BitBuffer();
    buffer.append(4, 4);
    buffer.append(source.length, countBits);
    for (final byte in source) {
      buffer.append(byte, 8);
    }
    final remaining = capacity - buffer.length;
    buffer.append(0, remaining < 4 ? remaining : 4);
    buffer.append(0, (8 - buffer.length % 8) % 8);
    var pad = 0xec;
    while (buffer.length < capacity) {
      buffer.append(pad, 8);
      pad = pad == 0xec ? 0x11 : 0xec;
    }
    final rawBlocks = _dataBlocks(buffer.toBytes(), version);
    final eccCount = _eccCodewords[version]!;
    final parity = [
      for (final block in rawBlocks) _reedSolomon(block, eccCount),
    ];
    final codewords = <int>[];
    final maxData = _maxDataCodewords[version]!;
    for (var col = 0; col < maxData; col++) {
      for (final block in rawBlocks) {
        if (col < block.length) codewords.add(block[col]);
      }
    }
    for (var col = 0; col < eccCount; col++) {
      for (final block in parity) {
        codewords.add(block[col]);
      }
    }
    if (mask != null) {
      return QrCode._(version, _buildMatrix(version, codewords, mask));
    }
    List<List<bool>>? best;
    var bestPenalty = 1 << 30;
    for (var mask = 0; mask < 8; mask++) {
      final candidate = _buildMatrix(version, codewords, mask);
      final score = _penalty(candidate);
      if (score < bestPenalty) {
        bestPenalty = score;
        best = candidate;
      }
    }
    return QrCode._(version, best!);
  }

  static List<List<int>> _dataBlocks(List<int> data, int version) {
    final spec = _blockSpecs[version]!;
    final blocks = <List<int>>[];
    var offset = 0;
    for (final (count, dataCount) in spec) {
      for (var i = 0; i < count; i++) {
        blocks.add(data.sublist(offset, offset + dataCount));
        offset += dataCount;
      }
    }
    return blocks;
  }

  static List<int> _reedSolomon(List<int> data, int eccCount) {
    final divisor = List<int>.filled(eccCount, 0);
    divisor[eccCount - 1] = 1;
    var root = 1;
    for (var i = 0; i < eccCount; i++) {
      for (var j = 0; j < eccCount; j++) {
        divisor[j] = _gfMul(divisor[j], root);
        if (j + 1 < eccCount) divisor[j] ^= divisor[j + 1];
      }
      root = _gfMul(root, 2);
    }
    final result = List<int>.filled(eccCount, 0);
    for (final byte in data) {
      final factor = byte ^ result[0];
      for (var i = 0; i < eccCount - 1; i++) {
        result[i] = result[i + 1] ^ _gfMul(divisor[i], factor);
      }
      result[eccCount - 1] = _gfMul(divisor[eccCount - 1], factor);
    }
    return result;
  }

  static int _gfMul(int a, int b) {
    var p = 0;
    for (var i = 7; i >= 0; i--) {
      p = (p << 1) ^ ((p >> 7) * 0x11d);
      if (((b >> i) & 1) != 0) p ^= a;
    }
    return p & 255;
  }

  static List<List<bool>> _buildMatrix(
    int version,
    List<int> codewords,
    int mask,
  ) {
    final size = version * 4 + 17;
    final modules = List.generate(size, (_) => List<bool>.filled(size, false));
    final fixed = List.generate(size, (_) => List<bool>.filled(size, false));
    void set(int x, int y, bool value) {
      if (x < 0 || y < 0 || x >= size || y >= size) return;
      modules[y][x] = value;
      fixed[y][x] = true;
    }

    void finder(int cx, int cy) {
      for (var dy = -4; dy <= 4; dy++) {
        for (var dx = -4; dx <= 4; dx++) {
          final dist = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          set(cx + dx, cy + dy, dist != 2 && dist != 4);
        }
      }
    }

    finder(3, 3);
    finder(size - 4, 3);
    finder(3, size - 4);
    for (var i = 8; i < size - 8; i++) {
      set(6, i, i.isEven);
      set(i, 6, i.isEven);
    }
    for (final cy in _alignments[version]!) {
      for (final cx in _alignments[version]!) {
        if (fixed[cy][cx]) continue;
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            set(
              cx + dx,
              cy + dy,
              (dx.abs() > dy.abs() ? dx.abs() : dy.abs()) != 1,
            );
          }
        }
      }
    }
    for (var i = 0; i < 9; i++) {
      if (i != 6) {
        set(8, i, false);
        set(i, 8, false);
      }
    }
    for (var i = 0; i < 8; i++) {
      set(8, size - 1 - i, false);
      set(size - 1 - i, 8, false);
    }
    set(8, size - 8, true);
    if (version >= 7) {
      for (var i = 0; i < 18; i++) {
        final a = size - 11 + i % 3, b = i ~/ 3;
        set(a, b, false);
        set(b, a, false);
      }
    }
    var bitIndex = 0;
    var upwards = true;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var step = 0; step < size; step++) {
        final y = upwards ? size - 1 - step : step;
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          if (fixed[y][x]) continue;
          final bit =
              bitIndex < codewords.length * 8 &&
              ((codewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1) != 0;
          bitIndex++;
          modules[y][x] = _mask(mask, x, y) ? !bit : bit;
        }
      }
      upwards = !upwards;
    }
    _drawFormat(modules, version, mask);
    return modules;
  }

  static void _drawFormat(List<List<bool>> modules, int version, int mask) {
    final size = modules.length;
    final format = _formatBits(mask);
    bool bit(int i) => ((format >> i) & 1) != 0;
    for (var i = 0; i <= 5; i++) {
      modules[i][8] = bit(i);
    }
    modules[7][8] = bit(6);
    modules[8][8] = bit(7);
    modules[8][7] = bit(8);
    for (var i = 9; i < 15; i++) {
      modules[8][14 - i] = bit(i);
    }
    for (var i = 0; i < 8; i++) {
      modules[8][size - 1 - i] = bit(i);
    }
    for (var i = 8; i < 15; i++) {
      modules[size - 15 + i][8] = bit(i);
    }
    modules[size - 8][8] = true;
    if (version >= 7) {
      final v = _versionBits(version);
      for (var i = 0; i < 18; i++) {
        final bit = ((v >> i) & 1) != 0;
        final a = size - 11 + i % 3;
        final b = i ~/ 3;
        modules[b][a] = bit;
        modules[a][b] = bit;
      }
    }
  }

  static int _formatBits(int mask) {
    // 00 is the M error-correction indicator; 5 data bits are mask==mask.
    final data = mask;
    var rem = data << 10;
    for (var i = 14; i >= 10; i--) {
      if (((rem >> i) & 1) != 0) rem ^= 0x537 << (i - 10);
    }
    return ((data << 10) | rem) ^ 0x5412;
  }

  static int _versionBits(int version) {
    var rem = version << 12;
    for (var i = 17; i >= 12; i--) {
      if (((rem >> i) & 1) != 0) rem ^= 0x1f25 << (i - 12);
    }
    return (version << 12) | rem;
  }

  static bool _mask(int mask, int x, int y) => switch (mask) {
    0 => (x + y) % 2 == 0,
    1 => y % 2 == 0,
    2 => x % 3 == 0,
    3 => (x + y) % 3 == 0,
    4 => (x ~/ 3 + y ~/ 2) % 2 == 0,
    5 => (x * y) % 2 + (x * y) % 3 == 0,
    6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
    _ => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
  };

  static int _penalty(List<List<bool>> m) {
    final n = m.length;
    var score = 0;
    for (var y = 0; y < n; y++) {
      var run = 1;
      for (var x = 1; x < n; x++) {
        if (m[y][x] == m[y][x - 1]) {
          run++;
          if (run == 5) {
            score += 3;
          } else if (run > 5) {
            score++;
          }
        } else {
          run = 1;
        }
      }
    }
    for (var x = 0; x < n; x++) {
      var run = 1;
      for (var y = 1; y < n; y++) {
        if (m[y][x] == m[y - 1][x]) {
          run++;
          if (run == 5) {
            score += 3;
          } else if (run > 5) {
            score++;
          }
        } else {
          run = 1;
        }
      }
    }
    for (var y = 0; y < n - 1; y++) {
      for (var x = 0; x < n - 1; x++) {
        final c = m[y][x];
        if (c == m[y][x + 1] && c == m[y + 1][x] && c == m[y + 1][x + 1]) {
          score += 3;
        }
      }
    }
    return score;
  }

  static const _dataCodewords = <int, int>{
    1: 16,
    2: 28,
    3: 44,
    4: 64,
    5: 86,
    6: 108,
    7: 124,
    8: 154,
    9: 182,
    10: 216,
    11: 254,
    12: 290,
  };
  static const _eccCodewords = <int, int>{
    1: 10,
    2: 16,
    3: 26,
    4: 18,
    5: 24,
    6: 16,
    7: 18,
    8: 22,
    9: 22,
    10: 26,
    11: 30,
    12: 22,
  };
  static const _maxDataCodewords = <int, int>{
    1: 16,
    2: 28,
    3: 44,
    4: 32,
    5: 43,
    6: 27,
    7: 31,
    8: 39,
    9: 37,
    10: 44,
    11: 51,
    12: 37,
  };
  static int _capacityM(int v) =>
      [0, 14, 26, 42, 62, 84, 106, 122, 152, 180, 213, 251, 287][v];
  static const _alignments = <int, List<int>>{
    1: [],
    2: [6, 18],
    3: [6, 22],
    4: [6, 26],
    5: [6, 30],
    6: [6, 34],
    7: [6, 22, 38],
    8: [6, 24, 42],
    9: [6, 26, 46],
    10: [6, 28, 50],
    11: [6, 30, 54],
    12: [6, 32, 58],
  };
  static const _blockSpecs = <int, List<(int, int)>>{
    1: [(1, 16)],
    2: [(1, 28)],
    3: [(1, 44)],
    4: [(2, 32)],
    5: [(2, 43)],
    6: [(4, 27)],
    7: [(4, 31)],
    8: [(2, 38), (2, 39)],
    9: [(3, 36), (2, 37)],
    10: [(4, 43), (1, 44)],
    11: [(1, 50), (4, 51)],
    12: [(6, 36), (2, 37)],
  };
}

final class _BitBuffer {
  final List<int> _bits = [];
  int get length => _bits.length;
  void append(int value, int count) {
    for (var i = count - 1; i >= 0; i--) {
      _bits.add((value >> i) & 1);
    }
  }

  List<int> toBytes() {
    final out = <int>[];
    for (var i = 0; i < _bits.length; i += 8) {
      var b = 0;
      for (var j = 0; j < 8; j++) {
        b = (b << 1) | (i + j < _bits.length ? _bits[i + j] : 0);
      }
      out.add(b);
    }
    return out;
  }
}
