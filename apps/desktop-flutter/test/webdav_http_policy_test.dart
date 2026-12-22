import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

Future<HttpServer> _serve(Future<void> Function(HttpRequest) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    try {
      await handler(request);
    } on SocketException catch (_) {
    } on HttpException catch (_) {}
  });
  addTearDown(() => server.close(force: true));
  return server;
}

void _assertNoSecrets(WebDavSyncException error, List<String> forbidden) {
  expect(error.message, isNull);
  final text = error.toString();
  for (final token in forbidden) {
    expect(text, isNot(contains(token)));
  }
}

void main() {
  test('AppPaths isolation covers config, data, cache, and state', () async {
    final root = Directory.systemTemp.createTempSync('webdav-http-policy-');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });
    final paths = AppPaths.resolve(
      overrides: <String, String>{
        'config': p.join(root.path, 'config'),
        'data': p.join(root.path, 'data'),
        'cache': p.join(root.path, 'cache'),
        'state': p.join(root.path, 'state'),
      },
    );
    expect(await paths.ensureDirectories(), isEmpty);
  });

  test('HTTP rejected by default; explicit allowInsecureHttp enables LAN/public/loopback HTTP', () {
    expect(
      () => HttpWebDavTransport.normalizeEndpoint(
        'http://192.168.1.20:5244/dav/',
      ),
      throwsA(
        isA<WebDavTransportException>()
            .having((e) => e.code, 'code', 'HTTPS_WEBDAV_URL_REQUIRED')
            .having((e) => e.method, 'method', '')
            .having((e) => e.stage, 'stage', 'verify'),
      ),
    );

    final lan = HttpWebDavTransport.normalizeEndpoint(
      'http://192.168.1.20:5244/dav/',
      allowInsecureHttp: true,
    );
    expect(lan.scheme, 'http');
    expect(lan.host, '192.168.1.20');
    expect(lan.port, 5244);
    expect(lan.path, '/dav/webhtv-pc-sync-v1.json');

    final remote = HttpWebDavTransport.normalizeEndpoint(
      'http://nas.example.com:8080/webdav',
      allowInsecureHttp: true,
    );
    expect(remote.scheme, 'http');
    expect(remote.host, 'nas.example.com');
    expect(remote.port, 8080);
    expect(remote.path, '/webdav');

    expect(
      () => HttpWebDavTransport(
        endpointUrl: 'http://192.168.1.20:5244/dav/',
        username: 'alice',
        password: 'secret-password',
      ),
      throwsA(
        isA<WebDavTransportException>()
            .having((e) => e.code, 'code', 'HTTPS_WEBDAV_URL_REQUIRED')
            .having((e) => e.method, 'method', '')
            .having((e) => e.stage, 'stage', 'verify'),
      ),
    );

    // Even with allowInsecureHttp: true, credentials/query/fragment remain rejected.
    expect(
      () => HttpWebDavTransport.normalizeEndpoint(
        'http://u:p@192.168.1.20:5244/dav/',
        allowInsecureHttp: true,
      ),
      throwsA(
        isA<WebDavSyncException>().having(
          (e) => e.code,
          'code',
          'URL_CREDENTIALS_NOT_ALLOWED',
        ),
      ),
    );
    expect(
      () => HttpWebDavTransport.normalizeEndpoint(
        'http://192.168.1.20:5244/dav/?token=secret',
        allowInsecureHttp: true,
      ),
      throwsA(
        isA<WebDavSyncException>().having(
          (e) => e.code,
          'code',
          'URL_QUERY_NOT_ALLOWED',
        ),
      ),
    );
    expect(
      () => HttpWebDavTransport.normalizeEndpoint(
        'http://192.168.1.20:5244/dav/#frag',
        allowInsecureHttp: true,
      ),
      throwsA(
        isA<WebDavSyncException>().having(
          (e) => e.code,
          'code',
          'URL_FRAGMENT_NOT_ALLOWED',
        ),
      ),
    );

    // Production override still cannot bypass policy on non-loopback or without test flag.
    expect(
      () => HttpWebDavTransport(
        endpointUrl: 'https://192.168.1.20:5244/dav/',
        username: 'u',
        password: 'p',
        allowLoopbackHttpForTest: true,
        overrideEndpointForTest: Uri.parse(
          'http://192.168.1.20:5244/dav/webhtv-pc-sync-v1.json',
        ),
      ),
      throwsA(
        isA<WebDavSyncException>().having(
          (e) => e.code,
          'code',
          'INVALID_TEST_ENDPOINT_OVERRIDE',
        ),
      ),
    );
  });

  test('explicit allowInsecureHttp runs full GET + create(PUT/GET/MOVE/DELETE) + update CAS over real HTTP without test override', () async {
    final methods = <String>[];
    var stored = '';
    var hasFile = false;
    var moveCalls = 0;

    final server = await _serve((r) async {
      methods.add(r.method);
      if (r.method == 'GET' && r.uri.path.endsWith('webhtv-pc-sync-v1.json')) {
        if (!hasFile) {
          r.response.statusCode = 404;
        } else {
          r.response.statusCode = 200;
          r.response.headers.set('etag', '"v2"');
          r.response.write(stored);
        }
      } else if (r.method == 'PUT' && r.uri.path.contains('.tmp')) {
        stored = await utf8.decoder.bind(r).join();
        r.response.statusCode = 201;
      } else if (r.method == 'GET' && r.uri.path.contains('.tmp')) {
        r.response.statusCode = 200;
        r.response.headers.set('etag', '"tmp-1"');
        r.response.write(stored);
      } else if (r.method == 'MOVE') {
        moveCalls++;
        if (moveCalls == 1) {
          // First create hits 409 to also prove DELETE cleanup runs over HTTP.
          r.response.statusCode = 409;
        } else {
          hasFile = true;
          r.response.statusCode = 201;
        }
      } else if (r.method == 'DELETE') {
        r.response.statusCode = 204;
      } else if (r.method == 'PUT') {
        stored = await utf8.decoder.bind(r).join();
        r.response.statusCode = 204;
      }
      await r.response.close();
    });

    final client = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:${server.port}/sync/',
      username: 'alice',
      password: 'top-secret-password',
      allowInsecureHttp: true,
    );
    addTearDown(client.close);

    final initial = await client.get();
    expect(initial.exists, isFalse);

    // Conflict on MOVE cleans up tmp with DELETE.
    expect(await client.put(WebDavSyncDocument.empty(), initial), isFalse);
    // Second create succeeds with PUT -> GET -> MOVE.
    expect(await client.put(WebDavSyncDocument.empty(), initial), isTrue);
    final fetched = await client.get();
    expect(fetched.exists, isTrue);
    expect(fetched.etag, '"v2"');
    expect(await client.put(WebDavSyncDocument.empty(), fetched), isTrue);
    expect(methods, [
      'GET',
      'PUT',
      'GET',
      'MOVE',
      'DELETE',
      'PUT',
      'GET',
      'MOVE',
      'GET',
      'PUT',
    ]);
  });

  test('HTTP 302 redirect triggers 0 requests to redirect target', () async {
    var targetHits = 0;
    final target = await _serve((r) async {
      targetHits++;
      await r.response.close();
    });
    final server = await _serve((r) async {
      r.response.statusCode = 302;
      r.response.headers.set(
        'location',
        'http://127.0.0.1:${target.port}/redirected',
      );
      await r.response.close();
    });

    final client = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:${server.port}/sync/',
      username: 'alice',
      password: 'secret-password',
      allowInsecureHttp: true,
    );
    addTearDown(client.close);

    try {
      await client.get();
      fail('Expected HTTP_302');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'HTTP_302');
      expect(e.method, 'GET');
      expect(e.stage, 'response');
      expect(e.statusCode, 302);
      _assertNoSecrets(e, ['alice', 'secret-password', 'redirected']);
    }
    expect(targetHits, 0);
  });

  test(
    '405 on MOVE surfaces exact statusCode and method without leaking body',
    () async {
      final server = await _serve((r) async {
        if (r.method == 'PUT') {
          await r.drain<void>();
          r.response.statusCode = 201;
        } else if (r.method == 'GET') {
          r.response.statusCode = 200;
          r.response.headers.set('etag', '"tmp-etag"');
          r.response.write(WebDavSyncDocument.empty().encode());
        } else if (r.method == 'MOVE') {
          r.response.statusCode = 405;
          r.response.write('SECRET_SERVER_BODY_SHOULD_NOT_LEAK');
        } else if (r.method == 'DELETE') {
          r.response.statusCode = 204;
        }
        await r.response.close();
      });

      final client = HttpWebDavTransport(
        endpointUrl: 'http://127.0.0.1:${server.port}/sync/',
        username: 'alice',
        password: 'secret-password',
        allowInsecureHttp: true,
      );
      addTearDown(client.close);

      try {
        await client.put(
          WebDavSyncDocument.empty(),
          WebDavFetchedDocument(
            document: WebDavSyncDocument.empty(),
            etag: null,
            exists: false,
          ),
        );
        fail('Expected HTTP_405');
      } on WebDavTransportException catch (e) {
        expect(e.code, 'HTTP_405');
        expect(e.method, 'MOVE');
        expect(e.stage, 'response');
        expect(e.statusCode, 405);
        _assertNoSecrets(e, [
          'SECRET_SERVER_BODY_SHOULD_NOT_LEAK',
          'alice',
          'secret-password',
        ]);
      }
    },
  );

  test(
    'cleanup DELETE failure never masks original MOVE exception context',
    () async {
      final server = await _serve((r) async {
        if (r.method == 'PUT') {
          await r.drain<void>();
          r.response.statusCode = 201;
        } else if (r.method == 'GET') {
          r.response.statusCode = 200;
          r.response.headers.set('etag', '"tmp-etag"');
          r.response.write(WebDavSyncDocument.empty().encode());
        } else if (r.method == 'MOVE') {
          r.response.statusCode = 405;
        } else if (r.method == 'DELETE') {
          r.response.statusCode = 500;
        }
        await r.response.close();
      });

      final client = HttpWebDavTransport(
        endpointUrl: 'http://127.0.0.1:${server.port}/sync/',
        username: 'u',
        password: 'p',
        allowInsecureHttp: true,
      );
      addTearDown(client.close);

      try {
        await client.put(
          WebDavSyncDocument.empty(),
          WebDavFetchedDocument(
            document: WebDavSyncDocument.empty(),
            etag: null,
            exists: false,
          ),
        );
        fail('Expected HTTP_405');
      } on WebDavTransportException catch (e) {
        expect(e.code, 'HTTP_405');
        expect(e.method, 'MOVE');
        expect(e.stage, 'response');
        expect(e.statusCode, 405);
      }
    },
  );

  test(
    'cleanup deadline preserves primary MOVE status and aborts DELETE',
    () async {
      final deleteArrived = Completer<void>();
      final releaseDelete = Completer<void>();
      final server = await _serve((r) async {
        if (r.method == 'PUT') {
          await r.drain<void>();
          r.response.statusCode = 201;
        } else if (r.method == 'GET') {
          r.response.headers.set('etag', '"tmp-etag"');
          r.response.write(WebDavSyncDocument.empty().encode());
        } else if (r.method == 'MOVE') {
          r.response.statusCode = 405;
        } else if (r.method == 'DELETE') {
          deleteArrived.complete();
          await releaseDelete.future;
        }
        await r.response.close();
      });
      addTearDown(() {
        if (!releaseDelete.isCompleted) releaseDelete.complete();
      });
      final client = HttpWebDavTransport(
        endpointUrl: 'http://127.0.0.1:${server.port}/sync/',
        username: '',
        password: '',
        allowInsecureHttp: true,
        requestTimeout: const Duration(milliseconds: 300),
      );
      addTearDown(client.close);
      final pending = client.put(
        WebDavSyncDocument.empty(),
        WebDavFetchedDocument(
          document: WebDavSyncDocument.empty(),
          etag: null,
          exists: false,
        ),
      );
      await deleteArrived.future;
      await expectLater(
        pending,
        throwsA(
          isA<WebDavTransportException>()
              .having((e) => e.code, 'code', 'HTTP_405')
              .having((e) => e.method, 'method', 'MOVE')
              .having((e) => e.statusCode, 'status', 405),
        ),
      );
    },
  );

  test('connection refused returns CONNECTION_REFUSED with typed metadata and no secrets', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final closedPort = closed.port;
    await closed.close();

    final client = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:$closedPort/sync/',
      username: 'alice',
      password: 'secret-password',
      allowInsecureHttp: true,
      requestTimeout: const Duration(seconds: 10),
    );
    addTearDown(client.close);

    try {
      await client.get();
      fail('Expected CONNECTION_REFUSED');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'CONNECTION_REFUSED');
      expect(e.method, 'GET');
      expect(e.stage, 'connect');
      expect(e.osErrorCode, isNotNull);
      _assertNoSecrets(e, ['alice', 'secret-password', '127.0.0.1']);
    }
  });

  test(
    'DNS failure returns DNS_LOOKUP_FAILED without raw host or secrets',
    () async {
      final client = HttpWebDavTransport(
        endpointUrl: 'https://secret-host-12345.invalid/sync/',
        httpClient: _ThrowingHttpClient(
          () => throw const SocketException(
            "Failed host lookup: 'secret-host-12345.invalid'",
            osError: OSError('Name or service not known', -2),
          ),
        ),
        username: 'alice',
        password: 'secret-password',
        requestTimeout: const Duration(seconds: 3),
      );
      addTearDown(client.close);

      try {
        await client.get();
        fail('Expected DNS_LOOKUP_FAILED');
      } on WebDavTransportException catch (e) {
        expect(e.code, 'DNS_LOOKUP_FAILED');
        expect(e.method, 'GET');
        expect(e.stage, 'connect');
        _assertNoSecrets(e, [
          'secret-host-12345.invalid',
          'alice',
          'secret-password',
        ]);
      }
    },
  );

  test('HTTPS against plain HTTP server detects TLS_PROTOCOL_MISMATCH without bypassing TLS', () async {
    final rawHttp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(rawHttp.close);
    rawHttp.listen((sock) {
      sock.listen((_) {
        sock.write('HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n');
        sock.close();
      });
    });

    final client = HttpWebDavTransport(
      endpointUrl: 'https://127.0.0.1:${rawHttp.port}/sync/',
      username: 'alice',
      password: 'secret-password',
      requestTimeout: const Duration(seconds: 3),
    );
    addTearDown(client.close);

    try {
      await client.get();
      fail('Expected TLS_PROTOCOL_MISMATCH or TLS_HANDSHAKE_FAILED');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'TLS_PROTOCOL_MISMATCH');
      expect(e.method, 'GET');
      expect(e.stage, 'connect');
      _assertNoSecrets(e, ['alice', 'secret-password', 'WRONG_VERSION_NUMBER']);
    }
  });

  test('TLS RECORD_LAYER_FAILURE and generic handshake / network unreachable / request-stage failures classify cleanly without leaking secrets', () async {
    final fakeRecordLayerClient = _ThrowingHttpClient(
      () => throw const HandshakeException(
        'Handshake error in client',
        OSError('RECORD_LAYER_FAILURE(tls_record.cc:127)', -1),
      ),
    );
    final recordLayerTransport = HttpWebDavTransport(
      endpointUrl: 'https://user-endpoint.example:5244/dav/',
      username: 'alice',
      password: 'secret-password',
      httpClient: fakeRecordLayerClient,
    );
    addTearDown(recordLayerTransport.close);
    try {
      await recordLayerTransport.get();
      fail('Expected TLS_PROTOCOL_MISMATCH');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'TLS_PROTOCOL_MISMATCH');
      expect(e.method, 'GET');
      expect(e.stage, 'connect');
      _assertNoSecrets(e, [
        'RECORD_LAYER_FAILURE',
        'user-endpoint.example',
        'alice',
        'secret-password',
      ]);
    }

    final fakeGenericTlsClient = _ThrowingHttpClient(
      () => throw const HandshakeException(
        'Connection terminated during handshake',
      ),
    );
    final genericTlsTransport = HttpWebDavTransport(
      endpointUrl: 'https://dav.example/sync/',
      username: 'alice',
      password: 'secret-password',
      httpClient: fakeGenericTlsClient,
    );
    addTearDown(genericTlsTransport.close);
    try {
      await genericTlsTransport.get();
      fail('Expected TLS_HANDSHAKE_FAILED');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'TLS_HANDSHAKE_FAILED');
      expect(e.method, 'GET');
      expect(e.stage, 'connect');
      _assertNoSecrets(e, [
        'Connection terminated',
        'alice',
        'secret-password',
      ]);
    }

    final fakeUnreachableClient = _ThrowingHttpClient(
      () => throw const SocketException(
        'Network is unreachable',
        osError: OSError('Network is unreachable', 101),
      ),
    );
    final unreachableTransport = HttpWebDavTransport(
      endpointUrl: 'https://dav.example/sync/',
      username: 'alice',
      password: 'secret-password',
      httpClient: fakeUnreachableClient,
    );
    addTearDown(unreachableTransport.close);
    try {
      await unreachableTransport.get();
      fail('Expected NETWORK_UNREACHABLE');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'NETWORK_UNREACHABLE');
      expect(e.method, 'GET');
      expect(e.stage, 'connect');
      expect(e.osErrorCode, 101);
      _assertNoSecrets(e, [
        'Network is unreachable',
        'alice',
        'secret-password',
      ]);
    }
  });

  for (final sample in [
    (
      1225,
      'The remote computer refused the network connection.',
      'CONNECTION_REFUSED',
    ),
    (
      10061,
      'No connection could be made because the target machine actively refused it.',
      'CONNECTION_REFUSED',
    ),
    (10060, 'A connection attempt failed.', 'WEBDAV_TIMEOUT'),
    (
      10051,
      'A socket operation encountered a dead network.',
      'NETWORK_UNREACHABLE',
    ),
    (11001, 'No such host is known.', 'DNS_LOOKUP_FAILED'),
  ]) {
    test(
      'Windows socket errno ${sample.$1} maps to ${sample.$3} safely',
      () async {
        final client = HttpWebDavTransport(
          endpointUrl: 'https://dav.example/sync/',
          username: 'alice',
          password: 'secret-password',
          httpClient: _ThrowingHttpClient(
            () => throw SocketException(
              'Connection failed',
              osError: OSError(sample.$2, sample.$1),
            ),
          ),
        );
        addTearDown(client.close);
        try {
          await client.get();
          fail('Expected ${sample.$3}');
        } on WebDavTransportException catch (e) {
          expect(e.code, sample.$3);
          expect(e.method, 'GET');
          expect(e.stage, 'connect');
          expect(e.osErrorCode, sample.$1);
          _assertNoSecrets(e, [
            sample.$2,
            'alice',
            'secret-password',
            'dav.example',
          ]);
        }
      },
    );
  }

  test('unclassified socket connect failure retains safe OS code', () async {
    final client = HttpWebDavTransport(
      endpointUrl: 'https://dav.example/sync/',
      username: 'alice',
      password: 'secret-password',
      httpClient: _ThrowingHttpClient(
        () => throw const SocketException(
          'sentinel secret',
          osError: OSError('Authorization: secret-header', 12345),
        ),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client.get(),
      throwsA(
        isA<WebDavTransportException>()
            .having((e) => e.code, 'code', 'CONNECTION_FAILED')
            .having((e) => e.osErrorCode, 'OS code', 12345)
            .having(
              (e) => e.toString(),
              'safe text',
              isNot(contains('secret')),
            ),
      ),
    );
  });

  test(
    'truncated HTTP body identifies response stage without body leak',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) {
        socket.listen((_) async {
          socket.write(
            'HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nConnection: close\r\n\r\nsecret-body',
          );
          await socket.flush();
          await socket.close();
        });
      });
      final client = HttpWebDavTransport(
        endpointUrl: 'http://127.0.0.1:${server.port}/sync/',
        username: '',
        password: '',
        allowInsecureHttp: true,
      );
      addTearDown(client.close);
      await expectLater(
        client.get(),
        throwsA(
          isA<WebDavTransportException>()
              .having((e) => e.code, 'code', 'NETWORK_IO_FAILED')
              .having((e) => e.stage, 'stage', 'response')
              .having(
                (e) => e.toString(),
                'safe text',
                isNot(contains('secret-body')),
              ),
        ),
      );
    },
  );

  test(
    'unexpected transport errors do not masquerade as network failures',
    () async {
      final client = HttpWebDavTransport(
        endpointUrl: 'https://dav.example/sync/',
        username: 'alice',
        password: 'secret-password',
        httpClient: _ThrowingHttpClient(
          () => throw StateError('sentinel secret'),
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.get(),
        throwsA(
          isA<WebDavTransportException>()
              .having((e) => e.code, 'code', 'UNEXPECTED_ERROR')
              .having((e) => e.method, 'method', 'GET')
              .having((e) => e.stage, 'stage', 'connect')
              .having((e) => e.message, 'message', isNull)
              .having(
                (e) => e.toString(),
                'safe text',
                isNot(contains('sentinel secret')),
              ),
        ),
      );
    },
  );

  test('external WebDavSyncDocument schema constants remain unchanged', () {
    expect(webDavSyncDocumentFormat, 'webhtv-pc-sync');
    expect(webDavSyncSchemaVersion, 2);
  });

  test('HTTPS against untrusted certificate does not bypass validation and yields TLS_CERTIFICATE_FAILED', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-cert-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final keyPath = p.join(dir.path, 'key.pem');
    final certPath = p.join(dir.path, 'cert.pem');
    final certGen = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-keyout',
      keyPath,
      '-out',
      certPath,
      '-days',
      '1',
      '-nodes',
      '-subj',
      '/CN=127.0.0.1',
    ]);
    expect(certGen.exitCode, 0, reason: 'Local TLS fixture generation failed');
    final context = SecurityContext()
      ..useCertificateChain(certPath)
      ..usePrivateKey(keyPath);
    final tlsServer = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    addTearDown(tlsServer.close);
    var reachedAppHandler = false;
    tlsServer.listen((sock) {
      reachedAppHandler = true;
      sock.close();
    });

    final client = HttpWebDavTransport(
      endpointUrl: 'https://127.0.0.1:${tlsServer.port}/sync/',
      username: 'alice',
      password: 'secret-password',
      requestTimeout: const Duration(seconds: 3),
    );
    addTearDown(client.close);

    try {
      await client.get();
      fail('Expected TLS_CERTIFICATE_FAILED');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'TLS_CERTIFICATE_FAILED');
      expect(e.method, 'GET');
      expect(e.stage, 'connect');
      expect(reachedAppHandler, isFalse);
      _assertNoSecrets(e, [
        'alice',
        'secret-password',
        'CERTIFICATE_VERIFY_FAILED',
      ]);
    }
  });

  test('oversized response and truncated/malformed HTTP stream yield typed metadata without secrets', () async {
    final malformed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(malformed.close);
    malformed.listen((sock) {
      sock.listen((_) {
        sock.write('GARBAGE_NOT_HTTP secret-leak\r\n\r\n');
        sock.close();
      });
    });

    final badProtoClient = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:${malformed.port}/sync/',
      username: 'alice',
      password: 'secret-password',
      allowInsecureHttp: true,
    );
    addTearDown(badProtoClient.close);

    try {
      await badProtoClient.get();
      fail('Expected NETWORK_IO_FAILED');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'NETWORK_IO_FAILED');
      expect(e.method, 'GET');
      expect(e.stage, anyOf('request', 'response'));
      _assertNoSecrets(e, ['secret-leak', 'alice', 'secret-password']);
    }

    final oversized = await _serve((r) async {
      r.response.statusCode = 200;
      r.response.headers.set('etag', '"v1"');
      r.response.contentLength = webDavMaxDocumentBytes + 10;
      r.response.add(List<int>.filled(webDavMaxDocumentBytes + 10, 65));
      await r.response.close();
    });
    final bigClient = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:${oversized.port}/sync/',
      username: 'alice',
      password: 'secret-password',
      allowInsecureHttp: true,
    );
    addTearDown(bigClient.close);

    try {
      await bigClient.get();
      fail('Expected WEBDAV_DOC_TOO_LARGE');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'WEBDAV_DOC_TOO_LARGE');
      expect(e.method, 'GET');
      expect(e.stage, 'response');
      _assertNoSecrets(e, ['alice', 'secret-password']);
    }
  });

  test('timeout and cancel carry the active failing method without breaking abort behavior', () async {
    var reqArrived = Completer<void>();
    final slowServer = await _serve((r) async {
      if (!reqArrived.isCompleted) reqArrived.complete();
      r.response.statusCode = 200;
      r.response.headers.set('etag', '"v1"');
      r.response.write('{"version":1');
      await r.response.flush();
      await Future<void>.delayed(const Duration(seconds: 2));
      await r.response.close();
    });

    final timeoutClient = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:${slowServer.port}/sync/',
      username: 'u',
      password: 'p',
      allowInsecureHttp: true,
      requestTimeout: const Duration(milliseconds: 80),
    );
    addTearDown(timeoutClient.close);

    try {
      await timeoutClient.put(
        WebDavSyncDocument.empty(),
        WebDavFetchedDocument(
          document: WebDavSyncDocument.empty(),
          etag: '"v1"',
          exists: true,
        ),
      );
      fail('Expected WEBDAV_TIMEOUT');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'WEBDAV_TIMEOUT');
      expect(e.method, 'PUT');
      expect(e.stage, isNotEmpty);
    }

    final cancelClient = HttpWebDavTransport(
      endpointUrl: 'http://127.0.0.1:${slowServer.port}/sync/',
      username: 'u',
      password: 'p',
      allowInsecureHttp: true,
    );
    addTearDown(cancelClient.close);

    reqArrived = Completer<void>();
    final pending = cancelClient.get();
    await reqArrived.future;
    cancelClient.cancel();
    try {
      await pending;
      fail('Expected SYNC_CANCELLED');
    } on WebDavTransportException catch (e) {
      expect(e.code, 'SYNC_CANCELLED');
      expect(e.method, 'GET');
    }
  });
}

class _ThrowingHttpClient implements HttpClient {
  _ThrowingHttpClient(this.onOpenUrl);

  final Future<HttpClientRequest> Function() onOpenUrl;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => onOpenUrl();

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
