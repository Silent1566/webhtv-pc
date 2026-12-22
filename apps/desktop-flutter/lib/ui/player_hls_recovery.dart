part of 'player_page.dart';

/// 只观察本次代理清单的 MPV 原始位置，不能把 UI 拖动占位或缓冲通知算作走帧。
extension _PlayerHlsRecovery on _PlayerPageState {
  void _bindHlsRecovery(int generation, HlsAdBoundaryRecovery? reopening) {
    if (_playerCore != PlayerCore.mpv || _isLive || _isCatchup) return;
    final lookup = widget.state.observeEditedHlsTimelineFor(_request.url);
    if (lookup == null) return;
    if (reopening != null && !reopening.fileStarted(generation)) return;
    _hlsClock = lookup;
    _hlsGuard = reopening ?? HlsAdBoundaryRecovery(mediaGeneration: generation);
    _hlsSampleRevision = _controller.enginePositionRevision;
  }

  void _clearHlsRecovery() {
    _hlsCacheTimer?.cancel();
    _hlsCacheTimer = null;
    _hlsClock = null;
    _hlsGuard = null;
    _hlsSample = 0;
  }

  void _markHlsSeek(Duration position, HlsAdSeekKind kind) {
    final guard = _hlsGuard;
    if (guard == null || !_progressReady) return;
    guard.beginSeek(targetMs: position.inMilliseconds, kind: kind);
  }

  // 只有已编辑清单内的真实剪切点才触发原地重开。普通的缓冲、非 HLS、
  // 未编辑的直播和真正片尾均继续走播放器既有的恢复/连播路径。
  bool _observeEditedHls() {
    final guard = _hlsGuard;
    if (guard == null ||
        guard.mediaGeneration != _mediaGeneration ||
        !_progressReady ||
        _loadError != null ||
        _controller.isLoading) {
      return false;
    }
    final timeline = _hlsClock?.call();
    if (timeline == null ||
        !timeline.wasEdited ||
        timeline.editCutBoundariesMs.isEmpty) {
      _hlsCacheTimer?.cancel();
      _hlsCacheTimer = null;
      return false;
    }
    guard.bindTimeline(timeline);
    final controller = _controller;
    if (controller.enginePositionRevision != _hlsSampleRevision) {
      _hlsSampleRevision = controller.enginePositionRevision;
      if (controller.enginePositionSeen) {
        if (guard.phase == HlsAdRecoveryPhase.waitingForRestart &&
            controller.isPlaying) {
          guard.restarted(_mediaGeneration);
        }
        _hlsSample = guard.nextPositionSampleSequence();
        guard.observePosition(
          generation: _mediaGeneration,
          sequence: _hlsSample,
          positionMs: controller.enginePosition.inMilliseconds,
          playing: controller.isPlaying && !controller.isBuffering,
        );
      }
    }
    final position = guard.latestPositionMs;
    if (position == null) return false;
    final paused =
        controller.isBuffering &&
        controller.isPlaying &&
        !controller.isCompleted;
    final near = guard.isAtEditedAdBoundary(position);
    final canRecover =
        !_reloadInFlight &&
        !_advanceInFlight &&
        !controller.isRepositioning &&
        !controller.isSeeking;
    final stalled = guard.observeCache(
      pausedForCache: paused,
      positionMs: position,
      now: _recoveryNow,
      canRecover: canRecover,
    );
    if (paused && near && !stalled && !guard.reloadReserved) {
      _hlsCacheTimer ??= Timer(guard.cacheTimeout, () {
        _hlsCacheTimer = null;
        if (mounted && identical(_hlsGuard, guard)) _observeEditedHls();
      });
    } else {
      _hlsCacheTimer?.cancel();
      _hlsCacheTimer = null;
    }
    final ended = controller.isCompleted;
    if ((ended || stalled) &&
        canRecover &&
        position < timeline.durationMs - 250 &&
        (near || guard.isAtEditedAdBoundary(guard.targetMs ?? -1))) {
      final target = guard.targetMs ?? position;
      if (guard.reserveReload(targetMs: target)) {
        // 不在通知栈内同步 stop/open；切集或销毁后丢弃这次预约。
        scheduleMicrotask(() {
          if (mounted &&
              identical(_hlsGuard, guard) &&
              guard.mediaGeneration == _mediaGeneration &&
              guard.targetMs == target &&
              !_controller.isLoading) {
            unawaited(_reopenEditedHls(guard, target));
          }
        });
        return true;
      }
    }
    return ended &&
        guard.shouldSuppressNativeEnd(
          generation: _mediaGeneration,
          sequence: _hlsSample,
        );
  }

  Future<void> _reopenEditedHls(HlsAdBoundaryRecovery guard, int target) async {
    final start = Duration(milliseconds: target);
    widget.state.log.info('HLS 剪切点原地恢复 target=${target}ms', scope: 'player');
    _request = _request.copyWith(
      tmdb: _request.tmdb,
      startPosition: start,
      clearResumeSeed: true,
    );
    await _load(restorePlaying: true, hlsRecovery: guard);
  }
}
