import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/python_environment.dart';
import 'package:webhtv_pc/services/spider_registry.dart';
import 'package:webhtv_pc/services/startup_interaction_trace.dart';
import 'package:webhtv_pc/state/app_state.dart';

// 只切换自动预备入口。不改实际环境变量，不下载、不启动解释器。
class _Fixture extends AppState {
  _Fixture(PythonEnvironment env, this.enabled)
    : super(
        paths: env.paths,
        pythonEnvironment: env,
        warmAutoRoutes: false,
        httpClient: MockClient((_) async => http.Response('', 404)),
      );

  final bool enabled;
  int attempts = 0;

  @override
  Future<void> refreshPythonEnvironment() async {
    attempts++;
    if (enabled) await super.refreshPythonEnvironment();
  }

  @override
  Future<void> loadHome(Site site) async {}
}

PythonEnvironmentStatus _syntheticProbe(
  String executable, List<String> _, PythonEnvironmentSource source, Map<String, String>? _,
) => PythonEnvironmentStatus(
  executable: executable,
  source: source,
  version: '3.13.17',
  dependencies: {for (final module in pythonRuntimeProbeModules) module: true},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('独立心跳从后台传送单调时点，订阅结束可以回收', () async {
    final start = startupNowUs();
    final times = await startupHeartbeats().take(2).toList().timeout(const Duration(seconds: 10));
    expect(times, hasLength(2));
    expect(times.first, greaterThanOrEqualTo(start));
    expect(times.last, greaterThan(times.first));
    expect(times.last, lessThanOrEqualTo(startupNowUs()));
  });

  for (final enabled in [false, true]) {
    test('同一离线站点：自动预备=$enabled，统计仅来自实际派发并随状态解绑', () async {
      final dir = await Directory.systemTemp.createTemp('startup-probe-');
      final paths = AppPaths.resolve(overrides: {
        'config': dir.path, 'data': dir.path,
        'cache': p.join(dir.path, 'cache'), 'state': p.join(dir.path, 'state'),
      });
      final env = PythonEnvironment(paths: paths, bundleDirectory: p.join(dir.path, 'absent'),
        processEnvironment: const {}, systemCandidates: const ['synthetic'], probe: _syntheticProbe);
      final state = _Fixture(env, enabled);
      // 两组均不运行直连注册，避免与预备无关的异步建目录干扰收尾。
      state.debugDirectProbeOverride = (_) async => const {};
      final lines = <String>[];
      final trace = StartupInteractionTrace(lines.add);
      try {
        await state.bootstrap();
        state.startupInteractionTrace = trace;
        expect(await state.importConfig(jsonEncode({'sites': [
          {'key':'local','name':'synthetic','type':3,'api':'https://example.invalid/demo.py'},
        ]})), isTrue);
        await state.pythonEnvironmentIdle;
        expect(state.attempts, 1);
        final samples = lines.where((s) => s.startsWith('event=startup_python '));
        expect(samples, hasLength(enabled ? 1 : 0));
        expect(state.pythonEnvironmentStatus?.ready ?? false, enabled);
        expect(state.effectiveConfig?.sites.single.key, 'local');
        if (enabled) {
          expect(samples.single, contains('deliveryMs='));
          expect(samples.single, isNot(contains(dir.path)));
          expect(samples.single, isNot(contains('synthetic')));
        }
      } finally {
        state.startupInteractionTrace = null;
        trace.dispose();
        state.dispose();
        await state.pythonEnvironmentIdle;
        LocalSpiderCommand.preferPythonExecutable(null, verified: true);
        LogService.logDirectoryOverride = null;
        await dir.delete(recursive: true);
      }
      expect(env.onStartupTiming, isNull);
    });
  }
}
