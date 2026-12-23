/// TMDB 详情页状态（`docs/phase4/design/04` §2.2）。
///
/// `ChangeNotifier`，供详情页订阅。负责：
/// - 匹配 → 详情 → 季度 → 剧集的加载编排；
/// - **代际（generation）**防迟到响应（对齐 Phase 3 的详情竞态处理）；
/// - 加载阶段与错误隔离（TMDB 失败不影响线路与选集）。
///
/// 关键契约：
/// - 离开页面时 `dispose()` 取消在途请求并清空状态；
/// - 迟到响应**必须丢弃**（`04` §2.2）；
/// - TMDB 失败只影响 TMDB 区块（`04` §3.4）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_error.dart';
import '../core/playback.dart';
import '../core/protocol.dart';
import '../core/tmdb_config.dart';
import '../core/tmdb_detail_model.dart';
import '../core/tmdb_identity.dart';
import '../core/tmdb_media.dart';
import '../core/tmdb_season.dart';
import '../core/tmdb_title.dart';
import '../core/tmdb_source_payload.dart';
import '../services/tmdb_enrichment_service.dart';
import '../services/tmdb_identity_service.dart';
import '../services/tmdb_season_service.dart';
import '../services/tmdb_service.dart';
import '../ui/tmdb_widgets.dart' show TmdbLoadPhase;
import '../ui/detail_metadata_projection.dart';

/// TMDB 详情页状态。
class TmdbState extends ChangeNotifier {
  TmdbState({
    required TmdbConfig Function() config,
    required TmdbService service,
    required TmdbIdentityService identityService,
    required TmdbSeasonService seasonService,
    required TmdbEnrichmentService enrichmentService,
    bool Function()? isCurrentRun,
    bool Function()? videosEnabled,
    bool Function()? deferVideoRequests,
    void Function(String siteKey, String vodId, TmdbItem item)? onMatched,
  }) : _config = config,
       _service = service,
       _identityService = identityService,
       _seasonService = seasonService,
       _enrichmentService = enrichmentService,
       _isCurrentRun = isCurrentRun ?? _alwaysCurrent,
       _videosEnabled = videosEnabled ?? _alwaysCurrent,
       _deferVideoRequests = deferVideoRequests ?? (() => false),
       _onMatched = onMatched;

  static bool _alwaysCurrent() => true;

  /// 外部运行号是否仍然有效（由 `AppState` 提供，对应详情运行号）。
  ///
  /// 用于「返回列表 → 点另一部剧」时丢弃迟到的 TMDB 响应（`04` §2.2）。
  final bool Function() _isCurrentRun;
  final bool Function() _videosEnabled;
  final bool Function() _deferVideoRequests;

  /// 匹配命中后的回调（`AppState` 用它把身份回写到历史行）。
  ///
  /// 详情页匹配成功后身份只落在 `tmdb_matches`，历史行的 `tmdb_id` 仍是 0；
  /// 首页与历史页读的都是历史行，于是会出现「详情页明明有匹配，首页却没有
  /// 背景与简介」。命中时通知一次，回写由数据层负责。
  final void Function(String siteKey, String vodId, TmdbItem item)? _onMatched;

  // ignore_for_file: prefer_initializing_formals
  final TmdbConfig Function() _config;
  final TmdbService _service;
  final TmdbIdentityService _identityService;
  final TmdbSeasonService _seasonService;
  final TmdbEnrichmentService _enrichmentService;

  // -------------------------------------------------------------------------
  // 状态字段
  // -------------------------------------------------------------------------

  TmdbLoadPhase _phase = TmdbLoadPhase.idle;
  AppError? _error;
  TmdbMatchResult? _matchResult;
  Map<String, Object?>? _detail;
  Resolution? _resolution;
  List<int> _availableSeasons = const [];
  int _selectedSeason = -1;
  Map<int, int> _seasonEpisodeCounts = const {};
  List<TmdbEpisode> _episodes = const [];

  /// 已聚合的**各季**剧集元数据（`季号 -> 该季完整集列表`）。
  ///
  /// 为什么需要它：[_episodes] 只装**当前选中的那一季**，而导航源补卡
  /// （`EpisodeSupplementPolicy.build`）要按季集号把站源集对到 TMDB 的
  /// (季, 集) 上，必须拿到**每一季**的完整列表才判断得了「这一集落在哪一季」。
  /// 它属**作品维度**（不随线路/选季变化），因此只在换作品时清空。
  Map<int, List<TmdbEpisode>> _episodesBySeason = const {};
  final _pendingSeasons = <int, Future<List<TmdbEpisode>>>{};

  /// 本次加载的站点是否为**导航源**（`site.indexs == 1`）。
  ///
  /// 为什么状态层要知道这件事：导航源把一部剧摊平成一条线性线路，季集归属
  /// 全靠集名文本，只有它走「以 TMDB 全集为准补卡」这条路径；普通站点一律
  /// 保持既有出卡逻辑（线路有几集出几张卡），行为不得有任何变化。
  bool _navSource = false;
  List<TmdbPerson> _cast = const [];
  List<TmdbPerson> _creators = const [];
  List<TmdbItem> _recommendations = const [];
  List<TmdbVideo> _videos = const [];
  int _videosRequest = 0;
  int _videoPipelineGeneration = -1;
  bool _videoRequestInFlight = false;
  int _videoFallbackGeneration = -1;
  List<String> _photos = const [];
  bool _busy = false;

  int _generation = 0;
  int? _allSeasonsInFlightGeneration;
  int _metadataGeneration = 0;
  int _configId = 0;
  String _siteKey = '';
  String _vodId = '';
  String _sourceTitle = '';

  /// 当前详情页的站源条目（供 UI 读取原始字段）。
  Vod? _vod;
  TmdbSourceLine? _activeLine;
  TmdbSeasonSourceScope? _seasonSourceScope;
  bool _disposed = false;
  TmdbSourcePayload? _sourcePayload;
  final Set<String> _sourceFilled = {};
  TmdbConfig? _loadConfig;
  static const _sourceInitial = {
    'core',
    'credits',
    'images',
    'external_ids',
    'videos',
    'recommendations',
    'similar',
  };

  TmdbLoadPhase get phase => _phase;
  AppError? get error => _error;
  TmdbMatchResult? get matchResult => _matchResult;
  Map<String, Object?>? get detail => _detail;
  TmdbSourcePayload? get sourcePayload => _sourcePayload;
  Resolution? get resolution => _resolution;
  List<int> get availableSeasons => _availableSeasons;
  int get selectedSeason => _selectedSeason;
  Map<int, int> get seasonEpisodeCounts => _seasonEpisodeCounts;
  List<TmdbEpisode> get episodes => _episodes;

  /// 已聚合的各季剧集元数据（`季号 -> 该季完整集列表`）。
  ///
  /// 未聚合（非导航源 / 尚未调用 [ensureAllSeasonEpisodes] / 全部季都失败）
  /// 时为空 Map，**永不返回 null**：调用方要能无条件喂给补卡策略。
  Map<int, List<TmdbEpisode>> get episodesBySeason => _episodesBySeason;

  /// 本次加载的站点是否为导航源（`site.indexs == 1`）。
  ///
  /// 默认 `false`：没有调用方声明时，一切按普通站点处理。
  bool get isNavSource => _navSource;
  List<TmdbPerson> get cast => _cast;
  List<TmdbPerson> get creators => _creators;
  List<TmdbItem> get recommendations => _recommendations;
  List<TmdbVideo> get videos => _videosEnabled() ? _videos : const [];

  bool get videosPending =>
      _videosEnabled() &&
      _valid(_generation) &&
      (_videoRequestInFlight ||
          (_videoPipelineGeneration == _generation &&
              _phase != TmdbLoadPhase.disabled));

  bool get videoRequestsDeferred =>
      _videosEnabled() &&
      _deferVideoRequests() &&
      _videoFallbackGeneration != _generation;
  List<String> get photos => _photos;
  bool get busy => _busy;
  int get generation => _generation;
  int get metadataGeneration => _metadataGeneration;
  bool get isDisposed => _disposed;

  /// 当前站源条目（未加载时为 `null`）。
  Vod? get vod => _vod;

  /// 当前线路的季度解析输入（供手动绑定使用）。
  TmdbSourceLine? get sourceLine => _activeLine;

  TmdbSeasonSourceScope? get seasonSourceScope => _seasonSourceScope;

  /// 当前 TMDB 数据归属的作品 id（详情页的**渲染归属门**）。
  ///
  /// 为什么需要它：`AppState.clearDetail` 不再清 TMDB（否则第二次进同一部剧必然
  /// 先渲染一帧站源「原始模式」再等 TMDB 回来重渲染），于是内存里可能还留着
  /// **上一部剧**的作品维度数据。详情页必须先问一句「这份数据是不是本页影片的」，
  /// 不是就整块按「无 TMDB」降级，否则上一部剧的海报/演职人员/季集数字会串过来。
  String get vodId => _vodId;

  /// 保留的 TMDB 数据是否属于 [vodId] 这部作品（归属门的判据）。
  bool belongsTo(String vodId, {String? siteKey, String? sourceTitle}) =>
      _vodId == vodId &&
      (siteKey == null || _siteKey == siteKey) &&
      (sourceTitle == null || _sourceTitle == sourceTitle);

  /// 详情页全部线路（详情页切换线路时用）。
  List<VodPlayLine> _playLines = const [];
  List<VodPlayLine> get playLines => _playLines;

  /// 按 `flag` 取线路；未找到返回 `null`。
  VodPlayLine? lineByFlag(String flag) {
    for (final line in _playLines) {
      if (line.flag == flag) return line;
    }
    return null;
  }

  /// 「按集号自动切片」是否可用（`04` §5.2）。
  ///
  /// 仅在 TMDB 季集数能完整覆盖线路集数时为真；否则弹窗中该项必须禁用。
  bool get canAutoSlice {
    if (_seasonEpisodeCounts.length < 2) return false;
    final ordered = _seasonEpisodeCounts.keys.toList()..sort();
    final segments = completeSeasonSegments(ordered, _seasonEpisodeCounts);
    if (segments.length < 2) return false;
    final line = _activeLine;
    if (line == null) return false;
    return segments.last.sourceEpisodeEndIndex + 1 == line.episodeCount;
  }

  /// 切换当前线路（`04` §4.3：切换线路必须重新解析可播放季度）。
  ///
  /// [preferredSeason] 是用户的**季度意图**（通常传切换前的 `selectedSeason`）。
  /// 为什么必须传：换线路后 `_selectedSeason` 会被重置，若不给意图，
  /// 解析器会回落到默认季（第一条正片季）。当新线路只有别的季度时
  /// （例如「线路一 S1+S2」切到「只有 S2 的线路二」），默认季在该线路上
  /// **一集都没有** → 剧集区空白。用户看到的就是「点了线路什么都不显示」。
  /// 传意图后解析器会优先满足它，满足不了才回落。
  void selectLine(
    String flag, {
    int preferredSeason = -1,
    TmdbSeasonSourceScope? seasonSourceScope,
  }) {
    if (_disposed) return;
    final line = lineByFlag(flag);
    if (line == null) return;
    if (_activeLine?.flagKey == flag) return;
    // 切走之前，把当前线路选定的季度记下来，回来时恢复（见 _lineSeasonMemory）。
    _rememberLineSeason(_selectedLineFlag, _selectedSeason);
    _selectedLineFlag = flag;
    _seasonSourceScope = seasonSourceScope ?? _seasonSourceScope;
    _activeLine = sourceLineOf(
      line,
      0,
      unique: _isFlagUnique(flag),
      seasonSourceScope: _seasonSourceScope,
    );
    // 线路变了 → 旧季度的剧集元数据不再适用
    _episodes = const [];
    _selectedSeason = -1;
    _availableSeasons = const [];
    _resolution = null;
    // 季度意图优先级：该线路的**记忆** > 调用方给的当前季度 > 无。
    // 记忆优先，因为它是「用户在这条线路上上次看的那一季」，比「另一条线路
    // 的当前季度」更贴合意图（两条线路可能覆盖不同季度）。
    final remembered = rememberedSeasonOfLine(flag);
    _preferredSeason = remembered >= 0 ? remembered : preferredSeason;
    notifyListeners();
  }

  /// 当前选定的线路 `flag`（供 `loadForVod` 在重新加载时保留选择）。
  String _selectedLineFlag = '';

  /// **每条线路**上次选定的季度（`flag -> season`）。
  ///
  /// 为什么需要（用户反馈 2026-10-08：「选集卡片没有记忆，我切换到其他线路后
  /// 又会重新转换一次」）：季度是**线路级**的（`02` §2.2），同一部剧的不同线路
  /// 可能只覆盖不同季度。用户在线路 A 选了 S2、切到线路 B、再切回 A 时，
  /// 期望仍停在 S2；早期实现每次换线路都重跑季度解析并回落到默认季（S1），
  /// 于是「又转换一次」，选集卡片跳回第一季。
  ///
  /// 上限 [maxRememberedLineSeasons] 条：详情页线路数量有限（实测站点最多
  /// 十几条），但防御异常配置导致的无限增长。
  final Map<String, int> _lineSeasonMemory = {};

  /// 线路季度记忆的上限。
  static const int maxRememberedLineSeasons = 64;

  /// 记录某条线路当前选定的季度。
  void _rememberLineSeason(String flag, int season) {
    if (flag.isEmpty || season < 0) return;
    if (_lineSeasonMemory.length >= maxRememberedLineSeasons &&
        !_lineSeasonMemory.containsKey(flag)) {
      _lineSeasonMemory.remove(_lineSeasonMemory.keys.first);
    }
    _lineSeasonMemory[flag] = season;
  }

  /// 取某条线路上次选定的季度（`-1` 表示无记忆）。
  int rememberedSeasonOfLine(String flag) =>
      flag.isEmpty ? -1 : (_lineSeasonMemory[flag] ?? -1);

  /// 线路季度记忆快照（测试与诊断用）。
  Map<String, int> get lineSeasonMemory => Map.unmodifiable(_lineSeasonMemory);

  /// 切换线路时携带的**季度意图**（`-1` 表示无意图）。
  ///
  /// 由 [selectLine] 写入、由 [loadDetail] 消费后清零：它只在「换线路后
  /// 那一次季度解析」里生效，不应污染后续的季度切换。
  int _preferredSeason = -1;

  /// 取出并清除季度意图（只生效一次）。
  int takePreferredSeason() {
    final value = _preferredSeason;
    _preferredSeason = -1;
    return value;
  }

  /// 详情页某条线路对应的绑定键（`04` §2.3）。
  ///
  /// 与 [selectLine] / [sourceLineOf] 用**同一套唯一性判定**，因此 UI 可以
  /// 直接用它判断「这一条线路是不是 TMDB 当前解析的线路」，不会因为
  /// `#index` 后缀规则不一致而永远判否（实测缺陷：剧集剧照整块不生效）。
  String flagKeyForLine(VodPlayLine line) =>
      flagKeyOf(line, 0, unique: _isFlagUnique(line.flag));

  bool _isFlagUnique(String flag) {
    var count = 0;
    for (final line in _playLines) {
      if (line.flag == flag) count++;
    }
    return count == 1;
  }

  TmdbItem? get item => switch (_matchResult) {
    TmdbMatchHit(:final record) => record.toItem(),
    _ => null,
  };

  TmdbIdentity? get identity => item?.identity;

  SeasonScope get scope => _resolution?.scope ?? const UnknownSeason();

  /// 是否已匹配（用于渲染 TMDB 区块）。
  bool get hasMatch => _matchResult is TmdbMatchHit;

  /// 站点是否被规则禁用（`01` §6.1）。
  ///
  /// 站点禁用时 TMDB 区块整块不渲染——用户明确表达了「这个站不要 TMDB」，
  /// 再给入口只会是噪音。
  bool get siteDisabled {
    final result = _matchResult;
    return result is TmdbMatchDisabled && result.isSiteDisabled;
  }

  /// 是否尚未配置凭据（`03` §5.2）。
  ///
  /// 未配置**必须仍然渲染入口**：这是用户第一次启用 TMDB 的唯一时机。
  /// 早期版本把 notConfigured 与 siteDisabled 一起判为「不渲染」，导致
  /// 全新安装的发布包里详情页没有任何 TMDB 区块、也没有进入设置页的入口。
  bool get notConfigured {
    final result = _matchResult;
    return result is TmdbMatchDisabled && result.isNotConfigured;
  }

  /// TMDB 区块是否应渲染（`04` §3.1）。
  ///
  /// 只有「站点被禁用」不渲染；「未配置」渲染状态条 + [去设置] 入口，
  /// 否则用户永远无法进入 TMDB 设置页。
  bool get shouldRender => _phase != TmdbLoadPhase.idle && !siteDisabled;

  /// 季度导航是否需要显示切换控件（> 1 季）。
  bool get hasSeasonSwitcher => _availableSeasons.length > 1;

  /// 评分文案（`04` §3.2）。
  String get ratingText => TmdbEnrichmentService.ratingText(
    tmdbRating: item?.tmdbRating ?? 0,
    matched: hasMatch,
  );

  // -------------------------------------------------------------------------
  // 展示模型（`04` §3、§4.2：海报 / 导演 / 剧照卡片 / 动态背景）
  // -------------------------------------------------------------------------

  final _detailProjection = DetailMetadataProjection();

  /// 详情页展示模型（海报、背景图、剧照、演职人员、导演、类型…）。
  ///
  /// 未匹配或详情未就绪时退化为 `item` 快照（只有标题/海报/评分），
  /// 使头部至少能渲染，不会因缺少详情而空白。
  TmdbDetailData? get detailData {
    final config = _config();
    return _detailProjection.resolve(
      item: item,
      detail: _detail,
      imageBase: config.imageBase,
      backdropBase: config.backdropBase,
      episodes: _episodes,
    );
  }

  /// 动态背景图列表（剧集海报/剧照）。
  List<String> get backdropUrls => detailData?.backdropUrls ?? const [];

  /// 展示用季度（含季海报与集数）。
  List<TmdbSeasonInfo> get seasons => detailData?.seasons ?? const [];

  /// 当前季度的 TMDB 集元数据（按集号索引）。
  Map<int, TmdbEpisode> get episodeMetadataByNumber => {
    for (final episode in _episodes) episode.number: episode,
  };

  /// 把**已过滤**的剧集列表渲染为海报卡片（季度过滤后的子集）。
  ///
  /// 与 [episodeCardsForLine] 的区别：季度过滤会先缩小集列表，卡片必须与
  /// **实际渲染的集**一一对应，否则会出现「卡片比集多」的补集假象。
  ///
  List<TmdbEpisodeCard> episodeCardsForEpisodes(
    List<VodEpisode> episodes, {
    int? seasonNumber,
    bool includeMetadata = true,
  }) {
    // 线路隔离（`04` §4.3）：非当前线路不得套用当前季度的集元数据，
    // 否则会把别的线路的剧照/集标题贴到这条线路上（跨线路串图）。
    final metadata = includeMetadata
        ? episodeMetadataByNumber
        : const <int, TmdbEpisode>{};
    return TmdbEpisodeCards.build(
      sourceNames: episodes.map((episode) => episode.name).toList(),
      metadataByNumber: metadata,
      seasonNumber: seasonNumber ?? _selectedSeason,
      // 不再按顺序把 `photoUrls`（本剧的零散剧照/背景）摊到每一集：那张图
      // 不是该集剧照，贴上去等于把「无关剧照」标成集专属画面。缺图交给
      // UI 回退到**本剧海报**（`PosterImage.fallbackUrl`），语义才是诚实的。
    );
  }

  /// 当前季度的 TMDB 剧集卡片（纯 TMDB 详情页用，不涉及线路）。
  List<TmdbEpisodeCard> get episodeCards =>
      TmdbEpisodeCards.fromMetadata(_episodes);

  // -------------------------------------------------------------------------
  // 加载
  // -------------------------------------------------------------------------

  /// 开始一次详情加载（递增代际，`04` §2.2）。
  ///
  /// 返回本次请求的代际号；调用方可用它校验后续异步结果。
  int beginLoad({
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required Vod vod,
    TmdbSourceLine? line,
    int configId = 0,
    String siteName = '',
    int requestSeason = -1,
    bool keepTitleData = false,
    bool keepLineData = false,
    bool navSource = false,
    TmdbMatchRecord? manualRecord,
    bool scheduleVideos = false,
  }) {
    if (_disposed) return _generation;
    _generation++;
    _metadataGeneration++;
    _videoFallbackGeneration = -1;
    _videoPipelineGeneration = scheduleVideos ? _generation : -1;
    _videoRequestInFlight = false;
    _configId = configId;
    _siteKey = siteKey;
    _vodId = vodId;
    _sourceTitle = sourceTitle;
    _vod = vod;
    _activeLine = line;
    _navSource = navSource;
    _error = null;
    // 同一作品换线路：保留**作品维度**的数据（详情/演职人员/推荐/剧照/季集数），
    // 只重置**线路维度**的数据（剧集元数据与季度解析结果）。
    // 上游 `TmdbUIAdapter` 同样只在作品维度加载一次，换线路不重发请求。
    if (!keepTitleData) {
      // 匹配结论与季度解析结果同样是**作品维度**的：只清详情不清它们，换作品后
      // `hasMatch` 仍为真（旧作品的命中），详情页会把旧匹配的标题/海报/季度渲染
      // 到新作品上（串剧）。
      _matchResult = null;
      _clearWorkScoped();
    }
    final preserveLine = keepTitleData && keepLineData && requestSeason < 0;
    if (!preserveLine) {
      _episodes = const [];
      _availableSeasons = const [];
      _selectedSeason = requestSeason;
    }

    final config = _config();
    _loadConfig = config;
    if (!config.enabled || !config.isSiteEnabled(siteKey, siteName)) {
      _clearWorkScoped();
      _episodes = const [];
      _availableSeasons = const [];
      _selectedSeason = -1;
      _phase = TmdbLoadPhase.disabled;
      _matchResult = const TmdbMatchDisabled(TmdbMissReason.siteDisabled);
      notifyListeners();
      return _generation;
    }
    if (manualRecord != null) {
      if (_detail?['id'] != manualRecord.identity.tmdbId ||
          _sourcePayload != null) {
        _clearWorkScoped();
      }
      _matchResult = TmdbMatchHit(manualRecord);
    }
    final manual =
        _matchResult is TmdbMatchHit &&
        (_matchResult as TmdbMatchHit).record.isManual;
    if (manual) {
      _sourcePayload = null;
    } else {
      final incomingPayload = vod.tmdb;
      if (_sourcePayload?.identity != incomingPayload?.identity) {
        _clearWorkScoped();
      }
      _sourcePayload = incomingPayload;
    }
    final payload = _sourcePayload;
    if (payload != null && (_renderable(payload.detail) || config.isReady)) {
      _matchResult = TmdbMatchHit(
        TmdbMatchRecord(identity: payload.identity, title: sourceTitle),
      );
      if (_detail == null && _renderable(payload.detail)) {
        _publishSource(payload.detail);
      }
      _phase = _detail == null ? TmdbLoadPhase.loading : TmdbLoadPhase.ready;
      notifyListeners();
      return _generation;
    }
    if (!config.isReady) {
      _phase = TmdbLoadPhase.disabled;
      _matchResult = const TmdbMatchDisabled(TmdbMissReason.notConfigured);
      notifyListeners();
      return _generation;
    }
    if (!config.isSiteEnabled(siteKey, siteName)) {
      _phase = TmdbLoadPhase.disabled;
      _matchResult = const TmdbMatchDisabled(TmdbMissReason.siteDisabled);
      notifyListeners();
      return _generation;
    }

    if (!preserveLine || _phase != TmdbLoadPhase.ready) {
      _phase = TmdbLoadPhase.loading;
    }
    notifyListeners();
    return _generation;
  }

  /// 丢弃**作品维度**的缓存：详情、演职人员、推荐、剧照、视频、季集数与季度解析。
  ///
  /// 匹配结论是否一起清由调用方决定：[beginLoad] 换作品时连它一起清；而
  /// 「手动匹配 / 重新匹配到另一部作品」时它已经换成新作品，只清其余部分。
  void _clearWorkScoped() {
    _resolution = null;
    _detail = null;
    _cast = const [];
    _creators = const [];
    _recommendations = const [];
    _videos = const [];
    _photos = const [];
    _seasonEpisodeCounts = const {};
    // 聚合缓存同样是作品维度的：换作品必须清掉，否则新作品会拿到上一部剧的
    // 季集元数据（补卡时会按旧剧的季集数出卡、点开播错集）。
    _episodesBySeason = const {};
    _pendingSeasons.clear();
    _sourcePayload = null;
    _sourceFilled.clear();
  }

  /// 匹配（含缓存命中）。
  Future<void> loadMatch({
    required int generation,
    required String sourceTitle,
    String? searchKeyword,
    String? vodName,
    String? vodRemarks,
    String? vodYear,
    String? vodTypeName,
    String? vodArea,
    String? vodActor,
    String? vodDirector,
    String? vodContent,
    List<VodPlayLine> playLines = const [],
    bool preDetail = false,
    TmdbMediaType? expectedMediaType,
    String siteName = '',
  }) async {
    if (!_valid(generation)) return;
    _busy = true;
    notifyListeners();
    try {
      final outcome = await _identityService.match(
        TmdbMatchRequest(
          siteKey: _siteKey,
          vodId: _vodId,
          sourceTitle: sourceTitle,
          siteName: siteName,
          searchKeyword: searchKeyword,
          vodName: vodName,
          vodRemarks: vodRemarks,
          vodYear: vodYear,
          vodTypeName: vodTypeName,
          vodArea: vodArea,
          vodActor: vodActor,
          vodDirector: vodDirector,
          vodContent: vodContent,
          playLines: playLines,
          preDetail: preDetail,
          expectedMediaType: expectedMediaType,
        ),
      );
      if (!_valid(generation)) return;
      _matchResult = outcome.result;
      switch (outcome.result) {
        case TmdbMatchDisabled():
          _phase = TmdbLoadPhase.disabled;
        case TmdbMatchConflict():
          if (_sourcePayload == null) {
            _clearWorkScoped();
            _availableSeasons = const [];
            _selectedSeason = -1;
            _episodes = const [];
          }
          _phase = TmdbLoadPhase.ready;
        case TmdbMatchMiss(:final reason, :final detail):
          // 网络/鉴权失败属可重试错误态；无候选/歧义只是未匹配（`01` §8）。
          switch (reason) {
            case TmdbMissReason.networkFailure:
              _error = AppError(
                AppErrorKind.tmdbNetwork,
                'TMDB 请求失败',
                detail: detail,
                retryable: true,
              );
              _phase = TmdbLoadPhase.failed;
            case TmdbMissReason.authFailure:
              _error = AppError(
                AppErrorKind.tmdbAuth,
                'TMDB 鉴权失败',
                detail: detail,
              );
              _phase = TmdbLoadPhase.failed;
            case TmdbMissReason.notConfigured:
              _phase = TmdbLoadPhase.disabled;
            case TmdbMissReason.siteDisabled:
              _phase = TmdbLoadPhase.disabled;
            case TmdbMissReason.noCandidates:
            case TmdbMissReason.ambiguous:
              if (_sourcePayload == null) {
                _clearWorkScoped();
                _availableSeasons = const [];
                _selectedSeason = -1;
                _episodes = const [];
              }
              _phase = TmdbLoadPhase.ready;
          }
        case TmdbMatchHit(:final record):
          _phase = TmdbLoadPhase.ready;
          // 命中（含缓存命中）就把身份交回数据层回写历史行：只落在
          // `tmdb_matches` 的话，首页/历史页读历史行时看不到这次匹配。
          _onMatched?.call(_siteKey, _vodId, record.toItem());
      }
    } on TmdbCancelledException {
      if (!_valid(generation)) return;
      _phase = TmdbLoadPhase.idle;
    } on TmdbAuthException catch (error) {
      if (!_valid(generation)) return;
      _error = AppError(
        AppErrorKind.tmdbAuth,
        'TMDB 鉴权失败',
        detail: error.message,
        statusCode: error.statusCode,
      );
      _phase = _sourcePayload != null && _detail != null
          ? TmdbLoadPhase.ready
          : TmdbLoadPhase.failed;
    } on AppError catch (error) {
      if (!_valid(generation)) return;
      _error = error;
      _phase = TmdbLoadPhase.failed;
    } catch (error) {
      if (!_valid(generation)) return;
      _error = AppError(
        AppErrorKind.tmdbNetwork,
        'TMDB 请求失败',
        detail: '$error',
        retryable: true,
      );
      _phase = _sourcePayload != null && _detail != null
          ? TmdbLoadPhase.ready
          : TmdbLoadPhase.failed;
    } finally {
      if (_valid(generation)) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  /// 从站源 `Vod` 开始一次完整的 TMDB 增强加载（`04` §3.3）。
  ///
  /// 流程：匹配 → 详情（含季度解析）→ 剧集元数据 → 相关视频。
  ///
  /// **允许无线路**（`playLines` 为空）：网盘聚合站（实测 170 站点里 93 个共用
  /// `spring.jar`）的详情是 `folder` 展开出来的一串分享链，被点的 `folder` 条目
  /// 自身**没有** `vod_play_from`/`vod_play_url`，但它带着作品名/海报/集数备注
  /// （如「山花烂漫时 / 全23集」），完全应该做 TMDB 匹配。
  /// 早期实现第一行就是 `if (playLines.isEmpty) return;`，于是这些站点的详情页
  /// 整块 TMDB 区块（背景/海报墙/演职人员/推荐）全部丢失（用户反馈
  /// 「桥接站点还是没有 tmdb 详情页」）。
  ///
  /// 无线路时季度解析与剧集元数据不参与（它们本质是**线路维度**的：要把 TMDB
  /// 季集映射到某条线路的集上），其余**作品维度**的数据照常加载。
  ///
  /// 契约：
  /// - 任何一步失败只影响 TMDB 区块（`04` §3.4），不抛出、不阻塞浏览与播放；
  /// - 未配置 / 站点禁用时 `beginLoad` 直接进入 `disabled`，**零请求**；
  /// - 每次异步回跳都校验代际与外部运行号，迟到响应一律丢弃（`04` §2.2）。
  Future<void> loadForVod(
    Vod vod, {
    required String siteKey,
    String siteName = '',
    int configId = 0,
    List<VodPlayLine>? lines,
    bool navSource = false,
    bool preDetail = false,
    TmdbIdentity? knownIdentity,
    String? selectedLineFlag,
    TmdbSeasonSourceScope? seasonSourceScope,
  }) async {
    final playLines = lines ?? parsePlayLines(vod.vodPlayFrom, vod.vodPlayUrl);
    _playLines = playLines;
    _seasonSourceScope =
        seasonSourceScope ??
        TmdbSeasonSourceScope(
          siteKey: siteKey,
          vodId: vod.vodId,
          sourceTitle: vod.vodName,
        );
    final withoutPlayback =
        navSource || playLines.every((line) => line.episodes.isEmpty);

    // 保持「换线路时选定的线路」（`04` §3.1 ④）。
    //
    // 为什么：`reloadTmdb` 会重跑整条加载链，早期实现固定取 `playLines.first`，
    // 于是用户点了「线路二」→ 触发 reload → 当前线路被悄悄改回线路一，
    // 剧集卡片又变回线路一的集（用户看到的「点了线路没反应」）。
    // 这里保留已在列表里的当前线路，只在其失效时才回落到第一条。
    final preferredLineFlag = selectedLineFlag ?? _selectedLineFlag;
    VodPlayLine? keep;
    for (final candidate in playLines) {
      if (candidate.flag == preferredLineFlag) {
        keep = candidate;
        break;
      }
    }
    // 无线路（folder 展开的分享链）→ `line` 为 null，跳过线路维度的一切。
    final line = playLines.isEmpty
        ? null
        : (keep == null
              ? sourceLineOf(
                  playLines.first,
                  0,
                  seasonSourceScope: _seasonSourceScope,
                )
              : sourceLineOf(
                  keep,
                  playLines.indexOf(keep),
                  unique: _isFlagUnique(keep.flag),
                  seasonSourceScope: _seasonSourceScope,
                ));
    // 记录实际采用的线路，使后续 `reloadTmdb` 继续保留它，
    // 并让「季度记忆」能按线路归档（见 _lineSeasonMemory）。
    //
    // 首次加载时 `keep` 为 null（还没有用户选择），此时必须记为**实际使用的**
    // 第一条线路，否则 `_selectedLineFlag` 为空 → 季度记忆归不到任何线路
    // → 切走再切回时恢复不了（用户反馈的「又转换一次」）。
    _selectedLineFlag =
        keep?.flag ?? (playLines.isEmpty ? '' : playLines.first.flag);

    // 同一部作品的 TMDB 数据在**所有线路之间共用**（用户反馈 2026-10-08：
    // 「多线路貌似没共用同一份 tmdb 数据或缓存」）。
    //
    // 上游 `TmdbUIAdapter` 同样只在**作品维度**加载一次详情/演职人员/推荐，
    // 换线路只重跑季度解析与选集（`seasonEpisodeCache` 按
    // `tmdbId|mediaType|season` 缓存，也不随线路失效）。
    //
    // 因此区分「同一作品」与「换了作品」：同一作品复用已加载数据，不重发请求。
    //
    // 本次加载前的命中身份。手动匹配 / 重新匹配会在 vodId 与源标题**都不变**的
    // 情况下把作品换成另一部，`_isSameTitle` 看不出来，只能靠身份比对。
    final previousIdentity = identity;
    final manualRecord = _identityService.cachedManual(
      siteKey: siteKey,
      vodId: vod.vodId,
      sourceTitle: vod.vodName,
    );
    // 已核验的历史身份也能用于可播放线路；普通站源声明仍沿用原有校验。
    final verified = vod.verifiedHistoryIdentity;
    final recommendation = vod.recommendation;
    final sameRecommendation = recommendation != null &&
        identical(recommendation, _vod?.recommendation);
    final seededIdentity = manualRecord != null
        ? null
        : verified ??
            recommendation?.identity ??
            (sameRecommendation ? previousIdentity : null) ??
            (withoutPlayback ? knownIdentity : null);
    if (manualRecord == null &&
        _matchResult is TmdbMatchHit &&
        (_matchResult as TmdbMatchHit).record.isManual) {
      _matchResult = null;
      _clearWorkScoped();
    }
    final sameTitle =
        _siteKey == siteKey &&
        _configId == configId &&
        _sameConfig(_loadConfig, _config()) &&
        (sameRecommendation ||
            (recommendation == null &&
                _isSameTitle(vodId: vod.vodId, sourceTitle: vod.vodName))) &&
        (seededIdentity == null ||
            (seededIdentity == identity && _siteKey == siteKey));
    final keepLineData =
        sameTitle &&
        manualRecord == null &&
        _sourcePayload?.identity == vod.tmdb?.identity &&
        _detail != null &&
        _phase == TmdbLoadPhase.ready &&
        line != null &&
        _activeLine != null &&
        _activeLine!.flagKey == line.flagKey &&
        _selectedSeason >= 0 &&
        _episodes.isNotEmpty;
    final generation = beginLoad(
      siteKey: siteKey,
      vodId: vod.vodId,
      sourceTitle: vod.vodName,
      vod: vod,
      line: line,
      configId: configId,
      siteName: siteName,
      keepTitleData: sameTitle,
      keepLineData: keepLineData,
      manualRecord: manualRecord,
      scheduleVideos: true,
      // 站点性质是「本次加载」的一部分：换到普通站点必须立刻变回非导航源，
      // 不能沿用上一次的导航源判定（那会让普通站点走进补卡路径）。
      navSource: navSource,
    );
    if (!_valid(generation)) return;
    try {
      // 未配置 / 站点禁用：beginLoad 已进入 disabled，不得发起任何请求
      if (_phase == TmdbLoadPhase.disabled) return;

      final config = _config();
      if (_sourcePayload != null) {
        final missing = _sourceMissing({
          for (final scope in _sourceInitial)
            if (scope != 'videos' ||
                (_videosEnabled() && !videoRequestsDeferred))
              scope,
        });
        await loadDetail(
          generation: generation,
          tmdbSeasons: const [],
          seasonCounts: const {},
          allowHeuristicGuessing: config.heuristicSeasonGuessing,
          reuseDetail: missing.isEmpty || !config.isReady,
          sourceMissing: missing,
        );
        if (!_valid(generation)) return;
        await loadEpisodes(generation: generation);
        if (!_valid(generation)) return;
        await loadVideos(generation: generation);
        return;
      }
      if (seededIdentity == null) {
        final rawType = '${vod.extra['type_name'] ?? ''}'.trim();
        await loadMatch(
          generation: generation,
          sourceTitle: vod.vodName,
          siteName: siteName,
          // 对齐上游：自动匹配拿到的是整个 Vod，年份取 vod.year → vod.name → 关键词，
          // 分类/备注/演员/线路集数共同参与同名真人剧与动漫消歧。
          vodName: vod.vodName,
          vodRemarks: vod.vodRemarks,
          vodYear: vod.vodYear,
          vodTypeName: rawType.isEmpty ? null : rawType,
          vodArea: vod.vodArea,
          vodActor: vod.vodActor,
          vodDirector: vod.vodDirector,
          vodContent: vod.vodContent,
          playLines: playLines,
          preDetail: preDetail,
        );
      } else {
        // 已知作品身份只用于本次加载，不写站源匹配缓存（合成条目没有 vodId）。
        _matchResult = TmdbMatchHit(
          TmdbMatchRecord(identity: seededIdentity, title: vod.vodName),
        );
      }
      if (!_valid(generation) || !hasMatch) return;

      // 身份变化 = 换了作品：站源条目没变（vodId/源标题都相同），匹配结论换成了
      // 另一部，作品维度缓存却全属于上一部。不清就会立刻渲染旧作品（用户反馈
      // 2026-11-12：详情页点「重新匹配」手动选一部后，海报/背景/简介/演职人员/
      // 剧照/推荐/季集数仍是原来那部，只有匹配记录变了）。
      var workScopedReuse = sameTitle;
      final currentIdentity = identity;
      if (previousIdentity != null &&
          currentIdentity != null &&
          previousIdentity != currentIdentity) {
        _clearWorkScoped();
        _availableSeasons = const [];
        _selectedSeason = -1;
        _episodes = const [];
        workScopedReuse = false;
      }

      // 详情已缓存且是同一作品 → 跳过详情请求，只重跑季度解析（零网络）。
      final hasDetail = _detail != null && workScopedReuse;
      await loadDetail(
        generation: generation,
        // 季集数以详情响应为权威（`loadDetail` 会从 `seasons[]` 回填）
        tmdbSeasons: const [],
        seasonCounts: const {},
        allowHeuristicGuessing: config.heuristicSeasonGuessing,
        reuseDetail: hasDetail,
        expectedIdentity: seededIdentity,
      );
      if (!_valid(generation)) return;
      if (seededIdentity != null &&
          (_detail == null || _phase == TmdbLoadPhase.failed)) {
        _matchResult = null;
        _detail = null;
        _episodesBySeason = const {};
        _seasonEpisodeCounts = const {};
        notifyListeners();
        return;
      }

      await loadEpisodes(generation: generation);
      if (!_valid(generation)) return;
      if (withoutPlayback && _activeLine == null && seededIdentity?.isTv == true) {
        // loadEpisodes 已拉完首季时直接复用进 _episodesBySeason，避免重复请求，
        // 并立即放行主链进入 detail_ready；多季长剧其余季放到后台补齐，不阻塞首屏。
        if (_selectedSeason >= 0 &&
            _episodes.isNotEmpty &&
            !_episodesBySeason.containsKey(_selectedSeason)) {
          _episodesBySeason = {
            ..._episodesBySeason,
            _selectedSeason: _episodes,
          };
        }
        if (_episodesBySeason.isEmpty) {
          await ensureAllSeasonEpisodes(
            generation: generation,
            allowAnySource: true,
            stopAfterFirstSuccess: true,
          );
        }
        if (!_valid(generation)) return;
        if (_episodesBySeason.isEmpty && verified == null) {
          _matchResult = null;
          notifyListeners();
          return;
        }
        final remaining = _seasonEpisodeCounts.keys.any(
          (season) => !_episodesBySeason.containsKey(season),
        );
        if (remaining) {
          unawaited(
            ensureAllSeasonEpisodes(
              generation: generation,
              allowAnySource: true,
            ),
          );
        }
      }

      // 相关视频也只在作品维度加载一次（换线路不重发）。
      if (!hasDetail || _videos.isEmpty || videoRequestsDeferred) {
        await loadVideos(generation: generation);
      }
    } finally {
      if (_valid(generation) && _videoPipelineGeneration == generation) {
        _videoPipelineGeneration = -1;
        notifyListeners();
      }
    }
  }

  /// 是否为**同一部作品**（决定 TMDB 数据能否跨线路复用）。
  ///
  /// 用 `vodId` + 源标题判定：换线路时两者都不变（线路是 `Vod` 内的字段），
  /// 换作品时至少有一个变化。这是「作品维度」与「线路维度」的分界。
  ///
  /// 注意**不能用 `_detail != null`**：`loadMatch` 为了构造匹配记录快照，内部
  /// 会先请求一次详情（`includeRelated: false`），因此首次加载时 `_detail`
  /// 尚未赋值，用它会把自己的第二次调用误判成「换了作品」。
  /// 这里以**已匹配的身份**为准：只要作品身份没变，就是同一部作品。
  bool _isSameTitle({required String vodId, required String sourceTitle}) {
    if (_vodId != vodId || _sourceTitle != sourceTitle) return false;
    // 首次加载（还没有任何匹配结论）→ 不是「同一作品」，需要完整加载。
    return _matchResult is TmdbMatchHit || _detail != null;
  }

  bool _valid(int generation) =>
      !_disposed &&
      generation == _generation &&
      _isCurrentRun() &&
      _sameConfig(_loadConfig, _config());

  static bool _sameConfig(TmdbConfig? a, TmdbConfig b) =>
      a == null ||
      (a.enabled == b.enabled &&
          a.apiKey == b.apiKey &&
          a.accessToken == b.accessToken &&
          a.apiBase == b.apiBase &&
          a.language == b.language &&
          a.imageBase == b.imageBase &&
          a.backdropBase == b.backdropBase &&
          listEquals(a.disabledSites, b.disabledSites) &&
          listEquals(a.allowedSites, b.allowedSites) &&
          listEquals(a.enabledSites, b.enabledSites));

  static bool _renderable(Map<String, Object?> detail) {
    bool text(Object? value) => value is String && value.trim().isNotEmpty;
    bool positive(Object? value) => value is num && value > 0;
    bool positiveText(Object? value) => text(value) || positive(value);
    bool items(Object? value) => value is List && value.isNotEmpty;
    bool nested(String field, Set<String> keys, bool Function(Object?) test) {
      final value = detail[field];
      if (value is! Map) return false;
      return keys.any((key) => test(value[key]));
    }

    const texts = {
      'title',
      'name',
      'original_title',
      'original_name',
      'overview',
      'tagline',
      'status',
      'release_date',
      'first_air_date',
      'original_language',
      'poster_path',
      'backdrop_path',
    };
    const numbers = {
      'vote_average',
      'vote_count',
      'runtime',
      'number_of_seasons',
      'number_of_episodes',
    };
    const arrays = {
      'genres',
      'origin_country',
      'episode_run_time',
      'seasons',
      'episodes',
    };
    if (texts.any((field) => text(detail[field])) ||
        numbers.any((field) => positive(detail[field])) ||
        arrays.any((field) => items(detail[field])) ||
        nested('images', const {'backdrops', 'posters', 'logos'}, items) ||
        nested('credits', const {'cast', 'crew'}, items) ||
        nested('aggregate_credits', const {'cast', 'crew'}, items) ||
        nested('videos', const {'results'}, items) ||
        nested('recommendations', const {'results'}, items) ||
        nested('similar', const {'results'}, items)) {
      return true;
    }
    final external = detail['external_ids'];
    if (external is! Map) return false;
    return external.values.any(positiveText);
  }

  Set<String> _sourceMissing(Set<String> required) {
    final source = _sourcePayload;
    if (source == null) return required;
    return planTmdbSource(
      source,
      required: required,
      targetLanguage: _config().language,
    ).missing.difference(_sourceFilled);
  }

  void _publishSource(Map<String, Object?> detail) {
    final payload = _sourcePayload!;
    _detail = detail;
    final parsed = TmdbItem.fromSearchResult(
      {...detail, 'id': payload.id, 'media_type': payload.mediaType.name},
      imageBase: _config().imageBase,
      backdropBase: _config().backdropBase,
      image: _sourceImage,
    );
    _matchResult = TmdbMatchHit(
      parsed == null
          ? TmdbMatchRecord(identity: payload.identity, title: _sourceTitle)
          : TmdbMatchRecord.fromItem(parsed, manual: false, matchedAt: 0),
    );
    _cast = _service.cast(detail);
    _creators = _service.creators(detail);
    _photos = _service.photos(detail, preferLandscape: true);
    _recommendations = [
      ..._service.recommendationsFromDetail(detail),
      ..._service.similarFromDetail(detail),
    ];
    _seasonEpisodeCounts = _seasonCountsFromDetail(detail, const {});
    _videos = TmdbVideo.listFrom(
      detail['videos'],
      scope: payload.identity.isTv ? TmdbVideoScope.tv : TmdbVideoScope.movie,
    );
  }

  static String _sourceImage(String base, String? path) {
    if (path == null || path.isEmpty) return '';
    if (path.startsWith('https://') || path.startsWith('http://')) return path;
    return '$base$path';
  }

  Map<String, Object?>? _sourceSeason(int number) {
    final detail = _detail;
    if (detail == null) return null;
    final seasons = detail['seasons'];
    if (seasons is List) {
      for (final season in seasons) {
        if (season is Map && season['season_number'] == number) {
          return Map<String, Object?>.from(season);
        }
      }
    }
    return null;
  }

  List<TmdbEpisode> _sourceEpisodes(int number) {
    final detail = _detail;
    final ownEpisodes =
        _sourcePayload?.seasonNumber == number && detail?['episodes'] is List;
    return TmdbEpisode.listFromSeason(
      ownEpisodes ? detail : _sourceSeason(number),
      image: _sourceImage,
      imageBase: _config().imageBase,
      fallbackSeasonNumber: number,
    );
  }

  /// 线路绑定键（`04` §2.3）。
  ///
  /// 同一详情内 `line.flag` 唯一时 `flagKey == line.flag`，减少绑定碎片。
  static String flagKeyOf(VodPlayLine line, int index, {bool unique = true}) =>
      unique ? line.flag : '${line.flag}#$index';

  /// 由线路构造季度解析输入（`02` §2.2）。
  static TmdbSourceLine sourceLineOf(
    VodPlayLine line,
    int index, {
    bool unique = true,
    TmdbSeasonSourceScope? seasonSourceScope,
  }) {
    final seasons = <int>[];
    final numbers = <int>[];
    for (final episode in line.episodes) {
      seasons.add(sourceSeasonNumber(episode.name));
      numbers.add(episodeNumberFromName(episode.name));
    }
    final hasExplicit = seasons.any((season) => season >= 0);
    return TmdbSourceLine(
      flagKey: flagKeyOf(line, index, unique: unique),
      sourceFlag: line.displayName,
      episodeNames: line.episodes.map((episode) => episode.name).toList(),
      episodeUrls: line.episodes.map((episode) => episode.url).toList(),
      sourceSeasonNumbers: seasons,
      sourceEpisodeNumbers: numbers,
      // 仅在存在显式季度时提供，否则保持 `null`（不猜测）
      explicitEpisodeSeasons: hasExplicit ? seasons : null,
      seasonSourceScope: seasonSourceScope,
    );
  }

  /// 目录只追加完整线路。第一条接入原来的刮削代际，后续快照只扩充可切换列表。
  /// 先到线路时由在途的 loadDetail 解析季度；先到详情时只重用内存详情。
  Future<void> acceptFolderLines(
    List<VodPlayLine> lines, {
    bool? navSource,
    String? siteKey,
    String? vodId,
    String? sourceTitle,
  }) async {
    final generation = _generation;
    final effectiveNavSource = navSource ?? _navSource;
    if (!_valid(generation) || effectiveNavSource || lines.isEmpty) return;
    _navSource = false;
    if (siteKey != null && siteKey.isNotEmpty) _siteKey = siteKey;
    if (vodId != null && vodId.isNotEmpty) _vodId = vodId;
    if (sourceTitle != null && sourceTitle.isNotEmpty) {
      _sourceTitle = sourceTitle;
    }
    _playLines = lines;
    if (_activeLine != null) return;
    _selectedLineFlag = lines.first.flag;
    _activeLine = sourceLineOf(
      lines.first,
      0,
      seasonSourceScope: _seasonSourceScope,
    );
    if (_detail == null || _phase != TmdbLoadPhase.ready || _busy) return;
    // 详情已在内存时，季度解析和缓存剧集命中同步完成，避免首条线路刚落地、
    // microtask 尚未执行 loadEpisodes 时把预览卡片先覆盖成无刮削状态。
    final detail = _detail!;
    final currentItem = item;
    if (currentItem == null) return;
    _applyActiveLineSeason(
      generation: generation,
      currentItem: currentItem,
      detail: detail,
      tmdbSeasons: const [],
      seasonCounts: const {},
      allowHeuristicGuessing: _config().heuristicSeasonGuessing,
    );
    if (!_valid(generation)) return;
    final hasCached = _selectedSeason >= 0 &&
        _sourcePayload == null &&
        _episodesBySeason.containsKey(_selectedSeason);
    notifyListeners();
    if (hasCached) return;
    await loadEpisodes(generation: generation);
  }

  void _applyActiveLineSeason({
    required int generation,
    required TmdbItem currentItem,
    required Map<String, Object?> detail,
    required List<int> tmdbSeasons,
    required Map<int, int> seasonCounts,
    int requestSeason = -1,
    bool allowHeuristicGuessing = true,
  }) {
    _seasonEpisodeCounts = _seasonCountsFromDetail(detail, seasonCounts);
    // 季集数以详情响应为权威：调用方未给时从 `seasons[]` 回填（`02` §3）。
    final effectiveSeasons = tmdbSeasons.isNotEmpty
        ? tmdbSeasons
        : (_seasonEpisodeCounts.keys.toList()..sort());

    // 季度解析（含落盘）
    final line = _activeLine;
    if (line == null) return;
    final previousSeason = _selectedSeason;
    // 换线路时携带的季度意图优先于调用方默认值（见 selectLine 注释）。
    final preferred = takePreferredSeason();
    final seasonScope = line.seasonSourceScope ?? _seasonSourceScope;
    final outcome = _seasonService.resolve(
      TmdbSeasonResolveRequest(
        siteKey: seasonScope?.siteKey ?? _siteKey,
        vodId: seasonScope?.vodId ?? _vodId,
        sourceTitle: seasonScope?.sourceTitle ?? _sourceTitle,
        line: line,
        tmdbId: currentItem.tmdbId,
        tmdbSeasons: effectiveSeasons,
        seasonCounts: _seasonEpisodeCounts,
        requestSeason: preferred >= 0 ? preferred : requestSeason,
        allowHeuristicGuessing: allowHeuristicGuessing,
      ),
      configId: _configId,
    );
    if (!_valid(generation)) return;
    _resolution = outcome.resolution;
    _availableSeasons = outcome.availableSeasons;
    // 采纳**解析器确证的季度**（`02` §3.2）。
    final scope = outcome.resolution.scope;
    if (scope is KnownSeason) {
      _selectedSeason = scope.seasonNumber;
    } else if (_availableSeasons.isNotEmpty) {
      if (_selectedSeason < 0 || !_availableSeasons.contains(_selectedSeason)) {
        _selectedSeason = _defaultSeasonOf(_availableSeasons);
      }
    } else if (requestSeason < 0) {
      _selectedSeason = -1;
    }
    // 换线路后的自愈：解析出的季度若在该线路上**一集都没有**，
    // 换成该线路上真有集的那一季（否则剧集区空白，见 reconcileSeasonWithLine）。
    reconcileSeasonWithLine();
    // 把最终选定的季度记入线路记忆（含首次自动选定的默认季），
    // 使「切走 → 切回」能回到同一季。
    _rememberLineSeason(_selectedLineFlag, _selectedSeason);
    if (_selectedSeason != previousSeason) {
      _episodes = _sourcePayload == null && _selectedSeason >= 0
          ? (_episodesBySeason[_selectedSeason] ?? const [])
          : const [];
    } else if (_selectedSeason >= 0 && _sourcePayload == null) {
      final cached = _episodesBySeason[_selectedSeason];
      if (cached != null) _episodes = cached;
    }
  }

  /// 加载详情 + 季度 + 剧集。
  Future<void> loadDetail({
    required int generation,
    required List<int> tmdbSeasons,
    required Map<int, int> seasonCounts,
    int requestSeason = -1,
    bool allowHeuristicGuessing = true,
    bool reuseDetail = false,
    TmdbIdentity? expectedIdentity,
    Set<String>? sourceMissing,
  }) async {
    if (!_valid(generation)) return;
    final currentItem = item;
    if (currentItem == null) return;

    // 同一作品换线路：详情响应已在内存，**零请求**直接用。
    // 上游 `TmdbUIAdapter` 的详情/演职人员/推荐同样只在作品维度加载一次。
    final cached = reuseDetail ? _detail : null;
    if (cached == null) {
      _busy = true;
      notifyListeners();
    }
    try {
      final source = _sourcePayload;
      final lower =
          cached ??
          (sourceMissing != null
              ? await _service.sourceDetail(currentItem, missing: sourceMissing)
              : await _service.detail(currentItem));
      if (!_valid(generation)) return;
      if (source != null &&
          cached == null &&
          (lower['id'] != source.id ||
              (lower.containsKey('media_type') &&
                  TmdbMediaType.parse(lower['media_type']) !=
                      source.mediaType))) {
        throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 详情身份与来源不一致');
      }
      final detail = source != null && cached == null
          ? mergeTmdbSourceDetail(
              source,
              lower,
              targetLanguage: _config().language,
            )
          : lower;
      if (source != null && cached == null) {
        _sourceFilled.addAll(
          (sourceMissing ?? const <String>{}).where((group) {
            if (group == 'credits') {
              return lower['credits'] is Map ||
                  lower['aggregate_credits'] is Map;
            }
            if (group == 'images') {
              return lower['images'] is Map ||
                  (lower['poster_path'] is String &&
                      lower['backdrop_path'] is String);
            }
            if (group == 'core') {
              return lower[currentItem.isTv ? 'name' : 'title'] is String &&
                  lower['overview'] is String &&
                  lower.containsKey('vote_average') &&
                  lower['genres'] is List;
            }
            return lower[group] is Map;
          }),
        );
        _publishSource(detail);
      }
      if (expectedIdentity != null) {
        final endpointIdentity = currentItem.identity;
        final titleField = expectedIdentity.isTv ? 'name' : 'title';
        final title = detail[titleField];
        if (endpointIdentity != expectedIdentity ||
            detail['id'] != expectedIdentity.tmdbId ||
            (detail.containsKey('media_type') &&
                TmdbMediaType.parse(detail['media_type']) !=
                    endpointIdentity?.mediaType) ||
            title is! String ||
            title.trim().isEmpty) {
          throw AppError(AppErrorKind.tmdbEmpty, 'TMDB 详情身份与请求不一致');
        }
      }
      if (cached == null) {
        _detail = detail;
        _cast = _service.cast(detail);
        _creators = _service.creators(detail);
        _photos = _service.photos(detail, preferLandscape: true);
        _recommendations = [
          ..._service.recommendationsFromDetail(detail),
          ..._service.similarFromDetail(detail),
        ];
      }
      _applyActiveLineSeason(
        generation: generation,
        currentItem: currentItem,
        detail: detail,
        tmdbSeasons: tmdbSeasons,
        seasonCounts: seasonCounts,
        requestSeason: requestSeason,
        allowHeuristicGuessing: allowHeuristicGuessing,
      );
      if (!_valid(generation)) return;
      _phase = TmdbLoadPhase.ready;
    } on TmdbCancelledException {
      if (!_valid(generation)) return;
      _phase = TmdbLoadPhase.idle;
    } on TmdbAuthException catch (error) {
      if (!_valid(generation)) return;
      _error = AppError(
        AppErrorKind.tmdbAuth,
        'TMDB 鉴权失败',
        detail: error.message,
        statusCode: error.statusCode,
      );
      _phase = TmdbLoadPhase.failed;
    } on AppError catch (error) {
      if (!_valid(generation)) return;
      _error = error;
      _phase = TmdbLoadPhase.failed;
    } catch (error) {
      if (!_valid(generation)) return;
      _error = AppError(
        AppErrorKind.tmdbNetwork,
        'TMDB 请求失败',
        detail: '$error',
        retryable: true,
      );
      _phase = TmdbLoadPhase.failed;
    } finally {
      if (_valid(generation)) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  /// 预览、首条线路、完整详情可能先后需要同一季。共用在途请求，但各自
  /// 仍按自己的代际决定是否接收结果，切换作品时解除共享。
  Future<List<TmdbEpisode>> _seasonEpisodes(TmdbItem item, int season) {
    return _pendingSeasons.putIfAbsent(season, () {
      final request = _service.seasonEpisodes(item, season);
      late final Future<List<TmdbEpisode>> pending;
      pending = request.whenComplete(() {
        if (identical(_pendingSeasons[season], pending)) {
          _pendingSeasons.remove(season);
        }
      });
      return pending;
    });
  }

  /// 加载当前季度的剧集元数据（递增元数据代际）。
  Future<void> loadEpisodes({required int generation}) async {
    if (!_valid(generation)) return;
    final currentItem = item;
    if (currentItem == null || !currentItem.isTv || _selectedSeason < 0) return;

    if (_sourcePayload != null) {
      final sourceEpisodes =
          _episodesBySeason[_selectedSeason] ??
          _sourceEpisodes(_selectedSeason);
      if (_sourceMissing({'season:$_selectedSeason'}).isEmpty ||
          !_config().isReady) {
        _episodes = sourceEpisodes;
        if (_sourceMissing({'season:$_selectedSeason'}).isEmpty) {
          _episodesBySeason = {
            ..._episodesBySeason,
            _selectedSeason: sourceEpisodes,
          };
        }
        notifyListeners();
        return;
      }
    }
    _metadataGeneration++;
    final metadataGeneration = _metadataGeneration;
    final season = _selectedSeason;
    final cached = _episodesBySeason[season];
    if (cached != null && _sourcePayload == null) {
      _episodes = cached;
      notifyListeners();
      return;
    }
    try {
      final episodes = await _seasonEpisodes(currentItem, season);
      if (!_valid(generation) || metadataGeneration != _metadataGeneration) {
        return;
      }
      _episodes = episodes;
      // 目录展开后 vod_tag 已是 file，切线和最终映射仍属于同一个桥接目录。
      if (_sourcePayload != null || isBridgeFolderVodId(_vodId)) {
        _episodesBySeason = {..._episodesBySeason, season: episodes};
      }
      if (_sourcePayload != null) _sourceFilled.add('season:$season');
      notifyListeners();
    } on TmdbCancelledException {
      return;
    } catch (_) {
      // 剧集元数据失败不影响选集（保留来源集名，`04` §3.4）
      if (!_valid(generation) || metadataGeneration != _metadataGeneration) {
        return;
      }
      _episodes = _sourcePayload == null
          ? const []
          : _sourceEpisodes(_selectedSeason);
      notifyListeners();
    }
  }

  /// 为**导航源**聚合全部季的剧集元数据（派生出 [episodesBySeason]）。
  ///
  /// 为什么单独一趟：补卡策略要按 TMDB 的 (季, 集) 反查站源集，输入是
  /// `Map<int, List<TmdbEpisode>>`；单季的 [loadEpisodes] 给不了这个形状。
  ///
  /// **不阻塞主链**：这是既有加载链之后的补充加载，由调用方（详情页接线）
  /// 在季度/选集就绪后显式触发，不在 [loadForVod] 内部 `await`——它要多打
  /// 若干次请求，把它塞进主链等于让首屏等一串非必需数据。
  ///
  /// 契约：
  /// - 非导航源 / 非剧集 / 无季集数快照 → 直接返回，**零请求**；
  /// - 逐季拉取（`_service.seasonEpisodes` 自带按季缓存，重复季是缓存命中）；
  /// - **单季失败只跳过该季**：某季 404 不能让整块补卡失效，其余季照常填充；
  /// - 迟到响应丢弃（代际校验与 [loadEpisodes] 同一套写法）；
  /// - 不抛异常、不改 [_phase]、不产生错误横幅（补卡是锦上添花，`04` §3.4）。
  ///
  /// [allowAnySource] 是给**第二类调用方**的：普通站点上「本片 `vod_play_url`
  /// 为空」时，详情页同样要铺 TMDB 全集卡片（否则只剩一句「没有可播放的剧集」），
  /// 而那批卡片的集名同样只能来自全季聚合。默认 `false` 保持既有行为——不显式
  /// 声明时，非导航源仍然零请求。
  Future<void> ensureAllSeasonEpisodes({
    required int generation,
    bool allowAnySource = false,
    bool stopAfterFirstSuccess = false,
  }) async {
    if (!_valid(generation)) return;
    if (!_navSource && !allowAnySource) return;
    final currentItem = item;
    if (currentItem == null || !currentItem.isTv) return;
    final counts = _seasonEpisodeCounts;
    if (counts.isEmpty) return;

    final seasons = tmdbSeasonDisplayOrder(counts.keys);
    // 已聚合且覆盖全部季 → 直接返回：换线路/重进详情不该白打这些请求。
    if (seasons.every(_episodesBySeason.containsKey)) return;
    if (!stopAfterFirstSuccess && _allSeasonsInFlightGeneration == generation) {
      return;
    }
    if (!stopAfterFirstSuccess) _allSeasonsInFlightGeneration = generation;

    var changed = false;
    try {
      for (final seasonNumber in seasons) {
        if (!_valid(generation)) return;
        if (_episodesBySeason.containsKey(seasonNumber)) continue;
        if (_sourcePayload != null) {
          if (_sourceMissing({'season:$seasonNumber'}).isEmpty) {
            _episodesBySeason = {
              ..._episodesBySeason,
              seasonNumber: _sourceEpisodes(seasonNumber),
            };
            changed = true;
            if (stopAfterFirstSuccess) break;
            continue;
          }
          if (!_config().isReady) continue;
        }
        try {
          final episodes = await _seasonEpisodes(currentItem, seasonNumber);
          if (!_valid(generation)) return;
          // 整体换新 Map 而不是原地写入：监听者可能正拿着上一份快照渲染，
          // 原地改会让它读到「半季」状态。
          _episodesBySeason = {..._episodesBySeason, seasonNumber: episodes};
          changed = true;
          if (stopAfterFirstSuccess) break;
        } on TmdbCancelledException {
          return;
        } catch (_) {
          // 单季失败只跳过：补卡策略按 [seasonEpisodeCounts] 仍能为该季补出
          // 「不可播」的卡片，整块失效才是真正的回退。
          continue;
        }
      }
    } finally {
      if (!stopAfterFirstSuccess &&
          _allSeasonsInFlightGeneration == generation) {
        _allSeasonsInFlightGeneration = null;
      }
    }
    if (changed && !_disposed && generation == _generation) notifyListeners();
  }

  /// 加载相关视频（失败不影响其他区块）。
  Future<void> loadVideos({
    required int generation,
    bool allowFallback = false,
    bool resetPriority = false,
  }) async {
    if (!_valid(generation)) return;
    final request = ++_videosRequest;
    if (resetPriority) _videoFallbackGeneration = -1;
    if (allowFallback) _videoFallbackGeneration = generation;
    if ((resetPriority || allowFallback) &&
        _videoPipelineGeneration == generation &&
        _phase != TmdbLoadPhase.disabled) {
      return;
    }
    _videoPipelineGeneration = -1;
    _videoRequestInFlight = true;
    notifyListeners();
    try {
      if (!_videosEnabled()) {
        _videos = const [];
        return;
      }
      final currentItem = item;
      if (currentItem == null) return;
      final source = _sourcePayload;
      final detailVideos = source == null
          ? const <TmdbVideo>[]
          : TmdbVideo.listFrom(
              _detail?['videos'],
              scope: currentItem.isTv
                  ? TmdbVideoScope.tv
                  : TmdbVideoScope.movie,
            );
      final seasonVideos =
          source == null || _selectedSeason < 0 || !currentItem.isTv
          ? const <TmdbVideo>[]
          : TmdbVideo.listFrom(
              _sourceSeason(_selectedSeason)?['videos'],
              scope: TmdbVideoScope.season,
              seasonNumber: _selectedSeason,
            );
      final embedded = TmdbVideo.mergeAndRank([
        ...detailVideos,
        ...seasonVideos,
      ], preferredLanguage: _config().language.split('-').first);
      final includeDetail =
          source == null || _sourceMissing({'videos'}).isNotEmpty;
      final includeSeason =
          currentItem.isTv &&
          _selectedSeason >= 0 &&
          (source == null ||
              _sourceMissing({'season_videos:$_selectedSeason'}).isNotEmpty);
      if (videoRequestsDeferred ||
          !_config().isReady ||
          (source != null && !includeDetail && !includeSeason)) {
        _videos = embedded;
        return;
      }
      try {
        final videos = await _service.videos(
          currentItem,
          seasonNumber: _selectedSeason >= 0 && currentItem.isTv
              ? _selectedSeason
              : null,
          includeDetail: includeDetail,
          includeSeason: includeSeason,
        );
        if (!_valid(generation) ||
            request != _videosRequest ||
            !_videosEnabled() ||
            videoRequestsDeferred) {
          return;
        }
        _videos = TmdbVideo.mergeAndRank([
          ...embedded,
          ...videos,
        ], preferredLanguage: _config().language.split('-').first);
      } catch (_) {
        if (!_valid(generation) ||
            request != _videosRequest ||
            !_videosEnabled() ||
            videoRequestsDeferred) {
          return;
        }
        _videos = embedded;
      }
    } finally {
      if (_valid(generation) && request == _videosRequest) {
        _videoRequestInFlight = false;
        notifyListeners();
      }
    }
  }

  /// 当前线路在某个季度下是否有可渲染的集（用于换线路后的季度自愈）。
  ///
  /// 只看**来源季度信号**（不依赖 TMDB 元数据，元数据是异步到的）：
  /// 这正是用户能看到的「这条线路到底有没有这一季」。
  bool lineHasEpisodesInSeason(int seasonNumber) {
    final line = _activeLine;
    if (line == null || seasonNumber < 0) return false;
    for (final name in line.episodeNames) {
      final season = sourceSeasonNumber(name);
      // 未分类的集无法证明不属于该季 → 视为有集（不得丢集）
      if (season < 0 || season == seasonNumber) return true;
    }
    return false;
  }

  /// 换线路后把季度调整到**该线路上真有集**的那一季。
  ///
  /// 为什么需要：用户从「线路一（S1+S2）」切到「线路二（只有 S2）」时，
  /// 若仍停留在 S1，线路二在 S1 下一集都没有，剧集区会空白——用户看到的是
  /// 「点了线路什么都不显示」。这里在 `availableSeasons` 里挑第一个**在该线路
  /// 真有集**的季度；挑不到就保持原值（由 UI 显示空态，不猜）。
  ///
  /// 返回是否发生了调整（调用方据此决定要不要重新拉取剧集元数据）。
  bool reconcileSeasonWithLine() {
    if (_disposed || _activeLine == null) return false;
    if (lineHasEpisodesInSeason(_selectedSeason)) return false;
    for (final season in _availableSeasons) {
      if (lineHasEpisodesInSeason(season)) {
        _selectedSeason = season;
        _episodes = const [];
        notifyListeners();
        return true;
      }
    }
    return false;
  }

  /// 切换季度（`04` §4.3）。
  ///
  /// 只改季度，不改线路。
  void selectSeason(int seasonNumber) {
    if (_disposed) return;
    if (!_availableSeasons.contains(seasonNumber)) return;
    if (_selectedSeason == seasonNumber) return;
    _selectedSeason = seasonNumber;
    // 季度切换序号（`docs/phase6/design/03` §5.1）：UI 据此把选集区间
    // 重置到该季第一集所在区间。
    //
    // 为什么用序号而不是回调：详情页的 `build` 会被 `AppState` 与 `TmdbState`
    // 的多次通知触发，回调链容易在时序上漏掉或多触发。
    // 上面两个提前 return 保证这里只在**真正**换季时自增。
    _seasonEpoch++;
    // 记住本线路的选择，换走再回来时恢复（见 _lineSeasonMemory）。
    _rememberLineSeason(_selectedLineFlag, seasonNumber);
    // 清空旧季度剧集，避免残留（`04` §4.3）
    _episodes = const [];
    notifyListeners();
  }

  /// 季度切换序号（`docs/phase6/design/03` §5.1）。
  ///
  /// 每次**真正**切换季度时自增（重复选同一季、或选不可用季度都不自增）。
  /// UI 侧据此重置选集区间下标：切季后应回到该季第一集所在区间，
  /// 而不是停在上一季的页码上。
  int get seasonEpoch => _seasonEpoch;
  int _seasonEpoch = 0;

  /// 应用剧集元数据到线路（`02` §9）。
  ///
  /// **只作用于当前季度**（`02` §9.4）：一条线路可能同时包含多季的集
  /// （例如 S1 12 集 + S2 10 集且未做分段绑定），此时把 S2 的元数据写到 S1 的
  /// 集上会让标题串季。因此先筛出「属于当前季度的集」与「未分类的集」
  /// （未分类不得被静默丢弃，`02` §9.4 末条），只对它们应用。
  TmdbEpisodeEnrichmentResult applyEpisodesToLine(VodPlayLine line) {
    TmdbEpisodeEnrichmentResult unchanged(String reason) =>
        TmdbEpisodeEnrichmentResult(
          line: line,
          changed: false,
          appliedCount: 0,
          rejectedReason: reason,
        );
    if (_disposed || _selectedSeason < 0 || _episodes.isEmpty) {
      return unchanged('no_metadata');
    }

    final applicable = <int>[];
    for (var index = 0; index < line.episodes.length; index++) {
      final season = sourceSeasonNumber(line.episodes[index].name);
      if (season < 0 || season == _selectedSeason) applicable.add(index);
    }
    if (applicable.isEmpty) return unchanged('no_applicable_episode');

    final subset = VodPlayLine(
      flag: line.flag,
      episodes: applicable.map((index) => line.episodes[index]).toList(),
      sourceFlag: line.sourceFlag,
    );
    final result = _enrichmentService.applyEpisodeMetadata(
      line: subset,
      request: TmdbEpisodeEnrichment(
        seasonNumber: _selectedSeason,
        tmdbEpisodes: _episodes,
        generation: _generation,
        metadataGeneration: _metadataGeneration,
        seasonEpisodeCount: _episodes.length,
      ),
      currentGeneration: _generation,
      currentMetadataGeneration: _metadataGeneration,
    );
    if (!result.changed) return unchanged(result.rejectedReason ?? 'no_change');

    final merged = List<VodEpisode>.from(line.episodes);
    for (var offset = 0; offset < applicable.length; offset++) {
      merged[applicable[offset]] = result.line.episodes[offset];
    }
    return TmdbEpisodeEnrichmentResult(
      line: VodPlayLine(
        flag: line.flag,
        episodes: merged,
        sourceFlag: line.sourceFlag,
      ),
      changed: true,
      appliedCount: result.appliedCount,
    );
  }

  /// 头部补位（`04` §3.2）。
  TmdbEnrichmentResult enrich(Vod vod) {
    final currentItem = item;
    if (_disposed || currentItem == null) {
      return TmdbEnrichmentResult(vod: vod);
    }
    return _enrichmentService.enrichVod(
      vod: vod,
      item: currentItem,
      detail: _detail,
      sourceTitle: _sourceTitle,
    );
  }

  /// 清空状态（离开详情页时调用，`04` §2.2）。
  void clear() {
    if (_disposed) return;
    _detailProjection.clear();
    _generation++;
    _metadataGeneration++;
    _phase = TmdbLoadPhase.idle;
    _videoFallbackGeneration = -1;
    _videoPipelineGeneration = -1;
    _videoRequestInFlight = false;
    _error = null;
    _matchResult = null;
    _detail = null;
    _resolution = null;
    _availableSeasons = const [];
    _selectedSeason = -1;
    _seasonEpisodeCounts = const {};
    _episodes = const [];
    // 聚合缓存与导航源判定都属于「本次作品」：清状态时一并归零，
    // 否则下一次进详情页会带着上一部剧的季集元数据或上一站的站点性质。
    _episodesBySeason = const {};
    _pendingSeasons.clear();
    _navSource = false;
    _sourcePayload = null;
    _sourceFilled.clear();
    _cast = const [];
    _creators = const [];
    _recommendations = const [];
    _videos = const [];
    _photos = const [];
    _busy = false;
    _vod = null;
    _activeLine = null;
    notifyListeners();
  }

  /// 清除错误（用户点击重试时）。
  void clearError() {
    if (_disposed || _error == null) return;
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _detailProjection.clear();
    _disposed = true;
    // 递增代际，使全部在途请求的回调失效（`04` §2.2）
    _generation++;
    _metadataGeneration++;
    super.dispose();
  }

  /// 默认选中季度（`04` §4.1）：优先第一个**非特别篇**季度。
  ///
  /// 仅当可播放季度只有特别篇时才回退到 `0`。
  static int _defaultSeasonOf(List<int> availableSeasons) {
    for (final season in availableSeasons) {
      if (season > 0) return season;
    }
    return availableSeasons.first;
  }

  Map<int, int> _seasonCountsFromDetail(
    Map<String, Object?> detail,
    Map<int, int> fallback,
  ) {
    final seasons = detail['seasons'];
    final counts = <int, int>{};
    for (final raw in seasons is List ? seasons : const <Object?>[]) {
      if (raw is! Map) continue;
      final number = raw['season_number'];
      final count = raw['episode_count'];
      final seasonNumber = number is int
          ? number
          : (number is num ? number.toInt() : null);
      final episodeCount = count is int
          ? count
          : (count is num ? count.toInt() : null);
      if (seasonNumber == null || episodeCount == null) continue;
      if (episodeCount < 0 || (episodeCount == 0 && _sourcePayload == null)) {
        continue;
      }
      counts[seasonNumber] = episodeCount;
    }
    final payload = _sourcePayload;
    final episodes = detail['episodes'];
    if (payload?.identity.isTv == true && episodes is List) {
      counts.putIfAbsent(payload!.seasonNumber, () => episodes.length);
    }
    return counts.isEmpty ? fallback : counts;
  }
}
