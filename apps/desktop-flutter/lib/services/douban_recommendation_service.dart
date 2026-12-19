import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/detail_recommendation.dart';
import '../core/external_meta.dart';
import '../core/meta_source.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_title.dart';
import 'app_paths.dart';
import 'tmdb_service.dart';

/// 影评（长评）单页条数。
///
/// 实测（2026-12-03，movie 1292052 / tv 35588177）这个端点的 `count` 没有「要多少
/// 给多少」的保证：返回条数常少于请求值；**超过约 40 会返回空数组并把 `total` 归 0**
/// ——不是报错，调用方极易把它读成「这部片没有影评」。
///
/// 取 5 而不是更大的值，是为了和短评同一个节奏（`commentsByTitle` 默认也是 5）：
/// 两块内容在同一个评论区里切换，一页条数不同会让人误以为影评「被截断得更晚」；
/// 影评卡片本身还更高（标题 + 星级 + 摘要 + 元信息 + 两个动作）。
const int doubanReviewsPageLimit = 5;

/// Credential-free Douban recommendations. Failures retain any usable stale
/// response; all network requests share one serialized rate-limited queue.
class DoubanRecommendationService {
  DoubanRecommendationService({
    http.Client? client,
    TmdbService? tmdb,
    Directory? cacheDirectory,
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       // `tmdb` is a frozen public named parameter; a private field cannot be
       // an initializing formal here.
       // ignore: prefer_initializing_formals
       _tmdb = tmdb,
       _directory =
           cacheDirectory ??
           Directory(
             '${AppPaths.resolve().cacheDir}${Platform.pathSeparator}douban_rec',
           ),
       _clock = clock ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _delay = delay;

  final http.Client _client;
  final bool _ownsClient;
  final TmdbService? _tmdb;
  final Directory _directory;
  final DateTime Function() _clock;
  final Future<void> Function(Duration)? _delay;
  Timer? _spacingTimer;
  Completer<void>? _spacingComplete;
  bool _spacingCancelled = false;
  final _closedSignal = Completer<void>();
  final _tmdbCancel = TmdbCancellationToken();
  bool _closed = false;
  final _memory = <String, _CachedResponse>{};
  final _snapshots = <String, _CandidateSnapshot>{};
  Future<void> _queue = Future<void>.value();
  DateTime? _lastRequest, _blockedUntil;
  bool _cooldownLoaded = false;

  Future<RecommendationPage> personal({
    required RecommendationSeed current,
    List<RecommendationSeed> history = const [],
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
    void Function(String)? diagnostic,
  }) async {
    if (_closed) return const RecommendationPage(endReason: 'closed');
    final outcomes = <String>{};
    void outcome(String value) => outcomes.add(value);
    final start = math.max(0, offset);
    final limit = pageSize <= 0 ? 12 : pageSize;
    final excluded = <String>{
      ...blockedTitles,
      recommendationTitleKey(current.title),
      for (final seed in history) recommendationTitleKey(seed.title),
    };
    final seeds = <RecommendationSeed>[];
    final seedTitles = <String>{};
    for (final seed in [current, ...history]) {
      final key = recommendationTitleKey(seed.title);
      if (!seed.isAudio && key.isNotEmpty && seedTitles.add(key)) {
        seeds.add(seed);
      }
    }
    final related = <_Candidate>[];
    final fallback = <_Candidate>[];
    final lookedUp = <String>{};
    var historyIndex = 0;
    var loadedSeeds = 0;
    var seedLimit = math.min(seeds.length, (start ~/ limit + 1) * 8);
    // A paging session keeps one pool kind: related items or suggestion
    // fallbacks, never a mix. The kind is committed by the first page and read
    // back here so later pages neither switch kinds nor move delivered items.
    final snapshotKey = jsonEncode([
      for (final seed in seeds)
        [seed.title, seed.year, seed.mediaType?.name, seed.tmdbId],
      (excluded.toList()..sort()),
      limit,
    ]);
    final locked = _snapshot(snapshotKey)?.usesFallback;
    final wantsFallback = locked ?? false;
    List<_Candidate> pool() => locked == null
        ? (related.isEmpty ? fallback : related)
        : (wantsFallback ? fallback : related);
    List<_Candidate> ranked = [];
    while (loadedSeeds < seedLimit) {
      final seed = seeds[loadedSeeds];
      var suggestions = _subjects(
        await _request(
          Uri.https('movie.douban.com', '/j/subject_suggest', {
            'q': seed.title.trim(),
          }),
          outcome: outcome,
        ),
      );
      var matched = wantsFallback
          ? const <_Subject>[]
          : _matches(seed, suggestions);
      if (!_closed &&
          (suggestions.isEmpty || (!wantsFallback && matched.isEmpty))) {
        final split = _splitYear(seed.title, expectedYear: _year(seed.year));
        if (split != null) {
          final retried = _subjects(
            await _request(
              Uri.https('movie.douban.com', '/j/subject_suggest', {
                'q': split.query,
              }),
              outcome: outcome,
            ),
          );
          if (suggestions.isEmpty && retried.isNotEmpty) {
            suggestions = retried;
          }
          if (!wantsFallback && retried.isNotEmpty) {
            final splitSeed = RecommendationSeed(
              title: split.query,
              year: '${split.year}',
              tmdbId: seed.tmdbId,
              mediaType: seed.mediaType,
              isAudio: seed.isAudio,
              isShortDrama: seed.isShortDrama,
            );
            matched = _matches(splitSeed, retried);
          }
        }
      }
      final isCurrent =
          recommendationTitleKey(seed.title) ==
          recommendationTitleKey(current.title);
      final score = isCurrent ? 110.0 : 88.0 - 7 * historyIndex;
      _add(
        fallback,
        suggestions,
        45.0 - loadedSeeds,
        '与「${seed.title}」相近的豆瓣作品',
        excluded,
      );
      // Already committed to suggestion fallbacks: skip paid related lookups.
      for (final subject in matched) {
        if (subject.id.isEmpty || !lookedUp.add(subject.key)) continue;
        var subjects = _subjects(
          await _related('movie', subject.id, outcome: outcome),
        );
        if (subjects.isEmpty) {
          subjects = _subjects(
            await _related('tv', subject.id, outcome: outcome),
          );
        }
        if (subjects.isEmpty) continue;
        _add(
          related,
          subjects,
          score,
          '因为你${isCurrent ? '正在浏览' : '看过'}「${seed.title}」',
          excluded,
        );
        break;
      }
      if (!isCurrent) historyIndex++;
      loadedSeeds++;
      if (loadedSeeds == seedLimit) {
        ranked = _rank(pool());
        if (ranked.length <= start && seedLimit < seeds.length) {
          seedLimit = math.min(seeds.length, seedLimit + 8);
        }
      }
    }
    // Commit atomically against the snapshot that actually wins: a concurrent
    // call for the same fingerprint may have committed the other pool kind
    // while this call was awaiting HTTP, so re-select the committed pool here
    // instead of appending whatever this call ranked on its own.
    final retryable = outcomes.any(
      (v) => v == 'blocked' || v == 'failed' || v == 'unknown_response',
    );
    if (retryable && related.isEmpty && fallback.isEmpty) {
      diagnostic?.call(
        'event=source_pool source=douban outcomes=${outcomes.join(',')} reason=source_failed_retryable poolCount=0 upstreamLimit=unknown',
      );
      return RecommendationPage(
        nextOffset: start,
        hasMore: true,
        retryable: true,
        endReason: outcomes.contains('blocked')
            ? 'blocked_retryable'
            : 'source_failed_retryable',
      );
    }
    final snapshot = _snapshot(snapshotKey, usesFallback: related.isEmpty)!;
    for (final candidate in _rank(snapshot.usesFallback ? fallback : related)) {
      if (snapshot.keys.add(_rowKey(candidate.entry))) {
        snapshot.items.add(candidate);
      }
    }
    ranked = snapshot.items;
    final end = math.min(ranked.length, start + limit);
    final selected = start < end ? ranked.sublist(start, end) : <_Candidate>[];
    final entries = <RecommendationEntry>[];
    final entryKeys = <String>{};
    for (final candidate in selected) {
      var entry = candidate.entry;
      if (entry.doubanRating <= 0 && entry.doubanId != null) {
        final abstract = await _request(
          Uri.https('movie.douban.com', '/j/subject_abstract', {
            'subject_id': entry.doubanId!,
          }),
        );
        final root = _map(abstract);
        final rating = _rating(_map(root['subject'] ?? root));
        if (rating > 0) {
          entry = RecommendationEntry(
            item: entry.item.copyWith(rating: rating),
            source: entry.source,
            reason: entry.reason,
            doubanId: entry.doubanId,
            doubanRating: rating,
          );
        }
      }
      entry = await _enrich(entry);
      if (_closed) return const RecommendationPage();
      if (!excluded.contains(recommendationTitleKey(entry.item.title)) &&
          entryKeys.add(_rowKey(entry))) {
        entries.add(entry);
      }
    }
    final hasMore = end < ranked.length || loadedSeeds < seeds.length;
    final reason = retryable
        ? outcomes.contains('blocked')
              ? 'blocked_retryable'
              : 'source_failed_retryable'
        : hasMore
        ? 'source_available'
        : ranked.isEmpty
        ? 'source_empty'
        : 'subject_pool_depleted';
    diagnostic?.call(
      'event=source_pool source=douban seedCount=${seeds.length} seedsLoaded=$loadedSeeds poolCount=${ranked.length} selected=${selected.length} returned=${entries.length} filteredCount=${selected.length - entries.length} outcomes=${outcomes.join(',')} hasMore=$hasMore reason=$reason upstreamLimit=unknown',
    );
    return RecommendationPage(
      items: entries,
      nextOffset: start + selected.length,
      hasMore: hasMore || retryable,
      endReason: reason,
      poolCount: ranked.length,
      retryable: retryable,
    );
  }

  /// 按标题查豆瓣评分（详情页评分区用，见 `core/detail_ratings.dart`）。
  ///
  /// 复用本服务已有的串行队列、7 天磁盘缓存、750ms 间隔与 403/418 冷却：
  /// 详情页另起一个 HTTP 客户端会形成两条互不知情的限速链，更容易被豆瓣限流。
  /// 取不到时返回 0（不抛异常）。
  Future<double> lookupRating({
    required String title,
    required String mediaType,
    int year = 0,
  }) async {
    final query = title.trim();
    if (_closed || query.isEmpty) return 0;
    final suggestions = _subjects(
      await _request(
        Uri.https('movie.douban.com', '/j/subject_suggest', {'q': query}),
      ),
    );
    var ranked = _rankCandidates(query, mediaType, year, suggestions);
    if (ranked.isEmpty && !_closed) {
      final split = _splitYear(query, expectedYear: year);
      if (split != null) {
        final retried = _subjects(
          await _request(
            Uri.https('movie.douban.com', '/j/subject_suggest', {
              'q': split.query,
            }),
          ),
        );
        ranked = _rankCandidates(split.query, mediaType, split.year, retried);
      }
    }
    if (ranked.isEmpty || _closed) return 0;
    final best = ranked.first;
    if (best.rating > 0) return best.rating;
    if (best.id.isEmpty) return 0;
    final root = _map(
      await _request(
        Uri.https('movie.douban.com', '/j/subject_abstract', {
          'subject_id': best.id,
        }),
      ),
    );
    return _rating(_map(root['subject'] ?? root));
  }

  SplitYearQuery? _splitYear(String title, {int expectedYear = 0}) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return null;
    final cleaned = cleanTitle(trimmed);
    final split =
        splitYearQuery(
          keyword: cleaned,
          sourceTitle: trimmed,
          expectedYear: expectedYear,
        ) ??
        splitYearQuery(keyword: cleaned, sourceTitle: trimmed);
    if (split == null ||
        normalizeTitle(split.query) == normalizeTitle(trimmed)) {
      return null;
    }
    return split;
  }

  /// 候选排序（对齐安卓 `rankDoubanSubjects` 的权重视角）。
  ///
  /// 为什么不直接用 [_matches]：那个方法要求标题**完全相等**，用来给推荐行做
  /// 同一作品的识别是对的，但豆瓣候选常带副标题或年份后缀（`无间道 三部曲`），
  /// 完全相等会直接漏掉正确的片子——安卓为此给了「包含」+40 的分支。
  /// 这里复刻那套权重，并额外让**已有分**的候选优先：同一档里能直接拿分，
  /// 就省掉一次 `subject_abstract` 请求。
  List<_Subject> _rankCandidates(
    String title,
    String mediaType,
    int year,
    List<_Subject> subjects,
  ) {
    final normalized = recommendationTitleKey(title);
    if (normalized.isEmpty) return const [];
    final type = TmdbMediaType.parse(mediaType);
    final scored = <({_Subject subject, int score, int order})>[];
    for (var order = 0; order < subjects.length; order++) {
      final subject = subjects[order];
      final key = recommendationTitleKey(subject.title);
      if (key.isEmpty) continue;
      var score = -order;
      if (key == normalized) {
        score += 100;
      } else if (key.contains(normalized) || normalized.contains(key)) {
        score += 40;
      } else {
        // 既不完全相等也不互为子串：连名字都对不上，不能拿它的分数冒充本片。
        continue;
      }
      if (type != null && subject.type == type) score += 20;
      if (year > 0 && subject.year == year) score += 20;
      if (subject.rating > 0) score += 5;
      scored.add((subject: subject, score: score, order: order));
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.order.compareTo(b.order);
    });
    return [for (final item in scored) item.subject];
  }

  Future<Object?> _related(
    String type,
    String id, {
    void Function(String)? outcome,
  }) => _request(
    Uri.https('m.douban.com', '/rexxar/api/v2/$type/$id/related_items', {
      'start': '0',
      'count': '10',
    }),
    outcome: outcome,
    referer: 'https://m.douban.com/movie/subject/$id/',
  );

  void _add(
    List<_Candidate> pool,
    List<_Subject> subjects,
    double base,
    String reason,
    Set<String> excluded,
  ) {
    for (final subject in subjects) {
      if (excluded.contains(recommendationTitleKey(subject.title))) continue;
      final item = TmdbItem(
        tmdbId: 0,
        mediaType: subject.type,
        title: subject.title,
        subtitle: [
          if (subject.year > 0) '${subject.year}',
          if (subject.rating > 0) '豆瓣 ${subject.rating.toStringAsFixed(1)}',
        ].join(' · '),
        posterUrl: subject.poster.isEmpty ? null : subject.poster,
        rating: subject.rating,
      );
      pool.add(
        _Candidate(
          RecommendationEntry(
            item: item,
            source: RecommendationSource.douban,
            doubanId: subject.id.isEmpty ? null : subject.id,
            doubanRating: subject.rating,
            reason: reason,
          ),
          base + math.min(subject.rating, 10) * .8,
          pool.length,
        ),
      );
    }
  }

  String _rowKey(RecommendationEntry entry) {
    final id = entry.doubanId?.trim() ?? '';
    return id.isNotEmpty
        ? 'douban:$id'
        : 'title:${recommendationTitleKey(entry.item.title)}';
  }

  List<_Candidate> _rank(List<_Candidate> pool) {
    final merged = <String, _Candidate>{};
    for (final candidate in pool) {
      final key = _rowKey(candidate.entry);
      final previous = merged[key];
      if (previous == null) {
        merged[key] = _Candidate(
          candidate.entry,
          candidate.score,
          candidate.order,
        );
      } else {
        if (candidate.score > previous.score) previous.entry = candidate.entry;
        previous.score = math.max(previous.score, candidate.score) + 12;
      }
    }
    return merged.values.toList()..sort((a, b) {
      final score = b.score.compareTo(a.score);
      return score == 0 ? a.order.compareTo(b.order) : score;
    });
  }

  List<_Subject> _matches(RecommendationSeed seed, List<_Subject> subjects) {
    final year = _year(seed.year);
    final matches = subjects
        .where(
          (s) =>
              recommendationTitleKey(s.title) ==
                  recommendationTitleKey(seed.title) &&
              (seed.mediaType == null || seed.mediaType == s.type) &&
              (year == 0 || s.year == 0 || year == s.year),
        )
        .toList();
    matches.sort(
      (a, b) => (year > 0 && b.year == year ? 1 : 0).compareTo(
        year > 0 && a.year == year ? 1 : 0,
      ),
    );
    return matches;
  }

  Future<RecommendationEntry> _enrich(RecommendationEntry entry) async {
    final tmdb = _tmdb;
    if (_closed || tmdb == null || !tmdb.config.isReady) return entry;
    try {
      final results = await tmdb
          .search(entry.item.title, cancel: _tmdbCancel)
          .timeout(const Duration(seconds: 15));
      if (_closed) return entry;
      final year = _year(entry.item.subtitle);
      for (final match in results.take(20)) {
        final matchYear = _year(match.subtitle);
        if (match.identity == null ||
            match.mediaType != entry.item.mediaType ||
            recommendationTitleKey(match.title) !=
                recommendationTitleKey(entry.item.title) ||
            (year > 0 && (matchYear == 0 || matchYear != year))) {
          continue;
        }
        return RecommendationEntry(
          item: match.copyWith(
            title: entry.item.title,
            subtitle: match.subtitle.isEmpty
                ? entry.item.subtitle
                : match.subtitle,
            posterUrl: (match.posterUrl ?? '').isEmpty
                ? entry.item.posterUrl
                : match.posterUrl,
            overview: (match.overview ?? '').isEmpty
                ? entry.item.overview
                : match.overview,
            rating: match.tmdbRating > 0 ? match.tmdbRating : entry.item.rating,
          ),
          source: RecommendationSource.douban,
          reason: entry.reason,
          doubanId: entry.doubanId,
          doubanRating: entry.doubanRating,
        );
      }
    } catch (_) {
      // Enrichment is optional; the unresolved title remains searchable.
    }
    return entry;
  }

  // ---------------------------------------------------------------------------
  // §9 外部元数据兜底（TMDB 不可用时用）
  // ---------------------------------------------------------------------------
  //
  // 用户决策 2026-11-17：TMDB 不可用时**先用豆瓣兜底**，未命中再退 Bangumi。
  // 这里刻意复用推荐/评分那条串行队列与冷却（`_request`）：多开一条队列只会让
  // 豆瓣更快地把我们判成异常访问（403/418/429 → 30 分钟冷却，见 `_requestSerial`）。
  //
  // 边界：本段只负责"拿到原始 JSON 或候选"，**不做展示映射**——映射是
  // `core/external_detail_meta.dart` 的事。任何失败都退化成空值，绝不抛给详情页。

  /// 按标题检索候选（`/j/subject_suggest`）。失败返回空列表。
  ///
  /// [enrich] 只在**手动匹配**时开：它多打一次 `search/subjects` 换评分与
  /// `card_subtitle`，让候选行足够确认「是不是同一部片」。自动匹配链路随后
  /// 本来就会取详情，那里开它只是白花一次请求配额。
  Future<List<MetaCandidate>> searchMeta(
    MetaQuery query, {
    bool enrich = false,
  }) async {
    final titles = query.queries;
    if (titles.isEmpty) return const [];
    final body = await _request(
      Uri.https('movie.douban.com', '/j/subject_suggest', {'q': titles.first}),
    );
    if (body is! List) return const [];
    final result = <MetaCandidate>[];
    for (final raw in body) {
      final item = _map(raw);
      final id = int.tryParse(_text(item, const ['id']));
      final title = _text(item, const ['title']);
      if (id == null || id <= 0 || title.isEmpty) continue;
      // suggest 不分剧/影：`episode` 只有剧集条目才有，用它判类型；判不出就
      // 跟随本次查询的类型（用户点进来的页面本来就知道是剧还是电影）。
      final episode = int.tryParse(_text(item, const ['episode'])) ?? 0;
      // 有集数 = 剧；没有集数就跟随查询类型（电影查询本来就不该出现集数）。
      final isTv = item.containsKey('episode')
          ? episode > 0
          : _text(item, const ['type']) == 'tv' || query.isTv == true;
      final identity = MetaIdentity.of(
        MetaSourceKind.douban,
        isTv ? TmdbMediaType.tv : TmdbMediaType.movie,
        id,
      );
      if (identity == null) continue;
      final poster = _text(item, const ['img']);
      final subtitle = _text(item, const ['sub_title']);
      result.add(
        MetaCandidate(
          identity: identity,
          title: title,
          originalTitle: subtitle == title ? '' : subtitle,
          year: _year(_text(item, const ['year'])),
          episodeCount: episode,
          // suggest 本身不返回评分；[enrich] 的那次补全会填上，填不上就保持 0
          // （「不补占位文案、不编评分」，见 PRODUCT.md 第 5 条）。
          rating: 0,
          posterUrl: poster.isEmpty ? null : poster,
        ),
      );
    }
    if (!enrich || result.isEmpty || _closed) return result;
    // 补全是一次请求覆盖整页候选：suggest 只给标题/年份/集数/封面，
    // search/subjects 还带评分与 card_subtitle（地区 / 类型 / 主创）。
    // 逐条打 subject_abstract 会排 20 × 750ms 的队——手动匹配是「搜一次、
    // 看一眼」的交互，等不起；补全失败就退回列表级字段，不影响候选本身。
    final rich = await _searchSubjects(titles.first);
    if (rich.isEmpty) return result;
    return [
      for (final candidate in result)
        _enrichCandidate(candidate, rich[candidate.identity.id]),
    ];
  }

  /// 搜索补全（评分 / 更清晰的封面 / 一行事实）。
  ///
  /// 返回 id → target；失败、被限流、响应形状不认识都返回空表，由调用方回退。
  /// 走同一条串行队列与 7 天缓存，不另开限速链（见 [searchMeta] 的边界说明）。
  Future<Map<int, Map<String, Object?>>> _searchSubjects(String title) async {
    try {
      final body = await _request(
        Uri.https('m.douban.com', '/rexxar/api/v2/search/subjects', {
          'q': title,
          'start': '0',
          'count': '20',
        }),
        referer: 'https://m.douban.com/movie/',
      );
      final subjects = _map(_map(body)['subjects']);
      final items = subjects['items'];
      if (items is! List) return const {};
      final result = <int, Map<String, Object?>>{};
      for (final value in items) {
        if (value is! Map) continue;
        // 榜单/片单条目也在同一列表里，它们没有数字 id，构造不出身份。
        final target = value['target'];
        if (target is! Map) continue;
        final id = int.tryParse(_text(target, const ['id']));
        if (id == null || id <= 0) continue;
        result[id] = target.cast<String, Object?>();
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  /// 用补全载荷覆盖候选的可选字段；缺失项保留列表级取值。
  MetaCandidate _enrichCandidate(
    MetaCandidate candidate,
    Map<String, Object?>? rich,
  ) {
    if (rich == null) return candidate;
    final rating = _rating(rich);
    final poster = (candidate.posterUrl ?? '').trim();
    final cover = _text(rich, const ['cover_url']);
    final subtitle = _cardSubtitleParts(_text(rich, const ['card_subtitle']));
    return MetaCandidate(
      identity: candidate.identity,
      title: candidate.title,
      originalTitle: candidate.originalTitle,
      year: candidate.year,
      episodeCount: candidate.episodeCount,
      rating: rating > 0 ? rating : candidate.rating,
      // 列表级的 img 是稳定图床；cover_url 带签名参数，只在它缺席时兜底。
      posterUrl: poster.isNotEmpty ? poster : (cover.isEmpty ? null : cover),
      overview: candidate.overview,
      seasonLabel: candidate.seasonLabel,
      facts: subtitle.facts.isEmpty ? null : subtitle.facts,
      people: subtitle.people,
      isAnimation:
          _doubanFactsIsAnimation(subtitle.facts) ?? candidate.isAnimation,
    );
  }

  /// 拆豆瓣 `card_subtitle`：`地区 / 类型 / 导演 / 主演`。
  ///
  /// 四段是常态；纪录片常见三段（`地区 / 类型 / 导演`，没有主演）。三段时
  /// 最后一段可能是有声片主持人而不是导演，因此只标「主创」——错标角色比
  /// 不标更糟。三段以下不猜，整段留在事实行。
  bool? _doubanFactsIsAnimation(String facts) {
    final text = facts.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();
    if (lower.contains('动画') ||
        lower.contains('動畫') ||
        lower.contains('animation')) {
      return true;
    }
    return text.contains('·') ? false : null;
  }

  ({String facts, String? people}) _cardSubtitleParts(String raw) {
    final parts = raw
        .split('/')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.length < 3) return (facts: parts.join(' · '), people: null);
    final hasCast = parts.length >= 4;
    final facts = parts
        .sublist(0, hasCast ? parts.length - 2 : parts.length - 1)
        .join(' · ');
    if (!hasCast) {
      return (facts: facts, people: '主创：${parts.last}');
    }
    final director = parts[parts.length - 2];
    final cast = parts.last;
    final people = [
      if (cast.isNotEmpty) '主演：$cast',
      if (director.isNotEmpty) '导演：$director',
    ].join(' · ');
    return (facts: facts, people: people.isEmpty ? null : people);
  }

  /// 作品详情（`/rexxar/api/v2/{tv|movie}/{id}`）；失败返回空 Map。
  Future<Map<String, Object?>> metaSubject(int id, {required bool isTv}) async {
    final kind = isTv ? 'tv' : 'movie';
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/$kind/$id'),
      referer: 'https://m.douban.com/movie/subject/$id/',
    );
    return _map(body).cast<String, Object?>();
  }

  /// 演职员（`/credits`）：条目带 celebrity id、角色名（`饰 X`）与头像。
  Future<List<Map<String, Object?>>> metaCredits(
    int id, {
    required bool isTv,
  }) async {
    final kind = isTv ? 'tv' : 'movie';
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/$kind/$id/credits'),
      referer: 'https://m.douban.com/movie/subject/$id/',
    );
    final items = _map(body)['items'];
    if (items is! List) return const [];
    return [
      for (final item in items)
        if (item is Map) item.cast<String, Object?>(),
    ];
  }

  /// 人物详情（`/celebrity/{id}`）。
  ///
  /// 注意：豆瓣**不返回简介**（实测 rexxar 载荷无 intro 字段，网页版被反爬跳转），
  /// 因此人物页的简介只能靠 Bangumi 或第三方站，这里只拿基本信息与头像。
  Future<Map<String, Object?>> metaCelebrity(int id) async {
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/celebrity/$id'),
      referer: 'https://m.douban.com/',
    );
    return _map(body).cast<String, Object?>();
  }

  /// 人物相册（`/celebrity/{id}/photos`），只取图片地址并按出现顺序去重。
  Future<List<String>> metaCelebrityPhotos(int id, {int count = 24}) async {
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/celebrity/$id/photos', {
        'start': '0',
        'count': '$count',
      }),
      referer: 'https://m.douban.com/',
    );
    final photos = _map(body)['photos'];
    if (photos is! List) return const [];
    final urls = <String>[];
    for (final item in photos) {
      final image = _map(_map(item)['image']);
      final large = _map(image['large']);
      final normal = _map(image['normal']);
      final url = _text(large, const ['url']);
      final fallback = _text(normal, const ['url']);
      final chosen = url.isNotEmpty ? url : fallback;
      if (chosen.isNotEmpty && !urls.contains(chosen)) urls.add(chosen);
    }
    return urls;
  }

  /// 作品剧照（`/{tv|movie}/{id}/photos`）。
  ///
  /// 与人物相册同一形状，只是路径不同：图片地址去重后按出现顺序返回。
  Future<List<String>> metaSubjectPhotos(
    int id, {
    required bool isTv,
    int count = 24,
  }) async {
    final kind = isTv ? 'tv' : 'movie';
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/$kind/$id/photos', {
        'start': '0',
        'count': '$count',
      }),
      referer: 'https://m.douban.com/movie/subject/$id/',
    );
    final photos = _map(body)['photos'];
    if (photos is! List) return const [];
    final urls = <String>[];
    for (final item in photos) {
      final image = _map(_map(item)['image']);
      final url = _text(_map(image['large']), const ['url']);
      final fallback = _text(_map(image['normal']), const ['url']);
      final chosen = url.isNotEmpty ? url : fallback;
      if (chosen.isNotEmpty && !urls.contains(chosen)) urls.add(chosen);
    }
    return urls;
  }

  /// 作品短评（`/{tv|movie}/{id}/interests`），按热度分页。
  ///
  /// 返回原始条目 + 该来源声称的总数：分页与「是否还有更多」由调用方决定，
  /// 服务层不替它猜。
  Future<({List<Map<String, Object?>> items, int total})> metaInterests(
    int id, {
    required bool isTv,
    int start = 0,
    int count = 12,
  }) async {
    final kind = isTv ? 'tv' : 'movie';
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/$kind/$id/interests', {
        'start': '$start',
        'count': '$count',
        'order_by': 'hot',
      }),
      referer: 'https://m.douban.com/movie/subject/$id/',
    );
    final root = _map(body);
    final items = root['interests'];
    return (
      items: items is List
          ? [
              for (final item in items)
                if (item is Map) item.cast<String, Object?>(),
            ]
          : const <Map<String, Object?>>[],
      total: int.tryParse('${root['total'] ?? ''}') ?? 0,
    );
  }

  /// 作品影评（长评）列表 `/{tv|movie}/{id}/reviews`，豆瓣固定顺序。
  ///
  /// 三个与短评不同的实测事实（2026-12-03）：
  /// - **返回条数可能少于 [count]**（count=20 → 17，count=10 → 8/9）：豆瓣会过滤条目。
  ///   因此「返回条数 == 请求条数」不能用来判断还有没有下一页，只能看 `start + 返回 < total`。
  /// - **count 超上限（约 40）返回空数组 + total=0**，静默降级，调用方必须自己区分
  ///   「接口不给」与「确实没有影评」（本文件用 [doubanReviewsPageLimit] 避开）。
  /// - `order_by` / `sort_by` / `sort` **全部被忽略**（实测三种参数返回完全相同的条目），
  ///   所以这里不发送排序参数：发了只会让人以为可选。
  Future<({List<Map<String, Object?>> items, int total})> metaReviews(
    int id, {
    required bool isTv,
    int start = 0,
    int count = doubanReviewsPageLimit,
  }) async {
    final kind = isTv ? 'tv' : 'movie';
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/$kind/$id/reviews', {
        'start': '$start',
        'count': '$count',
      }),
      referer: 'https://m.douban.com/movie/subject/$id/',
    );
    final root = _map(body);
    final items = root['reviews'];
    return (
      items: items is List
          ? [
              for (final item in items)
                if (item is Map) item.cast<String, Object?>(),
            ]
          : const <Map<String, Object?>>[],
      total: int.tryParse('${root['total'] ?? ''}') ?? 0,
    );
  }

  /// 单篇影评全文（`/review/{id}`），返回 `content` 的 HTML 原串。
  ///
  /// 为什么单独一次请求：列表只给 `abstract`（实测约 470 字，明显是截断的摘要），
  /// 全文只在详情端点里。按需取，读一篇才花一次请求额度。
  Future<String> metaReviewContent(int reviewId) async {
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/review/$reviewId'),
      referer: 'https://m.douban.com/',
    );
    return _text(_map(body), const ['content']);
  }

  /// 人物作品（`/celebrity/{id}/works`），按时间倒序取前 [count] 条。
  Future<List<Map<String, Object?>>> metaCelebrityWorks(
    int id, {
    int count = 50,
  }) async {
    final body = await _request(
      Uri.https('m.douban.com', '/rexxar/api/v2/celebrity/$id/works', {
        'start': '0',
        'count': '$count',
        'sortby': 'time',
      }),
      referer: 'https://m.douban.com/',
    );
    final works = _map(body)['works'];
    if (works is! List) return const [];
    return [
      for (final item in works)
        if (item is Map) item.cast<String, Object?>(),
    ];
  }

  Future<Object?> _request(
    Uri uri, {
    String referer = 'https://movie.douban.com/',
    void Function(String)? outcome,
  }) {
    final result = _queue.then((_) => _requestSerial(uri, referer, outcome));
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Object?> _requestSerial(
    Uri uri,
    String referer,
    void Function(String)? outcome,
  ) async {
    if (_closed) {
      outcome?.call('closed');
      return null;
    }
    final key = uri.toString();
    final memory = _memory.containsKey(key);
    final cached = _read(key);
    if (cached != null &&
        !_clock().isBefore(cached.time) &&
        _clock().difference(cached.time) < const Duration(days: 7)) {
      outcome?.call(memory ? 'memory_cache' : 'disk_cache');
      return cached.body;
    }
    _loadCooldown();
    if (_blockedUntil?.isAfter(_clock()) ?? false) {
      outcome?.call('blocked');
      return cached?.body;
    }
    try {
      final last = _lastRequest;
      if (last != null) {
        final wait = last
            .add(const Duration(milliseconds: 750))
            .difference(_clock());
        // 间隔被取消 = 页面已经关掉，没人再等这次结果：直接回缓存，
        // 不再发请求（否则关闭后仍会打一枪豆瓣，浪费限流预算）。
        if (wait > Duration.zero && !await _waitForSpacing(wait)) {
          return cached?.body;
        }
      }
      if (_closed) return null;
      _lastRequest = _clock();
      final request = _client.get(
        uri,
        headers: {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36',
          'Referer': referer,
          'Accept': 'application/json,text/plain;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        },
      );
      final response = await Future.any<http.Response?>([
        request,
        _closedSignal.future.then((_) => null),
      ]).timeout(const Duration(seconds: 15));
      if (_closed || response == null) return null;
      if ([403, 418, 429].contains(response.statusCode) ||
          _challenge(response.body)) {
        _blockedUntil = _clock().add(const Duration(minutes: 30));
        outcome?.call('blocked');
        _writeFile('request_cooldown.json', {
          'until': _blockedUntil!.millisecondsSinceEpoch,
        });
        return cached?.body;
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          response.bodyBytes.length > 2 * 1024 * 1024) {
        outcome?.call('failed');
        return cached?.body;
      }
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is! List && body is! Map) {
        outcome?.call('unknown_response');
        return cached?.body;
      }
      if (body is Map &&
          (body.containsKey('error') ||
              body.containsKey('msg') ||
              body.containsKey('message'))) {
        outcome?.call('unknown_response');
        return cached?.body;
      }
      outcome?.call('network');
      final saved = _CachedResponse(_clock(), body);
      _memory[key] = saved;
      _writeFile(_fileName(key), {
        'url': key,
        'time': saved.time.millisecondsSinceEpoch,
        'body': body,
      });
      return body;
    } catch (_) {
      outcome?.call('failed');
      return cached?.body;
    }
  }

  bool _challenge(String text) {
    if (!text.trimLeft().startsWith('<')) {
      try {
        final map = _map(jsonDecode(text));
        text =
            '${map['message'] ?? ''} ${map['msg'] ?? ''} ${map['error'] ?? ''}';
      } catch (_) {
        return false;
      }
    }
    return RegExp(
      r'captcha|验证码|驗證碼|异常请求|异常访问|访问过于频繁|sec\.douban\.com|检测到有异常',
      caseSensitive: false,
    ).hasMatch(text);
  }

  String _fileName(String key) =>
      'response_${md5.convert(utf8.encode(key))}.json';

  _CachedResponse? _read(String key) {
    final memory = _memory[key];
    if (memory != null) return memory;
    try {
      final file = File(
        '${_directory.path}${Platform.pathSeparator}${_fileName(key)}',
      );
      if (file.lengthSync() > 3 * 1024 * 1024) return null;
      final data = _map(jsonDecode(file.readAsStringSync()));
      final time = data['time'], body = data['body'];
      if (data['url'] != key ||
          time is! int ||
          (body is! Map && body is! List)) {
        return null;
      }
      final saved = _CachedResponse(
        DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
        body,
      );
      _memory[key] = saved;
      return saved;
    } catch (_) {
      return null;
    }
  }

  void _loadCooldown() {
    if (_cooldownLoaded) return;
    _cooldownLoaded = true;
    try {
      final data = _map(
        jsonDecode(
          File(
            '${_directory.path}${Platform.pathSeparator}request_cooldown.json',
          ).readAsStringSync(),
        ),
      );
      if (data['until'] is int) {
        _blockedUntil = DateTime.fromMillisecondsSinceEpoch(
          data['until'] as int,
          isUtc: true,
        );
      }
    } catch (_) {
      /* A missing or damaged cache is nonfatal. */
    }
  }

  void _writeFile(String name, Object data) {
    try {
      _directory.createSync(recursive: true);
      final file = File('${_directory.path}${Platform.pathSeparator}$name');
      final temporary = File('${file.path}.$pid.${identityHashCode(this)}.tmp');
      temporary.writeAsStringSync(jsonEncode(data), flush: true);
      temporary.renameSync(file.path);
    } catch (_) {
      /* Memory caching still works when disk is unavailable. */
    }
  }

  /// Live snapshot for [key]; expires after a week or on clock rollback.
  _CandidateSnapshot? _snapshot(String key, {bool? usesFallback}) {
    final existing = _snapshots[key];
    if (existing != null &&
        !_clock().isBefore(existing.created) &&
        _clock().difference(existing.created) < const Duration(days: 7)) {
      return existing;
    }
    // A null kind only looks the snapshot up; anything else commits that pool
    // kind for the pages that follow.
    if (usesFallback == null) return null;
    _snapshots.remove(key);
    final created = _CandidateSnapshot(_clock(), usesFallback);
    _snapshots[key] = created;
    if (_snapshots.length > 32) _snapshots.remove(_snapshots.keys.first);
    return created;
  }

  /// 返回是否正常等完间隔；`false` 表示这一枪被取消（`close` 或
  /// [cancelPendingSpacing]），调用方应放弃本次请求。
  Future<bool> _waitForSpacing(Duration duration) async {
    if (_delay != null) {
      await Future.any<void>([_delay(duration), _closedSignal.future]);
      return !_closed && !_spacingCancelled;
    }
    final complete = Completer<void>();
    _spacingComplete = complete;
    _spacingCancelled = false;
    _spacingTimer = Timer(duration, complete.complete);
    await complete.future;
    _spacingComplete = null;
    _spacingTimer = null;
    final cancelled = _spacingCancelled;
    _spacingCancelled = false;
    return !_closed && !cancelled;
  }

  /// 取消**正在等待的那段限速间隔**，但不关闭服务、不丢缓存。
  ///
  /// 为什么需要：详情页的评分请求在页面关闭后没人再等结果，可 750ms 的
  /// `Timer` 仍挂着——`flutter_test` 会直接判「A Timer is still pending」失败
  /// （推荐行早就踩过同一个坑）。这里只掐掉间隔，队列、冷却与缓存都原样保留。
  void cancelPendingSpacing() {
    if (_spacingTimer == null) return;
    _spacingCancelled = true;
    _spacingTimer?.cancel();
    _spacingTimer = null;
    final complete = _spacingComplete;
    _spacingComplete = null;
    if (complete != null && !complete.isCompleted) complete.complete();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _tmdbCancel.cancel();
    _closedSignal.complete();
    _spacingTimer?.cancel();
    final complete = _spacingComplete;
    if (complete != null && !complete.isCompleted) complete.complete();
    _snapshots.clear();
    if (_ownsClient) _client.close();
  }
}

class _CachedResponse {
  const _CachedResponse(this.time, this.body);
  final DateTime time;
  final Object? body;
}

/// One committed paging session: the pool kind and delivered positions.
class _CandidateSnapshot {
  _CandidateSnapshot(this.created, this.usesFallback);
  final DateTime created;

  /// Pool kind chosen by the first batch. Locked for the snapshot lifetime so a
  /// paging sequence never mixes related items with suggestion fallbacks.
  final bool usesFallback;
  final items = <_Candidate>[];
  final keys = <String>{};
}

class _Candidate {
  _Candidate(this.entry, this.score, this.order);
  RecommendationEntry entry;
  double score;
  final int order;
}

class _Subject {
  const _Subject(
    this.id,
    this.title,
    this.type,
    this.year,
    this.poster,
    this.rating,
  );
  final String id, title, poster;
  final TmdbMediaType type;
  final int year;
  final double rating;
  String get key =>
      id.isEmpty ? 'title:${recommendationTitleKey(title)}' : 'douban:$id';
}

Map<Object?, Object?> _map(Object? value) =>
    value is Map ? value.cast<Object?, Object?>() : const {};
String _text(Map<Object?, Object?> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value is num) return value.toString();
  }
  return '';
}

int _year(String text) =>
    int.tryParse(RegExp(r'(?:19|20)\d{2}').firstMatch(text)?.group(0) ?? '') ??
    0;
double _number(Object? value) => value is num
    ? value.toDouble()
    : double.tryParse(value is String ? value : '') ?? 0;
double _rating(Map<Object?, Object?> map) {
  final nested = _map(map['rating']);
  final value = nested.isEmpty
      ? _number(map['rating'] ?? map['rate'])
      : _number(nested['value'] ?? nested['average'] ?? nested['rating']);
  return value.isFinite && value > 0 ? math.min(value, 10) : 0;
}

List<_Subject> _subjects(Object? body) {
  final root = _map(body);
  final values = <Object?>[];
  void append(Object? list) {
    if (list is List) values.addAll(list);
  }

  if (body is List) append(body);
  append(root['smart_box']);
  final subjects = root['subjects'];
  append(subjects is Map ? subjects['items'] : subjects);
  append(root['items']);
  final result = <_Subject>[];
  for (final value in values) {
    final wrapper = _map(value);
    final layout = _text(wrapper, ['layout']);
    if (layout.isNotEmpty && layout != 'subject') continue;
    final map = wrapper['target'] is Map ? _map(wrapper['target']) : wrapper;
    final title = _text(map, ['title', 'name']);
    if (recommendationTitleKey(title).isEmpty) continue;
    final rawType = _text(map, ['type', 'subtype']).toLowerCase();
    final typeText =
        (rawType.isEmpty ? _text(wrapper, ['target_type']) : rawType)
            .toLowerCase();
    if ([
      'book',
      'music',
      'person',
      'celebrity',
      'collection',
    ].contains(typeText)) {
      continue;
    }
    final labels = map['labels'];
    final moreUrl = _text(map, ['more_url']).toLowerCase();
    final tv =
        RegExp(r'tv|series|电视剧|剧集|劇集|电视').hasMatch(typeText) ||
        ['true', '1'].contains(map['is_tv']?.toString().toLowerCase()) ||
        moreUrl.contains('is_tv=1') ||
        moreUrl.contains("is_tv:'1'") ||
        moreUrl.contains('is_tv%3a%271%27') ||
        _number(map['episode'] ?? map['episodes_count']) > 0 ||
        RegExp(r'剧集|电视剧|電視劇')
            .hasMatch(_text(map, ['card_subtitle', 'sub_title'])) ||
        (labels is List &&
            labels.any(
              (v) => RegExp(r'tv|series|剧集|电视剧|劇集').hasMatch(
                v is String ? v : _text(_map(v), ['text', 'name', 'title']),
              ),
            ));
    final poster = _text(map, ['img', 'cover_url', 'cover']);
    final pic = _text(_map(map['pic']), ['large', 'normal', 'url']);
    result.add(
      _Subject(
        _text(map, ['id']),
        title,
        tv ? TmdbMediaType.tv : TmdbMediaType.movie,
        _year(
          _text(map, ['year', 'release_year', 'sub_title', 'card_subtitle']),
        ),
        (poster.isEmpty ? pic : poster).replaceAll(
          's_ratio_poster',
          'm_ratio_poster',
        ),
        _rating(map),
      ),
    );
  }
  return result;
}
