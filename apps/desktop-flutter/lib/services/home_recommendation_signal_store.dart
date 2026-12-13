library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/home_feed.dart';
import '../core/home_recommendation_signal.dart';

/// 持久化记录用户点击「查看详情 / 播放」的来源信号，支持跨页面播放归因。
class HomeRecommendationSignalStore extends ChangeNotifier {
  HomeRecommendationSignalStore({this.file, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    _load();
  }

  static const int maxSignals = 240;
  static const Duration attributionWindow = Duration(minutes: 30);
  static const int _maxPendingAttributions = 32;

  final File? file;
  final DateTime Function() _clock;
  List<HomeInteractionSignal> _signals = const [];
  final Map<String, _PendingAttribution> _pending = {};

  List<HomeInteractionSignal> get signals => _signals;

  void _load() {
    final target = file;
    if (target == null) return;
    try {
      if (!target.existsSync()) return;
      final raw = jsonDecode(target.readAsStringSync());
      if (raw is! List) return;
      _signals = List.unmodifiable(
        raw
            .map(HomeInteractionSignal.fromJson)
            .nonNulls
            .take(maxSignals),
      );
    } catch (_) {}
  }

  /// 记录一次「查看详情」点击，并登记待归因的来源，以便后续真正起播时升级为 play 信号。
  bool recordDetailOpen({
    required HomeRecommendationOrigin origin,
    required String title,
    String? workKey,
    int tmdbId = 0,
    String mediaType = '',
    List<String> genres = const [],
    List<String> countries = const [],
  }) {
    final normalizedTitle = title.trim();
    final resolvedWorkKey = _resolveWorkKey(workKey, normalizedTitle, tmdbId, mediaType);
    if (resolvedWorkKey.isEmpty) return false;
    final nowMs = _clock().millisecondsSinceEpoch;
    _registerPending(
      _PendingAttribution(
        origin: origin,
        workKey: resolvedWorkKey,
        titleKey: homeWorkKey(normalizedTitle),
        tmdbKey: _tmdbKey(tmdbId, mediaType),
        genres: genres,
        countries: countries,
        createdAtMs: nowMs,
      ),
    );
    return _append(
      HomeInteractionSignal(
        origin: origin,
        action: HomeInteractionAction.detail,
        workKey: resolvedWorkKey,
        title: normalizedTitle,
        timestampMs: nowMs,
        tmdbId: tmdbId,
        mediaType: mediaType,
        genres: genres,
        countries: countries,
      ),
    );
  }

  /// 记录一次直接起播（例如从首页续播/追剧位直接开播）。
  bool recordPlay({
    required HomeRecommendationOrigin origin,
    required String title,
    String? workKey,
    int tmdbId = 0,
    String mediaType = '',
    List<String> genres = const [],
    List<String> countries = const [],
  }) {
    final normalizedTitle = title.trim();
    final resolvedWorkKey = _resolveWorkKey(workKey, normalizedTitle, tmdbId, mediaType);
    if (resolvedWorkKey.isEmpty) return false;
    return _append(
      HomeInteractionSignal(
        origin: origin,
        action: HomeInteractionAction.play,
        workKey: resolvedWorkKey,
        title: normalizedTitle,
        timestampMs: _clock().millisecondsSinceEpoch,
        tmdbId: tmdbId,
        mediaType: mediaType,
        genres: genres,
        countries: countries,
      ),
    );
  }

  /// 当播放器实际写入播放进度时，尝试把此次播放归因到最近一次点击进入详情的推荐来源。
  ///
  /// 命中后立即消费待归因记录，防止同一集播放过程中的定时进度保存重复写入多条信号。
  bool attributePlaybackStart({
    required String title,
    int tmdbId = 0,
    String mediaType = '',
    List<String> genres = const [],
    List<String> countries = const [],
  }) {
    if (_pending.isEmpty) return false;
    final nowMs = _clock().millisecondsSinceEpoch;
    _prunePending(nowMs);
    final targetTmdb = _tmdbKey(tmdbId, mediaType);
    final targetTitle = homeWorkKey(title);
    String? matchedKey;
    _PendingAttribution? matched;
    for (final entry in _pending.entries) {
      final pending = entry.value;
      final byTmdb =
          targetTmdb.isNotEmpty && pending.tmdbKey == targetTmdb;
      final byTitle =
          targetTitle.isNotEmpty && pending.titleKey == targetTitle;
      if (byTmdb || byTitle) {
        if (matched == null || pending.createdAtMs > matched.createdAtMs) {
          matched = pending;
          matchedKey = entry.key;
        }
      }
    }
    if (matched == null || matchedKey == null) return false;
    _pending.remove(matchedKey);
    final mergedGenres = genres.isNotEmpty ? genres : matched.genres;
    final mergedCountries = countries.isNotEmpty ? countries : matched.countries;
    return _append(
      HomeInteractionSignal(
        origin: matched.origin,
        action: HomeInteractionAction.play,
        workKey: matched.workKey,
        title: title.trim(),
        timestampMs: nowMs,
        tmdbId: tmdbId,
        mediaType: mediaType,
        genres: mergedGenres,
        countries: mergedCountries,
      ),
    );
  }

  bool clear() {
    _pending.clear();
    if (_signals.isEmpty) return true;
    return _save(const []);
  }

  void _registerPending(_PendingAttribution attribution) {
    _prunePending(attribution.createdAtMs);
    _pending[attribution.workKey] = attribution;
    while (_pending.length > _maxPendingAttributions) {
      _pending.remove(_pending.keys.first);
    }
  }

  void _prunePending(int nowMs) {
    final cutoff = nowMs - attributionWindow.inMilliseconds;
    _pending.removeWhere((_, value) => value.createdAtMs < cutoff);
  }

  bool _append(HomeInteractionSignal signal) {
    final next = <HomeInteractionSignal>[signal, ..._signals];
    if (next.length > maxSignals) {
      next.removeRange(maxSignals, next.length);
    }
    return _save(next);
  }

  bool _save(List<HomeInteractionSignal> next) {
    final target = file;
    if (target != null) {
      final pending = File('${target.path}.tmp');
      try {
        target.parent.createSync(recursive: true);
        pending.writeAsStringSync(
          jsonEncode([for (final item in next) item.toJson()]),
          flush: true,
        );
        pending.renameSync(target.path);
      } on FileSystemException {
        try {
          if (pending.existsSync()) pending.deleteSync();
        } on FileSystemException {
          // Keep previous saved signals if cleanup fails.
        }
        return false;
      }
    }
    _signals = List.unmodifiable(next);
    notifyListeners();
    return true;
  }

  static String _tmdbKey(int tmdbId, String mediaType) {
    final type = mediaType.trim().toLowerCase();
    if (tmdbId <= 0 || (type != 'movie' && type != 'tv')) return '';
    return '$type:$tmdbId';
  }

  static String _resolveWorkKey(
    String? workKey,
    String title,
    int tmdbId,
    String mediaType,
  ) {
    final trimmed = workKey?.trim() ?? '';
    if (trimmed.isNotEmpty) return trimmed;
    final tmdb = _tmdbKey(tmdbId, mediaType);
    if (tmdb.isNotEmpty) return tmdb;
    final normalized = homeWorkKey(title);
    return normalized.isEmpty ? '' : 'title:$normalized';
  }
}

class _PendingAttribution {
  const _PendingAttribution({
    required this.origin,
    required this.workKey,
    required this.titleKey,
    required this.tmdbKey,
    required this.genres,
    required this.countries,
    required this.createdAtMs,
  });

  final HomeRecommendationOrigin origin;
  final String workKey;
  final String titleKey;
  final String tmdbKey;
  final List<String> genres;
  final List<String> countries;
  final int createdAtMs;
}
