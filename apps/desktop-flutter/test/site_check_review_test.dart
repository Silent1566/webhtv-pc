import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/cat_http.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/services/sidecar_runtime.dart';
import 'package:webhtv_pc/services/site_self_check.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/storage.dart';

import 'site_self_check_test.dart' as quick;
import 'site_check_full_test.dart' as full;

class LegacyIdentityRuntime extends quick.ProbeRuntime {
  VodIdentityHint? received;
  @override
  Future<SiteResult> detail(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
  }) async {
    received = identity;
    return HttpApiResponseParser.parse(
      r'{"list":[{"vod_play_url":"first$requested"}]}',
      siteKey: site.key,
      identity: identity,
    );
  }
}

class IdentityRuntime extends full.FullRuntime {
  VodIdentityHint? received;
  String? raw;
  @override
  Future<SiteResult> detailCancellable(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
    required RequestCancellation cancellation,
  }) {
    received = identity;
    if (raw != null) {
      details.add(vodId);
      return Future.value(
        HttpApiResponseParser.parse(
          raw!,
          siteKey: site.key,
          identity: identity,
        ),
      );
    }
    return super.detailCancellable(
      site,
      vodId,
      identity: identity,
      cancellation: cancellation,
    );
  }
}

Vod leaf(String id, String name, {String target = 'requested'}) => Vod(
  vodId: id,
  vodName: name,
  vodPlayFrom: 'line',
  vodPlayUrl: r'first$' + target,
);

void main() {
  test('run3 default quick unsupported content is skipped not dead or health failure', () async {
    final rt = quick.ProbeRuntime()
      ..onHome = (_, _) async =>
          throw AppError(AppErrorKind.siteUnsupported, 'unsupported');
    final site = quick.site('s');
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final check = full.fullChecker(
      rt,
      [site],
      database: db,
      options: const SiteCheckOptions.defaults(),
    );
    await check.run([site]);
    final r = check.reports.single;
    expect(
      full.phase(r, SiteCheckPhase.home).status,
      SiteCheckStageStatus.skipped,
    );
    expect(r.status, SiteCheckStatus.empty);
    expect(
      r.stages.any((s) => s.status == SiteCheckStageStatus.failed),
      isFalse,
    );
    expect(db.siteHealth(), isEmpty);
  });
  testWidgets(
    'run3 local pending step timeout skips remaining local RPCs and peer sites while HTTP continues',
    (tester) async {
      final local = full.checkedSite('local', type: 3);
      final peer = full.checkedSite('peer', type: 3);
      final http = full.checkedSite('http', type: 4);
      final rt = full.FullRuntime();
      final gate = Completer<SiteResult>();
      rt.onHome = (s, _) => s.key == 'local'
          ? gate.future
          : Future.value(SiteResult(list: [leaf('leaf', 'leaf')]));
      final check = full.fullChecker(rt, [local, peer, http]);
      final done = check.run(
        [local, peer, http],
        options: const SiteCheckOptions(
          mode: SiteCheckMode.full,
          stepTimeout: Duration(seconds: 3),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await done;
      expect(rt.homes, ['local', 'http']);
      final blocked = check.reports.firstWhere((r) => r.site.key == 'peer');
      expect(blocked.status, SiteCheckStatus.empty);
      expect(blocked.stages.single.status, SiteCheckStageStatus.skipped);
      expect(blocked.stages.single.reason, contains('未确认退出'));
      final search = full.phase(
        check.reports.firstWhere((r) => r.site.key == 'local'),
        SiteCheckPhase.search,
      );
      expect(search.status, SiteCheckStageStatus.skipped);
      expect(search.reason, contains('未确认退出'));
      expect(rt.keywords.length, 1);
      expect(check.completed, 3);
      gate.completeError(StateError('late local'));
      await tester.pump();
    },
  );
  testWidgets(
    'run3 hard site timeout must not release a pending local task to next local site',
    (tester) async {
      final local = full.checkedSite('local', type: 3);
      final peer = full.checkedSite('peer', type: 3);
      final rt = full.FullRuntime();
      final gate = Completer<SiteResult>();
      rt.onHome = (s, _) =>
          s.key == 'local' ? gate.future : Future.value(quick.content());
      final check = full.fullChecker(rt, [
        local,
        peer,
      ], siteTimeout: const Duration(seconds: 1));
      final done = check.run([local, peer]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await done;
      expect(rt.homes, ['local']);
      expect(check.reports.first.status, SiteCheckStatus.timedOut);
      expect(check.reports.last.status, SiteCheckStatus.empty);
      expect(
        check.reports.last.stages.single.status,
        SiteCheckStageStatus.skipped,
      );
      gate.complete(quick.content());
      await tester.pump();
    },
  );
  test('run3 local cancelled pending request stays guarded on rerun but HTTP still runs', () async {
    final local = full.checkedSite('local', type: 3);
    final peer = full.checkedSite('peer', type: 3);
    final http = full.checkedSite('http', type: 4);
    final rt = full.FullRuntime();
    final gate = Completer<SiteResult>();
    final started = Completer<void>();
    rt.onHome = (s, _) {
      if (s.key == 'local') {
        started.complete();
        return gate.future;
      }
      return Future.value(SiteResult(list: [leaf('leaf', 'leaf')]));
    };
    final check = full.fullChecker(rt, [local, peer, http]);
    final done = check.run([local]);
    await started.future;
    check.cancel();
    await done;
    await check.run([peer, http]);
    expect(rt.homes, ['local', 'http']);
    expect(
      check.reports
          .firstWhere((r) => r.site.key == 'peer')
          .stages
          .single
          .status,
      SiteCheckStageStatus.skipped,
    );
    gate.complete(quick.content());
    await quick.tick();
    await check.run([peer]);
    expect(
      check.reports
          .firstWhere((r) => r.site.key == 'peer')
          .stages
          .single
          .reason,
      contains('需重建体检窗口'),
    );
    final fresh = full.fullChecker(rt, [peer]);
    await fresh.run([peer]);
    expect(rt.homes, ['local', 'http', 'peer']);
  });

  const enabled = SiteCheckOptions(mode: SiteCheckMode.full, playCheck: true);
  for (final entry in <(int, List<PlaybackQuality>, SiteCheckStageStatus)>[
    (
      1,
      [
        const PlaybackQuality(name: 'bad', url: ''),
        const PlaybackQuality(name: 'ok', url: 'https://media.invalid/a.mp4'),
      ],
      SiteCheckStageStatus.success,
    ),
    (
      99,
      [const PlaybackQuality(name: 'ok', url: 'https://media.invalid/a.mp4')],
      SiteCheckStageStatus.success,
    ),
    (
      -1,
      [const PlaybackQuality(name: 'ok', url: 'https://media.invalid/a.mp4')],
      SiteCheckStageStatus.success,
    ),
    (
      1,
      [
        const PlaybackQuality(name: 'ok', url: 'https://media.invalid/a.mp4'),
        const PlaybackQuality(name: 'bad', url: ''),
      ],
      SiteCheckStageStatus.failed,
    ),
  ]) {
    test(
      'run2 selected quality ${entry.$1} ${entry.$3.name} overrides playUrl and falls back only for invalid index',
      () async {
        final rt = full.FullRuntime()
          ..onPlay = (_) async => SiteResult(
            playUrl: null,
            qualities: entry.$2,
            qualityIndex: entry.$1,
          );
        final s = full.checkedSite('s');
        final check = full.fullChecker(rt, [s]);
        await check.run([s], options: enabled);
        expect(
          full.phase(check.reports.single, SiteCheckPhase.play).status,
          entry.$3,
        );
      },
    );
  }
  test(
    'run2 only selected quality is evaluated instead of fallback playUrl',
    () async {
      final rt = full.FullRuntime()
        ..onPlay = (_) async => const SiteResult(
          playUrl: 'https://media.invalid/good.mp4',
          qualities: [PlaybackQuality(name: 'bad', url: 'not-an-address')],
        );
      final s = full.checkedSite('s');
      final check = full.fullChecker(rt, [s]);
      await check.run([s], options: enabled);
      expect(
        full.phase(check.reports.single, SiteCheckPhase.play).status,
        SiteCheckStageStatus.failed,
      );
    },
  );
  test('run2 reports remain bounded keeping all current batch and recently rechecked rows', () async {
    final sites = [for (var i = 0; i < 201; i++) quick.site('s$i')];
    final check = quick.checker(quick.ProbeRuntime(), sites);
    await check.run(sites.take(100));
    await check.run([sites.first]);
    await check.run(sites.skip(100).take(99));
    expect(check.reports.length, 100);
    expect(check.reports.map((r) => r.site.key).toSet(), {
      's0',
      for (var i = 100; i < 199; i++) 's$i',
    });
    expect(check.completed, 99);
    expect(check.total, 99);
    await check.run(sites.skip(101).take(100));
    expect(check.reports.length, 100);
    expect(check.reports.map((r) => r.site.key).toSet(), {
      for (var i = 101; i < 201; i++) 's$i',
    });
    expect(check.completed, 100);
  });
  test(
    'run2 restore keeps most recent dates and last duplicate without network',
    () {
      final sites = [for (var i = 0; i < 102; i++) quick.site('s$i')];
      final rt = quick.ProbeRuntime();
      final check = quick.checker(rt, sites);
      check.restoreReports([
        for (var i = 101; i >= 0; i--)
          SiteCheckReport(
            site: sites[i],
            status: SiteCheckStatus.success,
            checkedAt: DateTime.utc(2026, 1, 1).add(Duration(seconds: i)),
          ),
      ]);
      expect(check.reports.length, 100);
      expect(check.reports.map((r) => r.site.key).toSet(), {
        for (var i = 2; i < 102; i++) 's$i',
      });
      expect(rt.homes, isEmpty);
    },
  );
  test('run2 detail sends identity and selects matching item rather than first work', () async {
    final rt = IdentityRuntime();
    rt.onHome = (_, _) async => SiteResult(list: [leaf('wanted', 'Wanted')]);
    rt.onDetail = (_) async => SiteResult(
      list: [
        leaf('wrong', 'Wrong', target: 'wrong'),
        leaf('wanted', 'Wanted'),
      ],
    );
    final s = full.checkedSite('s');
    final check = full.fullChecker(rt, [s]);
    await check.run([s], options: enabled);
    expect(rt.received?.vodId, 'wanted');
    expect(rt.received?.vodName, 'Wanted');
    expect(rt.plays, [('requested', 'line', 'wanted')]);
    expect(
      full.phase(check.reports.single, SiteCheckPhase.detail).itemCount,
      1,
    );
  });
  test(
    'run2 a valid sample needs both id and name and skips folder entries',
    () async {
      final rt = IdentityRuntime();
      rt.onHome = (_, _) async => SiteResult(
        list: [
          leaf('blank', '  '),
          leaf('', 'No ID'),
          Vod(vodId: 'dir', vodName: 'Directory', vodTag: 'folder'),
          leaf('wanted', 'Wanted'),
        ],
      );
      rt.onDetail = (_) async => SiteResult(list: [leaf('wanted', 'Wanted')]);
      final s = full.checkedSite('s');
      final check = full.fullChecker(rt, [s]);
      await check.run([s], options: enabled);
      expect(rt.details, ['wanted']);
      expect(rt.plays.single.$3, 'wanted');
    },
  );
  for (final reply in [
    [leaf('wrong', 'Wrong')],
    [leaf('wanted', ' ')],
    [
      Vod(vodId: 'wanted', vodName: 'Directory', vodTag: 'folder'),
      leaf('wrong', 'Wrong'),
    ],
  ]) {
    test(
      'run2 wrong work empty name or requested folder never probes unrelated playback ${reply.first.vodId}/${reply.first.vodName}',
      () async {
        final rt = IdentityRuntime();
        rt.onHome = (_, _) async =>
            SiteResult(list: [leaf('wanted', 'Wanted')]);
        rt.onDetail = (_) async => SiteResult(list: reply);
        final s = full.checkedSite('s');
        final check = full.fullChecker(rt, [s]);
        await check.run([s], options: enabled);
        expect(rt.plays, isEmpty);
        expect(
          full.phase(check.reports.single, SiteCheckPhase.detail).status,
          reply.first.isFolder
              ? SiteCheckStageStatus.skipped
              : SiteCheckStageStatus.failed,
        );
      },
    );
  }
  test(
    'run2 singleton omitted identity uses existing parser context fallback',
    () async {
      final rt = IdentityRuntime()
        ..raw = r'{"list":[{"vod_play_url":"first$requested"}]}';
      rt.onHome = (_, _) async => SiteResult(list: [leaf('wanted', 'Wanted')]);
      final s = full.checkedSite('s');
      final check = full.fullChecker(rt, [s]);
      await check.run([s], options: enabled);
      expect(rt.plays, [('requested', '线路1', 'wanted')]);
      expect(
        full.phase(check.reports.single, SiteCheckPhase.detail).status,
        SiteCheckStageStatus.success,
      );
    },
  );
  test(
    'run2 legacy detail retains singleton identity parser fallback',
    () async {
      final rt = LegacyIdentityRuntime();
      rt.onHome = (_, _) async => SiteResult(list: [leaf('wanted', 'Wanted')]);
      final s = full.checkedSite('s', searchable: false);
      final check = full.fullChecker(rt, [s]);
      await check.run([s]);
      expect(rt.received?.vodId, 'wanted');
      expect(rt.received?.vodName, 'Wanted');
      expect(
        full.phase(check.reports.single, SiteCheckPhase.detail).status,
        SiteCheckStageStatus.success,
      );
    },
  );
  test('run2 restore last duplicate identity replaces its older entry', () {
    final s = quick.site('s');
    final rt = quick.ProbeRuntime();
    final check = quick.checker(rt, [s]);
    check.restoreReports([
      SiteCheckReport(site: s, status: SiteCheckStatus.failed),
      SiteCheckReport(site: s, status: SiteCheckStatus.success),
    ]);
    expect(check.reports.single.status, SiteCheckStatus.success);
    expect(rt.homes, isEmpty);
  });
  testWidgets(
    'run2 play step timeout records one failure and consumes late result without extra health',
    (tester) async {
      final rt = full.FullRuntime();
      final gate = Completer<SiteResult>();
      rt.onPlay = (_) => gate.future;
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final s = full.checkedSite('s');
      final check = full.fullChecker(rt, [s], database: db);
      final done = check.run([
        s,
      ], options: enabled.copyWith(stepTimeout: const Duration(seconds: 3)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await done;
      expect(
        full.phase(check.reports.single, SiteCheckPhase.play).status,
        SiteCheckStageStatus.timedOut,
      );
      expect(db.siteHealth().single.playTotal, 1);
      expect(db.siteHealth().single.playOk, 0);
      gate.complete(
        const SiteResult(playUrl: 'https://media.invalid/late.mp4'),
      );
      await tester.pump();
      expect(db.siteHealth().single.playTotal, 1);
      expect(db.siteHealth().single.playOk, 0);
    },
  );
  for (final fail in [false, true]) {
    test(
      'run2 actual raw play records one health result ${fail ? "failure" : "success"}',
      () async {
        final rt = full.FullRuntime();
        if (fail) {
          rt.onPlay = (_) async =>
              throw AppError(AppErrorKind.siteNetwork, 'offline');
        }
        final db = AppDatabase.inMemory();
        addTearDown(db.dispose);
        final s = full.checkedSite('s');
        final check = full.fullChecker(rt, [s], database: db);
        await check.run([s], options: enabled);
        expect(db.siteHealth().single.playTotal, 1);
        expect(db.siteHealth().single.playOk, fail ? 0 : 1);
      },
    );
  }
  for (final type in [1, 4]) {
    test(
      'run2 direct or disabled play records no network health $type',
      () async {
        final db = AppDatabase.inMemory();
        addTearDown(db.dispose);
        final rt = full.FullRuntime();
        final s = full.checkedSite('s', type: type);
        final check = full.fullChecker(rt, [s], database: db);
        await check.run([
          s,
        ], options: type == 1 ? enabled : enabled.copyWith(playCheck: false));
        expect(db.siteHealth().single.playTotal, 0);
      },
    );
  }
  test('run2 unsafe Cat play skip records no network health', () async {
    final s = full.checkedSite('s', type: 3);
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final client = CatHttpSiteRuntime(client: CatHttpClient(), siteKey: s.key);
    final router = quick.ProbeRouter(client);
    addTearDown(router.dispose);
    final service = SiteService(
      appConfig: AppConfig(sites: [s]),
      router: router,
      database: db,
    );
    await expectLater(
      service.probePlayback(
        s,
        episodeTarget: 'opaque',
        cancellation: RequestCancellation(),
        isCurrent: () => true,
      ),
      throwsA(isA<AppError>()),
    );
    expect(db.siteHealth(), isEmpty);
  });
  test(
    'run2 cancelling raw play records no late success after rerun',
    () async {
      final rt = full.FullRuntime();
      final gate = Completer<SiteResult>();
      final started = Completer<void>();
      rt.onPlay = (_) {
        started.complete();
        return gate.future;
      };
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final s = full.checkedSite('s');
      final check = full.fullChecker(rt, [s], database: db);
      final done = check.run([s], options: enabled);
      await started.future;
      check.cancel();
      await done;
      expect(db.siteHealth().single.playTotal, 0);
      rt.onPlay = (_) async =>
          const SiteResult(playUrl: 'https://media.invalid/a.mp4');
      await check.run([s], options: enabled);
      expect(db.siteHealth().single.playTotal, 1);
      gate.complete(
        const SiteResult(playUrl: 'https://media.invalid/late.mp4'),
      );
      await quick.tick();
      expect(db.siteHealth().single.playTotal, 1);
    },
  );
}
