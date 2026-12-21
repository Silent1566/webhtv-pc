// ignore_for_file: invalid_use_of_protected_member
part of 'player_page.dart';

/// 只属于一次 EOF 回直播；null 表示等待期间尚无更新的播放/暂停意图。
class _LiveTimeshiftEofIntent {
  bool? playing;
}

extension _PlayerLiveTimeshift on _PlayerPageState {
  Widget _buildLiveTimeshiftRow(TextStyle timeStyle) {
    final session = widget.liveSession!;
    final window = session.timeshiftWindow!;
    final dragWindow = _timeshiftDragWindow ?? window;
    final durationMs = dragWindow.durationMs;
    final epoch = _timeshiftDragEpoch;
    final positionMs = epoch == null
        ? session.timeshiftPosition(_controller.position)
        : epoch == 0
        ? durationMs
        : dragWindow.positionFor(epoch);
    final lag = (durationMs - positionMs).clamp(0, durationMs);
    return Row(
      children: [
        Tooltip(
          message:
              '可回看最近 ${_formatDuration(Duration(milliseconds: window.durationMs))}',
          child: Text(
            lag == 0
                ? '直播'
                : '−${_formatDuration(Duration(milliseconds: lag))}',
            style: timeStyle,
          ),
        ),
        Expanded(
          child: Focus(
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                return KeyEventResult.ignored;
              }
              final current = session.timeshiftPosition(_controller.position);
              int? target;
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                target = current - 10000;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                target = current + 10000;
              }
              if (event.logicalKey == LogicalKeyboardKey.home) target = 0;
              if (event.logicalKey == LogicalKeyboardKey.end) {
                target = window.durationMs;
              }
              if (target == null) return KeyEventResult.ignored;
              unawaited(_seekLiveTimeshift(window.seekEpoch(target)));
              return KeyEventResult.handled;
            },
            child: Slider(
              key: const ValueKey('player-live-timeshift-slider'),
              value: positionMs.clamp(0, durationMs).toDouble(),
              max: durationMs > 0 ? durationMs.toDouble() : 1,
              semanticFormatterCallback: (value) =>
                  '直播时移，落后直播 ${_formatDuration(Duration(milliseconds: (durationMs - value).round()))}',
              onChangeStart: (_) {
                _touchControls();
                _timeshiftDragWindow = session.timeshiftWindow;
                _timeshiftDragPlaying = _controller.isPlaying;
              },
              onChanged: (value) {
                final snapshot =
                    _timeshiftDragWindow ?? session.timeshiftWindow;
                if (snapshot == null) return;
                setState(
                  () => _timeshiftDragEpoch = snapshot.seekEpoch(value.round()),
                );
              },
              onChangeEnd: (value) {
                final snapshot =
                    _timeshiftDragWindow ?? session.timeshiftWindow;
                final target =
                    _timeshiftDragEpoch ?? snapshot?.seekEpoch(value.round());
                final playing = _timeshiftDragPlaying ?? _controller.isPlaying;
                setState(() {
                  _timeshiftDragEpoch = null;
                  _timeshiftDragWindow = null;
                  _timeshiftDragPlaying = null;
                });
                if (target != null) {
                  unawaited(_seekLiveTimeshift(target, playing: playing));
                }
              },
            ),
          ),
        ),
        if (session.timeshiftLoading)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: AppSpace.xs),
            child: SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        TextButton(
          key: const ValueKey('player-live-timeshift-return'),
          onPressed:
              lag > 0 ||
                  session.isTimeshiftReplaying ||
                  session.timeshiftLoading
              ? () => unawaited(_seekLiveTimeshift(0))
              : null,
          child: const Text('回直播'),
        ),
      ],
    );
  }

  Future<void> _seekLiveTimeshift(
    int epochMs, {
    bool? playing,
    bool resumeAfterEof = false,
  }) async {
    final session = widget.liveSession;
    if (session == null || !session.hasTimeshift) return;
    final eofIntent = resumeAfterEof ? _LiveTimeshiftEofIntent() : null;
    _timeshiftEofIntent = eofIntent;
    _touchControls();
    late final bool succeeded;
    try {
      succeeded = await session.seekTimeshiftEpoch(
        epochMs,
        playWhenReady: playing ?? _controller.isPlaying,
      );
    } finally {
      if (identical(_timeshiftEofIntent, eofIntent)) {
        _timeshiftEofIntent = null;
      }
    }
    if (!mounted || widget.liveSession != session) return;
    if (!succeeded && session.timeshiftError != null) {
      _showPlayerMessage(session.timeshiftError!, kind: ToastKind.error);
    }
  }

  void _observeLiveTimeshift() {
    final session = widget.liveSession;
    if (session == null) return;
    session.observeTimeshiftPlayback(
      position: _controller.position,
      playing: _controller.isPlaying,
    );
    if (!_controller.isCompleted) _timeshiftEofHandled = false;
    if (!session.isTimeshiftReplaying ||
        !session.requestIsTimeshiftReplaying ||
        !_progressReady ||
        !_controller.isCompleted ||
        _timeshiftEofHandled) {
      return;
    }
    _timeshiftEofHandled = true;
    // 回看 EOF 无需点播的时长/nearEnd 判据；整个媒体仍属于直播，不写历史。
    unawaited(_seekLiveTimeshift(0, playing: true, resumeAfterEof: true));
  }

  bool _liveTimeshiftRestorePlaying(LivePlaybackSession session) {
    final eofIntent = _timeshiftEofIntent;
    if (eofIntent != null && !session.requestIsTimeshiftReplaying) {
      // EOF 的 playing=false 是完成状态，不是暂停指令；仅此入口可消费恢复意图。
      // resolver 等待时的新用户操作或引擎 playing 事件优先，普通拖动仍取当前状态。
      return eofIntent.playing ??
          session.requestPlayWhenReady ??
          _controller.isPlaying;
    }
    return _controller.isPlaying;
  }

  Future<void> _togglePlayerPlayback() {
    _timeshiftEofIntent?.playing = !_controller.isPlaying;
    return _controller.playOrPause();
  }

  /// 只对白名单容器使用格式提示，普通直播和离开时移后恢复自动探测。
  Future<void> _applyLiveTimeshiftFormat(
    PlayerController controller,
    PlaybackRequest request,
  ) async {
    final hint = liveTimeshiftDemuxerFor(request.format);
    if (hint == null && _timeshiftDemuxer == null) return;
    final platform = controller.player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty('demuxer-lavf-format', hint ?? '');
      if (!mounted || !identical(controller, _controller)) return;
      _timeshiftDemuxer = hint;
    } catch (_) {
      // format 只是提示：平台不支持时仍走现有媒体自动探测。
    }
  }
}
