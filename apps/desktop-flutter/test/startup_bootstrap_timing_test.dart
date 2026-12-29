import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/lan_mesh_sync.dart';

import 'support/detail_test_seams.dart';

const _event = 'event=startup_bootstrap';

class _OfflineMesh extends Fake implements LanMeshSync {
  _OfflineMesh(this.state);

  @override
  final AppState state;
  StartupInfo? infoAtStart;
  int? elapsedMs;

  @override
  Future<void> startDaemon({bool incognito = false}) async {
    infoAtStart = state.startupInfo;
    // 只模拟可测的异步等待，不监听端口，不按机器速度设上限。
    final watch = Stopwatch()..start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    elapsedMs = watch.elapsedMilliseconds;
  }
}

class _OfflineState extends AppState {
  _OfflineState(AppPaths paths)
    : super(
        paths: paths,
        log: MemoryOnlyLogService(),
        httpClient: MockClient((_) async => fail('启动测试不应发送 HTTP 请求')),
      );

  @override
  late final _OfflineMesh lanMesh = _OfflineMesh(this);
}

void _expectSummary(_OfflineState state) {
  const startupStages = [
    'directoriesMs',
    'writeProbeMs',
    'logOpenMs',
    'runtimeSetupMs',
    'sessionRecoveryMs',
    'jvmMigrationMs',
    'spiderScanMs',
    'settingsMs',
    'databaseMs',
    'platformMs',
    'configRestoreMs',
  ];
  final summaries = state.log.entries.where((e) => e.message.contains(_event));
  expect(summaries, hasLength(1));
  expect(summaries.single.scope, 'startup');

  // 只准固定字段与非负整数，不允许路径、配置、错误文本或额外字段。
  final tokens = summaries.single.message.split(' ');
  expect(tokens.first, _event);
  final times = <String, int>{};
  for (final token in tokens.skip(1)) {
    expect(token, matches(r'^[a-zA-Z]+Ms=\d+$'));
    final parts = token.split('=');
    expect(times.containsKey(parts.first), isFalse);
    times[parts.first] = int.parse(parts.last);
  }
  expect(
    times.keys,
    orderedEquals([
      ...startupStages,
      'readySetupMs',
      'lanMeshMs',
      'startupMs',
      'totalMs',
    ]),
  );
  final startupMs = state.startupInfo!.startupLatency.inMilliseconds;
  expect(times['startupMs'], startupMs);
  expect(
    startupStages.fold<int>(0, (sum, key) => sum + times[key]!),
    startupMs,
  );
  expect(
    times['totalMs'],
    startupMs + times['readySetupMs']! + times['lanMeshMs']!,
  );
  final meshMs = state.lanMesh.elapsedMs;
  if (meshMs != null) expect(times['lanMeshMs'], greaterThanOrEqualTo(meshMs));
}

void main() {
  late _OfflineState state;

  setUp(() {
    final temp = Directory.systemTemp.createTempSync('private-bootstrap-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final paths = AppPaths.resolve(
      overrides: {
        for (final dir in ['config', 'data', 'cache', 'state'])
          dir: p.join(temp.path, dir),
      },
    );
    state = _OfflineState(paths);
    addTearDown(state.dispose);
  });

  test('bootstrap 单行分段耗时保留启动口径，另计局域网等待', () async {
    await state.bootstrap();

    expect(state.database, isNotNull);
    expect(state.lanMesh.infoAtStart, same(state.startupInfo!));
    expect(state.lanMesh.elapsedMs, isNotNull);
    _expectSummary(state);
  });

  test('数据库不可用仍完成启动并输出同样的脱敏摘要，不启动局域网', () async {
    Directory(state.paths.databasePath).createSync(recursive: true);
    await state.bootstrap();

    expect(state.database, isNull);
    expect(state.startupInfo!.databaseError, isNotNull);
    expect(state.lanMesh.infoAtStart, isNull);
    _expectSummary(state);
  });
}
