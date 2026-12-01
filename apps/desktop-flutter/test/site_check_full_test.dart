import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/services/cancellable_probe_runtime.dart';
import 'package:webhtv_pc/services/site_self_check.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/spider_router.dart';
import 'package:webhtv_pc/services/storage.dart';

import 'site_self_check_test.dart' as fixture;

class FullRuntime extends fixture.ProbeRuntime
    implements
        CancellableDetailProbeRuntime,
        DiagnosticPlayRuntime,
        CancellableSearchRuntime {
  FullRuntime() {
    onHome = (_, _) async => SiteResult(
      list: [Vod(vodId: 'leaf', vodName: 'leaf')],
    );
  }
  Future<SiteResult> Function(RequestCancellation) onDetail = (_) async =>
      SiteResult(
        list: [
          Vod(
            vodId: 'leaf',
            vodName: 'detail',
            vodPlayFrom: 'display',
            vodPlayUrl: r'first$opaque-id',
            extra: const {
              'bridge_playback_flags': {'display': 'original'},
            },
          ),
        ],
      );
  Future<SiteResult> Function(RequestCancellation) onSearch = (_) async =>
      fixture.content();
  Future<SiteResult> Function(RequestCancellation) onPlay = (_) async =>
      const SiteResult(playUrl: 'https://media.invalid/candidate.m3u8');
  final details = <String>[];
  final keywords = <String>[];
  final plays = <(String, String?, String?)>[];
  final extraSignals = <RequestCancellation>[];
  @override
  Future<SiteResult> detailCancellable(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
    required RequestCancellation cancellation,
  }) {
    details.add(vodId);
    extraSignals.add(cancellation);
    return onDetail(cancellation);
  }

  @override
  Future<SiteResult> searchCancellable(
    Site site, {
    required String keyword,
    int page = 1,
    bool quick = false,
    required RequestCancellation cancellation,
  }) {
    keywords.add(keyword);
    extraSignals.add(cancellation);
    return onSearch(cancellation);
  }

  @override
  Future<SiteResult> playDiagnostic(
    Site site, {
    required String episodeTarget,
    String? flag,
    String? vodId,
    required RequestCancellation cancellation,
    required bool Function() isCurrent,
  }) {
    plays.add((episodeTarget, flag, vodId));
    extraSignals.add(cancellation);
    return onPlay(cancellation);
  }
}

Site checkedSite(String key, {int type = 4, bool searchable = true}) => Site(
  key: key,
  name: key,
  type: type,
  api: 'https://fixture.invalid',
  searchable: searchable,
);
SiteSelfCheck fullChecker(
  SiteRuntime runtime,
  List<Site> sites, {
  AppDatabase? database,
  Duration siteTimeout = const Duration(seconds: 30),
  SiteCheckOptions options = const SiteCheckOptions(mode: SiteCheckMode.full),
}) {
  final router = fixture.ProbeRouter(runtime);
  addTearDown(router.dispose);
  final check = SiteSelfCheck(
    service: SiteService(
      appConfig: AppConfig(sites: sites),
      router: router,
      database: database,
    ),
    options: options,
    siteTimeout: siteTimeout,
  );
  addTearDown(check.dispose);
  return check;
}

SiteCheckStage phase(SiteCheckReport r, SiteCheckPhase p) =>
    r.stages.firstWhere((s) => s.phase == p);

class LegacyFullRuntime extends fixture.ProbeRuntime {
  @override
  Future<SiteResult> detail(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
  }) async => SiteResult(
    list: [
      Vod(
        vodId: vodId,
        vodName: identity?.vodName ?? 'leaf',
        vodPlayUrl: r'one$opaque',
      ),
    ],
  );
  @override
  Future<SiteResult> search(
    Site site, {
    required String keyword,
    int page = 1,
    bool quick = false,
  }) async => fixture.content();
  @override
  Future<SiteResult> play(
    Site site, {
    required String episodeTarget,
    String? flag,
    String? vodId,
  }) => throw StateError('must never call unsafe ordinary play');
}

Object healthSnapshot(AppDatabase db) => [
  for (final h in db.siteHealth())
    [
      h.siteKey,
      h.homeOk,
      h.homeTotal,
      h.detailOk,
      h.detailTotal,
      h.categoryOk,
      h.categoryTotal,
      h.playTotal,
      h.updatedAt.millisecondsSinceEpoch,
    ],
];

void main() {
  test(
    'synchronous cancel from stage listener never starts that network request',
    () async {
      final rt = FullRuntime();
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      check.addListener(() {
        if (check.running &&
            check.reports.any(
              (r) => r.stages.any(
                (stage) =>
                    stage.phase == SiteCheckPhase.home &&
                    stage.status == SiteCheckStageStatus.running,
              ),
            )) {
          check.cancel();
        }
      });
      await check.run([s]);
      expect(rt.homes, isEmpty);
      expect(rt.keywords, isEmpty);
      expect(check.reports.single.status, SiteCheckStatus.cancelled);
    },
  );

  test(
    'detail returning only a directory is skipped rather than scoring success',
    () async {
      final rt = FullRuntime()
        ..onDetail = (_) async => SiteResult(
          list: [Vod(vodId: 'leaf', vodName: 'folder', vodTag: 'folder')],
        );
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run([s]);
      expect(
        phase(check.reports.single, SiteCheckPhase.detail).status,
        SiteCheckStageStatus.skipped,
      );
      expect(check.reports.single.goodSteps, 2);
      expect(check.reports.single.scoredSteps, 2);
    },
  );
  test('home step timeout cancels only home and search still runs', () async {
    final rt = FullRuntime();
    final s = checkedSite('s');
    final gate = Completer<SiteResult>();
    rt.onHome = (_, _) => gate.future;
    final check = fullChecker(
      rt,
      [s],
      options: const SiteCheckOptions(
        mode: SiteCheckMode.full,
        stepTimeout: Duration(seconds: 3),
      ),
    );
    final done = check.run([s]);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    // The per-request timeout is exercised with real timers here.
    await done;
    expect(rt.keywords, ['爱']);
    expect(rt.signals.single.reason?.kind, AppErrorKind.siteTimeout);
    expect(check.reports.single.status, SiteCheckStatus.success);
    gate.completeError(StateError('late'));
    await fixture.tick();
  });

  test('pure API opaque target requests external parsing rather than false failure without play endpoint', () async {
    final rt = FullRuntime();
    final s = checkedSite('s', type: 1);
    final check = fullChecker(rt, [s]);
    await check.run(
      [s],
      options: const SiteCheckOptions(
        mode: SiteCheckMode.full,
        playCheck: true,
      ),
    );
    expect(rt.plays, isEmpty);
    final p = phase(check.reports.single, SiteCheckPhase.play);
    expect(p.status, SiteCheckStageStatus.skipped);
    expect(p.reason, contains('解析'));
  });
  test(
    'local sidecar sites remain serial even with two batch workers',
    () async {
      final rt = FullRuntime();
      final a = checkedSite('a', type: 3);
      final b = checkedSite('b', type: 3);
      final gate = Completer<SiteResult>();
      final started = Completer<void>();
      rt.onHome = (s, _) {
        if (s.key == 'a') {
          started.complete();
          return gate.future;
        }
        return Future.value(fixture.content());
      };
      final check = fullChecker(rt, [a, b]);
      final done = check.run([a, b]);
      await started.future;
      expect(rt.homes, ['a']);
      gate.complete(fixture.content());
      await done;
      expect(rt.homes, ['a', 'b']);
    },
  );

  test('slow threshold flags reports and an unsupported runtime never becomes dead', () async {
    final rt = FullRuntime();
    final s = checkedSite('slow');
    final check = fullChecker(
      rt,
      [s],
      options: const SiteCheckOptions(
        mode: SiteCheckMode.full,
        slowThresholdMs: 1,
      ),
    );
    rt.onHome = (_, _) async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return fixture.content();
    };
    await check.run([s]);
    expect(check.reports.single.isSlow, isTrue);
    final router = fixture.ProbeRouter(rt, unavailable: {s.key});
    addTearDown(router.dispose);
    final missing = SiteSelfCheck(
      service: SiteService(
        appConfig: AppConfig(sites: [s]),
        router: router,
      ),
    );
    addTearDown(missing.dispose);
    await missing.run([
      s,
    ], options: const SiteCheckOptions(mode: SiteCheckMode.full));
    expect(missing.reports.single.status, SiteCheckStatus.empty);
    expect(missing.reports.single.scoredSteps, 0);
  });
  test(
    'unsafe runtime play is explicitly skipped even with valid detail episodes',
    () async {
      final rt = LegacyFullRuntime();
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run(
        [s],
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          playCheck: true,
        ),
      );
      final p = phase(check.reports.single, SiteCheckPhase.play);
      expect(p.status, SiteCheckStageStatus.skipped);
      expect(p.reason, contains('在播'));
      expect(check.reports.single.canCancelRequest, isFalse);
    },
  );
  testWidgets(
    'full site hard deadline cancels remaining budget rather than granting search a new budget',
    (tester) async {
      final rt = FullRuntime();
      final s = checkedSite('s');
      rt.onHome = (_, _) async {
        await Future<void>.delayed(const Duration(seconds: 2));
        return fixture.content();
      };
      final gate = Completer<SiteResult>();
      rt.onDetail = (_) => gate.future;
      final check = fullChecker(
        rt,
        [s],
        siteTimeout: const Duration(seconds: 4),
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          stepTimeout: Duration(seconds: 3),
        ),
      );
      final done = check.run([s]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      await done;
      expect(check.reports.single.status, SiteCheckStatus.timedOut);
      expect(rt.keywords, isEmpty);
      gate.complete(fixture.content());
      await tester.pump();
      expect(check.reports.single.status, SiteCheckStatus.timedOut);
    },
  );
  test(
    'full home runtime timeout remains independent from successful search',
    () async {
      final rt = FullRuntime()
        ..onHome = (_, _) async =>
            throw AppError(AppErrorKind.siteTimeout, 'request timeout');
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run([s]);
      expect(rt.keywords, ['爱']);
      expect(check.reports.single.status, SiteCheckStatus.success);
    },
  );

  test(
    'single recheck retains other site reports and batch counters',
    () async {
      final a = fixture.site('a');
      final b = fixture.site('b');
      final check = fixture.checker(fixture.ProbeRuntime(), [a, b]);
      await check.run([a, b]);
      await check.run([a]);
      expect(check.reports.map((r) => r.site.key), ['a', 'b']);
      expect(check.completed, 1);
      expect(check.total, 1);
      expect(check.reports.last.status, SiteCheckStatus.limited);
    },
  );
  test('options normalize unsafe limits and empty keyword', () {
    final o = const SiteCheckOptions(
      concurrency: 99,
      stepTimeout: Duration(milliseconds: 1),
      searchKeyword: '   ',
      slowThresholdMs: -5,
    ).normalized();
    expect(o.concurrency, 2);
    expect(o.stepTimeout, const Duration(seconds: 3));
    expect(o.searchKeyword, '爱');
    expect(o.slowThresholdMs, 8000);
    expect(
      o
          .copyWith(stepTimeout: const Duration(minutes: 2), concurrency: 0)
          .normalized()
          .stepTimeout,
      const Duration(seconds: 30),
    );
    expect(o.copyWith(concurrency: 0).normalized().concurrency, 1);
    expect(const SiteCheckOptions.defaults().playCheck, isFalse);
  });
  test(
    'full probes only one non-folder leaf detail and an independent search',
    () async {
      final rt = FullRuntime()
        ..onHome = (_, _) async => SiteResult(
          list: [
            Vod(vodId: 'folder', vodName: 'folder', vodTag: 'folder'),
            Vod(vodId: 'leaf', vodName: 'leaf'),
            Vod(vodId: 'extra', vodName: 'extra'),
          ],
        );
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run([s]);
      final report = check.reports.single;
      expect(rt.details, ['leaf']);
      expect(rt.keywords, ['爱']);
      expect(rt.plays, isEmpty);
      expect(
        phase(report, SiteCheckPhase.detail).status,
        SiteCheckStageStatus.success,
      );
      expect(
        phase(report, SiteCheckPhase.play).status,
        SiteCheckStageStatus.skipped,
      );
      expect(report.status, SiteCheckStatus.success);
      expect(report.goodSteps, 3);
      expect(report.scoredSteps, 3);
      expect(report.mode, SiteCheckMode.full);
      expect(report.checkedAt, isNotNull);
    },
  );
  test(
    'search proceeds after home failure and detail skip does not score',
    () async {
      final rt = FullRuntime()
        ..onHome = (_, _) async =>
            throw AppError(AppErrorKind.siteNetwork, 'offline');
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run([s]);
      final r = check.reports.single;
      expect(rt.keywords, ['爱']);
      expect(rt.details, isEmpty);
      expect(
        phase(r, SiteCheckPhase.category).status,
        SiteCheckStageStatus.skipped,
      );
      expect(
        phase(r, SiteCheckPhase.detail).status,
        SiteCheckStageStatus.skipped,
      );
      expect(r.goodSteps, 1);
      expect(r.scoredSteps, 2);
      expect(r.status, SiteCheckStatus.success);
    },
  );
  test(
    'full zero successes is failed and searchable false skips without call',
    () async {
      final rt = FullRuntime()..onHome = (_, _) async => const SiteResult();
      final s = checkedSite('s', searchable: false);
      final check = fullChecker(rt, [s]);
      await check.run([s]);
      final r = check.reports.single;
      expect(rt.keywords, isEmpty);
      expect(r.scoredSteps, 1);
      expect(
        phase(r, SiteCheckPhase.search).status,
        SiteCheckStageStatus.skipped,
      );
      expect(r.status, SiteCheckStatus.failed);
    },
  );
  test('full two misses with one success is limited', () async {
    final rt = FullRuntime();
    rt.onHome = (_, _) async => SiteResult(classes: fixture.classes);
    rt.onCategory = (_, _, _) async => const SiteResult();
    final s = checkedSite('s');
    final check = fullChecker(rt, [s]);
    await check.run([s]);
    expect(check.reports.single.goodSteps, 1);
    expect(check.reports.single.scoredSteps, 4);
    expect(check.reports.single.status, SiteCheckStatus.limited);
  });
  test('raw play uses first episode original playbackFlag and never affects scoring', () async {
    final rt = FullRuntime();
    final s = checkedSite('s');
    final check = fullChecker(
      rt,
      [s],
      options: const SiteCheckOptions(
        mode: SiteCheckMode.full,
        playCheck: true,
      ),
    );
    await check.run([s]);
    final r = check.reports.single;
    expect(rt.plays, [('opaque-id', 'original', 'leaf')]);
    expect(phase(r, SiteCheckPhase.play).status, SiteCheckStageStatus.success);
    expect(phase(r, SiteCheckPhase.play).reason, contains('候选'));
    expect(r.goodSteps, 3);
    expect(r.scoredSteps, 3);
    expect(rt.extraSignals.toSet().length, 3);
  });
  for (final type in [0, 1, 2]) {
    test('type$type uses pure resolver without a play endpoint', () async {
      final rt = FullRuntime()
        ..onDetail = (_) async => SiteResult(
          list: [
            Vod(
              vodId: 'leaf',
              vodName: 'leaf',
              vodPlayFrom: 'line',
              vodPlayUrl: r'first$https://media.invalid/direct.m3u8',
            ),
          ],
        );
      final s = checkedSite('s', type: type);
      final check = fullChecker(rt, [s]);
      await check.run(
        [s],
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          playCheck: true,
        ),
      );
      expect(rt.plays, isEmpty);
      expect(
        phase(check.reports.single, SiteCheckPhase.play).status,
        SiteCheckStageStatus.success,
      );
    });
  }
  for (final raw in [
    const SiteResult(playUrl: 'opaque', parse: 1),
    const SiteResult(playUrl: 'opaque', jx: 1),
  ]) {
    test(
      'raw parse or jx is pending external parsing not verified playback',
      () async {
        final rt = FullRuntime()..onPlay = (_) async => raw;
        final s = checkedSite('s');
        final check = fullChecker(rt, [s]);
        await check.run(
          [s],
          options: const SiteCheckOptions(
            mode: SiteCheckMode.full,
            playCheck: true,
          ),
        );
        final p = phase(check.reports.single, SiteCheckPhase.play);
        expect(p.status, SiteCheckStageStatus.skipped);
        expect(p.reason, contains('解析'));
      },
    );
  }
  test(
    'raw missing url fails even if parse requested; no fallback to episode',
    () async {
      final rt = FullRuntime()
        ..onPlay = (_) async => const SiteResult(parse: 1);
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run(
        [s],
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          playCheck: true,
        ),
      );
      expect(
        phase(check.reports.single, SiteCheckPhase.play).status,
        SiteCheckStageStatus.failed,
      );
      expect(check.reports.single.status, SiteCheckStatus.success);
    },
  );
  test(
    'folder only skips detail and play instead of expanding folders',
    () async {
      final rt = FullRuntime()
        ..onHome = (_, _) async => SiteResult(
          list: [Vod(vodId: 'atvp_detail:folder', vodName: 'folder')],
        );
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run(
        [s],
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          playCheck: true,
        ),
      );
      expect(rt.details, isEmpty);
      expect(rt.plays, isEmpty);
      expect(
        phase(check.reports.single, SiteCheckPhase.play).status,
        SiteCheckStageStatus.skipped,
      );
    },
  );
  test(
    'runtime without diagnostic play must not invoke ordinary play',
    () async {
      final rt = fixture.ProbeRuntime();
      final s = checkedSite('s');
      final check = fullChecker(rt, [s]);
      await check.run(
        [s],
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          playCheck: true,
        ),
      );
      expect(
        phase(check.reports.single, SiteCheckPhase.play).status,
        SiteCheckStageStatus.skipped,
      );
    },
  );
  test(
    'restore and clear are network free and cancel stale pending runs',
    () async {
      final rt = FullRuntime();
      final a = checkedSite('a');
      final b = checkedSite('b');
      final check = fullChecker(rt, [a, b]);
      check.restoreReports([
        SiteCheckReport(site: b, status: SiteCheckStatus.success),
      ]);
      expect(rt.homes, isEmpty);
      expect(check.reports.single.site.key, 'b');
      final gate = Completer<SiteResult>();
      rt.onHome = (_, _) => gate.future;
      final done = check.run([a]);
      await fixture.tick();
      check.clearReports();
      await done;
      gate.complete(fixture.content());
      await fixture.tick();
      expect(check.reports, isEmpty);
      expect(check.total, 0);
      expect(check.completed, 0);
    },
  );
  testWidgets(
    'step timeout cancels only that request and search still completes',
    (tester) async {
      final rt = FullRuntime();
      final gate = Completer<SiteResult>();
      rt.onDetail = (_) => gate.future;
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final s = checkedSite('s');
      final check = fullChecker(
        rt,
        [s],
        database: db,
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          stepTimeout: Duration(seconds: 3),
        ),
      );
      final done = check.run([s]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await done;
      final r = check.reports.single;
      expect(
        phase(r, SiteCheckPhase.detail).status,
        SiteCheckStageStatus.timedOut,
      );
      expect(
        phase(r, SiteCheckPhase.search).status,
        SiteCheckStageStatus.success,
      );
      expect(rt.extraSignals.first.isCancelled, isTrue);
      expect(rt.extraSignals.last.isCancelled, isFalse);
      final health = healthSnapshot(db);
      gate.completeError(StateError('late error'));
      await tester.pump();
      expect(check.reports.single, same(r));
      expect(healthSnapshot(db), health);
    },
  );
  for (final step in ['detail', 'search', 'play']) {
    test(
      'cancel during $step suppresses late health and reports and permits rerun',
      () async {
        final rt = FullRuntime();
        final gate = Completer<SiteResult>();
        final started = Completer<void>();
        Future<SiteResult> wait(RequestCancellation _) {
          started.complete();
          return gate.future;
        }

        if (step == 'detail') rt.onDetail = wait;
        if (step == 'search') rt.onSearch = wait;
        if (step == 'play') rt.onPlay = wait;
        final db = AppDatabase.inMemory();
        addTearDown(db.dispose);
        final s = checkedSite('s');
        final check = fullChecker(
          rt,
          [s],
          database: db,
          options: const SiteCheckOptions(
            mode: SiteCheckMode.full,
            playCheck: true,
          ),
        );
        final done = check.run([s]);
        await started.future;
        check.cancel();
        await done;
        expect(check.reports.single.status, SiteCheckStatus.cancelled);
        final count = healthSnapshot(db);
        final report = check.reports.single;
        gate.complete(fixture.content());
        await fixture.tick();
        expect(check.reports.single, same(report));
        expect(healthSnapshot(db), count);
        rt.onDetail = (_) async => fixture.content();
        rt.onSearch = (_) async => fixture.content();
        rt.onPlay = (_) async =>
            const SiteResult(playUrl: 'https://media.invalid/a.m3u8');
        await check.run([s]);
        expect(check.reports.single.status, SiteCheckStatus.success);
      },
    );
  }
}
