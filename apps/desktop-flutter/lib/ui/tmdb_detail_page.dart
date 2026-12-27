/// 纯 TMDB 详情页（`docs/phase4/design/04` §6）。
///
/// 与站点详情页的关键差异（`04` §6.2）：
/// - 身份只来自 `MediaIdentity`，没有站源 `Vod`；
/// - 季度选择器显示 TMDB **全部**季度（无播放约束）；
/// - 选集区是 TMDB 全部剧集，**只读、不可播**；
/// - **没有播放按钮**，改为 [搜索站源] 入口。
///
/// 关键约束：剧集卡片**不得**显示为可播放（`04` §6.2）。
/// 因此这里给卡片传入 `actionLabel: '搜索站源'`，点击后进入搜索页而非播放。
///
/// 渲染层复用 [TmdbDetailView]（动态背景 / 剧照墙 / 演职人员 / 相关推荐），
/// 使两种详情页的视觉与交互保持一致。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/scheduler.dart';

import '../core/app_error.dart';
import '../core/detail_ratings.dart';
import '../core/detail_recommendation.dart';
import '../core/external_meta.dart';
import '../core/meta_pipeline.dart';
import '../core/meta_source.dart';
import '../core/related_videos.dart';
import '../core/playback_platform.dart';
import '../core/tmdb_detail_model.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_match_policy.dart';
import '../core/tmdb_media.dart';
import '../services/detail_rating_service.dart';
import '../services/external_meta_service.dart';
import '../services/tmdb_service.dart';
import '../services/ui_preferences_store.dart';
import '../state/detail_ratings_state.dart';
import '../state/detail_recommendation_state.dart';
import 'glass_widgets.dart';
import 'shell_navigation.dart';
import 'wallpaper_backdrop.dart';
import 'backdrop_scrim.dart';
import 'common.dart';
import 'detail_ratings_section.dart';
import 'detail_recommendations.dart';
import 'glass_chrome.dart';
import 'tmdb_detail_view.dart';
import 'tmdb_episode_detail.dart';
import 'tmdb_widgets.dart';

/// 纯 TMDB 详情页。
class TmdbDetailPage extends StatefulWidget {
  const TmdbDetailPage({
    super.key,
    required this.service,
    required this.identity,
    this.externalMeta,
    this.initialItem,
    this.onSearchSource,
    this.onOpenVideo,
    this.onCopyVideo,
    this.ratingService,
    this.omdbApiKey = '',
    this.mdblistApiKey = '',
    this.ratingSourceOrder,
    this.ratingMode = MetaFieldMode.aggregate,
    this.onOpenItem,
    this.onOpenItemAsync,
    this.initialViewMode = UiEpisodeViewMode.fallback,
    this.onViewModeChanged,
    this.aiRecommendations,

    this.recommendationDependencies,
    this.onSearchTitle,
  });

  final TmdbService service;
  final ExternalMetaService? externalMeta;

  /// 底部推荐行的依赖（AppState 注入）；为空时本页自建一份最小组件
  /// （仅 service + 默认缓存目录），保持既有构造调用方不用改。
  final DetailRecommendationDependencies? recommendationDependencies;

  /// 豆瓣作品没有 TMDB 身份时的按标题搜索回调。
  final ValueChanged<String>? onSearchTitle;

  /// 媒体身份（唯一入口，无站源 `Vod`）。
  final TmdbIdentity identity;

  /// 可选的列表项快照（用于首屏立即渲染头部）。
  final TmdbItem? initialItem;

  /// 「搜索站源」入口：把标题与身份提示交给调用方（跳搜索页）。
  final void Function(String title, TmdbIdentity identity)? onSearchSource;

  /// 相关视频打开（浏览器）。
  final Future<bool> Function(String url)? onOpenVideo;
  final Future<void> Function(String url)? onCopyVideo;

  /// 外部评分服务、API Key 与展示规则（本页不持有 AppState，沿用同一套依赖注入）。
  final DetailRatingService? ratingService;
  final String omdbApiKey;
  final String mdblistApiKey;
  final List<RatingSource>? ratingSourceOrder;
  final MetaFieldMode ratingMode;

  /// 相关推荐 / 人物作品点击（默认在当前页内继续打开 TMDB 详情）。
  final ValueChanged<TmdbItem>? onOpenItem;

  /// 人物作品跳转，可保留发起该操作的人物页上下文。
  final Future<void> Function(BuildContext context, TmdbItem item)?
  onOpenItemAsync;

  /// 选集视图模式的**初值**（`grid` / `list`，已归一化）。
  ///
  /// 本页不持有 `AppState`（构造参数只有 `service` / `identity` / 若干回调），
  /// 按同一条依赖注入风格，偏好由调用方读出来传进来、切换时通过
  /// [onViewModeChanged] 回调出去写盘——页面自己不认识偏好存储。
  final String initialViewMode;

  /// 视图模式切换回调（调用方写回偏好，`AppState.setEpisodeViewMode`）。
  final ValueChanged<String>? onViewModeChanged;

  /// 推荐区最下面的 AI 推荐行（由调用方注入 `AiRecommendationSection`）。
  ///
  /// 本页不持有 `AppState`，沿用 [onViewModeChanged] 的依赖注入风格：
  /// 推荐所需的状态留在调用方，本页只负责把它排到其它推荐行之后。
  final Widget? aiRecommendations;

  @override
  State<TmdbDetailPage> createState() => _TmdbDetailPageState();
}

class _TmdbDetailPageState extends State<TmdbDetailPage> {
  late final DetailRecommendationDependencies? _defaultRecommendations =
      widget.recommendationDependencies == null
      ? DetailRecommendationDependencies.fromServices(service: widget.service)
      : null;
  DetailRecommendationDependencies get _recommendationsDependencies =>
      widget.recommendationDependencies ?? _defaultRecommendations!;

  /// 当前作品的 TMDB 原始详情（喂给"猜你喜欢"的来源内嵌推荐）。
  Map<String, Object?>? _recommendationDetail;

  TmdbLoadPhase _phase = TmdbLoadPhase.idle;
  AppError? _error;
  TmdbDetailData? _data;
  TmdbDetailData? _enrichedData;
  int _metadataGeneration = 0;
  List<MetaFieldRule> _workRules = const [];
  final _backdropReadiness = TmdbBackdropReadiness();
  List<TmdbEpisodeCard> _episodeCards = const [];
  List<TmdbItem> _recommendations = const [];
  List<TmdbVideo> _videos = const [];
  int _selectedSeason = -1;
  List<int> _tmdbSeasons = const [];
  bool _episodesReversed = false;

  /// 剧集是否网格模式，初值来自调用方给的偏好。
  ///
  /// `late` 初始化器在 `initState` 之后才求值，因此能读 `widget`
  /// （与站点详情页同一写法）。
  late bool _episodeGridMode = widget.initialViewMode == UiEpisodeViewMode.grid;

  int _generation = 0;
  int _videoGeneration = 0;
  MetaFieldRule? _videoRule;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialItem != null) {
      _data = TmdbDetailData.fromItem(widget.initialItem!);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  /// 评分标签与页尾外链共用这一份查询。
  DetailRatingsController? _ratingsController;
  String? _ratingsOptionsKey;

  String _currentRatingsOptionsKey() =>
      '${widget.omdbApiKey.length}:${widget.omdbApiKey}|'
      '${widget.mdblistApiKey.length}:${widget.mdblistApiKey}|'
      '${widget.ratingSourceOrder?.map((source) => source.key).join(',') ?? '*'}';

  DetailRatings _syncRatings(DetailRatingRequest request) {
    final controller = _ratingsController ??= DetailRatingsController(
      service: widget.ratingService!,
      omdbApiKey: () => widget.omdbApiKey,
      mdblistApiKey: () => widget.mdblistApiKey,
    )..addListener(_onRatingsChanged);
    final optionsKey = _currentRatingsOptionsKey();
    if (controller.requestKey != request.cacheKey ||
        _ratingsOptionsKey != optionsKey) {
      _ratingsOptionsKey = optionsKey;
      controller.begin(request);
      unawaited(controller.load());
    }
    return controller.ratings;
  }

  void _onRatingsChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant TmdbDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ratingService != widget.ratingService) {
      _ratingsController?.dispose();
      _ratingsController = null;
      _ratingsOptionsKey = null;
    } else if (oldWidget.omdbApiKey != widget.omdbApiKey ||
        oldWidget.mdblistApiKey != widget.mdblistApiKey ||
        !listEquals(oldWidget.ratingSourceOrder, widget.ratingSourceOrder)) {
      _ratingsOptionsKey = null;
    }
    if (oldWidget.identity != widget.identity ||
        oldWidget.service != widget.service) {
      unawaited(_load());
      return;
    }
    if (_data == null) return;
    final providerChanged = oldWidget.externalMeta != widget.externalMeta ||
        oldWidget.mdblistApiKey != widget.mdblistApiKey;
    if (_phase == TmdbLoadPhase.ready &&
        (providerChanged || !listEquals(_workRules, _currentWorkRules))) {
      unawaited(_enrichMetadata());
    }
    if (providerChanged || !_sameVideoRule(_videoRule, _currentVideoRule)) {
      unawaited(_loadVideos(_generation, _selectedSeason));
    }
  }

  @override
  void dispose() {
    _backdropReadiness.dispose();
    _ratingsController?.dispose();
    _ratingsController = null;
    // 自建的那份依赖随页面一起关闭，避免遗留速率闸计时器。
    if (widget.recommendationDependencies == null) {
      _defaultRecommendations?.close();
    }
    _disposed = true;
    _generation++;
    _videoGeneration++;
    super.dispose();
  }

  Future<void> _load() async {
    if (_disposed) return;
    final generation = ++_generation;
    _videoGeneration++;
    _metadataGeneration++;
    setState(() {
      _enrichedData = null;
      _phase = TmdbLoadPhase.loading;
      _error = null;
      _data = widget.initialItem == null
          ? null
          : TmdbDetailData.fromItem(widget.initialItem!);
      _episodeCards = const [];
      _videos = const [];
    });
    try {
      final snapshot =
          widget.initialItem ??
          TmdbItem(
            tmdbId: widget.identity.tmdbId,
            mediaType: widget.identity.mediaType,
            title: '',
          );
      final detail = await widget.service.detail(
        snapshot,
        includeRelated: true,
      );
      if (_disposed || generation != _generation) return;
      final config = widget.service.config;
      final data = TmdbDetailData.fromDetail(
        detail,
        imageBase: config.imageBase,
        backdropBase: config.backdropBase,
        item: snapshot,
      );
      final seasons = data.seasons.map((season) => season.number).toList();
      final selected = seasons.isEmpty ? -1 : _defaultSeasonOf(seasons);
      setState(() {
        _data = data;
        _recommendationDetail = detail;
        _tmdbSeasons = seasons;
        _selectedSeason = selected;
        _episodesReversed = false;
        _recommendations = dedupeItems([
          ...widget.service.recommendationsFromDetail(detail),
          ...widget.service.similarFromDetail(detail),
        ]);
        _phase = TmdbLoadPhase.ready;
      });
      if (selected >= 0) {
        unawaited(_loadEpisodes(generation, selected));
      }
      unawaited(_loadVideos(generation, selected));
      unawaited(_enrichMetadata());
    } on TmdbCancelledException {
      if (_disposed || generation != _generation) return;
      setState(() => _phase = TmdbLoadPhase.idle);
    } on TmdbAuthException catch (error) {
      if (_disposed || generation != _generation) return;
      setState(() {
        _error = AppError(
          AppErrorKind.tmdbAuth,
          'TMDB 鉴权失败',
          detail: error.message,
          statusCode: error.statusCode,
        );
        _phase = TmdbLoadPhase.failed;
      });
    } on AppError catch (error) {
      if (_disposed || generation != _generation) return;
      setState(() {
        _error = error;
        _phase = TmdbLoadPhase.failed;
      });
    } catch (error) {
      if (_disposed || generation != _generation) return;
      setState(() {
        _error = AppError(
          AppErrorKind.tmdbNetwork,
          'TMDB 请求失败',
          detail: '$error',
          retryable: true,
        );
        _phase = TmdbLoadPhase.failed;
      });
    }
  }

  List<MetaFieldRule> get _currentWorkRules {
    final external = widget.externalMeta;
    if (external == null || !external.isEnabled) return const [];
    final rules = external.pipeline;
    return MetaField.values
        .where(MetaPipeline.supportsSource)
        .map(rules.ruleOf)
        .toList();
  }

  // 先展示 TMDB，再按字段规则补充资料，不让外部请求阻塞首屏。
  Future<void> _enrichMetadata() async {
    final request = ++_metadataGeneration;
    _workRules = _currentWorkRules;
    _enrichedData = null;
    final external = widget.externalMeta;
    final data = _data;
    if (external == null || _workRules.isEmpty || data == null) return;
    final enriched = await external.enrichTmdb(data, widget.identity);
    if (_disposed || request != _metadataGeneration || enriched == null) return;
    setState(() => _enrichedData = enriched);
  }

  Future<void> _loadEpisodes(int generation, int season) async {
    final item = widget.initialItem;
    if (item == null || season < 0) return;
    try {
      final episodes = await widget.service.seasonEpisodes(item, season);
      if (_disposed || generation != _generation) return;
      setState(() {
        _episodeCards = TmdbEpisodeCards.fromMetadata(episodes);
      });
    } catch (_) {
      if (_disposed || generation != _generation) return;
      setState(() => _episodeCards = const []);
    }
  }

  MetaFieldRule get _currentVideoRule {
    final external = widget.externalMeta;
    if (external == null) {
      return const MetaFieldRule(
        field: MetaField.videos,
        mode: MetaFieldMode.priority,
        order: [MetaSourceKind.tmdb],
      );
    }
    final rule = external.pipeline.ruleOf(MetaField.videos);
    return external.isEnabled
        ? rule
        : rule.copyWith(
            order: rule.order
                .where((source) => source == MetaSourceKind.tmdb)
                .toList(),
          );
  }

  static bool _sameVideoRule(MetaFieldRule? a, MetaFieldRule b) =>
      a != null && a.mode == b.mode && listEquals(a.order, b.order);

  Future<void> _loadVideos(int generation, int season) async {
    final data = _data;
    if (data == null || _disposed || generation != _generation) return;
    final request = ++_videoGeneration;
    final rule = _currentVideoRule;
    _videoRule = rule;
    final external = widget.externalMeta;
    final service = widget.service;
    final item = TmdbItem(
      tmdbId: widget.identity.tmdbId,
      mediaType: widget.identity.mediaType,
      title: data.title,
    );
    final isAnimationGenre = data.genres.any((g) {
      final lower = g.toLowerCase();
      return lower.contains('动画') ||
          lower.contains('動畫') ||
          lower.contains('animation');
    });
    final query = MetaQuery(
      title: data.title,
      aliases: [data.originalTitle],
      year: int.tryParse(data.yearLabel) ?? 0,
      isTv: data.isTv,
      episodeCount: data.episodeCount,
      sourceKind: isAnimationGenre
          ? SourceKind.animation
          : (data.genres.isNotEmpty
                ? SourceKind.liveAction
                : SourceKind.unknown),
    );
    var douban = const <TmdbVideo>[];
    var tmdb = const <TmdbVideo>[];
    var mdblist = const <TmdbVideo>[];
    bool current() =>
        !_disposed && generation == _generation && request == _videoGeneration;
    setState(() => _videos = const []);

    Future<void> load(MetaSourceKind source) async {
      if (!current()) return;
      var videos = const <TmdbVideo>[];
      try {
        videos = switch (source) {
          MetaSourceKind.douban =>
            await external?.doubanVideos(query) ?? const [],
          MetaSourceKind.mdblist =>
            await external?.mdblistVideos(identity: widget.identity) ?? const [],
          MetaSourceKind.tmdb => await service.videos(
            item,
            seasonNumber: season >= 0 ? season : null,
          ),
          _ => const [],
        };
      } catch (_) {
        // 每个来源独立失败，不清除已取得的其他来源。
      }
      if (!current()) return;
      if (source == MetaSourceKind.douban) douban = videos;
      if (source == MetaSourceKind.tmdb) tmdb = videos;
      if (source == MetaSourceKind.mdblist) mdblist = videos;
      setState(() {
        _videos = selectRelatedVideos(
          rule, douban: douban, tmdb: tmdb, mdblist: mdblist,
        );
      });
    }

    if (rule.mode == MetaFieldMode.priority) {
      for (final source in rule.order) {
        await load(source);
        if (!current() || _videos.isNotEmpty) break;
      }
    } else {
      await Future.wait(rule.order.map(load));
    }
  }

  Future<void> _selectSeason(int season) async {
    if (_disposed ||
        !_tmdbSeasons.contains(season) ||
        season == _selectedSeason) {
      return;
    }
    setState(() {
      _selectedSeason = season;
      _episodeCards = const [];
    });
    unawaited(_loadEpisodes(_generation, season));
    await _loadVideos(_generation, season);
  }

  /// 默认选中季度：优先第一个**正片**季度（特别篇不作为默认）。
  static int _defaultSeasonOf(List<int> seasons) {
    for (final season in seasons) {
      if (season > 0) return season;
    }
    return seasons.first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _enrichedData ?? _data;
    final backdropUrls = data?.backdropUrls ?? const <String>[];
    _backdropReadiness.resetFor(backdropUrls, fallbackUrl: data?.posterUrl);
    final search = TextButton.icon(
      key: const ValueKey('tmdb-search-source'),
      icon: const Icon(Icons.search),
      label: const Text('搜索站源'),
      onPressed: data == null || data.title.isEmpty
          ? null
          : () => widget.onSearchSource?.call(data.title, widget.identity),
    );
    final content = switch (_phase) {
      TmdbLoadPhase.idle || TmdbLoadPhase.loading =>
        data == null ? const LoadingBlock() : _buildContent(context, data),
      // 有首屏快照时仍渲染正文：底部推荐行（尤其豆瓣）不依赖 TMDB 凭据。
      TmdbLoadPhase.disabled when data != null => _buildContent(context, data),
      TmdbLoadPhase.disabled => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '未配置 TMDB（不影响站源浏览与播放）',
            key: const ValueKey('tmdb-only-disabled'),
            style: theme.textTheme.bodyLarge,
          ),
        ),
      ),
      TmdbLoadPhase.failed when data != null => _buildContent(context, data),
      TmdbLoadPhase.failed => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                describeTmdbFailure(_error),
                key: const ValueKey('tmdb-only-error'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge,
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('tmdb-only-retry'),
                onPressed: _load,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      ),
      TmdbLoadPhase.ready => _buildContent(context, data),
    };

    return ShellNavigationPage(
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: PreferredSize(
          preferredSize: Size.fromHeight(
            AppBarTheme.of(context).toolbarHeight ?? kToolbarHeight,
          ),
          child: ValueListenableBuilder<bool>(
            valueListenable: _backdropReadiness,
            builder: (context, hasBackdrop, _) {
              final theme = Theme.of(context);
              final hasAppArtwork =
                  context.findAncestorWidgetOfExactType<WallpaperBackdrop>() !=
                  null;
              return Theme(
                data: hasBackdrop ? glassChromeControlTheme(theme) : theme,
                child: AppBar(
                  backgroundColor: hasBackdrop || hasAppArtwork
                      ? Colors.transparent
                      : theme.colorScheme.surface,
                  surfaceTintColor: Colors.transparent,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  flexibleSpace: hasBackdrop || hasAppArtwork
                      ? const IgnorePointer(
                          child: SizedBox.expand(
                            child: BackdropScrim(
                              kind: BackdropScrimKind.toolbar,
                            ),
                          ),
                        )
                      : null,
                  title: Text(
                    data?.title.isNotEmpty == true ? data!.title : 'TMDB 详情',
                  ),
                  actions: [search],
                ),
              );
            },
          ),
        ),
        body: Builder(
          builder: (context) => Stack(
            fit: StackFit.expand,
            children: [
              if (data != null)
                Positioned.fill(
                  child: TmdbDetailBackdrop(
                    urls: backdropUrls,
                    fallbackUrl: data.posterUrl,
                    readiness: _backdropReadiness,
                  ),
                ),
              // Extend only the fixed backdrop; foreground keeps the original viewport.
              Padding(
                padding: EdgeInsets.only(
                  top: MediaQuery.paddingOf(context).top,
                ),
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: data == null
                      ? GlassPane(blurBackdrop: false, child: content)
                      : content,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, TmdbDetailData? data) {
    if (data == null) return const SizedBox.shrink();
    final ratingRequest = DetailRatingRules.fromDetailMap(
      _recommendationDetail,
      tmdbId: data.tmdbId > 0 ? data.tmdbId : widget.identity.tmdbId,
      title: data.title,
      mediaType: data.mediaType,
    );
    final ratings = widget.ratingService == null
        ? const DetailRatings()
        : _syncRatings(ratingRequest);
    return SingleChildScrollView(
      padding: EdgeInsets.only(
        bottom: ShellNavigationPage.bottomInsetOf(context),
      ),
      child: TmdbDetailView(
        ratingTags: DetailRatingTags(
          ratings: ratings,
          tmdbRating: data.rating,
          sourceOrder: widget.ratingSourceOrder,
          mode: widget.ratingMode,
        ),
        // 图片由上面的固定背景负责，视图内部不再画（否则重复解码，
        // 且两层同图不同框比会在交界处错位）。
        paintBackdrop: false,
        data: data,
        platformLabel: playbackPlatformLabel(networks: data.networks),
        seasons: data.seasons,
        selectedSeason: _selectedSeason,
        selectableSeasons: _tmdbSeasons,
        onSeasonChanged: (season) => _selectSeason(season),
        episodeKeyPrefix: 'tmdb-only-episode',
        episodeTitle: '剧集',
        reversed: _episodesReversed,
        gridMode: _episodeGridMode,
        onToggleReversed: () =>
            setState(() => _episodesReversed = !_episodesReversed),
        onToggleGridMode: _toggleEpisodeGridMode,
        // 纯 TMDB 页没有播放按钮（`04` §6.2）：动作改为「搜索站源」。
        episodeActionLabel: '搜索站源',
        episodeCards: _episodeCards,
        // 信息表退场（2026-10-22 用户反馈）：`语言` 已进 hero 标签行。
        // 底部三行推荐（猜你喜欢 / 个性推荐·TMDB / 个性推荐·豆瓣）：
        // 非空即接管旧的"相关推荐"海报墙，两处不会重复。
        recommendationBottom: DetailRecommendations(
          dependencies: _recommendationsDependencies,
          current: RecommendationSeed(
            title: data.title,
            tmdbId: widget.identity.tmdbId,
            mediaType: widget.identity.mediaType,
          ),
          detail: _recommendationDetail,
          onOpenItem: _openItem,
          onSearchTitle: widget.onSearchTitle,
          trailing: widget.aiRecommendations,
        ),
        recommendations: _recommendations,
        videos: _videos,
        metadataBadge: '元数据季度 · 不可直接播放',
        onEpisodeTap: (_, card) {
          if (data.title.isEmpty) return;
          widget.onSearchSource?.call(data.title, widget.identity);
        },
        onEpisodeLongPress: (_, card) => showTmdbEpisodeDetails(
          context,
          card: card,
          ratingService: widget.ratingService,
          omdbApiKey: widget.omdbApiKey,
          mdblistApiKey: widget.mdblistApiKey,
          ratingSourceOrder: widget.ratingSourceOrder,
          ratingMode: widget.ratingMode,
          recommendationDependencies: _recommendationsDependencies,
          onSearchTitle: widget.onSearchTitle,
          onSearchSource: widget.onSearchSource,
          onOpenItem: _openItem,
          onOpenItemAsync: widget.onOpenItemAsync,
          service: widget.service,
          externalMeta: widget.externalMeta,
          item: TmdbItem(
            tmdbId: widget.identity.tmdbId,
            mediaType: widget.identity.mediaType,
            title: data.title,
          ),
          actionLabel: '搜索站源',
          onAction: () {
            if (data.title.isEmpty) return;
            widget.onSearchSource?.call(data.title, widget.identity);
          },
          onPersonTap: _openPerson,
        ),
        onPersonTap: (person) => _openPerson(person),
        onRecommendationTap: (item) => _openItem(item),
        onOpenVideo: widget.onOpenVideo,
        onCopyVideo: widget.onCopyVideo,
        ratingLinks: DetailRatingsSection(
          request: ratingRequest,
          ratings: ratings,
          sourceOrder: widget.ratingSourceOrder,
          onOpen: widget.onOpenVideo,
          onCopy: widget.onCopyVideo,
          keyPrefix: 'tmdb-only-ratings',
        ),
      ),
    );
  }

  /// 切换「列表 / 网格」，并把新值交给调用方写回偏好。
  ///
  /// 本页自己没有偏好存储（见 [TmdbDetailPage.initialViewMode]）：先本地生效，
  /// 再回调写盘，两者顺序不能反过来——写盘是异步的，等它回来再切换会让点击有延迟感。
  void _toggleEpisodeGridMode() {
    final next = !_episodeGridMode;
    setState(() => _episodeGridMode = next);
    widget.onViewModeChanged?.call(
      next ? UiEpisodeViewMode.grid : UiEpisodeViewMode.list,
    );
  }

  void _openPerson(TmdbPerson person) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TmdbPersonPage(
          service: widget.service,
          person: person,
          onOpenItemAsync: (actionContext, item) async {
            final openWithContext = widget.onOpenItemAsync;
            if (openWithContext != null) {
              await openWithContext(actionContext, item);
              return;
            }
            final external = widget.onOpenItem;
            if (external != null) {
              external(item);
              return;
            }
            _openItem(item, actionContext: actionContext);
          },
        ),
      ),
    );
  }

  void _openItem(TmdbItem item, {BuildContext? actionContext}) {
    final external = widget.onOpenItem;
    if (external != null) {
      external(item);
      return;
    }
    final identity = item.identity;
    if (identity == null) {
      widget.onSearchTitle?.call(item.title);
      return;
    }
    Navigator.of(actionContext ?? context).push(
      MaterialPageRoute<void>(
        builder: (_) => TmdbDetailPage(
          service: widget.service,
          externalMeta: widget.externalMeta,
          identity: identity,
          initialItem: item,
          // 二级页沿用同一份评分服务与 Key：再 new 一个会让同一部作品查两次。
          ratingService: widget.ratingService,
          omdbApiKey: widget.omdbApiKey,
          mdblistApiKey: widget.mdblistApiKey,
          ratingSourceOrder: widget.ratingSourceOrder,
          ratingMode: widget.ratingMode,
          recommendationDependencies: _recommendationsDependencies,
          onSearchTitle: widget.onSearchTitle,
          onSearchSource: widget.onSearchSource,
          onOpenVideo: widget.onOpenVideo,
          onCopyVideo: widget.onCopyVideo,
          onOpenItem: widget.onOpenItem,
          onOpenItemAsync: widget.onOpenItemAsync,
          // 页内继续打开下一部作品时沿用当前视图模式，并把写盘能力继续往下传：
          // 否则用户在二级页切换后偏好不会落盘，返回后又被初值覆盖。
          initialViewMode: _episodeGridMode
              ? UiEpisodeViewMode.grid
              : UiEpisodeViewMode.list,
          onViewModeChanged: widget.onViewModeChanged,
        ),
      ),
    );
  }
}
