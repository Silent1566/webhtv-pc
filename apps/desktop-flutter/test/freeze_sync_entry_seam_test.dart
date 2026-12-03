import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/csp_jar_probe.dart';
import 'package:webhtv_pc/services/spider_registry.dart';

class _SlowEntryBinding extends CspJvmBinding {
  _SlowEntryBinding({required super.root, required this.counter});
  final String counter;
  @override
  String? entryFor(String key) {
    File(
      counter,
    ).writeAsStringSync('${Isolate.current.hashCode}\n', mode: FileMode.append);
    sleep(const Duration(milliseconds: 1500));
    return super.entryFor(key);
  }
}

void main() {
  test('CSP materialization entry discovery never starves caller timers', () async {
    final root = await Directory.systemTemp.createTemp('freeze-sync-entry-');
    final binding = _SlowEntryBinding(
      root: p.join(root.path, 'csp'),
      counter: p.join(root.path, 'caller-counter'),
    );
    var requests = 0;
    var ticks = 0;
    var previous = 0;
    var maxGap = 0;
    final clock = Stopwatch()..start();
    final ticker = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final now = clock.elapsedMilliseconds;
      final gap = now - previous;
      if (gap > maxGap) maxGap = gap;
      previous = now;
      ticks++;
    });
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 404);
    });
    try {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final probe = CspJarProbe(
        root: root.path,
        binding: binding,
        client: client,
        allowShellUnpack: false,
      );
      final marker = Completer<int>();
      final started = clock.elapsedMilliseconds;
      Timer.run(() => marker.complete(clock.elapsedMilliseconds - started));
      final work = probe.materialize(
        AppConfig(
          spider: 'https://fixture.invalid/fixture.jar',
          sites: [Site(key: 'demo', name: 'Demo', type: 3, api: 'csp_Demo')],
        ),
      );
      final delay = await marker.future;
      await work;
      final callers = File(binding.counter).readAsLinesSync();
      // ignore: avoid_print
      print(
        'FREEZE_ENTRY elapsedMs=${clock.elapsedMilliseconds} timerDelayMs=$delay maxGapMs=$maxGap ticks=$ticks entryCalls=${callers.length}',
      );
      expect(callers, hasLength(1));
      expect(requests, 1);
      expect(
        delay,
        lessThan(750),
        reason: 'materialize is background work but its synchronous entry scan must not execute on the calling isolate',
      );
      expect(maxGap, lessThan(750));
      expect(callers, isNot(contains('${Isolate.current.hashCode}')));
    } finally {
      ticker.cancel();
      client.close();
      await root.delete(recursive: true);
    }
  });
  test('bulk startup entry scan remains off the caller isolate', () async {
    final root = await Directory.systemTemp.createTemp('freeze-startup-entry-');
    final binding = _SlowEntryBinding(
      root: p.join(root.path, 'csp'),
      counter: p.join(root.path, 'caller-counter'),
    );
    try {
      final clock = Stopwatch()..start();
      final marker = Completer<int>();
      Timer.run(() => marker.complete(clock.elapsedMilliseconds));
      final scan = binding.existingSiteKeysInBackground(['demo']);
      final delay = await marker.future;
      expect(await scan, isEmpty);
      expect(delay, lessThan(750));
      expect(
        File(binding.counter).readAsLinesSync(),
        isNot(contains('${Isolate.current.hashCode}')),
      );
      // ignore: avoid_print
      print(
        'FREEZE_BULK_SCAN elapsedMs=${clock.elapsedMilliseconds} timerDelayMs=$delay',
      );
    } finally {
      await root.delete(recursive: true);
    }
  });
  test('background binding discovery preserves source isolation and manual overrides', () async {
    final root = await Directory.systemTemp.createTemp('freeze-binding-scope-');
    final base = CspJvmBinding(root: p.join(root.path, 'csp'));
    final site = Site(key: 'demo', name: 'Demo', type: 3, api: 'csp_Demo');
    final first = base.forConfig(
      AppConfig(spider: 'https://first.invalid/entry.jar', sites: [site]),
    );
    final other = base.forConfig(
      AppConfig(spider: 'https://other.invalid/entry.jar', sites: [site]),
    );
    try {
      final owned = await first.lookupInBackground(site.key);
      final directory = Directory(owned.directory)..createSync(recursive: true);
      File(p.join(directory.path, 'index.jar')).writeAsBytesSync([1]);
      expect(
        (await first.lookupInBackground(site.key)).entry,
        p.join(directory.path, 'index.jar'),
      );
      expect((await other.lookupInBackground(site.key)).entry, isNull);
      expect(await first.existingSiteKeysInBackground([site.key]), {site.key});
      expect(await other.existingSiteKeysInBackground([site.key]), isEmpty);
      final legacy = Directory(base.directoryFor(site.key))
        ..createSync(recursive: true);
      final manual = File(p.join(legacy.path, 'index.jar'))
        ..writeAsBytesSync([2]);
      File(p.join(legacy.path, 'intake.json'))
          .writeAsStringSync(jsonEncode({'manualOverride': true}));
      expect((await first.lookupInBackground(site.key)).entry, manual.path);
      expect((await other.lookupInBackground(site.key)).entry, manual.path);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
