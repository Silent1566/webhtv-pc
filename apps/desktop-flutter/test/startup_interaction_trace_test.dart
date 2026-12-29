import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/startup_interaction_trace.dart';

void main() {
  testWidgets('晚到站点回调刷盘不反向生成刷盘日志', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    final reply = Completer<void>();
    var writes = 0;
    final pending = trace.siteHome(() async {
      await reply.future;
      trace.measure(StartupTask.logFlush, () => writes++);
      trace.measure(StartupTask.httpParse, () => now++);
    });
    now = 20000;
    await tester.pump(const Duration(seconds: 20));
    reply.complete();
    await tester.pump();
    await pending;
    trace.dispose();
    expect(writes, 1);
    expect(lines, isNot(contains(contains('startup_tail_sync task=logFlush'))));
    expect(lines, contains(contains('startup_tail_sync task=httpParse')));
  });

  testWidgets('心跳按发送时刻落入主端长窗，区分后台间隔与交付排队', (tester) async {
    final lines = <String>[];
    final pulses = StreamController<int>(sync: true);
    var now = 0;
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now, originUs: 900000, heartbeats: pulses.stream);
    try {
      now = 100;
      pulses.add(1000000);
      await tester.pump(const Duration(milliseconds: 100));
      now = 600;
      await tester.pump(const Duration(milliseconds: 100));
      // 定时器先被调度；后台消息排在它之后，不能按收到时刻归窗。
      for (final at in [200, 300, 400, 500]) {
        pulses.add(900000 + at * 1000);
      }
      now = 1000;
      pulses.add(1900000);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 20));
      expect(lines.last, contains('maxLoopDelayMs=400'));
      expect(lines.last, contains('loopBeats=4'));
      expect(lines.last, contains('maxBeatGapMs=500'));
      expect(lines.last, contains('maxBeatDeliveryMs=400'));
      expect(pulses.hasListener, isFalse);
    } finally {
      trace.dispose();
      unawaited(pulses.close());
    }
  });

  testWidgets('采样提前销毁立即取消后台心跳，不等待下一周期', (tester) async {
    final pulses = StreamController<int>();
    final trace = StartupInteractionTrace((_) {}, heartbeats: pulses.stream);
    expect(pulses.hasListener, isTrue);
    trace.dispose();
    expect(pulses.hasListener, isFalse);
    unawaited(pulses.close());
  });

  testWidgets('区分后台准备与主端接收，跨 interactive 时间可为负且不归入同步阻塞', (tester) async {
    var now = 14739;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now, originUs: 1000000);
    const timing = StartupWorkerTiming(dispatchedUs: 800000, startedUs: 900000, finishedUs: 11503000, receivedUs: 15739000);
    try {
      trace.pythonReady(timing);
      expect(lines.single, contains('event=startup_python dispatchedMs=-200 startMs=-100 doneMs=10503 receivedMs=14739'));
      expect(lines.single, contains('workerMs=10603 deliveryMs=4236'));
      now += 100;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.last, isNot(contains('sampleTask=')));
      trace.dispose();
      final before = lines.length;
      trace.pythonReady(timing);
      expect(lines, hasLength(before));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('第九次慢窗保留现场，已在途的 HTTP 晚 16ms 仍补记，不重写二十秒口径', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    final response = Completer<void>();
    try {
      final pending = trace.siteHome(() async {
        await startupWait(StartupWait.httpResponse, () => response.future);
        startupSync(StartupTask.httpParse, () => now += 4);
        startupSync(StartupTask.siteHealth, () => now += 2);
      });
      for (var i = 1; i <= 8; i++) {
        now = i * 15919 ~/ 8;
        await tester.pump(const Duration(milliseconds: 100));
      }
      now = 20601;
      await tester.pump(const Duration(seconds: 20));
      expect(lines, contains(contains('elapsedMs=20601 delayMs=4582')));
      expect(lines, contains(contains('startMs=15919')));
      expect(lines.last, contains('stalls=9 maxLoopDelayMs=4582'));
      expect(
        lines.last,
        contains('event=startup_responsiveness elapsedMs=20601'),
      );
      final summaryLength = lines.length;
      now += 16;
      response.complete();
      await tester.pump();
      await pending;
      expect(
        lines,
        contains(
          contains('event=startup_tail_wait stage=httpResponse ms=20617'),
        ),
      );
      expect(
        lines,
        contains(contains('event=startup_tail_sync task=httpParse ms=4')),
      );
      expect(
        lines,
        contains(contains('event=startup_tail_sync task=siteHealth ms=2')),
      );
      expect(lines, hasLength(summaryLength + 3));
      await trace.siteHome(() async {
        startupSync(StartupTask.httpParse, () => now += 3);
      });
      expect(lines, hasLength(summaryLength + 3));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('卸载或超出两秒补记期的旧请求不追加日志', (tester) async {
    for (final dispose in [false, true]) {
      var now = 20000;
      final lines = <String>[];
      final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
      final gate = Completer<void>();
      final pending = trace.siteHome(() async {
        await startupWait(StartupWait.sidecarResponse, () => gate.future);
        startupSync(StartupTask.sidecarParse, () => now++);
      });
      await tester.pump(const Duration(seconds: 20));
      if (dispose) {
        trace.dispose();
      } else {
        now += 2001;
      }
      final count = lines.length;
      gate.complete();
      await tester.pump();
      await pending;
      expect(lines, hasLength(count));
      trace.dispose();
    }
  });

  testWidgets('无站点请求与重叠站点失败分开计，慢窗退出仍有错误透传', (tester) async {
    final lines = <String>[];
    var now = 0;
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    final gate = Completer<int>();
    final failing = Completer<int>();
    try {
      now = 240;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.single, contains('pending=none'));
      final first = trace.siteHome(
        () => startupWait(StartupWait.sidecarResponse, () => gate.future),
      );
      final second = trace.siteHome(
        () => startupWait(StartupWait.sidecarResponse, () => failing.future),
      );
      final handled = expectLater(second, throwsStateError);
      failing.completeError(StateError('not for output'));
      await tester.pump();
      await handled;
      now = 540;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.last, contains('pending=siteHome,sidecarResponse'));
      gate.complete(3);
      await tester.pump();
      expect(await first, 3);
      now += 220;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.last, contains('pending=none'));
      await tester.pump(const Duration(seconds: 20));
      expect(
        lines,
        contains(contains('stage=sidecarResponse count=2 maxMs=300')),
      );
      expect(lines.join(), isNot(contains('not for output')));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('汇总保留停顿时所处页面与同窗已结束的同步阶段', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    try {
      trace.dockSelected('browse');
      trace.dockBuilt('browse', () => true);
      tester.binding.scheduleFrame();
      await tester.pump();
      now = 400;
      trace.measure(StartupTask.httpParse, () => now += 110);
      now += 80;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.last, contains('section=browse'));
      expect(lines.last, contains('taskEndMs=510'));
      trace.dockSelected('history');
      trace.dockBuilt('history', () => false);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(seconds: 20));
      expect(lines.last, contains('loopSection=browse'));
      expect(lines.last, contains('loopTaskEndMs=510'));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('浏览等待不是同步耗时，最慢窗口保留待返回阶段并在完成后清除', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    final gate = Completer<int>();
    try {
      final response = trace.siteHome(() async {
        final n = await startupWait(
          StartupWait.httpResponse,
          () => gate.future,
        );
        return startupSync(StartupTask.httpParse, () {
          now += 13;
          return n;
        });
      });
      now = 4682;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.single, contains('delayMs=4582'));
      expect(lines.single, contains('pending=siteHome,httpResponse'));
      expect(lines.single, isNot(contains('sampleTask')));
      gate.complete(97);
      await tester.pump();
      expect(await response, 97);
      now += 300;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.last, contains('pending=none'));
      await tester.pump(const Duration(seconds: 20));
      expect(
        lines,
        contains(
          contains('event=startup_wait stage=httpResponse count=1 maxMs=4682'),
        ),
      );
      expect(
        lines,
        contains(
          contains('event=startup_sync task=httpParse count=1 maxMs=13'),
        ),
      );
      expect(lines.last, contains('loopPending=siteHome,httpResponse'));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('慢切页分离等待构建与帧内成本，过期的异步任务不追加日志', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    final gate = Completer<void>();
    try {
      trace.dockSelected('history');
      now = 214;
      trace.dockBuilt('history', () => true);
      now = 281;
      tester.binding.scheduleFrame();
      await tester.pump();
      final pending = trace.siteHome(() => gate.future);
      await tester.pump(const Duration(seconds: 20));
      expect(lines.last, contains('slowestDock=history'));
      expect(lines.last, contains('dockToBuildMs=214 dockBuildToFrameMs=67'));
      expect(lines.last, contains('dockStartMs=0 dockEndMs=281'));
      final count = lines.length;
      gate.complete();
      await tester.pump();
      await pending;
      expect(lines, hasLength(count));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('第六次卡顿成为峰值时仍保留发生时间及同窗任务', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    try {
      for (var i = 0; i < 5; i++) {
        now += 207;
        await tester.pump(const Duration(milliseconds: 100));
      }
      trace.measure(StartupTask.heroBatch, () => now += 333);
      await tester.pump(const Duration(seconds: 20));
      expect(lines.last, contains('stalls=6 maxLoopDelayMs=233'));
      expect(
        lines.last,
        contains('maxLoopAtMs=1368 loopTask=heroBatch loopTaskMs=333'),
      );
    } finally {
      trace.dispose();
    }
  });

  testWidgets('同步任务只计自身区间，保留峰值并标注同一采样窗口', (tester) async {
    final lines = <String>[];
    var now = 5;
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    try {
      final value = trace.measure(StartupTask.homeProject, () {
        now += 22;
        return 4;
      });
      expect(value, 4);
      now = 120;
      trace.measure(StartupTask.homeProject, () => now += 137);
      expect(lines, isEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.single, contains('sampleTask=homeProject taskMs=137'));
      now += 301;
      await tester.pump(const Duration(milliseconds: 100));
      expect(lines.last, isNot(contains('sampleTask=')));
      expect(
        () => trace.measure<void>(StartupTask.configPublish, () {
          now += 9;
          throw StateError('no data in log');
        }),
        throwsStateError,
      );
      await tester.pump(const Duration(seconds: 20));
      final tasks = lines.where((s) => s.startsWith('event=startup_sync '));
      expect(
        tasks,
        contains(
          'event=startup_sync task=homeProject count=2 maxMs=137 endMs=257',
        ),
      );
      expect(
        tasks,
        contains(
          'event=startup_sync task=configPublish count=1 maxMs=9 endMs=567',
        ),
      );
      final count = lines.length;
      expect(trace.measure(StartupTask.homeProject, () => 42), 42);
      expect(lines, hasLength(count));
    } finally {
      trace.dispose();
    }
  });

  testWidgets('连续操作保留首次响应，汇总最慢有效帧并排除失效导航', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    Future<void> frame(int ms) async {
      now += ms;
      tester.binding.scheduleFrame();
      await tester.pump();
    }

    void move() {
      tester.binding.pointerRouter.route(
        const PointerScrollEvent(scrollDelta: Offset(0, 120)),
      );
      trace.homeScrolled(() => true);
    }

    void select(String target, {bool valid = true}) {
      trace.dockSelected(target);
      trace.dockBuilt(target, () => valid);
    }

    try {
      move();
      await frame(14);
      move();
      now += 12;
      move();
      await frame(108);
      select('browse');
      await frame(7);
      select('search');
      await frame(104);
      select('history', valid: false);
      await frame(240);
      await tester.pump(const Duration(seconds: 20));
      expect(
        lines.where((e) => e.startsWith('event=startup_home_scroll ')).single,
        contains('inputToFrameMs=14'),
      );
      expect(
        lines.where((e) => e.startsWith('event=startup_dock_switch ')).single,
        contains('selectToFrameMs=7'),
      );
      expect(lines.last, contains('scrollFrames=2 maxScrollMs=120'));
      expect(
        lines.last,
        contains('dockFrames=2 maxDockMs=104 slowestDock=search'),
      );
    } finally {
      trace.dispose();
    }
  });

  testWidgets('不把失效页面或无位移的旧输入当作响应，首次有效帧只记录一次', (tester) async {
    final lines = <String>[];
    var now = 3;
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    final router = tester.binding.pointerRouter;
    void wheel() =>
        router.route(const PointerScrollEvent(scrollDelta: Offset(0, 120)));
    // 观测器本身不请求帧，测试显式模拟应用提交的帧。
    Future<void> submitFrame() async {
      tester.binding.scheduleFrame();
      await tester.pump();
    }

    try {
      wheel();
      await tester.idle();
      trace.homeScrolled(() => true);
      trace.dockSelected('search');
      trace.dockBuilt('history', () => true);
      await submitFrame();
      trace.dockBuilt('search', () => true);
      await submitFrame();
      expect(lines.where((s) => s.contains('ToFrameMs=')), isEmpty);
      now = 8;
      wheel();
      trace.homeScrolled(() => false);
      trace.dockSelected('search');
      trace.dockBuilt('search', () => false);
      await submitFrame();
      expect(lines.where((s) => s.contains('ToFrameMs=')), isEmpty);
      now = 14;
      wheel();
      now = 17;
      trace.homeScrolled(() => true);
      trace.dockSelected('history');
      now = 30;
      trace.dockBuilt('history', () => true);
      now = 38;
      await submitFrame();
      wheel();
      trace.homeScrolled(() => true);
      trace.dockSelected('search');
      trace.dockBuilt('search', () => true);
      await submitFrame();
      expect(lines.where((s) => s.contains('ToFrameMs=')), [
        'event=startup_home_scroll elapsedMs=38 inputToMoveMs=3 inputToFrameMs=24',
        'event=startup_dock_switch target=history elapsedMs=38 selectToFrameMs=21',
      ]);
    } finally {
      trace.dispose();
    }
  });

  testWidgets('卸载时丢弃已排队但还没有提交的响应帧', (tester) async {
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add);
    tester.binding.pointerRouter.route(
      const PointerScrollEvent(scrollDelta: Offset(0, 120)),
    );
    trace.homeScrolled(() => true);
    trace.dockSelected('search');
    trace.dockBuilt('search', () => true);
    trace.dispose();
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(lines.where((s) => s.contains('ToFrameMs=')), isEmpty);
  });

  testWidgets('启动观测只计超时部分，区分滚轮和按下，到期自动停止', (tester) async {
    var now = 0;
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add, elapsedMs: () => now);
    addTearDown(trace.dispose);
    final router = tester.binding.pointerRouter;
    now = 100;
    await tester.pump(const Duration(milliseconds: 100));
    router.route(const PointerScrollEvent(scrollDelta: Offset(0, 120)));
    router.route(const PointerScrollEvent(scrollDelta: Offset(0, -120)));
    now = 550;
    await tester.pump(const Duration(milliseconds: 100));
    router.route(const PointerDownEvent());
    now = 650;
    await tester.pump(const Duration(milliseconds: 100));
    expect(lines.where((l) => l.contains('kind=wheel')), hasLength(1));
    expect(lines.where((l) => l.contains('kind=down')), hasLength(1));
    expect(lines, contains(contains('delayMs=350')));
    await tester.pump(const Duration(seconds: 20));
    expect(lines.last, contains('event=startup_responsiveness'));
    expect(lines.last, contains('maxLoopDelayMs=350'));
    final count = lines.length;
    trace.dispose();
    await tester.pump(const Duration(seconds: 1));
    expect(lines, hasLength(count));
  });

  testWidgets('提前卸载后不再采集输入或输出统计', (tester) async {
    final lines = <String>[];
    final trace = StartupInteractionTrace(lines.add);
    trace.dispose();
    tester.binding.pointerRouter.route(const PointerDownEvent());
    await tester.pump(const Duration(seconds: 21));
    expect(lines, isEmpty);
  });
}
