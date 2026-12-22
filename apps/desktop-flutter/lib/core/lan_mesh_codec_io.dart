part of 'lan_mesh_codec.dart';

/// All lengths are checked before reads, allocations, and writes.
class _MeshReader {
  _MeshReader(this.bytes) : data = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData data;
  int offset = 0;
  void need(int count) =>
      _require(count >= 0 && count <= bytes.length - offset);
  int u8() {
    need(1);
    return bytes[offset++];
  }

  int i32() {
    need(4);
    final n = data.getInt32(offset);
    offset += 4;
    return n;
  }

  int i64() {
    need(8);
    final n = data.getInt64(offset);
    offset += 8;
    return n;
  }

  int count(int maximum) {
    final n = i32();
    _require(n >= 0 && n <= maximum);
    return n;
  }

  Uint8List raw(int count) {
    need(count);
    final copy = Uint8List.fromList(
      Uint8List.sublistView(bytes, offset, offset + count),
    );
    offset += count;
    return copy;
  }

  String text({int maxUnits = 8192}) {
    need(2);
    final count = data.getUint16(offset);
    offset += 2;
    need(count);
    final end = offset + count;
    final units = <int>[];
    int next() {
      _require(offset < end);
      return bytes[offset++];
    }

    int continuation() {
      final b = next();
      _require(b & 0xc0 == 0x80);
      return b & 63;
    }

    while (offset < end) {
      final b = next();
      int c;
      if (b > 0 && b < 0x80) {
        c = b;
      } else if (b & 0xe0 == 0xc0) {
        c = ((b & 31) << 6) | continuation();
        // Java writeUTF uses exactly C0 80 for NUL; reject all other overlongs.
        _require(c == 0 || c >= 0x80);
      } else if (b & 0xf0 == 0xe0) {
        c = ((b & 15) << 12) | (continuation() << 6) | continuation();
        _require(c >= 0x800); // UTF-16 surrogate code units are intentional.
      } else {
        return _invalid();
      }
      _require(units.length < maxUnits);
      units.add(c);
    }
    return String.fromCharCodes(units);
  }

  void end() => _require(offset == bytes.length);
}

class _MeshWriter {
  _MeshWriter({this.limit = _maxBytes, bool countOnly = false})
    : bytes = countOnly ? null : BytesBuilder(copy: false);
  final int limit;
  final BytesBuilder? bytes;
  int length = 0;
  void raw(List<int> value) {
    _require(value.length <= limit - length);
    length += value.length;
    bytes?.add(value);
  }

  void u8(int n) => raw([n]);
  void i32(int n) => raw((ByteData(4)..setInt32(0, n)).buffer.asUint8List());
  void i64(int n) => raw((ByteData(8)..setInt64(0, n)).buffer.asUint8List());
  void text(String value) {
    final units = value.codeUnits;
    var size = 0;
    for (final c in units) {
      size += c > 0 && c < 0x80
          ? 1
          : c < 0x800
          ? 2
          : 3;
    }
    _require(size <= 65535 && size + 2 <= limit - length);
    raw([size >> 8, size & 255]);
    if (bytes == null) {
      length += size;
      return;
    }
    final encoded = Uint8List(size);
    var offset = 0;
    for (final c in units) {
      if (c > 0 && c < 0x80) {
        encoded[offset++] = c;
      } else if (c < 0x800) {
        encoded[offset++] = 0xc0 | (c >> 6);
        encoded[offset++] = 0x80 | (c & 63);
      } else {
        encoded[offset++] = 0xe0 | (c >> 12);
        encoded[offset++] = 0x80 | ((c >> 6) & 63);
        encoded[offset++] = 0x80 | (c & 63);
      }
    }
    raw(encoded);
  }

  Uint8List take() => bytes!.takeBytes();
}

/// Java UTF-8 digest fields replace an unpaired surrogate with ASCII '?'.
/// This differs from Dart's default U+FFFD replacement and from writeUTF.
List<int> _javaUtf8(String value) {
  final units = value.codeUnits;
  final chars = <int>[];
  for (var n = 0; n < units.length; n++) {
    final c = units[n];
    if (c >= 0xd800 && c <= 0xdbff) {
      if (n + 1 < units.length &&
          units[n + 1] >= 0xdc00 &&
          units[n + 1] <= 0xdfff) {
        chars.add(0x10000 + ((c - 0xd800) << 10) + units[++n] - 0xdc00);
      } else {
        chars.add(0x3f);
      }
    } else {
      chars.add(c >= 0xdc00 && c <= 0xdfff ? 0x3f : c);
    }
  }
  return utf8.encode(String.fromCharCodes(chars));
}
