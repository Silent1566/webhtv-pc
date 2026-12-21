import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/lan_mesh_transport.dart';

const _host = '127.0.0.1';
const _actor = '65527df0-15a1-4396-887e-4ab800000001';
const _peer = '65527df0-15a1-4396-887e-4ab800000002';
final _key = Uint8List.fromList(List.generate(32, (i) => i + 10));
String _id(String prefix) => '$prefix/${sha256.convert(utf8.encode(prefix))}';

MeshSnapshot _snapshot(String actor, {bool inline = true, bool both = false}) {
  final data = inline
      ? Uint8List.fromList(utf8.encode('手动互通'))
      : Uint8List(1024 * 1024 + 15);
  final hash = Uint8List.fromList(sha256.convert(data).bytes);
  final objects = <String, Uint8List>{};
  final modules = {MeshModule.history, if (both) MeshModule.keep};
  final entries = <String, MeshEntry>{};
  for (final module in modules) {
    final key = _id('db/${module.name}');
    final id = meshOperationId(actor, key, hash, 9);
    objects[id] = data;
    entries[key] = MeshEntry(
      module,
      MeshVersion(
        id: id,
        clock: {actor: 1},
        modifiedAt: 9,
        size: data.length,
        hash: hash,
        inline: inline ? data : null,
      ),
    );
  }
  return MeshSnapshot(
    MeshIndex(actorId: actor, sequence: 1, modules: modules, entries: entries),
    objects,
  );
}

void main() {
  test('manual exchange rejects public and invalid targets before opening a socket', () async {
    for (final host in [
      'example.org',
      '8.8.8.8',
      '0.0.0.0',
      '192.168.0.1/path',
      '::',
    ]) {
      expect(
        () => MeshTransport(
          host: host,
          port: 9999,
          actorId: _actor,
          secret: _key,
          isCurrent: () => true,
        ),
        throwsA(isA<MeshException>()),
      );
    }
  });

  test('temporary listener serves only negotiated modules and verified object ranges', () async {
    final snapshot = _snapshot(_peer, both: true, inline: false);
    final listener = MeshPublication(
      actorId: _peer,
      secret: _key,
      peerAddress: InternetAddress.loopbackIPv4,
      expectedId: _actor,
      snapshot: snapshot,
      isCurrent: () => true,
    );
    final port = await listener.start(InternetAddress.loopbackIPv4);
    addTearDown(listener.close);
    final client = MeshTransport(
      host: _host,
      port: port,
      actorId: _actor,
      secret: _key,
      isCurrent: () => true,
    );
    addTearDown(client.close);
    final read = await client.pull({MeshModule.history});
    expect(read.index.actorId, _peer);
    expect(read.index.modules, {MeshModule.history});
    expect(read.index.entries.keys, [_id('db/history')]);
    expect(
      read.objects.values.single,
      orderedEquals(snapshot.objects.values.first),
    );
    expect(await listener.fetched, isTrue);
  });

  test(
    'a late callback or an unrelated peer cannot receive local data',
    () async {
      var current = true;
      final listener = MeshPublication(
        actorId: _peer,
        secret: _key,
        peerAddress: InternetAddress.loopbackIPv4,
        expectedId: _actor,
        snapshot: _snapshot(_peer),
        isCurrent: () => current,
      );
      final port = await listener.start(InternetAddress.loopbackIPv4);
      addTearDown(listener.close);
      final other = MeshTransport(
        host: _host,
        port: port,
        actorId: newMeshId(),
        secret: _key,
        isCurrent: () => true,
      );
      addTearDown(other.close);
      await expectLater(
        other.pull({MeshModule.history}),
        throwsA(isA<MeshException>()),
      );
      current = false;
      final client = MeshTransport(
        host: _host,
        port: port,
        actorId: _actor,
        secret: _key,
        isCurrent: () => true,
      );
      addTearDown(client.close);
      await expectLater(
        client.pull({MeshModule.history}),
        throwsA(isA<MeshException>()),
      );
      await listener.close();
      expect(await listener.fetched, isFalse);
    },
  );

  test(
    'notify triggers a verified reverse pull, with no long-lived listener',
    () async {
      final record = _snapshot(_actor);
      final received = Completer<MeshSnapshot>();
      final listener = MeshPublication(
        actorId: _peer,
        secret: _key,
        peerAddress: InternetAddress.loopbackIPv4,
        expectedId: _actor,
        snapshot: _snapshot(_peer),
        isCurrent: () => true,
        onNotify: (port) async {
          final c = MeshTransport(
            host: _host,
            port: port,
            actorId: _peer,
            secret: _key,
            isCurrent: () => true,
          );
          try {
            received.complete(await c.pull({MeshModule.history}));
          } finally {
            c.close();
          }
        },
      );
      final port = await listener.start(InternetAddress.loopbackIPv4);
      addTearDown(listener.close);
      final client = MeshTransport(
        host: _host,
        port: port,
        actorId: _actor,
        secret: _key,
        isCurrent: () => true,
      );
      addTearDown(client.close);
      await client.pull({MeshModule.history});
      expect(await client.offer(record), isTrue);
      expect(
        (await received.future).objects.values.single,
        orderedEquals(record.objects.values.single),
      );
    },
  );

  test('cancellation closes an in-flight request; no redirects', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final gate = Completer<void>();
    var requests = 0;
    server.listen((req) async {
      requests++;
      if (requests == 1) {
        req.response.statusCode = 307;
        req.response.headers.set(HttpHeaders.locationHeader, '/unused');
        await req.response.close();
      } else if (!gate.isCompleted) {
        gate.complete();
      }
    });
    MeshTransport connect() => MeshTransport(
      host: _host,
      port: server.port,
      actorId: _actor,
      secret: _key,
      isCurrent: () => true,
    );
    final first = connect();
    addTearDown(first.close);
    await expectLater(
      first.pull({MeshModule.history}),
      throwsA(isA<MeshException>()),
    );
    expect(requests, 1);
    final next = connect();
    final done = expectLater(
      next.pull({MeshModule.history}),
      throwsA(isA<MeshException>()),
    );
    await gate.future;
    next.close();
    await done;
  });
}
