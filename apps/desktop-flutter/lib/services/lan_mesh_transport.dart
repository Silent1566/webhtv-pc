import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;

import '../core/lan_mesh.dart';
import '../core/lan_mesh_codec.dart';
import '../core/lan_mesh_session.dart';
import 'sync_server.dart' show isLanOrLoopback;

const _root = '/p2p/v1/';
const _hello = '${_root}hello', _index = '${_root}index';
const _object = '${_root}object', _notify = '${_root}notify';
const _mime = 'application/octet-stream';
const _session = 'x-mesh-session',
    _seq = 'x-mesh-seq',
    _auth = 'x-mesh-request';
const _chunk = 1024 * 1024, _control = 1024, _maxHello = 8192;
const _invalid = MeshException('安卓网格数据无效或设备不匹配');
const _cancelled = MeshException('本次网格同步已取消');
const _timeout = Duration(seconds: 12);

InternetAddress _address(String host, int port) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null ||
      host.contains('%') ||
      !isLanOrLoopback(ip) ||
      port <= 0 ||
      port > 65535) {
    throw const MeshException('请填写局域网 IP 和有效端口');
  }
  return ip;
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

class _Direct extends HttpOverrides {}

/// One pull and (optionally) one short reverse-pull window. No discovery,
/// credentials on disk, proxy, redirects, cleartext records or permanent ports.
class MeshTransport {
  MeshTransport({
    required String host,
    required this.port,
    required this.actorId,
    required Uint8List secret,
    required this.isCurrent,
  }) : peer = _address(host, port),
       _key = Uint8List.fromList(secret) {
    if (secret.length != 32 || !isMeshId(actorId)) throw _invalid;
    _client = HttpOverrides.runWithHttpOverrides(() => HttpClient(), _Direct())
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = (uri, proxyHost, proxyPort) async {
        _check();
        if (proxyHost != null ||
            proxyPort != null ||
            uri.port != port ||
            InternetAddress.tryParse(uri.host) != peer) {
          throw _invalid;
        }
        final task = await Socket.startConnect(peer, port);
        if (_closed || !isCurrent()) {
          task.cancel();
          throw _cancelled;
        }
        _connecting = task;
        final socket = task.socket.then((value) {
          _connecting = null;
          if (_closed || !isCurrent() || value.remoteAddress != peer) {
            value.destroy();
            throw _cancelled;
          }
          _local = value.address;
          return value;
        });
        return ConnectionTask.fromSocket(socket, task.cancel);
      }
      ..autoUncompress = false
      ..connectionTimeout = _timeout
      ..idleTimeout = _timeout;
  }
  final InternetAddress peer;
  final int port;
  final String actorId;
  final bool Function() isCurrent;
  final Uint8List _key;
  late final HttpClient _client;
  MeshClientSession? _channel;
  InternetAddress? _local;
  ConnectionTask<Socket>? _connecting;
  MeshPublication? _publication;
  Set<MeshModule> _common = const {};
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _connecting?.cancel();
    _client.close(force: true);
    _channel?.close();
    _key.fillRange(0, _key.length, 0);
    unawaited(_publication?.close());
  }

  void _check() {
    if (_closed || !isCurrent()) throw _cancelled;
  }

  Future<Uint8List> _exchange(
    String path,
    Uint8List data,
    int limit, {
    MeshPacket? packet,
    String? range,
  }) async {
    _check();
    final uri = Uri(scheme: 'http', host: peer.address, port: port, path: path);
    final request = await _client.openUrl(range == null ? 'POST' : 'GET', uri);
    _check();
    request.followRedirects = false;
    final headers = request.headers;
    headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    if (packet != null) {
      headers.set(_session, packet.sessionId);
      headers.set(_seq, packet.sequence);
    }
    if (range == null) {
      request.contentLength = data.length;
      headers.set(HttpHeaders.contentTypeHeader, _mime);
      request.add(data);
    } else {
      headers.set(HttpHeaders.rangeHeader, range);
      headers.set(_auth, base64Url.encode(data).replaceAll('=', ''));
    }
    final response = await request.close();
    _check();
    if (response.statusCode == 409) {
      throw const MeshException('对端正忙，稍后重试');
    }
    if (response.statusCode != 200 ||
        response.headers.value(HttpHeaders.contentTypeHeader) != _mime) {
      throw const MeshException('未能连接安卓网格，请核对地址、端口和邀请密钥');
    }
    return _read(response, response.contentLength, limit);
  }

  Future<Uint8List> _send(
    String path,
    Uint8List data,
    int limit, {
    String? range,
  }) async {
    _check();
    final context = range == null ? 'POST $path' : 'GET $path $range';
    final session = _channel!;
    final request = session.packet(context, data);
    final bytes = await _exchange(
      path,
      request.payload,
      limit,
      packet: request,
      range: range,
    ).timeout(_timeout);
    _check();
    return session.response(request, context, bytes);
  }

  Future<MeshSnapshot> pull(Set<MeshModule> modules) async {
    if (modules.isEmpty || _channel != null) throw _invalid;
    try {
      return await _pull(Set.unmodifiable(modules))
          .timeout(const Duration(seconds: 60));
    } on MeshException {
      close();
      rethrow;
    } catch (_) {
      _check();
      close();
      throw const MeshException('无法读取网格数据，请检查局域网连接和共享组');
    }
  }

  Future<MeshSnapshot> _pull(Set<MeshModule> modules) async {
    _check();
    final hello = MeshClientHandshake(
      actorId: actorId,
      name: 'WebHTV PC',
      secret: _key,
    );
    try {
      final reply = await _exchange(
        _hello,
        hello.request(),
        _maxHello,
      ).timeout(_timeout);
      _check();
      _channel = hello.accept(reply);
    } finally {
      hello.close();
    }
    final id = _channel!.peerId;
    if (!isMeshId(id) || id == actorId) throw _invalid;
    final index = MeshCodec.decodeFull(
      await _send(_index, MeshCodec.modules(modules), 16 * _chunk),
    );
    if (index.actorId != id ||
        index.modules.isEmpty ||
        !modules.containsAll(index.modules)) {
      throw _invalid;
    }
    _common = Set.unmodifiable(index.modules);
    final objects = <String, Uint8List>{};
    var total = 0;
    for (final row in index.entries.entries) {
      final entry = row.value;
      if (!MeshCodec.entryEnabled(row.key, entry.module, _common)) {
        throw _invalid;
      }
      for (final v in entry.versions) {
        if (v.deleted) continue;
        if (v.size < 0 ||
            v.size > 8 * _chunk ||
            (total += v.size) > 32 * _chunk) {
          throw const MeshException('所选记录超过单次网格同步的大小上限');
        }
        final data = v.inline ?? await _download(row.key, entry.module, v);
        if (data.length != v.size ||
            !listEquals(sha256.convert(data).bytes, v.hash)) {
          throw _invalid;
        }
        objects[v.id] = data;
      }
    }
    _check();
    return MeshSnapshot(index, objects);
  }

  Future<Uint8List> _download(
    String key,
    MeshModule module,
    MeshVersion v,
  ) async {
    final data = Uint8List(v.size);
    for (var offset = 0; offset < v.size; offset += _chunk) {
      final count = min(_chunk, v.size - offset);
      final descriptor = ByteData(48)
        ..setUint64(0, offset)
        ..setUint32(8, count);
      final payload = descriptor.buffer.asUint8List()
        ..setRange(
          12,
          48,
          ascii.encode(meshPortableObjectId(key, module, v.id, v.hash!)),
        );
      final bytes = await _send(
        _object,
        payload,
        _chunk + _control,
        range: 'bytes=$offset-${offset + count - 1}',
      );
      if (bytes.length != count) throw _invalid;
      data.setRange(offset, offset + count, bytes);
    }
    return data;
  }

  /// Notify the authenticated peer of a short-lived reverse-pull listener.
  Future<void> notify(int callbackPort, String digest) async {
    _check();
    if (_channel == null ||
        callbackPort <= 0 ||
        callbackPort > 65535 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw _invalid;
    }
    final payload =
        (ByteData(66)..setUint16(0, callbackPort)).buffer.asUint8List()
          ..setRange(2, 66, ascii.encode(digest));
    try {
      if ((await _send(_notify, payload, _control)).isNotEmpty) throw _invalid;
    } on MeshException {
      close();
      rethrow;
    }
  }

  /// Acknowledgement only means that Android received the notification. Wait
  /// for its authenticated callback instead of claiming a successful import.
  Future<bool> offer(MeshSnapshot snapshot) async {
    _check();
    final local = _local;
    final index = snapshot.index;
    if (local == null ||
        !isLanOrLoopback(local) ||
        index.actorId != actorId ||
        index.modules.isEmpty ||
        !_common.containsAll(index.modules)) {
      return false;
    }
    final server = _publication = MeshPublication(
      actorId: actorId,
      secret: _key,
      peerAddress: peer,
      expectedId: _channel!.peerId,
      snapshot: snapshot,
      isCurrent: isCurrent,
    );
    try {
      final port = await server.start(local);
      _check();
      final payload = (ByteData(66)..setUint16(0, port)).buffer.asUint8List()
        ..setRange(2, 66, ascii.encode(MeshCodec.digest(index)));
      if ((await _send(_notify, payload, _control)).isNotEmpty) throw _invalid;
      await server.finished.timeout(
        const Duration(seconds: 18),
        onTimeout: () {},
      );
      return server.indexRead;
    } finally {
      await server.close();
      _publication = null;
    }
  }
}

/// Ephemeral callback on the interface used by the outgoing connection.
/// Objects are never selectable by path: grants belong to one authenticated
/// index request from the selected Android actor and address.
class MeshPublication {
  MeshPublication({
    required this.actorId,
    required Uint8List secret,
    required this.peerAddress,
    required this.expectedId,
    required this.snapshot,
    required this.isCurrent,
    this.onNotify,
  }) : _sessions = MeshSessionServer(
         actorId: actorId,
         name: 'WebHTV PC',
         secret: secret,
       );
  final String actorId, expectedId;
  final InternetAddress peerAddress;
  final MeshSnapshot snapshot;
  final bool Function() isCurrent;
  @visibleForTesting
  final Future<void> Function(int port)? onNotify;
  final MeshSessionServer _sessions;
  final _finished = Completer<void>();
  final Map<String, int> _grants = {};
  final Set<String> _pending = {};
  String? _grantSession;
  HttpServer? _listener;
  bool _closed = false, _busy = false;
  bool indexRead = false;
  Future<void> get finished => _finished.future;
  Future<bool> get fetched async {
    await finished;
    return indexRead;
  }

  Future<int> start(InternetAddress bind) async {
    if (_closed ||
        _listener != null ||
        !isLanOrLoopback(bind) ||
        !isCurrent() ||
        !isMeshId(expectedId) ||
        expectedId == actorId ||
        snapshot.index.actorId != actorId) {
      throw _invalid;
    }
    final listener = await HttpServer.bind(bind, 0);
    if (_closed || !isCurrent()) {
      await listener.close(force: true);
      throw _cancelled;
    }
    _listener = listener..idleTimeout = _timeout;
    listener.listen(
      _handle,
      onError: (Object _) {
        unawaited(close());
      },
    );
    return listener.port;
  }

  Future<void> _handle(HttpRequest request) async {
    if (_busy ||
        _closed ||
        request.connectionInfo?.remoteAddress != peerAddress) {
      await _reject(request);
      return;
    }
    _busy = true;
    try {
      final path = request.uri.path;
      if (!isCurrent() ||
          request.uri.toString() != path ||
          request.headers.chunkedTransferEncoding ||
          request.headers.value(HttpHeaders.contentEncodingHeader) != null) {
        throw _invalid;
      }
      final bytes = await _reply(request, path).timeout(_timeout);
      if (_closed || !isCurrent()) throw _cancelled;
      final response = request.response;
      response.headers.set(HttpHeaders.contentTypeHeader, _mime);
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.contentLength = bytes.length;
      response.add(bytes);
      await response.close().timeout(_timeout);
      if (path == _index) indexRead = true;
      if (indexRead && _pending.isEmpty && !_finished.isCompleted) {
        _finished.complete();
      }
    } catch (_) {
      await _reject(request);
    } finally {
      _busy = false;
    }
  }

  Future<void> _reject(HttpRequest request) async {
    try {
      request.response.statusCode = HttpStatus.notFound;
      request.response.contentLength = 0;
      await request.response.close();
    } catch (_) {
      /* Disconnected or listener cancelled. */
    }
  }

  Future<Uint8List> _reply(HttpRequest request, String path) async {
    final headers = request.headers;
    final ip = peerAddress.address;
    final String context;
    final Uint8List payload;
    final range = headers.value(HttpHeaders.rangeHeader);
    if (path == _object) {
      final auth = headers.value(_auth);
      if (request.method != 'GET' ||
          request.contentLength > 0 ||
          range == null ||
          range.length > 32 ||
          auth == null ||
          auth.length > _control) {
        throw _invalid;
      }
      payload = base64Url.decode(auth);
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
      if (_closed || !isCurrent()) throw _cancelled;
      if (path == _hello) return _sessions.hello(ip, payload);
      context = 'POST $path';
    }
    final id = headers.value(_session) ?? '';
    final seq = int.tryParse(headers.value(_seq) ?? '');
    if (seq == null) throw _invalid;
    final frame = _sessions.open(ip, MeshPacket(id, seq, payload), context);
    if (frame.peerId != expectedId) throw _invalid;
    final message = frame.plaintext;
    final Uint8List data;
    if (path == _index) {
      data = _select(id, MeshCodec.readFullModules(message));
    } else if (path == _object) {
      data = _slice(id, range!, message);
    } else {
      if (message.length != 66 ||
          !RegExp(r'^[a-f0-9]{64}$')
              .hasMatch(ascii.decode(message.sublist(2)))) {
        throw _invalid;
      }
      final port = ByteData.sublistView(message).getUint16(0);
      if (port == 0) throw _invalid;
      // Only the offline test peer follows notices. PC never auto-connects.
      await onNotify?.call(port);
      data = Uint8List(0);
    }
    return _sessions.respond(frame, data);
  }

  Uint8List _select(String id, Set<MeshModule> requested) {
    final index = snapshot.index;
    final modules = index.modules.intersection(requested);
    if (modules.isEmpty) throw _invalid;
    final entries = {
      for (final row in index.entries.entries)
        if (MeshCodec.entryEnabled(row.key, row.value.module, modules))
          row.key: row.value,
    };
    final encoded = MeshCodec.encode(
      MeshIndex(
        actorId: actorId,
        sequence: index.sequence,
        modules: modules,
        entries: entries,
        historyDeletes: modules.contains(MeshModule.history)
            ? index.historyDeletes
            : const {},
      ),
    );
    _grants.clear();
    _pending.clear();
    for (final row in entries.entries) {
      final entry = row.value;
      for (final v in entry.versions) {
        if (v.inline != null || v.deleted) continue;
        final object = meshPortableObjectId(
          row.key,
          entry.module,
          v.id,
          v.hash!,
        );
        final bytes = snapshot.objects[v.id] ?? snapshot.objects[object];
        if (bytes == null ||
            bytes.length != v.size ||
            !listEquals(sha256.convert(bytes).bytes, v.hash)) {
          throw _invalid;
        }
        _grants[object] = v.size;
        _pending.add(object);
      }
    }
    _grantSession = id;
    return encoded;
  }

  Uint8List _slice(String id, String range, Uint8List payload) {
    if (id != _grantSession || payload.length != 48) throw _invalid;
    final request = ByteData.sublistView(payload);
    final offset = request.getInt64(0), count = request.getInt32(8);
    final object = ascii.decode(payload.sublist(12));
    final size = _grants[object];
    if (size == null ||
        offset < 0 ||
        count <= 0 ||
        count > _chunk ||
        offset > size - count ||
        range != 'bytes=$offset-${offset + count - 1}') {
      throw _invalid;
    }
    if (offset + count == size) _pending.remove(object);
    return Uint8List.sublistView(
      snapshot.objects[_versionIdForObject(object)]!,
      offset,
      offset + count,
    );
  }

  String _versionIdForObject(String object) {
    for (final row in snapshot.index.entries.entries) {
      for (final version in row.value.versions) {
        if (!version.deleted &&
            version.hash != null &&
            meshPortableObjectId(
                  row.key,
                  row.value.module,
                  version.id,
                  version.hash!,
                ) ==
                object) {
          return version.id;
        }
      }
    }
    throw _invalid;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _sessions.close();
    if (!_finished.isCompleted) _finished.complete();
    await _listener?.close(force: true);
  }
}
