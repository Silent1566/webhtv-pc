import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/site_self_check.dart';
import 'package:webhtv_pc/services/site_self_check_store.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/ui/site_self_check_panel.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'site_self_check_test.dart'
    show ProbeRouter, ProbeRuntime, site, content;

class PanelRuntime extends ProbeRuntime {
  final searches = <String>[];
  final details = <String>[];
  int plays = 0;
  @override
  Future<SiteResult> detail(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
  }) async {
    details.add(site.key);
    return content();
  }

  @override
  Future<SiteResult> search(
    Site site, {
    required String keyword,
    int page = 1,
    bool quick = false,
  }) async {
    searches.add('$keyword:${site.key}');
    return content();
  }

  @override
  Future<SiteResult> play(
    Site site, {
    required String episodeTarget,
    String? flag,
    String? vodId,
  }) async {
    plays++;
    return const SiteResult();
  }
}

class PanelStore extends SiteCheckStore {
  PanelStore() : super(dataDirectory: 'unused-panel-fixture');
  SiteCheckOptions options = const SiteCheckOptions.defaults();
  final reports = <String, List<SiteCheckReport>>{};
  final savedScopes = <String>[];
  Completer<SiteCheckStoredState>? pendingLoad;
  Completer<void>? pendingOptionsWrite;
  bool failLoad = false;
  bool failWrite = false;
  @override
  Future<SiteCheckStoredState> load({
    required String scopeKey,
    required Iterable<Site> currentSites,
  }) async {
    if (failLoad) throw const FileSystemException('fixture private path');
    if (pendingLoad != null) return pendingLoad!.future;
    return SiteCheckStoredState(
      options: options,
      reports: reports[scopeKey] ?? [],
    );
  }

  @override
  Future<void> saveOptions(SiteCheckOptions value) async {
    if (pendingOptionsWrite != null) await pendingOptionsWrite!.future;
    if (failWrite) throw const FileSystemException('fixture secret');
    options = value;
  }

  @override
  Future<void> saveReport({
    required String scopeKey,
    required Iterable<SiteCheckReport> reports,
  }) async {
    if (failWrite) throw const FileSystemException('fixture secret');
    savedScopes.add(scopeKey);
    this.reports[scopeKey] = reports.toList();
  }

  @override
  Future<void> clearReport({required String scopeKey}) async {
    if (failWrite) throw const FileSystemException('fixture secret');
    reports.remove(scopeKey);
  }
}

Site searchSite(String key) => Site(
  key: key,
  name: '站点 $key',
  type: 1,
  api: 'https://fixture.invalid',
  searchable: true,
);

SiteService fixtureService(
  PanelRuntime runtime,
  List<Site> sites, {
  Set<String> unavailable = const {},
}) {
  final router = ProbeRouter(runtime, unavailable: unavailable);
  addTearDown(router.dispose);
  return SiteService(
    appConfig: AppConfig(sites: sites),
    router: router,
  );
}

Widget managementPanel(
  SiteService service, {
  SiteCheckStore? store,
  String scope = 'a',
  Set<String> blocked = const {},
  Future<bool> Function(String, bool)? onSetBlocked,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: Scaffold(
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SiteSelfCheckPanel(
          service: service,
          sites: service.appConfig.sites,
          store: store,
          scopeKey: scope,
          blockedSiteKeys: blocked,
          onSetBlocked: onSetBlocked,
        ),
      ],
    ),
  ),
);

Future<void> tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> choose(WidgetTester tester, String key, String value) async {
  await tapKey(tester, key);
  await tester.tap(find.text(value).last);
  await tester.pumpAndSettle();
}

SiteCheckReport recent(
  Site site, {
  SiteCheckStatus status = SiteCheckStatus.failed,
  List<SiteCheckStage>? stages,
  SiteCheckMode mode = SiteCheckMode.quick,
}) => SiteCheckReport(
  site: site,
  status: status,
  mode: mode,
  checkedAt: DateTime(2026, 12, 1, 9, 30),
  elapsed: const Duration(seconds: 9),
  stages:
      stages ??
      const [
        SiteCheckStage(
          phase: SiteCheckPhase.home,
          status: SiteCheckStageStatus.failed,
        ),
      ],
);

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  testWidgets(
    'full mode sends edited keyword only to explicitly selected site and never plays by default',
    (tester) async {
      final runtime = PanelRuntime();
      final store = PanelStore();
      await tester.pumpWidget(
        managementPanel(
          fixtureService(runtime, [searchSite('a'), searchSite('b')]),
          store: store,
        ),
      );
      await tester.pumpAndSettle();
      expect(runtime.homes, isEmpty);
      await tapKey(tester, 'self-check-mode-full');
      await tapKey(tester, 'self-check-options');
      await tester.enterText(
        find.byKey(const ValueKey('self-check-keyword')),
        '星河',
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-site-b');
      await tapKey(tester, 'self-check-start');
      expect(runtime.homes, ['b']);
      expect(runtime.details, ['b']);
      expect(runtime.searches, ['星河:b']);
      expect(runtime.plays, 0);
      expect(store.options.mode, SiteCheckMode.full);
      expect(store.options.searchKeyword, '星河');
      expect(find.textContaining('全量结果'), findsOneWidget);
      expect(find.textContaining('不实播'), findsWidgets);
    },
  );

  testWidgets(
    'settings constrain keyword timeout concurrency and preserve marking-only threshold',
    (tester) async {
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = PanelStore();
      await tester.pumpWidget(
        managementPanel(
          fixtureService(PanelRuntime(), [site('a')]),
          store: store,
        ),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-options');
      final label = tester.renderObject<RenderBox>(find.text('每步超时（秒）'));
      RenderObject? ancestor = label.parent;
      RenderClipRect? expansionClip;
      while (ancestor != null) {
        if (ancestor is RenderClipRect) {
          expansionClip = ancestor;
          break;
        }
        ancestor = ancestor.parent;
      }
      expect(expansionClip, isNotNull);
      final labelTop = label
          .localToGlobal(Offset.zero, ancestor: expansionClip)
          .dy;
      expect(
        labelTop,
        greaterThanOrEqualTo(0),
        reason: '浮动label必须完整位于展开区域的paint clip内',
      );
      await tester.enterText(
        find.byKey(const ValueKey('self-check-keyword')),
        'x' * 90,
      );
      await tester.enterText(
        find.byKey(const ValueKey('self-check-timeout')),
        '1',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.enterText(
        find.byKey(const ValueKey('self-check-slow')),
        '12000',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await choose(tester, 'self-check-concurrency', '1 站');
      expect(store.options.searchKeyword.length, 80);
      expect(store.options.stepTimeout, const Duration(seconds: 3));
      expect(store.options.slowThresholdMs, 12000);
      expect(store.options.concurrency, 1);
    },
  );

  testWidgets(
    'runtime scope and local scope never expand explicit checked set',
    (tester) async {
      final runtime = PanelRuntime();
      final sites = [
        site('http'),
        Site(key: 'local', name: '本地', type: 3, api: 'spider-local:fixture'),
        Site(key: 'csp', name: 'JVM', type: 3, api: 'csp_fixture'),
        site('unready'),
      ];
      await tester.pumpWidget(
        managementPanel(
          fixtureService(runtime, sites, unavailable: {'unready'}),
        ),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-site-http');
      await choose(tester, 'self-check-scope', '本地 Spider');
      expect(runtime.homes, isEmpty);
      await tapKey(tester, 'self-check-select-all');
      await tapKey(tester, 'self-check-site-csp');
      await tapKey(tester, 'self-check-start');
      expect(runtime.homes, ['local']);
      await choose(tester, 'self-check-scope', '运行时可用');
      expect(runtime.homes, ['local']);
      expect(
        find.byKey(const ValueKey('self-check-site-unready')),
        findsNothing,
      );
      expect(find.textContaining('不代表联网可用'), findsOneWidget);
    },
  );

  testWidgets(
    'recent reports hydrate with quick label score slow marker and single recheck retains others',
    (tester) async {
      final runtime = PanelRuntime();
      final sites = [site('a'), site('b')];
      final store = PanelStore()
        ..reports['a'] = sites.map((s) => recent(s)).toList();
      await tester.pumpWidget(
        managementPanel(fixtureService(runtime, sites), store: store),
      );
      await tester.pumpAndSettle();
      expect(runtime.homes, isEmpty);
      expect(
        find.descendant(
          of: find.byType(ExpansionTile),
          matching: find.textContaining('快速结果'),
        ),
        findsNWidgets(2),
      );
      expect(find.textContaining('0/1'), findsNWidgets(2));
      expect(find.textContaining('慢速'), findsWidgets);
      expect(find.textContaining('2026-12-01'), findsNWidgets(2));
      await tapKey(tester, 'self-check-recheck-a');
      expect(runtime.homes, ['a']);
      expect(find.byKey(const ValueKey('self-check-result-b')), findsOneWidget);
      expect(store.reports['a']!.length, 2);
    },
  );

  testWidgets(
    'delayed hydration cannot overwrite an edited mode or a new batch',
    (tester) async {
      final runtime = PanelRuntime();
      final gate = Completer<SiteCheckStoredState>();
      final store = PanelStore()..pendingLoad = gate;
      await tester.pumpWidget(
        managementPanel(
          fixtureService(runtime, [searchSite('a')]),
          store: store,
        ),
      );
      await tester.pump();
      await tapKey(tester, 'self-check-mode-full');
      await tapKey(tester, 'self-check-options');
      await tester.enterText(
        find.byKey(const ValueKey('self-check-keyword')),
        '用户编辑',
      );
      await tapKey(tester, 'self-check-select-all');
      await tapKey(tester, 'self-check-start');
      gate.complete(
        SiteCheckStoredState(
          options: const SiteCheckOptions(),
          reports: [recent(site('a'))],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('全量结果'), findsOneWidget);
      expect(find.text('内容检查通过'), findsOneWidget);
      expect(runtime.searches, ['用户编辑:a']);
    },
  );

  testWidgets(
    'scope switch ignores a delayed old load and old finish cannot persist into new scope',
    (tester) async {
      final runtime = PanelRuntime();
      final home = Completer<SiteResult>();
      runtime.onHome = (_, _) => home.future;
      final service = fixtureService(runtime, [site('a')]);
      final store = PanelStore();
      await tester.pumpWidget(managementPanel(service, store: store));
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-select-all');
      await tapKey(tester, 'self-check-start');
      await tester.pumpWidget(
        managementPanel(service, store: store, scope: 'b'),
      );
      await tester.pumpAndSettle();
      home.complete(content());
      await tester.pumpAndSettle();
      expect(store.savedScopes, isNot(contains('b')));
      expect(find.byKey(const ValueKey('self-check-result-a')), findsNothing);
      final loadGate = Completer<SiteCheckStoredState>();
      final delayed = PanelStore()..pendingLoad = loadGate;
      await tester.pumpWidget(
        managementPanel(service, store: delayed, scope: 'old'),
      );
      await tester.pump();
      delayed.pendingLoad = null;
      await tester.pumpWidget(
        managementPanel(service, store: delayed, scope: 'new'),
      );
      await tester.pumpAndSettle();
      loadGate.complete(SiteCheckStoredState(reports: [recent(site('a'))]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('self-check-result-a')), findsNothing);
    },
  );

  testWidgets(
    'clear confirmation invalidates late completion and removes disk reports',
    (tester) async {
      final runtime = PanelRuntime();
      final gate = Completer<SiteResult>();
      runtime.onHome = (_, _) => gate.future;
      final store = PanelStore();
      await tester.pumpWidget(
        managementPanel(fixtureService(runtime, [site('a')]), store: store),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-select-all');
      await tapKey(tester, 'self-check-start');
      await tapKey(tester, 'self-check-clear');
      expect(find.byType(AlertDialog), findsOneWidget);
      await tapKey(tester, 'self-check-confirm');
      gate.complete(content());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('self-check-result-a')), findsNothing);
      expect(store.reports['a'], isNull);
      await tapKey(tester, 'self-check-reload');
      expect(find.byKey(const ValueKey('self-check-result-a')), findsNothing);
    },
  );

  testWidgets(
    'bulk block confirms only selected content failures and reversible restore uses successful callback',
    (tester) async {
      final sites = [
        site('dead'),
        site('runtime'),
        site('timeout'),
        site('partial'),
      ];
      final store = PanelStore()
        ..reports['a'] = [
          recent(sites[0]),
          recent(
            sites[1],
            stages: const [
              SiteCheckStage(
                phase: SiteCheckPhase.runtime,
                status: SiteCheckStageStatus.failed,
              ),
            ],
          ),
          recent(sites[2], status: SiteCheckStatus.timedOut),
          recent(sites[3], status: SiteCheckStatus.limited),
        ];
      final calls = <String>[];
      Future<bool> change(String key, bool blocked) async {
        calls.add('$key:$blocked');
        return true;
      }

      final service = fixtureService(PanelRuntime(), sites);
      await tester.pumpWidget(
        managementPanel(service, store: store, onSetBlocked: change),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-result-select-dead');
      await tapKey(tester, 'self-check-block-selected');
      expect(calls, isEmpty);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tapKey(tester, 'self-check-confirm');
      expect(calls, ['dead:true']);
      expect(
        find.byKey(const ValueKey('self-check-restore-dead')),
        findsOneWidget,
      );
      await tapKey(tester, 'self-check-restore-dead');
      expect(calls, ['dead:true', 'dead:false']);
      expect(
        find.byKey(const ValueKey('self-check-restore-dead')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('self-check-result-select-runtime')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('self-check-result-select-timeout')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('self-check-result-select-partial')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'failed block callback does not change blocked state and bulk restore requires confirmation',
    (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(
        managementPanel(
          fixtureService(PanelRuntime(), [site('a'), site('b')]),
          blocked: {'a', 'b'},
          onSetBlocked: (key, value) async {
            calls.add(key);
            return false;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-blocked-select-a');
      await tapKey(tester, 'self-check-restore-selected');
      expect(calls, isEmpty);
      await tapKey(tester, 'self-check-confirm');
      expect(calls, ['a']);
      expect(
        find.byKey(const ValueKey('self-check-restore-a')),
        findsOneWidget,
      );
      expect(find.textContaining('操作未保存'), findsOneWidget);
    },
  );

  testWidgets(
    'load and write failures remain explicit and do not disable in-memory checking',
    (tester) async {
      final runtime = PanelRuntime();
      final store = PanelStore()..failLoad = true;
      await tester.pumpWidget(
        managementPanel(fixtureService(runtime, [site('a')]), store: store),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('读取本地体检数据失败'), findsOneWidget);
      store.failWrite = true;
      await tapKey(tester, 'self-check-select-all');
      await tapKey(tester, 'self-check-start');
      expect(runtime.homes, ['a']);
      expect(find.byKey(const ValueKey('self-check-result-a')), findsOneWidget);
      expect(find.textContaining('保存本地体检数据失败'), findsOneWidget);
      expect(find.textContaining('fixture secret'), findsNothing);
      await tapKey(tester, 'self-check-mode-full');
      await tapKey(tester, 'self-check-options');
      await tester.enterText(
        find.byKey(const ValueKey('self-check-keyword')),
        '未保存的关键词',
      );
      await tester.pumpAndSettle();
      store.failLoad = false;
      store.reports['a'] = [recent(site('a'))];
      final retryGate = Completer<void>();
      store.pendingOptionsWrite = retryGate;
      await tapKey(tester, 'self-check-save-retry');
      await tapKey(tester, 'self-check-reload');
      retryGate.completeError(const FileSystemException('retry rejected'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存本地体检数据失败'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('self-check-mode-full')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('self-check-keyword')))
            .controller!
            .text,
        '未保存的关键词',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('self-check-result-a')),
          matching: find.text('失败'),
        ),
        findsNothing,
      );
      store.pendingOptionsWrite = null;
      store.failWrite = false;
      await tapKey(tester, 'self-check-save-retry');
      expect(store.reports['a']!.single.site.key, 'a');
      expect(find.textContaining('保存本地体检数据失败'), findsNothing);
      await tapKey(tester, 'self-check-reload');
      expect(find.byKey(const ValueKey('self-check-result-a')), findsOneWidget);
    },
  );

  testWidgets(
    'cancel preserves completed stages and selected retry never includes another recent source',
    (tester) async {
      final runtime = PanelRuntime();
      final sites = [site('a'), site('b')];
      final gate = Completer<SiteResult>();
      runtime.onCategory = (_, _, _) => gate.future;
      runtime.onHome = (_, _) async => SiteResult(
        classes: const [VodClass(typeId: '1', typeName: '电影')],
        list: content().list,
      );
      final store = PanelStore()..reports['a'] = [recent(sites[1])];
      await tester.pumpWidget(
        managementPanel(fixtureService(runtime, sites), store: store),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'self-check-site-a');
      await tapKey(tester, 'self-check-start');
      await tapKey(tester, 'self-check-cancel');
      expect(
        store.reports['a']!
            .firstWhere((r) => r.site.key == 'a')
            .stages
            .any(
              (s) =>
                  s.phase == SiteCheckPhase.home &&
                  s.status == SiteCheckStageStatus.success,
            ),
        isTrue,
      );
      runtime.onCategory = (_, _, _) async => content();
      await tapKey(tester, 'self-check-retry');
      expect(runtime.homes, ['a', 'a']);
      gate.complete(content());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'real local store survives remount and confirmed clear stays cleared after reload',
    (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('panel-store-');
        final store = SiteCheckStore(dataDirectory: dir.path);
        final runtime = PanelRuntime();
        final service = fixtureService(runtime, [site('a')]);
        try {
          await tester.pumpWidget(managementPanel(service, store: store));
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          await tapKey(tester, 'self-check-select-all');
          await tapKey(tester, 'self-check-start');
          final persisted = await store.load(
            scopeKey: 'a',
            currentSites: service.appConfig.sites,
          );
          expect(persisted.reports.length, 1);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(managementPanel(service, store: store));
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('self-check-result-a')),
            findsOneWidget,
          );
          expect(runtime.homes, ['a']);
          await tapKey(tester, 'self-check-clear');
          await tapKey(tester, 'self-check-confirm');
          await store.load(
            scopeKey: 'a',
            currentSites: service.appConfig.sites,
          );
          await tapKey(tester, 'self-check-reload');
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('self-check-result-a')),
            findsNothing,
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          await store.load(
            scopeKey: 'a',
            currentSites: service.appConfig.sites,
          );
          await dir.delete(recursive: true);
        }
      });
    },
  );
}
