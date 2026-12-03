import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/ipc_protocol.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/python_environment.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/spider_registry.dart';
import 'package:webhtv_pc/services/spider_router.dart';
import 'package:webhtv_pc/state/app_state.dart';

class _ObservedBinding extends CspJvmBinding {
  _ObservedBinding({required super.root, required this.counter});
  final String counter;

  @override
  String? entryFor(String key) {
    File(
      counter,
    ).writeAsStringSync('${Isolate.current.hashCode}\n', mode: FileMode.append);
    return super.entryFor(key);
  }

  int get reads =>
      File(counter).existsSync() ? File(counter).readAsLinesSync().length : 0;
}

class _ReadyPython extends PythonEnvironment {
  _ReadyPython(AppPaths paths) : super(paths: paths);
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
    Directory root,
    AppState state,
    SiteService service,
    Site site,
    _ObservedBinding active,
    _ObservedBinding original,
  })
>
fixture() async {
  final root = await Directory.systemTemp.createTemp('source-readiness-');
  final paths = AppPaths.resolve(
    overrides: {
      'config': p.join(root.path, 'config'),
      'data': p.join(root.path, 'data'),
      'cache': p.join(root.path, 'cache'),
      'state': p.join(root.path, 'state'),
    },
  );
  final log = LogService();
  final state = AppState(
    paths: paths,
    log: log,
    pythonEnvironment: _ReadyPython(paths),
    jvmSidecarHostPath: p.join(root.path, 'absent-host.jar'),
    httpClient: MockClient(
      (request) async => http.Response(
        request.url.path.endsWith('.py')
            ? 'class Spider:\n pass\n'
            : request.url.path.endsWith('.js')
            ? 'module.exports={};'
            : '{"class":[],"list":[]}',
        200,
      ),
    ),
  );
  await state.bootstrap();
  await state.setExternalMetaEnabled(false);
  expect(
    await state.importConfig(
      '{"sites":[{"key":"active-http","name":"Active","type":1,"api":"https://fixture.invalid/api"}]}',
    ),
    isTrue,
  );
  final active = _ObservedBinding(
    root: p.join(root.path, 'active-csp'),
    counter: p.join(root.path, 'active-count'),
  );
  final original = _ObservedBinding(
    root: p.join(root.path, 'original-csp'),
    counter: p.join(root.path, 'original-count'),
  );
  for (final binding in [active, original]) {
    final dir = Directory(binding.directoryFor('demo'))
      ..createSync(recursive: true);
    final archive = Archive()
      ..addFile(ArchiveFile('com/github/catvod/spider/Demo.class', 1, [1]));
    File(p.join(dir.path, 'index.jar'))
        .writeAsBytesSync(ZipEncoder().encode(archive));
    File(p.join(dir.path, 'manifest.json')).writeAsStringSync(
      jsonEncode({
        'key': 'demo',
        'runtime': 'jvm',
        'entry': 'index.jar',
        'capabilities': ['detail', 'play'],
        'config': {'className': 'com.github.catvod.spider.Demo'},
      }),
    );
  }
  state.siteService!.router.cspBinding = active;
  final client = HttpApiClient();
  final router = SpiderRouter(
    client: client,
    globalHeaders: const [],
    cspBinding: original,
    jvmHostPath: p.join(root.path, 'absent-host.jar'),
  );
  final site = Site(
    key: 'demo',
    name: 'Original Demo',
    type: 3,
    api: 'csp_Demo',
  );
  final service = SiteService(
    appConfig: AppConfig(sites: [site]),
    router: router,
  );
  addTearDown(() async {
    state.dispose();
    await state.pythonEnvironmentIdle;
    router.dispose();
    await router.availabilityIdle;
    client.close();
    log.dispose();
    await root.delete(recursive: true);
  });
  return (
    root: root,
    state: state,
    service: service,
    site: site,
    active: active,
    original: original,
  );
}

void main() {
  test('original-source detail prepares only its actual service router', () async {
    final f = await fixture();
    await f.state.loadDetail(
      Vod(vodId: '1', vodName: 'Fixture'),
      siteOverride: f.site,
      serviceOverride: f.service,
    );
    // ignore: avoid_print
    print(
      'SOURCE_READY activeReads=${f.active.reads} originalReads=${f.original.reads}',
    );
    expect(
      f.active.reads,
      0,
      reason: 'current config is unrelated to original-source detail',
    );
    expect(f.original.reads, 1);
    expect(f.state.selectedSite?.key, 'active-http');
    expect(f.state.detailPhase, LoadPhase.failed);
    expect(f.state.lastError, isNull);
    final messages = f.state.log.entries
        .where((e) => e.scope == 'detail-perf')
        .map((e) => e.message)
        .toList();
    expect(
      messages.singleWhere((m) => m.contains('stage=site_prepare_start ')),
      contains('routerScope=source'),
    );
    expect(
      messages.singleWhere((m) => m.contains('stage=runtime_preflight_start ')),
      contains('preparedBefore=true'),
    );
    final stages = messages
        .map((m) => RegExp('stage=([a-z_]+)').firstMatch(m)!.group(1))
        .toList();
    expect(
      stages,
      containsAllInOrder([
        'runtime_resolve_start',
        'runtime_preflight_start',
        'runtime_preflight_end',
        'runtime_materialize_start',
        'runtime_materialize_end',
        'runtime_resolve_end',
      ]),
    );
  });

  test(
    'original-source playback prepares its own router before materialization',
    () async {
      final f = await fixture();
      await expectLater(
        f.state.resolvePlayback(
          episodeTarget: 'https://fixture.invalid/video.mp4',
          flag: 'line',
          siteOverride: f.site,
          serviceOverride: f.service,
        ),
        throwsA(isA<AppError>()),
      );
      expect(f.active.reads, 0);
      expect(f.original.reads, 1);
      expect(f.service.router.preparedAvailability(f.site)?.available, isFalse);
      expect(f.state.selectedSite?.key, 'active-http');
    },
  );
  for (final extension in ['py', 'js']) {
    test(
      'original-source $extension registration does not use current same-key mapping',
      () async {
        final f = await fixture();
        final site = Site(
          key: 'shared',
          name: 'Original',
          type: 3,
          api: 'https://original.invalid/entry.$extension',
        );
        final activeEntry = File(p.join(f.root.path, 'active-$extension'))
          ..writeAsStringSync('active');
        final current = LocalSpider(
          manifest: SpiderManifest(
            key: 'shared',
            name: 'Current',
            runtime: extension == 'py' ? 'python' : 'node',
            entry: p.basename(activeEntry.path),
            capabilities: const ['detail'],
          ),
          manifestPath: p.join(f.root.path, 'active-manifest.json'),
          rootDir: f.root.path,
          entryPath: activeEntry.path,
        );
        f.state.siteService!.router.setDirectSpiders({'shared': current});
        final before = Map.of(f.state.siteService!.router.directSpiders);
        final service = SiteService(
          appConfig: AppConfig(sites: [site]),
          router: f.service.router,
        );
        await f.state.loadDetail(
          Vod(vodId: '1', vodName: 'Fixture'),
          siteOverride: site,
          serviceOverride: service,
        );
        expect(
          service.router.directSpiders['shared'],
          isNotNull,
          reason: 'original site is registered on its own router',
        );
        expect(service.router.directSpiders['shared'], isNot(same(current)));
        expect(f.state.siteService!.router.directSpiders, equals(before));
        expect(f.state.selectedSite?.key, 'active-http');
      },
    );
  }
}
