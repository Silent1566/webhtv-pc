// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../core/detail_recommendation.dart';
import '../core/tmdb_config.dart';
import '../core/tmdb_home_recommendation.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_media.dart';
import 'tmdb_account_service.dart';
import 'tmdb_cache.dart';
import 'tmdb_recommendation_service.dart';
import 'tmdb_service.dart';

class TmdbHomeRecommendationService implements TmdbHomeRecommendationProvider {
  TmdbHomeRecommendationService({
    required TmdbService service,
    required TmdbAccountService account,
    DateTime Function()? clock,
    List<RecommendationSeed> Function()? history,
    Directory? cacheDirectory,
  }) : _service = service,
       _account = account,
       _history = history ?? (() => const []),
       _cacheDirectory = cacheDirectory,
       _clock = clock ?? DateTime.now {
    _accountIdentity = _account.cacheIdentity;
    _account.addListener(_accountChanged);
  }

  final TmdbService _service;
  final TmdbAccountService _account;
  final DateTime Function() _clock;
  final List<RecommendationSeed> Function() _history;
  final Directory? _cacheDirectory;
  TmdbRecommendationService? _personal;
  String? _personalIdentity;
  final _rows = <TmdbHomeRecommendationKind, _HomeRow>{};
  String? _settingsIdentity;
  String? _accountIdentity;
  bool _closed = false;

  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) async {
    final start = offset < 0 ? 0 : offset;
    final size = pageSize < 1 ? 1 : pageSize;
    if (_closed) return _empty(start, 'closed');
    final config = _service.config;
    _syncSettings(config);
    if (!config.isReady) return _empty(start, 'notConfigured');
    if (kind == TmdbHomeRecommendationKind.personal) {
      return _loadPersonal(start, size, blockedTitles);
    }
    if (kind == TmdbHomeRecommendationKind.account && !_account.isConnected) {
      return _empty(start, 'notConnected');
    }
    var row = _rows[kind];
    if (row != null && _clock().difference(row.createdAt) > TmdbTtl.search) {
      _drop(kind);
      row = null;
    }
    row ??= _HomeRow(
      kind: kind,
      config: config,
      settingsIdentity: _settingsIdentity!,
      accountIdentity: kind == TmdbHomeRecommendationKind.account
          ? _account.cacheIdentity
          : null,
      createdAt: _clock(),
    );
    _rows[kind] = row;
    final blocked = blockedTitles.map(recommendationTitleKey).toSet();
    final items = <RecommendationEntry>[];
    var cursor = start;
    const maxScanBatches = 8;
    var batches = 0;

    if (row.retryable) {
      final cachedCount = row.items
          .skip(start)
          .where(
            (entry) =>
                !blocked.contains(recommendationTitleKey(entry.item.title)),
          )
          .take(size)
          .length;
      await _advance(row, retryOnly: cachedCount == size);
      batches++;
    }
    while (_current(row)) {
      while (cursor < row.items.length && items.length < size) {
        final entry = row.items[cursor++];
        if (!blocked.contains(recommendationTitleKey(entry.item.title))) {
          items.add(entry);
        }
      }
      if (items.length >= size ||
          !row.hasMore ||
          row.retryable ||
          batches >= maxScanBatches) {
        break;
      }
      await _advance(row);
      batches++;
    }
    if (!_current(row)) {
      return _empty(start, _closed ? 'closed' : 'cancelled');
    }
    final hasMore = cursor < row.items.length || row.hasMore;
    final scanBudget = batches >= maxScanBatches && row.hasMore;
    return RecommendationPage(
      items: List.unmodifiable(items),
      nextOffset: cursor,
      hasMore: hasMore,
      retryable: row.retryable,
      poolCount: row.items.length,
      endReason: scanBudget
          ? 'scan_budget'
          : (row.retryable ? 'failed' : (hasMore ? 'page' : 'exhausted')),
    );
  }

  Future<RecommendationPage> _loadPersonal(
    int offset,
    int pageSize,
    Set<String> blockedTitles,
  ) async {
    final seeds = _history().take(4).toList();
    _syncPersonal(seeds);
    if (seeds.isEmpty) return _empty(offset, 'noHistory');
    final personal = _personal ??= TmdbRecommendationService(
      _service,
      clock: _clock,
      cacheDirectory: _cacheDirectory,
    );
    try {
      final page = await personal.personal(
        current: seeds.first,
        history: seeds.skip(1).toList(),
        offset: offset,
        pageSize: pageSize,
        blockedTitles: blockedTitles,
      );
      if (!_personalCurrent(personal)) {
        return _empty(offset, _closed ? 'closed' : 'cancelled');
      }
      return page;
    } on TmdbCancelledException {
      return _empty(offset, _closed ? 'closed' : 'cancelled');
    } catch (_) {
      if (!_personalCurrent(personal)) {
        return _empty(offset, _closed ? 'closed' : 'cancelled');
      }
      rethrow;
    }
  }

  bool _personalCurrent(TmdbRecommendationService personal) {
    if (_closed) return false;
    _syncSettings(_service.config);
    _syncPersonal(_history().take(4).toList());
    return identical(_personal, personal);
  }

  void _syncPersonal(List<RecommendationSeed> seeds) {
    final identity = tmdbHomePersonalIdentity(seeds);
    if (identity == _personalIdentity) return;
    _dropPersonal();
    _personalIdentity = identity;
  }

  void _dropPersonal() {
    _personal?.close();
    _personal = null;
    _personalIdentity = null;
  }

  Future<void> _advance(_HomeRow row, {bool retryOnly = false}) {
    final pending = row.pending;
    if (pending != null) return pending;
    final streams = row.streams
        .where(
          (stream) =>
              retryOnly ? stream.failed : stream.hasMore || stream.failed,
        )
        .toList();
    if (streams.isEmpty) return Future.value();
    final operation = _fetchBatch(row, streams);
    row.pending = operation;
    return operation.whenComplete(() {
      if (identical(row.pending, operation)) row.pending = null;
    });
  }

  Future<void> _fetchBatch(_HomeRow row, List<_FeedStream> streams) async {
    final pages = await Future.wait(
      streams.map((stream) => _fetchPage(row, stream)),
    );
    if (!_current(row)) return;
    var index = 0;
    while (pages.any((page) => index < page.length)) {
      for (final page in pages) {
        if (index < page.length) row.items.add(page[index]);
      }
      index++;
    }
  }

  Future<List<RecommendationEntry>> _fetchPage(
    _HomeRow row,
    _FeedStream stream,
  ) async {
    final requestedPage = stream.nextPage;
    try {
      final body = row.kind == TmdbHomeRecommendationKind.account
          ? await _account.recommendations(
              stream.mediaType,
              page: requestedPage,
            )
          : await _service.trending(
              page: requestedPage,
              cancel: row.cancel,
              mediaType: stream.mediaType,
            );
      if (!_current(row)) return const [];
      final raw = body['results'];
      if (raw is! List) throw const FormatException('Invalid TMDB results');
      final signature = sha256.convert(utf8.encode(jsonEncode(raw))).toString();
      final repeated = !stream.pageSignatures.add(signature);
      final items = <RecommendationEntry>[];
      for (final value in raw) {
        if (value is! Map ||
            value['adult'] == true ||
            _positiveId(value['id']) == null) {
          continue;
        }
        final type = value['media_type'] == null
            ? stream.mediaType
            : TmdbMediaType.parse(value['media_type']);
        if (type == null || type != stream.mediaType) {
          continue;
        }
        final item = TmdbItem.fromSearchResult(
          {...value, 'media_type': type.wireName},
          image: TmdbImageSelector.image,
          imageBase: row.config.imageBase,
          backdropBase: row.config.backdropBase,
        );
        if (item == null || !row.seen.add(item.identity!.key)) continue;
        items.add(
          RecommendationEntry(
            item: item,
            source: RecommendationSource.tmdb,
            reason: row.kind == TmdbHomeRecommendationKind.account
                ? '账户推荐 · TMDB'
                : '本周趋势 · TMDB',
          ),
        );
      }
      final totalPages = _pageNumber(body['total_pages']);
      final responsePage = _pageNumber(body['page']);
      stream.nextPage = requestedPage + 1;
      stream.failed = false;
      stream.hasMore =
          !repeated &&
          (responsePage == null || responsePage == requestedPage) &&
          requestedPage < 500 &&
          (totalPages != null ? requestedPage < totalPages : items.isNotEmpty);
      return items;
    } catch (_) {
      if (_current(row)) stream.failed = true;
      return const [];
    }
  }

  bool _current(_HomeRow row) {
    if (_closed) return false;
    _syncSettings(_service.config);
    return identical(_rows[row.kind], row) &&
        (row.kind != TmdbHomeRecommendationKind.account ||
            (_account.isConnected &&
                row.accountIdentity == _account.cacheIdentity));
  }

  void _syncSettings(TmdbConfig config) {
    final identity = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              ...config.toJson(includeCredentials: false),
              'apiKey': config.apiKey,
              'accessToken': config.accessToken,
            }),
          ),
        )
        .toString();
    if (identity == _settingsIdentity) return;
    _dropPersonal();
    for (final kind in _rows.keys.toList()) {
      _drop(kind);
    }
    _settingsIdentity = identity;
  }

  void _accountChanged() {
    final identity = _account.cacheIdentity;
    if (identity == _accountIdentity) return;
    _accountIdentity = identity;
    _drop(TmdbHomeRecommendationKind.account);
    _dropPersonal();
  }

  void _drop(TmdbHomeRecommendationKind kind) {
    final row = _rows.remove(kind);
    if (row == null) return;
    row.cancel.cancel();
    row.items.clear();
    row.seen.clear();
    for (final stream in row.streams) {
      stream.pageSignatures.clear();
    }
  }

  RecommendationPage _empty(int offset, String reason) =>
      RecommendationPage(nextOffset: offset, endReason: reason);

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _account.removeListener(_accountChanged);
    _dropPersonal();
    for (final kind in _rows.keys.toList()) {
      _drop(kind);
    }
  }
}

class _HomeRow {
  _HomeRow({
    required this.kind,
    required this.config,
    required this.settingsIdentity,
    required this.accountIdentity,
    required this.createdAt,
  }) : streams = kind == TmdbHomeRecommendationKind.account
           ? TmdbMediaType.values.map(_FeedStream.new).toList()
           : [
               _FeedStream(
                 kind == TmdbHomeRecommendationKind.trendingTv
                     ? TmdbMediaType.tv
                     : TmdbMediaType.movie,
               ),
             ];

  final TmdbHomeRecommendationKind kind;
  final TmdbConfig config;
  final String settingsIdentity;
  final String? accountIdentity;
  final DateTime createdAt;
  final List<_FeedStream> streams;
  final cancel = TmdbCancellationToken();
  final items = <RecommendationEntry>[];
  final seen = <String>{};
  Future<void>? pending;
  bool get hasMore => streams.any((stream) => stream.hasMore);
  bool get retryable => streams.any((stream) => stream.failed);
}

class _FeedStream {
  _FeedStream(this.mediaType);
  final TmdbMediaType mediaType;
  final pageSignatures = <String>{};
  int nextPage = 1;
  bool hasMore = true;
  bool failed = false;
}

int? _positiveId(Object? value) {
  if (value is int) return value > 0 ? value : null;
  if (value is num &&
      value.isFinite &&
      value > 0 &&
      value == value.truncateToDouble()) {
    return value.toInt();
  }
  return null;
}

int? _pageNumber(Object? value) {
  final number = value is int
      ? value
      : (value is String ? int.tryParse(value) : null);
  return number != null && number >= 0 ? number : null;
}
