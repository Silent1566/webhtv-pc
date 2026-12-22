import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

Matcher hasCode(String value) =>
    throwsA(isA<WebDavSyncException>().having((e) => e.code, 'code', value));

Future<HttpServer> serve(Future<void> Function(HttpRequest) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    try {
      await handler(request);
    } on SocketException catch (_) {
      // Expected when client aborts slow/oversized stream.
    } on HttpException catch (_) {
      // Expected when client aborts incomplete HTTP stream.
    }
  });
  addTearDown(() => server.close(force: true));
  return server;
}

HttpWebDavTransport transport(
  HttpServer server, {
  Duration timeout = const Duration(seconds: 5),
}) {
  final value = HttpWebDavTransport(
    endpointUrl: ['https://127.0.0.1:', server.port, '/sync/'].join(),
    username: 'user',
    password: 'pass',
    allowLoopbackHttpForTest: true,
    overrideEndpointForTest: Uri.parse(
      ['http://127.0.0.1:', server.port, '/sync/webhtv-pc-sync-v1.json'].join(),
    ),
    requestTimeout: timeout,
  );
  addTearDown(value.close);
  return value;
}

void main() {
  test('normalization rejects userinfo/query/fragment/non-https and sets PC filename', () {
    expect(
      HttpWebDavTransport.normalizeEndpoint('https://dav.example/sync/').path,
      '/sync/webhtv-pc-sync-v1.json',
    );
    expect(
      HttpWebDavTransport.normalizeEndpoint('https://dav.example').path,
      '/webhtv-pc-sync-v1.json',
    );
    expect(
      () => HttpWebDavTransport.normalizeEndpoint('https://u:p@dav.example/'),
      hasCode('URL_CREDENTIALS_NOT_ALLOWED'),
    );
    expect(
      () => HttpWebDavTransport.normalizeEndpoint(
        'https://dav.example/?token=secret',
      ),
      hasCode('URL_QUERY_NOT_ALLOWED'),
    );
    expect(
      () =>
          HttpWebDavTransport.normalizeEndpoint('https://dav.example/#secret'),
      hasCode('URL_FRAGMENT_NOT_ALLOWED'),
    );
    expect(
      () => HttpWebDavTransport.normalizeEndpoint('http://dav.example/'),
      hasCode('HTTPS_WEBDAV_URL_REQUIRED'),
    );
    expect(
      HttpWebDavTransport.normalizeEndpoint(
        'http://192.168.1.50:5244/dav/',
        allowInsecureHttp: true,
      ).toString(),
      'http://192.168.1.50:5244/dav/webhtv-pc-sync-v1.json',
    );
  });

  test('Basic credentials reject colon in username and CRLF', () {
    expect(
      () => HttpWebDavTransport(
        endpointUrl: 'https://dav.example/',
        username: 'u:p',
        password: 'p',
      ),
      hasCode('INVALID_WEBDAV_CREDENTIALS'),
    );
    expect(
      () => HttpWebDavTransport(
        endpointUrl: 'https://dav.example/',
        username: 'u\r\nx',
        password: 'p',
      ),
      hasCode('INVALID_WEBDAV_CREDENTIALS'),
    );
    expect(
      () => HttpWebDavTransport(
        endpointUrl: 'https://dav.example/',
        username: 'u',
        password: 'p\nx',
      ),
      hasCode('INVALID_WEBDAV_CREDENTIALS'),
    );
  });

  test(
    'ETag handles quoted valid chars and rejects weak/wildcard/list/CRLF',
    () {
      for (final v in ['""', '"a,b"', r'"a\b"', '"!#~ÿ"', 'rev_123-abc']) {
        expect(HttpWebDavTransport.isUsableEtag(v), isTrue, reason: v);
      }
      for (final v in [
        'W/"x"',
        'w/"x"',
        '*',
        '"x", "y"',
        '"x',
        'x"',
        'a/b',
        '"a b"',
        '"a\r\nb"',
        ' x ',
        '"x"\r\n',
        null,
        '',
      ]) {
        expect(HttpWebDavTransport.isUsableEtag(v), isFalse, reason: '$v');
      }
    },
  );

  test(
    'GET rejects 206/html/unknown-format/weak-etag and cross-origin redirect',
    () async {
      var stolen = 0;
      final thief = await serve((r) async {
        stolen++;
        await r.response.close();
      });
      var mode = '206';
      final server = await serve((r) async {
        r.response.statusCode = mode == '302' ? 302 : 200;
        if (mode == '206') {
          r.response.statusCode = 206;
        }
        r.response.headers.set('etag', mode == 'weak' ? 'W/"v1"' : '"v1"');
        if (mode == 'html') {
          r.response.headers.contentType = ContentType.html;
          r.response.write('{"version":1}');
        } else if (mode == 'unknown') {
          r.response.write('{"format":"android","version":1}');
        } else if (mode == '302') {
          r.response.headers.set(
            'location',
            ['http://127.0.0.1:', thief.port, '/steal'].join(),
          );
        } else {
          r.response.write(WebDavSyncDocument.empty().encode());
        }
        await r.response.close();
      });
      await expectLater(transport(server).get(), hasCode('HTTP_206'));
      mode = '302';
      await expectLater(transport(server).get(), hasCode('HTTP_302'));
      expect(stolen, 0);
      mode = 'html';
      await expectLater(
        transport(server).get(),
        hasCode('WEBDAV_INVALID_RESPONSE'),
      );
      mode = 'unknown';
      await expectLater(
        transport(server).get(),
        hasCode('WEBDAV_INVALID_RESPONSE'),
      );
      mode = 'weak';
      await expectLater(
        transport(server).get(),
        hasCode('SERVER_NO_STRONG_ETAG'),
      );
    },
  );

  test('response size cap and total deadline abort stalled response', () async {
    var mode = 'large';
    final server = await serve((r) async {
      r.response.statusCode = 200;
      r.response.headers.set('etag', '"v1"');
      if (mode == 'large') {
        r.response.contentLength = webDavMaxDocumentBytes + 1;
        r.response.add(List<int>.filled(webDavMaxDocumentBytes + 1, 65));
      } else if (mode == 'chunkedLarge') {
        final chunk = List<int>.filled(1024 * 1024, 65);
        for (var i = 0; i < 5; i++) {
          r.response.add(chunk);
          await r.response.flush();
        }
      } else {
        r.response.write('{"version":1');
        await r.response.flush();
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      await r.response.close();
    });
    await expectLater(transport(server).get(), hasCode('WEBDAV_DOC_TOO_LARGE'));
    mode = 'chunkedLarge';
    await expectLater(transport(server).get(), hasCode('WEBDAV_DOC_TOO_LARGE'));
    mode = 'slow';
    await expectLater(
      transport(server, timeout: const Duration(milliseconds: 100)).get(),
      hasCode('WEBDAV_TIMEOUT'),
    );
  });

  test(
    'cancel aborts an in-flight slow response and blocks new calls',
    () async {
      final requestArrived = Completer<void>();
      final server = await serve((r) async {
        requestArrived.complete();
        r.response.statusCode = 200;
        r.response.headers.set('etag', '"v1"');
        r.response.write('{"version":1');
        await r.response.flush();
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      final remote = transport(server);
      final pending = remote.get();
      await requestArrived.future;
      remote.cancel();
      await expectLater(pending, hasCode('SYNC_CANCELLED'));
      await expectLater(remote.get(), hasCode('SYNC_CANCELLED'));
    },
  );

  test(
    'overrideEndpointForTest cannot bypass HTTPS in production or non-loopback',
    () {
      expect(
        () => HttpWebDavTransport(
          endpointUrl: 'https://dav.example/sync/',
          username: 'u',
          password: 'p',
          allowLoopbackHttpForTest: true,
          overrideEndpointForTest: Uri.parse(
            'http://127.0.0.1:8080/sync/webhtv-pc-sync-v1.json',
          ),
        ),
        hasCode('INVALID_TEST_ENDPOINT_OVERRIDE'),
      );
      expect(
        () => HttpWebDavTransport(
          endpointUrl: 'https://127.0.0.1:8080/sync/',
          username: 'u',
          password: 'p',
          allowLoopbackHttpForTest: false,
          overrideEndpointForTest: Uri.parse(
            'http://127.0.0.1:8080/sync/webhtv-pc-sync-v1.json',
          ),
        ),
        hasCode('INVALID_TEST_ENDPOINT_OVERRIDE'),
      );
    },
  );

  test(
    'GET 401/403/404 distinguish auth failure from missing document',
    () async {
      var status = 401;
      final server = await serve((r) async {
        r.response.statusCode = status;
        await r.response.close();
      });
      await expectLater(transport(server).get(), hasCode('HTTP_401'));
      status = 403;
      await expectLater(transport(server).get(), hasCode('HTTP_403'));
      status = 404;
      final missing = await transport(server).get();
      expect(missing.exists, isFalse);
      expect(missing.etag, isNull);
    },
  );

  test(
    'update sends If-Match and returns conflict on 412/409 without retry',
    () async {
      var putCount = 0;
      var status = 412;
      String? ifMatch;
      final server = await serve((r) async {
        if (r.method == 'PUT') {
          putCount++;
          ifMatch = r.headers.value('if-match');
          await r.drain<void>();
          r.response.statusCode = status;
        }
        await r.response.close();
      });
      final fetched = WebDavFetchedDocument(
        document: WebDavSyncDocument.empty(),
        etag: '"remote-v1"',
        exists: true,
      );
      expect(
        await transport(server).put(WebDavSyncDocument.empty(), fetched),
        isFalse,
      );
      status = 409;
      expect(
        await transport(server).put(WebDavSyncDocument.empty(), fetched),
        isFalse,
      );
      expect(putCount, 2);
      expect(ifMatch, '"remote-v1"');
    },
  );

  test(
    'create uses If-None-Match:* and verified strong ETag for MOVE Overwrite:F',
    () async {
      final methods = <String>[];
      String? exclusive;
      String? moveMatch;
      String? overwrite;
      String? destination;
      final body = WebDavSyncDocument.empty().encode();
      final server = await serve((r) async {
        methods.add(r.method);
        if (r.method == 'PUT') {
          exclusive = r.headers.value('if-none-match');
          await r.drain<void>();
          r.response.statusCode = 201;
        }
        if (r.method == 'GET') {
          r.response.headers.set('etag', '"tmp-strong"');
          r.response.write(body);
        }
        if (r.method == 'MOVE') {
          moveMatch = r.headers.value('if-match');
          overwrite = r.headers.value('overwrite');
          destination = r.headers.value('destination');
          r.response.statusCode = 201;
        }
        if (r.method == 'DELETE') {
          r.response.statusCode = 204;
        }
        await r.response.close();
      });
      expect(
        await transport(server).put(
          WebDavSyncDocument.empty(),
          WebDavFetchedDocument(
            document: WebDavSyncDocument.empty(),
            etag: null,
            exists: false,
          ),
        ),
        isTrue,
      );
      expect(exclusive, '*');
      expect(moveMatch, '"tmp-strong"');
      expect(overwrite, 'F');
      expect(destination, contains('webhtv-pc-sync-v1.json'));
      expect(methods, ['PUT', 'GET', 'MOVE']);
    },
  );

  test('create MOVE 412/409 race returns conflict and cleans up only proven-owned tmp with If-Match', () async {
    final methods = <String>[];
    String? deleteIfMatch;
    final body = WebDavSyncDocument.empty().encode();
    final server = await serve((r) async {
      methods.add(r.method);
      if (r.method == 'PUT') {
        await r.drain<void>();
        r.response.statusCode = 201;
      } else if (r.method == 'GET') {
        r.response.headers.set('etag', '"tmp-owned"');
        r.response.write(body);
      } else if (r.method == 'MOVE') {
        r.response.statusCode = 409;
      } else if (r.method == 'DELETE') {
        deleteIfMatch = r.headers.value('if-match');
        r.response.statusCode = 204;
      }
      await r.response.close();
    });
    expect(
      await transport(server).put(
        WebDavSyncDocument.empty(),
        WebDavFetchedDocument(
          document: WebDavSyncDocument.empty(),
          etag: null,
          exists: false,
        ),
      ),
      isFalse,
    );
    expect(deleteIfMatch, '"tmp-owned"');
    expect(methods, ['PUT', 'GET', 'MOVE', 'DELETE']);
  });

  test(
    'temporary creation race returns conflict without cleaning unowned path',
    () async {
      final methods = <String>[];
      final server = await serve((r) async {
        methods.add(r.method);
        r.response.statusCode = 412;
        await r.response.close();
      });
      expect(
        await transport(server).put(
          WebDavSyncDocument.empty(),
          WebDavFetchedDocument(
            document: WebDavSyncDocument.empty(),
            etag: null,
            exists: false,
          ),
        ),
        isFalse,
      );
      expect(methods, ['PUT']);
    },
  );

  test(
    'create requires If-None-Match:* and refuses DELETE on tmp mismatch',
    () async {
      final methods = <String>[];
      String? exclusive;
      final server = await serve((r) async {
        methods.add(r.method);
        if (r.method == 'PUT') {
          exclusive = r.headers.value('if-none-match');
          await r.drain<void>();
          r.response.statusCode = 201;
        }
        if (r.method == 'GET') {
          r.response.headers.set('etag', '"tmp1"');
          r.response.write('wrong document');
        }
        if (r.method == 'DELETE') {
          r.response.statusCode = 204;
        }
        await r.response.close();
      });
      await expectLater(
        transport(server).put(
          WebDavSyncDocument.empty(),
          WebDavFetchedDocument(
            document: WebDavSyncDocument.empty(),
            etag: null,
            exists: false,
          ),
        ),
        hasCode('WEBDAV_TEMP_VERIFICATION_FAILED'),
      );
      expect(exclusive, '*');
      expect(methods, ['PUT', 'GET']);
    },
  );

  test('raw fixture records fragmented header and body exactly once', () {
    final rawHeaders = <String>[];
    final reader = _RawRequestReader(rawHeaders);
    const head = 'PUT /sync/upload.tmp HTTP/1.1\r\nContent-Length: 4';
    expect(reader.add(ascii.encode('PUT /sync/upload.tmp HTTP/1.1\r')), isNull);
    expect(reader.add(ascii.encode('\nContent-Length: 4\r\n\r')), isNull);
    expect(rawHeaders, isEmpty);
    expect(reader.add(ascii.encode('\na')), isNull);
    expect(rawHeaders, isEmpty);
    expect(reader.add(ascii.encode('bc')), isNull);
    expect(rawHeaders, isEmpty);
    expect(reader.add(ascii.encode('d')), head);
    expect(rawHeaders, [head]);
    // A second callback while the response is awaiting flush must not re-handle it.
    expect(reader.add(ascii.encode('GET /ignored HTTP/1.1\r\n\r\n')), isNull);
    expect(rawHeaders, [head]);
  });

  test('raw fixture measures fragmented UTF-8 body by bytes', () {
    final rawHeaders = <String>[];
    final reader = _RawRequestReader(rawHeaders);
    final body = utf8.encode('雪é');
    final head =
        'PUT /sync/upload.tmp HTTP/1.1\r\nContent-Length: ${body.length}';
    expect(reader.add(ascii.encode('$head\r\n\r\n')), isNull);
    expect(reader.add(body.sublist(0, 1)), isNull);
    expect(reader.add(body.sublist(1, 3)), isNull);
    expect(reader.add(body.sublist(3)), head);
    expect(rawHeaders, [head]);
  });

  test('normal create and update send exact HTTP header casing and values', () async {
    final rawHeaders = <String>[];
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) async {
      final reader = _RawRequestReader(rawHeaders);
      late final StreamSubscription<List<int>> sub;
      sub = socket.listen((data) async {
        final head = reader.add(data);
        if (head == null) return;
        await sub.cancel();
        if (head.startsWith('PUT ') && head.contains('.tmp')) {
          socket.write(
            'HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
          );
        } else if (head.startsWith('GET ')) {
          final doc = WebDavSyncDocument.empty().encode();
          socket.write(
            'HTTP/1.1 200 OK\r\nETag: "t1"\r\nContent-Length: ${utf8.encode(doc).length}\r\nConnection: close\r\n\r\n$doc',
          );
        } else if (head.startsWith('MOVE ')) {
          socket.write(
            'HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
          );
        } else {
          socket.write(
            'HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
          );
        }
        await socket.flush();
        await socket.close();
      });
    });
    final client = HttpWebDavTransport(
      endpointUrl: ['https://127.0.0.1:', server.port, '/sync/'].join(),
      username: 'alice',
      password: 'secret',
      allowLoopbackHttpForTest: true,
      overrideEndpointForTest: Uri.parse(
        [
          'http://127.0.0.1:',
          server.port,
          '/sync/webhtv-pc-sync-v1.json',
        ].join(),
      ),
    );
    addTearDown(client.close);
    expect(
      await client.put(
        WebDavSyncDocument.empty(),
        WebDavFetchedDocument(
          document: WebDavSyncDocument.empty(),
          etag: null,
          exists: false,
        ),
      ),
      isTrue,
    );
    expect(
      await client.put(
        WebDavSyncDocument.empty(),
        WebDavFetchedDocument(
          document: WebDavSyncDocument.empty(),
          etag: '"v1"',
          exists: true,
        ),
      ),
      isTrue,
    );
    expect(rawHeaders.map((head) => head.split(' ').first), [
      'PUT',
      'GET',
      'MOVE',
      'PUT',
    ]);
    expect(
      rawHeaders[0],
      allOf(
        contains(
          'Authorization: Basic ${base64.encode(utf8.encode('alice:secret'))}\r\n',
        ),
        contains('If-None-Match: *'),
        contains('Content-Type: application/json; charset=utf-8'),
      ),
    );
    expect(
      rawHeaders[2],
      allOf(
        contains('Destination: '),
        contains('Overwrite: F'),
        contains('If-Match: "t1"'),
      ),
    );
    expect(
      rawHeaders[3],
      allOf(
        contains(
          'Authorization: Basic ${base64.encode(utf8.encode('alice:secret'))}\r\n',
        ),
        contains('If-Match: "v1"'),
        contains('Content-Type: application/json; charset=utf-8'),
      ),
    );
  });
  test(
    'cancel aborts pending openUrl immediately without waiting for deadline',
    () async {
      final openCalled = Completer<void>();
      final pendingOpen = Completer<HttpClientRequest>();
      var clientClosed = false;
      final fakeClient = _PendingOpenUrlHttpClient(
        onOpenUrl: () {
          if (!openCalled.isCompleted) openCalled.complete();
          return pendingOpen.future;
        },
        onClose: () {
          clientClosed = true;
        },
      );
      final remote = HttpWebDavTransport(
        endpointUrl: 'https://dav.example/sync/',
        username: 'user',
        password: 'pass',
        httpClient: fakeClient,
        requestTimeout: const Duration(seconds: 5),
      );
      addTearDown(remote.close);

      final pending = remote.get();
      await openCalled.future;
      remote.cancel();

      await expectLater(
        pending.timeout(const Duration(milliseconds: 100)),
        hasCode('SYNC_CANCELLED'),
      );
      expect(clientClosed, isFalse);

      final lateReq = _TrackingHttpClientRequest();
      pendingOpen.complete(lateReq);
      await Future<void>.delayed(Duration.zero);
      expect(lateReq.aborted, isTrue);
    },
  );

  test(
    'deadline aborts pending openUrl immediately on requestTimeout',
    () async {
      final openCalled = Completer<void>();
      final pendingOpen = Completer<HttpClientRequest>();
      final fakeClient = _PendingOpenUrlHttpClient(
        onOpenUrl: () {
          if (!openCalled.isCompleted) openCalled.complete();
          return pendingOpen.future;
        },
        onClose: () {},
      );
      final remote = HttpWebDavTransport(
        endpointUrl: 'https://dav.example/sync/',
        username: 'user',
        password: 'pass',
        httpClient: fakeClient,
        requestTimeout: const Duration(milliseconds: 60),
      );
      addTearDown(remote.close);

      final pending = remote.get();
      await openCalled.future;

      await expectLater(
        pending.timeout(const Duration(milliseconds: 300)),
        hasCode('WEBDAV_TIMEOUT'),
      );
      final lateReq = _TrackingHttpClientRequest();
      pendingOpen.complete(lateReq);
      await Future<void>.delayed(Duration.zero);
      expect(lateReq.aborted, isTrue);
    },
  );

  test(
    'Nutstore root /dav/ defaults to /dav/WebHTV/ while subpaths stay intact',
    () {
      expect(
        HttpWebDavTransport.normalizeEndpoint('https://dav.jianguoyun.com/dav/')
            .toString(),
        'https://dav.jianguoyun.com/dav/WebHTV/webhtv-pc-sync-v1.json',
      );
      expect(
        HttpWebDavTransport.normalizeEndpoint('https://dav.jianguoyun.com/dav')
            .toString(),
        'https://dav.jianguoyun.com/dav/WebHTV/webhtv-pc-sync-v1.json',
      );
      expect(
        HttpWebDavTransport.normalizeEndpoint(
          'https://dav.jianguoyun.com/dav/MySync/',
        ).toString(),
        'https://dav.jianguoyun.com/dav/MySync/webhtv-pc-sync-v1.json',
      );
    },
  );

  test('regular WebDAV retains restricted bare ETags', () {
    expect(HttpWebDavTransport.isUsableEtag('abc+123:rev=456'), isFalse);
    expect(HttpWebDavTransport.isUsableEtag('a' * 201), isFalse);
    expect(HttpWebDavTransport.isUsableEtag('a' * 200), isTrue);
    final dav = Uri.parse('https://dav.jianguoyun.com/dav/');
    bool accepts(String tag) =>
        HttpWebDavTransport.isUsableEtag(tag, endpoint: dav);
    expect(accepts('abc+123:rev=456'), isTrue);
    expect(accepts('a' * 1024), isTrue);
    expect(accepts('a' * 1025), isFalse);
    expect(accepts('W/"weak"'), isFalse);
    expect(accepts('*'), isFalse);
  });

  test(
    'a persistent missing parent is not a conflict and is retried only once',
    () async {
      final calls = <String>[];
      final server = await serve((request) async {
        calls.add(request.method);
        await request.drain<void>();
        if (request.method == 'MKCOL') {
          request.response.statusCode = 405;
        } else {
          request.response.statusCode = 409;
          request.response.write('<exception>AncestorsNotFound</exception>');
        }
        await request.response.close();
      });
      final client = transport(server);
      final empty = WebDavSyncDocument.empty();
      await expectLater(
        client.put(
          empty,
          WebDavFetchedDocument(document: empty, etag: null, exists: false),
        ),
        hasCode('HTTP_409'),
      );
      expect(calls, ['PUT', 'MKCOL', 'PUT']);
    },
  );

  test('GET 409 AncestorsNotFound treats remote as missing and PUT recursively MKCOLs parents', () async {
    const missingParentXml =
        '<d:error xmlns:d="DAV:" xmlns:s="http://ns.jianguoyun.com"><s:exception>AncestorsNotFound</s:exception></d:error>';
    final existingDirs = <String>{'/'};
    final requests = <String>[];
    String? storedBody;
    final server = await serve((request) async {
      requests.add('${request.method} ${request.uri.path}');
      if (request.method == 'GET' && request.uri.path.endsWith('.json')) {
        if (!existingDirs.contains('/dav/WebHTV/Nested/')) {
          request.response.statusCode = 409;
          request.response.write(missingParentXml);
          await request.response.close();
          return;
        }
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      if (request.method == 'MKCOL') {
        final segments = request.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .toList();
        final parent = segments.length <= 1
            ? '/'
            : '/${segments.sublist(0, segments.length - 1).join('/')}/';
        if (!existingDirs.contains(parent)) {
          request.response.statusCode = 409;
          request.response.write(missingParentXml);
          await request.response.close();
          return;
        }
        existingDirs.add('/${segments.join('/')}/');
        request.response.statusCode = 201;
        await request.response.close();
        return;
      }
      if (request.method == 'PUT') {
        storedBody = await utf8.decoder.bind(request).join();
        request.response.statusCode = 201;
        await request.response.close();
        return;
      }
      if (request.method == 'GET' && request.uri.path.endsWith('.tmp')) {
        request.response.statusCode = 200;
        request.response.headers.set('etag', '"tmp-v1"');
        request.response.write(storedBody ?? '');
        await request.response.close();
        return;
      }
      if (request.method == 'MOVE') {
        request.response.statusCode = 201;
        await request.response.close();
        return;
      }
      request.response.statusCode = 500;
      await request.response.close();
    });
    final client = HttpWebDavTransport(
      endpointUrl: [
        'https://127.0.0.1:',
        server.port,
        '/dav/WebHTV/Nested/',
      ].join(),
      username: 'user',
      password: 'pass',
      allowLoopbackHttpForTest: true,
      overrideEndpointForTest: Uri.parse(
        [
          'http://127.0.0.1:',
          server.port,
          '/dav/WebHTV/Nested/webhtv-pc-sync-v1.json',
        ].join(),
      ),
    );
    addTearDown(client.close);

    final fetched = await client.get();
    expect(fetched.exists, isFalse);
    expect(await client.put(WebDavSyncDocument.empty(), fetched), isTrue);
    expect(
      existingDirs,
      containsAll(['/dav/', '/dav/WebHTV/', '/dav/WebHTV/Nested/']),
    );
    expect(requests.where((r) => r.startsWith('MKCOL ')).toList(), [
      'MKCOL /dav/WebHTV/Nested/',
      'MKCOL /dav/WebHTV/',
      'MKCOL /dav/',
      'MKCOL /dav/WebHTV/',
      'MKCOL /dav/WebHTV/Nested/',
    ]);
  });

  test('PUT encountering 409 AncestorsNotFound creates parent dir and retries once', () async {
    const missingParentXml =
        '<error><exception>AncestorsNotFound</exception></error>';
    var dirCreated = false;
    String? storedBody;
    final server = await serve((request) async {
      if (request.method == 'MKCOL') {
        dirCreated = true;
        request.response.statusCode = 201;
        await request.response.close();
        return;
      }
      if (request.method == 'PUT') {
        if (!dirCreated) {
          request.response.statusCode = 409;
          request.response.write(missingParentXml);
          await request.response.close();
          return;
        }
        storedBody = await utf8.decoder.bind(request).join();
        request.response.statusCode = 201;
        await request.response.close();
        return;
      }
      if (request.method == 'GET') {
        request.response.statusCode = 200;
        request.response.headers.set('etag', '"tmp-v2"');
        request.response.write(storedBody ?? '');
        await request.response.close();
        return;
      }
      if (request.method == 'MOVE') {
        request.response.statusCode = 201;
        await request.response.close();
        return;
      }
      request.response.statusCode = 500;
      await request.response.close();
    });
    final client = transport(server);
    final ok = await client.put(
      WebDavSyncDocument.empty(),
      WebDavFetchedDocument(
        document: WebDavSyncDocument.empty(),
        etag: null,
        exists: false,
      ),
    );
    expect(ok, isTrue);
    expect(dirCreated, isTrue);
  });

  test('plain 409 without AncestorsNotFound still fails GET and marks PUT as conflict', () async {
    final server = await serve((request) async {
      request.response.statusCode = 409;
      request.response.write('<error>conflict</error>');
      await request.response.close();
    });
    final client = transport(server);
    await expectLater(client.get(), hasCode('HTTP_409'));
    final ok = await client.put(
      WebDavSyncDocument.empty(),
      WebDavFetchedDocument(
        document: WebDavSyncDocument.empty(),
        etag: null,
        exists: false,
      ),
    );
    expect(ok, isFalse);
  });
}

class _PendingOpenUrlHttpClient implements HttpClient {
  _PendingOpenUrlHttpClient({required this.onOpenUrl, required this.onClose});

  final Future<HttpClientRequest> Function() onOpenUrl;
  final void Function() onClose;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => onOpenUrl();

  @override
  void close({bool force = false}) => onClose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TrackingHttpClientRequest implements HttpClientRequest {
  bool aborted = false;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    aborted = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RawRequestReader {
  _RawRequestReader(this.rawHeaders);

  final List<String> rawHeaders;
  final _buffer = <int>[];
  bool _handled = false;

  String? add(List<int> data) {
    if (_handled) return null;
    _buffer.addAll(data);
    final text = latin1.decode(_buffer);
    final headerEnd = text.indexOf('\r\n\r\n');
    if (headerEnd < 0) return null;
    final head = text.substring(0, headerEnd);
    final lower = head.toLowerCase();
    final match = RegExp(r'content-length:\s*(\d+)').firstMatch(lower);
    final need = match == null ? 0 : int.parse(match.group(1)!);
    if (_buffer.length - headerEnd - 4 < need) return null;
    _handled = true;
    rawHeaders.add(head);
    return head;
  }
}
