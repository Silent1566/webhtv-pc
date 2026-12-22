import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/sync_coordinator.dart';
import 'package:webhtv_pc/services/lan_mesh_engine.dart';

void main() {
  test('debounces local mutations and flushes once after three seconds', () async {
    var calls = 0;
    final engine = LanMeshEngine(flush: () async => calls++);
    await engine.start();
    engine.onLocalMutation();
    engine.onLocalMutation();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(calls, 0);
    await Future<void>.delayed(const Duration(milliseconds: 3050));
    expect(calls, 1);
    await engine.stop();
  });

  test('ignores LAN apply echo and incognito start stops immediately', () async {
    var calls = 0;
    final engine = LanMeshEngine(flush: () async => calls++);
    await SyncCoordinator.applying(SyncCoordinator.channelLanMesh, () async {
      await engine.start();
      engine.onLocalMutation();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    expect(engine.running, isTrue);
    await engine.stop();
    await engine.start(incognito: true);
    expect(engine.running, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 3050));
    expect(calls, 0);
  });

  test('foreground/background lifecycle flushes and cancels pending work', () async {
    var calls = 0;
    final engine = LanMeshEngine(flush: () async => calls++);
    await engine.start();
    engine.onLocalMutation();
    await engine.onAppLifecycleChanged(MeshEngineLifecycle.paused);
    expect(calls, 1);
    engine.onLocalMutation();
    await engine.stop();
    await Future<void>.delayed(const Duration(milliseconds: 3050));
    expect(calls, 1);
  });

  test('mutation arriving during a flush schedules one follow-up flush', () async {
    final first = Completer<void>();
    var calls = 0;
    final engine = LanMeshEngine(
      flush: () {
        calls++;
        if (calls == 1) return first.future;
      },
    );
    await engine.start();
    engine.onLocalMutation();
    await Future<void>.delayed(const Duration(milliseconds: 3100));
    expect(calls, 1);
    engine.onLocalMutation();
    await Future<void>.delayed(const Duration(milliseconds: 3100));
    first.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(calls, 2);
    await engine.stop();
  });

  test('incognito transition stops daemon services immediately', () async {
    var stopped = 0;
    final engine = LanMeshEngine(flush: () {}, stopServices: () => stopped++);
    await engine.start();
    await engine.onIncognitoChanged(true);
    expect(engine.running, isFalse);
    expect(stopped, 1);
  });
}
