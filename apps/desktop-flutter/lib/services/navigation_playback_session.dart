import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/navigation_playback.dart';
import '../core/navigation_playback_target.dart';
import '../core/protocol.dart';
import '../core/request_cancellation.dart';

class NavigationSourceMatchResult {
  NavigationSourceMatchResult({
    List<Vod> searchResults = const [],
    this.match,
    this.collection,
    this.reason,
  }) : searchResults = List.unmodifiable(searchResults);

  final List<Vod> searchResults;
  final NavigationPlaybackMatch? match;
  final NavigationSourceCollection? collection;
  final String? reason;
}

typedef NavigationSourceMatcher = Future<NavigationSourceMatchResult> Function(
  Site site,
  NavigationPlaybackTarget target,
  RequestCancellation cancellation,
);

enum NavigationSourceStage {
  queued,
  matching,
  matched,
  noMatch,
  failed,
  timedOut,
  cancelled,
}

class NavigationSourceState {
  const NavigationSourceState({
    required this.site,
    required this.stage,
    this.result,
    this.error,
  });

  final Site site;
  final NavigationSourceStage stage;
  final NavigationSourceMatchResult? result;
  final Object? error;
}

class NavigationPlaybackAttempt {
  const NavigationPlaybackAttempt({required this.id, required this.match});

  final int id;
  final NavigationPlaybackMatch match;
}

/// Owns matching only. The caller owns all playback and reports attempt receipts.
class NavigationPlaybackSession extends ChangeNotifier {
  NavigationPlaybackSession({
    required List<Site> sites,
    required this.target,
    required NavigationPlaybackSettings settings,
    required this.matcher,
    int maxConcurrency = 20,
    this.matchTimeout = const Duration(seconds: 15),
  }) : settings = settings.normalized(),
       _maxConcurrency = maxConcurrency < 1 ? 1 : maxConcurrency,
       _sources = _queuedSources(sites);

  static List<NavigationSourceState> _queuedSources(List<Site> sites) {
    final seen = <String>{};
    return [
      for (final site in sites)
        if (seen.add(site.key))
          NavigationSourceState(
            site: site,
            stage: NavigationSourceStage.queued,
          ),
    ];
  }

  final NavigationPlaybackTarget target;
  final Duration matchTimeout;
  final NavigationPlaybackSettings settings;
  final NavigationSourceMatcher matcher;
  final int _maxConcurrency;
  final List<NavigationSourceState> _sources;
  final Map<int, RequestCancellation> _requests = {};
  final _arrivalOrder = <int>[];
  final _backupScores = <int, double>{};
  final Set<String> _attempted = {};
  final Completer<void> _done = Completer<void>();
  NavigationPlaybackAttempt? _activeAttempt;
  int _nextAttemptId = 0;
  int _nextSource = 0;
  int _inFlight = 0;
  bool _started = false;
  bool _cancelled = false;
  bool _playing = false;
  bool _limitReached = false;
  bool _disposed = false;

  bool get limitReached => _limitReached;

  List<NavigationSourceState> get sources => List.unmodifiable(_sources);
  List<NavigationPlaybackMatch> get matches => List.unmodifiable([
    for (final index in _visibleIndices()) ?_sources[index].result?.match,
  ]);
  List<NavigationSourceCollection> get collections => List.unmodifiable([
    for (final index in _visibleIndices()) ?_sources[index].result?.collection,
  ]);
  List<NavigationSourceCollection> get playbackCollections =>
      List.unmodifiable([
        for (final index in _visibleIndices(arrival: true))
          ?_sources[index].result?.collection,
      ]);

  Iterable<int> _visibleIndices({bool arrival = false}) sync* {
    yield* arrival ? _arrivalOrder : (_arrivalOrder.toList()..sort());
    final slots = settings.maxMatchedSources - _arrivalOrder.length;
    if (!matchingComplete || slots <= 0 || _cancelled) return;
    final ranked = _backupScores.keys.toList()
      ..sort((a, b) {
        final quality = _backupScores[b]!.compareTo(_backupScores[a]!);
        return quality == 0 ? a.compareTo(b) : quality;
      });
    yield* ranked.take(slots);
  }

  int get completedCount => _sources
      .where(
        (source) =>
            source.stage != NavigationSourceStage.queued &&
            source.stage != NavigationSourceStage.matching,
      )
      .length;
  bool get matchingComplete => _started && completedCount == _sources.length;
  bool get hasStartedPlayback => _playing;
  bool get cancelled => _cancelled;
  bool get exhausted =>
      matchingComplete &&
      !_cancelled &&
      !_playing &&
      _activeAttempt == null &&
      _candidate() == null;

  Future<void> start() {
    if (_started || _cancelled) return _done.future;
    _started = true;
    _dispatch();
    return _done.future;
  }

  void _dispatch() {
    while (!_cancelled &&
        !_limitReached &&
        _inFlight < _maxConcurrency &&
        _nextSource < _sources.length) {
      final index = _nextSource++;
      if (_sources[index].stage != NavigationSourceStage.queued) continue;
      final request = RequestCancellation();
      _requests[index] = request;
      _sources[index] = NavigationSourceState(
        site: _sources[index].site,
        stage: NavigationSourceStage.matching,
      );
      _inFlight++;
      unawaited(_run(index, request));
    }
    if (matchingComplete && !_done.isCompleted) _done.complete();
    _notify();
  }

  Future<void> _run(int index, RequestCancellation request) async {
    final deadline = Timer(matchTimeout, () {
      if (_sources[index].stage != NavigationSourceStage.matching) return;
      _sources[index] = NavigationSourceState(
        site: _sources[index].site,
        stage: NavigationSourceStage.timedOut,
        error: TimeoutException('Source matching deadline exceeded'),
      );
      request.cancel();
    });
    try {
      final result = await request.bind(
        Future.sync(() => matcher(_sources[index].site, target, request)),
      );
      if (_cancelled || request.isCancelled || _limitReached) return;
      _sources[index] = NavigationSourceState(
        site: _sources[index].site,
        stage: result.match == null && result.collection == null
            ? NavigationSourceStage.noMatch
            : NavigationSourceStage.matched,
        result: result,
      );
      if (result.match != null || result.collection != null) {
        final score = _completeness(result);
        if (score != null &&
            score < settings.minEpisodeCompletenessPercent / 100) {
          _backupScores[index] = score;
        } else {
          _arrivalOrder.add(index);
          if (_arrivalOrder.length >= settings.maxMatchedSources) {
            _limitReached = true;
            _stopPending();
          }
        }
      }
    } catch (error) {
      if (!_cancelled &&
          _sources[index].stage == NavigationSourceStage.matching) {
        _sources[index] = NavigationSourceState(
          site: _sources[index].site,
          stage: NavigationSourceStage.failed,
          error: error,
        );
      }
    } finally {
      deadline.cancel();
      _requests.remove(index);
      _inFlight--;
      _dispatch();
    }
  }

  double? _completeness(NavigationSourceMatchResult result) {
    if (!settings.preferCompleteSources) return null;
    final match = result.match;
    if (match != null) {
      return navigationSourceCompleteness(target, match.vod, [
        match.line,
      ], seasonNumber: match.seasonNumber);
    }
    final collection = result.collection;
    return collection == null
        ? null
        : navigationSourceCompleteness(
            target,
            collection.vod,
            collection.lines,
          );
  }

  NavigationPlaybackMatch? _candidate() {
    for (final index in _visibleIndices(arrival: true)) {
      final match = _sources[index].result?.match;
      if (match != null && !_attempted.contains(match.key)) return match;
    }
    return null;
  }

  NavigationPlaybackAttempt? claimNext() {
    if (_cancelled || _playing || _activeAttempt != null) return null;
    final match = _candidate();
    if (match == null) return null;
    _attempted.add(match.key);
    final attempt = NavigationPlaybackAttempt(
      id: ++_nextAttemptId,
      match: match,
    );
    _activeAttempt = attempt;
    return attempt;
  }

  bool ownsAttempt(int attemptId) =>
      !_cancelled && _activeAttempt?.id == attemptId;

  void excludeSite(String siteKey) {
    final index = _sources.indexWhere((source) => source.site.key == siteKey);
    if (_cancelled || index < 0) return;
    final site = _sources[index].site;
    _backupScores.remove(index);
    _sources[index] = NavigationSourceState(
      site: site,
      stage: NavigationSourceStage.cancelled,
    );
    _arrivalOrder.remove(index);
    _requests[index]?.cancel();
    if (_activeAttempt?.match.site.key == siteKey) _activeAttempt = null;
    if (_started) _dispatch();
  }

  void markPlaying(int attemptId) {
    if (!ownsAttempt(attemptId)) return;
    _playing = true;
    _activeAttempt = null;
    _notify();
  }

  void markFailed(int attemptId, Object error) {
    if (_cancelled || _activeAttempt?.id != attemptId) return;
    _activeAttempt = null;
    _notify();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _activeAttempt = null;
    _stopPending();
    if (!_done.isCompleted) _done.complete();
    _notify();
  }

  void _stopPending() {
    for (var i = 0; i < _sources.length; i++) {
      if (_sources[i].stage == NavigationSourceStage.queued ||
          _sources[i].stage == NavigationSourceStage.matching) {
        _sources[i] = NavigationSourceState(
          site: _sources[i].site,
          stage: NavigationSourceStage.cancelled,
        );
        _requests[i]?.cancel();
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    cancel();
    _disposed = true;
    super.dispose();
  }
}
