import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/qr_code.dart';

void main() {
  test('ISO-18004 byte mode matches known version 1-M HELLO matrix', () {
    final qr = QrCode.encode('HELLO WORLD', mask: 0);
    expect(qr.version, 1);
    expect(qr.size, 21);
    expect(qr.bits.length, 21);
    expect(qr.bits.every((row) => row.length == 21), isTrue);
    const reference = [
      '111111100110101111111',
      '100000101100101000001',
      '101110100000101011101',
      '101110100011001011101',
      '101110101100101011101',
      '100000100100101000001',
      '111111101010101111111',
      '000000000011100000000',
      '101010100101000010010',
      '101001000110001100010',
      '100010111110110111111',
      '101100011110000010010',
      '101100111000111110100',
      '000000001111010000110',
      '111111100011000110111',
      '100000100111100100001',
      '101110101111001010100',
      '101110100001001110110',
      '101110101010101010101',
      '100000100011000010010',
      '111111101101101100111',
    ];
    expect(qr.bits.map((row) => row.map((bit) => bit ? '1' : '0').join()).toList(), reference);
    // Finder separators and timing pattern are fixed by ISO-18004.
    expect(qr.bits.first.sublist(0, 7).every((bit) => bit), isTrue);
    expect(qr.bits.first[7], isFalse);
    expect(qr.bits[1][7], isFalse);
    expect(qr.bits[6][8], isTrue);
    expect(qr.bits[6][9], isFalse);
  });

  test('UTF-8 and long payloads select valid higher versions with required patterns', () {
    final text = List.generate(12, (i) => 'WebHTV 网格 $i 🎬').join(' / ');
    expect(utf8.encode(text).length, greaterThan(200));
    final qr = QrCode.encode(text);
    expect(qr.version, inInclusiveRange(9, 12));
    expect(qr.size, qr.version * 4 + 17);
    for (final (r, c) in [(0, 0), (0, qr.size - 7), (qr.size - 7, 0)]) {
      expect(qr.bits[r][c], isTrue);
      expect(qr.bits[r + 1][c + 1], isFalse);
      expect(qr.bits[r + 3][c + 3], isTrue);
    }
    for (var i = 8; i < qr.size - 8; i++) {
      expect(qr.bits[6][i], i.isEven);
      expect(qr.bits[i][6], i.isEven);
    }
  });

  test('rejects empty or unsupported payloads', () {
    expect(() => QrCode.encode(''), throwsArgumentError);
    expect(() => QrCode.encode('x' * 1000), throwsArgumentError);
  });
}
