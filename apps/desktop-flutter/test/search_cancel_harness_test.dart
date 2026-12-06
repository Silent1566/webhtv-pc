import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/search_cancel_harness.dart';

void main() {
  test('close drains a request with an incomplete HTTP body', () async {
    final fixture = _ObservedHarness();
    await fixture.start();
    Future<void>? closing;
    addTearDown(() => closing ??= fixture.close());

    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      fixture.server.port,
    );
    final disconnected = socket.drain<void>();
    addTearDown(socket.destroy);
    socket.write(
      'POST /sent HTTP/1.1\r\n'
      'Host: 127.0.0.1\r\n'
      'Content-Length: 64\r\n\r\n'
      '{"id":',
    );
    await socket.flush();
    await fixture.requestStarted.future.timeout(searchCancelBound);
    expect(fixture.sent, isEmpty);

    closing = fixture.close();
    await closing!.timeout(searchCancelBound);
    await disconnected.timeout(searchCancelBound);
    expect(fixture.sent, isEmpty);
    expect(await fixture.root.exists(), isFalse);
  });

  test('an incomplete body remains an error before shutdown', () async {
    final fixture = _ObservedHarness();
    final failure = Completer<Object>();
    final testZone = Zone.current;
    await runZonedGuarded(fixture.start, (error, stack) {
      if (!failure.isCompleted) {
        failure.complete(error);
      } else {
        testZone.handleUncaughtError(error, stack);
      }
    });
    addTearDown(fixture.close);

    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      fixture.server.port,
    );
    addTearDown(socket.destroy);
    socket.write(
      'POST /sent HTTP/1.1\r\n'
      'Host: 127.0.0.1\r\n'
      'Content-Length: 64\r\n\r\n'
      '{"id":',
    );
    await socket.flush();
    await fixture.requestStarted.future.timeout(searchCancelBound);
    socket.destroy();

    expect(
      await failure.future.timeout(searchCancelBound),
      isA<HttpException>()
          .having(
            (error) => error.message,
            'message',
            'Connection closed while receiving data',
          )
          .having((error) => error.uri, 'uri', Uri.parse('/sent')),
    );
    expect(fixture.sent, isEmpty);
    expect(await fixture.root.exists(), isTrue);
  });

  test('malformed JSON remains an error before shutdown', () async {
    final fixture = _ObservedHarness();
    final failure = Completer<Object>();
    final testZone = Zone.current;
    await runZonedGuarded(fixture.start, (error, stack) {
      if (!failure.isCompleted) {
        failure.complete(error);
      } else {
        testZone.handleUncaughtError(error, stack);
      }
    });
    addTearDown(fixture.close);

    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      fixture.server.port,
    );
    addTearDown(socket.destroy);
    socket.write(
      'POST /sent HTTP/1.1\r\n'
      'Host: 127.0.0.1\r\n'
      'Content-Length: 1\r\n\r\n'
      '{',
    );
    await socket.flush();
    expect(
      await failure.future.timeout(searchCancelBound),
      isA<FormatException>(),
    );
    expect(fixture.sent, isEmpty);
    expect(await fixture.root.exists(), isTrue);
  });
}

class _ObservedHarness extends SearchCancelHarness {
  final requestStarted = Completer<void>();

  @override
  set server(HttpServer value) {
    super.server = _ObservedServer(value, requestStarted);
  }
}

class _ObservedServer implements HttpServer {
  _ObservedServer(this._server, this._requestStarted);

  final HttpServer _server;
  final Completer<void> _requestStarted;

  @override
  int get port => _server.port;

  @override
  StreamSubscription<HttpRequest> listen(
    void Function(HttpRequest)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _server.listen(
    (request) {
      onData?.call(request);
      if (!_requestStarted.isCompleted) _requestStarted.complete();
    },
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<void> close({bool force = false}) async {
    await _server.close(force: force);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
