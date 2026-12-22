import 'dart:async';

import '../core/sync_coordinator.dart';

enum MeshEngineLifecycle { resumed, inactive, paused, detached }

typedef LanMeshEngineTask = FutureOr<void> Function();

/// Process-lifetime LAN Mesh daemon coordinator.
///
/// The engine intentionally depends on callbacks instead of AppState: this keeps
/// lifecycle, incognito and anti-echo policy testable and lets the lead wire the
/// concrete discovery/server/store adapters without changing the sync UI API.
final class LanMeshEngine {
  LanMeshEngine({
    required this._flush,
    this._fileScan,
    this._startServices,
    this._stopServices,
    bool Function()? isIncognito,
    this._debounce = const Duration(seconds: 3),
    this._scanPeriod = const Duration(minutes: 5),
  }) : _isIncognito = isIncognito ?? (() => false);

  final LanMeshEngineTask _flush;
  final LanMeshEngineTask? _fileScan, _startServices, _stopServices;
  final bool Function() _isIncognito;
  final Duration _debounce, _scanPeriod;
  Timer? _debounceTimer, _scanTimer;
  bool _running = false,
      _stopping = false,
      _flushQueued = false,
      _flushAgain = false;
  Future<void>? _serialFlush;

  bool get running => _running && !_stopping;

  Future<void> start({bool incognito = false}) async {
    if (_stopping || incognito || _isIncognito()) {
      await stop();
      return;
    }
    if (_running) return;
    _running = true;
    try {
      await _startServices?.call();
    } catch (_) {
      _running = false;
      rethrow;
    }
    if (!_running) return;
    _scanTimer = Timer.periodic(_scanPeriod, (_) => _runScan());
    await _runScan();
  }

  void onLocalMutation({bool fromLanMesh = false}) {
    if (!_running ||
        fromLanMesh ||
        SyncCoordinator.isApplying(SyncCoordinator.channelLanMesh)) {
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      _debounceTimer = null;
      unawaited(_flushOnce());
    });
  }

  Future<void> onIncognitoChanged(bool incognito) async {
    if (incognito) {
      await stop();
    } else {
      await start();
    }
  }

  Future<void> onAppLifecycleChanged(MeshEngineLifecycle lifecycle) async {
    if (!_running) return;
    if (lifecycle == MeshEngineLifecycle.detached) {
      await stop();
      return;
    }
    if (lifecycle == MeshEngineLifecycle.paused ||
        lifecycle == MeshEngineLifecycle.inactive) {
      _debounceTimer?.cancel();
      _debounceTimer = null;
      await _flushOnce();
    } else if (lifecycle == MeshEngineLifecycle.resumed) {
      await _runScan();
    }
  }

  Future<void> stop() async {
    if (!_running && !_stopping) {
      _cancelTimers();
      return;
    }
    _stopping = true;
    _cancelTimers();
    try {
      await _stopServices?.call();
    } finally {
      _running = false;
      _stopping = false;
      _flushQueued = false;
      _flushAgain = false;
    }
  }

  Future<void> _runScan() async {
    if (!_running ||
        _isIncognito() ||
        SyncCoordinator.isApplying(SyncCoordinator.channelLanMesh)) {
      return;
    }
    try {
      await _fileScan?.call();
    } catch (_) {}
  }

  Future<void> _flushOnce() {
    if (!_running || _isIncognito()) {
      return _serialFlush ?? Future<void>.value();
    }
    if (_flushQueued) {
      _flushAgain = true;
      return _serialFlush ?? Future<void>.value();
    }
    _flushQueued = true;
    final previous = _serialFlush ?? Future<void>.value();
    final next = previous.catchError((_) {}).then((_) async {
      if (!_running || _isIncognito()) return;
      try {
        do {
          _flushAgain = false;
          if (!_running || _isIncognito()) return;
          try {
            await _flush();
          } catch (_) {}
        } while (_flushAgain && _running && !_isIncognito());
      } finally {
        _flushQueued = false;
      }
    });
    _serialFlush = next;
    return next;
  }

  void _cancelTimers() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _scanTimer?.cancel();
    _scanTimer = null;
  }
}
