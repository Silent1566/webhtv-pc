import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FramePhase;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';

import '../core/startup_probe.dart';

export '../core/startup_probe.dart';

/// 从 interactive 起短时采样，不请求帧、不参与手势竞争。只记录输入类型、
/// 栏目名和耗时，不记录坐标或内容。帧末指 Flutter 提交帧，不是物理上屏。
class StartupInteractionTrace implements StartupProbe {
  StartupInteractionTrace(this._log, {int Function()? elapsedMs, int? originUs, Stream<int>? heartbeats}) {
    _originUs = originUs ?? startupNowUs();
    _elapsed = elapsedMs ?? () => (startupNowUs() - _originUs) ~/ 1000;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    SchedulerBinding.instance.addTimingsCallback(_frames);
    _timer = Timer.periodic(_period, (_) => _sample());
    _deadline = Timer(const Duration(seconds: 20), _finish);
    _beats = heartbeats?.listen(_beat);
  }

  static const _period = Duration(milliseconds: 100);
  final void Function(String) _log;
  late final int Function() _elapsed;
  late final int _originUs;
  late final Timer _timer;
  late final Timer _deadline;
  final _seen = <String>{};
  int _previous = 0;
  int _maxDelay = 0;
  int _stalls = 0;
  int _frameCount = 0;
  int _maxBuild = 0;
  int _maxRaster = 0;
  int _scrollFrames = 0;
  int _maxScroll = 0;
  int _dockFrames = 0;
  int _maxDock = 0;
  String _slowestDock = 'none';

  final _peaks = <StartupTask, ({int count, int ms, int end})>{};
  StartupTask? _sampleTask;
  int _sampleMs = 0;
  int _sampleEnd = 0;
  int _loopTaskEnd = 0;
  String _section = 'home';
  String _loopSection = 'none';
  int _maxLoopAt = 0;
  StartupTask? _loopTask;
  int _loopTaskMs = 0;
  int _dockToBuild = 0;
  int _dockStart = 0;
  int _buildEnd = 0, _rasterEnd = 0;
  int _buildFrame = 0, _rasterFrame = 0;
  StreamSubscription<int>? _beats;
  final _sentMs = <int>[];
  int _beatGap = 0, _beatDelivery = 0;
  int _beatGapAt = 0, _beatDeliveryAt = 0;

  void _beat(int sentUs) {
    if (!_timer.isActive) return;
    final sent = (sentUs - _originUs) ~/ 1000;
    if (_sentMs.isNotEmpty && sent - _sentMs.last > _beatGap) {
      _beatGap = sent - _sentMs.last;
      _beatGapAt = sent;
    }
    _sentMs.add(sent);
    final received = _elapsed();
    if (received - sent > _beatDelivery) {
      _beatDelivery = received - sent;
      _beatDeliveryAt = received;
    }
  }

  String _loopPending = 'none';
  final _pending = <StartupWait, int>{};
  final _waits = <StartupWait, ({int count, int ms, int end})>{};

  // 采样结束时，已在途的响应可能和截止回调一起恢复调度。只补记该调用链，
  // 不延长滚动、帧、事件循环统计，也不再启动定时器。
  int? _tailUntil;
  bool get _inSiteTail {
    final until = _tailUntil;
    return until != null &&
        identical(Zone.current[StartupProbe], this) &&
        _pending.containsKey(StartupWait.siteHome) &&
        _elapsed() <= until;
  }

  String get _inFlight =>
      _pending.isEmpty ? 'none' : _pending.keys.map((s) => s.name).join(',');

  Future<T> siteHome<T>(Future<T> Function() action) {
    if (!_timer.isActive) return action();
    return runZoned(
      () => waitFor(StartupWait.siteHome, action),
      zoneValues: {StartupProbe: this},
    );
  }

  /// 后台与主端使用同一单调时钟；workerMs 不加入同步任务预算。
  void pythonReady(StartupWorkerTiming timing) {
    if (!_timer.isActive) return;
    final dispatchedMs = (timing.dispatchedUs - _originUs) ~/ 1000;
    final finishedMs = (timing.finishedUs - _originUs) ~/ 1000;
    final receivedMs = (timing.receivedUs - _originUs) ~/ 1000;
    _log(
      'event=startup_python dispatchedMs=$dispatchedMs startMs=${(timing.startedUs - _originUs) ~/ 1000} '
      'doneMs=$finishedMs receivedMs=$receivedMs workerMs=${(timing.finishedUs - timing.startedUs) ~/ 1000} '
      'deliveryMs=${(timing.receivedUs - timing.finishedUs) ~/ 1000}',
    );
  }

  @override
  Future<T> waitFor<T>(StartupWait stage, Future<T> Function() action) async {
    if (!_timer.isActive) return action();
    final start = _elapsed();
    _pending[stage] = (_pending[stage] ?? 0) + 1;
    try {
      return await action();
    } finally {
      final remaining = _pending[stage]! - 1;
      if (remaining == 0) {
        _pending.remove(stage);
      } else {
        _pending[stage] = remaining;
      }
      if (_timer.isActive) {
        final end = _elapsed();
        final ms = end - start;
        final old = _waits[stage];
        final peak = old == null || ms > old.ms;
        _waits[stage] = (
          count: (old?.count ?? 0) + 1,
          ms: peak ? ms : old.ms,
          end: peak ? end : old.end,
        );
      } else if (stage != StartupWait.siteHome && _inSiteTail) {
        final end = _elapsed();
        _log(
          'event=startup_tail_wait stage=${stage.name} ms=${end - start} endMs=$end',
        );
      }
    }
  }

  /// 只包同步段。嵌套任务各自计时，不能相加，也不能据此断定卡顿原因。
  @override
  T measure<T>(StartupTask task, T Function() action) {
    if (!_timer.isActive) {
      // 补记只针对在途请求，不能让刷盘本身再生成一条待写日志。
      if (task == StartupTask.logFlush || !_inSiteTail) return action();
      final start = _elapsed();
      try {
        return action();
      } finally {
        final end = _elapsed();
        _log(
          'event=startup_tail_sync task=${task.name} ms=${end - start} endMs=$end',
        );
      }
    }
    final start = _elapsed();
    try {
      return action();
    } finally {
      final end = _elapsed();
      final ms = end - start;
      final old = _peaks[task];
      final peak = old == null || ms > old.ms;
      _peaks[task] = (
        count: (old?.count ?? 0) + 1,
        ms: peak ? ms : old.ms,
        end: peak ? end : old.end,
      );
      if (ms > _sampleMs) {
        _sampleTask = task;
        _sampleMs = ms;
        _sampleEnd = end;
      }
    }
  }

  int? _wheelAt;
  bool _scrollQueued = false;
  ({String target, int start})? _dock;

  // 指针信号解析器在同一次分发中同步移动 ScrollPosition；到微任务时
  // 尚无位移的滚轮已被边界、嵌套列表等消耗，不能归给之后的滚动。
  void homeScrolled(bool Function() current) {
    final input = _wheelAt;
    if (!_timer.isActive || input == null || _scrollQueued) return;
    _wheelAt = null;
    _scrollQueued = true;
    final moved = _elapsed();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      if (!_timer.isActive || !current()) return;
      final now = _elapsed();
      _maxScroll = math.max(_maxScroll, now - input);
      if (++_scrollFrames != 1) return;
      _log(
        'event=startup_home_scroll elapsedMs=$now inputToMoveMs=${moved - input} '
        'inputToFrameMs=${now - input}',
      );
    });
  }

  void dockSelected(String target) {
    if (!_timer.isActive) return;
    _dock = (target: target, start: _elapsed());
  }

  // 从选择动作算到目标页实际构建的帧末，不包含按下后等待松手的时间。
  void dockBuilt(String section, bool Function() current) {
    if (!_timer.isActive) return;
    // 最近进入构建的外壳栏目，包含非底栏入口；不代表 GPU 已上屏。
    _section = section;
    final pending = _dock;
    if (pending == null) return;
    if (pending.target != section) {
      _dock = null;
      return;
    }
    final built = _elapsed();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_timer.isActive || pending != _dock) return;
      _dock = null;
      if (!current()) return;
      final now = _elapsed();
      if (_dockFrames == 0 || now - pending.start > _maxDock) {
        _maxDock = now - pending.start;
        _slowestDock = section;
        _dockToBuild = built - pending.start;
        _dockStart = pending.start;
      }
      if (++_dockFrames != 1) return;
      _log(
        'event=startup_dock_switch target=$section elapsedMs=$now '
        'selectToFrameMs=${now - pending.start}',
      );
    });
  }

  void _pointer(PointerEvent event) {
    if (event is PointerScrollEvent &&
        event.scrollDelta.dy != 0 &&
        !_scrollQueued) {
      _wheelAt = _elapsed();
      scheduleMicrotask(() => _wheelAt = null);
    }
    final kind = switch (event) {
      PointerScrollEvent() => 'wheel',
      PointerDownEvent() => 'down',
      _ => null,
    };
    if (kind != null && _seen.add(kind)) {
      _log('event=startup_input kind=$kind elapsedMs=${_elapsed()}');
    }
  }

  void _frames(List<FrameTiming> frames) {
    _frameCount += frames.length;
    for (final frame in frames) {
      if (frame.buildDuration.inMilliseconds > _maxBuild) {
        _maxBuild = frame.buildDuration.inMilliseconds;
        _buildFrame = frame.frameNumber;
        _buildEnd = (frame.timestampInMicroseconds(FramePhase.buildFinish) - _originUs) ~/ 1000;
      }
      if (frame.rasterDuration.inMilliseconds > _maxRaster) {
        _maxRaster = frame.rasterDuration.inMilliseconds;
        _rasterFrame = frame.frameNumber;
        _rasterEnd = (frame.timestampInMicroseconds(FramePhase.rasterFinish) - _originUs) ~/ 1000;
      }
    }
  }

  void _sample() {
    final now = _elapsed();
    final delay = now - _previous - _period.inMilliseconds;
    _previous = now;
    if (delay > _maxDelay) {
      _maxDelay = delay;
      _maxLoopAt = now;
      _loopTask = _sampleTask;
      _loopTaskMs = _sampleMs;
      _loopTaskEnd = _sampleEnd;
      _loopSection = _section;
      _loopPending = _inFlight;
    }
    if (delay >= 100 && ++_stalls <= 12) {
      final task = _sampleTask;
      final detail = task == null
          ? ''
          : ' sampleTask=${task.name} taskMs=$_sampleMs taskEndMs=$_sampleEnd';
      _log(
        'event=startup_loop_delay elapsedMs=$now delayMs=$delay$detail pending=$_inFlight section=$_section '
        'startMs=${now - delay - _period.inMilliseconds}',
      );
    }
    _sampleTask = null;
    _sampleMs = 0;
    _sampleEnd = 0;
  }

  void _finish() {
    _sample();
    _stopSampling();
    // 回调可能晚于定时器恢复，按发送时间在开放区间内归窗。
    final start = _maxLoopAt - _maxDelay - _period.inMilliseconds;
    final duringLoop = _sentMs.where((t) => t > start && t < _maxLoopAt).length;
    if (_pending.containsKey(StartupWait.siteHome)) {
      _tailUntil = _previous + const Duration(seconds: 2).inMilliseconds;
    }
    for (final entry in _waits.entries) {
      final value = entry.value;
      _log(
        'event=startup_wait stage=${entry.key.name} count=${value.count} '
        'maxMs=${value.ms} endMs=${value.end}',
      );
    }
    for (final entry in _peaks.entries) {
      final value = entry.value;
      _log(
        'event=startup_sync task=${entry.key.name} count=${value.count} '
        'maxMs=${value.ms} endMs=${value.end}',
      );
    }
    _log(
      'event=startup_responsiveness elapsedMs=$_previous stalls=$_stalls '
      'maxLoopDelayMs=$_maxDelay frames=$_frameCount '
      'maxBuildMs=$_maxBuild maxRasterMs=$_maxRaster '
      'scrollFrames=$_scrollFrames maxScrollMs=$_maxScroll '
      'dockFrames=$_dockFrames maxDockMs=$_maxDock slowestDock=$_slowestDock '
      'maxLoopAtMs=$_maxLoopAt loopTask=${_loopTask?.name ?? 'none'} '
      'loopTaskMs=$_loopTaskMs loopPending=$_loopPending '
      'loopSection=$_loopSection loopTaskEndMs=$_loopTaskEnd '
      'dockToBuildMs=$_dockToBuild dockBuildToFrameMs=${_maxDock - _dockToBuild} '
      'dockStartMs=$_dockStart dockEndMs=${_dockStart + _maxDock} '
      'buildFrame=$_buildFrame buildEndMs=$_buildEnd rasterFrame=$_rasterFrame rasterEndMs=$_rasterEnd '
      'beats=${_sentMs.length} loopBeats=$duringLoop maxBeatGapMs=$_beatGap beatGapAtMs=$_beatGapAt '
      'maxBeatDeliveryMs=$_beatDelivery beatDeliveryAtMs=$_beatDeliveryAt',
    );
  }

  void dispose() {
    _tailUntil = null;
    _stopSampling();
  }

  void _stopSampling() {
    if (!_timer.isActive) return;
    _timer.cancel();
    _deadline.cancel();
    unawaited(_beats?.cancel());
    _beats = null;
    _dock = null;
    _wheelAt = null;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    SchedulerBinding.instance.removeTimingsCallback(_frames);
  }
}
