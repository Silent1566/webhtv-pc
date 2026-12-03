import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/scheduler.dart';

import 'log_service.dart';

const detailWorkDiagnostics = bool.fromEnvironment('WEBHTV_DETAIL_WORK_DIAGNOSTICS');

enum DetailEntryWork { pagePrepare, externalPrepare, historyRead, favoriteRead, detailLayout }

/// Click-relative diagnostics; frame timings describe app frames, not just this route.
class DetailEntryTrace {
  DetailEntryTrace({
    required this.log,
    Duration Function()? elapsed,
    Timer Function(Duration, void Function())? scheduleTimer,
    this.workDiagnostics = detailWorkDiagnostics,
  }) : entryId = ++_nextEntryId {
    final clock = Stopwatch()..start();
    _elapsed = elapsed ?? (() => clock.elapsed);
    _scheduleTimer = scheduleTimer ?? Timer.new;
    _startedAt = _elapsed();
    _mark('click');
    _scheduleLoopProbe(_startedAt + loopSamplePeriod);
    _deadline = _scheduleTimer(entryDeadline, () => finish('entry_timeout'));
  }

  static DetailEntryTrace start(LogService log) {
    final trace = DetailEntryTrace(log: log);
    final binding = SchedulerBinding.instance;
    final frame = binding.platformDispatcher.frameData.frameNumber;
    if (frame >= 0) {
      trace.beginFrames(
        binding.schedulerPhase == SchedulerPhase.persistentCallbacks
            ? frame
            : frame + 1,
        binding: binding,
      );
    }
    return trace;
  }

  static const loopSamplePeriod = Duration(milliseconds: 100);
  static const entryDeadline = Duration(seconds: 5);
  // Release FrameTiming batches arrive about once per second, not on a deadline.
  static const frameDrainDeadline = Duration(seconds: 2);
  static int _nextEntryId = 0;

  final LogService log;
  final int entryId;
  final bool workDiagnostics;
  final Map<DetailEntryWork, int> _workUs = {};
  final Map<DetailEntryWork, int> _workCalls = {};
  late final Duration Function() _elapsed;
  late final Timer Function(Duration, void Function()) _scheduleTimer;
  late final Duration _startedAt;
  final Set<String> _stages = {};
  int _lastStageMs = 0;
  Duration? _lookupDuration;
  Duration? _routeAt;
  Duration? _firstBuildAt;
  Duration? _firstShellAt;
  Duration? _nextProbeAt;
  Duration? _maxLoopDelay;
  Duration? _firstBuildFrameDuration;
  int? _firstBuildFrame;
  int? _frameStart;
  int? _frameEnd;
  int _observedThrough = -1;
  int? _lastSampleFrame;
  int _frameSamples = 0;
  int _maxBuildUs = 0;
  int _maxRasterUs = 0;
  int _maxTotalUs = 0;
  int _loopSamples = 0;
  int? _detailRunId;
  String? _kind;
  String? _loopStatus;
  FrameTiming? _worstFrame;
  Timer? _loopTimer;
  Timer? _deadline;
  SchedulerBinding? _binding;
  TimingsCallback? _timingsCallback;
  bool _finished = false;

  bool get finished => _finished;

  void beginFrames(int firstFrameNumber, {SchedulerBinding? binding}) {
    if (_finished || _frameStart != null || firstFrameNumber < 0) return;
    _frameStart = firstFrameNumber;
    if (binding == null) return;
    _binding = binding;
    _timingsCallback = recordFrames;
    binding.addTimingsCallback(_timingsCallback!);
  }

  T lookup<T>(T Function() action, {required bool crossSource}) {
    if (_finished) return action();
    final started = _elapsed();
    _mark('lookup_start', fields: 'scope=${crossSource ? 'cross' : 'active'}');
    try {
      return action();
    } finally {
      _lookupDuration = _elapsed() - started;
      _mark(
        'lookup_end',
        fields: 'lookupMs=${_lookupDuration!.inMilliseconds}',
      );
    }
  }

  void sourceReady({required bool found}) =>
      _mark('source_result', fields: 'found=$found');

  void routePushed() {
    if (_routeAt != null || _finished) return;
    _routeAt = _elapsed();
    _mark('route');
  }

  void firstBuild({required int frameNumber}) {
    if (_firstBuildAt != null || _finished) return;
    _firstBuildAt = _elapsed();
    _firstBuildFrame = frameNumber < 0 ? null : frameNumber;
    _mark('first_build', fields: 'frameNumber=${_firstBuildFrame ?? 'none'}');
  }

  T measureFirstBuild<T>(
    DetailEntryWork work,
    T Function() action, {
    int? frameNumber,
    SchedulerPhase? phase,
  }) {
    if (!workDiagnostics || _finished || _firstBuildFrame == null) {
      return action();
    }
    final renderingPhase = phase ?? SchedulerBinding.instance.schedulerPhase;
    if (renderingPhase != SchedulerPhase.persistentCallbacks) return action();
    final frame = frameNumber ??
        SchedulerBinding.instance.platformDispatcher.frameData.frameNumber;
    if (frame != _firstBuildFrame) return action();
    final started = _elapsed();
    try {
      return action();
    } finally {
      final micros = math.max(0, (_elapsed() - started).inMicroseconds);
      _workUs[work] = (_workUs[work] ?? 0) + micros;
      _workCalls[work] = (_workCalls[work] ?? 0) + 1;
    }
  }

  String get _workSummary => !workDiagnostics ? '' : [
    ' workRevision=real-source-v1 workAccounting=inclusive_scopes',
    for (final work in DetailEntryWork.values)
      ' ${work.name}Us=${_workUs[work] ?? 'none'}'
      ' ${work.name}Calls=${_workCalls[work] ?? 0}',
    ' descendantBuildUs=unobserved sharedFrameUs=unobserved',
  ].join();

  void linkDetailRun(int runId) {
    if (_detailRunId != null || _finished) return;
    _detailRunId = runId;
    _mark('detail_run', fields: 'run=$runId');
  }

  void firstShell({required int frameNumber, required String kind}) {
    if (_firstShellAt != null || _finished) return;
    _firstShellAt = _elapsed();
    _kind = kind;
    _mark('first_shell', fields: 'kind=$kind');
    _stopLoopProbe();
    _deadline?.cancel();
    if (_frameStart == null || frameNumber < _frameStart!) {
      // Let the same postframe callback link its newly-created detail run first.
      _deadline = _scheduleTimer(
        Duration.zero,
        () => finish('no_engine_frame'),
      );
      return;
    }
    _frameEnd = frameNumber;
    if (_observedThrough >= frameNumber) {
      _deadline = _scheduleTimer(
        Duration.zero,
        () => finish('frames_complete'),
      );
      return;
    }
    _deadline = _scheduleTimer(
      frameDrainDeadline,
      () => finish('frame_timeout'),
    );
  }

  void recordFrames(List<FrameTiming> timings) {
    final start = _frameStart;
    if (_finished || start == null) return;
    for (final frame in timings) {
      final number = frame.frameNumber;
      if (number <= _observedThrough) continue;
      _observedThrough = number;
      if (number < start || (_frameEnd != null && number > _frameEnd!)) {
        continue;
      }
      _lastSampleFrame = number;
      _frameSamples++;
      _maxBuildUs = math.max(_maxBuildUs, frame.buildDuration.inMicroseconds);
      _maxRasterUs = math.max(
        _maxRasterUs,
        frame.rasterDuration.inMicroseconds,
      );
      final total = frame.totalSpan.inMicroseconds;
      if (_worstFrame == null || total > _maxTotalUs) _worstFrame = frame;
      _maxTotalUs = math.max(_maxTotalUs, total);
      if (number == _firstBuildFrame) {
        _firstBuildFrameDuration = frame.buildDuration;
      }
    }
    if (_frameEnd != null && _observedThrough >= _frameEnd!) {
      finish('frames_complete');
    }
  }

  void finish(String reason) {
    if (_finished) return;
    _stopLoopProbe();
    _finished = true;
    _deadline?.cancel();
    _deadline = null;
    final callback = _timingsCallback;
    if (callback != null) _binding!.removeTimingsCallback(callback);
    _timingsCallback = null;
    _binding = null;
    final status = _frameSamples == 0
        ? 'unavailable'
        : _frameEnd != null && _lastSampleFrame == _frameEnd
        ? 'complete'
        : 'partial';
    final worst = _worstFrame;
    final worstQueueUs = worst == null
        ? null
        : worst.timestampInMicroseconds(FramePhase.rasterStart) -
              worst.timestampInMicroseconds(FramePhase.buildFinish);
    log.info(
      'entry=$entryId stage=summary run=${_detailRunId ?? 'none'} '
      'elapsedMs=${(_elapsed() - _startedAt).inMilliseconds} '
      'lookupMs=${_lookupDuration?.inMilliseconds ?? 'none'} '
      'clickToFirstBuildMs=${_intervalMs(_firstBuildAt, _startedAt)} '
      'routeToFirstBuildMs=${_intervalMs(_firstBuildAt, _routeAt)} '
      'routeToFirstShellMs=${_intervalMs(_firstShellAt, _routeAt)} '
      'kind=${_kind ?? 'none'} loopSamples=$_loopSamples '
      'maxLoopDelayMs=${_formatUs(_maxLoopDelay?.inMicroseconds)} '
      'loopStatus=${_loopStatus ?? 'unavailable'} '
      'samples=$_frameSamples '
      'maxBuildMs=${_formatUs(_frameSamples == 0 ? null : _maxBuildUs)} '
      'maxRasterMs=${_formatUs(_frameSamples == 0 ? null : _maxRasterUs)} '
      'maxTotalMs=${_formatUs(_frameSamples == 0 ? null : _maxTotalUs)} '
      'firstBuildFrameMs=${_formatUs(_firstBuildFrameDuration?.inMicroseconds)} '
      'worstFrameNumber=${worst?.frameNumber ?? 'none'} '
      'worstVsyncMs=${_formatUs(worst?.vsyncOverhead.inMicroseconds)} '
      'worstBuildMs=${_formatUs(worst?.buildDuration.inMicroseconds)} '
      'worstRasterQueueMs=${_formatUs(worstQueueUs)} '
      'worstRasterMs=${_formatUs(worst?.rasterDuration.inMicroseconds)} '
      'timingStatus=$status reason=$reason$_workSummary',
      scope: 'detail-entry-perf',
    );
  }

  void _scheduleLoopProbe(Duration expectedAt) {
    _nextProbeAt = expectedAt;
    final delay = expectedAt - _elapsed();
    _loopTimer = _scheduleTimer(delay.isNegative ? Duration.zero : delay, () {
      if (_finished || _firstShellAt != null) return;
      final now = _elapsed();
      final late = now - expectedAt;
      _maxLoopDelay = Duration(
        microseconds: math.max(
          _maxLoopDelay?.inMicroseconds ?? 0,
          late.inMicroseconds,
        ),
      );
      _loopSamples++;
      _loopStatus = 'observed';
      if (now - _startedAt >= entryDeadline) {
        finish('entry_timeout');
      } else {
        _scheduleLoopProbe(now + loopSamplePeriod);
      }
    });
  }

  void _stopLoopProbe() {
    _loopTimer?.cancel();
    _loopTimer = null;
    final due = _nextProbeAt;
    _nextProbeAt = null;
    if (due == null) return;
    final overdue = _elapsed() - due;
    if (overdue <= Duration.zero) return;
    if (_maxLoopDelay == null || overdue > _maxLoopDelay!) {
      _maxLoopDelay = overdue;
    }
    _loopStatus = _loopSamples == 0 ? 'lower_bound' : 'partial';
  }

  void _mark(String stage, {String fields = ''}) {
    if (_finished || !_stages.add(stage)) return;
    final elapsedMs = (_elapsed() - _startedAt).inMilliseconds;
    final deltaMs = elapsedMs - _lastStageMs;
    _lastStageMs = elapsedMs;
    log.info(
      'entry=$entryId stage=$stage '
      '${fields.isEmpty ? '' : '$fields '}'
      'elapsedMs=$elapsedMs deltaMs=$deltaMs',
      scope: 'detail-entry-perf',
    );
  }

  static String _intervalMs(Duration? end, Duration? start) =>
      end == null || start == null ? 'none' : '${(end - start).inMilliseconds}';
  static String _formatUs(int? microseconds) =>
      microseconds == null ? 'none' : (microseconds / 1000).toStringAsFixed(1);
}
