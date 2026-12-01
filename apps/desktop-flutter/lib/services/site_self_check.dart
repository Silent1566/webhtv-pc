import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';

import '../core/app_error.dart';
import '../core/http_api.dart';
import '../core/playback.dart';
import '../core/protocol.dart';
import '../core/request_cancellation.dart';
import 'cancellable_probe_runtime.dart';
import 'site_service.dart';
import 'spider_router.dart';

enum SiteCheckMode { quick, full }

enum SiteCheckScope { all, selected, available, local }

enum SiteCheckPhase { runtime, home, category, detail, search, play }

enum SiteCheckStageStatus {
  running,
  success,
  empty,
  failed,
  timedOut,
  cancelled,
  skipped,
}

enum SiteCheckStatus {
  queued,
  running,
  success,
  limited,
  empty,
  failed,
  timedOut,
  cancelled,
}

@immutable
class SiteCheckOptions {
  const SiteCheckOptions({
    this.mode = SiteCheckMode.quick,
    this.scope = SiteCheckScope.all,
    this.concurrency = 2,
    this.stepTimeout = const Duration(seconds: 10),
    this.slowThresholdMs = 8000,
    this.searchKeyword = '爱',
    this.playCheck = false,
  });
  const SiteCheckOptions.defaults() : this();
  final SiteCheckMode mode;
  final SiteCheckScope scope;
  final int concurrency;
  final Duration stepTimeout;
  final int slowThresholdMs;
  final String searchKeyword;
  final bool playCheck;

  SiteCheckOptions copyWith({
    SiteCheckMode? mode,
    SiteCheckScope? scope,
    int? concurrency,
    Duration? stepTimeout,
    int? slowThresholdMs,
    String? searchKeyword,
    bool? playCheck,
  }) => SiteCheckOptions(
    mode: mode ?? this.mode,
    scope: scope ?? this.scope,
    concurrency: concurrency ?? this.concurrency,
    stepTimeout: stepTimeout ?? this.stepTimeout,
    slowThresholdMs: slowThresholdMs ?? this.slowThresholdMs,
    searchKeyword: searchKeyword ?? this.searchKeyword,
    playCheck: playCheck ?? this.playCheck,
  );

  SiteCheckOptions normalized() => copyWith(
    concurrency: concurrency.clamp(1, 2),
    stepTimeout: Duration(
      milliseconds: stepTimeout.inMilliseconds.clamp(3000, 30000),
    ),
    slowThresholdMs: slowThresholdMs > 0 ? slowThresholdMs : 8000,
    searchKeyword: searchKeyword.trim().isEmpty ? '爱' : searchKeyword.trim(),
  );
}

@immutable
class SiteCheckStage {
  const SiteCheckStage({
    required this.phase,
    required this.status,
    this.category,
    this.reason,
    this.itemCount = 0,
    this.categoryCount = 0,
    this.elapsed = Duration.zero,
  });
  final SiteCheckPhase phase;
  final SiteCheckStageStatus status;
  final String? category;
  final String? reason;
  final int itemCount;
  final int categoryCount;
  final Duration elapsed;

  bool get isScored =>
      phase != SiteCheckPhase.runtime &&
      phase != SiteCheckPhase.play &&
      (status == SiteCheckStageStatus.success ||
          status == SiteCheckStageStatus.empty ||
          status == SiteCheckStageStatus.failed ||
          status == SiteCheckStageStatus.timedOut);
}

@immutable
class SiteCheckReport {
  SiteCheckReport({
    required this.site,
    required this.status,
    this.canCancelRequest,
    List<SiteCheckStage> stages = const [],
    this.elapsed = Duration.zero,
    this.mode = SiteCheckMode.quick,
    this.checkedAt,
    this.slowThresholdMs = 8000,
  }) : stages = List.unmodifiable(stages);
  final Site site;
  final SiteCheckStatus status;
  final bool? canCancelRequest;
  final List<SiteCheckStage> stages;
  final Duration elapsed;
  final SiteCheckMode mode;
  final DateTime? checkedAt;
  final int slowThresholdMs;
  bool get isSlow => elapsed.inMilliseconds >= slowThresholdMs;
  int get goodSteps => stages
      .where((s) => s.isScored && s.status == SiteCheckStageStatus.success)
      .length;
  int get scoredSteps => stages.where((s) => s.isScored).length;
  bool get isTerminal =>
      status != SiteCheckStatus.queued && status != SiteCheckStatus.running;
}

/// A user-owned batch. Never owns a shared runtime, client, or browser selection.
class SiteSelfCheck extends ChangeNotifier {
  SiteSelfCheck({
    required this.service,
    this.concurrency = 2,
    this.siteTimeout = const Duration(seconds: 30),
    SiteCheckOptions? options,
  }) : options = (options ?? SiteCheckOptions(concurrency: concurrency))
           .normalized() {
    if (concurrency < 1 || concurrency > 2) {
      throw ArgumentError.value(concurrency, 'concurrency');
    }
    if (siteTimeout <= Duration.zero ||
        siteTimeout > const Duration(seconds: 30)) {
      throw ArgumentError.value(siteTimeout, 'siteTimeout');
    }
  }
  static const maxSites = 100;
  final SiteService service;
  final int concurrency;
  final Duration siteTimeout;
  final SiteCheckOptions options;
  List<SiteCheckReport> _reports = const [];
  Set<String> _batch = {};
  final Map<String, RequestCancellation> _active = {};
  final Map<String, Stopwatch> _clocks = {};
  Future<void> _localTail = Future<void>.value();
  bool _localUnconfirmed = false;
  static const _localSkipReason = '本实例本地任务未确认退出，已停止等待但未终止底层任务；继续检查本地源之前需重建体检窗口';
  static int _logSequence = 0;
  int _logRun = 0;
  bool _logEnded = true;
  Stopwatch? _logClock;
  SiteCheckOptions _logSettings = const SiteCheckOptions.defaults();
  int _generation = 0;
  bool _disposed = false;
  bool _running = false;
  List<SiteCheckReport> get reports => _reports;
  bool get running => _running;
  int get completed =>
      _reports.where((r) => _batch.contains(r.site.key) && r.isTerminal).length;
  int get total => _batch.length;

  void restoreReports(Iterable<SiteCheckReport> reports) {
    if (_disposed) return;
    cancel();
    final configured = {for (final s in service.appConfig.sites) s.key};
    final unique = <String, SiteCheckReport>{};
    for (final report in reports) {
      if (configured.contains(report.site.key) && report.isTerminal) {
        unique.remove(report.site.key);
        unique[report.site.key] = report;
      }
    }
    final recent = unique.values.toList()
      ..sort(
        (a, b) => (a.checkedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
            .compareTo(b.checkedAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
      );
    _reports = List.unmodifiable(
      recent.skip((recent.length - maxSites).clamp(0, recent.length)),
    );
    _batch = {};
    notifyListeners();
  }

  void clearReports() {
    if (_disposed) return;
    cancel();
    _reports = const [];
    _batch = {};
    notifyListeners();
  }

  Future<void> run(Iterable<Site> selected, {SiteCheckOptions? options}) async {
    if (_disposed) return;
    final configured = {for (final s in service.appConfig.sites) s.key: s};
    final unique = <String, Site>{};
    for (final s in selected) {
      final current = configured[s.key];
      if (current == null) throw ArgumentError('站点不属于当前配置');
      unique[s.key] = current;
      if (unique.length > maxSites) throw ArgumentError('每批最多 100 个站点');
    }
    cancel();
    final generation = ++_generation;
    final settings = (options ?? this.options).normalized();
    final sites = unique.values.toList();
    _batch = unique.keys.toSet();
    final merged = {for (final report in _reports) report.site.key: report};
    for (final s in sites) {
      merged[s.key] = SiteCheckReport(
        site: s,
        status: SiteCheckStatus.queued,
        mode: settings.mode,
      );
    }
    final previous =
        _reports.where((r) => !_batch.contains(r.site.key)).toList()..sort(
          (a, b) => (b.checkedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(a.checkedAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
        );
    final retained = previous
        .take(maxSites - _batch.length)
        .map((r) => r.site.key)
        .toSet();
    _reports = List.unmodifiable(
      merged.values.where(
        (r) => _batch.contains(r.site.key) || retained.contains(r.site.key),
      ),
    );
    _running = sites.isNotEmpty;
    _logRun = ++_logSequence;
    _logEnded = false;
    _logClock = Stopwatch()..start();
    _logSettings = settings;
    _event(
      'batch_start',
      'mode=${settings.mode.name} scope=${settings.scope.name} selected=${sites.length} '
          'concurrency=${settings.concurrency} stepTimeoutMs=${settings.stepTimeout.inMilliseconds} '
          'siteTimeoutMs=${siteTimeout.inMilliseconds} playCheck=${settings.playCheck}',
    );
    notifyListeners();
    var cursor = 0;
    Future<void> worker() async {
      while (_current(generation) && cursor < sites.length) {
        final site = sites[cursor++];
        if (site.type == SiteType.spider) {
          final work = _localTail.then((_) async {
            if (_current(generation)) await _probe(site, generation, settings);
          });
          _localTail = work.then<void>(
            (_) {},
            onError: (Object _, StackTrace _) {},
          );
          await work;
        } else {
          await _probe(site, generation, settings);
        }
      }
    }

    await Future.wait(List.generate(settings.concurrency, (_) => worker()));
    if (_current(generation)) {
      _running = false;
      _endLog('completed');
      notifyListeners();
    }
  }

  void _event(String event, String fields) {
    if (_logEnded) return;
    service.router.log?.info(
      'event=$event run=$_logRun $fields',
      scope: 'self-check',
    );
  }

  String _siteLogKey(Site site) {
    final key = site.key;
    if (RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(key)) return key;
    return 'hash_${sha256.convert(utf8.encode(key)).toString().substring(0, 16)}';
  }

  String _reasonCode(SiteCheckStage stage) {
    return switch (stage.status) {
      SiteCheckStageStatus.running => 'in_progress',
      SiteCheckStageStatus.success =>
        stage.phase == SiteCheckPhase.play
            ? 'candidate_unverified'
            : 'returned_content',
      SiteCheckStageStatus.empty => 'empty_result',
      SiteCheckStageStatus.failed => 'request_failed',
      SiteCheckStageStatus.timedOut => 'deadline',
      SiteCheckStageStatus.cancelled => 'cancelled',
      SiteCheckStageStatus.skipped => switch (stage.reason) {
        '播放地址检查未启用' => 'play_disabled',
        '站点未声明支持搜索' => 'search_unsupported',
        '没有普通非目录详情样本' || '没有可检查的普通首集样本' => 'no_sample',
        '未取得适合检查的内容分类' => 'no_category',
        _localSkipReason => 'local_exit_unconfirmed',
        '待外部解析（parse/jx；未执行解析）' ||
        '待外部解析（未执行解析）' ||
        '待外部解析（未执行解析；无播放入口）' => 'external_parser_required',
        _ => 'unsupported_or_not_applicable',
      },
    };
  }

  void _logReport(SiteCheckReport? previous, SiteCheckReport report) {
    final site = _siteLogKey(report.site);
    for (var index = 0; index < report.stages.length; index++) {
      final stage = report.stages[index];
      final prior = previous != null && index < previous.stages.length
          ? previous.stages[index]
          : null;
      if (prior?.status == stage.status && prior?.phase == stage.phase) {
        continue;
      }
      _event(
        stage.status == SiteCheckStageStatus.running
            ? 'stage_start'
            : 'stage_end',
        'site=$site phase=${stage.phase.name} status=${stage.status.name} '
        'items=${stage.itemCount} categories=${stage.categoryCount} '
        'elapsedMs=${stage.elapsed.inMilliseconds} reason=${_reasonCode(stage)}',
      );
    }
    if (report.isTerminal && previous?.isTerminal != true) {
      _event(
        'site_end',
        'site=$site mode=${report.mode.name} status=${report.status.name} '
            'steps=${report.goodSteps}/${report.scoredSteps} elapsedMs=${report.elapsed.inMilliseconds}',
      );
    }
  }

  void _endLog(String status) {
    if (_logEnded) return;
    final reports = _reports.where((r) => _batch.contains(r.site.key)).toList();
    int count(SiteCheckStatus status) =>
        reports.where((r) => r.status == status).length;
    _logClock?.stop();
    _event(
      'batch_end',
      'mode=${_logSettings.mode.name} status=$status selected=${_batch.length} '
          'completed=${reports.where((r) => r.isTerminal).length} '
          'success=${count(SiteCheckStatus.success)} limited=${count(SiteCheckStatus.limited)} '
          'empty=${count(SiteCheckStatus.empty)} failed=${count(SiteCheckStatus.failed)} '
          'timedOut=${count(SiteCheckStatus.timedOut)} cancelled=${count(SiteCheckStatus.cancelled)} '
          'elapsedMs=${_logClock?.elapsedMilliseconds ?? 0}',
    );
    _logEnded = true;
  }

  bool _current(int generation) => !_disposed && generation == _generation;
  void _put(SiteCheckReport report, int generation) {
    if (!_current(generation)) return;
    final previous = _reports
        .where((r) => r.site.key == report.site.key)
        .firstOrNull;
    _logReport(previous, report);
    _reports = List.unmodifiable([
      for (final r in _reports) r.site.key == report.site.key ? report : r,
    ]);
    notifyListeners();
  }

  Future<void> _probe(
    Site site,
    int generation,
    SiteCheckOptions settings,
  ) async {
    _event(
      'site_start',
      'site=${_siteLogKey(site)} mode=${settings.mode.name} type=${site.type}',
    );
    final clock = Stopwatch()..start();
    final signal = RequestCancellation();
    _active[site.key] = signal;
    _clocks[site.key] = clock;
    final deadline = Timer(
      siteTimeout,
      () => signal.cancel(
        AppError(
          AppErrorKind.siteTimeout,
          '单站体检超过 ${siteTimeout.inMilliseconds / 1000} 秒预算',
        ),
      ),
    );
    final stages = <SiteCheckStage>[];
    final full = settings.mode == SiteCheckMode.full;
    bool? cancellable;
    void publish([SiteCheckStatus status = SiteCheckStatus.running]) => _put(
      SiteCheckReport(
        site: site,
        status: status,
        canCancelRequest: cancellable,
        stages: stages,
        elapsed: clock.elapsed,
        mode: settings.mode,
        checkedAt: DateTime.now(),
        slowThresholdMs: settings.slowThresholdMs,
      ),
      generation,
    );
    void skip(SiteCheckPhase phase, String reason) {
      stages.add(
        SiteCheckStage(
          phase: phase,
          status: SiteCheckStageStatus.skipped,
          reason: site.type == SiteType.spider && _localUnconfirmed
              ? _localSkipReason
              : reason,
        ),
      );
      publish();
    }

    Future<T?> execute<T>(
      SiteCheckPhase phase,
      Future<T> Function(RequestCancellation) call,
      SiteCheckStage Function(T, Duration) resultStage, {
      String? category,
    }) async {
      signal.throwIfCancelled();
      if (site.type == SiteType.spider && _localUnconfirmed) {
        skip(phase, _localSkipReason);
        return null;
      }
      var started = false;
      final request = RequestCancellation();
      signal.whenCancelled.then((_) => request.cancel(signal.reason));
      final timer = Timer(
        settings.stepTimeout,
        () => request.cancel(AppError(AppErrorKind.siteTimeout, '步骤超过等待预算')),
      );
      final start = clock.elapsed;
      final index = stages.length;
      stages.add(
        SiteCheckStage(
          phase: phase,
          status: SiteCheckStageStatus.running,
          category: category,
        ),
      );
      publish();
      try {
        final value = await signal.bind(
          request.bind(
            Future.sync(() {
              signal.throwIfCancelled();
              request.throwIfCancelled();
              if (!_current(generation)) {
                throw AppError(AppErrorKind.siteCancelled, '体检已过期');
              }
              started = true;
              return call(request);
            }),
          ),
        );
        request.throwIfCancelled();
        if (!_current(generation)) return null;
        stages[index] = resultStage(value, clock.elapsed - start);
        publish();
        return value;
      } catch (error) {
        final appError =
            signal.reason ??
            request.reason ??
            (error is AppError
                ? error
                : AppError(AppErrorKind.siteBusiness, '站点调用失败'));
        if (_current(generation)) {
          _event(
            'stage_error',
            'site=${_siteLogKey(site)} phase=${phase.name} kind=${appError.kind.name} '
                'httpStatus=${appError.statusCode ?? '-'} retryable=${appError.retryable}',
          );
        }
        if (started &&
            site.type == SiteType.spider &&
            (appError.kind == AppErrorKind.siteTimeout ||
                appError.kind == AppErrorKind.siteCancelled)) {
          _localUnconfirmed = true;
        }
        stages[index] = SiteCheckStage(
          phase: phase,
          category: category,
          status: appError.kind == AppErrorKind.siteTimeout
              ? SiteCheckStageStatus.timedOut
              : appError.kind == AppErrorKind.siteCancelled
              ? SiteCheckStageStatus.cancelled
              : appError.kind == AppErrorKind.siteUnsupported
              ? SiteCheckStageStatus.skipped
              : SiteCheckStageStatus.failed,
          reason: appError.message,
          elapsed: clock.elapsed - start,
        );
        publish();
        // Preserve the legacy quick verdict for a runtime's own timeout.
        if (!full &&
            error is AppError &&
            error.kind == AppErrorKind.siteTimeout &&
            !request.isCancelled) {
          signal.cancel(error);
        }
        signal.throwIfCancelled();
        return null;
      } finally {
        timer.cancel();
      }
    }

    Future<SiteResult?> content(
      SiteCheckPhase phase,
      Future<SiteResult> Function(RequestCancellation) call, {
      String? category,
    }) => execute(
      phase,
      call,
      (value, elapsed) => SiteCheckStage(
        phase: phase,
        category: category,
        status:
            phase == SiteCheckPhase.detail &&
                value.list.isNotEmpty &&
                value.list.every((v) => v.isFolder || v.vodId.trim().isEmpty)
            ? SiteCheckStageStatus.skipped
            : value.list.isEmpty
            ? SiteCheckStageStatus.empty
            : SiteCheckStageStatus.success,
        itemCount: value.list.length,
        categoryCount: value.classes.length,
        elapsed: elapsed,
        reason:
            phase == SiteCheckPhase.detail &&
                value.list.isNotEmpty &&
                value.list.every((v) => v.isFolder || v.vodId.trim().isEmpty)
            ? '详情只返回目录或无效样本'
            : value.list.isEmpty
            ? '未返回内容条目'
            : null,
      ),
      category: category,
    );
    try {
      publish();
      if (site.type == SiteType.spider && _localUnconfirmed) {
        skip(SiteCheckPhase.runtime, _localSkipReason);
        publish(SiteCheckStatus.empty);
        return;
      }
      final availability = service.router.classifySite(site);
      if (!availability.available) {
        stages.add(
          SiteCheckStage(
            phase: SiteCheckPhase.runtime,
            status: full
                ? SiteCheckStageStatus.skipped
                : SiteCheckStageStatus.failed,
            reason: availability.reason ?? '运行时不可用',
          ),
        );
        publish(full ? SiteCheckStatus.empty : SiteCheckStatus.failed);
        return;
      }
      final runtime = service.router.runtimeFor(site);
      cancellable =
          runtime is CancellableProbeRuntime &&
          (!full ||
              (runtime is CancellableDetailProbeRuntime &&
                  (!site.searchable || runtime is CancellableSearchRuntime) &&
                  (!settings.playCheck ||
                      site.type <= 2 ||
                      runtime is DiagnosticPlayRuntime)));
      stages.add(
        SiteCheckStage(
          phase: SiteCheckPhase.runtime,
          status: SiteCheckStageStatus.success,
          reason: availability.runtimeName,
        ),
      );
      publish();
      final home = await content(
        SiteCheckPhase.home,
        (token) async => (await service.home(site, cancellation: token)).value,
      );
      final samples = <Vod>[...?home?.list];
      final seen = <String>{};
      final candidates = (home?.classes ?? const <VodClass>[])
          .where(
            (category) =>
                category.typeId.trim().isNotEmpty &&
                seen.add(category.typeId) &&
                !RegExp(
                  r'配置|设置|登录|登錄|登入|设定|設定|config|setting|login|sign[ -]?in',
                  caseSensitive: false,
                ).hasMatch('${category.typeId} ${category.typeName}'),
          )
          .take(2)
          .toList();
      if (candidates.isEmpty) {
        if (site.type == SiteType.spider && _localUnconfirmed) {
          skip(SiteCheckPhase.category, _localSkipReason);
        } else if (full) {
          skip(SiteCheckPhase.category, '未取得适合检查的内容分类');
        } else {
          stages.add(
            SiteCheckStage(
              phase: SiteCheckPhase.category,
              status: SiteCheckStageStatus.empty,
              reason: home == null ? '首页失败，未取得可检查分类' : '没有适合检查的内容分类',
            ),
          );
          publish();
        }
      } else {
        for (final category in candidates) {
          final result = await content(
            SiteCheckPhase.category,
            (token) async => (await service.category(
              site,
              typeId: category.typeId,
              page: 1,
              cancellation: token,
            )).value,
            category: category.typeName,
          );
          samples.addAll(result?.list ?? const []);
          if (result != null && result.list.isNotEmpty) break;
        }
      }
      if (full) {
        final leaves = samples.where(
          (v) =>
              v.vodId.trim().isNotEmpty &&
              v.vodName.trim().isNotEmpty &&
              !v.isFolder,
        );
        SiteResult? detail;
        final sample = leaves.isEmpty ? null : leaves.first;
        if (sample == null) {
          skip(SiteCheckPhase.detail, '没有普通非目录详情样本');
        } else {
          detail = await content(SiteCheckPhase.detail, (token) async {
            final value = (await service.probeDetail(
              site,
              sample.vodId,
              identity: VodIdentityHint(
                vodId: sample.vodId,
                vodName: sample.vodName,
              ),
              cancellation: token,
              isCurrent: () => _current(generation),
            )).value;
            if (value.list.isEmpty) return value;
            final matches = value.list
                .where((v) => v.vodId == sample.vodId)
                .toList();
            if (matches.isEmpty) {
              throw AppError(AppErrorKind.siteParse, '详情未返回请求的作品');
            }
            final ordinary = matches
                .where((v) => !v.isFolder && v.vodName.trim().isNotEmpty)
                .toList();
            if (ordinary.isNotEmpty) {
              return value.copyWith(list: [ordinary.first]);
            }
            if (matches.any((v) => v.isFolder)) {
              return value.copyWith(
                list: matches.where((v) => v.isFolder).toList(),
              );
            }
            throw AppError(AppErrorKind.siteParse, '详情缺少有效作品名称');
          });
        }
        if (!site.searchable) {
          skip(SiteCheckPhase.search, '站点未声明支持搜索');
        } else {
          await content(
            SiteCheckPhase.search,
            (token) async => (await service.search(
              site,
              keyword: settings.searchKeyword,
              useCache: false,
              cache: false,
              cancellation: token,
            )).value,
          );
        }
        final detailLeaves = (detail?.list ?? const <Vod>[]).where(
          (v) =>
              !v.isFolder &&
              v.vodId == sample?.vodId &&
              v.vodName.trim().isNotEmpty,
        );
        final vod = detailLeaves.isEmpty ? null : detailLeaves.first;
        final episodes = <(VodPlayLine, VodEpisode)>[
          if (vod != null)
            for (final line in parseVodPlayLines(vod))
              for (final episode in line.episodes)
                if (episode.url.trim().isNotEmpty) (line, episode),
        ];
        if (!settings.playCheck) {
          skip(SiteCheckPhase.play, '播放地址检查未启用');
        } else if (vod == null || episodes.isEmpty) {
          skip(SiteCheckPhase.play, '没有可检查的普通首集样本');
        } else {
          final (line, episode) = episodes.first;
          await execute(
            SiteCheckPhase.play,
            (token) => service.probePlayback(
              site,
              episodeTarget: episode.url,
              flag: line.playbackFlag,
              vodId: vod.vodId,
              cancellation: token,
              isCurrent: () => _current(generation),
            ),
            (value, elapsed) => SiteCheckStage(
              phase: SiteCheckPhase.play,
              status: value.candidate
                  ? SiteCheckStageStatus.success
                  : SiteCheckStageStatus.skipped,
              reason: value.reason,
              elapsed: elapsed,
            ),
          );
        }
      }
      signal.throwIfCancelled();
      if (full) {
        final scored = stages.where((s) => s.isScored).toList();
        final good = scored
            .where((s) => s.status == SiteCheckStageStatus.success)
            .length;
        publish(
          scored.isEmpty
              ? SiteCheckStatus.empty
              : good == 0
              ? SiteCheckStatus.failed
              : scored.length - good <= 1
              ? SiteCheckStatus.success
              : SiteCheckStatus.limited,
        );
      } else {
        final hasHome = home?.list.isNotEmpty ?? false;
        final hasCategory = stages.any(
          (s) =>
              s.phase == SiteCheckPhase.category &&
              s.status == SiteCheckStageStatus.success,
        );
        final failed = stages.any(
          (s) =>
              s.status == SiteCheckStageStatus.failed ||
              s.status == SiteCheckStageStatus.timedOut,
        );
        publish(
          hasHome && hasCategory && !failed
              ? SiteCheckStatus.success
              : hasHome || hasCategory
              ? SiteCheckStatus.limited
              : failed
              ? SiteCheckStatus.failed
              : SiteCheckStatus.empty,
        );
      }
    } catch (error) {
      if (!_current(generation)) return;
      final reason =
          signal.reason ??
          (error is AppError
              ? error
              : AppError(AppErrorKind.siteBusiness, '体检失败'));
      final status = reason.kind == AppErrorKind.siteTimeout
          ? SiteCheckStatus.timedOut
          : signal.isCancelled
          ? SiteCheckStatus.cancelled
          : SiteCheckStatus.failed;
      if (stages.isEmpty ||
          stages.last.status == SiteCheckStageStatus.running) {
        stages.add(
          SiteCheckStage(
            phase: stages.isEmpty ? SiteCheckPhase.runtime : stages.last.phase,
            status: status == SiteCheckStatus.timedOut
                ? SiteCheckStageStatus.timedOut
                : SiteCheckStageStatus.cancelled,
            reason: reason.message,
          ),
        );
      }
      publish(status);
    } finally {
      deadline.cancel();
      clock.stop();
      if (identical(_active[site.key], signal)) {
        _active.remove(site.key);
        _clocks.remove(site.key);
      }
    }
  }

  void cancel() {
    if (_disposed || !_running) return;
    _event(
      'batch_cancel',
      'mode=${_logSettings.mode.name} selected=${_batch.length} completed=$completed',
    );
    _generation++;
    for (final signal in _active.values) {
      signal.cancel();
    }
    _reports = List.unmodifiable(
      _reports.map((report) {
        if (report.isTerminal || !_batch.contains(report.site.key)) {
          return report;
        }
        final elapsed = _clocks[report.site.key]?.elapsed ?? report.elapsed;
        final stages = [...report.stages];
        final prior =
            stages.isNotEmpty &&
                stages.last.status == SiteCheckStageStatus.running
            ? stages.removeLast()
            : null;
        stages.add(
          SiteCheckStage(
            phase: prior?.phase ?? SiteCheckPhase.runtime,
            status: SiteCheckStageStatus.cancelled,
            category: prior?.category,
            reason: '用户取消，已停止等待',
            elapsed: elapsed - report.elapsed,
          ),
        );
        final cancelled = SiteCheckReport(
          site: report.site,
          status: SiteCheckStatus.cancelled,
          canCancelRequest: report.canCancelRequest,
          stages: stages,
          elapsed: elapsed,
          mode: report.mode,
          slowThresholdMs: report.slowThresholdMs,
          checkedAt: DateTime.now(),
        );
        _logReport(report, cancelled);
        return cancelled;
      }),
    );
    _active.clear();
    _clocks.clear();
    _running = false;
    _endLog('cancelled');
    notifyListeners();
  }

  @override
  void dispose() {
    cancel();
    _disposed = true;
    super.dispose();
  }
}
