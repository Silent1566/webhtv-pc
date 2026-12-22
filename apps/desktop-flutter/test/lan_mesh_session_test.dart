import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_session.dart';

const _ip = '192.168.50.2';
const _context = 'POST /lanmesh/历史?批次=一';
const _frameBytes = 64 * 1024;
const _maxCipher = 16 * 1024 * 1024;
const _maxPlain = _maxCipher - (_maxCipher ~/ _frameBytes) * 21;
Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));
Uint8List _secret([int offset = 0]) =>
    Uint8List.fromList(List.generate(32, (index) => index + 1 + offset));

({MeshSessionServer server, MeshClientSession client}) _connected() {
  final server = MeshSessionServer(
    actorId: 'android-actor',
    name: '客厅电视 📺',
    secret: _secret(),
  );
  final handshake = MeshClientHandshake(
    actorId: 'pc-actor',
    name: '桌面电脑 🖥',
    secret: _secret(),
  );
  addTearDown(server.close);
  addTearDown(handshake.close);
  final client = handshake.accept(server.hello(_ip, handshake.request()));
  addTearDown(client.close);
  return (server: server, client: client);
}

void main() {
  test('v1 handshake carries UTF-8 identities and exchanges framed bytes', () {
    final pair = _connected();
    expect(pair.client.peerId, 'android-actor');
    expect(pair.client.peerName, '客厅电视 📺');
    for (final size in [0, 1, _frameBytes, _frameBytes + 1, _frameBytes * 2]) {
      final plain = Uint8List.fromList(List.generate(size, (i) => i % 251));
      final packet = pair.client.packet(_context, plain);
      final frame = pair.server.open(_ip, packet, _context);
      expect(frame.peerId, 'pc-actor');
      expect(frame.plaintext, plain);
      final reply = pair.server.respond(frame, plain);
      expect(pair.client.response(packet, _context, reply), plain);
      expect(frame.plaintext.every((byte) => byte == 0), isTrue);
    }
  });

  test('handshake is one-shot and exposes defensive request copies', () {
    final server = MeshSessionServer(
      actorId: 'server',
      name: '电视',
      secret: _secret(),
    );
    final handshake = MeshClientHandshake(
      actorId: 'client',
      name: 'PC',
      secret: _secret(),
    );
    addTearDown(server.close);
    addTearDown(handshake.close);
    final first = handshake.request();
    final pristine = Uint8List.fromList(first);
    first.fillRange(0, first.length, 0);
    expect(handshake.request(), pristine);
    final client = handshake.accept(server.hello(_ip, handshake.request()));
    addTearDown(client.close);
    expect(handshake.request, throwsA(isA<MeshException>()));
    expect(() => handshake.accept(Uint8List(0)), throwsA(isA<MeshException>()));
  });

  test('group authentication and remote actor must match the v1 contract', () {
    final handshake = MeshClientHandshake(
      actorId: 'client',
      name: 'PC',
      secret: _secret(),
    );
    final otherGroup = MeshSessionServer(
      actorId: 'server',
      name: '电视',
      secret: _secret(1),
    );
    final self = MeshSessionServer(
      actorId: 'client',
      name: '电视',
      secret: _secret(),
    );
    addTearDown(handshake.close);
    addTearDown(otherGroup.close);
    addTearDown(self.close);
    expect(
      () => otherGroup.hello(_ip, handshake.request()),
      throwsA(isA<MeshException>()),
    );
    expect(
      () => self.hello(_ip, handshake.request()),
      throwsA(isA<MeshException>()),
    );
  });

  test(
    'identity and secret validation rejects unsupported local inputs safely',
    () {
      for (final value in ['', '  ', 'name\n', 'a' * 129, '电' * 43, '\uD800']) {
        expect(
          () => MeshClientHandshake(
            actorId: value,
            name: 'PC',
            secret: _secret(),
          ),
          throwsA(isA<MeshException>()),
        );
        expect(
          () => MeshSessionServer(
            actorId: 'server',
            name: value,
            secret: _secret(),
          ),
          throwsA(isA<MeshException>()),
        );
      }
      for (final length in [0, 31, 33]) {
        expect(
          () => MeshClientHandshake(
            actorId: 'client',
            name: 'PC',
            secret: Uint8List(length),
          ),
          throwsA(isA<MeshException>()),
        );
      }
    },
  );

  test('transport source is a private literal and is bound to the session', () {
    final pair = _connected();
    final packet = pair.client.packet(_context, _bytes('记录'));
    for (final ip in [
      'example.invalid',
      '8.8.8.8',
      ' 192.168.50.2',
      '192.168.50.3',
    ]) {
      expect(
        () => pair.server.open(ip, packet, _context),
        throwsA(isA<MeshException>()),
      );
    }
    final frame = pair.server.open(_ip, packet, _context);
    expect(frame.plaintext, _bytes('记录'));
    pair.server.respond(frame, Uint8List(0));
  });

  test('private IPv4 and IPv6 source literals require no DNS or sockets', () {
    for (final ip in [
      '10.0.0.2',
      '172.16.0.2',
      '127.0.0.1',
      '169.254.1.2',
      '::1',
      '[::1]',
      'fd12::1',
      'fe80::2%eth0',
      '::ffff:192.168.1.2',
    ]) {
      final server = MeshSessionServer(
        actorId: 'server',
        name: '电视',
        secret: _secret(),
      );
      final handshake = MeshClientHandshake(
        actorId: 'client',
        name: 'PC',
        secret: _secret(),
      );
      try {
        final client = handshake.accept(server.hello(ip, handshake.request()));
        client.close();
      } finally {
        server.close();
        handshake.close();
      }
    }
  });

  test('request and response contexts and directions stay bound', () {
    final pair = _connected();
    final packet = pair.client.packet(_context, _bytes('请求'));
    expect(
      () => pair.server.open(_ip, packet, 'GET /lanmesh/index'),
      throwsA(isA<MeshException>()),
    );
    final frame = pair.server.open(_ip, packet, _context);
    final response = pair.server.respond(frame, _bytes('确认'));
    expect(
      () => pair.client.response(packet, 'GET /lanmesh/index', response),
      throwsA(isA<MeshException>()),
    );
    expect(
      () => pair.client.response(packet, _context, packet.payload),
      throwsA(isA<MeshException>()),
    );
    expect(pair.client.response(packet, _context, response), _bytes('确认'));
    expect(
      () => pair.client.packet('x' * 4074, Uint8List(0)),
      throwsA(isA<MeshException>()),
    );
    expect(
      () => pair.client.packet('GET /\n', Uint8List(0)),
      throwsA(isA<MeshException>()),
    );
  });

  test('request and response ordering survives ordinary caller mistakes', () {
    final pair = _connected();
    final first = pair.client.packet(_context, _bytes('一'));
    final second = pair.client.packet(_context, _bytes('二'));
    expect(
      () => pair.server.open(_ip, second, _context),
      throwsA(isA<MeshException>()),
    );
    final frame1 = pair.server.open(_ip, first, _context);
    final frame2 = pair.server.open(_ip, second, _context);
    final reply2 = pair.server.respond(frame2, _bytes('二'));
    final reply1 = pair.server.respond(frame1, Uint8List(0));
    expect(
      () => pair.client.response(second, _context, reply2),
      throwsA(isA<MeshException>()),
    );
    expect(pair.client.response(first, _context, reply1), isEmpty);
    expect(pair.client.response(second, _context, reply2), _bytes('二'));
    expect(
      () => pair.server.open(_ip, first, _context),
      throwsA(isA<MeshException>()),
    );
    expect(
      () => pair.client.response(first, _context, reply1),
      throwsA(isA<MeshException>()),
    );
  });

  test('packets and frames do not share caller-owned byte arrays', () {
    final pair = _connected();
    final packet = pair.client.packet(_context, _bytes('记录'));
    final wire = packet.payload;
    final copy = MeshPacket(packet.sessionId, packet.sequence, wire);
    wire.fillRange(0, wire.length, 0);
    expect(copy.payload, packet.payload);
    final leakedCopy = copy.payload;
    leakedCopy.fillRange(0, leakedCopy.length, 0);
    final frame = pair.server.open(_ip, copy, _context);
    final plainCopy = frame.plaintext;
    plainCopy.fillRange(0, plainCopy.length, 0);
    expect(frame.plaintext, _bytes('记录'));
    final reply = pair.server.respond(frame, Uint8List(0));
    expect(pair.client.response(copy, _context, reply), isEmpty);
  });

  test('packet metadata and framing reject malformed boundary values', () {
    for (final id in ['', 'A' * 21, 'A' * 21 + '_', 'A' * 22 + '=']) {
      expect(
        () => MeshPacket(id, 1, Uint8List(0)),
        throwsA(isA<MeshException>()),
      );
    }
    expect(
      () => MeshPacket('A' * 22, 0, Uint8List(0)),
      throwsA(isA<MeshException>()),
    );
    final pair = _connected();
    final request = pair.client.packet(_context, Uint8List(0));
    expect(
      () => pair.server.open(
        _ip,
        MeshPacket(request.sessionId, request.sequence, Uint8List(0)),
        _context,
      ),
      throwsA(isA<MeshException>()),
    );
    final frame = pair.server.open(_ip, request, _context);
    final reply = pair.server.respond(frame, Uint8List(0));
    expect(pair.client.response(request, _context, reply), isEmpty);
  });

  test(
    'response frames belong to one server and are consumed exactly once',
    () {
      final pair = _connected();
      final other = MeshSessionServer(
        actorId: 'other',
        name: '其他',
        secret: _secret(),
      );
      addTearDown(other.close);
      final packet = pair.client.packet(_context, _bytes('待清除'));
      final frame = pair.server.open(_ip, packet, _context);
      expect(
        () => other.respond(frame, Uint8List(0)),
        throwsA(isA<MeshException>()),
      );
      pair.server.respond(frame, Uint8List(0));
      expect(
        () => pair.server.respond(frame, Uint8List(0)),
        throwsA(isA<MeshException>()),
      );
      expect(frame.plaintext.every((byte) => byte == 0), isTrue);
    },
  );

  test('discarding a failed authenticated request clears plaintext and invalidates the session', () {
    final pair = _connected();
    final packet = pair.client.packet(_context, _bytes('failed operation'));
    final frame = pair.server.open(_ip, packet, _context);
    pair.server.discard(frame);
    expect(frame.plaintext.every((byte) => byte == 0), isTrue);
    expect(pair.server.activeSessionIds, isEmpty);
    expect(
      () => pair.server.open(
        _ip,
        pair.client.packet(_context, _bytes('retry')),
        _context,
      ),
      throwsA(isA<MeshException>()),
    );
  });

  test('pending request count is bounded and released after response', () {
    final pair = _connected();
    final packets = List.generate(
      64,
      (_) => pair.client.packet(_context, Uint8List(0)),
    );
    expect(
      () => pair.client.packet(_context, Uint8List(0)),
      throwsA(isA<MeshException>()),
    );
    final frame = pair.server.open(_ip, packets.first, _context);
    final reply = pair.server.respond(frame, Uint8List(0));
    pair.client.response(packets.first, _context, reply);
    expect(pair.client.packet(_context, Uint8List(0)).sequence, 65);
  });

  test('duplicate hello and active-session capacity stay bounded', () {
    final server = MeshSessionServer(
      actorId: 'server',
      name: '电视',
      secret: _secret(),
    );
    addTearDown(server.close);
    final first = MeshClientHandshake(
      actorId: 'client-0',
      name: 'PC',
      secret: _secret(),
    );
    addTearDown(first.close);
    final hello = first.request();
    final client = first.accept(server.hello(_ip, hello));
    addTearDown(client.close);
    expect(() => server.hello(_ip, hello), throwsA(isA<MeshException>()));
    for (var i = 1; i < 64; i++) {
      final handshake = MeshClientHandshake(
        actorId: 'client-$i',
        name: 'PC',
        secret: _secret(),
      );
      try {
        server.hello(_ip, handshake.request());
      } finally {
        handshake.close();
      }
    }
    final overflow = MeshClientHandshake(
      actorId: 'client-overflow',
      name: 'PC',
      secret: _secret(),
    );
    addTearDown(overflow.close);
    expect(
      () => server.hello(_ip, overflow.request()),
      throwsA(isA<MeshException>()),
    );
    // Rejected opens never evict an existing authenticated session.
    final packet = client.packet(_context, Uint8List(0));
    final frame = server.open(_ip, packet, _context);
    final reply = server.respond(frame, Uint8List(0));
    expect(client.response(packet, _context, reply), isEmpty);
  });

  test(
    'global pending-frame cap spans sessions and releases after response',
    () {
      final server = MeshSessionServer(
        actorId: 'server',
        name: '电视',
        secret: _secret(),
      );
      addTearDown(server.close);
      final clients = <MeshClientSession>[];
      for (var i = 0; i < 2; i++) {
        final handshake = MeshClientHandshake(
          actorId: 'client-$i',
          name: 'PC',
          secret: _secret(),
        );
        final client = handshake.accept(server.hello(_ip, handshake.request()));
        clients.add(client);
        addTearDown(client.close);
        handshake.close();
      }
      final packets = List.generate(
        64,
        (_) => clients[0].packet(_context, Uint8List(0)),
      );
      final frames = [
        for (final packet in packets) server.open(_ip, packet, _context),
      ];
      final other = clients[1].packet(_context, Uint8List(0));
      expect(
        () => server.open(_ip, other, _context),
        throwsA(isA<MeshException>()),
      );
      final reply = server.respond(frames.first, Uint8List(0));
      clients[0].response(packets.first, _context, reply);
      final admitted = server.open(_ip, other, _context);
      expect(admitted.peerId, 'client-1');
      server.respond(admitted, Uint8List(0));
    },
  );

  test(
    'plaintext limits and global pending-byte budget are enforced and released',
    () {
      final pair = _connected();
      expect(
        () => pair.client.packet(_context, Uint8List(_maxPlain + 1)),
        throwsA(isA<MeshException>()),
      );
      final first = pair.client.packet(_context, Uint8List(_maxPlain));
      final second = pair.client.packet(_context, Uint8List(1));
      final frame = pair.server.open(_ip, first, _context);
      expect(
        () => pair.server.open(_ip, second, _context),
        throwsA(isA<MeshException>()),
      );
      pair.server.respond(frame, Uint8List(0));
      final next = pair.server.open(_ip, second, _context);
      expect(next.plaintext, [0]);
      pair.server.respond(next, Uint8List(0));
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'closing either endpoint clears outstanding frames and blocks further use',
    () {
      final pair = _connected();
      final packet = pair.client.packet(_context, _bytes('待清除'));
      final frame = pair.server.open(_ip, packet, _context);
      pair.server.close();
      pair.server.close();
      expect(frame.plaintext.every((byte) => byte == 0), isTrue);
      expect(
        () => pair.server.respond(frame, Uint8List(0)),
        throwsA(isA<MeshException>()),
      );
      expect(
        () => pair.server.open(_ip, packet, _context),
        throwsA(isA<MeshException>()),
      );
      pair.client.close();
      pair.client.close();
      expect(
        () => pair.client.packet(_context, Uint8List(0)),
        throwsA(isA<MeshException>()),
      );
      expect(
        () => pair.client.response(packet, _context, Uint8List(0)),
        throwsA(isA<MeshException>()),
      );
    },
  );
}
