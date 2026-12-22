import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/ecc/ecc_fp.dart' as fp;
import 'package:pointycastle/export.dart' as pc;

import 'lan_mesh.dart';

part 'lan_mesh_session_crypto.dart';

/// One authenticated Android v1 handshake. No transport or discovery is started.
class MeshClientHandshake {
  MeshClientHandshake({
    required String actorId,
    required String name,
    required Uint8List secret,
  }) : _actorId = actorId,
       _started = _now() {
    _identity(actorId, 128);
    _identity(name, 128);
    _authKey = _auth(secret);
    _sessionId = _randomBytes(16);
    _nonceA = _randomBytes(16);
    _keyPair = _newKeyPair();
    _helloBody = _encodeHandshake(
      1,
      _sessionId,
      actorId,
      name,
      _publicBytes(_keyPair!.publicKey),
      _nonceA,
    );
    _signedHello = _join([
      _helloBody,
      _mac(_authKey, [_helloBody]),
    ]);
  }

  final String _actorId;
  final int _started;
  late final Uint8List _authKey, _sessionId, _nonceA, _helloBody, _signedHello;
  pc.AsymmetricKeyPair<pc.ECPublicKey, pc.ECPrivateKey>? _keyPair;
  bool _closed = false;

  Uint8List request() {
    if (_closed) throw _handshakeFailure;
    return Uint8List.fromList(_signedHello);
  }

  MeshClientSession accept(Uint8List reply) {
    if (_closed || _expired(_started)) {
      close();
      throw _handshakeFailure;
    }
    final parsed = _parseHandshake(reply, 2);
    if (!_equalBytes(_sessionId, parsed.sessionId) ||
        _actorId == parsed.actorId) {
      throw _handshakeFailure;
    }
    final expected = _mac(_authKey, [_helloBody, parsed.body]);
    try {
      if (!_equalBytes(expected, parsed.mac)) throw _handshakeFailure;
      final remote = _readPublicKey(parsed.publicKey);
      final shared = _agreement(_keyPair!.privateKey, remote);
      try {
        final keys = _deriveKeys(
          shared,
          _authKey,
          _nonceA,
          parsed.nonce,
          _helloBody,
          parsed.body,
        );
        final session = MeshClientSession._(
          _sessionIdText(_sessionId),
          parsed.actorId,
          parsed.name,
          keys,
          _started,
        );
        close();
        return session;
      } finally {
        _wipe(shared);
      }
    } finally {
      _wipe(expected);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _keyPair = null;
    _wipe(_authKey);
    _wipe(_nonceA);
  }
}

/// A defensive copy of one encrypted request and its transport metadata.
class MeshPacket {
  MeshPacket(this.sessionId, this.sequence, Uint8List payload) {
    if (sequence <= 0 ||
        payload.length > _maxCipherBytes ||
        sessionId.length != 22 ||
        !_sessionIdPattern.hasMatch(sessionId)) {
      throw _packetFailure;
    }
    try {
      final decoded = base64Url.decode('$sessionId==');
      if (decoded.length != 16 || _sessionIdText(decoded) != sessionId) {
        throw _packetFailure;
      }
    } on FormatException {
      throw _packetFailure;
    }
    _payload = Uint8List.fromList(payload);
  }

  final String sessionId;
  final int sequence;
  late final Uint8List _payload;
  Uint8List get payload => Uint8List.fromList(_payload);
}

class MeshClientSession {
  MeshClientSession._(
    this._sessionId,
    this.peerId,
    this.peerName,
    this._keys,
    this._started,
  );

  final String _sessionId;
  String get sessionId => _sessionId;
  final String peerId, peerName;
  final _Keys _keys;
  final int _started;
  final Map<int, _RequestState> _pending = {};
  int _nextSequence = 1, _nextResponse = 1;
  bool _closed = false;

  MeshPacket packet(String context, Uint8List plaintext) {
    _ensureOpen();
    _identity(context, _maxContextBytes);
    _plainLimit(plaintext);
    if (_pending.length >= _maxPending || _nextSequence == _maxSequence) {
      throw _budgetFailure;
    }
    final sequence = _nextSequence++;
    final cipher = _seal(
      _keys.c2s,
      1,
      sequence,
      '$_sessionId $context',
      plaintext,
    );
    _pending[sequence] = _RequestState(context, _hash(cipher));
    return MeshPacket(_sessionId, sequence, cipher);
  }

  Uint8List response(MeshPacket packet, String context, Uint8List payload) {
    _ensureOpen();
    _identity(context, _maxContextBytes);
    if (packet.sessionId != _sessionId || packet.sequence != _nextResponse) {
      throw _packetFailure;
    }
    final expected = _pending[packet.sequence];
    if (expected == null || expected.context != context) throw _packetFailure;
    final digest = _hash(packet._payload);
    try {
      if (!_equalBytes(expected.digest, digest)) throw _packetFailure;
    } finally {
      _wipe(digest);
    }
    final opened = _open(
      _keys.s2c,
      2,
      packet.sequence,
      '$_sessionId $context',
      payload,
    );
    _pending.remove(packet.sequence);
    _wipe(expected.digest);
    _nextResponse++;
    return opened;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final request in _pending.values) {
      _wipe(request.digest);
    }
    _pending.clear();
    _keys.clear();
  }

  void _ensureOpen() {
    if (_closed || _expired(_started)) {
      close();
      throw _expiredFailure;
    }
  }
}

class MeshSessionServer {
  MeshSessionServer({
    required String actorId,
    required String name,
    required Uint8List secret,
  }) : _actorId = actorId,
       _name = name {
    _identity(actorId, 128);
    _identity(name, 128);
    _authKey = _auth(secret);
  }

  final String _actorId, _name;
  late final Uint8List _authKey;
  final Map<String, _ServerSession> _sessions = {};
  int _pendingBytes = 0, _pendingFrames = 0;
  bool _closed = false;

  Uint8List hello(String sourceIp, Uint8List body) {
    _ensureOpen();
    _source(sourceIp);
    _pruneExpired();
    final hello = _parseHandshake(body, 1);
    final expected = _mac(_authKey, [hello.body]);
    try {
      if (!_equalBytes(expected, hello.mac)) throw _handshakeFailure;
    } finally {
      _wipe(expected);
    }
    final sessionId = _sessionIdText(hello.sessionId);
    if (_actorId == hello.actorId) throw _handshakeFailure;
    if (_sessions.containsKey(sessionId) || _sessions.length >= _maxSessions) {
      throw _budgetFailure;
    }
    for (final active in _sessions.values) {
      if (_equalBytes(active.nonceA, hello.nonce)) {
        throw _handshakeFailure;
      }
    }
    final remote = _readPublicKey(hello.publicKey);
    final local = _newKeyPair();
    final nonceB = _randomBytes(16);
    final replyBody = _encodeHandshake(
      2,
      hello.sessionId,
      _actorId,
      _name,
      _publicBytes(local.publicKey),
      nonceB,
    );
    final replyMac = _mac(_authKey, [hello.body, replyBody]);
    final shared = _agreement(local.privateKey, remote);
    try {
      final keys = _deriveKeys(
        shared,
        _authKey,
        hello.nonce,
        nonceB,
        hello.body,
        replyBody,
      );
      _sessions[sessionId] = _ServerSession(
        sourceIp,
        hello.actorId,
        keys,
        hello.nonce,
        _now(),
      );
      return _join([replyBody, replyMac]);
    } finally {
      _wipe(replyMac);
      _wipe(nonceB);
      _wipe(shared);
    }
  }

  MeshFrame open(String sourceIp, MeshPacket packet, String context) {
    _ensureOpen();
    _source(sourceIp);
    _identity(context, _maxContextBytes);
    _pruneExpired();
    final session = _sessions[packet.sessionId];
    if (session == null ||
        sourceIp != session.sourceIp ||
        packet.sequence != session.nextRequest) {
      throw _packetFailure;
    }
    if (session.nextRequest == _maxSequence ||
        session.pending.length >= _maxPending ||
        _pendingFrames >= _maxPending) {
      throw _budgetFailure;
    }
    final aad = '${packet.sessionId} $context';
    final plaintext = _open(
      session.keys.c2s,
      1,
      packet.sequence,
      aad,
      packet._payload,
    );
    if (plaintext.length > _maxPlainBytes - _pendingBytes) {
      _wipe(plaintext);
      throw _budgetFailure;
    }
    session.nextRequest++;
    final frame = MeshFrame._(this, session, packet.sequence, aad, plaintext);
    session.pending[packet.sequence] = frame;
    session.pendingBytes += plaintext.length;
    _pendingBytes += plaintext.length;
    _pendingFrames++;
    return frame;
  }

  /// Parses and authenticates a client hello solely for identity metadata. It
  /// does not create a session; [hello] must still authenticate and establish it.
  ({String actorId, String name, String sessionId}) helloPeer(Uint8List body) {
    _ensureOpen();
    final parsed = _parseHandshake(body, 1);
    final expected = _mac(_authKey, [parsed.body]);
    try {
      if (!_equalBytes(expected, parsed.mac)) throw _handshakeFailure;
      return (
        actorId: parsed.actorId,
        name: parsed.name,
        sessionId: _sessionIdText(parsed.sessionId),
      );
    } finally {
      _wipe(expected);
    }
  }

  Uint8List respond(MeshFrame frame, Uint8List plaintext) {
    _ensureOpen();
    if (!identical(frame._owner, this) ||
        frame._responded ||
        !identical(frame._session.pending[frame._sequence], frame)) {
      throw _packetFailure;
    }
    final session = frame._session;
    if (_expired(session.started)) {
      _sessions.removeWhere((_, value) => identical(value, session));
      _drop(session);
      throw _expiredFailure;
    }
    _plainLimit(plaintext);
    frame._responded = true;
    session.pending.remove(frame._sequence);
    _pendingBytes -= frame._plaintext.length;
    session.pendingBytes -= frame._plaintext.length;
    _pendingFrames--;
    frame._clear();
    return _seal(
      session.keys.s2c,
      2,
      frame._sequence,
      frame._context,
      plaintext,
    );
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final session in _sessions.values) {
      session.clear();
    }
    _sessions.clear();
    _pendingBytes = 0;
    _pendingFrames = 0;
    _wipe(_authKey);
  }

  /// Discards a verified request and its session after endpoint processing fails.
  /// This releases both outstanding plaintext frames and aggregate budget.
  void discard(MeshFrame frame) {
    if (!identical(frame._owner, this) || frame._responded) return;
    final session = frame._session;
    if (!identical(session.pending[frame._sequence], frame)) return;
    _sessions.removeWhere((_, value) => identical(value, session));
    _drop(session);
  }

  /// Prunes expired sessions before returning their current ids.
  Set<String> get activeSessionIds {
    _ensureOpen();
    _pruneExpired();
    return Set.unmodifiable(_sessions.keys);
  }

  void _ensureOpen() {
    if (_closed) throw _closedFailure;
  }

  void _drop(_ServerSession session) {
    _pendingBytes -= session.pendingBytes;
    _pendingFrames -= session.pending.length;
    session.clear();
  }

  void _pruneExpired() {
    final now = _now();
    _sessions.removeWhere((_, session) {
      if (!_expired(session.started, now)) return false;
      _drop(session);
      return true;
    });
  }
}

/// One verified request; only its originating server can consume it.
class MeshFrame {
  MeshFrame._(
    this._owner,
    this._session,
    this._sequence,
    this._context,
    this._plaintext,
  );

  final MeshSessionServer _owner;
  final _ServerSession _session;
  final int _sequence;
  final String _context;
  final Uint8List _plaintext;
  bool _responded = false;

  String get peerId => _session.peerId;
  Uint8List get plaintext => Uint8List.fromList(_plaintext);
  void _clear() => _wipe(_plaintext);
}

class _Keys {
  _Keys(this.c2s, this.s2c);
  final Uint8List c2s, s2c;
  void clear() {
    _wipe(c2s);
    _wipe(s2c);
  }
}

class _RequestState {
  _RequestState(this.context, this.digest);
  final String context;
  final Uint8List digest;
}

class _ServerSession {
  _ServerSession(
    this.sourceIp,
    this.peerId,
    this.keys,
    Uint8List nonce,
    this.started,
  ) : nonceA = Uint8List.fromList(nonce);
  final String sourceIp, peerId;
  final _Keys keys;
  final Uint8List nonceA;
  final int started;
  final Map<int, MeshFrame> pending = {};
  int nextRequest = 1, pendingBytes = 0;

  void clear() {
    for (final frame in pending.values) {
      frame._clear();
    }
    pending.clear();
    pendingBytes = 0;
    keys.clear();
    _wipe(nonceA);
  }
}
