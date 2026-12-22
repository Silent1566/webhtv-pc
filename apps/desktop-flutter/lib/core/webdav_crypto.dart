import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart' as pc;

const int webDavCryptoFrameBytes = 64 * 1024;
const int webDavCryptoMaxPassphraseCodeUnits = 1024;
const int _pbkdfIterations = 600000;
const int _tagBytes = 16;
const int _maxSequence = 0x7fffffff;
const int _maxPlainBytes = 1 << 30;
const List<int> _magic = [0x57, 0x44, 0x45, 0x01];

/// Android-compatible WDE/1 framed AES-256-GCM encryption.
/// PBKDF2 runs off the UI isolate and the passphrase is not normalized.
class WebDavCrypto {
  WebDavCrypto._(Uint8List key, Uint8List salt)
    : _key = key,
      _salt = Uint8List.fromList(salt);
  final Uint8List _key;
  final Uint8List _salt;
  bool _closed = false;
  Uint8List get salt => Uint8List.fromList(_salt);

  static Future<WebDavCrypto> derive(
    String passphrase, {
    List<int>? salt,
  }) async {
    if (passphrase.trim().isEmpty ||
        passphrase.length > webDavCryptoMaxPassphraseCodeUnits) {
      throw ArgumentError('Invalid WebDAV passphrase');
    }
    final units = passphrase.codeUnits;
    for (var i = 0; i < units.length; i++) {
      final value = units[i];
      if (value >= 0xd800 && value <= 0xdbff) {
        if (i + 1 >= units.length ||
            units[i + 1] < 0xdc00 ||
            units[i + 1] > 0xdfff) {
          throw ArgumentError('Malformed passphrase UTF-16');
        }
        i++;
      } else if (value >= 0xdc00 && value <= 0xdfff) {
        throw ArgumentError('Malformed passphrase UTF-16');
      }
    }
    final saltBytes = salt == null
        ? _randomBytes(16)
        : Uint8List.fromList(salt);
    if (saltBytes.length != 16) {
      throw ArgumentError.value(saltBytes.length, 'salt.length');
    }
    final passphraseBytes = Uint8List.fromList(utf8.encode(passphrase));
    try {
      final key = await Isolate.run(
        () => _derivePbkdf2(passphraseBytes, saltBytes, _pbkdfIterations),
      );
      return WebDavCrypto._(key, saltBytes);
    } finally {
      passphraseBytes.fillRange(0, passphraseBytes.length, 0);
    }
  }

  /// Opened frames are individually authenticated. Stage them until this
  /// stream completes, which means the mandatory empty final frame was valid.
  Stream<Uint8List> seal(
    Stream<List<int>> plaintext, {
    required String context,
    int maxPlainBytes = _maxPlainBytes,
  }) async* {
    _ensureOpen();
    _checkLimit(maxPlainBytes);
    final header = Uint8List(36)
      ..setRange(0, 4, _magic)
      ..setRange(4, 20, _salt)
      ..setRange(20, 36, _randomBytes(16));
    final messageKey = _messageKey(header);
    final contextBytes = Uint8List.fromList(utf8.encode(context));
    final input = _ByteStreamCursor(plaintext);
    var total = 0;
    var sequence = 0;
    try {
      yield header;
      while (true) {
        if (sequence > _maxSequence) {
          throw const FormatException('Too many encrypted frames');
        }
        final plain = await input.readChunk(webDavCryptoFrameBytes);
        if (plain.isEmpty) {
          yield _wireFrame(
            0,
            _crypt(true, messageKey, header, contextBytes, sequence, 0, plain),
          );
          break;
        }
        if (plain.length > maxPlainBytes - total) {
          throw const FormatException('Encrypted payload exceeds size limit');
        }
        total += plain.length;
        yield _wireFrame(
          plain.length,
          _crypt(
            true,
            messageKey,
            header,
            contextBytes,
            sequence,
            plain.length,
            plain,
          ),
        );
        sequence++;
      }
    } finally {
      messageKey.fillRange(0, messageKey.length, 0);
      await input.close();
    }
  }

  Stream<Uint8List> open(
    Stream<List<int>> ciphertext, {
    required String context,
    int maxPlainBytes = _maxPlainBytes,
  }) async* {
    _ensureOpen();
    _checkLimit(maxPlainBytes);
    final input = _ByteStreamCursor(ciphertext);
    Uint8List? messageKey;
    var total = 0;
    var sequence = 0;
    try {
      final header = await input.readExact(36);
      if (header == null ||
          !_startsWithMagic(header) ||
          !_equalBytes(header.sublist(4, 20), _salt)) {
        throw const FormatException('Invalid encrypted WebDAV stream');
      }
      messageKey = _messageKey(header);
      final contextBytes = Uint8List.fromList(utf8.encode(context));
      while (true) {
        if (sequence > _maxSequence) {
          throw const FormatException('Too many encrypted frames');
        }
        final prefix = await input.readExact(4);
        if (prefix == null) {
          throw const FormatException('Truncated encrypted WebDAV stream');
        }
        final length = ByteData.sublistView(prefix).getUint32(0);
        if (length > webDavCryptoFrameBytes || length > maxPlainBytes - total) {
          throw const FormatException('Invalid encrypted WebDAV frame size');
        }
        final encrypted = await input.readExact(length + _tagBytes);
        if (encrypted == null) {
          throw const FormatException('Truncated encrypted WebDAV frame');
        }
        final plain = _crypt(
          false,
          messageKey,
          header,
          contextBytes,
          sequence,
          length,
          encrypted,
        );
        if (length == 0) {
          if (await input.hasMore()) {
            throw const FormatException('Trailing encrypted WebDAV bytes');
          }
          return;
        }
        total += length;
        sequence++;
        yield plain;
      }
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Wrong passphrase or corrupted WebDAV data');
    } finally {
      messageKey?.fillRange(0, messageKey.length, 0);
      await input.close();
    }
  }

  Future<Uint8List> sealBytes(
    List<int> plaintext, {
    required String context,
    int maxPlainBytes = _maxPlainBytes,
  }) async {
    final out = BytesBuilder(copy: false);
    await for (final part in seal(
      Stream<List<int>>.value(plaintext),
      context: context,
      maxPlainBytes: maxPlainBytes,
    )) {
      out.add(part);
    }
    return out.takeBytes();
  }

  Future<Uint8List> openBytes(
    List<int> ciphertext, {
    required String context,
    int maxPlainBytes = _maxPlainBytes,
  }) async {
    final out = BytesBuilder(copy: false);
    await for (final part in open(
      Stream<List<int>>.value(ciphertext),
      context: context,
      maxPlainBytes: maxPlainBytes,
    )) {
      out.add(part);
    }
    return out.takeBytes();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _key.fillRange(0, _key.length, 0);
    _salt.fillRange(0, _salt.length, 0);
  }

  void _ensureOpen() {
    if (_closed) throw StateError('WebDAV crypto is closed');
  }

  static void _checkLimit(int limit) {
    if (limit < 0 || limit > _maxPlainBytes) {
      throw ArgumentError.value(limit, 'maxPlainBytes');
    }
  }

  Uint8List _messageKey(Uint8List header) => Uint8List.fromList(
    crypto.Hmac(crypto.sha256, _key).convert(header).bytes,
  );

  static Uint8List _wireFrame(int length, Uint8List encrypted) {
    final prefix = ByteData(4)..setUint32(0, length);
    return Uint8List.fromList([...prefix.buffer.asUint8List(), ...encrypted]);
  }

  static Uint8List _crypt(
    bool encrypt,
    Uint8List key,
    Uint8List header,
    Uint8List context,
    int sequence,
    int length,
    Uint8List input,
  ) {
    final nonce = ByteData(12)..setUint32(0, sequence);
    final numbers = ByteData(8)
      ..setUint32(0, sequence)
      ..setUint32(4, length);
    final aad = BytesBuilder(copy: false)
      ..add(header)
      ..add(numbers.buffer.asUint8List())
      ..add(context);
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(
        encrypt,
        pc.AEADParameters(
          pc.KeyParameter(key),
          128,
          nonce.buffer.asUint8List(),
          aad.takeBytes(),
        ),
      );
    try {
      return Uint8List.fromList(cipher.process(input));
    } catch (_) {
      throw const FormatException('Wrong passphrase or corrupted WebDAV data');
    }
  }
}

Uint8List _derivePbkdf2(
  Uint8List passphraseBytes,
  Uint8List salt,
  int iterations,
) {
  final hmac = crypto.Hmac(crypto.sha256, passphraseBytes);
  final first = Uint8List.fromList([...salt, 0, 0, 0, 1]);
  var current = Uint8List.fromList(hmac.convert(first).bytes);
  final result = Uint8List.fromList(current);
  for (var i = 1; i < iterations; i++) {
    final next = Uint8List.fromList(hmac.convert(current).bytes);
    current.fillRange(0, current.length, 0);
    current = next;
    for (var j = 0; j < result.length; j++) {
      result[j] ^= current[j];
    }
  }
  current.fillRange(0, current.length, 0);
  first.fillRange(0, first.length, 0);
  return result;
}

Uint8List _randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(
    List<int>.generate(length, (_) => random.nextInt(256)),
  );
}

bool _startsWithMagic(Uint8List header) {
  for (var i = 0; i < _magic.length; i++) {
    if (header[i] != _magic[i]) return false;
  }
  return true;
}

bool _equalBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

class _ByteStreamCursor {
  _ByteStreamCursor(Stream<List<int>> source)
    : _iterator = StreamIterator(source);
  final StreamIterator<List<int>> _iterator;
  Uint8List _current = Uint8List(0);
  int _offset = 0;
  bool _ended = false;
  Future<Uint8List> readChunk(int maximum) async {
    final out = BytesBuilder(copy: false);
    while (out.length < maximum) {
      if (_offset >= _current.length && !await _nextNonempty()) break;
      final count = min(maximum - out.length, _current.length - _offset);
      out.add(Uint8List.sublistView(_current, _offset, _offset + count));
      _offset += count;
    }
    return out.takeBytes();
  }

  Future<Uint8List?> readExact(int length) async {
    final out = BytesBuilder(copy: false);
    while (out.length < length) {
      if (_offset >= _current.length && !await _nextNonempty()) return null;
      final count = min(length - out.length, _current.length - _offset);
      out.add(Uint8List.sublistView(_current, _offset, _offset + count));
      _offset += count;
    }
    return out.takeBytes();
  }

  Future<bool> hasMore() async {
    if (_offset < _current.length) return true;
    return _nextNonempty();
  }

  Future<bool> _nextNonempty() async {
    while (!_ended && await _iterator.moveNext()) {
      final next = _iterator.current;
      if (next.isEmpty) continue;
      _current = next is Uint8List ? next : Uint8List.fromList(next);
      _offset = 0;
      return true;
    }
    _ended = true;
    return false;
  }

  Future<void> close() async {
    await _iterator.cancel();
  }
}
