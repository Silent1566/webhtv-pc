import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/detail_entry_trace.dart';

import 'support/detail_test_seams.dart';

class _ScheduledTimer implements Timer {
  _ScheduledTimer(this.due, this.callback);
  final Duration due;
  final void Function() callback;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;
  @override
  int get tick => _tick;
  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _active = false;
    _tick++;
    callback();
  }
}

class _FrameBinding extends Fake implements SchedulerBinding {
  final callbacks = <TimingsCallback>{};
  @override
  void addTimingsCallback(TimingsCallback callback) => callbacks.add(callback);
  @override
  void removeTimingsCallback(TimingsCallback callback) =>
      callbacks.remove(callback);

  void emit(List<FrameTiming> timings) {
    for (final callback in List<TimingsCallback>.of(callbacks)) {
      callback(timings);
    }
  }
}

class _Clock {
  Duration now = Duration.zero;
  final timers = <_ScheduledTimer>[];
  Timer schedule(Duration delay, void Function() callback) {
    final timer = _ScheduledTimer(now + delay, callback);
    timers.add(timer);
    return timer;
  }

  int get pending => timers.where((timer) => timer.isActive).length;

  void fireDueAt(Duration value) {
    now = value;
    final due =
        timers.where((timer) => timer.isActive && timer.due <= value).toList()
          ..sort((a, b) => a.due.compareTo(b.due));
    for (final timer in due) {
      timer.fire();
    }
  }
}

FrameTiming _frame(
  int number, {
  int build = 1000,
  int vsync = 0,
  int queue = 0,
  int raster = 1000,
}) => FrameTiming(
  vsyncStart: number * 10000000,
  buildStart: number * 10000000 + vsync,
  buildFinish: number * 10000000 + vsync + build,
  rasterStart: number * 10000000 + vsync + build + queue,
  rasterFinish: number * 10000000 + vsync + build + queue + raster,
  rasterFinishWallTime: 0,
  frameNumber: number,
);

DetailEntryTrace _trace(MemoryOnlyLogService log, _Clock clock) =>
    DetailEntryTrace(
      log: log,
      elapsed: () => clock.now,
      scheduleTimer: clock.schedule,
    );

String _summary(MemoryOnlyLogService log) => log.entries
    .singleWhere(
      (entry) =>
          entry.scope == 'detail-entry-perf' &&
          entry.message.contains('stage=summary '),
    )
    .message;

void main() {
  test('lookup, route, first build and shell use click-relative time and one detail run', () {
    final clock = _Clock();
    final log = MemoryOnlyLogService();
    final trace = _trace(log, clock);
    trace.beginFrames(100);
    final result = trace.lookup(() {
      expect(log.entries.last.message, contains('stage=lookup_start '));
      clock.now = const Duration(milliseconds: 240);
      return 'resolved';
    }, crossSource: true);
    expect(result, 'resolved');
    trace.sourceReady(found: true);
    clock.now = const Duration(milliseconds: 270);
    trace.routePushed();
    clock.now = const Duration(milliseconds: 300);
    trace.firstBuild(frameNumber: 101);
    clock.fireDueAt(const Duration(milliseconds: 350));
    trace.linkDetailRun(17);
    clock.now = const Duration(milliseconds: 370);
    trace.firstShell(frameNumber: 102, kind: 'source');
    trace.recordFrames([
      _frame(99, build: 9000000),
      _frame(100, build: 4000),
      _frame(101, build: 30000, vsync: 1000, queue: 2000, raster: 2000),
      _frame(102, build: 2000),
      _frame(103, build: 9000000),
    ]);

    final summary = _summary(log);
    expect(
      log.entries.map((entry) => entry.message),
      everyElement(startsWith('entry=${trace.entryId} ')),
    );
    expect(summary, contains('run=17 '));
    expect(summary, contains('lookupMs=240'));
    expect(summary, contains('clickToFirstBuildMs=300'));
    expect(summary, contains('routeToFirstBuildMs=30'));
    expect(summary, contains('routeToFirstShellMs=100'));
    expect(summary, contains('loopSamples=1'));
    expect(summary, contains('maxLoopDelayMs=250.0'));
    expect(summary, contains('loopStatus=observed'));
    expect(summary, contains('samples=3'));
    expect(summary, contains('maxBuildMs=30.0'));
    expect(summary, contains('firstBuildFrameMs=30.0'));
    expect(summary, contains('maxTotalMs=35.0'));
    expect(summary, contains('timingStatus=complete'));
    expect(trace.finished, isTrue);
    expect(clock.pending, 0);
    trace.firstBuild(frameNumber: 105);
    trace.firstShell(frameNumber: 105, kind: 'source');
    trace.linkDetailRun(99);
    trace.recordFrames([_frame(105, build: 9000000)]);
    trace.finish('disposed');
    expect(
      log.entries.where((entry) => entry.message.contains('stage=summary ')),
      hasLength(1),
    );
    expect(
      log.entries.where(
        (entry) => entry.message.contains('stage=first_build '),
      ),
      hasLength(1),
    );
    expect(log.entries.length, lessThanOrEqualTo(9));
  });

  test('an overdue first loop probe at disposal is a lower bound, not a zero-delay sample', () {
    final clock = _Clock();
    final log = MemoryOnlyLogService();
    final trace = _trace(log, clock);
    clock.now = const Duration(milliseconds: 350);
    trace.finish('disposed');
    final summary = _summary(log);
    expect(summary, contains('loopSamples=0'));
    expect(summary, contains('loopStatus=lower_bound'));
    expect(summary, contains('maxLoopDelayMs=250.0'));
    expect(summary, contains('run=none '));
    expect(summary, contains('timingStatus=unavailable'));
    expect(clock.pending, 0);
  });

  test(
    'no timer or frame sample is explicitly unavailable on cancellation',
    () {
      final clock = _Clock();
      final log = MemoryOnlyLogService();
      final trace = _trace(log, clock);
      clock.now = const Duration(milliseconds: 10);
      trace.finish('cancelled');
      expect(_summary(log), contains('loopStatus=unavailable'));
      expect(_summary(log), contains('maxLoopDelayMs=none'));
      expect(_summary(log), contains('samples=0'));
      expect(_summary(log), contains('routeToFirstShellMs=none'));
      expect(_summary(log), contains('firstBuildFrameMs=none'));
      expect(_summary(log), contains('timingStatus=unavailable'));
      clock.fireDueAt(const Duration(seconds: 30));
      expect(clock.pending, 0);
      expect(log.entries, hasLength(2));
    },
  );

  test(
    'release timing batches delayed past one second still include first build',
    () {
      final clock = _Clock();
      final log = MemoryOnlyLogService();
      final trace = _trace(log, clock);
      trace.beginFrames(42);
      trace.firstBuild(frameNumber: 42);
      clock.now = const Duration(milliseconds: 200);
      trace.firstShell(frameNumber: 42, kind: 'source');
      clock.fireDueAt(const Duration(milliseconds: 1300));
      expect(
        trace.finished,
        isFalse,
        reason: 'release engine reports about once per second, not a hard one-second deadline',
      );
      trace.recordFrames([_frame(42, build: 130300)]);
      expect(trace.finished, isTrue);
      expect(_summary(log), contains('firstBuildFrameMs=130.3'));
      expect(_summary(log), contains('samples=1'));
      expect(_summary(log), contains('reason=frames_complete'));
      expect(clock.pending, 0);
    },
  );

  test(
    'frame drain is bounded after shell and loop probing does not continue',
    () {
      final clock = _Clock();
      final log = MemoryOnlyLogService();
      final trace = _trace(log, clock);
      trace.beginFrames(20);
      trace.routePushed();
      trace.firstBuild(frameNumber: 20);
      trace.recordFrames([_frame(20, build: 9000)]);
      clock.now = const Duration(milliseconds: 20);
      trace.firstShell(frameNumber: 21, kind: 'synthetic');
      expect(clock.pending, 1);
      clock.fireDueAt(const Duration(milliseconds: 2019));
      expect(trace.finished, isFalse);
      clock.fireDueAt(const Duration(milliseconds: 2020));
      expect(trace.finished, isTrue);
      expect(_summary(log), contains('reason=frame_timeout'));
      expect(_summary(log), contains('kind=synthetic'));
      expect(_summary(log), contains('samples=1'));
      expect(_summary(log), contains('timingStatus=partial'));
      expect(_summary(log), contains('loopSamples=0'));
      expect(clock.pending, 0);
    },
  );

  test('entry deadline ends stalled preparation without per-probe logging', () {
    final clock = _Clock();
    final log = MemoryOnlyLogService();
    final trace = _trace(log, clock);
    for (var step = 1; step <= 50; step++) {
      clock.fireDueAt(Duration(milliseconds: 100 * step));
    }
    expect(trace.finished, isTrue);
    expect(_summary(log), contains('reason=entry_timeout'));
    expect(_summary(log), contains('routeToFirstShellMs=none'));
    expect(clock.pending, 0);
    expect(log.entries, hasLength(2));
    final count = log.entries.length;
    clock.fireDueAt(const Duration(seconds: 60));
    expect(log.entries, hasLength(count));
  });

  test(
    'failed lookup still records its duration and cleans up on fallback',
    () {
      final clock = _Clock();
      final log = MemoryOnlyLogService();
      final trace = _trace(log, clock);
      expect(
        () => trace.lookup<void>(() {
          clock.now = const Duration(milliseconds: 80);
          throw StateError('controlled lookup failure');
        }, crossSource: true),
        throwsStateError,
      );
      trace.finish('fallback');
      expect(_summary(log), contains('lookupMs=80'));
      expect(_summary(log), contains('reason=fallback'));
      expect(_summary(log), contains('timingStatus=unavailable'));
      expect(clock.pending, 0);
    },
  );

  for (final kind in ['folder', 'account']) {
    test(
      '$kind shell without a media load never borrows an old run or claims a frame',
      () {
        final clock = _Clock();
        final log = MemoryOnlyLogService();
        final trace = _trace(log, clock);
        trace.routePushed();
        trace.firstBuild(frameNumber: -1);
        trace.firstShell(frameNumber: -1, kind: kind);
        clock.fireDueAt(const Duration(seconds: 1));
        expect(_summary(log), contains('kind=$kind'));
        expect(_summary(log), contains('run=none '));
        expect(_summary(log), contains('timingStatus=unavailable'));
        expect(clock.pending, 0);
      },
    );
  }
  test('finishing removes its frame callback and ignores late or duplicate batches', () {
    final clock = _Clock();
    final log = MemoryOnlyLogService();
    final binding = _FrameBinding();
    final trace = _trace(log, clock);
    trace.beginFrames(10, binding: binding);
    expect(binding.callbacks, hasLength(1));
    binding.emit([_frame(9, build: 9000000), _frame(10, build: 12000)]);
    binding.emit([_frame(10, build: 9000000), _frame(11, build: 3000)]);
    trace.finish('disposed');
    expect(_summary(log), contains('samples=2'));
    expect(_summary(log), contains('maxBuildMs=12.0'));
    expect(_summary(log), contains('timingStatus=partial'));
    expect(binding.callbacks, isEmpty);
    expect(clock.pending, 0);
    binding.emit([_frame(12, build: 9000000)]);
    expect(log.entries, hasLength(2));
  });
}
