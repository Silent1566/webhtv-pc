import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/ipc_protocol.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/core/startup_probe.dart';
import 'package:webhtv_pc/services/sidecar_runtime.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/spider_process.dart';
import 'package:webhtv_pc/services/spider_registry.dart';
import 'package:webhtv_pc/services/spider_router.dart';
import 'package:webhtv_pc/services/storage.dart';

class _Probe implements StartupProbe {
  final timings = <(Enum, int)>[];
  StartupWait? waiting;
  Iterable<Enum> get stages => timings.map((t) => t.$1);

  @override
  T measure<T>(StartupTask task, T Function() action) {
    final watch = Stopwatch()..start();
    try {
      final result = action();
      if (result is Future) fail('$task must be synchronous');
      return result;
    } finally {
      timings.add((task, watch.elapsedMicroseconds));
    }
  }

  @override
  Future<T> waitFor<T>(StartupWait stage, Future<T> Function() action) async {
    waiting = stage;
    final watch = Stopwatch()..start();
    try {
      return await action();
    } finally {
      timings.add((stage, watch.elapsedMicroseconds));
      waiting = null;
    }
  }

  Future<T> run<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {StartupProbe: this});
}

SiteService _service(Site site, SpiderRouter router) {
  final database = AppDatabase.inMemory();
  addTearDown(database.dispose);
  addTearDown(router.dispose);
  return SiteService(
    appConfig: AppConfig(sites: [site]),
    router: router,
    database: database,
  );
}

final _http = Site(
  key: 'fixture',
  name: 'Test',
  type: SiteType.jsonApi,
  api: 'https://fixture.invalid/api',
);

Map<String, Object?> _homeData() => {
  'class': [
    {'type_id': 1, 'type_name': '分类'},
  ],
  'list': [
    for (var i = 1; i <= 97; i++)
      {'vod_id': i, 'vod_name': '合成$i', 'vod_pic': '/$i.jpg'},
  ],
};

final _sidecar = Site(
  key: 'fixture',
  name: 'Test',
  type: SiteType.spider,
  api: 'fixture',
);

class _Host extends Fake implements SpiderHost {
  final started = Completer<void>();
  final response = Completer<Object?>();
  bool abandoned = false;

  @override
  Null get proxyHttp => null;

  @override
  Future<Object?> call(
    String method, {
    Map<String, Object?> params = const {},
    Duration? deadline,
    String? requestId,
  }) {
    started.complete();
    return response.future;
  }

  @override
  bool abandon(String id) => abandoned = true;
}

class _Supervisor extends Fake implements SpiderHostSupervisor {
  _Supervisor(this.host);
  final _Host host;

  @override
  SpiderHost hostFor(String siteKey) => host;
}

class _Router extends SpiderRouter {
  _Router(this.runtime)
    : super(client: HttpApiClient(), globalHeaders: const []);
  final SidecarRuntime runtime;

  @override
  SiteRuntime runtimeFor(Site site) => runtime;
}

SiteService _sidecarService(_Host host) {
  final runtime = SidecarRuntime(
    site: _sidecar,
    spider: LocalSpider(
      manifest: SpiderManifest(
        key: _sidecar.key,
        name: _sidecar.name,
        runtime: 'js',
        entry: 'fixture',
        capabilities: const [SpiderMethod.home],
      ),
      manifestPath: '',
      rootDir: '',
      entryPath: '',
    ),
    command: const LocalSpiderCommand(executable: '', arguments: []),
    supervisor: _Supervisor(host),
  );
  return _service(_sidecar, _Router(runtime));
}

Matcher _throwsKind(AppErrorKind kind) =>
    throwsA(isA<AppError>().having((e) => e.kind, 'kind', kind));

void main() {
  for (final delayMs in [0, 40]) {
    test(
      'HTTP 97 items, body delay ${delayMs}ms: wait then sync stages',
      () async {
        final probe = _Probe();
        final bytes = utf8.encode(jsonEncode(_homeData()));
        StartupWait? beforeLastChunk;
        Stream<List<int>> body() async* {
          yield bytes.sublist(0, 1);
          if (delayMs != 0) {
            await Future<void>.delayed(Duration(milliseconds: delayMs));
          }
          beforeLastChunk = probe.waiting;
          yield bytes.sublist(1);
        }

        final client = MockClient.streaming(
          (_, _) async => http.StreamedResponse(body(), 200),
        );
        final service = _service(
          _http,
          SpiderRouter(
            client: HttpApiClient(client: client),
            globalHeaders: const [],
          ),
        );
        final call = await probe.run(() => service.home(_http));
        expect(call.value.classes.single.typeName, '分类');
        expect(call.value.list, hasLength(97));
        expect(call.value.list.first.vodName, '合成1');
        expect(call.value.list.last.vodId, '97');
        expect(call.value.list.last.vodPic, 'https://fixture.invalid/97.jpg');
        final health = service.database!.siteHealth().single;
        expect((health.homeOk, health.homeTotal), (1, 1));
        expect(probe.stages, [
          StartupWait.httpResponse,
          StartupTask.httpDecode,
          StartupTask.httpParse,
          StartupTask.siteHealth,
        ]);
        expect(beforeLastChunk, StartupWait.httpResponse);
        debugPrint('HTTP 97 delay=${delayMs}ms us=${probe.timings}');
      },
    );
  }

  test('malformed HTTP still records one failed health sample', () async {
    final probe = _Probe();
    final client = MockClient((_) async => http.Response('{', 200));
    final service = _service(
      _http,
      SpiderRouter(
        client: HttpApiClient(client: client),
        globalHeaders: const [],
      ),
    );
    await expectLater(
      probe.run(() => service.home(_http)),
      _throwsKind(AppErrorKind.siteParse),
    );
    final health = service.database!.siteHealth().single;
    expect((health.homeOk, health.homeTotal), (0, 1));
    expect(health.lastError, isNotEmpty);
    expect(probe.stages, [
      StartupWait.httpResponse,
      StartupTask.httpDecode,
      StartupTask.httpParse,
      StartupTask.siteHealth,
    ]);
  });

  test('sidecar waits for IPC before parsing the 97-item envelope', () async {
    final probe = _Probe();
    final host = _Host();
    final service = _sidecarService(host);
    final pending = probe.run(() => service.home(_sidecar));
    await host.started.future;
    final waiting = probe.waiting;
    host.response.complete({'code': 0, 'data': _homeData()});
    final call = await pending;
    expect(call.value.list, hasLength(97));
    expect(call.value.list.last.vodName, '合成97');
    expect(call.value.list.last.vodPic, '/97.jpg');
    final health = service.database!.siteHealth().single;
    expect((health.homeOk, health.homeTotal), (1, 1));
    expect(probe.stages, [
      StartupWait.sidecarResponse,
      StartupTask.sidecarParse,
      StartupTask.siteHealth,
    ]);
    expect(waiting, StartupWait.sidecarResponse);
    debugPrint('sidecar 97 us=${probe.timings}');
  });

  for (final (name, value, error) in const <(String, Object, AppErrorKind)>[
    ('non-object', [], AppErrorKind.siteParse),
    // The parser checks the encoded prefix even for a decoded IPC map.
    ('HTML marker', {'note': '<body>'}, AppErrorKind.siteParse),
    ('invalid JSON number', {'note': double.infinity}, AppErrorKind.unknown),
    ('business error', {'code': 7}, AppErrorKind.siteBusiness),
  ]) {
    test('sidecar $name reports failure once', () async {
      final probe = _Probe();
      final host = _Host()..response.complete(value);
      final service = _sidecarService(host);
      await expectLater(
        probe.run(() => service.home(_sidecar)),
        _throwsKind(error),
      );
      final health = service.database!.siteHealth().single;
      expect((health.homeOk, health.homeTotal), (0, 1));
      expect(health.lastError, isNotEmpty);
      expect(probe.stages, [
        StartupWait.sidecarResponse,
        StartupTask.sidecarParse,
        StartupTask.siteHealth,
      ]);
    });
  }

  test(
    'sidecar cancellation drops late results without a health sample',
    () async {
      final probe = _Probe();
      final host = _Host();
      final service = _sidecarService(host);
      final cancellation = RequestCancellation();
      final cancelled = expectLater(
        probe.run(() => service.home(_sidecar, cancellation: cancellation)),
        _throwsKind(AppErrorKind.siteCancelled),
      );
      await host.started.future;
      cancellation.cancel();
      await cancelled;
      host.response.complete(_homeData());
      await Future<void>.delayed(Duration.zero);
      expect(host.abandoned, isTrue);
      expect(service.database!.siteHealth(), isEmpty);
      expect(probe.stages, [StartupWait.sidecarResponse]);
    },
  );

  test(
    'HTTP cancellation skips decoding and health even on late body',
    () async {
      final probe = _Probe();
      final started = Completer<void>();
      final response = Completer<http.Response>();
      final client = MockClient((_) {
        started.complete();
        return response.future;
      });
      final service = _service(
        _http,
        SpiderRouter(
          client: HttpApiClient(client: client),
          globalHeaders: const [],
        ),
      );
      final cancellation = RequestCancellation();
      final cancelled = expectLater(
        probe.run(() => service.home(_http, cancellation: cancellation)),
        _throwsKind(AppErrorKind.siteCancelled),
      );
      await started.future;
      cancellation.cancel();
      await cancelled;
      response.complete(http.Response('{}', 200));
      await Future<void>.delayed(Duration.zero);
      expect(service.database!.siteHealth(), isEmpty);
      expect(probe.stages, [StartupWait.httpResponse]);
    },
  );
}
