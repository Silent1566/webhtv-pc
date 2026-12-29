/// 首页的**会话级**推荐状态：只要应用没退出，用户切走再回来看到的必须是同一份
/// 已就绪内容。
///
/// 为什么不能留在 `HomePage.State` 里：外壳每次切页都会替换页面子树
/// （`ui/app_motion.dart` 的 `KeyedSubtree`），页面 State 随之销毁。原先「已加载
/// 12 张 + 已通过高清资格 + 已选到第 8 张」只活在 State 里，返回首页就得从零
/// 重新取数、重新解码、重新攒列表——用户看到的就是「又要等一遍」。
///
/// 分工：本模块拥有**数据**（推荐、热门、播出时间、元数据、图片资格、列表顺序、
/// 当前作品、在途任务）；`HomePage` 只负责画和跳转。页面销毁不取消这里的任务，
/// 结果照常写回，返回时直接投影即可。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueNotifier, listEquals;
import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'dart:typed_data';

import '../core/ai_content/recommendation.dart' as ai_rec;
import '../core/detail_recommendation.dart';
import '../core/home_hero_ranking.dart';
import '../core/home_recommendation_signal.dart';
import '../core/watched_recommendation.dart';
import '../core/following.dart';
import '../core/following_calendar.dart';
import '../core/home_feed.dart';
import '../core/home_hot.dart';
import '../core/image_headers.dart';
import '../core/live_site_keywords.dart';
import '../core/meta_pipeline.dart';
import '../core/meta_source.dart';
import '../core/protocol.dart' show HeaderRule;
import '../core/push_parser.dart';
import '../core/skip_segments.dart';
import '../core/tmdb_config.dart' show tmdbDefaultBackdropSize, tmdbImageBaseOf;
import '../core/tmdb_identity.dart';
import '../core/tmdb_route.dart';
import '../services/home_art_service.dart';
import '../services/home_hero_poster_prewarmer.dart';
import '../services/home_hero_prewarm_store.dart';
import '../services/outbound_proxy.dart';
import '../services/home_hero_startup_cache.dart';
import '../services/startup_interaction_trace.dart';
import '../services/viewing_report_metadata.dart';
import '../services/recommendation_feedback_store.dart';
import '../services/recommendation_watch_store.dart';
import '../services/search_suggest_service.dart';
import '../services/storage.dart';
import '../ui/home_hero_image_probe.dart';
import '../ui/home_hero_startup_image.dart';
import 'app_state.dart';
import 'tmdb_home_recommendation_state.dart';
import '../core/tmdb_home_recommendation.dart';
import 'detail_recommendation_state.dart';
import '../ui/following_air_data.dart';

/// hero 的容量上限（与 `core/home_feed.dart` 的 `_heroMax` 同一个数）。
const int heroMax = 12;

/// 推荐种子只取最近 4 条。
///
/// 不是「越多越准」：种子越多，缓存键变化越频繁（看一集就换键），而首页每次启动
/// 都换键等于每次启动都重新打网络——详情页那套 7 天缓存就白设了。
const int _seedLimit = 4;

/// 每条推荐行参与元数据解析的条数（= hero 的推荐预算 3）。
const int _heroRecommendBudgetForMeta = 3;

/// 追剧卡片元数据的整轮上限。
const Duration _followingMetaTimeout = Duration(seconds: 20);

/// 会话里「元数据/热门多久算旧」：只影响**再次进入**时是否后台复核，不清空内容。
const Duration _revalidateAfter = Duration(hours: 6);

/// 上次后台复核失败后的最小重试间隔：避免每次切页都打一轮注定失败的请求。
const Duration _retryAfterFailure = Duration(minutes: 1);

/// 页面一帧要画的东西：都在这里算好，页面只做布局。
class HomeProjection {
  const HomeProjection({
    required this.rails,
    required this.hot,
    required this.heroItems,
    required this.candidates,
    required this.hasRails,
    required this.scanRunning,
    required this.reserveHeroSlot,
  });

  final List<HomeRail> rails;
  final List<HomeRail> hot;
  final List<HomeItem> heroItems;
  final List<HomeItem> candidates;
  final bool hasRails;
  final bool scanRunning;
  final bool reserveHeroSlot;
}

class HomeHeroSession extends ChangeNotifier {
  HomeHeroSession(this._state, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  final AppState _state;
  TmdbHomeRecommendationState? _homeTmdb;
  TmdbHomeRecommendationState get tmdbHome => _homeTmdb ??=
      TmdbHomeRecommendationState(
          provider: _state.tmdbHomeRecommendations,
          account: _state.tmdbAccount,
          // 只看用户设置里的 TMDB 配置：注入型测试若替换了 service，
          // 也必须一并覆盖 `tmdbConfig`，否则会误判成已配置而发起请求。
          config: () => _state.tmdbConfig,
          blockedTitles: () => _recommendationFeedback.blockedTitles,
          isWatched: (entry) =>
              watched.contains(RecommendationWork.fromEntry(entry)),
          clock: _clock,
          history: () => _state.homeTmdbRecommendationSeeds,
          diagnostic: (message) => _state.log.info(message, scope: 'home-tmdb'),
        )
        ..setActive(_attached && _pageVisible)
        ..addListener(_onHomeTmdbChanged);

  void _onHomeTmdbChanged() {
    if (!_disposed) notifyListeners();
  }

  AppState get state => _state;

  /// 当前轮播作品：视图按下标读，恢复时按作品 key 找回来。
  final ValueNotifier<int> heroIndex = ValueNotifier(0);
  List<String> _heroKeys = const [];

  final _heroStartupClock = Stopwatch()..start();
  bool _firstHeroAvailableLogged = false;
  bool _firstLocalFrameLogged = false;
  String? _startupDecodeHint;
  Uint8List? _startupDecodeBytes;

  /// 仅在匹配的在追首条校验通知内有效；不作为展示或播放依据。
  String? get startupDecodeHint => _startupDecodeHint;
  Uint8List? get startupDecodeBytes => _startupDecodeBytes;

  bool get needsLocalFrameTrace => !_firstLocalFrameLogged;

  void recordFirstLocalFrame(String line) {
    if (_disposed || !_attached || !_pageVisible || _firstLocalFrameLogged) {
      return;
    }
    _firstLocalFrameLogged = true;
    _state.log.info(line, scope: 'home-carousel');
  }

  HomeHeroImageLoader? _loader;
  late final HomeHeroImageProbe _heroProbe = HomeHeroImageProbe(
    loader: _loader,
  );
  late final HomeHeroStartupCache _startupCache = HomeHeroStartupCache(
    directory: Directory(_state.paths.cacheDir),
  );
  final _startupEncoder = HomeHeroStartupImageEncoder();
  late final HomeHeroPosterPrewarmer _posterPrewarmer = HomeHeroPosterPrewarmer(
    createClient: () => createOutboundHttpClient(_state.outboundProxy),
  );
  List<CachedHomeHero> _startupSnapshots = const [];

  /// 同一命名空间下最多 12 条的**完整**图片副本：热返回时即使 Flutter 的图片缓存
  /// 把位图淘汰了，也能从磁盘直接恢复，不必再走一趟网络。
  late final HomeHeroStartupCache _sessionCache = HomeHeroStartupCache.session(
    directory: Directory(_state.paths.cacheDir),
  );
  Map<String, CachedHomeHero> _sessionByBinding = const {};
  Map<String, CachedHomeHero> _activePrewarmImages = const {};
  String _sessionSaveKey = '';
  late final HomeHeroPrewarmStore _prewarmStore = HomeHeroPrewarmStore(
    directory: Directory(_state.paths.cacheDir),
    clock: _clock,
  );
  List<PrewarmedHomeHeroEntry> _prewarmEntries = const [];
  String _prewarmSaveKey = '';
  List<ai_rec.RecommendationCard> _aiRecommendations = const [];
  bool _aiCacheLoading = false;
  String _aiCacheKey = '';
  bool _listeningSignals = false;
  Map<String, HomeRecommendationOrigin> _heroOriginsByKey = const {};
  String _profileCacheKey = '';
  final _profileDetails = <TmdbIdentity, Map<String, Object?>?>{};
  HomeUserPreferenceProfile _cachedProfile = HomeUserPreferenceProfile.empty;

  /// 查询首页大推荐位某条作品的原始来源（用于点击/播放来源归因）。
  HomeRecommendationOrigin? heroOriginFor(String key) => _heroOriginsByKey[key];

  /// 当前投影使用的用户偏好画像快照。
  HomeUserPreferenceProfile get currentPreferenceProfile => _cachedProfile;

  /// 同步首页 AI 推荐行的结果进入大推荐候选池（不发起额外付费请求）。
  void updateAiRecommendations(List<ai_rec.RecommendationCard> cards) {
    if (_disposed) return;
    final next = List<ai_rec.RecommendationCard>.unmodifiable(cards);
    if (_sameAiCards(_aiRecommendations, next)) return;
    _aiRecommendations = next;
    _ensureRecommendationMeta();
    notifyListeners();
  }

  static bool _sameAiCards(
    List<ai_rec.RecommendationCard> a,
    List<ai_rec.RecommendationCard> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].title != b[i].title ||
          a[i].tmdbId != b[i].tmdbId ||
          a[i].mediaType != b[i].mediaType ||
          a[i].posterUrl != b[i].posterUrl) {
        return false;
      }
    }
    return true;
  }

  /// 本次挂载是否优先用磁盘副本：只有「已经在看这一页」的返回才这么选，第一次
  /// 进入仍走网络（第一帧不该被一串磁盘解码拖住）。
  bool _preferLocalArt = false;

  /// 只有**后台**刷新才推迟「正在读的这一张」的文案；用户自己从详情页回来时，
  /// 他要的就是更新后的信息，不能被这条保护挡住。
  bool _deferReadingText = false;
  String _startupScope = '';
  int _startupRestoreGeneration = 0;
  bool _startupRestorePending = false;
  bool _startupRestoreRetry = false;
  String _startupSaveKey = '';
  final Set<String> _failedStartupKeys = {};
  final Map<String, HomeItem> _lastDisplayedHeroes = {};
  bool _reserveHeroSlot = true;
  String _heroScanKey = '';
  String _heroScanScope = '';
  final Map<String, String> _candidateSignatures = {};
  List<HomeItem> _heroCandidates = const [];
  int _heroScanGeneration = 0;
  final Set<String> _heroInspected = {};
  final Map<String, HomeMeta> _heroCandidateMeta = {};
  final Map<String, String> _heroQualified = {};
  final List<String> _heroAcceptedOrder = [];
  bool _heroScanRunning = false;
  final Map<String, Future<TmdbItem?>> _heroMatches = {};
  final Map<String, Future<void>> _railMetaPending = {};

  late final _recommendationFeedback =
      _state.recommendationDependencies.feedback;

  /// 已到达的推荐：行 → 条目。空表示还没到（或失败后永远不来）。
  final Map<RecommendationRow, List<RecommendationEntry>> _recommendations = {};
  final _recommendationOffsets = <RecommendationRow, int>{};
  final _recommendationRefills = <RecommendationRow, int>{};
  final _recommendationErrors = <RecommendationRow, Object>{};
  final _recommendationEndReasons = <RecommendationRow, String>{};
  final _paginationDecisions = <String, String>{};
  final _paginationTriggers = <HomeRailKind, String>{};
  int _paginationRequest = 0;
  List<RecommendationWork> _observedWatched = const [];

  /// 按 TMDB 身份取回的高清图：HomeItem.key → 图。空表示还没到。
  final Map<String, HomeMeta> _art = {};
  String _recommendationMetaKey = '';
  int _recommendationMetaGeneration = 0;
  final Map<String, HomeMeta> _followingMeta = {};
  String _followingMetaKey = '';
  int _followingMetaGeneration = 0;
  final Map<String, HomeMeta> _resumeMeta = {};
  String _resumeMetaKey = '';
  int _resumeMetaGeneration = 0;

  /// 热门榜单：类目 → 条目（360kan，搜索页同一份数据）。
  final Map<HotRankCategory, List<SearchSuggestItem>> _hot = {};

  bool _attached = false;
  bool _pageVisible = true;
  bool _listeningFeedback = false;
  bool _recommendationsStarted = false;
  String _contextKey = '';
  String _imageRouteKey = '';
  String _recommendationRequestKey = '';
  int _recommendationGeneration = 0;
  DateTime? _recommendationFinishedAt;
  DateTime? _recommendationRetryAt;
  void Function()? _releaseRecommendation;
  DateTime? _hotFinishedAt;
  DateTime? _hotRetryAt;
  bool _backgroundScheduled = false;
  bool _entered = false;
  bool _hotStarted = false;
  bool _airStarted = false;
  bool _disposed = false;
  DateTime? _metaCheckedAt;

  /// 追剧的播出时间（TMDB，6h 缓存）：用来判断「近 48 小时有没有更新」。
  FollowingAirData? _air;
  List<FollowingAirTime> _airTimes = const [];

  List<ConfigRecord>? _liveKeysConfigs;
  List<String> _liveKeysKeywords = const [];
  Set<String> _liveSiteKeysCache = const {};

  /// 注入给影像检查的图片加载器。会话只有一份检查器，所以只认第一次注入的那个：
  /// 生产为 null（走真实解码），测试用的是确定性图像结果。
  void attachImageLoader(HomeHeroImageLoader? loader) => _loader = loader;

  /// 页面挂上来了：可以花钱解码、可以写盘。
  void attach() {
    _attached = true;
    _pageVisible = true;
    _homeTmdb?.setActive(true);
    _entered = true;
    // 已有资格图说明这是「返回首页」，可以直接吃磁盘副本。
    _preferLocalArt = _heroAcceptedOrder.isNotEmpty;
  }

  /// 页面解绑不取消取数/资格检查，返回时继续订阅同一批次。
  void detach() {
    _attached = false;
    _homeTmdb?.setActive(false);
    _preferLocalArt = false;
    if (_startupRestorePending) {
      _startupRestoreGeneration++;
      _startupRestorePending = false;
      _startupRestoreRetry = true;
    }
    // 页面走了就没人等这两件事：编码与在途检查的超时定时器必须撤销。
    // 没跑完的检查**不标记为已检查**，返回时重新排一次（结果本来也没人收到）。
    _heroScanGeneration++;
    _heroScanRunning = false;
    _heroProbe.clear();
    _startupEncoder.clear();
    _posterPrewarmer.clear();
    _startupSaveKey = '';
    _sessionSaveKey = '';
    _prewarmSaveKey = '';
    // 推荐请求没人等了：撤销这一次，下次挂载按缓存重来。豆颛 750ms 限速定时器
    // 挂在租约上，留着它会活过页面（也与「最后一个租约释放就关掉 provider」同一纪律）。
    if (_recommendationsStarted) {
      _recommendationGeneration++;
      _resetRecommendationPaging();
      _recommendationFinishedAt = null;
      _recommendationsStarted = false;
    }
    _releaseRecommendation?.call();
    _releaseRecommendation = null;
  }

  bool get scanRunning => _heroScanRunning;
  bool get reserveHeroSlot => _reserveHeroSlot;

  /// Pauses image probes and metadata commits while Home is under a modal route.
  void setPageVisible(bool visible) {
    if (_disposed || visible == _pageVisible) return;
    _pageVisible = visible;
    _homeTmdb?.setActive(_attached && visible);
    if (!visible) {
      _heroScanGeneration++;
      _heroScanRunning = false;
      _heroProbe.clear();
      _startupEncoder.clear();
      _posterPrewarmer.clear();
      _startupSaveKey = '';
      _sessionSaveKey = '';
      _prewarmSaveKey = '';
      _railMetaPending.clear();
      _heroMatches.clear();
      _resumeMetaKey = '';
      _followingMetaKey = '';
      _recommendationMetaKey = '';
      _resumeMetaGeneration++;
      _followingMetaGeneration++;
      _recommendationMetaGeneration++;
      return;
    }
    if (!_attached) return;
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !_attached || !_pageVisible) return;
      notifyListeners();
      startBackgroundLoads();
    });
  }

  /// 某个榜单的原始条目（长按信息卡要按 key 找回排名来源）。
  List<SearchSuggestItem>? hotRows(HotRankCategory category) => _hot[category];

  /// 「不感兴趣」直接落到共享的反馈库；首页只是它的一个读者。
  RecommendationFeedbackStore get feedback => _recommendationFeedback;
  RecommendationWatchStore get watched =>
      _state.recommendationDependencies.watched;

  /// 一次写入只提交一次通知。
  void _commit(void Function() body) {
    body();
    if (_disposed) return;
    notifyListeners();
  }

  /// 首帧之后启动「推荐 / 热门 / 播出时间」三条链；重复进入不会重跑。
  void startBackgroundLoads() {
    // 没有页面就没有人在看这些结果：留到下一次挂载再取，避免没人收尾的限速定时器。
    if (_disposed || !_attached || !_pageVisible) return;
    if (!_listeningFeedback) {
      _listeningFeedback = true;
      _recommendationFeedback.addListener(_onFeedbackChanged);
      _observedWatched = watched.works;
      watched.addListener(_onWatchedChanged);
    }
    if (!_listeningSignals) {
      _listeningSignals = true;
      final signals = _state.homeRecommendationSignals;
      signals.addListener(_onSignalsChanged);
      if (signals.signals.isNotEmpty) {
        _profileCacheKey = '';
        notifyListeners();
      }
    }
    // 只在 TMDB 真正配置好时启动：未配置时建状态也没用，
    // 反而会在测试拆除后留下请求超时定时器。
    if (_state.tmdbConfig.isReady) {
      unawaited(tmdbHome.refresh());
    }
    unawaited(_loadCachedAiRecommendations());
    unawaited(_loadRecommendations());
    unawaited(_loadHot());
    unawaited(_loadAir());
  }

  void _onFeedbackChanged() {
    if (_disposed) return;
    _homeTmdb?.filtersChanged();
    notifyListeners();
  }

  void _onSignalsChanged() {
    if (_disposed) return;
    _profileCacheKey = '';
    notifyListeners();
  }

  /// 只读本机已有的 AI 推荐缓存（零联网、零 token 消耗），供大推荐位第一时间参与加权。
  Future<void> _loadCachedAiRecommendations() async {
    if (_disposed || _aiCacheLoading || !_state.aiReady) return;
    final history = _state.recentHistory(limit: 24);
    final request = ai_rec.RecommendationRequest(
      source: ai_rec.RecommendationSource.history,
      siteKey: _state.selectedSite?.key ?? '',
      contexts: [
        for (final row in history)
          ai_rec.WatchContextItem(
            title: row.vodName,
            mediaType: row.mediaType == 'movie'
                ? ai_rec.RecommendationMediaType.movie
                : ai_rec.RecommendationMediaType.tv,
            year: int.tryParse(row.vodYear),
            lastWatchedAtMs: row.updatedAt,
            sourceLabel: row.siteKey,
          ),
      ],
    );
    final cacheKey = jsonEncode([
      _contextKey,
      _state.aiConfig.model,
      history.length,
      history.isEmpty ? 0 : history.first.updatedAt,
    ]);
    if (cacheKey == _aiCacheKey) return;
    _aiCacheKey = cacheKey;
    _aiCacheLoading = true;
    try {
      final lookup = await _state.aiIntegration.recommendation.loadCached(
        request: request,
      );
      if (_disposed || cacheKey != _aiCacheKey) return;
      if (lookup.hasItems) {
        updateAiRecommendations(lookup.cards);
      }
    } catch (_) {
      // AI 缓存读取失败不影响大推荐位主流程。
    } finally {
      _aiCacheLoading = false;
    }
  }

  void _onWatchedChanged() {
    if (_disposed) return;
    _homeTmdb?.filtersChanged();
    final marks = watched.works;
    for (final row in _recommendationOffsets.keys) {
      final candidates = _recommendations[row] ?? const <RecommendationEntry>[];
      final before = _unwatchedCount(candidates, _observedWatched);
      final after = _unwatchedCount(candidates, marks);
      final target = _recommendationRefills[row] ?? 0;
      if (after < before && before > target) {
        _recommendationRefills[row] = before;
      } else if (after >= target) {
        _recommendationRefills.remove(row);
      }
    }
    _observedWatched = marks;
    if (_attached && _recommendationRefills.isNotEmpty) {
      _scheduleBackgroundLoads();
    }
    notifyListeners();
  }

  int _unwatchedCount(
    List<RecommendationEntry> entries,
    List<RecommendationWork> marks,
  ) => marks.isEmpty
      ? entries.length
      : entries.where((entry) {
          final work = RecommendationWork.fromEntry(entry);
          return !marks.any(work.matches);
        }).length;

  void _paginationLog(String message) =>
      _state.log.info(message, scope: 'home-pagination');

  void _paginationDecision(String key, String state, String message) {
    if (_paginationDecisions[key] == state) return;
    _paginationDecisions[key] = state;
    _paginationLog(message);
  }

  void recordRailPagination(HomeRailKind kind, String message) {
    final trigger = RegExp(r'trigger=([a-z_]+)').firstMatch(message)?.group(1);
    final gesture = RegExp(r'gesture=([0-9]+)').firstMatch(message)?.group(1);
    if (message.startsWith('event=ui_trigger')) {
      _paginationTriggers[kind] = 'trigger=$trigger gesture=$gesture';
    }
    final provider = switch (kind) {
      HomeRailKind.recommendTmdb => 'tmdb',
      HomeRailKind.recommendDouban => 'douban',
      HomeRailKind.hotTv => 'hot_series',
      HomeRailKind.hotMovie => 'hot_movie',
      HomeRailKind.hotVariety => 'hot_variety',
      _ => kind.name,
    };
    _paginationLog(
      'provider=$provider generation=$_recommendationGeneration $message',
    );
  }

  String get recommendationPagingKey => _recommendationRequestKey;
  bool get recommendationLoading => _recommendationsStarted;
  bool recommendationHasMore(RecommendationRow row) =>
      row == RecommendationRow.tmdb
      ? tmdbHome.row(tmdbHome.recommendationKind).hasMore
      : _recommendationOffsets.containsKey(row);
  Object? recommendationError(RecommendationRow row) =>
      row == RecommendationRow.tmdb
      ? tmdbHome.row(tmdbHome.recommendationKind).error
      : _recommendationErrors[row];

  Future<void> loadMoreRecommendations(RecommendationRow row) async {
    if (row == RecommendationRow.tmdb) {
      if (_disposed || !_attached) {
        return;
      }
      await tmdbHome.loadMore(tmdbHome.recommendationKind);
      return;
    }
    if (_disposed ||
        !_attached ||
        _recommendationsStarted ||
        !_recommendationOffsets.containsKey(row)) {
      final reason = _disposed
          ? 'disposed'
          : !_attached
          ? 'detached'
          : _recommendationsStarted
          ? 'loading'
          : _recommendationEndReasons.containsKey(row)
          ? 'terminal'
          : 'no_cursor';
      _paginationDecision(
        'more-${row.name}',
        '$_recommendationGeneration-$reason',
        'event=request_suppressed provider=${row.name} reason=$reason sourceReason=${_recommendationEndReasons[row] ?? 'unknown'} generation=$_recommendationGeneration',
      );
      return;
    }
    await _loadRecommendations(more: row);
  }

  void _resetRecommendationPaging() {
    _releaseRecommendation?.call();
    _releaseRecommendation = null;
    _recommendationOffsets.clear();
    _recommendationRefills.clear();
    _recommendationErrors.clear();
    _recommendationEndReasons.clear();
  }

  /// 详情/播放返回后：已解析的字段可能变了，重算一次（不清空已完成的高清资格）。
  void invalidateMetadata() {
    if (_disposed) return;
    // 主动失效（详情/播放返回）优先于阅读保护：文案立即采用新结果。
    _deferReadingText = false;
    _commit(() {
      _heroScanKey = '';
      _candidateSignatures.clear();
      _heroScanGeneration++;
      _heroScanRunning = false;
      _heroProbe.clear();
      _heroMatches.clear();
      _railMetaPending.clear();
      _resumeMetaKey = '';
      _resumeMetaGeneration++;
      _resumeMeta.clear();
      _followingMetaKey = '';
      _followingMetaGeneration++;
      _followingMeta.clear();
      _art.clear();
      _recommendationMetaKey = '';
      _recommendationMetaGeneration++;
      _deferReadingText = false;
    });
    _ensureRecommendationMeta();
  }

  /// 视图报告「这张图真的画不出来」：撤掉资格并由后续候选补位。
  void onHeroImageError(HomeItem item) {
    if (_disposed) return;
    final url = item.backdrop;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      if (_lastDisplayedHeroes[item.key]?.backdrop != url) return;
      _commit(() {
        _heroQualified.remove(item.key);
        _heroAcceptedOrder.remove(item.key);
        _failedStartupKeys.add(item.key);
        _lastDisplayedHeroes.remove(item.key);
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ── 取数 ────────────────────────────────────────────────────────────────

  Future<void> _loadAir() async {
    if (_airStarted || _disposed) return;
    _airStarted = true;
    final items = _state.followings;
    if (items.isEmpty) return;
    final scope = _contextKey;
    final air = FollowingAirData(state: _state);
    _air = air;
    air.addListener(_onAirChanged);
    try {
      await air.refresh(items, includeNetworks: false);
    } catch (_) {
      // 播出时间拿不到就退化成「全部保留」，绝不因为查不到时间而藏掉轨道。
    }
    if (!_disposed && scope == _contextKey) _onAirChanged();
  }

  void _onAirChanged() {
    if (_disposed) return;
    _commit(() => _airTimes = _air?.airTimes ?? const []);
  }

  /// 按「最近 4 条历史」取一次个性推荐（TMDB + 豆瓣，串行）。
  ///
  /// 种子组是**确定性**的（最近 N 条，按 updatedAt 降序）：只要用户没再看新的一集，
  /// 推导出的缓存键就不变，第二次启动命中磁盘缓存、一条请求都不发。
  Future<void> _loadRecommendations({RecommendationRow? more}) async {
    if (_disposed) return;
    final seeds = [
      for (final row in _state.recentHistory(limit: _seedLimit, sourceKey: ''))
        _state.recommendationSeedForHistory(row),
    ].where((seed) => seed.title.trim().isNotEmpty && !seed.isAudio).toList();
    final blocked = _recommendationFeedback.blockedTitles.toList()..sort();
    final key = jsonEncode([
      _contextKey,
      for (final seed in seeds)
        [
          seed.title,
          seed.year,
          seed.tmdbId,
          seed.mediaType?.name,
          seed.isAudio,
          seed.isShortDrama,
        ],
      blocked,
    ]);
    if (key != _recommendationRequestKey) {
      more = null;
      _recommendationRequestKey = key;
      _recommendationGeneration++;
      _resetRecommendationPaging();
      _recommendationsStarted = false;
      _recommendationFinishedAt = null;
      _recommendationRetryAt = null;
    }
    final now = _clock();
    final refillOnly = more == null && _recommendationRefills.isNotEmpty;
    final append = more != null || refillOnly;
    if (_recommendationsStarted ||
        (!append &&
            ((_recommendationRetryAt?.isAfter(now) ?? false) ||
                (_recommendationFinishedAt != null &&
                    now.difference(_recommendationFinishedAt!) <
                        _revalidateAfter)))) {
      final reason = _recommendationsStarted
          ? 'loading'
          : (_recommendationRetryAt?.isAfter(now) ?? false)
          ? 'retry_backoff'
          : 'session_cache_ttl';
      _paginationDecision(
        'personal-background',
        '$_recommendationGeneration-$reason',
        'event=request_suppressed provider=personal reason=$reason generation=$_recommendationGeneration',
      );
      return;
    }
    if (seeds.isEmpty) {
      _paginationDecision(
        'no-seeds',
        '$_recommendationGeneration',
        'event=request_suppressed provider=personal reason=no_eligible_seeds',
      );
      _recommendationFinishedAt = now;
      return;
    }
    _recommendationsStarted = true;
    if (!append) _recommendationOffsets.clear();
    final generation = ++_recommendationGeneration;
    bool current() => !_disposed && generation == _recommendationGeneration;
    final request = RecommendationRequest(
      current: seeds.first,
      history: seeds.skip(1).toList(),
      blockedTitles: blocked.toSet(),
    );
    final dependencies = _state.recommendationDependencies;
    // Keep the provider snapshot leased while its row cursors are usable.
    final loaders = _releaseRecommendation == null
        ? dependencies.acquire()
        : dependencies.loaders;
    _releaseRecommendation ??= dependencies.release;
    var failed = false;
    notifyListeners();
    try {
      for (final row in [RecommendationRow.douban]) {
        if (!current()) return;
        final loader = loaders[row];
        if (more != null && more != row) continue;
        final offset = append ? _recommendationOffsets[row] : 0;
        if (loader == null ||
            offset == null ||
            (refillOnly && !_recommendationRefills.containsKey(row))) {
          continue;
        }
        final previous = append
            ? _recommendations[row] ?? const <RecommendationEntry>[]
            : const <RecommendationEntry>[];
        _recommendationErrors.remove(row);
        final requestId = ++_paginationRequest;
        final elapsed = Stopwatch()..start();
        final railKind = row == RecommendationRow.tmdb
            ? HomeRailKind.recommendTmdb
            : HomeRailKind.recommendDouban;
        final trigger = more != null
            ? _paginationTriggers[railKind] ?? 'trigger=manual'
            : refillOnly
            ? 'trigger=watched_refill'
            : 'trigger=initial';
        final prefix =
            'provider=${row.name} request=$requestId generation=$generation';
        var addedCount = 0;
        _paginationLog(
          'event=request_start $prefix $trigger offset=$offset pageSize=${request.pageSize} mode=${append
              ? refillOnly
                    ? "refill"
                    : "more"
              : "initial"}',
        );
        final rowRequest = RecommendationRequest(
          current: request.current,
          history: request.history,
          blockedTitles: request.blockedTitles,
          pageSize: request.pageSize,
          diagnostic: (message) => _paginationLog(
            '$prefix elapsedMs=${elapsed.elapsedMilliseconds} $message',
          ),
        );
        try {
          var result = const RecommendationPage();
          var pageOffset = offset;
          for (var batch = 0; batch < 8; batch++) {
            result = await loadUnwatchedRecommendationPage(
              loader: loader,
              request: rowRequest.atOffset(pageOffset),
              watched: watched,
              isCurrent: current,
              onPage: (offset, page) => _paginationLog(
                'event=page_result $prefix offset=$offset rawCount=${page.items.length} nextOffset=${page.nextOffset} hasMore=${page.hasMore} reason=${page.endReason} retryable=${page.retryable} poolCount=${page.poolCount ?? 'unknown'} elapsedMs=${elapsed.elapsedMilliseconds} discarded=${!current()} upstreamLimit=unknown',
              ),
              visibleTarget: refillOnly
                  ? () {
                      final target = _recommendationRefills[row] ?? 0;
                      final stillVisible = _unwatchedCount(
                        previous,
                        watched.works,
                      );
                      return target > stillVisible ? target - stillVisible : 0;
                    }
                  : null,
            );
            if (!current()) return;
            if (append ||
                result.items.isNotEmpty ||
                !result.hasMore ||
                result.nextOffset <= pageOffset) {
              break;
            }
            pageOffset = result.nextOffset;
          }
          if (!current()) return;
          _recommendationEndReasons[row] = result.endReason;
          if (result.retryable) {
            _recommendationErrors[row] = StateError('provider_retryable');
          }
          if (result.retryable && result.items.isEmpty) {
            _recommendationOffsets[row] = offset;
          } else if (result.hasMore && result.nextOffset > offset) {
            _recommendationOffsets[row] = result.nextOffset;
          } else {
            _recommendationOffsets.remove(row);
          }
          if (result.items.isNotEmpty) {
            final keys = previous
                .map((entry) => recommendationRowKey(row, entry))
                .toSet();
            _commit(
              () => _recommendations[row] = [
                ...previous,
                for (final entry in result.items)
                  if (keys.add(recommendationRowKey(row, entry))) entry,
              ],
            );
            addedCount = (_recommendations[row]?.length ?? 0) - previous.length;
            _ensureRecommendationMeta();
          }
          final candidates =
              _recommendations[row] ?? const <RecommendationEntry>[];
          final eligible = candidates
              .where(
                (entry) =>
                    !blocked.contains(
                      recommendationTitleKey(entry.item.title),
                    ) &&
                    !watched.contains(RecommendationWork.fromEntry(entry)),
              )
              .length;
          _paginationLog(
            'event=page_applied $prefix offset=$offset nextOffset=${_recommendationOffsets[row] ?? result.nextOffset} rawCount=${result.items.length} added=$addedCount eligibleCount=$eligible filteredCount=${candidates.length - eligible} hasMore=${_recommendationOffsets.containsKey(row)} reason=${result.endReason} retryable=${result.retryable} elapsedMs=${elapsed.elapsedMilliseconds} upstreamLimit=unknown',
          );
        } catch (error) {
          _paginationLog(
            'event=request_error $prefix reason=${current() ? "retryable_error" : "stale_discarded"} errorType=${error.runtimeType} elapsedMs=${elapsed.elapsedMilliseconds} upstreamLimit=unknown',
          );
          if (!current()) return;
          _recommendationErrors[row] = error;
          failed = true;
        } finally {
          if (refillOnly && current()) _recommendationRefills.remove(row);
        }
      }
    } finally {
      if (current()) {
        _recommendationsStarted = false;
        if (_recommendationOffsets.isEmpty) {
          _releaseRecommendation?.call();
          _releaseRecommendation = null;
        }
        _recommendationRefills.removeWhere(
          (row, _) => !_recommendationOffsets.containsKey(row),
        );
        if (!append) {
          _recommendationFinishedAt = failed ? null : _clock();
          _recommendationRetryAt = failed
              ? _clock().add(_retryAfterFailure)
              : null;
        }
        if (_attached && _recommendationRefills.isNotEmpty) {
          _scheduleBackgroundLoads();
        }
        notifyListeners();
      }
    }
  }

  /// 直播站的 site key 集合（见 `core/live_site_keywords.dart`）。
  ///
  /// 缓存是必须的：`ConfigRecord.config` 会把整份配置 JSON（最大的那份 300 KB
  /// 以上）解一遍，而首页每次重建都会走这里。配置列表与关键词不变时直接复用。
  Set<String> _liveSiteKeys() {
    final configs = _state.configs;
    final keywords = _state.liveSiteKeywords;
    if (identical(configs, _liveKeysConfigs) &&
        listEquals(keywords, _liveKeysKeywords)) {
      return _liveSiteKeysCache;
    }
    final keys = liveSiteKeysFor(
      sourceNames: [for (final source in _state.liveSources) source.name],
      siteNames: {
        for (final record in configs)
          for (final site in record.config?.sites ?? const [])
            site.key: site.name,
      },
      keywords: keywords,
    );
    _liveKeysConfigs = configs;
    _liveKeysKeywords = keywords;
    _liveSiteKeysCache = keys;
    return keys;
  }

  /// 热门榜单：电影 / 剧集 / 综艺（与搜索页同一份数据与缓存）。
  Future<void> _loadHot() async {
    final now = _clock();
    if (_hotStarted ||
        _disposed ||
        (_hotRetryAt?.isAfter(now) ?? false) ||
        (_hotFinishedAt != null &&
            now.difference(_hotFinishedAt!) < _revalidateAfter)) {
      final reason = _disposed
          ? 'disposed'
          : _hotStarted
          ? 'loading'
          : (_hotRetryAt?.isAfter(now) ?? false)
          ? 'retry_backoff'
          : 'session_cache_ttl';
      _paginationDecision(
        'hot-background',
        '$_contextKey-$reason',
        'event=request_suppressed provider=hot reason=$reason',
      );
      return;
    }
    _hotStarted = true;
    final scope = _contextKey;
    final results = <HotRankCategory, List<SearchSuggestItem>>{};
    var failed = false;
    try {
      // 三个榜单有各自的缓存和请求；并发取完再统一投影，首轮轮播仍按三榜交替补位。
      await Future.wait(HotRankCategory.values.map((category) async {
        if (_disposed || scope != _contextKey) return;
        try {
          final request = ++_paginationRequest;
          final elapsed = Stopwatch()..start();
          _paginationLog(
            'event=request_start provider=hot_${category.name} request=$request mode=single_snapshot',
          );
          final items = await _state.homeHotRank(category);
          if (_disposed || scope != _contextKey) {
            _paginationLog(
              'event=hot_result provider=hot_${category.name} request=$request rawCount=${items.length} reason=stale_discarded discarded=true',
            );
            return;
          }
          final outcome =
              _state.searchSuggestService.hotOutcome(category) ?? 'unknown';
          if ([
            'fetch_failed',
            'unknown_response',
            'closed',
            'stale_cache',
          ].contains(outcome)) {
            failed = true;
          }
          _paginationLog(
            'event=hot_result provider=hot_${category.name} request=$request rawCount=${items.length} poolCount=${items.length} pagination=not_available reason=$outcome elapsedMs=${elapsed.elapsedMilliseconds} discarded=${_disposed || scope != _contextKey} mode=single_snapshot upstreamLimit=unknown',
          );
          if (items.isNotEmpty) {
            results[category] = items;
          }
        } catch (error) {
          final discarded = _disposed || scope != _contextKey;
          _paginationLog(
            'event=request_error provider=hot_${category.name} reason=${discarded ? 'stale_discarded' : 'retryable_error'} errorType=${error.runtimeType} upstreamLimit=unknown',
          );
          if (discarded) return;
          failed = true;
        }
      }));
      if (_disposed || scope != _contextKey) return;
      if (results.isNotEmpty) {
        _commit(() => _hot.addAll(results));
      }
      _hotFinishedAt = failed ? null : _clock();
      _hotRetryAt = failed ? _clock().add(_retryAfterFailure) : null;
    } finally {
      if (scope == _contextKey) _hotStarted = false;
    }
  }

  // ── 元数据 ──────────────────────────────────────────────────────────────

  Future<TmdbItem?> _heroHistoryMatch(
    PlaybackHistory row,
    bool Function() current,
  ) {
    final key = jsonEncode([
      homeHistoryKey(row),
      row.tmdbId,
      row.mediaType,
      _state.tmdbConfigRevision,
      row.vodName,
      row.vodYear,
    ]);
    return _heroMatches.putIfAbsent(key, () async {
      if (row.siteKey == pushSiteKey) {
        return _state.pushMatchedItem(vodId: row.vodId, title: row.vodName);
      }
      return _state.historyTmdbItem(row, isCurrent: current);
    });
  }

  bool _hasResolvedMeta(HomeItem item) =>
      _heroCandidateMeta.containsKey(item.key) ||
      _resumeMeta.containsKey(item.key) ||
      _followingMeta.containsKey(item.key) ||
      _art.containsKey(item.key);

  Future<void> _loadHeroCandidateMeta(
    HomeItem item,
    bool Function() current,
  ) async {
    final pending = _railMetaPending[item.key];
    if (pending != null) await pending;
    if (_hasResolvedMeta(item) || !current()) return;
    final before = _withArt(item);
    final state = _state;
    final service = HomeMetaService(tmdb: state.tmdbService);
    final pipeline = state.metaPipeline;
    final external = state.externalMetaEnabled
        ? state.externalMetaService
        : null;
    final overrides = state.metaOverrides;
    Map<String, HomeMeta> resolved;
    if (item.history case final row?) {
      // The feed has a durable snapshot: enrich it via metadata providers without
      // starting a historical site runtime on the detail page's shared UI isolate.
      resolved = await service.resolveHistory(
        [row],
        pipeline: pipeline,
        match: (entry) => _heroHistoryMatch(entry, current),
        siteName: (entry) =>
            (state.configForSourceKey(entry.sourceKey) ?? state.effectiveConfig)
                ?.sites
                .where((site) => site.key == entry.siteKey)
                .firstOrNull
                ?.name ??
            '',
        external: external,
        pinned: (entry) => overrides.of(entry.vodId),
        revalidateKnownIdentity: state.database != null,
        scrapedEpisodeHistoryKeys: {homeHistoryKey(row)},
        isCurrent: current,
      );
    } else if (item.following case final row?) {
      // Following cards retain their stored data; Home enrichment stays source-free.
      resolved = await service.resolveFollowings(
        [row],
        pipeline: pipeline,
        match: state.followingTmdbItem,
        siteName: (entry) =>
            state.siteInActiveSource(entry.siteKey)?.name ?? '',
        external: external,
        pinned: (entry) => overrides.of(entry.vodId),
        timeout: _followingMetaTimeout,
        isCurrent: current,
      );
    } else if (item.entry case final entry?) {
      resolved = await service.resolveRecommendations(
        [entry],
        pipeline: pipeline,
        isCurrent: current,
      );
    } else {
      return;
    }
    if (!current()) return;
    _heroCandidateMeta.addAll(resolved);
    final after = _withArt(item);
    if (before.title != after.title ||
        before.poster != after.poster ||
        before.subtitle != after.subtitle ||
        before.overview != after.overview ||
        before.episodeLabel != after.episodeLabel ||
        !listEquals(before.tags, after.tags)) {
      notifyListeners();
    }
  }

  /// 输入身份/字段规则变化后重算；详情返回时也失效，不能永久记住首次缺图的结果。
  void _ensureResumeMeta(HomeFeed feed) {
    if (!_pageVisible) return;
    final rows = {
      for (final item in [
        ...feed.hero,
        for (final rail in feed.rails)
          for (final item in rail.items)
            if (item.history?.hasTmdbIdentity ?? false) item,
      ])
        if (item.history != null) item.key: item.history!,
    };
    final state = _state;
    final pipeline = state.metaPipeline;
    final enabled = state.externalMetaEnabled;
    final overrides = state.metaOverrides;
    final episodeHistoryKeys = {
      for (final hero in feed.hero)
        if (hero.kind == HomeItemKind.resume) hero.key,
    };
    final key = jsonEncode([
      identityHashCode(state),
      state.activeSourceKey,
      state.tmdbConfigRevision,
      pipeline.toJson(),
      enabled,
      episodeHistoryKeys.toList(),
      for (final entry in rows.entries)
        [
          entry.key,
          entry.value.tmdbId,
          entry.value.mediaType,
          entry.value.vodName,
          entry.value.vodPic,
          entry.value.vodYear,
          entry.value.episodeName,
          overrides.of(entry.value.vodId)?.key,
        ],
    ]);
    if (key == _resumeMetaKey) return;
    _resumeMetaKey = key;
    final generation = ++_resumeMetaGeneration;
    _resumeMeta.removeWhere((key, _) => !rows.containsKey(key));
    if (rows.isEmpty) return;
    final completed = Completer<void>();
    for (final key in rows.keys) {
      _railMetaPending[key] = completed.future;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() => !_disposed && generation == _resumeMetaGeneration;
      if (!current()) {
        if (!completed.isCompleted) completed.complete();
        return;
      }
      final resolved = await HomeMetaService(tmdb: state.tmdbService)
          .resolveHistory(
            rows.values,
            match: (row) async {
              if (row.siteKey == pushSiteKey) {
                return _heroHistoryMatch(row, current);
              }
              return _heroHistoryMatch(row, current);
            },
            siteName: (row) =>
                (state.configForSourceKey(row.sourceKey) ??
                        state.effectiveConfig)
                    ?.sites
                    .where((site) => site.key == row.siteKey)
                    .firstOrNull
                    ?.name ??
                '',
            pipeline: pipeline,
            external: enabled ? state.externalMetaService : null,
            pinned: (row) => overrides.of(row.vodId),
            revalidateKnownIdentity: state.database != null,
            scrapedEpisodeHistoryKeys: episodeHistoryKeys,
            isCurrent: current,
          );
      if (!completed.isCompleted) completed.complete();
      if (!current() || resolved.isEmpty) return;
      _state.log.info(
        'event=home_resume_meta_resolved count=${resolved.length} episodeLabels=${resolved.values.where((item) => item.episodeLabel.isNotEmpty).length}',
        scope: 'home',
      );
      _commit(() => _resumeMeta.addAll(resolved));
    });
  }

  void _ensureRecommendationMeta() {
    if (!_pageVisible) return;
    final aiEntries = _aiRecommendationItems()
        .map((item) => item.entry)
        .nonNulls
        .where((entry) => entry.item.identity != null)
        .take(_heroRecommendBudgetForMeta);
    final entries = {
      for (final entry in aiEntries) entry.key: entry,
      for (final row in [
        ..._recommendations.values,
        if (_homeTmdb != null)
          for (final kind in TmdbHomeRecommendationKind.values)
            _homeTmdb!.row(kind).items,
      ])
        for (final entry in row.take(_heroRecommendBudgetForMeta))
          entry.key: entry,
    };
    final state = _state;
    final pipeline = state.metaPipeline;
    final key = jsonEncode([
      identityHashCode(state),
      state.activeSourceKey,
      state.tmdbConfigRevision,
      pipeline.toJson(),
      for (final entry in entries.values)
        [
          entry.key,
          entry.item.title,
          entry.item.posterUrl,
          entry.item.backdropUrl,
          entry.item.overview,
          entry.item.subtitle,
        ],
    ]);
    if (key == _recommendationMetaKey) return;
    _recommendationMetaKey = key;
    final generation = ++_recommendationMetaGeneration;
    _art.removeWhere((key, _) => !entries.containsKey(key));
    if (entries.isEmpty) return;
    final completed = Completer<void>();
    for (final key in entries.keys) {
      _railMetaPending[key] = completed.future;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() =>
          !_disposed && generation == _recommendationMetaGeneration;
      if (!current()) {
        if (!completed.isCompleted) completed.complete();
        return;
      }
      // 推荐本来自带 TMDB 图：只走 TMDB 字段，不引外部源（豆瓣有 750ms 串行
      // 间隔，会让 hero 分批到），也不做 pin（pin 以 vodId 为键，推荐没有）。
      final resolved = await HomeMetaService(tmdb: state.tmdbService)
          .resolveRecommendations(
            entries.values,
            pipeline: pipeline,
            isCurrent: current,
          );
      if (!completed.isCompleted) completed.complete();
      if (!current() || resolved.isEmpty) return;
      _commit(() => _art.addAll(resolved));
    });
  }

  void _ensureFollowingMeta(HomeFeed feed) {
    if (!_pageVisible) return;
    final items = {
      for (final item in [
        ...feed.hero,
        for (final rail in feed.rails) ...rail.items,
      ])
        if (item.following != null) item.key: item.following!,
    }.values.take(heroMax).toList();
    final state = _state;
    final pipeline = state.metaPipeline;
    final enabled = state.externalMetaEnabled;
    final overrides = state.metaOverrides;
    final siteNames = {
      for (final item in items)
        item.siteKey: state.siteInActiveSource(item.siteKey)?.name ?? '',
    };
    final key = jsonEncode([
      identityHashCode(state),
      state.activeSourceKey,
      state.tmdbConfigRevision,
      pipeline.toJson(),
      enabled,
      for (final item in items)
        [
          item.identityKey,
          item.vodName,
          item.vodPic,
          item.metadataUpdatedAtMs,
          item.updatedAtMs,
          overrides.of(item.vodId)?.key,
        ],
    ]);
    if (key == _followingMetaKey) return;
    _followingMetaKey = key;
    final generation = ++_followingMetaGeneration;
    final retainedKeys = items.map((item) => item.identityKey).toSet();
    _followingMeta.removeWhere((key, _) => !retainedKeys.contains(key));
    if (items.isEmpty) return;
    final completed = Completer<void>();
    for (final item in items) {
      _railMetaPending[item.identityKey] = completed.future;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (_disposed || generation != _followingMetaGeneration) {
        if (!completed.isCompleted) completed.complete();
        return;
      }
      final resolved = await HomeMetaService(tmdb: state.tmdbService)
          .resolveFollowings(
            items,
            match: state.followingTmdbItem,
            pipeline: pipeline,
            external: enabled ? state.externalMetaService : null,
            pinned: (item) => overrides.of(item.vodId),
            siteName: (item) => siteNames[item.siteKey],
            timeout: _followingMetaTimeout,
            isCurrent: () =>
                !_disposed && generation == _followingMetaGeneration,
          );
      if (!completed.isCompleted) completed.complete();
      if (_disposed ||
          generation != _followingMetaGeneration ||
          resolved.isEmpty) {
        return;
      }
      _commit(() => _followingMeta.addAll(resolved));
    });
  }

  HomeItem _withResumeEpisode(HomeItem item) {
    final history = item.history;
    if (history == null || item.kind != HomeItemKind.resume) return item;
    final identity = TmdbIdentity.from(history.mediaType, history.tmdbId);
    for (final meta in [
      _heroCandidateMeta[item.key],
      _resumeMeta[item.key],
      _followingMeta[item.key],
      _art[item.key],
    ]) {
      if (meta == null ||
          meta.episodeLabel.isEmpty ||
          meta.episodeSourceName != history.episodeName ||
          (identity != null && meta.episodeIdentity != identity)) {
        continue;
      }
      return item.copyWith(
        episodeLabel: meta.episodeLabel,
        reason: homeResumeReason(history, episodeLabel: meta.episodeLabel),
      );
    }
    return item;
  }

  HomeItem _withArt(HomeItem item) {
    item = _withResumeEpisode(item);
    final pipeline = _state.metaPipeline;
    final hidePoster = pipeline.orderOf(MetaField.poster).isEmpty;
    final hideBackdrop = pipeline.orderOf(MetaField.backdrop).isEmpty;
    final art =
        _heroCandidateMeta[item.key] ??
        _resumeMeta[item.key] ??
        _followingMeta[item.key] ??
        _art[item.key];
    final overview = pipeline.orderOf(MetaField.overview).isEmpty
        ? ''
        : _firstNonEmpty([art?.overview]);
    if (art == null) {
      // 没有解析结果时也要按当前规则清掉被停用的字段：站点年份/评分不能借这个
      // 分支复活（与上面 poster/backdrop 的口径一致）。
      return item.copyWith(
        hidePoster: hidePoster,
        hideBackdrop: hideBackdrop,
        overview: overview,
        subtitle: pipeline.orderOf(MetaField.releaseDate).isEmpty ? '' : null,
      );
    }
    // 来源已由管线选定；不能再要求必须启用 TMDB 才接受豆瓣/站源的标题。
    final metaTitle = pipeline.orderOf(MetaField.title).isNotEmpty
        ? _firstNonEmpty([art.title])
        : null;
    return item.copyWith(
      title: metaTitle,
      poster: art.poster,
      backdrop: art.backdrop,
      hidePoster: hidePoster,
      hideBackdrop: hideBackdrop,
      overview: overview,
      tags: art.genres,
      subtitle: _metaSubtitle(art),
    );
  }

  /// 站源没给副信息时，用 TMDB 的年份与评分补一个（同一套「年份 · 评分」口径）。
  String _metaSubtitle(HomeMeta meta) => [
    if (_state.metaPipeline.orderOf(MetaField.releaseDate).isNotEmpty &&
        meta.year.isNotEmpty)
      meta.year,
    if (_state.metaPipeline.orderOf(MetaField.rating).isNotEmpty &&
        meta.rating > 0)
      meta.rating.toStringAsFixed(1),
  ].join(' · ');

  /// 取第一个非空串；都为空时返回 null（`HomeItem.copyWith` 据此保留原值）。
  String? _firstNonEmpty(List<String?> values) {
    for (final value in values) {
      final trimmed = (value ?? '').trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return null;
  }

  // ── 投影 ────────────────────────────────────────────────────────────────

  /// 追剧轨道只保留「近 48 小时内更新」的（用户 2026-11-19：「近期没有时不显示」）。
  List<Following> _recentFollowings(List<Following> all) {
    if (_airTimes.isEmpty) return all;
    final now = DateTime.now().millisecondsSinceEpoch;
    const windowMs = 48 * 60 * 60 * 1000;
    final airAt = <String, int>{};
    for (final time in _airTimes) {
      final key = '${time.identityKey}#${time.episode}';
      final previous = airAt[key];
      if (previous == null || time.airAtMs > previous) {
        airAt[key] = time.airAtMs;
      }
    }
    return [
      for (final item in all)
        if (_isRecent(item, airAt: airAt, now: now, windowMs: windowMs)) item,
    ];
  }

  bool _isRecent(
    Following item, {
    required Map<String, int> airAt,
    required int now,
    required int windowMs,
  }) {
    final released = airAt['${item.identityKey}#${item.latestReleasedEpisode}'];
    if (released == null) return true;
    // 数据里出现「未来时间」说明集号与播出表对不上，按未知处理。
    if (released > now) return true;
    return now - released <= windowMs;
  }

  /// 热门轨道，去掉与本机条目重名的（「战狼2」既是续播又是热门时只留续播那条）。
  List<HomeRail> _hotRails({
    required List<HomeItem> hero,
    required List<HomeRail> rails,
  }) {
    if (_hot.isEmpty) return const [];
    final known = {
      for (final item in hero) homeWorkKey(item.title),
      for (final rail in rails)
        for (final item in rail.items) homeWorkKey(item.title),
    };
    final output = <HomeRail>[];
    for (final rail in hotRails(_hot, maxItems: null)) {
      final category = switch (rail.kind) {
        HomeRailKind.hotTv => HotRankCategory.series,
        HomeRailKind.hotMovie => HotRankCategory.movie,
        _ => HotRankCategory.variety,
      };
      final eligible = rail.items
          .where((item) => !known.contains(homeWorkKey(item.title)))
          .toList();
      final items = eligible;
      _paginationDecision(
        'projection-hot-${category.name}',
        '${rail.items.length}-${items.length}',
        'event=rail_projection provider=hot_${category.name} candidateCount=${rail.items.length} visibleCount=${items.length} filteredCount=${rail.items.length - items.length} pagination=not_available',
      );
      if (items.isNotEmpty) {
        output.add(HomeRail(kind: rail.kind, title: rail.title, items: items));
      }
    }
    return output;
  }

  /// 首次使用的首屏：热门三榜**轮流**取，凑到 12 条。
  ///
  /// 轮流而不是「先电影取满」：第一次打开的人看到 12 张电影海报，会以为这是个
  /// 电影站；三类交替才说明「这里电影/剧集/综艺都有」。
  List<HomeItem> _hotHeroFallback(List<HomeRail> hot) {
    if (hot.isEmpty) return const [];
    final pools = [for (final rail in hot) rail.items];
    final items = <HomeItem>[];
    for (var round = 0; items.length < 120; round++) {
      var added = false;
      for (final pool in pools) {
        if (round >= pool.length) continue;
        items.add(pool[round]);
        added = true;
        if (items.length >= 120) break;
      }
      if (!added) break;
    }
    return items;
  }

  String _startupScopeFor(List<HeaderRule> rules, {String? legacyImageRoute}) {
    final config = _state.tmdbConfig;
    final autoImage = tmdbIsAutoRoute(_state.tmdbUserConfig.imageBase);
    final imageBase = legacyImageRoute != null
        ? tmdbImageBaseOf(legacyImageRoute, 'w342')
        : autoImage
        ? tmdbAutoRoute
        : config.imageBase;
    final backdropBase = legacyImageRoute != null
        ? tmdbImageBaseOf(legacyImageRoute, tmdbDefaultBackdropSize)
        : autoImage
        ? tmdbAutoRoute
        : config.backdropBase;
    // 自动线路是传输状态，不是内容配置；换 CDN 不能清空已显示的推荐。
    // 只落盘摘要，不把API密钥、cookie或配置地址写进快照索引。
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              _state.activeSourceKey,
              _state.metaPipeline.toJson(),
              _state.externalMetaEnabled,
              _state.metaOverrides.toJson(),
              _state.liveSiteKeywords,
              _state.tmdbConfig.enabled,
              imageBase,
              backdropBase,
              _state.tmdbConfig.enabledSites,
              _state.tmdbConfig.disabledSites,
              _state.tmdbConfig.allowedSites,
              for (final rule in rules)
                [rule.host, rule.header.asRequestHeaders],
            ]),
          ),
        )
        .toString();
  }

  void _restoreStartup(List<HeaderRule> rules) {
    final scope = _startupScopeFor(rules);
    if (_startupScope == scope && !_startupRestoreRetry) return;
    if (_startupScope != scope) {
      _startupEncoder.clear();
      _posterPrewarmer.clear();
      _startupSnapshots = const [];
      _sessionByBinding = const {};
      _activePrewarmImages = const {};
      _prewarmEntries = const [];
      _failedStartupKeys.clear();
      _lastDisplayedHeroes.clear();
    }
    _startupScope = scope;
    _startupRestorePending = true;
    _startupRestoreRetry = false;
    final generation = ++_startupRestoreGeneration;
    _startupSaveKey = '';
    _sessionSaveKey = '';
    _prewarmSaveKey = '';
    final restoreClock = Stopwatch()..start();
    final legacyScopes = tmdbIsAutoRoute(_state.tmdbUserConfig.imageBase)
        ? [
            for (final route in tmdbImageAutoCandidates)
              _startupScopeFor(rules, legacyImageRoute: route),
          ]
        : const <String>[];
    // 同一轮会话图先交付首张校验结果。只抢先展示确定的首位，绝不以
    // 磁盘返回顺序改变排名，也不把启动图和会话图的两份路径交替送去解码。
    CachedHomeHero? firstImage;
    PrewarmedHomeHeroEntry? firstEntry;
    var published = false;
    void publishLead([Uint8List? verifiedBytes]) {
      final image = firstImage;
      if (image == null ||
          published ||
          _disposed ||
          !_attached ||
          !_pageVisible ||
          !_startupRestorePending ||
          generation != _startupRestoreGeneration ||
          _firstHeroAvailableLogged ||
          _lastDisplayedHeroes.isNotEmpty) {
        return;
      }
      final lead = _heroCandidates.firstOrNull;
      String? decodeHint;
      if (lead != null &&
          (lead.kind == HomeItemKind.resume ||
              lead.kind == HomeItemKind.following)) {
        if (image.key != _startupBindingKey(lead) ||
            _failedStartupKeys.contains(lead.key)) {
          return;
        }
        if (!_heroQualified.containsKey(lead.key) && !_preferLocalArt) {
          decodeHint = Uri.file(image.filePath).toString();
        }
      } else {
        final entry = firstEntry;
        if (entry == null || image.key != entry.bindingKey) return;
        // 非续播沿用 _displayHeroItems 的屏蔽、已看和来源校验。
        _prewarmEntries = [entry];
      }
      published = true;
      _sessionByBinding = {image.key: image};
      _state.log.info(
        'event=cache_first_ready restoreMs=${restoreClock.elapsedMilliseconds} '
        'sessionAgeMs=${_heroStartupClock.elapsedMilliseconds}',
        scope: 'home',
      );
      _startupDecodeHint = decodeHint;
      _startupDecodeBytes = decodeHint == null ? null : verifiedBytes;
      try {
        notifyListeners();
      } finally {
        _startupDecodeHint = null;
        _startupDecodeBytes = null;
      }
    }

    void firstValidated(CachedHomeHero image, Uint8List bytes) {
      firstImage = image;
      publishLead(bytes);
    }

    Future<List<CachedHomeHero>> readCache(HomeHeroStartupCache cache) async {
      for (final candidateScope in [scope, ...legacyScopes]) {
        final snapshots = await cache.readAsync(
          candidateScope,
          onValidatedLead: identical(cache, _sessionCache) ? firstValidated : null,
        );
        if (_disposed || generation != _startupRestoreGeneration) {
          return const [];
        }
        if (snapshots.isNotEmpty) return snapshots;
      }
      return const [];
    }

    Future<List<PrewarmedHomeHeroEntry>> readPrewarm() async {
      for (final candidateScope in [scope, ...legacyScopes]) {
        final entries = await _prewarmStore.readAsync(candidateScope);
        if (_disposed || generation != _startupRestoreGeneration) {
          return const [];
        }
        if (entries.isNotEmpty) {
          firstEntry = entries.first;
          publishLead();
          return entries;
        }
      }
      return const [];
    }

    unawaited(
      Future.wait<Object>([
        readCache(_startupCache),
        readCache(_sessionCache),
        readPrewarm(),
      ]).then((results) {
        if (_disposed || generation != _startupRestoreGeneration) return;
        _startupRestorePending = false;
        _startupSnapshots = results[0] as List<CachedHomeHero>;
        final sessionSnapshots = results[1] as List<CachedHomeHero>;
        _sessionByBinding = {
          for (final snapshot in sessionSnapshots) snapshot.key: snapshot,
        };
        _prewarmEntries = results[2] as List<PrewarmedHomeHeroEntry>;
        final restoredImages = {
          for (final snapshot in _startupSnapshots) snapshot.key: snapshot,
          ..._sessionByBinding,
        };
        _activePrewarmImages = {
          for (final entry in _prewarmEntries)
            entry.bindingKey: ?restoredImages[entry.bindingKey],
        };
        final usable = _prewarmEntries.isNotEmpty
            ? _prewarmEntries.length
            : _startupSnapshots.length;
        _state.log.info(
          'event=cache_restore usable=$usable prewarm=${_prewarmEntries.length} '
          'result=${usable == 0 ? 'no_usable_snapshot' : 'hit'} '
          'restoreMs=${restoreClock.elapsedMilliseconds} '
          'sessionAgeMs=${_heroStartupClock.elapsedMilliseconds}',
          scope: 'home',
        );
        if (_startupSnapshots.isNotEmpty ||
            _sessionByBinding.isNotEmpty ||
            _prewarmEntries.isNotEmpty) {
          notifyListeners();
        }
      }),
    );
  }

  String _startupBindingKey(HomeItem item) => sha256
      .convert(
        utf8.encode(
          jsonEncode([item.key, item.history?.tmdbId, item.history?.mediaType]),
        ),
      )
      .toString();

  List<HomeItem> _displayHeroItems(
    List<HomeItem> candidates,
    String? readingKey, {
    required HomeHeroHistory rankHistory,
    required Map<String, HomeRecommendationOrigin> originsByKey,
  }) {
    final byBinding = {
      for (final item in candidates) _startupBindingKey(item): item,
    };
    final byKey = {for (final item in candidates) item.key: item};
    final startupByBinding = {
      for (final snapshot in _startupSnapshots) snapshot.key: snapshot,
    };
    final blockedTitles = _recommendationFeedback.blockedTitles;
    final displayed = <HomeItem>[];
    final claimer = HomeWorkClaimer();
    final used = <String>{};
    void add(HomeItem item) {
      if (displayed.length >= heroMax ||
          !used.add(item.key) ||
          !claimer.claim(item)) {
        return;
      }
      displayed.add(item);
    }

    bool isPrewarmDiscoveryExcluded(HomeItem item) {
      if (blockedTitles.contains(recommendationTitleKey(item.title))) {
        return true;
      }
      if (item.entry case final entry?) {
        if (watched.contains(RecommendationWork.fromEntry(entry))) {
          return true;
        }
      }
      return rankHistory.excludesPrewarm(item);
    }

    // 若当前最新未看完作品已具备可用宽图（本地预热或已通过资格），优先占住第 1 推荐位。
    if (candidates.isNotEmpty) {
      final lead = candidates.first;
      if (lead.kind == HomeItemKind.resume ||
          lead.kind == HomeItemKind.following) {
        final leadBinding = _startupBindingKey(lead);
        final leadSnapshot =
            _activePrewarmImages[leadBinding] ??
            _sessionByBinding[leadBinding] ??
            startupByBinding[leadBinding];
        final leadQualified =
            (_preferLocalArt ? _localArtFor(lead) : null) ??
            _heroQualified[lead.key];
        if (!_failedStartupKeys.contains(lead.key) &&
            (leadSnapshot != null || leadQualified != null)) {
          final cachedArt = leadSnapshot == null
              ? null
              : Uri.file(leadSnapshot.filePath).toString();
          final resolvedArt = leadQualified != null
              ? (leadSnapshot != null &&
                        _sameHeroImage(leadQualified, leadSnapshot.sourceUrl)
                    ? cachedArt!
                    : leadQualified)
              : cachedArt!;
          final prewarmLead = _prewarmEntries
              .where((entry) => entry.bindingKey == leadBinding)
              .firstOrNull;
          final leadPoster = prewarmLead?.posterFile != null
              ? Uri.file(_prewarmStore.posterPathFor(prewarmLead!.posterFile!))
                    .toString()
              : null;
          add(
            leadQualified != null
                ? _withArt(lead)
                      .copyWith(backdrop: resolvedArt, poster: leadPoster)
                : lead.copyWith(
                    title: prewarmLead?.title ?? leadSnapshot!.title,
                    subtitle: prewarmLead?.subtitle ?? leadSnapshot!.subtitle,
                    overview: prewarmLead?.overview ?? leadSnapshot!.overview,
                    tags: prewarmLead?.tags ?? leadSnapshot!.tags,
                    backdrop: resolvedArt,
                    poster: leadPoster,
                  ),
          );
        }
      }
    }

    // 优先恢复后台异步预热好的本轮全量推荐（最多 12 条 + 海报/背景/简介/标签）。
    // 下次启动预热在后台落盘时，绝不缩减或抽走本轮正在展示的轮播项。
    for (final prewarm in _prewarmEntries) {
      final snapshot =
          _activePrewarmImages[prewarm.bindingKey] ??
          _sessionByBinding[prewarm.bindingKey] ??
          startupByBinding[prewarm.bindingKey];
      if (snapshot == null && !_lastDisplayedHeroes.containsKey(prewarm.key)) {
        continue;
      }
      final cachedArt = snapshot != null
          ? Uri.file(snapshot.filePath).toString()
          : prewarm.backdropUrl;
      final localPosterUri = prewarm.posterFile != null
          ? Uri.file(_prewarmStore.posterPathFor(prewarm.posterFile!))
                .toString()
          : null;
      final raw = byBinding[prewarm.bindingKey] ?? byKey[prewarm.key];
      if (prewarm.kind == HomeItemKind.resume ||
          prewarm.kind == HomeItemKind.following) {
        // 续播与追剧必须绑定当前实时数据，绝不展示过期进度或已看完作品。
        if (raw == null || _failedStartupKeys.contains(raw.key)) continue;
        final history = raw.history;
        if (history != null && _startupBindingKey(raw) != prewarm.bindingKey) {
          final firstMatch =
              prewarm.tmdbId <= 0 &&
              history.tmdbId > 0 &&
              (prewarm.mediaType.isEmpty ||
                  prewarm.mediaType == history.mediaType);
          if (!firstMatch) continue;
        }
        final fresh =
            (_preferLocalArt ? _localArtFor(raw) : null) ??
            _heroQualified[raw.key];
        add(
          fresh != null
              ? _withArt(raw).copyWith(
                  backdrop:
                      snapshot != null &&
                          _sameHeroImage(fresh, snapshot.sourceUrl)
                      ? cachedArt
                      : fresh,
                  poster: localPosterUri,
                )
              : _withArt(raw).copyWith(
                  title: prewarm.title,
                  subtitle: prewarm.subtitle,
                  overview: prewarm.overview,
                  tags: prewarm.tags,
                  backdrop: cachedArt,
                  poster: localPosterUri,
                ),
        );
        continue;
      }
      if (_failedStartupKeys.contains(prewarm.key)) continue;
      if (raw != null) {
        final fresh =
            (_preferLocalArt ? _localArtFor(raw) : null) ??
            _heroQualified[raw.key];
        add(
          fresh != null
              ? _withArt(raw).copyWith(
                  backdrop:
                      snapshot != null &&
                          _sameHeroImage(fresh, snapshot.sourceUrl)
                      ? cachedArt
                      : fresh,
                  poster: localPosterUri,
                )
              : _withArt(raw).copyWith(
                  title: prewarm.title,
                  subtitle: prewarm.subtitle,
                  overview: prewarm.overview,
                  tags: prewarm.tags,
                  backdrop: cachedArt,
                  poster: localPosterUri,
                ),
        );
        continue;
      }
      // 异步推荐/热门尚未返回时，直接从预热包还原完整可点击的大推荐位。
      final coldItem = prewarm.toColdStartItem(
        localBackdropUri: cachedArt,
        localPosterUri: localPosterUri,
      );
      if (isPrewarmDiscoveryExcluded(coldItem)) continue;
      if (prewarm.origin != null) {
        originsByKey.putIfAbsent(coldItem.key, () => prewarm.origin!);
      }
      add(coldItem);
    }

    // 快照只恢复展示字段，按钮仍使用当前原始历史，不能按缓存中的旧进度起播。
    for (final snapshot in _startupSnapshots) {
      final raw = byBinding[snapshot.key];
      if (raw == null || _failedStartupKeys.contains(raw.key)) continue;
      final fresh =
          (_preferLocalArt ? _localArtFor(raw) : null) ??
          _heroQualified[raw.key];
      // 同图验证不切回网络，避免已解码的本地宽图重新进入加载态。
      final cachedArt = Uri.file(snapshot.filePath).toString();
      add(
        fresh != null
            ? _withArt(raw).copyWith(
                backdrop: _sameHeroImage(fresh, snapshot.sourceUrl)
                    ? cachedArt
                    : fresh,
              )
            : raw.copyWith(
                title: snapshot.title,
                subtitle: snapshot.subtitle,
                overview: snapshot.overview,
                tags: snapshot.tags,
                backdrop: cachedArt,
              ),
      );
    }
    // 后台扫描开始时不清空本会话已显示成功的推荐；只在同高区域替换内容。
    for (final old in _lastDisplayedHeroes.values) {
      final raw = byKey[old.key];
      if (raw == null ||
          _failedStartupKeys.contains(old.key) ||
          !_sameDisplayedHeroBinding(old, raw)) {
        continue;
      }
      final fresh =
          (_preferLocalArt ? _localArtFor(raw) : null) ??
          _heroQualified[old.key];
      // 已经在这一页上的条目继续留在原位，但**文案照常前进**：真正需要「别改写我
      // 正在读的这一张」的那一条由下面统一的 reading 处理兜住，不能靠冻结整页文字
      // 来实现（那会让后台更新的新内容永远进不来）。
      add(_withArt(raw).copyWith(backdrop: fresh ?? old.backdrop));
    }
    for (final key in _heroAcceptedOrder) {
      final raw = byKey[key];
      if (raw == null) continue;
      final art =
          (_preferLocalArt ? _localArtFor(raw) : null) ?? _heroQualified[key];
      add(_withArt(raw).copyWith(backdrop: art));
    }
    // 正在读的这一张不接受后台改写：新文案等用户切走之后再采用。
    // 放在所有来源之后统一处理，避免哪条分支先到就漏掉这条约束。
    final reading = (!_deferReadingText || readingKey == null)
        ? null
        : _lastDisplayedHeroes[readingKey];
    if (reading != null) {
      final at = displayed.indexWhere((item) => item.key == readingKey);
      if (at >= 0) {
        displayed[at] = displayed[at].copyWith(
          title: reading.title,
          subtitle: reading.subtitle,
          overview: reading.overview,
          tags: reading.tags,
        );
      }
    }
    _lastDisplayedHeroes
      ..clear()
      ..addEntries(displayed.map((item) => MapEntry(item.key, item)));
    if (!_firstHeroAvailableLogged && displayed.isNotEmpty) {
      _firstHeroAvailableLogged = true;
      final local =
          Uri.tryParse(displayed.first.backdrop ?? '')?.scheme == 'file';
      _state.log.info(
        'event=first_available source=${local ? 'local_cache' : 'verified_image'} '
        'visible=${displayed.length} elapsedMs=${_heroStartupClock.elapsedMilliseconds}',
        scope: 'home',
      );
    }
    return displayed;
  }

  bool _sameDisplayedHeroBinding(HomeItem old, HomeItem current) {
    if (_startupBindingKey(old) == _startupBindingKey(current)) return true;
    final before = old.history;
    final after = current.history;
    // 首次匹配只是补齐同一播放记录的身份，复查期间仍沿用已显示的画面。
    return old.key == current.key &&
        before != null &&
        after != null &&
        before.tmdbId <= 0 &&
        after.tmdbId > 0 &&
        (before.mediaType.isEmpty || before.mediaType == after.mediaType);
  }

  bool _sameHeroImage(String? a, String b) {
    if (a == null) return false;
    if (a == b) return true;
    String imageKey(String url) {
      for (final route in tmdbImageAutoCandidates) {
        final prefix = '$route/t/p/';
        if (url.startsWith(prefix)) {
          return 'tmdb:${url.substring(prefix.length)}';
        }
      }
      return url;
    }

    return imageKey(a) == imageKey(b);
  }

  /// 已落盘且图源一致的高清宽图直接复用原始字节，跳过昂贵的 GPU/PNG 重编码。
  Future<Uint8List?> _reusableDiskBackdropBytes(
    String bindingKey,
    String url,
  ) async {
    final snapshot =
        _sessionByBinding[bindingKey] ?? _activePrewarmImages[bindingKey];
    if (snapshot == null || !_sameHeroImage(url, snapshot.sourceUrl)) {
      return null;
    }
    try {
      final file = File(snapshot.filePath);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  /// 同一作品、尺寸和图片可跨内置 CDN 复用磁盘副本，真正换图仍走网络。
  String? _localArtFor(HomeItem item) {
    final snapshot = _sessionByBinding[_startupBindingKey(item)];
    if (snapshot == null) return null;
    if (!_sameHeroImage(_heroQualified[item.key], snapshot.sourceUrl)) {
      return null;
    }
    if (!File(snapshot.filePath).existsSync()) return null;
    return Uri.file(snapshot.filePath).toString();
  }

  /// 把已合格的完整列表（最多 12 张）落到会话图片目录。
  ///
  /// 写入在后台一次一版，列表没变就不重写；页面不在时连这次编码都不做。
  void _saveSessionImages(List<HomeItem> candidates, List<HeaderRule> rules) {
    if (!_attached || !_pageVisible) return;
    final byKey = {for (final item in candidates) item.key: item};
    final picks = [
      for (final key in _heroAcceptedOrder.take(heroMax))
        if (byKey[key] case final item?)
          _withArt(item).copyWith(backdrop: _heroQualified[key]),
    ];
    if (picks.isEmpty) return;
    // 后台扫描未结束且尚未凑满 12 张时，不落盘中间态，避免把已预热的 12 张覆盖缩水成 3 张。
    if (_heroScanRunning && picks.length < heroMax) return;
    final scope = _startupScope;
    final key = jsonEncode([
      scope,
      for (final item in picks)
        [
          item.key,
          item.backdrop,
          item.poster,
          item.title,
          item.subtitle,
          item.overview,
          item.tags,
          item.reason,
        ],
    ]);
    if (key == _sessionSaveKey) return;
    _sessionSaveKey = key;
    final generation = _heroScanGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() =>
          !_disposed &&
          _attached &&
          generation == _heroScanGeneration &&
          scope == _startupScope &&
          key == _sessionSaveKey;
      if (!current()) return;
      final saved = <HomeHeroStartupCandidate>[];
      var encodedFresh = 0;
      for (final item in picks) {
        final url = item.backdrop!;
        final bindingKey = _startupBindingKey(item);
        var bytes = await _reusableDiskBackdropBytes(bindingKey, url);
        if (!current()) return;
        if (bytes == null) {
          if (encodedFresh > 0) {
            await WidgetsBinding.instance.endOfFrame;
            if (!current()) return;
          }
          final headers = imageHeadersFor(rules, url).asRequestHeaders;
          bytes = await _startupEncoder.encode(
            url,
            headers: headers.isEmpty ? null : headers,
          );
          encodedFresh++;
          if (!current()) return;
        }
        if (bytes == null) continue;
        saved.add(
          HomeHeroStartupCandidate(
            key: bindingKey,
            sourceUrl: url,
            title: item.title,
            bytes: bytes,
            subtitle: item.subtitle,
            overview: item.overview,
            tags: item.tags,
          ),
        );
      }
      if (!current()) return;
      if (saved.isEmpty) {
        _sessionSaveKey = '';
        return;
      }
      try {
        await _sessionCache.save(
          scope,
          saved,
          retainedImagePaths: _activePrewarmImages.values.map(
            (image) => image.filePath,
          ),
        );
        if (!current()) return;
        final snapshots = await _sessionCache.readAsync(scope);
        if (!current()) return;
        _sessionByBinding = {
          for (final snapshot in snapshots) snapshot.key: snapshot,
        };
        if (saved.length != picks.length ||
            saved.any(
              (candidate) =>
                  !(_sessionByBinding[candidate.key]?.matchesMetadata(
                        candidate,
                      ) ??
                      false),
            )) {
          _sessionSaveKey = '';
        }
        _state.log.info(
          'event=session_cache_save encoded=${saved.length} readable=${_sessionByBinding.length}',
          scope: 'home',
        );
        await _savePrewarmBundle(scope, picks, rules, current);
      } catch (_) {
        if (current()) _sessionSaveKey = '';
      }
    });
  }

  Future<void> _savePrewarmBundle(
    String scope,
    List<HomeItem> picks,
    List<HeaderRule> rules,
    bool Function() current,
  ) async {
    if (!current() || picks.isEmpty) return;
    final prewarmKey = jsonEncode([
      scope,
      for (final item in picks)
        [
          item.key,
          item.backdrop,
          item.poster,
          item.title,
          item.subtitle,
          item.overview,
          item.tags,
          item.reason,
          _heroOriginsByKey[item.key]?.wireName,
        ],
    ]);
    if (prewarmKey == _prewarmSaveKey) return;
    _prewarmSaveKey = prewarmKey;
    final entries = <PrewarmedHomeHeroEntry>[];
    final existingPosterFileByKey = {
      for (final entry in _prewarmEntries)
        if (entry.posterFile != null) entry.bindingKey: entry.posterFile!,
    };
    final postersByUrl = <String, Uint8List>{};
    final pendingPosters = <String>{};
    for (final item in picks) {
      final bindingKey = _startupBindingKey(item);
      if (_sessionByBinding[bindingKey] == null) continue;
      if (existingPosterFileByKey.containsKey(bindingKey)) continue;
      final posterUrl = (item.poster ?? '').trim();
      if (posterUrl.isNotEmpty &&
          posterUrl != item.backdrop &&
          HomeHeroPrewarmStore.sanitizePublicUrl(posterUrl) != null) {
        pendingPosters.add(posterUrl);
      }
    }
    // 纯后台原始压缩字节预热海报（不经 Flutter 解码/PNG 重编码，不碰光栅线程与 ImageCache）。
    final posterUrls = pendingPosters.toList();
    for (var i = 0; i < posterUrls.length; i += 3) {
      if (!current()) return;
      final batch = posterUrls.skip(i).take(3).toList();
      final results = await Future.wait([
        for (final url in batch)
          _posterPrewarmer.load(
            url,
            headers: imageHeadersFor(rules, url).asRequestHeaders,
          ),
      ]);
      if (!current()) return;
      for (var j = 0; j < batch.length; j++) {
        final bytes = results[j];
        if (bytes != null && bytes.isNotEmpty) {
          postersByUrl[batch[j]] = bytes;
        }
      }
    }
    for (final item in picks) {
      if (!current()) return;
      final bindingKey = _startupBindingKey(item);
      final snapshot = _sessionByBinding[bindingKey];
      if (snapshot == null) continue;
      final posterUrl = (item.poster ?? '').trim();
      final tmdb = item.entry?.item;
      final historyRow = item.history;
      final mediaType =
          tmdb?.mediaType.wireName ??
          (historyRow?.mediaType ?? (item.following != null ? 'tv' : ''));
      final tmdbId = tmdb?.tmdbId ?? historyRow?.tmdbId ?? 0;
      final rating = tmdb == null
          ? 0.0
          : (tmdb.tmdbRating > 0 ? tmdb.tmdbRating : tmdb.rating);
      entries.add(
        PrewarmedHomeHeroEntry(
          key: item.key,
          bindingKey: bindingKey,
          kind: item.kind,
          origin: _heroOriginsByKey[item.key],
          title: item.title,
          subtitle: item.subtitle,
          overview: item.overview,
          tags: item.tags,
          reason: item.reason,
          episodeLabel: item.episodeLabel,
          backdropUrl: snapshot.sourceUrl,
          posterUrl: posterUrl.isEmpty ? null : posterUrl,
          posterFile: existingPosterFileByKey[bindingKey],
          tmdbId: tmdbId,
          mediaType: mediaType,
          rating: rating,
          originCountry: tmdb?.originCountry ?? '',
          genreIds: tmdb?.genreIds ?? const [],
          recommendationSource: item.entry?.source.name ?? '',
          doubanId: item.entry?.doubanId,
          doubanRating: item.entry?.doubanRating ?? 0,
          credit: tmdb?.credit,
        ),
      );
    }
    if (!current() || entries.isEmpty) {
      if (current()) _prewarmSaveKey = '';
      return;
    }
    try {
      await _prewarmStore.save(
        scope,
        entries,
        postersByUrl: postersByUrl,
        retainedPosterFiles: _prewarmEntries
            .map((entry) => entry.posterFile)
            .nonNulls,
      );
      if (!current()) return;
      final readable = (await _prewarmStore.readAsync(scope)).length;
      if (!current()) return;
      // 预热包专供下次启动恢复；本轮已展示预热内容时不在后台中途替换当前轮播顺序。
      _state.log.info(
        'event=prewarm_bundle_save entries=${entries.length} posters=${postersByUrl.length} readable=$readable',
        scope: 'home',
      );
    } catch (_) {
      if (current()) _prewarmSaveKey = '';
    }
  }

  void _saveStartupImages(List<HomeItem> candidates, List<HeaderRule> rules) {
    if (!_attached || !_pageVisible) return;
    final byKey = {for (final item in candidates) item.key: item};
    final picks = [
      for (final key in _heroAcceptedOrder.take(3))
        if (byKey[key] case final item?)
          _withArt(item).copyWith(backdrop: _heroQualified[key]),
    ];
    if (picks.isEmpty) return;
    final scope = _startupScope;
    final key = jsonEncode([
      scope,
      for (final item in picks)
        [
          item.key,
          item.backdrop,
          item.title,
          item.subtitle,
          item.overview,
          item.tags,
        ],
    ]);
    if (key == _startupSaveKey) return;
    _startupSaveKey = key;
    final generation = _heroScanGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() =>
          !_disposed &&
          _attached &&
          generation == _heroScanGeneration &&
          scope == _startupScope &&
          key == _startupSaveKey;
      if (!current()) return;
      final saved = <HomeHeroStartupCandidate>[];
      var encodedFresh = 0;
      for (final item in picks) {
        final url = item.backdrop!;
        final bindingKey = _startupBindingKey(item);
        var bytes = await _reusableDiskBackdropBytes(bindingKey, url);
        if (!current()) return;
        if (bytes == null) {
          if (encodedFresh > 0) {
            await WidgetsBinding.instance.endOfFrame;
            if (!current()) return;
          }
          final headers = imageHeadersFor(rules, url).asRequestHeaders;
          bytes = await _startupEncoder.encode(
            url,
            headers: headers.isEmpty ? null : headers,
          );
          encodedFresh++;
          if (!current()) return;
        }
        if (bytes == null) continue;
        saved.add(
          HomeHeroStartupCandidate(
            key: bindingKey,
            sourceUrl: url,
            title: item.title,
            bytes: bytes,
            subtitle: item.subtitle,
            overview: item.overview,
            tags: item.tags,
          ),
        );
      }
      if (current() && saved.isNotEmpty) {
        try {
          await _startupCache.save(
            scope,
            saved,
            retainedImagePaths: _activePrewarmImages.values.map(
              (image) => image.filePath,
            ),
          );
          if (!current()) return;
          final readable = (await _startupCache.readAsync(scope)).length;
          if (!current()) return;
          _state.log.info(
            'event=cache_save requested=${picks.length} encoded=${saved.length} '
            'readable=$readable result=${readable == 0 ? 'no_usable_snapshot' : 'ready'}',
            scope: 'home',
          );
          if (readable == 0) _startupSaveKey = '';
        } catch (_) {
          // 可删缓存写入失败不影响已经显示的图片。
          if (current()) {
            _startupSaveKey = '';
            _state.log.warning(
              'event=cache_save result=write_failed',
              scope: 'home',
            );
          }
        }
      } else if (current()) {
        // 编码失败不是永久完成；下一次有效重建可以重试，但不制造自动重试循环。
        _startupSaveKey = '';
        _state.log.info(
          'event=cache_save requested=${picks.length} encoded=0 result=no_encoded_image',
          scope: 'home',
        );
      }
    });
  }

  /// 图片真正通过解码和像素门槛才进轮播；其余作品仍保留在各自轨道。
  void _ensureHdHero(List<HomeItem> candidates, List<HeaderRule> rules) {
    if (!_pageVisible) return;
    final state = _state;
    _restoreStartup(rules);
    final scope = jsonEncode([_startupScope, state.tmdbConfigRevision]);
    final signatures = <String, String>{
      for (final item in candidates)
        item.key: jsonEncode([
          item.title,
          item.poster,
          item.backdrop,
          item.history?.tmdbId,
          item.history?.mediaType,
          item.history?.vodYear,
          item.following?.metadataUpdatedAtMs,
          state.metaOverrides
              .of(item.history?.vodId ?? item.following?.vodId ?? '')
              ?.key,
        ]),
    };
    final key = jsonEncode([scope, signatures]);
    if (key != _heroScanKey) {
      final hardReset = scope != _heroScanScope;
      final changed = <String>{
        for (final entry in signatures.entries)
          if (hardReset || _candidateSignatures[entry.key] != entry.value)
            entry.key,
        for (final old in _candidateSignatures.keys)
          if (!signatures.containsKey(old)) old,
      };
      _heroScanKey = key;
      _heroScanScope = scope;
      if (hardReset) {
        _heroScanGeneration++;
        _heroScanRunning = false;
        _heroInspected.clear();
        _heroCandidateMeta.clear();
        _heroQualified.clear();
        _heroAcceptedOrder.clear();
        _heroProbe.clear();
        _heroMatches.clear();
      } else {
        for (final itemKey in changed) {
          _heroInspected.remove(itemKey);
          _heroCandidateMeta.remove(itemKey);
          _heroQualified.remove(itemKey);
          _heroAcceptedOrder.remove(itemKey);
        }
      }
      _candidateSignatures
        ..clear()
        ..addAll(signatures);
      _startupSaveKey = '';
      _sessionSaveKey = '';
    }
    _heroCandidates = candidates;
    if (_heroScanRunning || _heroAcceptedOrder.length >= heroMax) return;
    final queue = candidates
        .where((item) => !_heroInspected.contains(item.key))
        .toList();
    if (queue.isEmpty) return;
    _heroScanRunning = true;
    WidgetsBinding.instance.ensureVisualUpdate();
    final generation = _heroScanGeneration;
    final scanClock = Stopwatch()..start();
    _state.log.info(
      'event=scan_start generation=$generation candidates=${candidates.length} '
      'pending=${queue.length}',
      scope: 'home',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() => !_disposed && generation == _heroScanGeneration;
      if (!current()) return;
      Future<(HomeItem, String?)> inspect(HomeItem item) async {
        final signature = _candidateSignatures[item.key];
        bool itemCurrent() =>
            current() && _candidateSignatures[item.key] == signature;
        try {
          await _loadHeroCandidateMeta(item, itemCurrent);
          if (!itemCurrent() ||
              state.metaPipeline.orderOf(MetaField.backdrop).isEmpty) {
            return (item, null);
          }
          final enriched = _withArt(item);
          final meta =
              _heroCandidateMeta[item.key] ??
              _resumeMeta[item.key] ??
              _followingMeta[item.key] ??
              _art[item.key];
          final urls = <String>{
            if ((enriched.backdrop ?? '').trim().isNotEmpty)
              enriched.backdrop!.trim(),
            ...?meta?.backdrops,
            if ((enriched.poster ?? '').trim().isNotEmpty &&
                state.metaPipeline
                    .orderOf(MetaField.backdrop)
                    .contains(MetaSourceKind.source))
              enriched.poster!.trim(),
          };
          for (final url in urls) {
            if (!itemCurrent()) return (item, null);
            final headers = imageHeadersFor(rules, url).asRequestHeaders;
            final evidence = await _heroProbe.check(
              url,
              headers: headers.isEmpty ? null : headers,
            );
            if (evidence?.isEligible ?? false) return (item, url);
          }
        } catch (_) {
          // 一张图或一部作品失败不阻断后续候选。
        }
        return (item, null);
      }

      // 两张并发检查，但按候选原序提交，不能让下载更快的后排作品抢走前排位置。
      while (current() && _heroAcceptedOrder.length < heroMax) {
        final remaining = heroMax - _heroAcceptedOrder.length;
        final batch = _heroCandidates
            .where((item) => !_heroInspected.contains(item.key))
            .take(remaining < 2 ? remaining : 2)
            .toList();
        if (batch.isEmpty) break;
        final batchSignatures = {
          for (final item in batch) item.key: _candidateSignatures[item.key],
        };
        final checked = await Future.wait(batch.map(inspect));
        if (!current()) return;
        final currentKeys = _heroCandidates
            .where((item) => !_heroInspected.contains(item.key))
            .take(batch.length)
            .map((item) => item.key)
            .toList();
        if (!listEquals(currentKeys, batch.map((item) => item.key).toList()) ||
            batch.any(
              (item) =>
                  _candidateSignatures[item.key] != batchSignatures[item.key],
            )) {
          // Keep probe evidence, but reconsider changed signatures in candidate order.
          continue;
        }
        _state.measureStartup(StartupTask.heroBatch, () {
          final candidatesByKey = {
            for (final item in _heroCandidates) item.key: item,
          };
          final claimer = HomeWorkClaimer();
          for (final accepted in _heroAcceptedOrder) {
            final item = candidatesByKey[accepted];
            if (item != null) claimer.claim(_withArt(item));
          }
          var visibleChange = false;
          for (final (item, url) in checked) {
            if (_candidateSignatures[item.key] != batchSignatures[item.key]) {
              continue;
            }
            _heroInspected.add(item.key);
            if (url == null || _heroAcceptedOrder.length >= heroMax) continue;
            final latest = candidatesByKey[item.key];
            if (latest == null || !claimer.claim(_withArt(latest))) continue;
            _heroQualified[item.key] = url;
            _failedStartupKeys.remove(item.key);
            _heroAcceptedOrder.add(item.key);
            visibleChange = true;
          }
          // 本轮若已通过全量预热包展示满 12 张，后台扫描静默为下次启动预热，
          // 不在每批验收时反复重绘当前轮播。
          if (visibleChange && _prewarmEntries.length < heroMax) {
            notifyListeners();
          }
        });
      }
      if (!current()) return;
      _state.log.info(
        'event=scan_complete generation=$generation '
        'accepted=${_heroAcceptedOrder.length} inspected=${_heroInspected.length} '
        'elapsedMs=${scanClock.elapsedMilliseconds}',
        scope: 'home',
      );
      _commit(() => _heroScanRunning = false);
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  /// 页面每一帧调一次：算好投影，并只在可见时推进后台任务。
  ///
  /// **绝不在这里 `notifyListeners()`**：它由 `build` 调用，同步通知会触发
  /// 「setState during build」。需要通知的写入都发生在 post-frame 回调里。
  void _syncContext(List<HeaderRule> rules) {
    final key = sha256
        .convert(
          utf8.encode(
            jsonEncode([_startupScopeFor(rules), _state.tmdbConfigRevision]),
          ),
        )
        .toString();
    final config = _state.tmdbConfig;
    final imageRouteKey = jsonEncode([config.imageBase, config.backdropBase]);
    if (_contextKey == key) {
      if (_imageRouteKey != imageRouteKey) {
        _imageRouteKey = imageRouteKey;
        _resetImageMetadata();
      }
      return;
    }
    _contextKey = key;
    _imageRouteKey = imageRouteKey;
    _recommendationGeneration++;
    _resetRecommendationPaging();
    _recommendationsStarted = false;
    _recommendationRequestKey = '';
    _recommendationFinishedAt = null;
    _recommendationRetryAt = null;
    _recommendations.clear();
    _hotStarted = false;
    _hotFinishedAt = null;
    _hotRetryAt = null;
    _hot.clear();
    _airStarted = false;
    _air?.removeListener(_onAirChanged);
    _air?.dispose();
    _air = null;
    _airTimes = const [];
    _resetImageMetadata();
  }

  // 只刷新图片解析和资格；线路变化不撤掉已有内容、分页或本地快照。
  void _resetImageMetadata() {
    _railMetaPending.clear();
    _resumeMetaGeneration++;
    _followingMetaGeneration++;
    _recommendationMetaGeneration++;
    _resumeMetaKey = '';
    _followingMetaKey = '';
    _recommendationMetaKey = '';
    _resumeMeta.clear();
    _followingMeta.clear();
    _art.clear();
    _heroCandidateMeta.clear();
    _heroScanKey = '';
    _heroScanScope = '';
    _metaCheckedAt = _clock();
  }

  void _scheduleBackgroundLoads() {
    if (_backgroundScheduled || _disposed || !_pageVisible) return;
    _backgroundScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _backgroundScheduled = false;
      if (!_disposed) startBackgroundLoads();
    });
  }

  HomeAiredEpisode? _lastAiredEpisode(Map<String, Object?>? detail) {
    final aired = detail?['last_episode_to_air'];
    if (aired is! Map) return null;
    final season = aired['season_number'];
    final episode = aired['episode_number'];
    return season is int && season > 0 && episode is int && episode > 0
        ? (season: season, episode: episode)
        : null;
  }

  HomeProjection project({required List<HeaderRule> headerRules}) => _state
      .measureStartup(StartupTask.homeProject, () => _project(headerRules));

  HomeProjection _project(List<HeaderRule> headerRules) {
    _syncContext(headerRules);
    if (_entered) {
      _entered = false;
      _maybeRevalidate();
    }
    // 首帧先展示本地内容，同一帧的多次投影只安排一次后台加载。
    _scheduleBackgroundLoads();
    final (history, allFollowings, liveSiteKeys) = _state.measureStartup(
      StartupTask.homeLocal,
      () => (
        _state.recentHistory(sourceKey: ''),
        _state.followings,
        _liveSiteKeys(),
      ),
    );
    final followings = _recentFollowings(allFollowings);
    final blocked = _recommendationFeedback.blockedTitles;
    List<RecommendationEntry> recommended(RecommendationRow row) => [
      for (final entry
          in _recommendations[row] ?? const <RecommendationEntry>[])
        if (!blocked.contains(recommendationTitleKey(entry.item.title)) &&
            !watched.contains(RecommendationWork.fromEntry(entry)))
          entry,
    ];
    final accountEntries =
        _homeTmdb?.row(_homeTmdb!.recommendationKind).items ??
        const <RecommendationEntry>[];
    final tvTrendEntries =
        _homeTmdb?.row(TmdbHomeRecommendationKind.trendingTv).items ??
        const <RecommendationEntry>[];
    final trendEntries =
        _homeTmdb?.row(TmdbHomeRecommendationKind.trending).items ??
        const <RecommendationEntry>[];
    // buildHomeFeed 已按追剧、续播、推荐认领，推荐只占尾部独立名额。
    // 不再为了相同的本地前缀重复过滤、排序和构建整份 feed。
    final feed = buildHomeFeed(
      history: history,
      followings: followings,
      liveSiteKeys: liveSiteKeys,
      tmdbRecommendations: accountEntries,
      tmdbAccountMode:
          _homeTmdb?.recommendationKind == TmdbHomeRecommendationKind.account,
      tmdbTrendingTv: tvTrendEntries,
      tmdbTrending: trendEntries,
      doubanRecommendations: recommended(RecommendationRow.douban),
    );
    _ensureFollowingMeta(feed);
    _ensureRecommendationMeta();
    // 续播条目没存 TMDB 身份时补一次匹配：否则 hero 只有竖版海报、没有简介。
    _ensureResumeMeta(feed);
    // 元数据优先级的图覆盖站点图（取不到的条目原样保留站点海报）。
    //
    // 轨道之间共用一份认领，但**不与 hero 共用**：hero 是轨道的子集，同一部作品
    // 允许在自己的轨道里再出现一次（02 §1 I4）。共用会把 hero 的条目从它自己的
    // 轨道里删掉——只有一条续播/推荐时，整条轨道连同「查看全部」入口都会消失。
    final railClaimer = HomeWorkClaimer();
    final rails = <HomeRail>[];
    for (final rail in feed.rails) {
      final items = <HomeItem>[];
      for (final item in rail.items) {
        final art = _withArt(item);
        if (railClaimer.claim(art)) items.add(art);
      }
      // 被去重收空的轨道不画：只剩一个标题的轨道比没有更糟。
      if (items.isEmpty) continue;
      rails.add(
        HomeRail(
          kind: rail.kind,
          title: rail.title,
          items: items,
          seeAll: rail.seeAll,
        ),
      );
    }
    final onDemandHistory = history
        .where((row) => !liveSiteKeys.contains(row.siteKey))
        .toList();
    final skipByWork = <(String, String), SkipSegments>{};
    // 追平过滤、偏好画像、候选评分共用本次投影的详情摘要（含未命中）。
    final details = <TmdbIdentity, Map<String, Object?>?>{};
    Map<String, Object?>? detailFor(TmdbIdentity id) =>
        details.putIfAbsent(id, () => _state.tmdbService.cachedHomeDetail(id));
    HomeAiredEpisode? lastAiredFor(TmdbIdentity id) =>
        _lastAiredEpisode(detailFor(id));
    SkipSegments skipFor(PlaybackHistory row) => skipByWork.putIfAbsent((
      row.siteKey,
      row.vodId,
    ), () => _state.skipSegmentsFor(siteKey: row.siteKey, vodId: row.vodId));
    final rawHotRails = hotRails(_hot);
    final aiHeroItems = _aiRecommendationItems();
    final originsByKey = <String, HomeRecommendationOrigin>{
      for (final rail in feed.rails)
        for (final item in rail.items) item.key: ?_originForRail(rail.kind),
      for (final rail in rawHotRails)
        for (final item in rail.items) item.key: ?_originForRail(rail.kind),
      for (final item in aiHeroItems)
        item.key: HomeRecommendationOrigin.recommendAi,
    };
    // 首次在 homeRankCandidates 内求值；原始顺序仍用于画像缓存键与元数据。
    late final rankHistory = HomeHeroHistory(
      onDemandHistory,
      followings: allFollowings,
      lastAiredEpisodeFor: lastAiredFor,
      skipSegmentsFor: skipFor,
    );
    final candidates = _state.measureStartup(StartupTask.homeRank, () {
      final baseCandidates = _state.measureStartup(
        StartupTask.homeRankCandidates,
        () => homeHeroCandidates(
          feed,
          hot: [...aiHeroItems, ..._hotHeroFallback(rawHotRails)],
          preparedHistory: rankHistory,
        ),
      );
      final profile = _state.measureStartup(
        StartupTask.homeRankProfile,
        () => _preferenceProfileFor(
          onDemandHistory,
          allFollowings,
          rankHistory,
          detailFor,
        ),
      );
      return _state.measureStartup(
        StartupTask.homeRankSelect,
        () => rankHomeHeroCandidates(
          candidates: baseCandidates,
          profile: profile,
          preparedHistory: rankHistory,
          featuresFor: (item) =>
              _featuresForHeroItem(item, originsByKey[item.key], detailFor),
        ),
      );
    });
    _ensureHdHero(candidates, headerRules);
    final selectedKey = _heroKeys.isEmpty
        ? null
        : _heroKeys[heroIndex.value % _heroKeys.length];
    final heroItems = _state.measureStartup(
      StartupTask.homeDisplay,
      () => [
        for (final item in _displayHeroItems(
          candidates,
          selectedKey,
          rankHistory: rankHistory,
          originsByKey: originsByKey,
        ))
          _withResumeEpisode(item),
      ],
    );
    _heroOriginsByKey = Map.unmodifiable(originsByKey);
    _saveStartupImages(candidates, headerRules);
    _saveSessionImages(candidates, headerRules);
    final nextKeys = [for (final item in heroItems) item.key];
    if (!listEquals(_heroKeys, nextKeys)) {
      final nextIndex = selectedKey == null
          ? -1
          : nextKeys.indexOf(selectedKey);
      _heroKeys = nextKeys;
      heroIndex.value = nextIndex >= 0
          ? nextIndex
          : (nextKeys.isEmpty
                ? 0
                : heroIndex.value.clamp(0, nextKeys.length - 1));
    }

    // 热门接在本机轨道之后（用户 2026-11-19：用过也照样要给热门），并去掉 hero
    // 里已经有的条目。只过滤 hero：热门轨道也不因作品是否有高清宽图而增删。
    final hot = _hotRails(hero: const [], rails: rails);
    for (final row in [RecommendationRow.douban]) {
      final kind = row == RecommendationRow.tmdb
          ? HomeRailKind.recommendTmdb
          : HomeRailKind.recommendDouban;
      final candidateCount = _recommendations[row]?.length ?? 0;
      final visibleCount = rails
          .where((rail) => rail.kind == kind)
          .fold<int>(0, (count, rail) => count + rail.items.length);
      _paginationDecision(
        'projection-${row.name}',
        '$_recommendationGeneration-$candidateCount-$visibleCount',
        'event=rail_projection provider=${row.name} generation=$_recommendationGeneration candidateCount=$candidateCount visibleCount=$visibleCount filteredCount=${candidateCount - visibleCount}',
      );
    }
    final hasRails = rails.isNotEmpty || hot.isNotEmpty;
    // 冷启动bootstrap尚未恢复历史时也先预留，不能等异步列表出现才加高。
    if (candidates.isNotEmpty || heroItems.isNotEmpty || hasRails) {
      _reserveHeroSlot = true;
    }
    return HomeProjection(
      rails: rails,
      hot: hot,
      heroItems: heroItems,
      candidates: candidates,
      hasRails: hasRails,
      scanRunning: _heroScanRunning,
      reserveHeroSlot: _reserveHeroSlot,
    );
  }

  /// 再次进入时按「上次复核时间」判断要不要后台再看一遍；失败过的按最短间隔退避。
  ///
  /// 这里**不清空任何内容**：过期只意味着值得复核一次，不意味着要把已经画好的
  /// 推荐撤掉。也不起周期定时器——只有用户回到首页时才检查。
  void _maybeRevalidate() {
    final now = _clock();
    if (_metaCheckedAt != null &&
        now.difference(_metaCheckedAt!) < _revalidateAfter) {
      return;
    }
    _metaCheckedAt = now;
    _deferReadingText = true;
    _resumeMetaKey = '';
    _followingMetaKey = '';
    _recommendationMetaKey = '';
    _heroMatches.clear();
    _heroCandidateMeta.clear();
    _candidateSignatures.clear();
    _heroScanKey = '';
    _scheduleBackgroundLoads();
  }

  HomeRecommendationOrigin? _originForRail(HomeRailKind kind) => switch (kind) {
    HomeRailKind.resume => HomeRecommendationOrigin.resume,
    HomeRailKind.following => HomeRecommendationOrigin.following,
    HomeRailKind.recommendAi => HomeRecommendationOrigin.recommendAi,
    HomeRailKind.recommendTmdb => HomeRecommendationOrigin.recommendTmdb,
    HomeRailKind.recommendDouban => HomeRecommendationOrigin.recommendDouban,
    HomeRailKind.trendingTmdbTv => HomeRecommendationOrigin.trendingTmdbTv,
    HomeRailKind.trendingTmdb => HomeRecommendationOrigin.trendingTmdb,
    HomeRailKind.hotTv => HomeRecommendationOrigin.hotTv,
    HomeRailKind.hotMovie => HomeRecommendationOrigin.hotMovie,
    HomeRailKind.hotVariety => HomeRecommendationOrigin.hotVariety,
  };

  List<HomeItem> _aiRecommendationItems() {
    if (_aiRecommendations.isEmpty) return const [];
    final blocked = _recommendationFeedback.blockedTitles;
    final items = <HomeItem>[];
    for (final card in _aiRecommendations) {
      if (blocked.contains(recommendationTitleKey(card.title)) ||
          watched.contains(card.work)) {
        continue;
      }
      final mediaType = card.mediaType == ai_rec.RecommendationMediaType.movie
          ? TmdbMediaType.movie
          : TmdbMediaType.tv;
      final tmdbId = card.tmdbId ?? 0;
      final meta = [
        if (card.year != null) '${card.year}',
        if (card.rating != null && card.rating! > 0)
          card.rating!.toStringAsFixed(1),
      ].join(' · ');
      final tmdbItem = TmdbItem(
        tmdbId: tmdbId,
        mediaType: mediaType,
        title: card.title,
        subtitle: meta,
        overview: card.overview,
        posterUrl: card.posterUrl,
        rating: card.rating ?? 0,
        tmdbRating: card.rating ?? 0,
      );
      final entry = RecommendationEntry(
        item: tmdbItem,
        source: RecommendationSource.tmdb,
        reason: card.reason.trim().isNotEmpty
            ? card.reason.trim()
            : '个性推荐 · AI',
      );
      items.add(
        HomeItem(
          kind: HomeItemKind.recommend,
          key: entry.key,
          title: card.title,
          poster: card.posterUrl,
          subtitle: meta,
          overview: (card.overview ?? '').trim(),
          reason: entry.reason,
          entry: entry,
        ),
      );
    }
    return items;
  }

  HomeUserPreferenceProfile _preferenceProfileFor(
    List<PlaybackHistory> history,
    List<Following> followings,
    HomeHeroHistory rankHistory,
    Map<String, Object?>? Function(TmdbIdentity) detailFor,
  ) {
    final signals = _state.cachedHomeRecommendationSignals;
    final key = jsonEncode([
      _contextKey,
      history.length,
      history.isEmpty ? 0 : history.first.updatedAt,
      history.isEmpty ? 0 : history.first.id,
      followings.length,
      followings.isEmpty ? 0 : followings.first.updatedAtMs,
      signals.length,
      signals.isEmpty ? 0 : signals.first.timestampMs,
    ]);
    // 同一份摘要可跨帧复用；换线路、写入新集或过期时，画像也必须重新计算。
    if (key == _profileCacheKey &&
        _profileDetails.entries.every(
          (entry) => identical(detailFor(entry.key), entry.value),
        )) {
      return _cachedProfile;
    }
    _profileDetails.clear();
    Map<String, Object?>? profileDetailFor(TmdbIdentity id) =>
        _profileDetails.putIfAbsent(id, () => detailFor(id));
    final metadataByHistory = ViewingReportMetadata(
      database: _state.database,
    ).forRecords(history, detailFor: profileDetailFor);
    final cachedDetails = <TmdbIdentity, Map<String, Object?>>{};
    for (final row in history) {
      final id = TmdbIdentity.from(row.mediaType, row.tmdbId);
      if (id == null || cachedDetails.containsKey(id)) continue;
      final detail = profileDetailFor(id);
      if (detail != null) cachedDetails[id] = detail;
    }
    _cachedProfile = HomeUserPreferenceProfile.fromSignals(
      history: history,
      preparedHistory: rankHistory,
      metadataByHistoryId: metadataByHistory,
      followings: followings,
      interactions: signals,
      cachedDetails: cachedDetails,
      now: _clock(),
    );
    _profileCacheKey = key;
    return _cachedProfile;
  }

  HomeHeroItemFeatures _featuresForHeroItem(
    HomeItem item,
    HomeRecommendationOrigin? origin,
    Map<String, Object?>? Function(TmdbIdentity) detailFor,
  ) {
    final base = defaultFeaturesForHeroItem(item, origin: origin);
    final art =
        _heroCandidateMeta[item.key] ??
        _resumeMeta[item.key] ??
        _followingMeta[item.key] ??
        _art[item.key];
    final identity =
        item.entry?.item.identity ??
        (item.history != null
            ? TmdbIdentity.from(item.history!.mediaType, item.history!.tmdbId)
            : null);
    final detail = identity == null ? null : detailFor(identity);
    final genres = <String>[
      ...base.genres,
      ...?art?.genres,
      if (detail != null) ...extractTmdbDetailGenres(detail),
    ];
    final countries = <String>[
      ...base.countries,
      if (detail != null) ...extractTmdbDetailCountries(detail),
    ];
    final rating = base.rating > 0 ? base.rating : (art?.rating ?? 0);
    return HomeHeroItemFeatures(
      mediaType: base.mediaType ?? identity?.mediaType,
      genres: genres,
      countries: countries,
      rating: rating,
      origin: origin,
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _homeTmdb?.removeListener(_onHomeTmdbChanged);
    _homeTmdb?.dispose();
    if (_listeningFeedback) {
      _listeningFeedback = false;
      _recommendationFeedback.removeListener(_onFeedbackChanged);
      watched.removeListener(_onWatchedChanged);
    }
    if (_listeningSignals) {
      _listeningSignals = false;
      _state.homeRecommendationSignals.removeListener(_onSignalsChanged);
    }
    // 会话结束时在途扫描不再有人收尾：把标志归位，避免下一次进入永远不启动。
    _heroScanGeneration++;
    _heroScanRunning = false;
    _recommendationGeneration++;
    _resetRecommendationPaging();
    _air?.removeListener(_onAirChanged);
    _air?.dispose();
    _air = null;
    _startupEncoder.dispose();
    _posterPrewarmer.dispose();
    _heroProbe.dispose();
    heroIndex.dispose();
    super.dispose();
  }
}
