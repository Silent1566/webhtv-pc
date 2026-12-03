import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/ipc_protocol.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/python_environment.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/spider_process.dart';
import 'package:webhtv_pc/services/sidecar_runtime.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/spider_registry.dart';
import 'package:webhtv_pc/services/spider_router.dart';
import 'package:webhtv_pc/state/app_state.dart';

class _CountingBinding extends CspJvmBinding {
  _CountingBinding({required super.root, required this.counter});
  final String counter;

  @override
  String? entryFor(String siteKey) {
    File(
      counter,
    ).writeAsStringSync('${Isolate.current.hashCode}\n', mode: FileMode.append);
    return super.entryFor(siteKey);
  }

  List<String> get reads =>
      File(counter).existsSync() ? File(counter).readAsLinesSync() : const [];
}

class _PublishedPython extends PythonEnvironment {
  _PublishedPython(AppPaths paths) : super(paths: paths);

  @override
  Future<void> refresh() async {
    status = const PythonEnvironmentStatus(
      executable: 'fixture-python',
      version: '3.13.4',
      source: PythonEnvironmentSource.custom,
    );
  }
}

Future<
  ({
    Directory temp,
    _CountingBinding binding,
    SpiderRouter router,
    Site site,
    SiteService service,
  })
>
_fixture({bool availableJvm = false}) async {
  final temp = await Directory.systemTemp.createTemp('python-runtime-scope-');
  final binding = _CountingBinding(
    root: p.join(temp.path, 'csp'),
    counter: p.join(temp.path, 'entry-reads.txt'),
  );
  final dir = Directory(binding.directoryFor('demo'))
    ..createSync(recursive: true);
  final jar = Archive()
    ..addFile(ArchiveFile('com/github/catvod/spider/Demo.class', 1, [1]));
  File(p.join(dir.path, 'index.jar'))
      .writeAsBytesSync(ZipEncoder().encode(jar));
  File(p.join(dir.path, 'manifest.json')).writeAsStringSync(
    jsonEncode({
      'key': 'demo',
      'runtime': 'jvm',
      'entry': 'index.jar',
      'capabilities': ['detail'],
      'config': {'className': 'com.github.catvod.spider.Demo'},
    }),
  );
  final client = HttpApiClient();
  final log = LogService();
  final supervisor = SpiderHostSupervisor(
    workRoot: p.join(temp.path, 'work'),
    log: log,
  );
  final jvmHost = p.join(temp.path, 'missing-host.jar');
  if (availableJvm) File(jvmHost).writeAsBytesSync([1]);
  final pythonHost = File(p.join(temp.path, 'host.py'))
    ..writeAsStringSync('pass');
  final router = SpiderRouter(
    client: client,
    globalHeaders: const [],
    cspBinding: binding,
    jvmHostPath: jvmHost,
    hostPath: pythonHost.path,
    supervisor: supervisor,
  );
  final site = Site(key: 'demo', name: 'Demo', type: 3, api: 'csp_Demo');
  final service = SiteService(
    appConfig: AppConfig(sites: [site]),
    router: router,
  );
  final snapshot = LocalSpiderCommand.snapshot();
  addTearDown(() async {
    router.dispose();
    await router.availabilityIdle;
    await supervisor.shutdownAll();
    log.dispose();
    client.close();
    LocalSpiderCommand.restoreSnapshot(snapshot);
    LocalSpiderCommand.invalidatePythonCache();
    await temp.delete(recursive: true);
  });
  return (
    temp: temp,
    binding: binding,
    router: router,
    site: site,
    service: service,
  );
}

void main() {
  test(
    'Python publish does not repeat JVM preflight at detail safety recheck',
    () async {
      final f = await _fixture();
      await f.router.prepareAvailability([f.site], foreground: true);
      expect(f.binding.reads, hasLength(1));
      final prepared = f.router.preparedAvailability(f.site);
      final stages = <String>[];
      await expectLater(
        f.service.detail(
          f.site,
          '1',
          onStage: (stage) {
            stages.add(stage);
            if (stage == 'runtime_resolve_start') {
              LocalSpiderCommand.preferPythonExecutable(
                'fixture-python',
                verified: true,
              );
            }
          },
        ),
        throwsA(isA<AppError>()),
      );
      expect(stages, [
        'runtime_resolve_start',
        'runtime_preflight_start',
        'runtime_preflight_end',
        'runtime_materialize_start',
        'runtime_materialize_end',
        'runtime_resolve_end',
      ]);
      // ignore: avoid_print
      print('PYTHON_PUBLISH JVM entry checks=${f.binding.reads.length}');
      expect(
        f.binding.reads,
        hasLength(1),
        reason: 'Python publication must not redo JVM discovery',
      );
      expect(f.router.preparedAvailability(f.site), same(prepared));
      expect(f.binding.reads, isNot(contains('${Isolate.current.hashCode}')));
    },
  );

  test(
    'Python publish during JVM preparation retains its worker result',
    () async {
      final f = await _fixture();
      final pending = f.router.prepareAvailability([f.site], foreground: true);
      LocalSpiderCommand.preferPythonExecutable('new-python', verified: true);
      await pending;
      expect(f.router.preparedAvailability(f.site)?.available, isFalse);
      expect(f.binding.reads, hasLength(1));
      expect(LocalSpiderCommand.snapshot().python?.executable, 'new-python');
    },
  );

  test('AppState Python refresh preserves JVM readiness', () async {
    final f = await _fixture();
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(f.temp.path, 'config'),
        'data': p.join(f.temp.path, 'data'),
        'cache': p.join(f.temp.path, 'cache'),
        'state': p.join(f.temp.path, 'state'),
      },
    );
    final state = AppState(
      paths: paths,
      pythonEnvironment: _PublishedPython(paths),
      jvmSidecarHostPath: p.join(f.temp.path, 'missing-host.jar'),
      httpClient: MockClient((_) async => http.Response('', 404)),
    );
    try {
      await state.bootstrap();
      expect(
        await state.importConfig(
          '{"sites":[{"key":"plain","name":"Plain","type":1,"api":"https://fixture.invalid/api"}]}',
        ),
        isTrue,
      );
      final router = state.siteService!.router;
      router.cspBinding = f.binding;
      await router.prepareAvailability([f.site], foreground: true);
      final before = f.binding.reads.length;
      await state.refreshPythonEnvironment();
      await router.prepareAvailability([f.site], foreground: true);
      expect(
        f.binding.reads.length,
        before,
        reason: 'AppState publication must not clear JVM caches',
      );
    } finally {
      state.dispose();
      await state.pythonEnvironmentIdle;
    }
  });
  test(
    'JVM completion cannot restore a stale Python discovery snapshot',
    () async {
      final f = await _fixture();
      LocalSpiderCommand.preferPythonExecutable(
        'old-python',
        verified: true,
        catVodReady: true,
      );
      final pending = f.router.prepareAvailability([f.site], foreground: true);
      LocalSpiderCommand.preferPythonExecutable('new-unprobed-python');
      await pending;
      expect(f.binding.reads, hasLength(1));
      final snapshot = LocalSpiderCommand.snapshot();
      expect(snapshot.pythonProbed, isFalse);
      expect(snapshot.catVodProbed, isFalse);
      expect(snapshot.preferredPython?.executable, 'new-unprobed-python');
    },
  );

  test(
    'Python publication preserves an existing JVM runtime object',
    () async {
      final f = await _fixture(availableJvm: true);
      await f.router.prepareAvailability([f.site], foreground: true);
      final runtime = f.router.runtimeFor(f.site);
      expect(runtime, isA<SidecarRuntime>());
      final before = f.binding.reads.length;
      LocalSpiderCommand.preferPythonExecutable('new-python', verified: true);
      f.router.invalidatePythonRuntimes();
      await f.router.prepareAvailability([f.site], foreground: true);
      expect(f.router.runtimeFor(f.site), same(runtime));
      expect(f.binding.reads.length, before);
    },
    skip: LocalSpiderCommand.probeJavaRuntime().command == null,
    tags: ['external'],
  );

  for (final mode in ['direct', 'local', 'catvod']) {
    for (final preflight in [true, false]) {
      test(
        'Python publication replaces $mode runtime command and missing state preflight=$preflight',
        () async {
          final f = await _fixture();
          final root = Directory(p.join(f.temp.path, mode))..createSync();
          final entry = File(p.join(root.path, 'spider.py'))
            ..writeAsStringSync('pass');
          if (mode == 'catvod') {
            File(p.join(root.path, 'loader.json')).writeAsStringSync('{}');
          }
          final local = LocalSpider(
            manifest: SpiderManifest(
              key: mode,
              name: mode,
              runtime: 'python',
              entry: 'spider.py',
              capabilities: const ['detail'],
            ),
            manifestPath: p.join(root.path, 'manifest.json'),
            rootDir: root.path,
            entryPath: entry.path,
          );
          final site = Site(
            key: mode,
            name: mode,
            type: 3,
            api: mode == 'local'
                ? 'spider-local:$mode'
                : mode == 'catvod'
                ? 'csp_PyProxy'
                : 'https://fixture.invalid/spider.py',
          );
          final log = LogService();
          final client = HttpApiClient();
          final supervisor = SpiderHostSupervisor(
            workRoot: p.join(root.path, 'work'),
            log: log,
          );
          final router = SpiderRouter(
            client: client,
            globalHeaders: const [],
            registry: SpiderManifestRegistry(
              root: root.path,
              log: log,
              initialSpiders: [local],
            ),
            supervisor: supervisor,
            hostPath: p.join(f.temp.path, 'host.py'),
          );
          addTearDown(() async {
            router.dispose();
            await router.availabilityIdle;
            await supervisor.shutdownAll();
            client.close();
            log.dispose();
          });
          router.setDirectSpiders({mode: local});
          LocalSpiderCommand.preferPythonExecutable(
            'first-python',
            arguments: ['-B'],
            verified: true,
            catVodReady: true,
          );
          if (preflight) {
            await router.prepareAvailability([site], foreground: true);
          }
          final first = router.runtimeFor(site) as SidecarRuntime;
          expect(first.command.executable, 'first-python');
          LocalSpiderCommand.preferPythonExecutable(
            'next-python',
            arguments: ['-I'],
            verified: true,
            catVodReady: true,
          );
          if (preflight) {
            expect(router.preparedAvailability(site), isNull);
            await router.prepareAvailability([site], foreground: true);
          }
          final next = router.runtimeFor(site) as SidecarRuntime;
          expect(next, isNot(same(first)));
          expect(next.command.executable, 'next-python');
          expect(next.command.arguments.first, '-I');
          LocalSpiderCommand.preferPythonExecutable(null, verified: true);
          if (preflight) {
            await router.prepareAvailability([site], foreground: true);
            expect(router.preparedAvailability(site)?.available, isFalse);
          }
          expect(router.runtimeFor(site), isA<UnsupportedRuntime>());
        },
      );
    }
  }

  for (final change in ['files', 'transport', 'generic']) {
    test('$change invalidation still forces JVM safety recheck', () async {
      final f = await _fixture();
      await f.router.prepareAvailability([f.site], foreground: true);
      await expectLater(
        f.service.detail(
          f.site,
          '1',
          onStage: (stage) {
            if (stage != 'runtime_resolve_start') return;
            LocalSpiderCommand.preferPythonExecutable(
              'new-python',
              verified: true,
            );
            switch (change) {
              case 'files':
                f.router.notifySiteFilesChanged();
              case 'transport':
                f.router.updateTransport(globalHeaders: []);
              case 'generic':
                f.router.invalidateRuntimes();
            }
          },
        ),
        throwsA(isA<AppError>()),
      );
      expect(f.binding.reads, hasLength(2));
    });
  }

  test(
    'detail cancellation remains checked after the runtime recheck',
    () async {
      final f = await _fixture();
      await f.router.prepareAvailability([f.site], foreground: true);
      var current = true;
      await expectLater(
        f.service.detail(
          f.site,
          '1',
          isCurrent: () => current,
          onStage: (_) {
            current = false;
            LocalSpiderCommand.preferPythonExecutable(
              'new-python',
              verified: true,
            );
          },
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.kind,
            'kind',
            AppErrorKind.siteCancelled,
          ),
        ),
      );
      expect(f.binding.reads, hasLength(1));
    },
  );
}
