import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/python_environment.dart';
import 'package:webhtv_pc/services/spider_registry.dart';
import 'package:webhtv_pc/services/spider_router.dart';

Future<PythonEnvironmentStatus> slowProbe(
  String exe,
  List<String> args,
  PythonEnvironmentSource source,
  Map<String, String>? environment,
) async {
  if (File(p.join(p.dirname(exe), 'slow')).existsSync()) {
    sleep(const Duration(milliseconds: 1500));
  }
  return PythonEnvironmentStatus(
    executable: exe,
    version: '3.13.4',
    source: source,
    dependencies: const {
      'requests': true,
      'Crypto': true,
      'lxml': true,
      'bs4': true,
      'cryptography': true,
      'pywasm': true,
      'numpy': true,
    },
  );
}

class _SlowBinding extends CspJvmBinding {
  _SlowBinding({required super.root, required this.counter});
  final String counter;
  @override
  String? entryFor(String key) {
    File(
      counter,
    ).writeAsStringSync('${Isolate.current.hashCode}', mode: FileMode.append);
    sleep(const Duration(milliseconds: 1500));
    return super.entryFor(key);
  }
}

void main() {
  test('long JVM and Python worker waits do not delay the calling event loop', () async {
    final root = await Directory.systemTemp.createTemp(
      'runtime-freeze-control-',
    );
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(root.path, 'config'),
        'data': p.join(root.path, 'data'),
        'cache': p.join(root.path, 'cache'),
        'state': p.join(root.path, 'logs'),
      },
    );
    final exe = File(p.join(root.path, 'python.exe'))
      ..writeAsStringSync('fixture');
    final python = PythonEnvironment(
      paths: paths,
      probe: slowProbe,
      systemCandidates: const [],
    );
    final binding = _SlowBinding(
      root: p.join(root.path, 'csp'),
      counter: p.join(root.path, 'entry-isolate'),
    );
    final client = HttpApiClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final router = SpiderRouter(
      client: client,
      globalHeaders: const [],
      cspBinding: binding,
      jvmHostPath: p.join(root.path, 'missing-host.jar'),
    );
    Timer? beat;
    try {
      expect(await python.setCustom(exe.path), isTrue);
      File(p.join(root.path, 'slow')).writeAsStringSync('1');
      final timer = Stopwatch()..start();
      var previous = 0;
      var maxGap = 0;
      var ticks = 0;
      beat = Timer.periodic(const Duration(milliseconds: 20), (_) {
        final now = timer.elapsedMilliseconds;
        final gap = now - previous;
        if (gap > maxGap) maxGap = gap;
        previous = now;
        ticks++;
      });
      await Future.wait([
        python.refresh(),
        router.prepareAvailability([
          Site(key: 'demo', name: 'Demo', type: 3, api: 'csp_Demo'),
        ], foreground: true),
      ]);
      beat.cancel();
      beat = null;
      expect(timer.elapsedMilliseconds, greaterThanOrEqualTo(1500));
      expect(ticks, greaterThan(10));
      expect(
        maxGap,
        lessThan(750),
        reason: 'both slow callbacks must remain off the caller isolate',
      );
      expect(
        File(binding.counter).readAsStringSync(),
        isNot(contains('${Isolate.current.hashCode}')),
      );
      // ignore: avoid_print
      print(
        'FREEZE_CONTROL elapsedMs=${timer.elapsedMilliseconds} ticks=$ticks maxGapMs=$maxGap',
      );
    } finally {
      beat?.cancel();
      await python.close();
      router.dispose();
      await router.availabilityIdle;
      client.close();
      await root.delete(recursive: true);
    }
  });

  test('a slow native synchronous process in a worker does not stall caller timers', () async {
    final command = p.join(
      Platform.environment['SystemRoot'] ?? r'C:\Windows',
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    );
    final clock = Stopwatch()..start();
    var previous = 0;
    var maxGap = 0;
    var ticks = 0;
    final beat = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final now = clock.elapsedMilliseconds;
      final gap = now - previous;
      if (gap > maxGap) maxGap = gap;
      previous = now;
      ticks++;
    });
    try {
      final result = await Isolate.run(
        () => Process.runSync(command, [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          'Start-Sleep -Milliseconds 1500; Write-Output probe',
        ]),
      );
      expect(result.exitCode, 0);
      expect(ticks, greaterThan(10));
      expect(maxGap, lessThan(750));
      // ignore: avoid_print
      print(
        'FREEZE_NATIVE_WORKER elapsedMs=${clock.elapsedMilliseconds} ticks=$ticks maxGapMs=$maxGap',
      );
    } finally {
      beat.cancel();
    }
  }, skip: !Platform.isWindows);

  test(
    'freeze control timer detects an actual synchronous caller stall',
    () async {
      final timer = Stopwatch()..start();
      final ready = Completer<int>();
      Timer.run(() => ready.complete(timer.elapsedMilliseconds));
      sleep(const Duration(milliseconds: 1200));
      final delayed = await ready.future;
      expect(delayed, greaterThanOrEqualTo(1200));
      // ignore: avoid_print
      print('FREEZE_POSITIVE_CONTROL timerDelayMs=$delayed');
    },
  );
}
