import 'package:webhtv_pc/core/edited_hls_timeline.dart';

enum HlsAdSeekKind { manual, automaticSkip }

enum HlsAdRecoveryPhase {
  idle,
  waitingForFileStart,
  waitingForFileLoaded,
  waitingForRestart,
  awaitingLanding,
  awaitingProgress,
  ready,
}

/// Pure guard for position, end-event, recovery, and cache-stall signals around
/// edited-HLS cuts. The host adapter supplies monotonically increasing sample ids
/// and calls the lifecycle methods from its own media/file callbacks.
class HlsAdBoundaryRecovery {
  HlsAdBoundaryRecovery({
    required int mediaGeneration,
    EditedHlsTimeline? timeline,
    this.cacheTimeout = const Duration(seconds: 15),
  }) : _generation = mediaGeneration {
    _timeline = timeline;
  }

  static const int _boundaryToleranceMs = 250;
  static const int _targetToleranceMs = 250;
  static const int _minimumForwardProgressMs = 250;
  static const int _manualForwardProgressMs = 1500;

  int _generation;
  EditedHlsTimeline? _timeline;
  HlsAdRecoveryPhase _phase = HlsAdRecoveryPhase.idle;
  HlsAdSeekKind? _seekKind;
  int? _targetMs;
  int? _lastPositionMs;
  int? _lastSequence;
  int _issuedPositionSequence = 0;
  int _minimumPositionSequence = 1;
  int? _landedPositionMs;
  int? _restartSequence;
  bool _reloadReserved = false;
  bool _cacheArmed = true;
  bool _cacheWasPaused = false;
  DateTime? _cacheStartedAt;

  final Duration cacheTimeout;
  int get mediaGeneration => _generation;
  HlsAdRecoveryPhase get phase => _phase;
  HlsAdSeekKind? get seekKind => _seekKind;
  int? get targetMs => _targetMs;
  int? get latestPositionMs => _lastPositionMs;
  bool get reloadReserved => _reloadReserved;

  void bindMedia({required int generation, EditedHlsTimeline? timeline}) {
    if (generation < _generation) return;
    if (generation == _generation) {
      _timeline = timeline;
      return;
    }
    _generation = generation;
    _timeline = timeline;
    _phase = HlsAdRecoveryPhase.idle;
    _seekKind = null;
    _targetMs = null;
    _lastPositionMs = null;
    _lastSequence = null;
    _issuedPositionSequence = 0;
    _minimumPositionSequence = 1;
    _landedPositionMs = null;
    _restartSequence = null;
    _reloadReserved = false;
    _cacheArmed = true;
    _cacheWasPaused = false;
    _cacheStartedAt = null;
  }

  void bindTimeline(EditedHlsTimeline? timeline) => _timeline = timeline;

  bool beginSeek({required int targetMs, required HlsAdSeekKind kind}) {
    final durationMs = _timeline?.durationMs;
    if (targetMs < 0 || (durationMs != null && targetMs >= durationMs)) {
      return false;
    }
    _targetMs = targetMs;
    _seekKind = kind;
    _minimumPositionSequence = _issuedPositionSequence + 1;
    _landedPositionMs = null;
    return true;
  }

  /// Allocate this synchronously when issuing a native async position read.
  /// Samples issued before seek/reload are then rejected even if they complete late.
  int nextPositionSampleSequence() => ++_issuedPositionSequence;

  /// Accepts only fresh, monotonic position samples from the active media file.
  /// Returns true once the sample has been consumed, including recovery samples.
  bool observePosition({
    required int generation,
    required int sequence,
    required int positionMs,
    required bool playing,
  }) {
    if (generation != _generation ||
        sequence < 0 ||
        positionMs < 0 ||
        sequence < _minimumPositionSequence ||
        (_lastSequence != null && sequence <= _lastSequence!)) {
      return false;
    }
    if (sequence > _issuedPositionSequence) _issuedPositionSequence = sequence;
    _lastSequence = sequence;
    _lastPositionMs = positionMs;
    if (_phase == HlsAdRecoveryPhase.awaitingLanding &&
        (_restartSequence == null || sequence > _restartSequence!)) {
      final target = _targetMs;
      if (target != null && (positionMs - target).abs() <= _targetToleranceMs) {
        _landedPositionMs = positionMs;
        _phase = HlsAdRecoveryPhase.awaitingProgress;
      }
    } else if (_phase == HlsAdRecoveryPhase.awaitingProgress) {
      final landed = _landedPositionMs;
      final target = _targetMs;
      final requiredProgress = _seekKind == HlsAdSeekKind.manual
          ? _manualForwardProgressMs
          : _minimumForwardProgressMs;
      if (playing &&
          landed != null &&
          target != null &&
          positionMs - landed >= requiredProgress &&
          positionMs > target + requiredProgress) {
        _phase = HlsAdRecoveryPhase.ready;
      }
    }
    if (_phase == HlsAdRecoveryPhase.idle ||
        _phase == HlsAdRecoveryPhase.ready) {
      final durationMs = _timeline?.durationMs ?? 0;
      final atNaturalTail =
          durationMs > 0 && positionMs >= durationMs - _boundaryToleranceMs;
      final target = _targetMs;
      if (atNaturalTail ||
          (target != null && positionMs > target + _targetToleranceMs)) {
        _targetMs = null;
        _seekKind = null;
      }
    }
    return true;
  }

  bool isFreshSample({required int generation, required int sequence}) =>
      generation == _generation && _lastSequence == sequence;

  bool isAtEditedAdBoundary(int positionMs) => _isNearBoundary(positionMs);

  /// A stale/unavailable sample never authorizes EOF; real file-tail EOF wins.
  bool shouldSuppressNativeEnd({
    required int generation,
    required int sequence,
  }) {
    if (generation != _generation ||
        _lastPositionMs == null ||
        sequence < _minimumPositionSequence ||
        _lastSequence != sequence) {
      return true;
    }
    final positionMs = _lastPositionMs!;
    final durationMs = _timeline?.durationMs ?? 0;
    final atNaturalTail =
        durationMs > 0 && positionMs >= durationMs - _boundaryToleranceMs;
    final recoveryPending =
        _phase != HlsAdRecoveryPhase.idle && _phase != HlsAdRecoveryPhase.ready;
    // A short final fragment may never meet the manual progress threshold.
    // Only release EOF after a fresh landing, never during file replacement.
    if (atNaturalTail &&
        (!recoveryPending || _phase == HlsAdRecoveryPhase.awaitingProgress)) {
      if (recoveryPending) _phase = HlsAdRecoveryPhase.ready;
      _targetMs = null;
      _seekKind = null;
      return false;
    }
    if (_seekKind != null &&
        _targetMs != null &&
        (_phase == HlsAdRecoveryPhase.idle ||
            _phase == HlsAdRecoveryPhase.awaitingLanding ||
            _phase == HlsAdRecoveryPhase.awaitingProgress)) {
      return true;
    }
    if (recoveryPending) {
      return true;
    }
    final target = _targetMs;
    if (target != null && positionMs <= target + _targetToleranceMs) {
      return true;
    }
    return false;
  }

  /// Reserves the only in-place reload allowed for the current media generation.
  bool reserveReload({required int targetMs}) {
    final positionMs = _lastPositionMs;
    if (_reloadReserved ||
        _phase != HlsAdRecoveryPhase.idle ||
        positionMs == null) {
      return false;
    }
    if (!_isNearBoundary(positionMs) && !_isNearBoundary(targetMs)) {
      return false;
    }
    final durationMs = _timeline?.durationMs;
    if (targetMs < 0 || (durationMs != null && targetMs >= durationMs)) {
      return false;
    }
    _reloadReserved = true;
    _targetMs = targetMs;
    _phase = HlsAdRecoveryPhase.waitingForFileStart;
    _minimumPositionSequence = _issuedPositionSequence + 1;
    _landedPositionMs = null;
    _restartSequence = null;
    return true;
  }

  bool fileStarted(int generation) {
    if (_phase != HlsAdRecoveryPhase.waitingForFileStart ||
        generation != _generation + 1) {
      return false;
    }
    _generation = generation;
    _lastPositionMs = null;
    _phase = HlsAdRecoveryPhase.waitingForFileLoaded;
    return true;
  }

  bool fileLoaded(int generation) {
    if (_phase != HlsAdRecoveryPhase.waitingForFileLoaded ||
        generation != _generation) {
      return false;
    }
    _phase = HlsAdRecoveryPhase.waitingForRestart;
    return true;
  }

  bool restarted(int generation) {
    if (_phase != HlsAdRecoveryPhase.waitingForRestart ||
        generation != _generation) {
      return false;
    }
    _restartSequence = _lastSequence;
    _minimumPositionSequence = _issuedPositionSequence + 1;
    _phase = HlsAdRecoveryPhase.awaitingLanding;
    return true;
  }

  /// Returns true exactly once when a cache pause near a non-terminal cut has
  /// lasted [cacheTimeout]. Clearing cache pause rearms the next stall window.
  bool observeCache({
    required bool pausedForCache,
    required int positionMs,
    required DateTime now,
    bool canRecover = true,
  }) {
    if (!pausedForCache) {
      if (_cacheWasPaused) {
        _cacheArmed = true;
        _cacheStartedAt = null;
      }
      _cacheWasPaused = false;
      return false;
    }
    _cacheWasPaused = true;
    if (!_isNearBoundary(positionMs)) {
      _cacheStartedAt = null;
      _cacheArmed = true;
      return false;
    }
    if (_cacheArmed) {
      _cacheStartedAt = now;
      _cacheArmed = false;
      return false;
    }
    final startedAt = _cacheStartedAt;
    if (!canRecover ||
        startedAt == null ||
        now.difference(startedAt) < cacheTimeout) {
      return false;
    }
    _cacheStartedAt = null;
    return true;
  }

  bool _isNearBoundary(int positionMs) {
    final timeline = _timeline;
    if (timeline == null ||
        positionMs < 0 ||
        positionMs >= timeline.durationMs) {
      return false;
    }
    // Only interior edited-HLS cuts. Exclude the natural file endpoints so
    // stale position or cache timeout cannot manufacture a recovery at EOF.
    for (final boundary in timeline.editCutBoundariesMs) {
      if ((positionMs - boundary).abs() <= _boundaryToleranceMs) {
        return true;
      }
    }
    return false;
  }
}
