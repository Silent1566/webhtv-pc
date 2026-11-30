// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/detail_recommendation.dart';
import '../core/tmdb_config.dart';
import '../core/tmdb_home_recommendation.dart';
import '../services/tmdb_account_service.dart';

class TmdbHomeRowState {
  List<RecommendationEntry> items = const [];
  List<RecommendationEntry> _candidates = const [];
  bool loading = false, hasMore = false, hasLoaded = false;
  int nextOffset = 0, _generation = 0;
  Object? error;
  DateTime? _finishedAt, _retryAt;
  void _reset() {
    _generation++;
    items = const [];
    _candidates = const [];
    loading = false;
    hasMore = false;
    hasLoaded = false;
    nextOffset = 0;
    error = null;
    _finishedAt = null;
    _retryAt = null;
  }
}

class TmdbHomeRecommendationState extends ChangeNotifier {
  TmdbHomeRecommendationState({
    required TmdbHomeRecommendationProvider provider,
    required TmdbAccountService account,
    required TmdbConfig Function() config,
    Set<String> Function()? blockedTitles,
    bool Function(RecommendationEntry)? isWatched,
    DateTime Function()? clock,
    List<RecommendationSeed> Function()? history,
    void Function(String)? diagnostic,
  }) : _provider = provider,
       _account = account,
       _config = config,
       _blockedTitles = blockedTitles ?? _emptyTitles,
       _isWatched = isWatched ?? _notWatched,
       _clock = clock ?? DateTime.now,
       _history = history ?? _emptyHistory,
       _diagnostic = diagnostic,
       _accountIdentity = account.cacheIdentity {
    _account.addListener(_accountChanged);
  }
  final TmdbHomeRecommendationProvider _provider;
  final TmdbAccountService _account;
  final TmdbConfig Function() _config;
  final Set<String> Function() _blockedTitles;
  final bool Function(RecommendationEntry) _isWatched;
  final DateTime Function() _clock;
  final List<RecommendationSeed> Function() _history;
  final void Function(String)? _diagnostic;
  String? _personalIdentity, _modeDiagnostic;
  static List<RecommendationSeed> _emptyHistory() => const [];
  TmdbHomeRecommendationKind get recommendationKind {
    if (!_account.isConnected) return TmdbHomeRecommendationKind.personal;
    final account = row(TmdbHomeRecommendationKind.account);
    return account.hasLoaded &&
            account.items.isEmpty &&
            account.error == null &&
            !account.hasMore
        ? TmdbHomeRecommendationKind.personal
        : TmdbHomeRecommendationKind.account;
  }

  final _rows = {
    for (final kind in TmdbHomeRecommendationKind.values)
      kind: TmdbHomeRowState(),
  };
  String? _accountIdentity;
  int? _configKey;
  bool _disposed = false, _active = true, _started = false;
  static Set<String> _emptyTitles() => const {};
  static bool _notWatched(RecommendationEntry entry) => false;
  TmdbHomeRowState row(TmdbHomeRecommendationKind kind) => _rows[kind]!;
  String pagingKey(TmdbHomeRecommendationKind kind) =>
      [kind.name, row(kind)._generation, _configKey].join('-');

  void setActive(bool active) {
    _active = active;
    if (!active) {
      for (final row in _rows.values) {
        row._generation++;
        row.loading = false;
      }
    }
  }

  Future<void> refresh({bool force = false}) async {
    if (_disposed || !_active) return;
    _started = true;
    final config = _config();
    final key = Object.hash(
      config.enabled,
      config.apiKey,
      config.accessToken,
      config.language,
      config.apiBase,
    );
    if (_configKey != key) {
      _configKey = key;
      for (final row in _rows.values) {
        row._reset();
      }
      _notify();
    }
    _syncAccount();
    _syncPersonal();
    _logMode();
    if (!config.isReady) return;
    final now = _clock();
    await Future.wait([
      for (final kind in [
        if (_account.isConnected) TmdbHomeRecommendationKind.account,
        if (!_account.isConnected ||
            recommendationKind == TmdbHomeRecommendationKind.personal)
          TmdbHomeRecommendationKind.personal,
        TmdbHomeRecommendationKind.trendingTv,
        TmdbHomeRecommendationKind.trending,
      ])
        if ((kind != TmdbHomeRecommendationKind.personal ||
                _history().isNotEmpty) &&
            (kind != TmdbHomeRecommendationKind.account ||
                _account.isConnected) &&
            !row(kind).loading &&
            (force ||
                (!(row(kind)._retryAt?.isAfter(now) ?? false) &&
                    (row(kind).error != null ||
                        row(kind)._finishedAt == null ||
                        now.difference(row(kind)._finishedAt!) >=
                            const Duration(minutes: 5)))))
          _load(kind),
    ]);
  }

  Future<void> loadMore(TmdbHomeRecommendationKind kind) async {
    if (!_disposed && _active && row(kind).hasMore && !row(kind).loading) {
      await _load(kind, append: true);
    }
  }

  void _accountChanged() {
    if (_disposed || !_syncAccount()) return;
    _syncPersonal();
    _logMode();
    if (_started &&
        _active &&
        _config().isReady &&
        (recommendationKind == TmdbHomeRecommendationKind.account ||
            _history().isNotEmpty)) {
      unawaited(_load(recommendationKind));
    }
  }

  bool _syncAccount() {
    if (_accountIdentity == _account.cacheIdentity) return false;
    _accountIdentity = _account.cacheIdentity;
    row(TmdbHomeRecommendationKind.account)._reset();
    row(TmdbHomeRecommendationKind.personal)._reset();
    _notify();
    return true;
  }

  void _syncPersonal() {
    final identity = tmdbHomePersonalIdentity(_history());
    if (identity == _personalIdentity) return;
    _personalIdentity = identity;
    row(TmdbHomeRecommendationKind.personal)._reset();
    _notify();
  }

  void _logMode() {
    final message =
        'event=home_tmdb_mode mode=${recommendationKind.name} connected=${_account.isConnected} seedCount=${_history().length}';
    if (_modeDiagnostic == message) return;
    _modeDiagnostic = message;
    _emit(message);
  }

  void _emit(String message) {
    try {
      _diagnostic?.call(message);
    } catch (_) {}
  }

  List<RecommendationEntry> _visible(List<RecommendationEntry> candidates) {
    final blocked = _blockedTitles();
    return [
      for (final entry in candidates)
        if (!blocked.contains(recommendationTitleKey(entry.item.title)) &&
            !_isWatched(entry))
          entry,
    ];
  }

  void filtersChanged() {
    if (_disposed) return;
    for (final kind in TmdbHomeRecommendationKind.values) {
      final state = row(kind);
      final target = state.items.length;
      state.items = _visible(state._candidates);
      if (_active &&
          !state.loading &&
          state.hasMore &&
          state.items.length < target) {
        unawaited(_load(kind, append: true, visibleTarget: target));
      }
    }
    _notify();
  }

  Future<void> _load(
    TmdbHomeRecommendationKind kind, {
    bool append = false,
    int? visibleTarget,
  }) async {
    final state = row(kind);
    if (_disposed ||
        !_active ||
        state.loading ||
        !_config().isReady ||
        (kind == TmdbHomeRecommendationKind.account && !_account.isConnected)) {
      return;
    }
    final generation = state._generation;
    final configKey = _configKey;
    final identity = _accountIdentity;
    bool current() =>
        !_disposed &&
        _active &&
        state._generation == generation &&
        _configKey == configKey &&
        (kind != TmdbHomeRecommendationKind.account ||
            _account.cacheIdentity == identity);
    final candidates = append
        ? [...state._candidates]
        : <RecommendationEntry>[];
    final seen = candidates.map((entry) => entry.key).toSet();
    final target = visibleTarget ?? (append ? state.items.length + 12 : 12);
    var offset = append ? state.nextOffset : 0;
    state.loading = true;
    state.error = null;
    _notify();
    try {
      for (var batch = 0; batch < 8; batch++) {
        final page = await _provider.load(kind: kind, offset: offset);
        if (!current()) return;
        for (final entry in page.items) {
          if (seen.add(entry.key)) candidates.add(entry);
        }
        state.hasLoaded = true;
        _emit(
          'event=home_tmdb_page kind=${kind.name} offset=$offset rawCount=${page.items.length} nextOffset=${page.nextOffset} hasMore=${page.hasMore} reason=${page.endReason}',
        );
        state._candidates = List.unmodifiable(candidates);
        state.items = _visible(candidates);
        state.nextOffset = page.nextOffset;
        final scanBudget = page.endReason == 'scan_budget';
        state.hasMore =
            page.hasMore &&
            (page.nextOffset > offset || page.retryable || scanBudget);
        if (page.retryable) state.error = StateError('部分 TMDB 内容暂不可用，可稍后继续加载。');
        _notify();
        if (scanBudget ||
            !state.hasMore ||
            page.nextOffset <= offset ||
            (append && page.items.isEmpty && state.items.isNotEmpty) ||
            state.items.length >= target ||
            (page.items.isNotEmpty &&
                state.items.length == candidates.length) ||
            page.retryable) {
          break;
        }
        offset = page.nextOffset;
      }
      if (current()) {
        state._finishedAt = _clock();
        state._retryAt = state.error == null
            ? null
            : _clock().add(const Duration(minutes: 1));
      }
    } catch (_) {
      if (current()) {
        state.error = StateError('TMDB 内容暂不可用，请稍后重试。');
        state._finishedAt = _clock();
        state._retryAt = _clock().add(const Duration(minutes: 1));
      }
    } finally {
      if (current()) {
        state.loading = false;
        _logMode();
        _notify();
        if (kind == TmdbHomeRecommendationKind.account &&
            recommendationKind == TmdbHomeRecommendationKind.personal &&
            _history().isNotEmpty &&
            !row(TmdbHomeRecommendationKind.personal).hasLoaded &&
            !row(TmdbHomeRecommendationKind.personal).loading) {
          await _load(TmdbHomeRecommendationKind.personal);
        }
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _account.removeListener(_accountChanged);
    super.dispose();
  }
}
