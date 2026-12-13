import 'dart:async';
import 'dart:typed_data';

// Supplied by flutter_test; keep deterministic clock tests dependency-neutral.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:webhtv_pc/services/home_hero_poster_prewarmer.dart';

const _url = 'https://images.example/poster.png';
final _png = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3]);

http.StreamedResponse _response(List<int> bytes, {int status = 200}) =>
    http.StreamedResponse(Stream.value(bytes), status);

class _Client extends http.BaseClient {
  _Client(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handle(request);
  @override
  void close() => closed = true;
}

void main() {
  for (final entry in <String, Uint8List>{
    'PNG': _png,
    'JPEG': Uint8List.fromList([255, 216, 255, 224, 0, 1]),
    'WebP': Uint8List.fromList([82, 73, 70, 70, 8, 0, 0, 0, 87, 69, 66, 80, 1]),
  }.entries) {
    test('preserves raw ${entry.key} bytes and caches success', () async {
      var requests = 0;
      final loader = HomeHeroPosterPrewarmer(
        createClient: () => MockClient((request) async {
          requests++;
          return http.Response.bytes(entry.value, 200);
        }),
      );
      addTearDown(loader.dispose);
      expect(await loader.load(_url), orderedEquals(entry.value));
      expect(await loader.load(_url), orderedEquals(entry.value));
      expect(requests, 1);
    });
  }

  test('rejects unsafe or sensitive URLs before creating a client', () async {
    var clients = 0;
    final loader = HomeHeroPosterPrewarmer(
      createClient: () {
        clients++;
        return MockClient((_) async => http.Response.bytes(_png, 200));
      },
    );
    addTearDown(loader.dispose);
    for (final url in [
      'file:///poster.png',
      'https://user:pass@example.com/a',
      'https://example.com/a?token=private',
      'https://example.com/a?API_KEY=private',
      'not a url',
    ]) {
      expect(await loader.load(url), isNull);
    }
    expect(clients, 0);
  });

  test('canonicalizes header names and order but not values', () async {
    final seen = <Map<String, String>>[];
    final loader = HomeHeroPosterPrewarmer(
      createClient: () => MockClient((request) async {
        seen.add(Map.of(request.headers));
        return http.Response.bytes([..._png, seen.length], 200);
      }),
    );
    addTearDown(loader.dispose);
    final first = await loader.load(
      '$_url#fragment',
      headers: {'Referer': 'one', 'User-Agent': 'agent'},
    );
    expect(
      await loader.load(
        _url,
        headers: {'user-agent': 'agent', 'REFERER': 'one'},
      ),
      orderedEquals(first!),
    );
    final changed = await loader.load(
      _url,
      headers: {'referer': 'two', 'user-agent': 'agent'},
    );
    expect(changed, isNot(orderedEquals(first)));
    expect(seen, hasLength(2));
    expect(seen.last['referer'], 'two');
  });

  test(
    'shares the same ongoing request and snapshots caller headers',
    () async {
      final gate = Completer<http.StreamedResponse>();
      var clients = 0;
      Map<String, String>? sentHeaders;
      final loader = HomeHeroPosterPrewarmer(
        createClient: () {
          clients++;
          return _Client((request) {
            sentHeaders = Map.of(request.headers);
            return gate.future;
          });
        },
      );
      addTearDown(loader.dispose);
      final headers = {'Referer': 'one'};
      final first = loader.load(_url, headers: headers);
      headers['Referer'] = 'mutated';
      final second = loader.load(_url, headers: {'referer': 'one'});
      expect(identical(first, second), isTrue);
      gate.complete(_response(_png));
      expect(await first, orderedEquals(_png));
      expect(await second, orderedEquals(_png));
      expect(clients, 1);
      expect(sentHeaders!['referer'], 'one');
    },
  );

  test('changed headers do not share an ongoing request', () async {
    final gates = <Completer<http.StreamedResponse>>[];
    final loader = HomeHeroPosterPrewarmer(
      createClient: () => _Client((_) {
        final gate = Completer<http.StreamedResponse>();
        gates.add(gate);
        return gate.future;
      }),
    );
    addTearDown(loader.dispose);
    final first = loader.load(_url, headers: {'Referer': 'one'});
    final second = loader.load(_url, headers: {'referer': 'two'});
    expect(gates, hasLength(2));
    for (final gate in gates) {
      gate.complete(_response(_png));
    }
    expect(await first, orderedEquals(_png));
    expect(await second, orderedEquals(_png));
  });

  for (final bytes in <List<int>>[
    [],
    [137, 80, 78, 71],
    [137, 80, 78, 71, 0, 0, 0, 0],
    [71, 73, 70, 56, 57, 97],
    [82, 73, 70, 70, 0, 0, 0, 0, 78, 79, 80, 69],
  ]) {
    test('rejects malformed or unsupported image header $bytes', () async {
      final loader = HomeHeroPosterPrewarmer(
        createClient: () =>
            MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
      addTearDown(loader.dispose);
      expect(await loader.load(_url), isNull);
    });
  }

  for (final status in [199, 301, 404, 500]) {
    test('rejects HTTP $status without consuming the body', () async {
      var canceled = false;
      final body = StreamController<List<int>>(onCancel: () => canceled = true);
      final client = _Client(
        (_) async => http.StreamedResponse(body.stream, status),
      );
      final loader = HomeHeroPosterPrewarmer(createClient: () => client);
      addTearDown(loader.dispose);
      expect(await loader.load(_url), isNull);
      expect(client.closed, isTrue);
      expect(canceled, isTrue);
      await body.close();
    });
  }

  test('rejects declared oversize before consuming any chunks', () async {
    var canceled = false;
    final body = StreamController<List<int>>(onCancel: () => canceled = true);
    final client = _Client(
      (_) async => http.StreamedResponse(
        body.stream,
        200,
        contentLength: 1024 * 1024 + 1,
      ),
    );
    final loader = HomeHeroPosterPrewarmer(createClient: () => client);
    addTearDown(loader.dispose);
    expect(await loader.load(_url), isNull);
    expect(canceled, isTrue);
    expect(client.closed, isTrue);
    await body.close();
  });

  test('stops an oversized stream without waiting for end', () async {
    var canceled = false;
    final body = StreamController<List<int>>(onCancel: () => canceled = true);
    final client = _Client(
      (_) async => http.StreamedResponse(body.stream, 200),
    );
    final loader = HomeHeroPosterPrewarmer(createClient: () => client);
    final loading = loader.load(_url);
    body.add(_png);
    body.add(Uint8List(1024 * 1024));
    expect(await loading, isNull);
    expect(canceled, isTrue);
    expect(client.closed, isTrue);
    await body.close();
    loader.dispose();
  });

  test('accepts exactly one MiB with a split format header', () async {
    final bytes = Uint8List(1024 * 1024)..setRange(0, _png.length, _png);
    final loader = HomeHeroPosterPrewarmer(
      createClient: () => _Client(
        (_) async => http.StreamedResponse(
          Stream.fromIterable([bytes.sublist(0, 2), bytes.sublist(2)]),
          200,
          contentLength: bytes.length,
        ),
      ),
    );
    addTearDown(loader.dispose);
    expect(await loader.load(_url), orderedEquals(bytes));
  });

  test('rejects truncated declared body', () async {
    final loader = HomeHeroPosterPrewarmer(
      createClient: () => _Client(
        (_) async => http.StreamedResponse(
          Stream.value(_png),
          200,
          contentLength: _png.length + 1,
        ),
      ),
    );
    addTearDown(loader.dispose);
    expect(await loader.load(_url), isNull);
  });

  test(
    'returns null on factory, send, and body errors and allows retry',
    () async {
      var attempt = 0;
      final loader = HomeHeroPosterPrewarmer(
        createClient: () {
          attempt++;
          if (attempt == 1) throw StateError('factory');
          return _Client((_) async {
            if (attempt == 2) throw StateError('send');
            if (attempt == 3) {
              return http.StreamedResponse(
                Stream.error(StateError('body')),
                200,
              );
            }
            return _response(_png);
          });
        },
      );
      addTearDown(loader.dispose);
      for (var i = 0; i < 3; i++) {
        expect(await loader.load(_url), isNull);
      }
      expect(await loader.load(_url), orderedEquals(_png));
    },
  );

  test('times out before headers, aborts, and absorbs late errors', () {
    fakeAsync((time) {
      final gate = Completer<http.StreamedResponse>();
      var aborted = false;
      final client = _Client((request) {
        (request as http.Abortable).abortTrigger!.then((_) => aborted = true);
        return gate.future;
      });
      final loader = HomeHeroPosterPrewarmer(createClient: () => client);
      final loading = loader.load(_url);
      time.elapse(const Duration(milliseconds: 1999));
      expect(client.closed, isFalse);
      time.elapse(const Duration(milliseconds: 1));
      _expectResult(loading, isNull, time);
      expect(client.closed, isTrue);
      expect(aborted, isTrue);
      expect(time.nonPeriodicTimerCount, 0);
      gate.completeError(StateError('late send'));
      time.flushMicrotasks();
      loader.dispose();
    });
  });

  test('whole-request deadline also cancels a stalled body', () {
    fakeAsync((time) {
      var canceled = false;
      final body = StreamController<List<int>>(onCancel: () => canceled = true);
      final client = _Client(
        (_) async => http.StreamedResponse(body.stream, 200),
      );
      final loader = HomeHeroPosterPrewarmer(createClient: () => client);
      final loading = loader.load(_url);
      time.flushMicrotasks();
      body.add(_png);
      time.elapse(const Duration(seconds: 2));
      _expectResult(loading, isNull, time);
      expect(canceled, isTrue);
      expect(client.closed, isTrue);
      expect(time.nonPeriodicTimerCount, 0);
      unawaited(body.close());
      loader.dispose();
      time.flushMicrotasks();
    });
  });

  test(
    'clear cancels all pending requests and allows load-clear-load retry',
    () {
      fakeAsync((time) {
        final clients = <_Client>[];
        final gates = <Completer<http.StreamedResponse>>[];
        final loader = HomeHeroPosterPrewarmer(
          createClient: () {
            final gate = Completer<http.StreamedResponse>();
            gates.add(gate);
            final client = _Client((_) => gate.future);
            clients.add(client);
            return client;
          },
        );
        final old = loader.load(_url);
        final other = loader.load('https://images.example/other.png');
        loader.clear();
        _expectResult(old, isNull, time);
        _expectResult(other, isNull, time);
        expect(clients.every((client) => client.closed), isTrue);
        expect(time.nonPeriodicTimerCount, 0);
        final fresh = loader.load(_url);
        gates[0].complete(_response([..._png, 99]));
        gates[1].completeError(StateError('late clear error'));
        gates[2].complete(_response(_png));
        _expectResult(fresh, orderedEquals(_png), time);
        _expectResult(loader.load(_url), orderedEquals(_png), time);
        expect(clients, hasLength(3));
        expect(time.nonPeriodicTimerCount, 0);
        loader.dispose();
      });
    },
  );

  test('dispose permanently rejects loads and discards late responses', () {
    fakeAsync((time) {
      final gate = Completer<http.StreamedResponse>();
      final client = _Client((_) => gate.future);
      var clients = 0;
      final loader = HomeHeroPosterPrewarmer(
        createClient: () {
          clients++;
          return client;
        },
      );
      final loading = loader.load(_url);
      loader.dispose();
      loader.clear();
      _expectResult(loading, isNull, time);
      _expectResult(loader.load(_url), isNull, time);
      expect(client.closed, isTrue);
      var canceled = false;
      final late = StreamController<List<int>>(onCancel: () => canceled = true);
      gate.complete(http.StreamedResponse(late.stream, 200));
      time.flushMicrotasks();
      expect(canceled, isTrue);
      unawaited(late.close());
      time.flushMicrotasks();
      expect(clients, 1);
      expect(time.nonPeriodicTimerCount, 0);
      loader.dispose();
    });
  });

  test('clear drops cached bytes', () async {
    var requests = 0;
    final loader = HomeHeroPosterPrewarmer(
      createClient: () => MockClient((_) async {
        requests++;
        return http.Response.bytes(_png, 200);
      }),
    );
    addTearDown(loader.dispose);
    expect(await loader.load(_url), orderedEquals(_png));
    loader.clear();
    expect(await loader.load(_url), orderedEquals(_png));
    expect(requests, 2);
  });

  test('every failure path and success cancels its deadline timer', () {
    fakeAsync((time) {
      final responses = <Future<http.StreamedResponse> Function()>[
        () async => _response(_png),
        () async => _response(_png, status: 500),
        () async => _response([1, 2, 3]),
        () async => _response(Uint8List(1024 * 1024 + 1)),
        () async =>
            http.StreamedResponse(Stream.error(StateError('body')), 200),
        () => Future.error(StateError('send')),
      ];
      for (var i = 0; i < responses.length; i++) {
        final loader = HomeHeroPosterPrewarmer(
          createClient: () => _Client((_) => responses[i]()),
        );
        _expectResult(
          loader.load(_url),
          i == 0 ? orderedEquals(_png) : isNull,
          time,
        );
        expect(time.nonPeriodicTimerCount, 0);
        loader.dispose();
      }
    });
  });

  for (final length in ['invalid', '-1', '1048577']) {
    test('rejects malformed or oversized content-length $length', () async {
      final loader = HomeHeroPosterPrewarmer(
        createClient: () => _Client(
          (_) async => http.StreamedResponse(
            Stream.value(_png),
            200,
            headers: {'content-length': length},
          ),
        ),
      );
      addTearDown(loader.dispose);
      expect(await loader.load(_url), isNull);
    });
  }

  test('clear also cancels an already streaming response', () {
    fakeAsync((time) {
      var canceled = false;
      final stream = StreamController<List<int>>(
        onCancel: () => canceled = true,
      );
      final client = _Client(
        (_) async => http.StreamedResponse(stream.stream, 200),
      );
      final loader = HomeHeroPosterPrewarmer(createClient: () => client);
      final loading = loader.load(_url);
      time.flushMicrotasks();
      stream.add(_png);
      time.flushMicrotasks();
      loader.clear();
      _expectResult(loading, isNull, time);
      expect(canceled, isTrue);
      expect(client.closed, isTrue);
      expect(time.nonPeriodicTimerCount, 0);
      unawaited(stream.close());
      time.flushMicrotasks();
      loader.dispose();
    });
  });

  test(
    'keeps at most twelve one-MiB entries and refreshes cache recency',
    () async {
      var requests = 0;
      final bytes = Uint8List(1024 * 1024)..setRange(0, _png.length, _png);
      final loader = HomeHeroPosterPrewarmer(
        createClient: () => MockClient((_) async {
          requests++;
          return http.Response.bytes(bytes, 200);
        }),
      );
      addTearDown(loader.dispose);
      for (var i = 0; i < 12; i++) {
        expect(await loader.load('https://images.example/$i.png'), isNotNull);
      }
      expect(await loader.load('https://images.example/0.png'), isNotNull);
      expect(await loader.load('https://images.example/12.png'), isNotNull);
      expect(requests, 13);
      expect(await loader.load('https://images.example/0.png'), isNotNull);
      expect(requests, 13);
      expect(await loader.load('https://images.example/1.png'), isNotNull);
      expect(requests, 14);
    },
  );
}

void _expectResult(Future<Uint8List?> future, Matcher matcher, FakeAsync time) {
  var completed = false;
  future.then((value) {
    completed = true;
    expect(value, matcher);
  });
  time.flushMicrotasks();
  expect(completed, isTrue);
}
