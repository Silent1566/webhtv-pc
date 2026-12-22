import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../core/lan_mesh.dart';
import '../core/lan_mesh_codec.dart';
import '../core/lan_mesh_session.dart';
import 'lan_mesh_replica_store.dart';

const _root = '/p2p/v1/';
const _hello = '${_root}hello', _index = '${_root}index';
const _object = '${_root}object', _notify = '${_root}notify';
const _mime = 'application/octet-stream';
const _sessionHeader = 'x-mesh-session',
    _seqHeader = 'x-mesh-seq',
    _authHeader = 'x-mesh-request';
const _chunk = 1024 * 1024, _control = 1024, _maxHello = 8192;
const _invalid = MeshException('安卓网格数据无效或设备不匹配');
const _timeout = Duration(seconds: 12);

bool isPrivateMeshAddress(
  InternetAddress address, {
  bool allowLoopback = false,
}) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    return bytes[0] == 10 ||
        bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
        bytes[0] == 192 && bytes[1] == 168 ||
        bytes[0] == 169 && bytes[1] == 254 ||
        allowLoopback && bytes[0] == 127;
  }
  if (bytes.length != 16) return false;
  final mapped =
      bytes.take(10).every((b) => b == 0) &&
      bytes[10] == 255 &&
      bytes[11] == 255;
  if (mapped && allowLoopback && bytes[12] == 127) return true;
  return !mapped &&
      ((bytes[0] & 0xfe) == 0xfc ||
          bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 ||
          allowLoopback &&
              bytes.take(15).every((b) => b == 0) &&
              bytes[15] == 1);
}

/// Persistent `/p2p/v1/*` endpoint. Objects are read strictly from index grants.
final class LanMeshHttpServer {
  LanMeshHttpServer({
    required this.actorId,
    required this.actorName,
    required List<int> groupSecret,
    required this.onIndex,
    required this.isCurrent,
    this.allowLoopback = false,
    this.onPeerAuthenticated,
    this.replica,
    this.onNotify,
  }) : _secret = Uint8List.fromList(groupSecret),
       _sessions = MeshSessionServer(
         actorId: actorId,
         name: actorName,
         secret: Uint8List.fromList(groupSecret),
       ) {
    if (_secret.length != 32 || !isMeshId(actorId) || actorName.isEmpty) {
      throw _invalid;
    }
    _expiryTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!_closed) _pruneSessions();
    });
  }
  final String actorId, actorName;
  final Future<MeshSnapshot> Function(Set<MeshModule> modules) onIndex;
  final bool Function() isCurrent;
  final bool allowLoopback;
  final void Function(String actorId, String peerName, InternetAddress address)?
  onPeerAuthenticated;
  final LanMeshReplicaStore? replica;
  final void Function(
    String actorId,
    InternetAddress address,
    int port,
    String digest,
  )?
  onNotify;
  final Uint8List _secret;
  final MeshSessionServer _sessions;
  final Map<String, String> _sessionActors = {};
  final Map<String, _PublishedGrant> _grants = {};
  int _grantBytes = 0;
  late final Timer _expiryTimer;
  HttpServer? _listener;
  int _inFlight = 0;
  bool _closed = false;
  static const _maxInFlight = 8;
  static const _maxGrantBytes = 64 * 1024 * 1024;
  int? get port => _listener?.port;

  Future<int> bind(InternetAddress address, {int port = 0}) async {
    if (_closed ||
        _listener != null ||
        !isPrivateMeshAddress(address, allowLoopback: allowLoopback)) {
      throw _invalid;
    }
    final listener = await HttpServer.bind(address, port, shared: false);
    if (_closed) {
      await listener.close(force: true);
      throw _invalid;
    }
    _listener = listener..idleTimeout = _timeout;
    listener.listen((request) {
      unawaited(tryHandle(request));
    }, onError: (Object _) {});
    return listener.port;
  }

  /// Delegation seam for the existing SyncServer HTTP listener.
  Future<bool> tryHandle(HttpRequest request) async {
    final path = request.uri.path;
    if (!path.startsWith(_root)) return false;
    final remote = request.connectionInfo?.remoteAddress;
    if (_closed ||
        !isCurrent() ||
        remote == null ||
        !isPrivateMeshAddress(remote, allowLoopback: allowLoopback) ||
        _inFlight >= _maxInFlight) {
      await _reject(request);
      return true;
    }
    _inFlight++;
    try {
      _pruneSessions();
      if (request.uri.toString() != path ||
          request.headers.chunkedTransferEncoding ||
          request.headers.value(HttpHeaders.contentEncodingHeader) != null) {
        throw _invalid;
      }
      final data = await _reply(request, path).timeout(_timeout);
      if (_closed || !isCurrent()) throw _invalid;
      final response = request.response;
      response.statusCode = HttpStatus.ok;
      response.headers.set(HttpHeaders.contentTypeHeader, _mime);
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.contentLength = data.length;
      response.add(data);
      await response.close().timeout(_timeout);
    } catch (error) {
      await _reject(request);
    } finally {
      _inFlight--;
    }
    return true;
  }

  Future<void> _reject(HttpRequest request) async {
    try {
      request.response.statusCode = _closed
          ? HttpStatus.serviceUnavailable
          : HttpStatus.notFound;
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      request.response.contentLength = 0;
      await request.response.close();
    } catch (_) {}
  }

  Future<Uint8List> _reply(HttpRequest request, String path) async {
    final headers = request.headers;
    final ip = request.connectionInfo!.remoteAddress.address;
    final String context;
    final Uint8List payload;
    final range = headers.value(HttpHeaders.rangeHeader);
    if (path == _object) {
      final auth = headers.value(_authHeader);
      if (request.method != 'GET' ||
          request.contentLength > 0 ||
          range == null ||
          range.length > 32 ||
          auth == null ||
          auth.length > _control) {
        throw _invalid;
      }
      try {
        payload = base64Url.decode(auth);
      } on FormatException {
        throw _invalid;
      }
      context = 'GET $path $range';
    } else {
      if (request.method != 'POST' ||
          !const {_hello, _index, _notify}.contains(path) ||
          headers.value(HttpHeaders.contentTypeHeader) != _mime) {
        throw _invalid;
      }
      payload = await _read(
        request,
        request.contentLength,
        path == _hello ? _maxHello : _control,
      );
      if (_closed || !isCurrent()) throw _invalid;
      if (path == _hello) {
        final peer = _sessions.helloPeer(payload);
        final reply = _sessions.hello(ip, payload);
        _sessionActors[peer.sessionId] = peer.actorId;
        try {
          onPeerAuthenticated?.call(
            peer.actorId,
            peer.name,
            request.connectionInfo!.remoteAddress,
          );
        } catch (_) {}
        return reply;
      }
      context = 'POST $path';
    }
    final id = headers.value(_sessionHeader) ?? '';
    final seq = int.tryParse(headers.value(_seqHeader) ?? '');
    if (seq == null) throw _invalid;
    MeshFrame? frame;
    try {
      frame = _sessions.open(ip, MeshPacket(id, seq, payload), context);
      final actor = _sessionActors[id];
      if (actor == null || actor != frame.peerId) throw _invalid;
      final Uint8List response;
      if (path == _index) {
        final modules = MeshCodec.readFullModules(frame.plaintext);
        if (modules.isEmpty) throw _invalid;
        final snapshot = await onIndex(modules);
        response = _select(id, snapshot, modules);
      } else if (path == _object) {
        response = await _slice(id, range!, frame.plaintext);
      } else {
        final message = frame.plaintext;
        if (message.length != 66) throw _invalid;
        final digest = ascii.decode(message.sublist(2));
        if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) throw _invalid;
        final port = ByteData.sublistView(message).getUint16(0);
        if (port == 0) throw _invalid;
        onNotify?.call(
          actor,
          request.connectionInfo!.remoteAddress,
          port,
          digest,
        );
        response = Uint8List(0);
      }
      return _sessions.respond(frame, response);
    } catch (_) {
      if (frame != null) {
        _sessions.discard(frame);
      }
      _releaseSession(id);
      rethrow;
    }
  }

  Uint8List _select(
    String sessionId,
    MeshSnapshot snapshot,
    Set<MeshModule> requested,
  ) {
    if (snapshot.index.actorId != actorId) throw _invalid;
    final modules = snapshot.index.modules.intersection(requested);
    if (modules.isEmpty) throw _invalid;
    final entries = {
      for (final row in snapshot.index.entries.entries)
        if (MeshCodec.entryEnabled(row.key, row.value.module, modules))
          row.key: row.value,
    };
    // Grants are built below only after each object is hash-verified.
    final encoded = MeshCodec.encode(
      MeshIndex(
        actorId: actorId,
        sequence: snapshot.index.sequence,
        modules: modules,
        entries: entries,
        historyDeletes: modules.contains(MeshModule.history)
            ? snapshot.index.historyDeletes
            : const {},
      ),
    );
    final grants = <String, MeshObjectGrant>{};
    final pins = <MeshObjectPin>[];
    var memoryBytes = 0;
    try {
      for (final row in entries.entries) {
        for (final version in row.value.versions) {
          if (version.inline != null || version.deleted) continue;
          final hash = version.hash!;
          final object = meshPortableObjectId(
            row.key,
            row.value.module,
            version.id,
            hash,
          );
          final bytes =
              snapshot.objects[version.id] ?? snapshot.objects[object];
          if (version.file) {
            final store = replica;
            if (store == null) throw _invalid;
            final pin = store.pinObject(
              index: snapshot.index,
              objectId: object,
            );
            pins.add(pin);
            grants[object] = MeshObjectGrant(
              index: snapshot.index,
              objectId: object,
              bytes: null,
              size: version.size,
              sha256: hash,
              pin: pin,
            );
          } else {
            if (bytes == null ||
                bytes.length != version.size ||
                !listEquals(sha256.convert(bytes).bytes, hash)) {
              throw _invalid;
            }
            memoryBytes += bytes.length;
            grants[object] = MeshObjectGrant(
              index: snapshot.index,
              objectId: object,
              bytes: bytes,
              size: version.size,
              sha256: hash,
            );
          }
        }
      }
      final oldBytes = _grants[sessionId]?.memoryBytes ?? 0;
      if (memoryBytes > _maxGrantBytes - (_grantBytes - oldBytes)) {
        throw _invalid;
      }
      _releaseGrant(sessionId);
      _grantBytes += memoryBytes;
      _grants[sessionId] = _PublishedGrant(grants, pins, memoryBytes);
      return encoded;
    } catch (_) {
      for (final pin in pins) {
        pin.release();
      }
      rethrow;
    }
  }

  Future<Uint8List> _slice(
    String sessionId,
    String range,
    Uint8List payload,
  ) async {
    if (payload.length != 48) throw _invalid;
    final view = ByteData.sublistView(payload);
    final offset = view.getInt64(0), count = view.getInt32(8);
    final object = ascii.decode(payload.sublist(12));
    final grant = _grants[sessionId]?.objects[object];
    if (grant == null ||
        offset < 0 ||
        count <= 0 ||
        count > _chunk ||
        offset > grant.size - count ||
        range != 'bytes=$offset-${offset + count - 1}') {
      throw _invalid;
    }
    final bytes = grant.bytes;
    final result = bytes != null
        ? Uint8List.sublistView(bytes, offset, offset + count)
        : await replica!.readObjectRange(
            index: grant.index,
            objectId: grant.objectId,
            offset: offset,
            length: count,
          );
    if (offset + count == grant.size) {
      _grants[sessionId]?.objects.remove(object);
      grant.pin?.release();
      final published = _grants[sessionId];
      if (grant.bytes != null && published != null) {
        _grantBytes -= grant.size;
        published.memoryBytes -= grant.size;
      }
    }
    return result;
  }

  void _pruneSessions() {
    final active = _sessions.activeSessionIds;
    for (final id in _sessionActors.keys.toList()) {
      if (!active.contains(id)) _releaseSession(id);
    }
  }

  void _releaseSession(String id) {
    _sessionActors.remove(id);
    _releaseGrant(id);
  }

  void _releaseGrant(String id) {
    final grant = _grants.remove(id);
    if (grant == null) return;
    _grantBytes -= grant.memoryBytes;
    for (final pin in grant.pins) {
      pin.release();
    }
    grant.pins.clear();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _expiryTimer.cancel();
    _sessions.close();
    for (final id in _sessionActors.keys.toList()) {
      _releaseSession(id);
    }
    _grants.clear();
    _grantBytes = 0;
    _sessionActors.clear();
    await _listener?.close(force: true);
    _secret.fillRange(0, _secret.length, 0);
  }
}

final class MeshObjectGrant {
  const MeshObjectGrant({
    required this.index,
    required this.objectId,
    required this.bytes,
    required this.size,
    required this.sha256,
    this.pin,
  });
  final MeshIndex index;
  final String objectId;
  final Uint8List? bytes;
  final int size;
  final List<int> sha256;
  final MeshObjectPin? pin;
}

final class _PublishedGrant {
  _PublishedGrant(this.objects, this.pins, this.memoryBytes);
  final Map<String, MeshObjectGrant> objects;
  final List<MeshObjectPin> pins;
  int memoryBytes;
}

Future<Uint8List> _read(Stream<List<int>> input, int length, int limit) async {
  if (length < 1 || length > limit) throw _invalid;
  final result = BytesBuilder(copy: false);
  await for (final part in input) {
    if (result.length + part.length > length) throw _invalid;
    result.add(part);
  }
  if (result.length != length) throw _invalid;
  return result.takeBytes();
}
