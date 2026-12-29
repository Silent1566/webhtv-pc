import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/startup_probe.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/python_environment.dart';

const _version = '3.13.17';

// Only data: the injected probe never executes the archive entry.
void _writeBundle(String bundle) {
  final bytes = utf8.encode('synthetic');
  final zip = ZipEncoder().encode(
    Archive()..add(ArchiveFile('python.exe', bytes.length, bytes)),
  );
  Directory(bundle).createSync();
  File(p.join(bundle, 'python-runtime.zip')).writeAsBytesSync(zip);
  File(p.join(bundle, 'bundle.json')).writeAsStringSync(
    jsonEncode({
      'schemaVersion': 1,
      'platform': 'windows-x64',
      'pythonVersion': _version,
      'archive': 'python-runtime.zip',
      'archiveSha256': sha256.convert(zip).toString(),
      'probeModules': pythonRuntimeProbeModules,
      'packages': [
        {'name': 'synthetic', 'version': '1'},
      ],
      'files': [
        {
          'path': 'python.exe',
          'size': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
        },
      ],
    }),
  );
}

PythonEnvironment _environment(PythonEnvironmentProbe probe) {
  final root = Directory.systemTemp.createTempSync('python-timing-');
  addTearDown(() => root.deleteSync(recursive: true));
  final env = PythonEnvironment(
    paths: AppPaths.resolve(
      overrides: {'roaming': root.path, 'local': root.path},
    ),
    bundleDirectory: p.join(root.path, 'bundle'),
    processEnvironment: const {},
    systemCandidates: const ['synthetic'],
    probe: probe,
  );
  addTearDown(env.close);
  return env;
}

PythonEnvironmentStatus _ready(
  String executable,
  PythonEnvironmentSource source,
) => PythonEnvironmentStatus(
  executable: executable,
  source: source,
  version: _version,
  dependencies: {for (final name in pythonRuntimeProbeModules) name: true},
);

Never _failProbe(
  String _,
  List<String> _,
  PythonEnvironmentSource _,
  Map<String, String>? _,
) => throw StateError('probe');

PythonEnvironmentProbe _recordProbe(SendPort ticks) => (exe, _, source, _) {
  ticks.send(startupNowUs());
  return _ready(exe, source);
};

void _expectOrdered(StartupWorkerTiming timing) {
  expect(timing.dispatchedUs, lessThanOrEqualTo(timing.startedUs));
  expect(timing.startedUs, lessThanOrEqualTo(timing.finishedUs));
  expect(timing.finishedUs, lessThanOrEqualTo(timing.receivedUs));
}

void main() {
  test(
    'one worker sample covers preparation or reuse of the same bundle',
    () async {
      final ticks = ReceivePort();
      addTearDown(ticks.close);
      final probes = ticks.cast<int>().take(3).toList();
      final timings = <StartupWorkerTiming>[];
      final env = _environment(_recordProbe(ticks.sendPort));
      _writeBundle(env.bundleDirectory!);
      env.onStartupTiming = timings.add;

      final before = startupNowUs();
      await env.refresh();
      final between = startupNowUs();
      expect(env.error, isNull);
      expect(env.status?.ready, isTrue);
      expect(env.status?.source, PythonEnvironmentSource.bundled);
      final installed = env.status!.executable;
      expect(timings, hasLength(1));

      await env.refresh();
      final after = startupNowUs();
      expect(env.error, isNull);
      expect(env.status?.ready, isTrue);
      expect(env.status?.executable == installed, isTrue);
      expect(timings, hasLength(2));
      final [prepare, reuse] = timings;
      _expectOrdered(prepare);
      _expectOrdered(reuse);
      final [stage, first, second] = await probes;
      expect(prepare.dispatchedUs, greaterThanOrEqualTo(before));
      expect(prepare.startedUs, lessThanOrEqualTo(stage));
      expect(prepare.finishedUs, greaterThanOrEqualTo(first));
      expect(prepare.receivedUs, lessThanOrEqualTo(between));
      expect(reuse.dispatchedUs, greaterThanOrEqualTo(between));
      expect(reuse.startedUs, lessThanOrEqualTo(second));
      expect(reuse.finishedUs, greaterThanOrEqualTo(second));
      expect(reuse.receivedUs, lessThanOrEqualTo(after));
    },
    // Linux staging invokes chmod; keep this comparison process-free.
    skip: Abi.current() != Abi.windowsX64,
  );

  test('observer errors do not mask a failed, coalesced refresh', () async {
    final env = _environment(_failProbe);
    final mainOnly = ReceivePort();
    addTearDown(mainOnly.close);
    final timings = <StartupWorkerTiming>[];
    Future<void>? reentered;
    env.onStartupTiming = (timing) {
      mainOnly.close(); // ReceivePort cannot cross the isolate boundary.
      timings.add(timing);
      reentered ??= env.refresh();
      throw StateError('observer');
    };

    await Future.wait([env.refresh(), env.refresh()]);
    expect(reentered, isNotNull);
    await reentered;
    expect(env.busy, isFalse);
    expect(env.status, isNull);
    expect(env.error, 'Bad state: probe');
    _expectOrdered(timings.single);

    env.onStartupTiming = null;
    await env.refresh();
    expect(env.error, 'Bad state: probe');
    expect(timings, hasLength(1));
  });

  test('close drains one worker without publishing its status', () async {
    final env = _environment((exe, _, source, _) => _ready(exe, source));
    final file = File(p.join(env.paths.dataDir, 'synthetic'))
      ..createSync(recursive: true);
    final timings = <StartupWorkerTiming>[];
    env.onStartupTiming = timings.add;

    final pending = env.setCustom(file.path);
    final joined = env.refresh();
    final rejected = env.repair();
    await env.close();
    expect(env.busy, isFalse);
    expect(env.status, isNull);
    expect(env.error, 'Python 环境准备已取消');
    _expectOrdered(timings.single);
    expect(await pending, isFalse);
    expect(await rejected, isFalse);
    await joined;

    await env.refresh();
    expect(timings, hasLength(1));
    expect(env.status, isNull);
  });
}
