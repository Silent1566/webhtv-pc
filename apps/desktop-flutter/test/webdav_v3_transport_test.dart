import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

Future<ServerSocket> _server() =>
    ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
String _endpoint(ServerSocket server) =>
    'http://127.0.0.1:${server.port}/sync.json';
Uint8List _document() =>
    Uint8List.fromList(utf8.encode(WebDavSyncDocument.empty().encode()));

void main() {
  test(
    'v3 creates a missing collection before publishing an inline master',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final calls = <String>[];
      server.listen((request) async {
        calls.add('${request.method} ${request.uri.path}');
        await request.drain<void>();
        if (request.method == 'GET') {
          request.response.statusCode = HttpStatus.conflict;
          request.response.write('<exception>AncestorsNotFound</exception>');
        } else {
          request.response.statusCode = HttpStatus.created;
        }
        await request.response.close();
      });
      final transport = HttpWebDavTransport(
        endpointUrl: 'http://127.0.0.1:${server.port}/dav/series/',
        username: '',
        password: '',
        allowInsecureHttp: true,
      );
      addTearDown(transport.close);
      const name = 'dottyback-plain-v3';
      final current = await transport.fetchMaster(name, maxBytes: 1024);
      expect(current.exists, isFalse);
      expect(
        await transport.publishMaster(
          name,
          Uint8List.fromList([1]),
          current,
          maxBytes: 1024,
        ),
        isTrue,
      );
      expect(calls, [
        'GET /dav/series/$name',
        'MKCOL /dav/series/',
        'PUT /dav/series/$name',
      ]);
    },
  );

  test(
    'v3 resolves both master and object inside the Android collection',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final paths = <String>[];
      server.listen((request) async {
        paths.add(request.uri.path);
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      final transport = HttpWebDavTransport(
        endpointUrl: 'http://127.0.0.1:${server.port}/dav/series',
        username: '',
        password: '',
        allowInsecureHttp: true,
      );
      addTearDown(transport.close);
      const id = '11111111-1111-4111-8111-111111111111';
      await transport.fetchMaster('dottyback-plain-v3', maxBytes: 1024);
      await transport.fetchObject(id, maxBytes: 1024);
      expect(paths, ['/dav/series/dottyback-plain-v3', '/dav/series/$id']);
    },
  );

  test('READ_INDEX retries one pre-status disconnect and succeeds', () async {
    final server = await _server();
    var requests = 0;
    final body = _document();
    server.listen((socket) {
      requests++;
      final number = requests;
      var replied = false;
      socket.listen((data) {
        if (replied || !String.fromCharCodes(data).contains('\r\n\r\n')) return;
        replied = true;
        if (number == 1) {
          socket.destroy();
          return;
        }
        socket.add(
          utf8.encode(
            'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\nETag: "first"\r\nConnection: close\r\n\r\n',
          ),
        );
        socket.add(body);
        socket.close();
      });
    });
    final transport = HttpWebDavTransport(
      endpointUrl: _endpoint(server),
      username: '',
      password: '',
      allowInsecureHttp: true,
      requestTimeout: const Duration(seconds: 2),
    );
    addTearDown(() {
      transport.close();
      server.close();
    });
    final result = await transport.get();
    expect(result.exists, isTrue);
    expect(requests, 2);
  });

  test('READ_INDEX does not retry a body failure after HTTP 200', () async {
    final server = await _server();
    var requests = 0;
    server.listen((socket) {
      requests++;
      var replied = false;
      socket.listen((data) {
        if (replied || !String.fromCharCodes(data).contains('\r\n\r\n')) return;
        replied = true;
        socket.add(
          utf8.encode(
            'HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nConnection: close\r\n\r\n{}',
          ),
        );
        socket.destroy();
      });
    });
    final transport = HttpWebDavTransport(
      endpointUrl: _endpoint(server),
      username: '',
      password: '',
      allowInsecureHttp: true,
      requestTimeout: const Duration(seconds: 2),
    );
    addTearDown(() {
      transport.close();
      server.close();
    });
    await expectLater(
      transport.get(),
      throwsA(isA<WebDavTransportException>()),
    );
    expect(requests, 1);
  });

  test('READ_INDEX does not retry HTTP status errors', () async {
    final server = await _server();
    var requests = 0;
    server.listen((socket) {
      requests++;
      var replied = false;
      socket.listen((data) {
        if (replied || !String.fromCharCodes(data).contains('\r\n\r\n')) return;
        replied = true;
        socket.add(
          utf8.encode(
            'HTTP/1.1 503 Busy\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
          ),
        );
        socket.close();
      });
    });
    final transport = HttpWebDavTransport(
      endpointUrl: _endpoint(server),
      username: '',
      password: '',
      allowInsecureHttp: true,
      requestTimeout: const Duration(seconds: 2),
    );
    addTearDown(() {
      transport.close();
      server.close();
    });
    await expectLater(
      transport.get(),
      throwsA(isA<WebDavTransportException>()),
    );
    expect(requests, 1);
  });
}
