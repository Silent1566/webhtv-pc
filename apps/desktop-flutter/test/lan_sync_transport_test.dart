import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/services/lan_sync_transport.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/sync_client.dart';

import 'support/lan_sync_fixture.dart';

class PoisonOverrides extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('Global HTTP override must not control secure sender');
  }
}

class _StalledTlsPeer {
  _StalledTlsPeer(this.server, this.stallAfter);
  final ServerSocket server;
  final int stallAfter;
  int connectionCount = 0;
  final bytes = <int>[];
  final sockets = <Socket>[];
  final Completer<void> accepted = Completer<void>();
  final Completer<void> release = Completer<void>();
  final Completer<void> processed = Completer<void>();
  int get port => server.port;
  static Future<_StalledTlsPeer> start({int? port, int stallAfter = 0}) async {
    final peer = _StalledTlsPeer(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, port ?? 0),
      stallAfter,
    );
    peer.server.listen((socket) async {
      peer.sockets.add(socket);
      final stalled = peer.connectionCount++ >= peer.stallAfter;
      if (stalled) {
        if (!peer.accepted.isCompleted) peer.accepted.complete();
        await peer.release.future;
      }
      try {
        final tls = await SecureSocket.secureServer(
          socket,
          LanSyncFixture.context(),
        ).timeout(const Duration(seconds: 2));
        peer.sockets.add(tls);
        final request = Completer<void>();
        tls.listen(
          (chunk) {
            if (stalled) peer.bytes.addAll(chunk);
            if (!request.isCompleted) request.complete();
            tls.write(
              'HTTP/1.1 200 OK\r\nContent-Length: 15\r\nConnection: close\r\n\r\napk-test-device',
            );
            tls.close();
          },
          onError: (Object _) {
            if (!request.isCompleted) request.complete();
          },
          onDone: () {
            if (!request.isCompleted) request.complete();
          },
        );
        await request.future.timeout(const Duration(seconds: 2));
      } catch (_) {
        socket.destroy();
      } finally {
        if (stalled && !peer.processed.isCompleted) peer.processed.complete();
      }
    });
    return peer;
  }

  Future<void> waitForHello() =>
      accepted.future.timeout(const Duration(seconds: 2));
  Future<void> waitForDisconnect() {
    if (!release.isCompleted) release.complete();
    return processed.future.timeout(const Duration(seconds: 3));
  }

  Future<void> close() async {
    if (!release.isCompleted) release.complete();
    for (final socket in sockets) {
      socket.destroy();
    }
    await server.close();
  }
}

void main() {
  late LanSyncFixture f;
  late LanSyncTransport transport;
  late SyncClient sync;
  setUp(() async {
    f = await LanSyncFixture.start();
    transport = LanSyncTransport.forTesting(
      tlsPort: f.port,
      timeout: const Duration(milliseconds: 700),
    );
    sync = SyncClient(log: LogService(), secureTransport: transport);
  });
  tearDown(() async {
    sync.close();
    await f.close();
  });
  Future<void> pair({String? pin, String uuid = testDeviceUuid}) async =>
      sync.pair(
        deviceBase: f.base,
        targetUuid: uuid,
        deviceUuid: testPcUuid,
        fingerprint: pin ?? await f.fingerprint(),
        code: testCode,
      );

  test(
    'probe uses TLS only and hashes observed leaf without HTTP bytes',
    () async {
      final pin = await sync.probeFingerprint(f.base);
      expect(pin, await f.fingerprint());
      expect(pin, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(f.requests, isEmpty);
      expect(
        sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
        isFalse,
      );
    },
  );
  test(
    'unpaired action refuses before opening application connection',
    () async {
      await expectLater(
        sync.pushKeep(deviceBase: f.base, items: []),
        throwsA(isA<AppError>()),
      );
      expect(f.requests, isEmpty);
    },
  );
  test('pair validates exact routes UUID and code then sends UTF8 form and headers', () async {
    await pair();
    expect(
      sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isTrue,
    );
    final info = f.requests[0];
    final exchange = f.requests[1];
    expect(info.method, 'GET');
    expect(info.uri.toString(), '/lan/info');
    expect(info.bytes, isEmpty);
    expect(exchange.method, 'POST');
    expect(exchange.uri.toString(), '/lan/pair');
    expect(exchange.headers['content-type'], 'text/plain');
    expect(exchange.headers['content-length'], '8');
    expect(exchange.headers['x-webhtv-device'], testPcUuid);
    expect(exchange.body, testCode);
    await sync.pushHistory(
      deviceBase: f.base,
      configJson: jsonEncode({'configKey': 'source-测试', 'name': '源'}),
      items: [],
    );
    await sync.pushKeep(deviceBase: f.base, items: [], configsJson: '["收藏"]');
    for (final r in f.requests.skip(2)) {
      expect(r.method, 'POST');
      expect(r.uri.path, '/action');
      expect(r.uri.queryParameters['do'], 'sync');
      expect(r.uri.queryParameters['mode'], '1');
      expect(r.headers['host'], '127.0.0.1:${f.port}');
      expect(r.headers['x-webhtv-device'], testPcUuid);
      expect(r.headers['x-webhtv-credential'], testCredential);
      expect(r.headers['content-length'], r.bytes.length.toString());
      expect(r.headers['content-type'], 'application/x-www-form-urlencoded');
      final form = Uri.splitQueryString(r.body);
      expect(form['targets'], '[]');
      final options = jsonDecode(form['options']!) as Map;
      expect(options['force'], isNot(isTrue));
      expect(form.containsKey('force'), isFalse);
      for (final key in [
        'config',
        'spider',
        'search',
        'follow',
        'webHome',
        'loginState',
        'remoteRelay',
        'mpvConfig',
      ]) {
        expect(options[key], isFalse, reason: key);
      }
      expect(options['settings'], isFalse);
    }
    expect(f.requests[2].uri.queryParameters['type'], 'history');
    expect(Uri.splitQueryString(f.requests[2].body)['configKey'], 'source-测试');
    expect(f.requests[3].uri.queryParameters['type'], 'keep');
    expect(Uri.splitQueryString(f.requests[3].body)['configs'], '["收藏"]');
  });
  test('probe closes raw TLS socket with zero application bytes', () async {
    final server = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      LanSyncFixture.context(),
    );
    final closed = Completer<void>();
    final bytes = <int>[];
    server.listen((socket) {
      socket.listen(
        bytes.addAll,
        onDone: () {
          if (!closed.isCompleted) closed.complete();
        },
      );
    });
    final probe = LanSyncTransport.forTesting(tlsPort: server.port);
    try {
      final pin = await probe.probeFingerprint(f.base);
      await closed.future.timeout(const Duration(seconds: 2));
      expect(pin, await f.fingerprint());
      expect(bytes, isEmpty);
    } finally {
      probe.close();
      await server.close();
    }
  });

  test('revoke during TLS connection aborts pairing before any code or HTTP request', () async {
    final stalled = await _StalledTlsPeer.start();
    addTearDown(stalled.close);
    final client = SyncClient(
      log: LogService(),
      secureTransport: LanSyncTransport.forTesting(
        tlsPort: stalled.port,
        timeout: const Duration(seconds: 3),
      ),
    );
    final pending = client.pair(
      deviceBase: f.base,
      targetUuid: testDeviceUuid,
      deviceUuid: testPcUuid,
      fingerprint: await f.fingerprint(),
      code: testCode,
    );
    await stalled.waitForHello();
    client.revokePairing(testDeviceUuid);
    final assertion = expectLater(pending, throwsA(isA<AppError>()));
    await stalled.waitForDisconnect();
    await assertion;
    expect(stalled.bytes, isEmpty);
    final wire = String.fromCharCodes(stalled.bytes);
    expect(wire, isNot(contains('/lan/info')));
    expect(wire, isNot(contains(testCode)));
    expect(wire, isNot(contains('POST')));
    expect(
      client.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isFalse,
    );
    client.close();
  });

  test('close during TLS connection aborts pairing before any code or HTTP request', () async {
    final stalled = await _StalledTlsPeer.start();
    addTearDown(stalled.close);
    final client = SyncClient(
      log: LogService(),
      secureTransport: LanSyncTransport.forTesting(
        tlsPort: stalled.port,
        timeout: const Duration(seconds: 3),
      ),
    );
    final pending = client.pair(
      deviceBase: f.base,
      targetUuid: testDeviceUuid,
      deviceUuid: testPcUuid,
      fingerprint: await f.fingerprint(),
      code: testCode,
    );
    await stalled.waitForHello();
    client.close();
    final assertion = expectLater(pending, throwsA(isA<AppError>()));
    await stalled.waitForDisconnect();
    await assertion;
    expect(stalled.bytes, isEmpty);
    final wire = String.fromCharCodes(stalled.bytes);
    expect(wire, isNot(contains('/lan/info')));
    expect(wire, isNot(contains(testCode)));
    expect(wire, isNot(contains('POST')));
  });

  test(
    'revoke during delayed identity response prevents pairing-code request',
    () async {
      f.delay = const Duration(milliseconds: 180);
      final pending = pair();
      await f.firstRequest;
      sync.revokePairing(testDeviceUuid);
      await expectLater(pending, throwsA(isA<AppError>()));
      expect(f.requests.map((r) => r.uri.path), ['/lan/info']);
      expect(f.requests.every((r) => r.body != testCode), isTrue);
    },
  );

  test(
    'revoke during action TLS connect sends no credential or history request',
    () async {
      await pair();
      final tlsPort = f.port;
      await f.close();
      final stalled = await _StalledTlsPeer.start(port: tlsPort);
      addTearDown(stalled.close);
      final before = f.requests.length;
      final pending = sync.pushKeep(deviceBase: f.base, items: []);
      await stalled.waitForHello();
      sync.revokePairing(testDeviceUuid);
      final assertion = expectLater(pending, throwsA(isA<AppError>()));
      await stalled.waitForDisconnect();
      await assertion;
      expect(stalled.bytes, isEmpty);
      expect(stalled.bytes, isEmpty);
      final wire = String.fromCharCodes(stalled.bytes);
      expect(wire, isNot(contains('/action')));
      expect(wire, isNot(contains(testCredential)));
      expect(wire, isNot(contains('POST')));
      expect(f.requests, hasLength(before));
    },
  );

  test(
    'close during action TLS connect sends no credential or history request',
    () async {
      await pair();
      final tlsPort = f.port;
      await f.close();
      final stalled = await _StalledTlsPeer.start(port: tlsPort);
      addTearDown(stalled.close);
      final before = f.requests.length;
      final pending = sync.pushKeep(deviceBase: f.base, items: []);
      await stalled.waitForHello();
      sync.close();
      await expectLater(pending, throwsA(isA<AppError>()));
      await stalled.waitForDisconnect();
      expect(stalled.bytes, isEmpty);
      final wire = String.fromCharCodes(stalled.bytes);
      expect(wire, isNot(contains('/action')));
      expect(wire, isNot(contains(testCredential)));
      expect(wire, isNot(contains('POST')));
      expect(f.requests, hasLength(before));
    },
  );

  for (final closeClient in [false, true]) {
    test(
      'cancel delayed pair-code TLS stage sends zero code or application bytes (close=$closeClient)',
      () async {
        final stalled = await _StalledTlsPeer.start(stallAfter: 1);
        addTearDown(stalled.close);
        final client = SyncClient(
          log: LogService(),
          secureTransport: LanSyncTransport.forTesting(
            tlsPort: stalled.port,
            timeout: const Duration(seconds: 3),
          ),
        );
        final pending = client.pair(
          deviceBase: f.base,
          targetUuid: testDeviceUuid,
          deviceUuid: testPcUuid,
          fingerprint: await f.fingerprint(),
          code: testCode,
        );
        await stalled.waitForHello();
        if (closeClient) {
          client.close();
        } else {
          client.revokePairing(testDeviceUuid);
        }
        final assertion = expectLater(pending, throwsA(isA<AppError>()));
        await stalled.waitForDisconnect();
        await assertion;
        expect(stalled.bytes, isEmpty);
        expect(
          client.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
          isFalse,
        );
        client.close();
      },
    );
  }

  test('wrong pin sends zero HTTP or pairing code', () async {
    await expectLater(
      pair(pin: List.filled(64, '0').join()),
      throwsA(isA<AppError>()),
    );
    expect(f.requests, isEmpty);
    expect(
      sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isFalse,
    );
  });
  test('strict UUID mismatch sends zero pairing codes', () async {
    f.uuid = '$testDeviceUuid\n';
    await expectLater(pair(), throwsA(isA<AppError>()));
    expect(f.requests.map((r) => r.uri.path), ['/lan/info']);
    expect(
      sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isFalse,
    );
  });
  test('invalid code and pin are refused before network', () async {
    for (final code in ['1234567', '123456789', '１２３４５６７８', '1234567\n']) {
      await expectLater(
        sync.pair(
          deviceBase: f.base,
          targetUuid: testDeviceUuid,
          deviceUuid: testPcUuid,
          fingerprint: await f.fingerprint(),
          code: code,
        ),
        throwsA(isA<AppError>()),
      );
    }
    expect(f.requests, isEmpty);
  });
  test('redirect never forwards application request to Location', () async {
    final sink = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var leaks = 0;
    sink.listen((r) {
      leaks++;
      r.response.close();
    });
    addTearDown(() => sink.close(force: true));
    f.redirect = 'http://127.0.0.1:${sink.port}/steal';
    await expectLater(pair(), throwsA(isA<AppError>()));
    expect(f.requests.length, 1);
    expect(leaks, 0);
  });
  test(
    'malformed credential or pair 403 never enters session registry',
    () async {
      for (final credential in [
        '',
        List.filled(44, 'A').join(),
        '$testCredential\n',
        List.filled(43, '+').join(),
      ]) {
        f.credential = credential;
        await expectLater(pair(), throwsA(isA<AppError>()));
        expect(
          sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
          isFalse,
        );
      }
      f.pairStatus = 403;
      await expectLater(pair(), throwsA(isA<AppError>()));
    },
  );
  test('timeout is bounded and does not pair later', () async {
    f.delay = const Duration(milliseconds: 900);
    await expectLater(pair(), throwsA(isA<AppError>()));
    expect(
      sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isFalse,
    );
    expect(f.requests.length, 1);
  });
  test('paired identity binds host port and revoke clears secrets', () async {
    await pair();
    expect(
      sync.isPaired(
        deviceBase: 'http://localhost:9978',
        targetUuid: testDeviceUuid,
      ),
      isFalse,
    );
    expect(
      sync.isPaired(
        deviceBase: 'http://127.0.0.1:9979',
        targetUuid: testDeviceUuid,
      ),
      isFalse,
    );
    expect(sync.isPaired(deviceBase: f.base, targetUuid: 'other'), isFalse);
    await expectLater(
      sync.pushKeep(deviceBase: 'http://localhost:9978', items: []),
      throwsA(isA<AppError>()),
    );
    sync.revokePairing(testDeviceUuid);
    await expectLater(
      sync.pushKeep(deviceBase: f.base, items: []),
      throwsA(isA<AppError>()),
    );
    expect(f.requests.length, 2);
    expect(sync.toString(), isNot(contains(testCredential)));
  });
  test('revoke during pairing cannot publish a late session', () async {
    final pin = await f.fingerprint();
    final releasePairResponse = Completer<void>();
    f.pairResponseGate = releasePairResponse.future;
    var pairingCompleted = false;
    final pairing = pair(pin: pin).whenComplete(() => pairingCompleted = true);
    final rejected = expectLater(pairing, throwsA(isA<AppError>()));
    try {
      final request = await f.pairRequest.timeout(const Duration(seconds: 2));
      expect(f.requests.map((r) => r.uri.path), ['/lan/info', '/lan/pair']);
      expect(request.method, 'POST');
      expect(request.body, testCode);
      expect(pairingCompleted, isFalse);
      sync.revokePairing(testDeviceUuid);
      releasePairResponse.complete();
      await rejected;
      expect(
        sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
        isFalse,
      );
    } finally {
      if (!releasePairResponse.isCompleted) releasePairResponse.complete();
    }
  });

  test('close during pairing cannot publish a late session', () async {
    final pin = await f.fingerprint();
    final releasePairResponse = Completer<void>();
    f.pairResponseGate = releasePairResponse.future;
    var pairingCompleted = false;
    final pairing = pair(pin: pin).whenComplete(() => pairingCompleted = true);
    final rejected = expectLater(pairing, throwsA(isA<AppError>()));
    try {
      final request = await f.pairRequest.timeout(const Duration(seconds: 2));
      expect(f.requests.map((r) => r.uri.path), ['/lan/info', '/lan/pair']);
      expect(request.method, 'POST');
      expect(request.body, testCode);
      expect(pairingCompleted, isFalse);
      sync.close();
      releasePairResponse.complete();
      await rejected;
      expect(
        sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
        isFalse,
      );
    } finally {
      if (!releasePairResponse.isCompleted) releasePairResponse.complete();
    }
  });

  test('session close clears and new client starts unpaired', () async {
    await pair();
    sync.close();
    expect(
      sync.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isFalse,
    );
    final next = SyncClient(log: LogService());
    addTearDown(next.close);
    expect(
      next.isPaired(deviceBase: f.base, targetUuid: testDeviceUuid),
      isFalse,
    );
  });
  test(
    'production backup refuses after pairing without sending any payload',
    () async {
      await pair();
      await expectLater(
        sync.pushBackup(deviceBase: f.base, backup: {'secret': 'never-send'}),
        throwsA(isA<AppError>()),
      );
      expect(f.requests.length, 2);
    },
  );
  test('DIRECT secure transport ignores global HttpOverrides', () async {
    final overrides = PoisonOverrides();
    await HttpOverrides.runZoned(() async {
      await pair();
      await sync.pushKeep(deviceBase: f.base, items: []);
    }, createHttpClient: overrides.createHttpClient);
    expect(overrides.calls, 0);
    expect(f.requests.length, 3);
  });
  test(
    'trusted default roots cannot bypass actual leaf pin (real TLS control)',
    () async {
      SecurityContext.defaultContext.setTrustedCertificatesBytes(
        await File(LanSyncFixture.certPath).readAsBytes(),
      );
      final control = HttpClient();
      var badCertificateCalls = 0;
      control.findProxy = (_) => 'DIRECT';
      control.badCertificateCallback = (_, _, _) {
        badCertificateCalls++;
        return false;
      };
      try {
        final response = await (await control.getUrl(
          Uri.parse('https://localhost:${f.port}/control'),
        )).close();
        await response.drain<void>();
        expect(response.statusCode, 200);
        expect(badCertificateCalls, 0);
      } finally {
        control.close(force: true);
      }
      f.requests.clear();
      await expectLater(
        pair(pin: List.filled(64, '0').join()),
        throwsA(isA<AppError>()),
      );
      expect(f.requests, isEmpty);
    },
  );
  test(
    'HTTP-only old peer never receives action or code and has no fallback',
    () async {
      final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      plain.listen((r) {
        requests++;
        r.response.close();
      });
      final old = SyncClient(
        log: LogService(),
        secureTransport: LanSyncTransport.forTesting(
          tlsPort: plain.port,
          timeout: const Duration(milliseconds: 300),
        ),
      );
      try {
        await expectLater(
          old.probeFingerprint(f.base),
          throwsA(isA<AppError>()),
        );
        await expectLater(
          old.pair(
            deviceBase: f.base,
            targetUuid: testDeviceUuid,
            deviceUuid: testPcUuid,
            fingerprint: List.filled(64, '0').join(),
            code: testCode,
          ),
          throwsA(isA<AppError>()),
        );
        expect(requests, 0);
      } finally {
        old.close();
        await plain.close(force: true);
      }
    },
  );
  test(
    'production endpoint mapping rejects arbitrary ports schemes and userinfo',
    () async {
      final production = LanSyncTransport();
      addTearDown(production.close);
      final first = production.controlUri('http://127.0.0.1:9978');
      expect(first.scheme, 'https');
      expect(first.port, 10978);
      expect(first.host, '127.0.0.1');
      expect(production.controlUri('http://127.0.0.1:9998').port, 10998);
      for (final base in [
        'https://127.0.0.1:9978',
        'http://127.0.0.1:9000',
        'http://x@y:9978',
        'http://127.0.0.1:9978/a',
        'http://127.0.0.1:9978/?x=1',
      ]) {
        expect(() => production.controlUri(base), throwsA(isA<AppError>()));
      }
    },
  );
}
