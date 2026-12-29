/// 站点服务：首页、分类、详情、搜索、播放编排（§6.1、§8、§10.2）。
///
/// 职责边界：
/// - 只通过 [SpiderRouter] 调用运行时，不关心运行时是 HTTP API 还是 sidecar；
/// - 单站点失败不得阻塞其他站点，错误以 [AppError] 向上传递；
/// - 播放决策交给 [PlaybackResolver]，本层只负责补全站点与播放结果上下文。
library;

import 'dart:async';

import '../core/app_error.dart';
import '../core/detail_source_merge.dart';
import '../core/history_share_detail.dart';
import '../core/http_api.dart';
import '../core/parse_failover.dart';
import '../core/parse_runtime.dart';
import '../core/playback.dart';
import '../core/playback_lines.dart';
import '../core/protocol.dart';
import '../core/request_cancellation.dart';
import '../core/source_swap.dart';
import '../core/startup_probe.dart';
import 'android_playback_bridge.dart';
import 'cancellable_probe_runtime.dart';
import 'parse_service.dart';
import 'sidecar_runtime.dart';
import 'spider_router.dart';
import 'storage.dart';

/// 一次站点调用的结果，附带耗时用于健康统计。
class SiteCallResult<T> {
  const SiteCallResult({
    required this.value,
    required this.latency,
    this.fromCache = false,
    this.warnings = const [],
  });

  final T value;
  final Duration latency;
  final bool fromCache;

  /// 部分资源失败时保留可用结果，同时让详情页显示失败线路及重试入口。
  final List<AppError> warnings;
}

/// Diagnostic evidence only; never a promise that media is playable.
class SitePlaybackProbe {
  const SitePlaybackProbe({required this.candidate, required this.reason});
  final bool candidate;
  final String reason;
}

/// 站点服务。
class SiteService {
  SiteService({
    required this.appConfig,
    required this.router,
    this.database,
    this.playbackBridge,
    this.userAgent = HttpApiRequestBuilder.defaultUserAgent,
  });

  final AppConfig appConfig;
  final SpiderRouter router;
  final AndroidPlaybackBridge? playbackBridge;

  /// 本地数据库（可为空：存储不可用时降级运行）。
  final AppDatabase? database;
  AppDatabase? get _database => database;
  final String userAgent;
  final Map<String, Future<void>> _folderRequestTails = {};

  Future<T> _folderRequest<T>(Site site, Future<T> Function() body) {
    final previous = _folderRequestTails[site.key] ?? Future<void>.value();
    final result = previous.then((_) => body());
    late final Future<void> tail;
    tail = result.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_folderRequestTails[site.key], tail)) {
        _folderRequestTails.remove(site.key);
      }
    });
    _folderRequestTails[site.key] = tail;
    return result;
  }

  List<HeaderRule> get _globalHeaders => appConfig.headers;

  Site? siteByKey(String key) {
    for (final site in appConfig.sites) {
      if (site.key == key) return site;
    }
    return null;
  }

  /// 记录一次调用结果（§14.2），存储不可用时静默跳过。
  void _record(
    String siteKey,
    HealthAction action,
    bool success,
    Duration latency,
    String? error,
  ) {
    final database = _database;
    if (database == null) return;
    try {
      database.recordHealth(
        siteKey: siteKey,
        action: action,
        success: success,
        latencyMs: latency.inMilliseconds,
        error: error,
      );
    } catch (_) {
      // 健康统计失败不得影响主流程。
    }
  }

  /// 执行一次站点调用并记录健康统计。
  ///
  /// 泛型：目录展开（[folderPlaybackLines]）要的是一次调用里的**中间产物**，
  /// 不是 [SiteResult]。健康统计与异常包装对谁都一样，所以结果类型留给调用点
  /// 推断——写成死 [SiteResult] 就得为它在外面再套一层，统计口径反而会分叉。
  Future<SiteCallResult<T>> _call<T>(
    String siteKey,
    HealthAction action,
    Future<T> Function() body, {
    RequestCancellation? cancellation,
    bool recordUnsupported = false,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      cancellation?.throwIfCancelled();
      final operation = body();
      final value = await (cancellation?.bind(operation) ?? operation);
      cancellation?.throwIfCancelled();
      startupSync(
        StartupTask.siteHealth,
        () => _record(siteKey, action, true, stopwatch.elapsed, null),
      );
      return SiteCallResult(value: value, latency: stopwatch.elapsed);
    } catch (error, stackTrace) {
      final effectiveError = cancellation?.reason ?? error;
      final failure = effectiveError is AppError
          ? effectiveError.withDiagnostics(stackTrace: stackTrace)
          : AppError(
              AppErrorKind.unknown,
              '$effectiveError',
              cause: effectiveError,
              stackTrace: stackTrace,
            );
      if (failure.kind != AppErrorKind.siteCancelled &&
          (recordUnsupported || failure.kind != AppErrorKind.siteUnsupported)) {
        startupSync(
          StartupTask.siteHealth,
          () => _record(siteKey, action, false, stopwatch.elapsed, failure.logLine),
        );
      }
      throw failure;
    }
  }

  /// 首页：`class` + `list`（§8.3）。
  Future<SiteCallResult<SiteResult>> home(
    Site site, {
    RequestCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final runtime = router.runtimeFor(site);
    return _call(
      site.key,
      HealthAction.home,
      () => cancellation != null && runtime is CancellableProbeRuntime
          ? (runtime as CancellableProbeRuntime).homeCancellable(
              site,
              cancellation: cancellation,
            )
          : runtime.home(site),
      cancellation: cancellation,
    );
  }

  /// 分类：支持分页与筛选（§7.4.7）。
  Future<SiteCallResult<SiteResult>> category(
    Site site, {
    required String typeId,
    int page = 1,
    Map<String, String> filters = const {},
    RequestCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final runtime = router.runtimeFor(site);
    return _call(
      site.key,
      HealthAction.category,
      () => cancellation != null && runtime is CancellableProbeRuntime
          ? (runtime as CancellableProbeRuntime).categoryCancellable(
              site,
              typeId: typeId,
              page: page,
              filters: filters,
              cancellation: cancellation,
            )
          : runtime.category(
              site,
              typeId: typeId,
              page: page,
              filters: filters,
            ),
      cancellation: cancellation,
    );
  }

  /// 详情（§8.3）。
  Future<SiteCallResult<SiteResult>> detail(
    Site site,
    String vodId, {
    VodIdentityHint? identity,

    /// 观测回调：只用于详情诊断，区分「解析运行时」与「站点调用」两段。
    void Function(String stage)? onStage,
    bool Function()? isCurrent,
  }) async {
    void checkCurrent() {
      if (isCurrent != null && !isCurrent()) {
        throw AppError(AppErrorKind.siteCancelled, '详情请求已取消');
      }
    }

    checkCurrent();
    onStage?.call('runtime_resolve_start');
    // Registration/runtime changes may invalidate the earlier AppState preflight.
    // Recheck before synchronous materialization, without redoing JVM discovery.
    onStage?.call('runtime_preflight_start');
    if (site.type == SiteType.spider) {
      await router.prepareAvailability([site], foreground: true);
    }
    onStage?.call('runtime_preflight_end');
    checkCurrent();
    onStage?.call('runtime_materialize_start');
    final runtime = router.runtimeFor(site);
    onStage?.call('runtime_materialize_end');
    onStage?.call('runtime_resolve_end');
    return _call(site.key, HealthAction.detail, () {
      checkCurrent();
      return runtime.detail(site, vodId, identity: identity);
    });
  }

  Future<SiteCallResult<SiteResult>> probeDetail(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
    required RequestCancellation cancellation,
    required bool Function() isCurrent,
  }) async {
    cancellation.throwIfCancelled();
    final runtime = router.runtimeFor(site);
    return _call(site.key, HealthAction.detail, () async {
      if (!isCurrent()) throw AppError(AppErrorKind.siteCancelled, '详情探针已过期');
      final operation = runtime is CancellableDetailProbeRuntime
          ? (runtime as CancellableDetailProbeRuntime).detailCancellable(
              site,
              vodId,
              identity: identity,
              cancellation: cancellation,
            )
          : runtime.detail(site, vodId, identity: identity);
      final value = await cancellation.bind(operation);
      if (!isCurrent()) throw AppError(AppErrorKind.siteCancelled, '详情探针已过期');
      return value;
    }, cancellation: cancellation);
  }

  Future<SitePlaybackProbe> probePlayback(
    Site site, {
    required String episodeTarget,
    String? flag,
    String? vodId,
    required RequestCancellation cancellation,
    required bool Function() isCurrent,
  }) async {
    void current() {
      cancellation.throwIfCancelled();
      if (!isCurrent()) throw AppError(AppErrorKind.siteCancelled, '播放探针已过期');
    }

    current();
    if (site.type >= 0 && site.type <= 2) {
      try {
        final decision = PlaybackResolver.decide(
          PlaybackResolutionInput(
            site: site,
            episodeTarget: episodeTarget,
            flag: flag,
          ),
        );
        return SitePlaybackProbe(
          candidate: decision.action == PlaybackAction.direct,
          reason: decision.action == PlaybackAction.direct
              ? '取得候选地址（未验证媒体）'
              : '待外部解析（未执行解析）',
        );
      } on AppError catch (error) {
        if (error.kind != AppErrorKind.playbackParserRequired) rethrow;
        return const SitePlaybackProbe(
          candidate: false,
          reason: '待外部解析（未执行解析；无播放入口）',
        );
      }
    }
    final runtime = router.runtimeFor(site);
    if (runtime is! DiagnosticPlayRuntime) {
      return const SitePlaybackProbe(
        candidate: false,
        reason: '跳过：避免影响在播会话；运行时未提供隔离播放探针',
      );
    }
    final outcome = await _call(
      site.key,
      HealthAction.play,
      () async {
        current();
        final raw = await cancellation.bind(
          (runtime as DiagnosticPlayRuntime).playDiagnostic(
            site,
            episodeTarget: episodeTarget,
            flag: flag,
            vodId: vodId,
            cancellation: cancellation,
            isCurrent: isCurrent,
          ),
        );
        current();
        final selected =
            raw.qualityIndex >= 0 && raw.qualityIndex < raw.qualities.length
            ? raw.qualityIndex
            : 0;
        final target =
            (raw.qualities.isEmpty ? raw.playUrl : raw.qualities[selected].url)
                ?.trim() ??
            '';
        if (target.isEmpty) {
          throw AppError(AppErrorKind.playbackUrlMissing, '播放探针未返回地址');
        }
        if (raw.parse == 1 || raw.jx == 1) {
          return const SitePlaybackProbe(
            candidate: false,
            reason: '待外部解析（parse/jx；未执行解析）',
          );
        }
        if (!looksLikeMediaUrl(target)) {
          throw AppError(AppErrorKind.playbackUrlMissing, '播放探针返回的地址无效');
        }
        return const SitePlaybackProbe(
          candidate: true,
          reason: '取得候选地址（未验证媒体；第三方 play 可能有内部副作用）',
        );
      },
      cancellation: cancellation,
      recordUnsupported: false,
    );
    return outcome.value;
  }

  /// 目录资源自动展开为普通影片的多线路详情，UI 不需要处理分享链。
  Future<SiteCallResult<SiteResult>> folderDetail(
    Site site,
    Vod parent, {
    bool Function()? isCurrent,
    void Function(SiteResult result)? onProgress,
  }) async {
    var warnings = const <AppError>[];
    final outcome = await _call(site.key, HealthAction.detail, () async {
      final expanded = await _expandFolder(
        site,
        parent,
        isCurrent: isCurrent,
        onProgress: onProgress == null
            ? null
            : (partial) => onProgress(_folderDetailResult(parent, partial)),
      );
      warnings = expanded.warnings;
      return _folderDetailResult(parent, expanded);
    });
    return SiteCallResult(
      value: outcome.value,
      latency: outcome.latency,
      warnings: warnings,
    );
  }

  SiteResult _folderDetailResult(Vod parent, _FolderExpansion expanded) {
    final merged = mergeFolderDisplay(
      parent: parent,
      entries: expanded.displayEntries,
    );
    final vod = Vod.fromJson({
      ...merged.toJson(),
      'vod_tag': 'file',
      'vod_play_from': expanded.names.join(r'$$$'),
      'vod_play_url': [
        for (final episodes in expanded.episodes)
          episodes.map((e) => '${e.name}\$${e.url}').join('#'),
      ].join(r'$$$'),
      bridgePlaybackFlagsKey: Map<String, String>.of(expanded.sourceFlags),
    })!;
    return SiteResult(list: [vod]);
  }

  /// 目录展开成「线路 + 路由」，供播放器从历史补齐选集入口。
  ///
  /// 为什么与 [folderDetail] 共用 [_expandFolder]：用户从历史进播放器后看到的
  /// 线路必须和目录页/详情页完全一致（同样的合并命名、同样的分集）。两处各写
  /// 一遍时，重名追加 ` (2)`、清洗 `$$$` 这类细节迟早会漂移。
  ///
  /// 与详情页的区别只有一处：这里还要产出 [SwapLineRoute]。网盘聚合的目录条目
  /// 自己不是影片，换集必须回到**条目自己的** `vod_id`——拿父目录 id 去 `ids=`
  /// 会被站源判为业务错误（真机实测 2026-10-20）。
  Future<PlaybackLines> folderPlaybackLines(
    Site site,
    Vod parent, {
    bool Function()? isCurrent,
  }) async {
    final outcome = await _call(site.key, HealthAction.detail, () async {
      final expanded = await _expandFolder(site, parent, isCurrent: isCurrent);
      final routes = <String, SwapLineRoute>{};
      final lines = <VodPlayLine>[];
      for (var index = 0; index < expanded.names.length; index++) {
        final name = expanded.names[index];
        lines.add(
          VodPlayLine(
            flag: name,
            episodes: expanded.episodes[index],
            sourceFlag: expanded.sourceFlags[name],
          ),
        );
        final entryVodId = expanded.entryVodIds[name];
        if (entryVodId != null) {
          routes[name] = SwapLineRoute(
            siteKey: site.key,
            siteName: site.name,
            vodId: entryVodId,
          );
        }
      }
      return PlaybackLines(
        lines: lines,
        routes: routes,
        warnings: expanded.warnings,
      );
    });
    return outcome.value;
  }

  /// 目录展开的共用实现：`t=<folder_id>` 分类 → 逐条目详情 → 合并命名。
  ///
  /// 输出按**线路展示名**索引：`names` 与 `episodes` 一一对应，`sourceFlags`
  /// 与 `entryVodIds` 用同名键查。三者必须同批产出，否则线路与来源会错配。
  Future<_FolderExpansion> _expandFolder(
    Site site,
    Vod parent, {
    bool Function()? isCurrent,
    void Function(_FolderExpansion expansion)? onProgress,
  }) async {
    void checkCurrent() {
      if (isCurrent != null && !isCurrent()) {
        throw AppError(AppErrorKind.siteCancelled, '详情请求已取消');
      }
    }

    checkCurrent();
    final entries = (await _folderRequest(site, () {
      checkCurrent();
      return category(site, typeId: parent.vodId);
    })).value.list;
    final names = <String>[];
    final episodes = <List<VodEpisode>>[];
    final displayEntries = <Vod>[];
    final sourceFlags = <String, String>{};
    final entryVodIds = <String, String>{};
    final warnings = <AppError>[];
    // 顺序读取，兼容使用共享 Spider 上下文的网关；离开页面后不再发后续请求。
    final recovered = parent is RecoveredHistoryDirectory ? parent : null;
    for (final entry in entries) {
      checkCurrent();
      if (entry.vodId == recovered?.saved.vodId) continue;
      var added = false;
      try {
        final responses = playLinesOf(entry).isNotEmpty
            ? [entry]
            : (await _folderRequest(site, () {
                checkCurrent();
                return detail(site, entry.vodId, isCurrent: isCurrent);
              })).value.list;
        checkCurrent();
        final items = recovered == null
            ? responses
            : responses.where(recovered.accepts);
        if (recovered != null && items.isEmpty) {
          throw AppError(AppErrorKind.playbackUrlMissing, '未能确认该线路属于历史中的作品');
        }
        displayEntries.addAll(items);
        final lines = items.expand(playLinesOf).toList();
        if (lines.isEmpty) {
          throw AppError(AppErrorKind.playbackUrlMissing, '未返回可播放的分集');
        }
        for (final line in lines) {
          final providerName = _bridgeProviderName(entry.vodName);
          final label =
              (lines.length == 1
                      ? providerName
                      : '$providerName · ${line.displayName}')
                  .replaceAll(r'$$$', ' ');
          var name = label;
          for (var duplicate = 2; sourceFlags.containsKey(name); duplicate++) {
            name = '$label ($duplicate)';
          }
          names.add(name);
          episodes.add(line.episodes);
          sourceFlags[name] = line.playbackFlag;
          entryVodIds[name] = entry.vodId;
        }
        added = true;
      } catch (error) {
        checkCurrent();
        final failure = error is AppError
            ? error
            : AppError(AppErrorKind.unknown, '资源详情加载失败', cause: error);
        warnings.add(
          AppError(
            failure.kind,
            '线路「${entry.vodName}」加载失败，可刷新详情重试',
            detail: failure.message,
            retryable: true,
            cause: failure,
          ),
        );
      }
      if (added && onProgress != null) {
        checkCurrent();
        try {
          onProgress(
            _FolderExpansion(
              names: List.of(names),
              episodes: List.of(episodes),
              displayEntries: List.of(displayEntries),
              sourceFlags: Map.of(sourceFlags),
              entryVodIds: Map.of(entryVodIds),
              warnings: List.of(warnings),
            ),
          );
        } catch (_) {
          // Progress observers must not turn usable source results into failure.
        }
      }
    }
    checkCurrent();
    if (names.isEmpty && recovered == null) {
      throw AppError(
        AppErrorKind.playbackUrlMissing,
        '该影片的线路均未返回分集，请刷新重试或换源',
        detail: warnings.map((e) => e.message).join('；'),
        retryable: true,
      );
    }
    return _FolderExpansion(
      names: names,
      episodes: episodes,
      displayEntries: displayEntries,
      sourceFlags: sourceFlags,
      entryVodIds: entryVodIds,
      warnings: warnings,
    );
  }

  static String _bridgeProviderName(String raw) {
    final name = raw.split('#').first.trim();
    return switch (name.toLowerCase()) {
      '百度' || 'baidu' => 'baidu',
      '夸克' || 'quark' => 'quark',
      'uc' => 'uc',
      '阿里' || '阿里云' || 'ali' => 'ali',
      '115' => '115',
      _ => name.isEmpty ? raw.trim() : name,
    };
  }

  /// 搜索（§14.1）。
  ///
  /// [cache] 控制是否**参与搜索响应缓存**（读写双向）。
  ///
  /// 为什么需要它与 [useCache] 分开：缓存键只有 `(关键词, 站点)`
  /// （`AppDatabase.readSearchCache`），语义上只代表**第 1 页**。
  /// 分页请求若走缓存会出现两个真缺陷（实测）：
  /// 1. 翻第 2 页时命中第 1 页的缓存 → 内容指纹与第 1 页相同 → 被分页逻辑
  ///    误判为「该站点内容重复、已耗尽」，用户看到「已全部加载（1 页）」；
  /// 2. 第 2 页的结果会被写进 `(关键词, 站点)` 这个键 → 之后重新搜同一关键词
  ///    时，第 1 页位置显示的是第 2 页内容。
  /// 因此 `page > 1` 的请求必须传 [cache] = false。
  ///
  /// [client] 是本次搜索专属的 HTTP 客户端（并发搜索用来支持「取消即掐断
  /// 在途连接」）；为 null 时沿用路由缓存的运行时。只有 HTTP API 运行时
  /// 会用到它，sidecar / cat-http 站点照旧。
  Future<SiteCallResult<SiteResult>> search(
    Site site, {
    required String keyword,
    int page = 1,
    bool quick = false,
    bool useCache = true,
    bool cache = true,
    HttpApiClient? client,
    RequestCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final database = _database;
    if (cache && useCache && database != null) {
      try {
        final cached = database.readSearchCache(
          keyword: keyword,
          siteKey: site.key,
        );
        if (cached is Map) {
          final result = HttpApiResponseParser.parse(
            _toJsonText(cached),
            siteKey: site.key,
            responseUri: site.type <= 1 ? Uri.tryParse(site.api) : null,
          );
          return SiteCallResult(
            value: result,
            latency: Duration.zero,
            fromCache: true,
          );
        }
      } catch (_) {
        // 缓存损坏时按未命中处理。
      }
    }

    final outcome = await _call(
      site.key,
      HealthAction.home,
      () => router.search(
        site,
        keyword: keyword,
        page: page,
        quick: quick,
        client: client,
        cancellation: cancellation,
      ),
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    if (cache && database != null) {
      try {
        database.cacheSearch(
          keyword: keyword,
          siteKey: site.key,
          payload: outcome.value.toCacheJson(),
        );
      } catch (_) {
        // 缓存写入失败不影响搜索结果。
      }
    }
    return outcome;
  }

  /// 解析一次剧集播放（§7.4.8、§10.2、§12）。
  ///
  /// 返回的 [PlaybackDecision] 只可能是 [PlaybackAction.direct] 或
  /// [PlaybackAction.needParser]（后者已由解析器解析完成，仍是直接可播放的 url）；
  /// 真正无法解析时抛出 [AppErrorKind.playbackParserRequired]。
  Future<SiteCallResult<PlaybackDecision>> resolvePlayback({
    required Site site,
    required String episodeTarget,
    String? flag,
    String? vodId,
    int? qualityIndex,
    ParseService? parseService,
    ParseFailoverSettings? parseFailover,
    String? preferredParseName,
    bool Function()? isCurrent,
  }) => _resolvePlayback(
    site: site,
    episodeTarget: episodeTarget,
    flag: flag,
    vodId: vodId,
    qualityIndex: qualityIndex,
    parseService: parseService,
    parseFailover: parseFailover,
    preferredParseName: preferredParseName,
    isCurrent: isCurrent,
  );

  JvmPlaybackPreload? createJvmPlaybackPreload(Site site) {
    final runtime = router.runtimeFor(site);
    return runtime is SidecarRuntime ? runtime.createPlaybackPreload() : null;
  }

  Future<PlaybackDecision?> resolvePlaybackForPreload({
    required Site site,
    required String episodeTarget,
    required String flag,
    required String vodId,
    required bool Function() isCurrent,
    required RequestCancellation cancellation,
    JvmPlaybackPreload? jvm,
  }) async {
    final runtime = router.runtimeFor(site);
    if (!(jvm?.belongsTo(runtime) ?? runtime is HttpApiRuntime) ||
        _folderRequestTails.containsKey(site.key) ||
        !isCurrent()) {
      return null;
    }
    try {
      return (await _resolvePlayback(
        site: site,
        episodeTarget: episodeTarget,
        flag: flag,
        vodId: vodId,
        isCurrent: isCurrent,
        preloadCancellation: cancellation,
        jvmPreload: jvm,
      )).value;
    } on AppError {
      return null;
    }
  }

  Future<SiteCallResult<PlaybackDecision>> _resolvePlayback({
    required Site site,
    required String episodeTarget,
    String? flag,
    String? vodId,
    int? qualityIndex,
    ParseService? parseService,
    ParseFailoverSettings? parseFailover,
    String? preferredParseName,
    bool Function()? isCurrent,
    RequestCancellation? preloadCancellation,
    JvmPlaybackPreload? jvmPreload,
  }) async {
    final preloadOnly = preloadCancellation != null;
    final runtime = router.runtimeFor(site);
    final stopwatch = Stopwatch()..start();

    // 站点播放入口回调必须真实参与解析的站点：
    // - `type=3` Spider 站点（含猫源 / JS / PC Java）的剧集目标常是**站点播放入口的
    //   输入**（详情 `vod_play_url` 里该集 `$` 之后的值），而不是可直连的媒体地址。
    //   以网盘线路为例：
    //     episodeTarget = `https://pan.baidu.com/s/...|...|<base64>`
    //   裸 scheme 是 https，若按普通 HTTP API 站点的「直链初判」会把它当成直链直接给
    //   播放器，于是网盘分享页被当 html 流 → `Failed to recognize file format`（实测）。
    //   参考实现（Silent1566/webhtv）对 `type=3` 在 `playerContent` 里**无条件**先调
    //   `/play`（`site.recent().spider().playerContent(flag, id, ...)`），从不做这种短路。
    // - `type=4`（HTTP API + Base64 ext）同理：参考实现在 `playerContent` 里对
    //   `site.getType() == 4` **无条件**用 `play=<剧集目标>&flag=<线路>` 调站点 `api`，
    //   从不先做直链初判。实测 T4 站点（`http://192.168.50.50:3000/video/木偶`）的
    //   剧集目标本身就是**带时效签名的 CDN 直链**，但它只有在播放入口返回的
    //   `header`（如 115 CDN 必需的 `user-agent: Mozilla/5.0 115Browser/…`）下才可取流；
    //   平台型 T4 站点（`movie360`/`iqiyi`/`mgtv`/`youku`）更依赖播放入口的 `parse=1`
    //   才能拿到解析器地址。此前 PC 端把 `type=4` 当普通 HTTP API 站点处理，只对
    //   **站点自身声明的 `playUrl`** 才调播放入口，而 T4 站点的播放入口就是 `api`，
    //   于是**所有** T4 站点都落到「目标不是直链且未声明 playUrl」→
    //   `playbackParserRequired`（用户实测日志：`site=木偶 playbackParserRequired`）。
    //   因此这里对 `type=3`/`type=4` 跳过直链初判，一律先向播放入口取真实地址；普通
    //   HTTP API 站点（`type=0/1/2`）保留原有初判，避免多余网络请求。
    // 注意：SpiderNull / Unsupported 站点的 runtime 会在播放入口如实报错，
    // 不会伪装成直链成功。
    final mustCallPlay =
        site.type == SiteType.spider || site.type == SiteType.jsonApiBase64Ext;

    PlaybackDecision? preliminary;
    if (!mustCallPlay) {
      try {
        preliminary = PlaybackResolver.decide(
          PlaybackResolutionInput(
            site: site,
            episodeTarget: episodeTarget,
            flag: flag,
            // `json:` / `parse:<名称>` 前缀本身就是「必须走解析器」的声明
            // （安卓 `ParseJob.setParse`），按 parse=1 处理，免得被
            // 「目标不是直链」拒绝。
            parse: isParsePrefixedTarget(episodeTarget) ? 1 : null,
            globalHeaders: _globalHeaders,
          ),
        );
      } on AppError {
        preliminary = null;
      }
    }

    if (!mustCallPlay && preliminary != null) {
      // §12：parse=1/jx=1 的目标 → 执行解析器；否则直接播放。
      if (preliminary.action == PlaybackAction.needParser) {
        if (preloadOnly) throw AppError(AppErrorKind.siteCancelled, '预载不执行解析器');
        final resolved = await _runParser(
          site: site,
          target: preliminary.url ?? episodeTarget,
          inputDecision: preliminary,
          flag: flag,
          parse: preliminary.parse,
          jx: preliminary.jx,
          parseService: parseService,
          parseFailover: parseFailover,
          stopwatch: stopwatch,
          preferredParseName: preferredParseName,
        );
        return SiteCallResult(value: resolved, latency: stopwatch.elapsed);
      }
      if (!preloadOnly) {
        _record(site.key, HealthAction.play, true, stopwatch.elapsed, null);
      }
      return SiteCallResult(value: preliminary, latency: stopwatch.elapsed);
    }

    // 需要向播放入口取回真实地址（站点 playUrl）。
    try {
      Future<SiteResult> requestPlay() {
        if (isCurrent != null && !isCurrent()) {
          throw AppError(AppErrorKind.siteCancelled, '播放请求已取消');
        }
        if (jvmPreload != null) {
          return jvmPreload.play(
            episodeTarget: episodeTarget,
            flag: flag ?? '',
            cancellation: preloadCancellation!,
            isCurrent: isCurrent!,
          );
        }
        if (preloadCancellation != null && runtime is HttpApiRuntime) {
          return runtime.playCancellable(
            site,
            episodeTarget: episodeTarget,
            flag: flag,
            cancellation: preloadCancellation,
          );
        }
        return runtime.play(
          site,
          episodeTarget: episodeTarget,
          flag: flag,
          vodId: vodId,
        );
      }

      // Early playback must not race a folder detail on a shared gateway context.
      final playResult = await (_folderRequestTails.containsKey(site.key)
          ? _folderRequest(site, requestPlay)
          : requestPlay());
      // `type=3` 的剧集目标是**播放入口的输入**（网盘分享页等），不是媒体地址。
      // 播放入口没给出地址时**不得回退到 episodeTarget**——那会把分享页 HTML
      // 交给播放器（`Failed to recognize file format`）。实测上游对部分网盘线路
      // （如夸克）就是返回 `{urls:[], header:{}}`，属**上游没有地址**，应如实报错
      // 以便 UI 引导换源，而不是伪装成可播放。
      // 普通 HTTP API 站点（`type=0/1/2/4`）的 `playUrl` 前缀回退语义不受影响。
      final defaultIndex =
          playResult.qualityIndex >= 0 &&
              playResult.qualityIndex < playResult.qualities.length
          ? playResult.qualityIndex
          : 0;
      final selectedIndex =
          qualityIndex != null &&
              qualityIndex >= 0 &&
              qualityIndex < playResult.qualities.length
          ? qualityIndex
          : defaultIndex;
      final selectedResult = playResult.copyWith(qualityIndex: selectedIndex);
      final playTarget = playResult.qualities.isEmpty
          ? playResult.playUrl
          : playResult.qualities[selectedIndex].url;
      if (playTarget == null && mustCallPlay) {
        throw AppError(
          AppErrorKind.playbackUrlMissing,
          '播放入口未返回播放地址',
          detail:
              '站点=${site.key} 线路=${flag ?? ""} 目标=${redactUrl(episodeTarget)}',
        );
      }
      // 播放入口给了地址但该地址仍不可播（如 `tvb_yunbao` 的「剧情简介」线路回
      // `parse=0` + `url:"vwnet-07cd…"` 这类站点内占位串）。此时 [PlaybackResolver]
      // 会抛「剧集目标不是直链，且站点未声明 playUrl 前缀」——对 `type=4` 这句话是
      // **错的**：T4 根本没有 `playUrl` 概念，播放入口就是 `api` 且已经调过了。
      // 实测该文案把排查方向引向「站点缺 playUrl」（用户报告的同一类困惑）。
      // 因此这里把兜底错误换成**如实描述实际发生了什么**并带上播放入口返回值。
      final resolved = _resolvePlayEntryTarget(
        site: site,
        playResult: selectedResult,
        playTarget: playTarget,
        episodeTarget: episodeTarget,
        flag: flag,
        globalHeaders: _globalHeaders,
      );
      final failure = resolved.failure;
      if (failure != null) throw failure;
      var decision = resolved.decision;
      if (decision.action == PlaybackAction.needParser) {
        if (preloadOnly) throw AppError(AppErrorKind.siteCancelled, '预载不执行解析器');
        final parseTarget = decision.url ?? episodeTarget;
        decision = await _runParser(
          site: site,
          target: parseTarget,
          // 安卓 `Result.getRealUrl() = playUrl + url`：解析入口（可能带
          // `json:`/`parse:` 前缀）来自播放入口时，要解析的目标仍是剧集自身地址。
          targetSuffix: parseTarget == episodeTarget ? null : episodeTarget,
          // 播放入口返回的 Result.click：站点没声明 click 时用它注入解析页。
          resultClick: playResult.click,
          inputDecision: decision,
          flag: flag,
          parse: decision.parse,
          jx: decision.jx,
          parseService: parseService,
          parseFailover: parseFailover,
          stopwatch: stopwatch,
          preferredParseName: preferredParseName,
        );
      }
      if (!preloadOnly) {
        if (playbackBridge != null) {
          decision = await playbackBridge!.resolveDecision(site, decision);
        }
        _record(site.key, HealthAction.play, true, stopwatch.elapsed, null);
      }
      return SiteCallResult(value: decision, latency: stopwatch.elapsed);
    } catch (error) {
      final failure = error is AppError
          ? error
          : AppError(AppErrorKind.unknown, '$error', cause: error);
      if (!preloadOnly && failure.kind != AppErrorKind.siteCancelled) {
        _record(
          site.key,
          HealthAction.play,
          false,
          stopwatch.elapsed,
          failure.logLine,
        );
      }
      throw failure;
    }
  }

  /// 把播放入口返回值变成播放决策；不可播时给出**如实**的错误。
  ///
  /// 为什么需要它：对 `type=3`/`type=4` 这类「剧集目标必须先送播放入口」的站点，
  /// [PlaybackResolver] 的兜底文案（「站点未声明 playUrl 前缀」）在语义上是错的——
  /// 播放入口**已经调过**，问题由在播放入口返回的东西不可播。用户报告的缺陷正是
  /// 被这类错位文案误导（`site=木偶 playbackParserRequired: 站点 木偶 未声明 playUrl`）。
  _PlayEntryResolution _resolvePlayEntryTarget({
    required Site site,
    required SiteResult playResult,
    required String? playTarget,
    required String episodeTarget,
    String? flag,
    required List<HeaderRule> globalHeaders,
  }) {
    final target = playTarget ?? episodeTarget;
    try {
      return _PlayEntryResolution(
        decision: PlaybackResolver.decide(
          PlaybackResolutionInput(
            site: site,
            episodeTarget: target,
            flag: flag,
            // 播放入口返回的地址带 `json:`/`parse:<名称>` 前缀时同样按 parse=1
            // 处理（与剧集目标前缀同一语义）。
            parse: isParsePrefixedTarget(target) ? 1 : playResult.parse,
            jx: playResult.jx,
            resultHeader: playResult.header,
            globalHeaders: globalHeaders,
            subs: playResult.subs,
            danmaku: playResult.danmaku,
            qualities: playResult.qualities,
            qualityIndex: playResult.qualityIndex,
          ),
        ),
      );
    } on AppError catch (error) {
      // 只重写「目标不可播」这一类；解析器/其它分类原样上抛（它们已可定位）。
      if (error.kind != AppErrorKind.playbackParserRequired &&
          error.kind != AppErrorKind.playbackUrlMissing) {
        rethrow;
      }
      final entryField = playTarget != null
          ? '播放入口返回 ${redactUrl(playTarget)}'
          : '播放入口未给出地址，剧集目标 ${redactUrl(episodeTarget)}';
      return _PlayEntryResolution(
        // `decision` 在 failure 非空时不会被使用；这里保留原错误对应的动作以
        // 避免引入无意义的占位值。
        decision: PlaybackDecision(
          action: error.kind == AppErrorKind.playbackUrlMissing
              ? PlaybackAction.direct
              : PlaybackAction.needParser,
        ),
        failure: AppError(
          AppErrorKind.playbackParserRequired,
          '播放入口返回的目标不是可播放地址',
          detail: '站点=${site.key} 线路=${flag ?? ""} $entryField',
        ),
      );
    }
  }

  /// 执行一次解析（§12.2→§12.3）。
  ///
  /// 解析失败抛 [AppErrorKind.parse*]，由调用方决定是否回退直接换源（不静默）。
  /// 成功则返回 [PlaybackAction.direct] 的解析结果（携带解析出的 Header/字幕/弹幕）。
  ///
  /// [targetSuffix] 是安卓 `Result.getUrl().v()`（剧集自身地址）：只有 [target]
  /// 是播放入口返回的 `playUrl`（可能带 `json:`/`parse:<名称>` 前缀）时才需要。
  Future<PlaybackDecision> _runParser({
    required Site site,
    required String target,
    required PlaybackDecision inputDecision,
    String? flag,
    int? parse,
    int? jx,
    ParseService? parseService,
    ParseFailoverSettings? parseFailover,
    required Stopwatch stopwatch,
    String? targetSuffix,
    String? resultClick,
    String? preferredParseName,
  }) async {
    final service = parseService ?? (parseService = ParseService());
    final ParseTargetSpec spec;
    try {
      spec = resolveParseTarget(
        target: target,
        targetSuffix: targetSuffix,
        // 选择用「含超级解析」的列表（安卓把 Parse.god() 插在第 0 位）；
        // 执行仍用配置原文，超级解析内部要的就是真实解析器清单。
        parses: appConfig.playbackParsers,
        flag: flag,
        preferredParseName: preferredParseName,
      );
    } on ParseSelectionException catch (error) {
      // 解析器选择失败（没配置解析器 / 选中的类型未知）原本是裸 Exception，
      // 直接外抛会让「按 AppError 分类提示与回退」的调用链失去可诊断性。
      // 这里统一成本层的解析错误，文案保持原样（它本来就指名了缺什么）。
      throw AppError(
        AppErrorKind.parseInvalid,
        error.message,
        detail: '站点=${site.key} 目标=${redactUrl(target)}',
        cause: error,
      );
    }
    final outcome = await service.runWithFallback(
      selection: spec.selection,
      entries: appConfig.parses,
      webUrl: spec.webUrl,
      flag: flag,
      source: (jx ?? 0) == 1 ? 'jx' : 'parse',
      failover: parseFailover ?? const ParseFailoverSettings.defaults(),
      // 安卓 `ParseJob.setParse`/`getClick`：type=0/4 的页面注入脚本，取值顺序是
      // **站点 `click` 优先，其次 Result.click**（`getClick` 的两级回退）；
      // `config.rules` 决定哪些请求算媒体候选。
      sniffClick:
          asNonEmptyString(site.extra['click']) ??
          asNonEmptyString(resultClick),
      sniffRules: appConfig.rules,
    );
    // 解析结果应当是真实媒体地址（m3u8/mp4/dash…，§12.3「解析结果必须校验媒体
    // 类型」）。若解析器返回的是另一个待解析目标（对齐 Android
    // `Result.needParse()` 反向语义），判为循环（超限），不得无限嗅探（§12.3）。
    if (!looksLikeMediaUrl(outcome.url)) {
      throw AppError(
        AppErrorKind.parseInvalid,
        '解析结果不是媒体地址，疑似循环解析（最多 1 层）',
        detail: 'url=${redactUrl(outcome.url)}',
      );
    }
    // 可切换的解析源只对「由解析层自己挑解析器」的目标成立：`json:` /
    // `parse:<名称>` 是源站写死的解析器，手动换源会被前缀忽略，给一排点了
    // 无效的 chip 比不给更糟。
    final selectable = !isParsePrefixedTarget(target);
    return PlaybackDecision(
      action: PlaybackAction.direct,
      url: outcome.url,
      // 列**配置里**的解析器（含合成「超级解析」），选中态用本次**选择**
      // 而不是竞速胜出者：超级解析的胜出者随集变化，用它当选中项会让高亮
      // 每集乱跳。
      parseSources: selectable
          ? [for (final entry in appConfig.playbackParsers) entry.name]
          : const [],
      parseSource: spec.selection.entry.name,
      headers: HeaderMap.merge([
        inputDecision.headers,
        HeaderMap(outcome.headers),
      ]),
      format: outcome.format ?? inputDecision.format,
      flag: flag,
      reason: 'parsed-by:${outcome.entryName}',
      subs: {...inputDecision.subs, ...outcome.subs}.toList(),
      danmaku: {...inputDecision.danmaku, ...outcome.danmaku}.toList(),
      qualities: inputDecision.qualities,
      qualityIndex: inputDecision.qualityIndex,
    );
  }

  /// 解析详情里的多线路/多剧集（§8.3、§8.4）。
  static List<VodPlayLine> playLinesOf(Vod vod) => parseVodPlayLines(vod);

  static String _toJsonText(Map<Object?, Object?> value) {
    final buffer = StringBuffer('{');
    var first = true;
    for (final entry in value.entries) {
      if (!first) buffer.write(',');
      first = false;
      buffer
        ..write('"${entry.key}"')
        ..write(':')
        ..write(_encodeValue(entry.value));
    }
    buffer.write('}');
    return buffer.toString();
  }

  static String _encodeValue(Object? value) {
    if (value == null) return 'null';
    if (value is num || value is bool) return '$value';
    if (value is List) {
      return '[${value.map(_encodeValue).join(',')}]';
    }
    if (value is Map) return _toJsonText(value.cast<Object?, Object?>());
    // 站点文本统一按 JSON 字符串编码，避免手工拼接破坏转义。
    return _jsonString('$value');
  }

  static String _jsonString(String value) {
    final buffer = StringBuffer('"');
    for (final rune in value.runes) {
      switch (rune) {
        case 0x22:
          buffer.write(r'\"');
        case 0x5C:
          buffer.write(r'\\');
        case 0x0A:
          buffer.write(r'\n');
        case 0x0D:
          buffer.write(r'\r');
        case 0x09:
          buffer.write(r'\t');
        default:
          if (rune < 0x20) {
            buffer.write('\\u${rune.toRadixString(16).padLeft(4, '0')}');
          } else {
            buffer.writeCharCode(rune);
          }
      }
    }
    buffer.write('"');
    return buffer.toString();
  }
}

/// 播放入口返回值的解析结果：要么是可用决策，要么是**如实**的失败。
class _PlayEntryResolution {
  const _PlayEntryResolution({required this.decision, this.failure});

  final PlaybackDecision decision;

  /// 非空表示播放入口返回的目标不可播；调用方必须上抛，不得继续使用 [decision]。
  final AppError? failure;
}

/// 播放地址是否带 `json:` / `parse:<名称>` 前缀（安卓 `ParseJob.setParse`）。
bool isParsePrefixedTarget(String target) {
  final trimmed = target.trim();
  return trimmed.startsWith('json:') || trimmed.startsWith('parse:');
}

/// 一次解析的目标与前缀归一化结果。
class ParseTargetSpec {
  const ParseTargetSpec({required this.selection, required this.webUrl});

  final ParseSelection selection;

  /// 交给解析器的目标地址：type=1 拼在解析器 url 之后，type=0 拼在解析页之后。
  final String webUrl;
}

/// 解析 `json:` / `parse:<名称>` 前缀（对齐安卓 `ParseJob.setParse` 第 71-72 行）。
///
/// - `json:<解析器url>`：余下部分当作 **type=1 解析接口**，目标地址是剧集自身；
/// - `parse:<名称>`：用**指定名称**的解析器覆盖默认选择，目标地址是剧集自身；
/// - 其余：按 flag/默认规则选择解析器，目标就是 [target] 本身。
///
/// [targetSuffix] 只在 [target] 是播放入口返回的 `playUrl` 时非空。
ParseTargetSpec resolveParseTarget({
  required String target,
  required List<ParseEntry> parses,
  String? targetSuffix,
  String? flag,

  /// 用户本次播放手动指定的解析源名称（解析源切换栏，仅本次播放生效）。
  ///
  /// 为 null 时按默认优先级（flag 命中 → 超级解析 → 第一个可用）。
  String? preferredParseName,
}) {
  const jsonPrefix = 'json:';
  const namePrefix = 'parse:';
  final raw = target.trim();
  if (raw.startsWith(jsonPrefix)) {
    final parseUrl = raw.substring(jsonPrefix.length).trim();
    return ParseTargetSpec(
      selection: ParseSelection(
        entry: ParseEntry(
          name: _jsonTargetName(parseUrl),
          type: 1,
          url: parseUrl,
        ),
        kind: ParseKind.json,
      ),
      webUrl: targetSuffix ?? '',
    );
  }
  if (raw.startsWith(namePrefix)) {
    final name = raw.substring(namePrefix.length).trim();
    final matched = parses.where((entry) => entry.name == name).toList();
    if (matched.isEmpty) {
      throw AppError(
        AppErrorKind.parseInvalid,
        '指定的解析器不存在：$name',
        detail: '已配置：${parses.map((entry) => entry.name).join('、')}',
      );
    }
    return ParseTargetSpec(
      selection: ParseRuntime.select(parses, flag: flag, preferName: name),
      webUrl: targetSuffix ?? '',
    );
  }
  return ParseTargetSpec(
    selection: ParseRuntime.select(
      parses,
      flag: flag,
      preferName: preferredParseName,
    ),
    webUrl: target,
  );
}

String _jsonTargetName(String parseUrl) {
  final host = Uri.tryParse(parseUrl)?.host ?? '';
  return host.isEmpty ? 'json' : 'json:$host';
}

/// 目录展开的中间结果（[SiteService._expandFolder] 的返回值）。
///
/// 只在本文件内使用：`names` / `episodes` 按线路下标对齐，`sourceFlags` 与
/// `entryVodIds` 按线路展示名索引。详情页只关心前两组 + `displayEntries`，
/// 播放器补齐还要后两组才能把线路指回条目自己。
class _FolderExpansion {
  const _FolderExpansion({
    required this.names,
    required this.episodes,
    required this.displayEntries,
    required this.sourceFlags,
    required this.entryVodIds,
    required this.warnings,
  });

  /// 合并后的线路展示名（与 `vod_play_from` 里的顺序一致）。
  final List<String> names;

  /// 每条线路自己的分集，下标与 [names] 对齐。
  final List<List<VodEpisode>> episodes;

  /// 用于合并封面/简介的条目（[mergeFolderDisplay] 的输入）。
  final List<Vod> displayEntries;

  /// 线路展示名 → 站源要求的原始 playbackFlag。
  final Map<String, String> sourceFlags;

  /// 线路展示名 → 该线路所属**目录条目自己的** `vod_id`。
  final Map<String, String> entryVodIds;

  /// 单条线路展开失败的原因（详情页把它们作为重试提示显示）。
  final List<AppError> warnings;
}
