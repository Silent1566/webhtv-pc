part of 'player_page.dart';

typedef _EpisodePreloadKey = ({String flag, int index, String target});
typedef _EpisodePreloadHints = ({
  SkipMode mode,
  int kinds,
  bool remote,
  int sources,
  List<String> sourceOrder,
  SkipSegments manual,
});
typedef _EpisodeOpeningResolution = ({
  int offsetMs,
  List<RawSkipSegment> segments,
  bool lookupAttempted,
});
typedef _EpisodeOpeningMemo = ({
  int durationMs,
  int offsetMs,
  List<RawSkipSegment> segments,
  bool lookupAttempted,
});

final Expando<Map<String, _EpisodeOpeningMemo>> _episodeOpeningMemos =
    Expando<Map<String, _EpisodeOpeningMemo>>('episodeOpeningMemos');
final Expando<Map<String, Future<_EpisodeOpeningResolution>>>
_episodeOpeningPending =
    Expando<Map<String, Future<_EpisodeOpeningResolution>>>(
      'episodeOpeningPending',
    );

extension _PlayerEpisodePreload on _PlayerPageState {
  bool get _canPreloadEpisodes => _episodePreloadBlocker == null;

  String? get _episodePreloadBlocker {
    if (!_options.preloadNext || !widget.state.playerOptions.preloadNext) {
      return 'preload_disabled';
    }
    if (_isLive ||
        _isCatchup ||
        _hasQueue ||
        _request.isLocal ||
        _request.directUrl) {
      return 'unsupported_playback_mode';
    }
    if (_request.lineRoutes.containsKey(_request.flag)) return 'routed_line';
    if (_parseSourceOverride != null) return 'manual_parse';
    if (_externalPlayerRunning != null) return 'external_player';
    if (_repeat == PlaybackRepeat.one) return 'repeat_one';
    if (!_options.autoNext && _repeat != PlaybackRepeat.all) {
      return 'auto_next_disabled';
    }
    if (_sleepTimer.shouldStopOnEpisodeEnd()) return 'episode_sleep_timer';
    return null;
  }

  _EpisodePreloadHints get _currentEpisodePreloadHints => (
    mode: _options.skipMode,
    kinds: _options.skipKinds,
    remote: _options.skipRemoteEnabled,
    sources: _options.skipSources,
    // 记录类型按 List 引用比较。无关设置被规范化时复用原顺序，避免丢掉预载。
    sourceOrder:
        listEquals(_episodePreloadHints?.sourceOrder, _options.skipSourceOrder)
        ? _episodePreloadHints!.sourceOrder
        : _options.skipSourceOrder,
    manual: _skipSegments,
  );

  _EpisodePreloadKey? _nextPreloadKey(int from) {
    final episodes = _episodesCache.isNotEmpty ? _episodesCache : _episodes;
    if (from < 0 || from >= episodes.length) return null;
    final tmdb = _request.tmdb;
    final next = tmdb != null && tmdb.hasSeason
        ? TmdbAutoPlay.nextIndex(
            episodes: episodes,
            currentIndex: from,
            availableSeasons: [tmdb.seasonNumber],
            selectedSeason: tmdb.seasonNumber,
          )
        : from + 1;
    if (next < 0 ||
        next >= episodes.length ||
        episodes[next].url == episodes[from].url) {
      return null;
    }
    return (flag: _request.flag, index: next, target: episodes[next].url);
  }

  void _resetEpisodePreloads({
    _EpisodePreloadKey? keep,
    bool resetBatches = true,
  }) {
    _episodePreloadRevision++;
    final state = widget.state;
    _episodePreloadLeases.removeWhere((key, lease) {
      if (key == keep) return false;
      state.discardEpisodePreload(lease);
      return true;
    });
    if (keep == null) _episodePreloadHints = null;
    if (resetBatches) {
      _episodeEarlyStarted = false;
      _episodeEndingStarted = false;
    }
  }

  /// Keeps a prepared candidate only for the exact resolved media identity.
  /// A mismatch invalidates its warmed proxy resources and opening token.
  void retainEpisodePreloadForIdentity({
    required EpisodePreload preload,
    required EpisodePreloadIdentity identity,
  }) {
    final state = widget.state;
    final retained = state.retainedEpisodePreloadIdentity(preload);
    if (!retainEpisodePreloadIdentity(
      retained: retained,
      next: identity,
      invalidate: () {
        state.invalidateEpisodePreloadIdentity(preload);
        _resetEpisodePreloads();
      },
    )) {
      return;
    }
    if (!state.retainEpisodePrefetchForIdentity(preload, identity)) {
      state.invalidateEpisodePreloadIdentity(preload);
      _resetEpisodePreloads();
    }
  }

  /// Same strict check for a newly refreshed current media resource.
  void retainCurrentEpisodeForIdentity(EpisodePreloadIdentity identity) {
    final state = widget.state;
    final retained = state.retainedCurrentEpisodePreloadIdentity;
    if (!retainEpisodePreloadIdentity(
      retained: retained,
      next: identity,
      invalidate: state.invalidateCurrentEpisodePreloadIdentity,
    )) {
      return;
    }
    if (!state.retainCurrentEpisodePrefetchForIdentity(identity)) {
      state.invalidateCurrentEpisodePreloadIdentity();
      _resetEpisodePreloads();
    }
  }

  void _maybePrimeEpisodePreload({Duration? seekTarget}) {
    if (!_canPreloadEpisodes) {
      if (_episodePreloadLeases.isNotEmpty) _resetEpisodePreloads();
      widget.state.setEpisodePreloadPaused(true);
      return;
    }
    final state = widget.state;
    final playing =
        _progressReady &&
        _loadError == null &&
        _controller.isPlaying &&
        !_controller.isBuffering &&
        !_controller.isLoading &&
        !_controller.isSeeking &&
        !_controller.isRepositioning &&
        !_controller.isCompleted;
    final position = seekTarget ?? _controller.position;
    final speed = _controller.rate.clamp(0.25, 4.0);
    final ahead = (_controller.buffered - position).inMilliseconds;
    state.setEpisodePreloadPaused(
      !playing || seekTarget != null,
      allowManifestOverlap:
          playing && seekTarget == null && ahead >= 15000 * speed,
    );
    // 播完时 playing=false 可能先于 completed；交接前不可销毁已热好的下一集。
    final atEnd = _progressReady && _loadError == null && _isGenuineEnd();
    if (((!playing && !atEnd) || seekTarget != null) &&
        _episodePreloadLeases.isNotEmpty) {
      _resetEpisodePreloads();
    }
    if (!playing &&
        (seekTarget == null || !_progressReady || _loadError != null)) {
      return;
    }
    final hints = _currentEpisodePreloadHints;
    if (_episodePreloadHints != null && _episodePreloadHints != hints) {
      _resetEpisodePreloads();
    }
    final cooldownUntil = _episodePreloadSeekCooldownUntil;
    final seekCooldownRemainingMs = seekTarget == null && cooldownUntil != null
        ? cooldownUntil.difference(_recoveryNow).inMilliseconds
        : 0;
    final batch = episodePreloadBatch(
      positionMs: position.inMilliseconds,
      durationMs: _controller.duration.inMilliseconds,
      bufferedMs: _controller.buffered.inMilliseconds,
      rate: _controller.rate,
      plan: _skipPlan,
      mode: hints.mode,
      kinds: hints.kinds,
      handled: _skipHandled,
      earlyStarted: _episodeEarlyStarted,
      endingStarted: _episodeEndingStarted,
      preparingForSeek: seekTarget != null,
      seekCooldownRemainingMs: seekCooldownRemainingMs > 0
          ? seekCooldownRemainingMs
          : 0,
    );
    if (batch == null) return;
    final episodes = _episodesCache.isNotEmpty ? _episodesCache : _episodes;
    if (_aggregatedEpisodeGroups(episodes) != null) return;
    final first = _nextPreloadKey(_request.episodeIndex);
    if (first == null) return;
    if (batch == EpisodePreloadBatch.early) {
      _episodeEarlyStarted = true;
    } else {
      _episodeEndingStarted = true;
    }
    final retained = _episodePreloadLeases[first];
    final ready = retained != null && state.episodePreloadReady(retained);
    if (batch == EpisodePreloadBatch.ending && ready) return;
    _resetEpisodePreloads(keep: ready ? first : null, resetBatches: false);
    _episodePreloadHints = hints;
    final second = batch == EpisodePreloadBatch.early
        ? _nextPreloadKey(first.index)
        : null;
    state.log.debug(
      '下一集预载调度 batch=${batch.name} '
      'position=${position.inMilliseconds}ms seek=${seekTarget != null} '
      'buffered=${_controller.buffered.inMilliseconds}ms',
      scope: 'preload',
    );
    unawaited(_prepareEpisodeBatch(episodes, first, second, hints, batch));
  }

  Future<void> _prepareEpisodeBatch(
    List<VodEpisode> episodes,
    _EpisodePreloadKey first,
    _EpisodePreloadKey? second,
    _EpisodePreloadHints hints,
    EpisodePreloadBatch batch,
  ) async {
    final revision = _episodePreloadRevision;
    final request = _request;
    final flag = request.playbackFlag;
    final state = widget.state;
    bool current() =>
        mounted &&
        revision == _episodePreloadRevision &&
        _canPreloadEpisodes &&
        _currentEpisodePreloadHints == hints;
    var complete = false;
    try {
      for (final key in [first, ?second]) {
        if (!current()) return;
        if (_episodePreloadLeases.containsKey(key)) continue;
        final episode = episodes[key.index];
        _EpisodeOpeningResolution? resolvedOpening;

        final preload = state.prepareEpisodePreload(
          currentMediaUrl: request.url,
          sourceKey: request.sourceKey,
          siteKey: request.siteKey,
          episodeTarget: key.target,
          flag: flag,
          vodId: request.vodId,
          immediateNext: key == first,
          isCurrent: current,
          startAt: (durationMs) async {
            TmdbPlaybackIdentity? identity;
            if (hints.mode == SkipMode.auto &&
                (hints.kinds & SkipKind.intro.bit) != 0 &&
                hints.manual.introEndMs == null &&
                hints.remote &&
                hints.sources != 0 &&
                current()) {
              identity = await state
                  .resolveSkipIdentity(
                    request.copyWith(
                      episodeName: episode.name,
                      episodeTarget: key.target,
                      episodeIndex: key.index,
                      flag: key.flag,
                      tmdb: _identityForEpisode(episode, key.flag),
                    ),
                    isCurrent: current,
                  )
                  .timeout(const Duration(seconds: 2), onTimeout: () => null);
              if (!current()) return 0;
            }
            final opening = await _episodeOpeningResolution(
              durationMs,
              key,
              identity,
              hints,
            );
            resolvedOpening = opening;
            return opening.offsetMs;
          },
        );
        if (preload == null) return;
        _episodePreloadLeases[key] = preload;
        await preload.prepared;
        // prepared 仅保证清单与起点已解析；切片由代理异步下载，切集时再验就绪。
        if (!current() ||
            state.retainedEpisodePreloadIdentity(preload) == null) {
          if (identical(_episodePreloadLeases[key], preload)) {
            _episodePreloadLeases.remove(key);
          }
          state.discardEpisodePreload(preload);
          return;
        }
        final opening = resolvedOpening;

        if (opening != null &&
            (opening.offsetMs > 0 || opening.lookupAttempted)) {
          state.attachEpisodeOpening(
            preload,
            segments: opening.segments,
            lookupAttempted: opening.lookupAttempted,
          );
        }
      }
      complete = current();
    } finally {
      if (!complete && revision == _episodePreloadRevision) {
        if (batch == EpisodePreloadBatch.early) {
          _episodeEarlyStarted = false;
        } else {
          _episodeEndingStarted = false;
        }
      }
    }
  }

  Future<_EpisodeOpeningResolution> _episodeOpeningResolution(
    int durationMs,
    _EpisodePreloadKey key,
    TmdbPlaybackIdentity? identity,
    _EpisodePreloadHints hints,
  ) async {
    if (hints.mode != SkipMode.auto ||
        (hints.kinds & SkipKind.intro.bit) == 0) {
      return (
        offsetMs: 0,
        segments: const <RawSkipSegment>[],
        lookupAttempted: false,
      );
    }
    final memoKey = [
      key.flag,
      key.index,
      key.target,
      identity?.tmdbId,
      identity?.imdbId,
      identity?.mediaType.name,
      identity?.seasonNumber,
      identity?.episodeNumber,
      hints,
    ].join('|');
    final memos = _episodeOpeningMemos[this] ??= {};
    final cached = memos[memoKey];
    if (cached != null &&
        episodePreloadDurationFits(
          prefetchedDurationMs: cached.durationMs,
          actualDurationMs: durationMs,
        )) {
      return (
        offsetMs: cached.offsetMs,
        segments: cached.segments,
        lookupAttempted: cached.lookupAttempted,
      );
    }
    final pending = _episodeOpeningPending[this] ??= {};
    final inFlight = pending[memoKey];
    if (inFlight != null) return inFlight;
    final future = _lookupEpisodeOpening(durationMs, identity, hints);
    pending[memoKey] = future;
    try {
      final result = await future;
      if (mounted) {
        memos[memoKey] = (
          durationMs: durationMs,
          offsetMs: result.offsetMs,
          segments: result.segments,
          lookupAttempted: result.lookupAttempted,
        );
      }
      return result;
    } finally {
      if (identical(pending[memoKey], future)) pending.remove(memoKey);
    }
  }

  Future<_EpisodeOpeningResolution> _lookupEpisodeOpening(
    int durationMs,
    TmdbPlaybackIdentity? identity,
    _EpisodePreloadHints hints,
  ) async {
    var raw = const <RawSkipSegment>[];
    var lookupAttempted = false;
    if (hints.manual.introEndMs == null &&
        hints.remote &&
        identity != null &&
        identity.hasIdentity) {
      lookupAttempted = true;
      final result = await lookupIntroSkip(
        query: _skipQuery(identity, durationMs),
        providers: buildIntroSkipProviders(hints.sources),
        timeout: const Duration(seconds: 2),
      );
      raw = result.segments;
    }
    return (
      offsetMs: episodePreloadStart(
        durationMs: durationMs,
        plan: SkipPlan.resolve(
          raw,
          durationMs: durationMs,
          sourceOrder: hints.sourceOrder,
        ).withManualOverride(manual: hints.manual, durationMs: durationMs),
        mode: hints.mode,
        kinds: hints.kinds,
      ),
      segments: raw,
      lookupAttempted: lookupAttempted,
    );
  }

  /// Consumes the preloaded opening once actual media duration is known.
  /// Returns false on duration drift or source mismatch; failed tokens are
  /// discarded so a later playback performs its normal lookup.
  bool applyPreloadedOpeningHandoff(
    EpisodePreloadOpeningHandoff handoff,
    int actualDurationMs,
  ) {
    final identity = widget.state.retainedCurrentEpisodePreloadIdentity;
    if (identity == null) return false;
    final offset = handoff.consume(
      actualDurationMs: actualDurationMs,
      identity: identity,
    );
    if (offset == null) return false;
    final landed = offset > 0 && _controller.position.inMilliseconds >= offset;
    if (handoff.lookupAttempted) {
      _skipRawSegments = handoff.segments;
      _skipLookupStarted = true;
      _skipPlanDurationMs = actualDurationMs;
      _rebuildSkipPlan();
    }
    if (landed) {
      for (final opening in _skipPlan.openings) {
        if (opening.endMs <= offset + 1500) _skipHandled.add(opening.identity);
      }
    }
    return true;
  }
}
