import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/cat_http.dart';
import 'package:webhtv_pc/core/ipc_protocol.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/services/cancellable_probe_runtime.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/node_runtime.dart';
import 'package:webhtv_pc/services/sidecar_runtime.dart';
import 'package:webhtv_pc/services/spider_process.dart';
import 'package:webhtv_pc/services/spider_registry.dart';
import 'package:webhtv_pc/services/spider_router.dart';

import 'support/probe_cancel_harness.dart';
import 'support/site_check_host.dart';

void main() {
  for (final cat in [false, true]) {
    for (final detail in [true, false]) {
      test(
        '${cat ? "Cat" : "HTTP"} ${detail ? "detail" : "play"} request abort leaves peer and shared client alive',
        () async {
          final server = await ProbeWireServer.start();
          final router = SpiderRouter(
            client: HttpApiClient(),
            catHttpClient: CatHttpClient(),
            globalHeaders: const [],
          );
          addTearDown(() async {
            router.dispose();
            await server.close();
          });
          Site site(String key) => Site(
            key: key,
            name: key,
            type: cat ? 3 : 4,
            api: cat ? '${server.api(key)}/spider' : server.api(key),
            searchable: true,
          );
          final target = site('target');
          final peer = site('peer');
          final runtime = router.runtimeFor(target);
          final token = RequestCancellation();
          expect(runtime, isA<CancellableDetailProbeRuntime>());
          expect(runtime, isA<DiagnosticPlayRuntime>());
          if (cat && !detail) {
            await expectLater(
              (runtime as DiagnosticPlayRuntime).playDiagnostic(
                target,
                episodeTarget: 'opaque',
                cancellation: token,
                isCurrent: () => true,
              ),
              throwsA(anything),
            );
            expect(server.requests, isEmpty);
            return;
          }
          final operation = detail
              ? (runtime as CancellableDetailProbeRuntime).detailCancellable(
                  target,
                  'leaf',
                  cancellation: token,
                )
              : (runtime as DiagnosticPlayRuntime).playDiagnostic(
                  target,
                  episodeTarget: 'opaque',
                  flag: 'original',
                  cancellation: token,
                  isCurrent: () => true,
                );
          final stopped = expectLater(operation, throwsA(anything));
          final waitingPeer = router.runtimeFor(peer).home(peer);
          final wire = await server
              .received('target')
              .timeout(const Duration(seconds: 5));
          await server.received('peer').timeout(const Duration(seconds: 5));
          if (!detail && cat) expect(jsonDecode(wire.body)['flag'], 'original');
          token.cancel();
          await stopped;
          await server
              .disconnected('target')
              .timeout(const Duration(seconds: 5));
          server.complete('peer');
          expect((await waitingPeer).list.single.vodId, 'wire-id');
        },
      );
    }
  }
  final node = NodeRuntimeResolver.resolve();
  if (node == null) {
    test('isolated IPC probes need Node fixture', () {}, skip: 'No Node');
    return;
  }
  late Directory root;
  late SpiderHostSupervisor supervisor;
  late SidecarRuntime rt;
  late HttpServer observer;
  late StreamController<Map<String, dynamic>> frames;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('site-check-ipc-');
    frames = StreamController<Map<String, dynamic>>.broadcast(sync: true);
    observer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    observer.listen((request) async {
      final value = jsonDecode(
        await utf8.decoder.bind(request).join(),
      ) as Map<String, dynamic>;
      frames.add(value);
      request.response.write('{}');
      await request.response.close();
    });
    final script = File(p.join(root.path, 'host.cjs'));
    await script.writeAsString(siteCheckHostSource);
    final log = LogService();
    supervisor = SpiderHostSupervisor(
      workRoot: p.join(root.path, 'work'),
      log: log,
    );
    final manifest = SpiderManifest(
      key: 'fixture',
      name: 'fixture',
      runtime: 'jvm',
      entry: 'host.cjs',
      capabilities: const [
        'home',
        'category',
        'detail',
        'search',
        'play',
        'proxy',
      ],
      permissions: const SpiderPermissions(localProxy: true),
    );
    rt = SidecarRuntime(
      site: Site(
        key: 'fixture',
        name: 'fixture',
        type: 3,
        api: 'csp_Fixture',
        ext: 'http://127.0.0.1:${observer.port}',
      ),
      spider: LocalSpider(
        manifest: manifest,
        manifestPath: p.join(root.path, 'manifest.json'),
        rootDir: root.path,
        entryPath: script.path,
      ),
      command: LocalSpiderCommand(
        executable: node.executable,
        arguments: [...node.arguments, script.path],
      ),
      supervisor: supervisor,
      log: log,
    );
  });
  tearDown(() async {
    await supervisor.shutdownAll();
    await observer.close(force: true);
    await frames.close();
    await root.delete(recursive: true);
  });
  test('sidecar diagnostic uses private process and cannot replace foreground owner', () async {
    final owner = (await rt.prepareProxySession(Object()))!;
    final before = await owner.host.call('home') as Map;
    expect(rt, isA<DiagnosticPlayRuntime>());
    final result = await (rt as DiagnosticPlayRuntime).playDiagnostic(
      rt.site,
      episodeTarget: 'diagnostic',
      flag: 'line',
      cancellation: RequestCancellation(),
      isCurrent: () => true,
    );
    expect(result.playUrl, contains('/proxy'));
    expect(owner.active, isTrue);
    final after = await owner.host.call('home') as Map;
    expect(after['pid'], before['pid']);
    expect(after['ops'], ['session.open']);
    final request = await HttpClient().getUrl(owner.entryUrl);
    final response = await request.close();
    expect(response.statusCode, 200);
    await response.drain<void>();
    await owner.close();
  });
  test(
    'sidecar cancelled private play never closes current or replacement owner',
    () async {
      final first = (await rt.prepareProxySession(Object()))!;
      expect(rt, isA<DiagnosticPlayRuntime>());
      final token = RequestCancellation();
      final started = frames.stream.firstWhere(
        (f) => f['method'] == 'play' && (f['params'] as Map)['id'] == 'hold',
      );
      final cancelled = frames.stream.firstWhere(
        (f) => f['method'] == r'$/cancelRequest',
      );
      final operation = (rt as DiagnosticPlayRuntime).playDiagnostic(
        rt.site,
        episodeTarget: 'hold',
        cancellation: token,
        isCurrent: () => true,
      );
      final stopped = expectLater(operation, throwsA(anything));
      final playFrame = await started.timeout(const Duration(seconds: 5));
      token.cancel();
      await stopped;
      final cancelFrame = await cancelled.timeout(const Duration(seconds: 5));
      expect((cancelFrame['params'] as Map)['id'], playFrame['id']);
      expect(first.active, isTrue);
      final replacement = (await rt.prepareProxySession(Object()))!;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(replacement.active, isTrue);
      expect(replacement.host.process.isRunning, isTrue);
      expect((await replacement.host.call('home') as Map)['ops'], [
        'session.open',
        'session.open',
      ]);
      await replacement.close();
    },
  );
  test(
    'sidecar detail abandons one request without killing peer host',
    () async {
      final owner = (await rt.prepareProxySession(Object()))!;
      expect(rt, isA<CancellableDetailProbeRuntime>());
      final token = RequestCancellation();
      final started = frames.stream.firstWhere(
        (f) => f['method'] == 'detail' && (f['params'] as Map)['id'] == 'hold',
      );
      final cancelled = frames.stream.firstWhere(
        (f) => f['method'] == r'$/cancelRequest',
      );
      final request = (rt as CancellableDetailProbeRuntime).detailCancellable(
        rt.site,
        'hold',
        cancellation: token,
      );
      final stopped = expectLater(request, throwsA(anything));
      final detailFrame = await started.timeout(const Duration(seconds: 5));
      token.cancel();
      await stopped;
      final cancelFrame = await cancelled.timeout(const Duration(seconds: 5));
      expect((cancelFrame['params'] as Map)['id'], detailFrame['id']);
      expect(owner.active, isTrue);
      final result = await (rt as CancellableDetailProbeRuntime)
          .detailCancellable(
            rt.site,
            'next',
            cancellation: RequestCancellation(),
          );
      expect(result.list.single.vodId, 'next');
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(owner.active, isTrue);
      await owner.close();
    },
  );
  test('sidecar successful private probe cleans itself without closing a newer foreground owner', () async {
    final old = (await rt.prepareProxySession(Object()))!;
    final replacement = (await rt.prepareProxySession(Object()))!;
    expect(old.active, isFalse);
    await (rt as DiagnosticPlayRuntime).playDiagnostic(
      rt.site,
      episodeTarget: 'now',
      cancellation: RequestCancellation(),
      isCurrent: () => true,
    );
    expect(replacement.active, isTrue);
    expect((await replacement.host.call('home') as Map)['ops'], [
      'session.open',
      'session.open',
    ]);
    final clients = Directory(p.join(supervisor.workRoot, 'site-check-1'));
    if (await clients.exists()) {
      expect(await clients.list().toList(), isEmpty);
    }
    await replacement.close();
  });
}
