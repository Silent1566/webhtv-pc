/// Bounded structural PNG prefix proof; media bytes are never retained here.
library;

class PngWrappedTransportStreamProbe {
  static const int prefixLimit = 16 * 1024;
  static const _signature = [137, 80, 78, 71, 13, 10, 26, 10];
  static const _iend = [73, 69, 78, 68, 174, 66, 96, 130];
  final List<int> _prefix = [];
  int _chunk = 8;
  bool _seenIhdr = false;
  bool _seenIdat = false;
  bool _chunksValid = true;
  int? _transportStart;
  int? offset;
  bool done = false;

  void add(int byte) {
    if (done) return;
    _prefix.add(byte);
    final length = _prefix.length;
    if (length <= 8 && byte != _signature[length - 1]) {
      done = true;
      return;
    }
    if (_transportStart case final start?) {
      final relative = length - 1 - start;
      if (relative == 0 || relative == 188 || relative == 376) {
        if (byte != 0x47) {
          done = true;
        } else if (relative == 376) {
          offset = start;
          done = true;
        }
      }
    } else if (length == _chunk + 1 &&
        _seenIhdr &&
        _seenIdat &&
        _chunksValid &&
        byte == 0x47 &&
        _chunk + 377 <= prefixLimit) {
      // 部分伪装 PNG 把 IEND 放在文件末尾，紧跟有效 IHDR+IDAT 后直接写 MPEG-TS；
      // 16 KiB 上限内的合法 PNG chunk 长度首字节恒为 0，与 0x47 互斥。
      _transportStart = _chunk;
    } else if (length >= _chunk + 8) {
      final size =
          (_prefix[_chunk] << 24) |
          (_prefix[_chunk + 1] << 16) |
          (_prefix[_chunk + 2] << 8) |
          _prefix[_chunk + 3];
      final end = _chunk + size + 12;
      if (end + 377 > prefixLimit || size < 0) {
        done = true;
      } else if (length >= end) {
        final isEnd =
            _prefix[_chunk + 4] == 73 &&
            _prefix[_chunk + 5] == 69 &&
            _prefix[_chunk + 6] == 78 &&
            _prefix[_chunk + 7] == 68;
        if (isEnd) {
          if (size != 0 ||
              List.generate(
                8,
                (i) => _prefix[_chunk + 4 + i],
              ).asMap().entries.any((e) => e.value != _iend[e.key])) {
            done = true;
          } else {
            _transportStart = end;
          }
        } else {
          _recordChunk(_chunk, size, end);
          _chunk = end;
        }
      }
    }
    if (length >= prefixLimit) done = true;
  }

  void _recordChunk(int start, int size, int end) {
    if (!_chunksValid) return;
    for (var i = 4; i < 8; i++) {
      final c = _prefix[start + i];
      final asciiLetter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
      if (!asciiLetter) {
        _chunksValid = false;
        return;
      }
    }
    final expected =
        (_prefix[end - 4] << 24) |
        (_prefix[end - 3] << 16) |
        (_prefix[end - 2] << 8) |
        _prefix[end - 1];
    if (_crc32(_prefix, start + 4, end - 4) != expected) {
      _chunksValid = false;
      return;
    }
    if (start == 8 &&
        size == 13 &&
        _prefix[start + 4] == 73 &&
        _prefix[start + 5] == 72 &&
        _prefix[start + 6] == 68 &&
        _prefix[start + 7] == 82) {
      _seenIhdr = true;
    } else if (_seenIhdr &&
        _prefix[start + 4] == 73 &&
        _prefix[start + 5] == 68 &&
        _prefix[start + 6] == 65 &&
        _prefix[start + 7] == 84) {
      _seenIdat = true;
    }
  }

  static int _crc32(List<int> bytes, int start, int end) {
    var crc = 0xffffffff;
    for (var i = start; i < end; i++) {
      crc ^= bytes[i] & 0xff;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
      }
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }
}
