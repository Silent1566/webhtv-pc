import 'dart:math' as math;

import 'skip_plan.dart';

/// Seek 后的投机预加载冷却窗口（毫秒），避免拖动进度条后立即与主播放抢占连接。
const int episodePreloadSeekCooldownMs = 3000;

/// Strict media scope for retaining an already-warmed next-episode resource.
class EpisodePreloadIdentity {
  EpisodePreloadIdentity({
    required this.url,
    required Map<String, String> headers,
    required this.proxyScope,
    required this.targetOffsetMs,
    this.subtitleScope = '',
    this.streamScope = '',
  }) : headers = _normalizePreloadHeaders(headers) {
    if (targetOffsetMs < 0) {
      throw ArgumentError.value(targetOffsetMs, 'targetOffsetMs');
    }
  }

  final String url;
  final Map<String, String> headers;
  final String proxyScope;
  final int targetOffsetMs;
  final String subtitleScope;
  final String streamScope;

  bool matches(EpisodePreloadIdentity other) => this == other;

  EpisodePreloadIdentity copyWith({
    String? url,
    Map<String, String>? headers,
    String? proxyScope,
    int? targetOffsetMs,
    String? subtitleScope,
    String? streamScope,
  }) => EpisodePreloadIdentity(
    url: url ?? this.url,
    headers: headers ?? this.headers,
    proxyScope: proxyScope ?? this.proxyScope,
    targetOffsetMs: targetOffsetMs ?? this.targetOffsetMs,
    subtitleScope: subtitleScope ?? this.subtitleScope,
    streamScope: streamScope ?? this.streamScope,
  );

  @override
  bool operator ==(Object other) {
    if (other is! EpisodePreloadIdentity ||
        other.url != url ||
        other.proxyScope != proxyScope ||
        other.targetOffsetMs != targetOffsetMs ||
        other.subtitleScope != subtitleScope ||
        other.streamScope != streamScope ||
        other.headers.length != headers.length) {
      return false;
    }
    for (final entry in headers.entries) {
      if (other.headers[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    url,
    Object.hashAll(
      headers.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
    proxyScope,
    targetOffsetMs,
    subtitleScope,
    streamScope,
  );
}

Map<String, String> _normalizePreloadHeaders(Map<String, String> headers) {
  final normalized = <String, String>{};
  for (final entry in headers.entries) {
    final key = entry.key.trim().toLowerCase();
    if (key.isEmpty) continue;
    normalized[key] = entry.value.trim();
  }
  final keys = normalized.keys.toList()..sort();
  return Map.unmodifiable({for (final key in keys) key: normalized[key]!});
}

/// Returns true only when the same resource may retain its preload state.
/// On every mismatch the caller's invalidation side effect runs immediately.
bool retainEpisodePreloadIdentity({
  required EpisodePreloadIdentity? retained,
  required EpisodePreloadIdentity next,
  required void Function() invalidate,
}) {
  if (retained != null && retained.matches(next)) return true;
  invalidate();
  return false;
}

/// A one-shot validated record that the preloader already landed past an intro.
class EpisodePreloadOpeningHandoff {
  EpisodePreloadOpeningHandoff({
    required this.offsetMs,
    required this.preparedDurationMs,
    required this.identity,
    List<RawSkipSegment> segments = const [],
    this.lookupAttempted = false,
  }) : segments = List.unmodifiable(segments) {
    if (offsetMs < 0 || preparedDurationMs <= 0) {
      throw ArgumentError(
        'Opening handoff requires a non-negative offset and known duration',
      );
    }
  }

  final int offsetMs;
  final int preparedDurationMs;
  final EpisodePreloadIdentity identity;
  final List<RawSkipSegment> segments;
  final bool lookupAttempted;
  bool _consumed = false;

  bool get consumed => _consumed;

  int? consume({
    required int actualDurationMs,
    EpisodePreloadIdentity? identity,
  }) {
    if (_consumed ||
        (identity != null && !this.identity.matches(identity)) ||
        !preloadedStartFits(
          startMs: offsetMs,
          prefetchedDurationMs: preparedDurationMs,
          actualDurationMs: actualDurationMs,
        ) ||
        (lookupAttempted &&
            !episodePreloadDurationFits(
              prefetchedDurationMs: preparedDurationMs,
              actualDurationMs: actualDurationMs,
            ))) {
      return null;
    }
    _consumed = true;
    return offsetMs;
  }
}

enum EpisodePreloadBatch { early, ending }

EpisodePreloadBatch? episodePreloadBatch({
  required int positionMs,
  required int durationMs,
  required int bufferedMs,
  required double rate,
  required SkipPlan plan,
  required SkipMode mode,
  required int kinds,
  required Set<String> handled,
  required bool earlyStarted,
  required bool endingStarted,
  bool preparingForSeek = false,
  int seekCooldownRemainingMs = 0,
}) {
  if (!rate.isFinite ||
      rate <= 0 ||
      positionMs <= 0 ||
      durationMs <= 0 ||
      seekCooldownRemainingMs > 0) {
    return null;
  }
  final transitionMs = episodePreloadTransitionMs(
    positionMs: positionMs,
    durationMs: durationMs,
    plan: plan,
    mode: mode,
    kinds: kinds,
    handled: handled,
  );
  final remaining = transitionMs - positionMs;
  final speed = rate.clamp(0.25, 4.0);
  if (remaining <= 0 ||
      (!preparingForSeek &&
          bufferedMs - positionMs < math.min(3000 * speed, remaining))) {
    return null;
  }
  if (!preparingForSeek &&
      durationMs <= 300000 &&
      !earlyStarted &&
      !endingStarted &&
      positionMs >= 3000 &&
      remaining > 5000 * speed) {
    return EpisodePreloadBatch.early;
  }
  // Android's conservative fallback late lead is 32s; PC additionally has to
  // resolve the next episode and completely warm the offset and next HLS
  // segments. Scale by playback rate to preserve wall-clock lead.
  if (!endingStarted && remaining <= 32000 * speed) {
    return EpisodePreloadBatch.ending;
  }
  return null;
}

int episodePreloadTransitionMs({
  required int positionMs,
  required int durationMs,
  required SkipPlan plan,
  required SkipMode mode,
  required int kinds,
  required Set<String> handled,
}) {
  var transitionMs = durationMs;
  if (mode == SkipMode.auto) {
    for (final segment in plan.endings) {
      final entry = math.max(positionMs, segment.startMs);
      if (entry >= transitionMs) continue;
      final decision = plan.decide(
        positionMs: entry,
        durationMs: durationMs,
        kinds: kinds,
        mode: mode,
        handled: handled,
      );
      if (decision.openEnd) transitionMs = entry;
    }
  }
  return transitionMs;
}

/// 预载起点只有在实际清单仍覆盖它时才可套用。
///
/// 预载读到的是当时那份清单；前台重新 GET 时上游可能已改动（同一 URL、仍在
/// 新鲜期内、正文不同）。时长变短时把旧起点交给播放器会直接越过片尾，所以只在
/// 时长对得上时沿用，否则回落到正常打开。
bool preloadedStartFits({
  required int startMs,
  required int prefetchedDurationMs,
  required int actualDurationMs,
}) {
  if (startMs < 0 || prefetchedDurationMs <= 0 || actualDurationMs <= 0) {
    return false;
  }
  if (startMs >= actualDurationMs) return false;
  if (startMs == 0) return true;
  return episodePreloadDurationFits(
    prefetchedDurationMs: prefetchedDurationMs,
    actualDurationMs: actualDurationMs,
  );
}

/// HLS manifests may refine their duration slightly; outside this tolerance a
/// cached skip lookup/opening offset belongs to a different media timeline.
bool episodePreloadDurationFits({
  required int prefetchedDurationMs,
  required int actualDurationMs,
}) {
  if (prefetchedDurationMs <= 0 || actualDurationMs <= 0) return false;
  final drift = (actualDurationMs - prefetchedDurationMs).abs();
  final tolerance = (prefetchedDurationMs * 0.1).round();
  return drift <= (tolerance < 5000 ? 5000 : tolerance);
}

int episodePreloadStart({
  required int durationMs,
  required SkipPlan plan,
  required SkipMode mode,
  required int kinds,
}) {
  if (mode != SkipMode.auto) return 0;
  final decision = plan.decide(
    positionMs: 0,
    durationMs: durationMs,
    kinds: kinds & SkipKind.intro.bit,
    mode: mode,
  );
  return decision.shouldSeek && decision.targetMs < durationMs
      ? decision.targetMs
      : 0;
}
