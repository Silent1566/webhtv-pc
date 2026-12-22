import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/lan_mesh_transport.dart';
import 'package:webhtv_pc/services/lan_mesh_worker.dart';

const _actor = '65527df0-15a1-4396-887e-4ab800000001';
const _peer = '65527df0-15a1-4396-887e-4ab800000002';
Uint8List _key() => Uint8List.fromList(List.generate(32, (i) => i + 10));

MeshSnapshot _snapshot(String actor) {
  final data = Uint8List.fromList(utf8.encode('本次手动记录'));
  final hash = Uint8List.fromList(sha256.convert(data).bytes);
  final key = 'db/keep/${sha256.convert(utf8.encode('keep'))}';
  final id = meshOperationId(actor, key, hash, 9);
  return MeshSnapshot(
    MeshIndex(
      actorId: actor,
      sequence: 1,
      modules: {MeshModule.keep},
      entries: {
        key: MeshEntry(
          MeshModule.keep,
          MeshVersion(
            id: id,
            clock: {actor: 1},
            modifiedAt: 9,
            size: data.length,
            hash: hash,
            inline: data,
          ),
        ),
      },
    ),
    {id: data},
  );
}

void main() {
  test('background transport completes a pull and reverse publication with copied key', () async {
    final outgoing = Completer<MeshSnapshot>();
    final server = MeshPublication(
      actorId: _peer,
      secret: _key(),
      peerAddress: InternetAddress.loopbackIPv4,
      expectedId: _actor,
      snapshot: _snapshot(_peer),
      isCurrent: () => true,
      onNotify: (port) async {
        final callback = MeshTransport(
          host: '127.0.0.1',
          port: port,
          actorId: _peer,
          secret: _key(),
          isCurrent: () => true,
        );
        try {
          outgoing.complete(await callback.pull({MeshModule.keep}));
        } finally {
          callback.close();
        }
      },
    );
    addTearDown(server.close);
    final key = _key();
    final worker = MeshTransportWorker(
      host: '127.0.0.1',
      port: await server.start(InternetAddress.loopbackIPv4),
      actorId: _actor,
      secret: key,
      isCurrent: () => true,
    );
    addTearDown(worker.close);
    key.fillRange(0, key.length, 0);
    final snapshot = await worker.pull({MeshModule.keep});
    expect(snapshot.index.actorId, _peer);
    expect(
      snapshot.objects.values.single,
      orderedEquals(_snapshot(_peer).objects.values.single),
    );
    expect(await worker.offer(_snapshot(_actor)), isTrue);
    expect((await outgoing.future).index.actorId, _actor);
  });

  test('cancel kills the worker and rejects a pending pull without late completion', () async {
    final received = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((_) {
      if (!received.isCompleted) received.complete();
    });
    final worker = MeshTransportWorker(
      host: '127.0.0.1',
      port: server.port,
      actorId: _actor,
      secret: _key(),
      isCurrent: () => true,
    );
    addTearDown(worker.close);
    final pending = worker.pull({MeshModule.keep});
    final failed = expectLater(pending, throwsA(isA<MeshException>()));
    await received.future;
    worker.close();
    await failed;
    await expectLater(
      worker.pull({MeshModule.keep}),
      throwsA(isA<MeshException>()),
    );
  });

  test('worker sends an authenticated notify after pull', () async {
    final notified = Completer<int>();
    final snapshot = MeshSnapshot(
      MeshIndex(
        actorId: _peer,
        sequence: 0,
        modules: {MeshModule.keep},
        entries: const {},
      ),
      const {},
    );
    final server = MeshPublication(
      actorId: _peer,
      secret: _key(),
      peerAddress: InternetAddress.loopbackIPv4,
      expectedId: _actor,
      snapshot: snapshot,
      isCurrent: () => true,
      onNotify: (port) async {
        if (!notified.isCompleted) notified.complete(port);
      },
    );
    final port = await server.start(InternetAddress.loopbackIPv4);
    addTearDown(server.close);
    final worker = MeshTransportWorker(
      host: '127.0.0.1',
      port: port,
      actorId: _actor,
      secret: _key(),
      isCurrent: () => true,
    );
    addTearDown(worker.close);
    await worker.pull({MeshModule.keep});
    const digest =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    await worker.notify(9123, digest);
    expect(await notified.future, 9123);
  });
}
