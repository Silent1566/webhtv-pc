part of 'lan_mesh_session.dart';

// Android LanMeshSessions/LanMeshCrypto v1 wire constants. Crypto operations are
// delegated to the existing PointyCastle/crypto implementations.
const _ttlMs = 15 * 60 * 1000;
const _maxSessions = 64;
const _maxPending = 64;
const _framePlainMax = 64 * 1024;
const _maxCipherBytes = 16 * 1024 * 1024;
const _maxPlainBytes =
    _maxCipherBytes - (_maxCipherBytes ~/ _framePlainMax) * 21;
const _maxContextBytes = 4096 - 23;
const _maxSequence = 0x7fffffffffffffff;
const _handshakeFailure = MeshException('LAN Mesh 握手无效');
const _packetFailure = MeshException('LAN Mesh 数据帧无效');
const _budgetFailure = MeshException('LAN Mesh 会话超出限制');
const _expiredFailure = MeshException('LAN Mesh 会话已过期');
const _closedFailure = MeshException('LAN Mesh 服务已关闭');
const _inputFailure = MeshException('LAN Mesh 参数无效');
final _sessionIdPattern = RegExp(r'^[A-Za-z0-9_-]{22}$');
final _domain = pc.ECDomainParameters('secp256r1');
final _random = Random.secure();

// Canonical X.509 SubjectPublicKeyInfo: id-ecPublicKey + prime256v1, followed
// by the uncompressed 65-byte SEC1 point. Android rejects other encodings.
final _spkiPrefix = Uint8List.fromList([
  0x30,
  0x59,
  0x30,
  0x13,
  0x06,
  0x07,
  0x2a,
  0x86,
  0x48,
  0xce,
  0x3d,
  0x02,
  0x01,
  0x06,
  0x08,
  0x2a,
  0x86,
  0x48,
  0xce,
  0x3d,
  0x03,
  0x01,
  0x07,
  0x03,
  0x42,
  0x00,
]);

int _now() => DateTime.now().millisecondsSinceEpoch;
bool _expired(int started, [int? now]) {
  final elapsed = (now ?? _now()) - started;
  return elapsed < 0 || elapsed >= _ttlMs;
}

void _wipe(Uint8List value) => value.fillRange(0, value.length, 0);
bool _equalBytes(Uint8List a, Uint8List b) =>
    crypto.Digest(a) == crypto.Digest(b);
Uint8List _join(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  for (final part in parts) {
    out.add(part);
  }
  return out.takeBytes();
}

Uint8List _randomBytes(int length) =>
    Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));
String _sessionIdText(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

void _identity(String value, int maxBytes) {
  if (value.isEmpty ||
      value.length > maxBytes ||
      utf8.encode(value).length > maxBytes ||
      value.codeUnits.every((unit) => unit <= 0x20)) {
    throw _inputFailure;
  }
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit <= 0x1f || (unit >= 0x7f && unit <= 0x9f)) throw _inputFailure;
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        throw _inputFailure;
      }
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      throw _inputFailure;
    }
  }
}

void _source(String value) {
  if (value.isEmpty || value.length > 128 || value != value.trim()) {
    throw _inputFailure;
  }
  var host = value;
  if (host.startsWith('[') && host.endsWith(']')) {
    if (!host.contains(':')) throw _inputFailure;
    host = host.substring(1, host.length - 1);
  }
  final zone = host.indexOf('%');
  if (zone >= 0) {
    if (!host.contains(':') ||
        !RegExp(r'^[A-Za-z0-9_.-]{1,32}$').hasMatch(host.substring(zone + 1))) {
      throw _inputFailure;
    }
    host = host.substring(0, zone);
  }
  final address = InternetAddress.tryParse(host);
  if (address == null) throw _inputFailure;
  final raw = address.rawAddress;
  if (raw.length == 16 &&
      raw.take(10).every((byte) => byte == 0) &&
      raw[10] == 0xff &&
      raw[11] == 0xff) {
    if (_privateV4(raw.sublist(12))) return;
  } else if (raw.length == 4 && _privateV4(raw)) {
    return;
  } else if (raw.length == 16 &&
      (address.isLoopback ||
          (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) ||
          (raw[0] & 0xfe) == 0xfc)) {
    return;
  }
  throw _inputFailure;
}

bool _privateV4(List<int> raw) =>
    raw[0] == 10 ||
    raw[0] == 127 ||
    (raw[0] == 172 && raw[1] >= 16 && raw[1] <= 31) ||
    (raw[0] == 192 && raw[1] == 168) ||
    (raw[0] == 169 && raw[1] == 254);
void _plainLimit(Uint8List value) {
  if (value.length > _maxPlainBytes) throw _budgetFailure;
}

Uint8List _hash(Uint8List bytes) =>
    Uint8List.fromList(crypto.sha256.convert(bytes).bytes);
Uint8List _mac(Uint8List key, List<Uint8List> parts) {
  final sink = BytesBuilder(copy: false);
  for (final part in parts) {
    sink.add(part);
  }
  return Uint8List.fromList(
    crypto.Hmac(crypto.sha256, key).convert(sink.takeBytes()).bytes,
  );
}

Uint8List _hkdf(Uint8List ikm, Uint8List salt, Uint8List info) {
  final derive = pc.HKDFKeyDerivator(pc.SHA256Digest())
    ..init(pc.HkdfParameters(ikm, 32, salt, info));
  final out = Uint8List(32);
  derive.deriveKey(null, 0, out, 0);
  return out;
}

Uint8List _auth(Uint8List secret) {
  if (secret.length != 32) throw _inputFailure;
  return _hkdf(
    secret,
    Uint8List(0),
    Uint8List.fromList(utf8.encode('webhtv-lan-mesh-v1:auth')),
  );
}

_Keys _deriveKeys(
  Uint8List shared,
  Uint8List authKey,
  Uint8List nonceA,
  Uint8List nonceB,
  Uint8List helloBody,
  Uint8List replyBody,
) {
  final transcript = _hash(_join([helloBody, replyBody]));
  final ikm = _join([shared, authKey]);
  final salt = _join([nonceA, nonceB]);
  try {
    return _Keys(
      _hkdf(
        ikm,
        salt,
        _join([utf8.encode('webhtv-lan-mesh-v1:session:c2s:'), transcript]),
      ),
      _hkdf(
        ikm,
        salt,
        _join([utf8.encode('webhtv-lan-mesh-v1:session:s2c:'), transcript]),
      ),
    );
  } finally {
    _wipe(transcript);
    _wipe(ikm);
    _wipe(salt);
  }
}

pc.AsymmetricKeyPair<pc.ECPublicKey, pc.ECPrivateKey> _newKeyPair() {
  final entropy = _randomBytes(32);
  final random = pc.FortunaRandom();
  try {
    random.seed(pc.KeyParameter(entropy));
  } finally {
    _wipe(entropy);
  }
  final generator = pc.ECKeyGenerator()
    ..init(
      pc.ParametersWithRandom(pc.ECKeyGeneratorParameters(_domain), random),
    );
  return generator.generateKeyPair();
}

Uint8List _publicBytes(pc.ECPublicKey key) =>
    _join([_spkiPrefix, key.Q!.getEncoded(false)]);
pc.ECPublicKey _readPublicKey(Uint8List encoded) {
  try {
    if (encoded.length != 91 ||
        !_equalBytes(_spkiPrefix, Uint8List.sublistView(encoded, 0, 26)) ||
        encoded[26] != 4) {
      throw _handshakeFailure;
    }
    final point = _domain.curve.decodePoint(Uint8List.sublistView(encoded, 26));
    if (point == null || point.isInfinity) throw _handshakeFailure;
    // PointyCastle's uncompressed decoder only parses coordinates. Complete the
    // standard public-key validation before invoking its ECDH implementation.
    final prime = (_domain.curve as fp.ECCurve).q!;
    final x = point.x!, y = point.y!;
    if (x.toBigInteger()! >= prime ||
        y.toBigInteger()! >= prime ||
        y.square().toBigInteger() !=
            (x * (x.square() + _domain.curve.a!) + _domain.curve.b!)
                .toBigInteger()) {
      throw _handshakeFailure;
    }
    return pc.ECPublicKey(point, _domain);
  } catch (_) {
    throw _handshakeFailure;
  }
}

Uint8List _agreement(pc.ECPrivateKey local, pc.ECPublicKey remote) {
  try {
    final agreement = pc.ECDHBasicAgreement()..init(local);
    var value = agreement.calculateAgreement(remote);
    final shared = Uint8List(32);
    final mask = BigInt.from(255);
    for (var index = shared.length - 1; index >= 0; index--) {
      shared[index] = (value & mask).toInt();
      value >>= 8;
    }
    return shared;
  } catch (_) {
    throw _handshakeFailure;
  }
}

Uint8List _encodeHandshake(
  int type,
  Uint8List sessionId,
  String actorId,
  String name,
  Uint8List publicKey,
  Uint8List nonce,
) {
  final out = BytesBuilder(copy: false)
    ..add([0x4c, 0x4d, 0x53, 1, 1, type])
    ..add(sessionId);
  for (final field in [
    Uint8List.fromList(utf8.encode(actorId)),
    Uint8List.fromList(utf8.encode(name)),
    publicKey,
  ]) {
    final length = ByteData(2)..setUint16(0, field.length);
    out
      ..add(length.buffer.asUint8List())
      ..add(field);
  }
  out.add(nonce);
  if (type == 2) {
    out.add((ByteData(8)..setInt64(0, _ttlMs)).buffer.asUint8List());
  }
  return out.takeBytes();
}

class _Handshake {
  _Handshake(
    this.body,
    this.mac,
    this.sessionId,
    this.actorId,
    this.name,
    this.publicKey,
    this.nonce,
  );
  final Uint8List body, mac, sessionId, publicKey, nonce;
  final String actorId, name;
}

_Handshake _parseHandshake(Uint8List signed, int type) {
  try {
    if (signed.length < 38 ||
        signed.length > 4096 ||
        signed[0] != 0x4c ||
        signed[1] != 0x4d ||
        signed[2] != 0x53 ||
        signed[3] != 1 ||
        signed[4] != 1 ||
        signed[5] != type) {
      throw _handshakeFailure;
    }
    final body = Uint8List.fromList(signed.sublist(0, signed.length - 32));
    final mac = Uint8List.fromList(signed.sublist(signed.length - 32));
    final reader = _Reader(body, 6);
    final id = reader.fixed(16);
    final actor = reader.string(128);
    final name = reader.string(128);
    final public = reader.bytes(256);
    final nonce = reader.fixed(16);
    if (type == 2 &&
        ByteData.sublistView(reader.fixed(8)).getInt64(0) != _ttlMs) {
      throw _handshakeFailure;
    }
    if (reader.position != body.length) throw _handshakeFailure;
    return _Handshake(body, mac, id, actor, name, public, nonce);
  } catch (_) {
    throw _handshakeFailure;
  }
}

class _Reader {
  _Reader(this.data, this.position);
  final Uint8List data;
  int position;
  Uint8List fixed(int count) {
    if (count < 0 || position > data.length - count) throw _handshakeFailure;
    final result = Uint8List.fromList(data.sublist(position, position + count));
    position += count;
    return result;
  }

  Uint8List bytes(int max) {
    final count = ByteData.sublistView(fixed(2)).getUint16(0);
    if (count == 0 || count > max) throw _handshakeFailure;
    return fixed(count);
  }

  String string(int max) {
    final value = utf8.decode(bytes(max), allowMalformed: false);
    _identity(value, max);
    return value;
  }
}

Uint8List _frameIv(int direction, int sequence, int index) {
  final data = ByteData(12)
    ..setUint8(0, direction)
    ..setInt64(1, sequence)
    ..setUint8(9, index >> 16)
    ..setUint16(10, index & 0xffff);
  return data.buffer.asUint8List();
}

Uint8List _frameAad(Uint8List context, int sequence, int index, int flags) {
  final tail = ByteData(14)
    ..setUint8(0, 0)
    ..setInt64(1, sequence)
    ..setUint32(9, index)
    ..setUint8(13, flags);
  return _join([context, tail.buffer.asUint8List()]);
}

pc.GCMBlockCipher _cipher(
  bool encrypt,
  Uint8List key,
  int direction,
  int sequence,
  int index,
  int flags,
  Uint8List context,
) {
  return pc.GCMBlockCipher(pc.AESEngine())..init(
    encrypt,
    pc.AEADParameters(
      pc.KeyParameter(key),
      128,
      _frameIv(direction, sequence, index),
      _frameAad(context, sequence, index, flags),
    ),
  );
}

Uint8List _seal(
  Uint8List key,
  int direction,
  int sequence,
  String context,
  Uint8List plain,
) {
  final aad = Uint8List.fromList(utf8.encode(context));
  final out = BytesBuilder(copy: false);
  var offset = 0, index = 0;
  do {
    final count = min(_framePlainMax, plain.length - offset);
    final flags = offset + count == plain.length ? 1 : 0;
    final header = ByteData(5)
      ..setUint32(0, count)
      ..setUint8(4, flags);
    final encrypted = _cipher(
      true,
      key,
      direction,
      sequence,
      index,
      flags,
      aad,
    ).process(Uint8List.sublistView(plain, offset, offset + count));
    out
      ..add(header.buffer.asUint8List())
      ..add(encrypted);
    offset += count;
    index++;
  } while (offset < plain.length);
  return out.takeBytes();
}

Uint8List _open(
  Uint8List key,
  int direction,
  int sequence,
  String context,
  Uint8List wire,
) {
  if (wire.length < 21 || wire.length > _maxCipherBytes) throw _packetFailure;
  final aad = Uint8List.fromList(utf8.encode(context));
  // Keep all verified plaintext private until the complete frame stream passes.
  final chunks = <Uint8List>[];
  var offset = 0, index = 0, total = 0;
  try {
    while (true) {
      if (index >= 1 << 24 || offset > wire.length - 5) throw _packetFailure;
      final header = ByteData.sublistView(wire, offset, offset + 5);
      final count = header.getInt32(0), flags = header.getUint8(4);
      offset += 5;
      if (count < 0 ||
          count > _framePlainMax ||
          (flags != 0 && flags != 1) ||
          count > _maxPlainBytes - total ||
          (flags == 0 && count != _framePlainMax) ||
          (index != 0 && count == 0) ||
          offset > wire.length - count - 16) {
        throw _packetFailure;
      }
      final cipher = _cipher(
        false,
        key,
        direction,
        sequence,
        index,
        flags,
        aad,
      );
      // Own the output buffer so partially decrypted bytes are cleared even
      // when PointyCastle rejects a tag at doFinal.
      final plain = Uint8List(cipher.getOutputSize(count + 16));
      chunks.add(plain);
      var written = cipher.processBytes(wire, offset, count + 16, plain, 0);
      written += cipher.doFinal(plain, written);
      if (written != count) throw _packetFailure;
      offset += count + 16;
      total += count;
      index++;
      if (flags == 1) {
        if (offset != wire.length) throw _packetFailure;
        final out = Uint8List(total);
        var at = 0;
        for (final chunk in chunks) {
          final take = min(chunk.length, total - at);
          out.setRange(at, at + take, chunk);
          at += take;
        }
        return out;
      }
    }
  } catch (_) {
    throw _packetFailure;
  } finally {
    for (final plain in chunks) {
      _wipe(plain);
    }
  }
}
