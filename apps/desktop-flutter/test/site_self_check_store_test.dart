import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/site_self_check.dart';
import 'package:webhtv_pc/services/site_self_check_store.dart';

Site site(String key) => Site(
  key: key,
  name: 'name $key',
  type: 4,
  api: 'https://secret.invalid/api?token=private',
  ext: 'private-ext',
  header: HeaderMap({'Cookie': 'private-cookie'}),
);
SiteCheckReport report(
  Site site, {
  SiteCheckStatus status = SiteCheckStatus.success,
}) => SiteCheckReport(
  site: site,
  status: status,
  mode: SiteCheckMode.full,
  checkedAt: DateTime.utc(2026, 12, 1),
  elapsed: const Duration(milliseconds: 123),
  canCancelRequest: true,
  stages: const [
    SiteCheckStage(
      phase: SiteCheckPhase.home,
      status: SiteCheckStageStatus.success,
      itemCount: 2,
      categoryCount: 1,
      reason: 'https://secret.invalid/episode?cookie=private-cookie',
      category: 'secret-search-term',
    ),
    SiteCheckStage(
      phase: SiteCheckPhase.search,
      status: SiteCheckStageStatus.failed,
      reason: 'private raw error with private-ext',
      elapsed: Duration(milliseconds: 12),
    ),
  ],
);

void main() {
  late Directory root;
  late SiteCheckStore store;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('site-check-store-');
    store = SiteCheckStore(dataDirectory: root.path);
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  Future<List<File>> files() async =>
      (await root.list(recursive: true).toList()).whereType<File>().toList();
  Future<File> reportFile() async => (await files()).firstWhere(
    (f) => f.readAsStringSync().contains('reports'),
  );

  test(
    'run3 oversized UTF8 report rejects atomically and write queue recovers',
    () async {
      final original = site('s');
      await store.saveReport(scopeKey: 's', reports: [report(original)]);
      final file = await reportFile();
      final old = await file.readAsBytes();
      final huge = Site(
        key: 'huge',
        name: '爱' * 400000,
        type: 4,
        api: 'fixture',
      );
      await expectLater(
        store.saveReport(scopeKey: 's', reports: [report(huge)]),
        throwsA(isA<ArgumentError>()),
      );
      expect(await file.readAsBytes(), old);
      expect(
        (await store.load(
          scopeKey: 's',
          currentSites: [original],
        )).reports.length,
        1,
      );
      await store.saveReport(
        scopeKey: 's',
        reports: [report(original, status: SiteCheckStatus.limited)],
      );
      expect(
        (await store.load(
          scopeKey: 's',
          currentSites: [original],
        )).reports.single.status,
        SiteCheckStatus.limited,
      );
    },
  );
  test('run3 overlong report key is rejected without truncating identity or deleting old data', () async {
    final original = site('s');
    await store.saveReport(scopeKey: 's', reports: [report(original)]);
    final file = await reportFile();
    final old = await file.readAsBytes();
    await expectLater(
      store.saveReport(scopeKey: 's', reports: [report(site('x' * 1100000))]),
      throwsA(isA<ArgumentError>()),
    );
    expect(await file.readAsBytes(), old);
    await store.clearReport(scopeKey: 's');
    expect(
      (await store.load(scopeKey: 's', currentSites: [original])).reports,
      isEmpty,
    );
  });
  test('run3 options keyword public input is bounded and rejection preserves old options', () async {
    await store.saveOptions(const SiteCheckOptions(searchKeyword: 'old'));
    final file = (await files()).single;
    final old = await file.readAsBytes();
    await expectLater(
      store.saveOptions(SiteCheckOptions(searchKeyword: '爱' * 81)),
      throwsA(isA<ArgumentError>()),
    );
    expect(await file.readAsBytes(), old);
    await store.saveOptions(const SiteCheckOptions(searchKeyword: 'new'));
    expect(
      (await store.load(
        scopeKey: 's',
        currentSites: const [],
      )).options.searchKeyword,
      'new',
    );
  });
  test('unknown option version does not erase valid report and hydration applies current slow preference', () async {
    final a = site('a');
    await store.saveReport(scopeKey: 'a', reports: [report(a)]);
    await store.saveOptions(const SiteCheckOptions(slowThresholdMs: 1));
    expect(
      (await store.load(
        scopeKey: 'a',
        currentSites: [a],
      )).reports.single.isSlow,
      isTrue,
    );
    final option = (await files()).firstWhere(
      (f) => f.path.endsWith('options.json'),
    );
    await option.writeAsString('null');
    final state = await store.load(scopeKey: 'a', currentSites: [a]);
    expect(state.reports.length, 1);
    expect(state.options.mode, SiteCheckMode.quick);
  });
  test('missing store yields defaults and no report', () async {
    final state = await store.load(scopeKey: 'a', currentSites: [site('s')]);
    expect(state.options.mode, SiteCheckMode.quick);
    expect(state.options.concurrency, 2);
    expect(state.reports, isEmpty);
    expect(await files(), isEmpty);
  });
  test('report scope isolates same key and hydrate uses only current site instances', () async {
    final old = site('s');
    final current = Site(key: 's', name: 'renamed', type: 1, api: 'new-api');
    await store.saveReport(
      scopeKey: 'config-a',
      reports: [report(old), report(site('gone'))],
    );
    await store.saveReport(
      scopeKey: 'config-b',
      reports: [report(old, status: SiteCheckStatus.failed)],
    );
    final a = await store.load(scopeKey: 'config-a', currentSites: [current]);
    final b = await store.load(scopeKey: 'config-b', currentSites: [current]);
    expect(a.reports.single.site, same(current));
    expect(a.reports.single.status, SiteCheckStatus.success);
    expect(b.reports.single.status, SiteCheckStatus.failed);
    expect(a.reports.single.elapsed.inMilliseconds, 123);
    expect(a.reports.single.mode, SiteCheckMode.full);
    expect(a.reports.single.goodSteps, 1);
    expect(a.reports.single.scoredSteps, 2);
    expect(a.reports.single.checkedAt, DateTime.utc(2026, 12, 1));
    expect(a.reports.single.stages.first.reason, isNull);
    expect(a.reports.single.stages.first.category, isNull);
    expect(
      (await store.load(scopeKey: 'none', currentSites: [current])).reports,
      isEmpty,
    );
  });
  test('recheck saves merge by key, clear only removes own scope', () async {
    final a = site('a');
    final b = site('b');
    await store.saveReport(
      scopeKey: 'config-a',
      reports: [report(a), report(b)],
    );
    await store.saveReport(scopeKey: 'config-b', reports: [report(a)]);
    await store.saveReport(
      scopeKey: 'config-a',
      reports: [report(a, status: SiteCheckStatus.failed)],
    );
    final state = await store.load(scopeKey: 'config-a', currentSites: [a, b]);
    expect(state.reports.map((r) => r.site.key).toSet(), {'a', 'b'});
    expect(
      state.reports.firstWhere((r) => r.site.key == 'a').status,
      SiteCheckStatus.failed,
    );
    await store.clearReport(scopeKey: 'config-a');
    expect(
      (await store.load(scopeKey: 'config-a', currentSites: [a, b])).reports,
      isEmpty,
    );
    expect(
      (await store.load(
        scopeKey: 'config-b',
        currentSites: [a],
      )).reports.single.status,
      SiteCheckStatus.success,
    );
  });
  test(
    'report on disk has only whitelist fields and no source or result secrets',
    () async {
      await store.saveReport(
        scopeKey: 'https://secret.invalid/config?token=private',
        reports: [report(site('s'))],
      );
      final all = (await files()).map((f) => f.readAsStringSync()).join();
      for (final secret in [
        'https://',
        'private',
        'Cookie',
        'api',
        'ext',
        'header',
        'episode',
        'secret-search-term',
        'reason',
        'category"',
      ]) {
        expect(all, isNot(contains(secret)), reason: secret);
      }
      final r =
          (jsonDecode((await reportFile()).readAsStringSync())
                  as Map)['reports']
              as List;
      expect((r.single as Map).keys.toSet(), {
        'key',
        'name',
        'status',
        'mode',
        'checkedAt',
        'elapsedMs',
        'stages',
      });
      expect(
        (await files()).map((f) => f.path).join(),
        isNot(contains('secret.invalid')),
      );
    },
  );
  test(
    'options stored separately may contain keyword but reports do not',
    () async {
      await store.saveOptions(
        const SiteCheckOptions(
          mode: SiteCheckMode.full,
          scope: SiteCheckScope.local,
          concurrency: 9,
          stepTimeout: Duration(seconds: 1),
          searchKeyword: 'custom-secret',
          playCheck: true,
        ),
      );
      await store.saveReport(scopeKey: 's', reports: [report(site('s'))]);
      final state = await SiteCheckStore(dataDirectory: root.path)
          .load(scopeKey: 's', currentSites: [site('s')]);
      expect(state.options.concurrency, 2);
      expect(state.options.stepTimeout, const Duration(seconds: 3));
      expect(state.options.searchKeyword, 'custom-secret');
      expect(state.options.scope, SiteCheckScope.local);
      expect(
        (await reportFile()).readAsStringSync(),
        isNot(contains('custom-secret')),
      );
    },
  );
  test(
    'invalid and unknown versions downgrade without erasing other scopes',
    () async {
      final a = site('a');
      await store.saveReport(scopeKey: 'a', reports: [report(a)]);
      final file = await reportFile();
      final original = await file.readAsString();
      await file.writeAsString('{broken');
      expect(
        (await store.load(scopeKey: 'a', currentSites: [a])).reports,
        isEmpty,
      );
      expect(await file.readAsString(), '{broken');
      await file.writeAsString(
        original.replaceFirst('"version":1', '"version":999'),
      );
      expect(
        (await store.load(scopeKey: 'a', currentSites: [a])).reports,
        isEmpty,
      );
      await store.saveReport(scopeKey: 'b', reports: [report(a)]);
      expect(await file.readAsString(), contains('999'));
    },
  );
  test('bad rows are ignored while valid rows survive and saved reports cap at 100', () async {
    final sites = [for (var i = 0; i < 105; i++) site('s$i')];
    await store.saveReport(scopeKey: 's', reports: sites.map(report));
    expect(
      (await store.load(scopeKey: 's', currentSites: sites)).reports.length,
      100,
    );
    final file = await reportFile();
    final json = jsonDecode(await file.readAsString()) as Map;
    (json['reports'] as List).insert(0, {'key': 's0', 'status': 'unknown'});
    (json['reports'] as List).add(null);
    await file.writeAsString(jsonEncode(json));
    expect(
      (await store.load(scopeKey: 's', currentSites: sites)).reports.length,
      100,
    );
  });
  test(
    'serialized writes across instances preserve updates and clear order',
    () async {
      final a = site('a');
      final b = site('b');
      final peer = SiteCheckStore(dataDirectory: root.path);
      await Future.wait([
        store.saveReport(scopeKey: 's', reports: [report(a)]),
        peer.saveReport(scopeKey: 's', reports: [report(b)]),
        store.saveOptions(const SiteCheckOptions(searchKeyword: 'last')),
      ]);
      expect(
        (await store.load(scopeKey: 's', currentSites: [a, b])).reports.length,
        2,
      );
      final clear = store.clearReport(scopeKey: 's');
      final save = peer.saveReport(scopeKey: 's', reports: [report(b)]);
      await Future.wait([clear, save]);
      expect(
        (await store.load(
          scopeKey: 's',
          currentSites: [a, b],
        )).reports.single.site.key,
        'b',
      );
    },
  );
  test(
    'atomic write failure throws and keeps old report then queue recovers',
    () async {
      final a = site('a');
      await store.saveReport(scopeKey: 's', reports: [report(a)]);
      final file = await reportFile();
      final bytes = await file.readAsBytes();
      final collision = Directory('${file.path}.tmp');
      await collision.create();
      await expectLater(
        store.saveReport(
          scopeKey: 's',
          reports: [report(a, status: SiteCheckStatus.failed)],
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await file.readAsBytes(), bytes);
      await collision.delete();
      await store.saveReport(
        scopeKey: 's',
        reports: [report(a, status: SiteCheckStatus.failed)],
      );
      expect(
        (await store.load(
          scopeKey: 's',
          currentSites: [a],
        )).reports.single.status,
        SiteCheckStatus.failed,
      );
    },
  );
  test(
    'load filesystem failures are not misreported as empty success',
    () async {
      final blocker = File('${root.path}/blocker');
      await blocker.writeAsString('x');
      final broken = SiteCheckStore(dataDirectory: blocker.path);
      await expectLater(
        broken.saveOptions(const SiteCheckOptions()),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
}
