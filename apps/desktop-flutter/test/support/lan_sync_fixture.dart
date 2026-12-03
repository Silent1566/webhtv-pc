// Public checked-in test identity. NEVER use these keys outside loopback tests.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

const testDeviceUuid = 'apk-test-device';
const testPcUuid = 'pc-stable-device';
final testCredential = List.filled(43, 'A').join();
const testCode = '12345678';

class CapturedLanRequest {
  CapturedLanRequest(this.method, this.uri, this.headers, this.bytes);
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final List<int> bytes;
  String get body => utf8.decode(bytes);
}

class LanSyncFixture {
  LanSyncFixture._(this.server);
  final HttpServer server;
  final requests = <CapturedLanRequest>[];
  final Completer<CapturedLanRequest> _firstRequest = Completer();
  Future<CapturedLanRequest> get firstRequest => _firstRequest.future;
  final Completer<CapturedLanRequest> _pairRequest = Completer();
  Future<CapturedLanRequest> get pairRequest => _pairRequest.future;
  Future<void>? pairResponseGate;
  String uuid = testDeviceUuid;
  String credential = testCredential;
  int infoStatus = 200;
  int pairStatus = 200;
  int actionStatus = 200;
  Duration delay = Duration.zero;
  String? redirect;
  int get port => server.port;
  String get base => 'http://127.0.0.1:9978';
  static const certPath = 'test/fixtures/lan_sync/public-test-cert.pem';
  static const keyPath = 'test/fixtures/lan_sync/public-test-key.pem';
  static SecurityContext context() => SecurityContext(withTrustedRoots: false)
    ..useCertificateChain(certPath)
    ..usePrivateKey(keyPath);
  static Future<LanSyncFixture> start() async {
    final fixture = LanSyncFixture._(
      await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context()),
    );
    fixture.server.listen((r) async {
      final bytes = await r.fold<List<int>>([], (a, b) => a..addAll(b));
      final headers = <String, String>{};
      r.headers.forEach((name, values) => headers[name] = values.join(','));
      final capture = CapturedLanRequest(r.method, r.uri, headers, bytes);
      fixture.requests.add(capture);
      if (!fixture._firstRequest.isCompleted) {
        fixture._firstRequest.complete(capture);
      }
      if (r.uri.path == '/lan/pair') {
        if (!fixture._pairRequest.isCompleted) {
          fixture._pairRequest.complete(capture);
        }
        final gate = fixture.pairResponseGate;
        if (gate != null) await gate;
      }
      if (fixture.delay > Duration.zero) {
        await Future<void>.delayed(fixture.delay);
      }
      try {
        if (fixture.redirect != null) {
          r.response.statusCode = 307;
          r.response.headers.set('location', fixture.redirect!);
        } else if (r.uri.path == '/lan/info') {
          r.response.statusCode = fixture.infoStatus;
          r.response.write(fixture.uuid);
        } else if (r.uri.path == '/lan/pair') {
          r.response.statusCode = fixture.pairStatus;
          r.response.write(fixture.credential);
        } else {
          r.response.statusCode = fixture.actionStatus;
          r.response.write('OK applied=1 skipped=0 failed=0 total=1');
        }
        await r.response.close();
      } catch (_) {}
    });
    return fixture;
  }

  Future<String> fingerprint() async {
    final socket = await SecureSocket.connect(
      '127.0.0.1',
      port,
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: (_) => true,
    );
    final pin = sha256.convert(socket.peerCertificate!.der).toString();
    socket.destroy();
    return pin;
  }

  Future<void> close() => server.close(force: true);
}
