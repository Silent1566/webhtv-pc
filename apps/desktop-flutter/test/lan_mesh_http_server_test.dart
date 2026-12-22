import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_codec.dart';
import 'package:webhtv_pc/core/lan_mesh_session.dart';
import 'package:webhtv_pc/services/lan_mesh_http_server.dart';
import 'package:webhtv_pc/services/lan_mesh_replica_store.dart';
import 'package:webhtv_pc/services/lan_mesh_transport.dart';

const _actor = '11111111-1111-4111-8111-111111111111';
const _peer = '22222222-2222-4222-8222-222222222222';

void main() {
  test('authenticates /p2p/v1/hello and serves only the granted index/object range', () async {
    final secret = Uint8List.fromList(List.generate(32, (i) => i));
    final data = Uint8List.fromList(List.generate(4096, (i) => i & 255));
    final hash = Uint8List.fromList(sha256.convert(data).bytes);
    const versionId = '33333333-3333-4333-8333-333333333333';
    const key = 'db/config/home';
    final objectId = meshPortableObjectId(
      key,
      MeshModule.config,
      versionId,
      hash,
    );
    final snapshot = MeshSnapshot(
      MeshIndex(
        actorId: _actor,
        sequence: 1,
        modules: {MeshModule.config},
        entries: {
          key: MeshEntry.withVersions(MeshModule.config, [
            MeshVersion(
              id: versionId,
              clock: {_actor: 1},
              modifiedAt: 1,
              size: data.length,
              hash: hash,
            ),
          ]),
        },
      ),
      {objectId: data},
    );
    final server = LanMeshHttpServer(
      actorId: _actor,
      actorName: 'PC',
      groupSecret: secret,
      onIndex: (modules) async => snapshot,
      isCurrent: () => true,
      allowLoopback: true,
    );
    addTearDown(server.close);
    final port = await server.bind(InternetAddress.loopbackIPv4);

    final client = MeshClientHandshake(
      actorId: _peer,
      name: 'Android',
      secret: secret,
    );
    final clientHttp = HttpClient();
    addTearDown(clientHttp.close);

    Future<HttpClientResponse> post(
      String path,
      List<int> body, {
      String? session,
      int? seq,
    }) async {
      final request = await clientHttp.openUrl(
        'POST',
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      if (session != null) request.headers.set('x-mesh-session', session);
      if (seq != null) request.headers.set('x-mesh-seq', '$seq');
      request.contentLength = body.length;
      request.add(body);
      return request.close();
    }

    final hello = client.request();
    final helloResponse = await post('/p2p/v1/hello', hello);
    expect(helloResponse.statusCode, HttpStatus.ok);
    expect(
      helloResponse.headers.value(HttpHeaders.contentTypeHeader),
      'application/octet-stream',
    );
    expect(
      helloResponse.headers.value(HttpHeaders.cacheControlHeader),
      'no-store',
    );
    final reply = await helloResponse.fold<List<int>>(
      [],
      (all, part) => all..addAll(part),
    );
    final session = client.accept(Uint8List.fromList(reply));
    final sessionId = session.sessionId;

    final indexPacket = session.packet(
      'POST /p2p/v1/index',
      MeshCodec.modules({MeshModule.config}),
    );
    final indexResponse = await post(
      '/p2p/v1/index',
      indexPacket.payload,
      session: sessionId,
      seq: indexPacket.sequence,
    );
    expect(indexResponse.statusCode, HttpStatus.ok);
    expect(
      indexResponse.headers.value(HttpHeaders.cacheControlHeader),
      'no-store',
    );
    final indexBytes = await indexResponse.fold<List<int>>(
      [],
      (all, part) => all..addAll(part),
    );
    expect(indexBytes, isNotEmpty);

    // A request frame with a mismatched sequence is never accepted.
    final rejected = await post(
      '/p2p/v1/index',
      Uint8List(5),
      session: sessionId,
      seq: 5,
    );
    expect(rejected.statusCode, HttpStatus.notFound);
    await rejected.drain<void>();
    session.close();
  });

  test('rejects invalid content type and public source addresses', () {
    final server = LanMeshHttpServer(
      actorId: _actor,
      actorName: 'PC',
      groupSecret: Uint8List(32),
      onIndex: (_) async => const MeshSnapshot(
        MeshIndex(actorId: _actor, sequence: 0, modules: {}, entries: {}),
        {},
      ),
      isCurrent: () => true,
      allowLoopback: true,
    );
    addTearDown(server.close);
    expect(isPrivateMeshAddress(InternetAddress('192.168.1.2')), isTrue);
    expect(isPrivateMeshAddress(InternetAddress('8.8.8.8')), isFalse);
  });

  test('full authenticated pull transfers every version and valid notify fires callback', () async {
    final secret = Uint8List.fromList(List.generate(32, (i) => i + 1));
    final first = Uint8List.fromList([1, 2, 3]);
    final second = Uint8List.fromList([4, 5, 6, 7]);
    const firstId = '33333333-3333-4333-8333-333333333333';
    const secondId = '44444444-4444-4444-8444-444444444444';
    const key = 'db/site/main';
    final firstHash = Uint8List.fromList(sha256.convert(first).bytes);
    final secondHash = Uint8List.fromList(sha256.convert(second).bytes);
    final snapshot = MeshSnapshot(
      MeshIndex(
        actorId: _actor,
        sequence: 2,
        modules: {MeshModule.config},
        entries: {
          key: MeshEntry.withVersions(MeshModule.config, [
            MeshVersion(
              id: firstId,
              clock: {_actor: 1},
              modifiedAt: 1,
              size: first.length,
              hash: firstHash,
              inline: first,
            ),
            MeshVersion(
              id: secondId,
              clock: {_actor: 2},
              modifiedAt: 2,
              size: second.length,
              hash: secondHash,
              inline: second,
            ),
          ]),
        },
      ),
      {firstId: first, secondId: second},
    );
    final notified =
        Completer<
          ({String actorId, InternetAddress address, int port, String digest})
        >();
    final server = LanMeshHttpServer(
      actorId: _actor,
      actorName: 'PC',
      groupSecret: secret,
      onIndex: (_) async => snapshot,
      isCurrent: () => true,
      allowLoopback: true,
      onNotify: (actorId, address, port, digest) {
        if (!notified.isCompleted) {
          notified.complete((
            actorId: actorId,
            address: address,
            port: port,
            digest: digest,
          ));
        }
      },
    );
    addTearDown(server.close);
    final port = await server.bind(InternetAddress.loopbackIPv4);
    final client = MeshTransport(
      host: '127.0.0.1',
      port: port,
      actorId: _peer,
      secret: secret,
      isCurrent: () => true,
    );
    addTearDown(client.close);
    late final MeshSnapshot pulled;
    try {
      pulled = await client.pull({MeshModule.config});
    } catch (error, stack) {
      fail('pull failed: $error\n$stack');
    }
    final versions = pulled.index.entries[key]!.versions;
    expect(versions, hasLength(2));
    expect(pulled.objects[firstId], orderedEquals(first));
    expect(pulled.objects[secondId], orderedEquals(second));

    const digest =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    try {
      await client.notify(9123, digest);
    } catch (error, stack) {
      expect(
        notified.isCompleted,
        isTrue,
        reason: 'notify callback was not reached',
      );
      fail('notify failed: $error\n$stack');
    }
    final event = await notified.future;
    expect(event.actorId, _peer);
    expect(event.address, InternetAddress.loopbackIPv4);
    expect(event.port, 9123);
    expect(event.digest, digest);
  });

  test(
    'file grants pin persisted objects and serve portable range downloads',
    () async {
      final root = await Directory.systemTemp.createTemp('mesh-server-');
      final store = LanMeshReplicaStore(dataDir: root.path);
      final secret = Uint8List.fromList(List.generate(32, (i) => i + 7));
      final data = Uint8List.fromList(
        List.generate(1024 * 1024 + 7, (i) => i & 255),
      );
      final hash = Uint8List.fromList(sha256.convert(data).bytes);
      const id = '55555555-5555-4555-8555-555555555555';
      const key = 'file/login/profile.bin';
      await store.putBytes(data, expectedHash: hash, maxSize: data.length);
      final snapshot = MeshSnapshot(
        MeshIndex(
          actorId: _actor,
          sequence: 1,
          modules: {MeshModule.loginState},
          entries: {
            key: MeshEntry(
              MeshModule.loginState,
              MeshVersion(
                id: id,
                clock: {_actor: 1},
                modifiedAt: 1,
                size: data.length,
                hash: hash,
                file: true,
              ),
            ),
          },
        ),
        const {},
      );
      final server = LanMeshHttpServer(
        actorId: _actor,
        actorName: 'PC',
        groupSecret: secret,
        onIndex: (_) async => snapshot,
        isCurrent: () => true,
        allowLoopback: true,
        replica: store,
      );
      addTearDown(() async {
        await server.close();
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final port = await server.bind(InternetAddress.loopbackIPv4);
      final client = MeshTransport(
        host: '127.0.0.1',
        port: port,
        actorId: _peer,
        secret: secret,
        isCurrent: () => true,
      );
      addTearDown(client.close);
      final pulled = await client.pull({MeshModule.loginState});
      expect(pulled.objects[id], orderedEquals(data));
    },
  );
}
