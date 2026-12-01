import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/site_self_check.dart';
import 'package:webhtv_pc/services/site_service.dart';

import 'site_check_full_test.dart' as full;
import 'site_self_check_test.dart' as quick;

class _LoggedRouter extends quick.ProbeRouter {
  _LoggedRouter(super.runtime, this.logger);
  final LogService logger;
  @override
  LogService get log => logger;
}

(SiteSelfCheck, LogService) harness(
  quick.ProbeRuntime runtime,
  List<Site> sites, {
  Duration siteTimeout = const Duration(seconds: 30),
}) {
  final log = LogService(maxEntries: 5000);
  final router = _LoggedRouter(runtime, log);
  addTearDown(router.dispose);
  final check = SiteSelfCheck(
    service: SiteService(
      appConfig: AppConfig(sites: sites),
      router: router,
    ),
    siteTimeout: siteTimeout,
  );
  addTearDown(check.dispose);
  return (check, log);
}

List<LogEntry> events(LogService log, String event) => log.entries
    .where(
      (e) =>
          e.scope == 'self-check' &&
          e.message.split(' ').contains('event=$event'),
    )
    .toList();

void main() {
  test('explicit quick run writes batch site and distinct stage transitions to application logger', () async {
    final site = quick.site('quick');
    final runtime = quick.ProbeRuntime()
      ..onHome = (_, _) async =>
          SiteResult(classes: quick.classes, list: quick.content().list);
    final (check, log) = harness(runtime, [site]);
    expect(log.entries, isEmpty);
    await check.run([site]);
    expect(events(log, 'batch_start'), hasLength(1));
    expect(events(log, 'batch_start').single.message, contains('mode=quick'));
    expect(events(log, 'site_start'), hasLength(1));
    expect(events(log, 'site_end'), hasLength(1));
    final stageEnds = events(log, 'stage_end');
    for (final phase in ['runtime', 'home', 'category']) {
      expect(
        stageEnds.where((e) => e.message.contains('phase=$phase ')),
        hasLength(1),
      );
    }
    expect(events(log, 'batch_end'), hasLength(1));
    expect(events(log, 'batch_end').single.message, contains('completed=1'));
    expect(events(log, 'batch_end').single.message, contains('success=1'));
  });

  test('full run logs detail search and play-disabled without repeated terminal stages', () async {
    final site = full.checkedSite('full');
    final (check, log) = harness(full.FullRuntime(), [site]);
    await check.run([
      site,
    ], options: const SiteCheckOptions(mode: SiteCheckMode.full));
    expect(events(log, 'batch_start').single.message, contains('mode=full'));
    final stages = events(log, 'stage_end');
    for (final phase in ['detail', 'search', 'play']) {
      expect(
        stages.where((e) => e.message.contains('phase=$phase ')),
        hasLength(1),
      );
    }
    final play = stages.singleWhere((e) => e.message.contains('phase=play '));
    expect(play.message, contains('status=skipped'));
    expect(play.message, contains('reason=play_disabled'));
    expect(events(log, 'batch_end'), hasLength(1));
  });

  test(
    'failure log contains safe classification but no arbitrary source data',
    () async {
      const secret = 'TOP_SECRET_SHOULD_NOT_LEAK';
      final site = Site(
        key: 'https://key.invalid/?token=$secret',
        name: secret,
        type: 1,
        api: 'https://api.invalid/?key=$secret',
        extra: const {'cookie': secret},
      );
      final runtime = quick.ProbeRuntime()
        ..onHome = (_, _) async => throw AppError(
          AppErrorKind.siteBusiness,
          'Authorization: Bearer $secret https://media.invalid/a?token=$secret',
        );
      final (check, log) = harness(runtime, [site]);
      await check.run([
        site,
      ], options: const SiteCheckOptions(searchKeyword: secret));
      final failure = events(
        log,
        'stage_end',
      ).singleWhere((e) => e.message.contains('phase=home '));
      expect(failure.message, contains('status=failed'));
      expect(failure.message, contains('reason=request_failed'));
      final diagnostic = events(log, 'stage_error').single;
      expect(diagnostic.message, contains('kind=siteBusiness'));
      expect(diagnostic.message, contains('phase=home'));
      final all = log.entries.map((e) => e.line).join('\n');
      expect(all, isNot(contains(secret)));
      expect(all, isNot(contains('https://')));
      expect(all, isNot(contains('Authorization')));
      expect(all, contains('site='));
    },
  );

  test(
    'user cancel logs terminal events once and suppresses late completion',
    () async {
      final gate = Completer<SiteResult>();
      final site = quick.site('cancel');
      final runtime = quick.ProbeRuntime()..onHome = (_, _) => gate.future;
      final (check, log) = harness(runtime, [site]);
      final running = check.run([site]);
      await quick.tick();
      check.cancel();
      await running;
      expect(events(log, 'batch_cancel'), hasLength(1));
      expect(events(log, 'batch_end'), hasLength(1));
      expect(
        events(log, 'site_end').single.message,
        contains('status=cancelled'),
      );
      final count = log.entries.length;
      gate.complete(quick.content());
      await quick.tick();
      expect(log.entries, hasLength(count));
    },
  );

  test('site deadline logs timeout without treating it as success', () async {
    final site = quick.site('timeout');
    final gate = Completer<SiteResult>();
    final runtime = quick.ProbeRuntime()..onHome = (_, _) => gate.future;
    final (check, log) = harness(runtime, [
      site,
    ], siteTimeout: const Duration(milliseconds: 5));
    await check.run([site]);
    expect(
      events(
        log,
        'stage_end',
      ).where((e) => e.message.contains('status=timedOut')),
      isNotEmpty,
    );
    expect(events(log, 'site_end').single.message, contains('status=timedOut'));
    expect(events(log, 'batch_end').single.message, contains('timedOut=1'));
    gate.complete(quick.content());
    await quick.tick();
  });

  test('restore and clear never invent executed check logs; runs are uniquely correlated', () async {
    final site = quick.site('again');
    final (check, log) = harness(quick.ProbeRuntime(), [site]);
    check.restoreReports([
      SiteCheckReport(site: site, status: SiteCheckStatus.success),
    ]);
    check.clearReports();
    expect(log.entries, isEmpty);
    await check.run([site]);
    await check.run([
      site,
    ], options: const SiteCheckOptions(mode: SiteCheckMode.full));
    final starts = events(log, 'batch_start');
    expect(starts, hasLength(2));
    final ids = starts
        .map((e) => RegExp(r'run=([0-9]+)').firstMatch(e.message)!.group(1))
        .toSet();
    expect(ids, hasLength(2));
    expect(events(log, 'batch_end'), hasLength(2));
  });
}
