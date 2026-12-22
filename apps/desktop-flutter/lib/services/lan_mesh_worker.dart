import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../core/lan_mesh.dart';
import 'lan_mesh_transport.dart';

const _cancelled = MeshException('本次网格同步已取消');
const _failed = MeshException('无法完成网格通信，请检查局域网连接和共享组');

/// Keeps bounded but CPU-heavy session framing off the Flutter UI isolate.
/// No database, AppState, platform channel or user paths cross this boundary.
class MeshTransportWorker {
  MeshTransportWorker({
    required this.host,
    required this.port,
    required this.actorId,
    required Uint8List secret,
    required this.isCurrent,
  }) : _key = Uint8List.fromList(secret);

  final String host, actorId;
  final int port;
  final bool Function() isCurrent;
  final Uint8List _key;
  final Map<int, Completer<Object?>> _pending = {};
  Isolate? _worker;
  ReceivePort? _events;
  SendPort? _commands;
  Completer<void>? _ready;
  Future<void>? _starting;
  int _next = 0;
  bool _closed = false;

  void _check() {
    if (_closed || !isCurrent()) {
      close();
      throw _cancelled;
    }
  }

  Future<void> _start() {
    _check();
    return _starting ??= _spawn();
  }

  Future<void> _spawn() async {
    final events = _events = ReceivePort();
    final ready = _ready = Completer<void>();
    // Listen before spawn/await: early VM exits must not become unhandled errors.
    unawaited(ready.future.catchError((Object _) {}));
    events.listen((Object? value) {
      if (_closed) return;
      if (value is SendPort) {
        _commands = value;
        if (!ready.isCompleted) ready.complete();
      } else if (value is List && value.length == 3 && value[0] is int) {
        final pending = _pending.remove(value[0]);
        if (pending == null) return;
        if (value[1] == true) {
          pending.complete(value[2]);
        } else {
          pending.completeError(_failed);
        }
      } else {
        // Exit/error messages may contain private wire bytes. Never surface them.
        close();
      }
    });
    try {
      final worker = await Isolate.spawn<List<Object>>(
        _meshTransportMain,
        [events.sendPort, host, port, actorId, _key],
        onError: events.sendPort,
        onExit: events.sendPort,
        errorsAreFatal: true,
        debugName: 'webhtv-mesh',
      );
      if (_closed) {
        worker.kill(priority: Isolate.immediate);
        throw _cancelled;
      }
      _worker = worker;
      await ready.future.timeout(const Duration(seconds: 5));
      _check();
    } catch (_) {
      close();
      throw _failed;
    } finally {
      _key.fillRange(0, _key.length, 0);
    }
  }

  Future<Object?> _request(String method, Object data) async {
    _check();
    await _start();
    _check();
    final id = ++_next;
    final pending = Completer<Object?>();
    _pending[id] = pending;
    _commands!.send([id, method, data]);
    final result = await pending.future;
    _check();
    return result;
  }

  Future<MeshSnapshot> pull(Set<MeshModule> modules) async {
    final result = await _request('pull', modules);
    if (result is! MeshSnapshot) throw _failed;
    return result;
  }

  Future<bool> offer(MeshSnapshot snapshot) async {
    final result = await _request('offer', snapshot);
    if (result is! bool) throw _failed;
    return result;
  }

  Future<void> notify(int port, String digest) async {
    final result = await _request('notify', [port, digest]);
    if (result != true) throw _failed;
  }

  /// Killing the private isolate interrupts CPU work as well as outstanding I/O.
  void close() {
    if (_closed) return;
    _closed = true;
    _key.fillRange(0, _key.length, 0);
    _worker?.kill(priority: Isolate.immediate);
    _worker = null;
    _events?.close();
    _events = null;
    _commands = null;
    final ready = _ready;
    if (ready != null && !ready.isCompleted) ready.completeError(_cancelled);
    for (final pending in _pending.values) {
      pending.completeError(_cancelled);
    }
    _pending.clear();
  }
}

void _meshTransportMain(List<Object> args) {
  final reply = args[0] as SendPort;
  final secret = args[4] as Uint8List;
  var current = true;
  final transport = MeshTransport(
    host: args[1] as String,
    port: args[2] as int,
    actorId: args[3] as String,
    secret: secret,
    isCurrent: () => current,
  );
  secret.fillRange(0, secret.length, 0);
  final commands = ReceivePort();
  var busy = false;
  commands.listen((Object? value) async {
    if (value is! List || value.length != 3 || value[0] is! int) {
      current = false;
      transport.close();
      commands.close();
      return;
    }
    final id = value[0] as int;
    if (busy) {
      reply.send([id, false, null]);
      return;
    }
    busy = true;
    try {
      final Object result;
      if (value[1] == 'pull') {
        result = await transport.pull(Set<MeshModule>.from(value[2] as Set));
      } else if (value[1] == 'offer') {
        result = await transport.offer(value[2] as MeshSnapshot);
      } else if (value[1] == 'notify') {
        final args = value[2] as List;
        if (args.length != 2 || args[0] is! int || args[1] is! String) {
          throw _failed;
        }
        await transport.notify(args[0] as int, args[1] as String);
        result = true;
      } else {
        throw _failed;
      }
      reply.send([id, true, result]);
    } catch (_) {
      reply.send([id, false, null]);
    } finally {
      busy = false;
    }
  });
  reply.send(commands.sendPort);
}
