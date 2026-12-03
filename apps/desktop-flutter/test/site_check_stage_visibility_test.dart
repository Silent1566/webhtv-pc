import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/site_self_check.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/ui/site_self_check_panel.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'site_check_panel_management_test.dart' show PanelStore;
import 'site_self_check_test.dart' show ProbeRouter, ProbeRuntime;
import 'support/test_fonts.dart';

Site sample(String key) => Site(
  key: key,
  name: key == 'partial' ? '搜索无结果示例站' : '没有内容的示例站',
  type: 4,
  api: 'https://fixture.invalid',
);
SiteCheckStage step(
  SiteCheckPhase phase,
  SiteCheckStageStatus status, {
  int count = 0,
  String? reason,
}) => SiteCheckStage(
  phase: phase,
  status: status,
  itemCount: count,
  reason: reason,
  elapsed: status == SiteCheckStageStatus.skipped
      ? Duration.zero
      : const Duration(milliseconds: 125),
);
SiteCheckReport partial(Site s) => SiteCheckReport(
  site: s,
  status: SiteCheckStatus.success,
  mode: SiteCheckMode.full,
  elapsed: const Duration(milliseconds: 8693),
  checkedAt: DateTime(2026, 12, 1, 14, 57),
  stages: [
    step(SiteCheckPhase.runtime, SiteCheckStageStatus.success),
    step(SiteCheckPhase.home, SiteCheckStageStatus.success, count: 78),
    step(SiteCheckPhase.category, SiteCheckStageStatus.success, count: 18),
    step(SiteCheckPhase.detail, SiteCheckStageStatus.success, count: 1),
    step(SiteCheckPhase.search, SiteCheckStageStatus.empty, reason: '未返回内容条目'),
    step(
      SiteCheckPhase.play,
      SiteCheckStageStatus.skipped,
      reason: '播放地址检查未启用',
    ),
  ],
);
SiteCheckReport empty(Site s) => SiteCheckReport(
  site: s,
  status: SiteCheckStatus.failed,
  mode: SiteCheckMode.full,
  elapsed: const Duration(milliseconds: 10302),
  checkedAt: DateTime(2026, 12, 1, 14, 58),
  stages: [
    step(SiteCheckPhase.runtime, SiteCheckStageStatus.success),
    step(SiteCheckPhase.home, SiteCheckStageStatus.empty, reason: '未返回内容条目'),
    step(
      SiteCheckPhase.category,
      SiteCheckStageStatus.skipped,
      reason: '未取得适合检查的内容分类',
    ),
    step(
      SiteCheckPhase.detail,
      SiteCheckStageStatus.skipped,
      reason: '没有普通非目录详情样本',
    ),
    step(SiteCheckPhase.search, SiteCheckStageStatus.empty, reason: '未返回内容条目'),
    step(
      SiteCheckPhase.play,
      SiteCheckStageStatus.skipped,
      reason: '播放地址检查未启用',
    ),
  ],
);

Future<(GlobalKey, ScrollController)> mount(
  WidgetTester tester,
  List<Site> sites,
  List<SiteCheckReport> reports, {
  Brightness brightness = Brightness.dark,
}) async {
  final router = ProbeRouter(ProbeRuntime());
  addTearDown(router.dispose);
  final service = SiteService(
    appConfig: AppConfig(sites: sites),
    router: router,
  );
  final store = PanelStore()..reports['visibility'] = reports;
  final base = buildAppTheme(brightness);
  final theme = base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: 'FixtureCJK'),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'FixtureCJK'),
    chipTheme: base.chipTheme.copyWith(
      labelStyle: base.chipTheme.labelStyle?.copyWith(fontFamily: 'FixtureCJK'),
      secondaryLabelStyle: base.chipTheme.secondaryLabelStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      labelStyle: base.inputDecorationTheme.labelStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
      floatingLabelStyle: base.textTheme.bodySmall?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
      helperStyle: base.textTheme.bodySmall?.copyWith(fontFamily: 'FixtureCJK'),
      counterStyle: base.textTheme.bodySmall?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
      hintStyle:
          (base.inputDecorationTheme.hintStyle ?? base.textTheme.bodyMedium)
              ?.copyWith(fontFamily: 'FixtureCJK'),
    ),
    appBarTheme: base.appBarTheme.copyWith(
      titleTextStyle: base.appBarTheme.titleTextStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
    ),
    listTileTheme: base.listTileTheme.copyWith(
      titleTextStyle: base.listTileTheme.titleTextStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
      subtitleTextStyle: base.listTileTheme.subtitleTextStyle?.copyWith(
        fontFamily: 'FixtureCJK',
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: base.filledButtonTheme.style?.copyWith(
        textStyle: WidgetStatePropertyAll(
          base.textTheme.labelLarge?.copyWith(
            fontFamily: 'FixtureCJK',
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: base.outlinedButtonTheme.style?.copyWith(
        textStyle: WidgetStatePropertyAll(
          base.textTheme.labelLarge?.copyWith(fontFamily: 'FixtureCJK'),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: base.textButtonTheme.style?.copyWith(
        textStyle: WidgetStatePropertyAll(
          base.textTheme.labelLarge?.copyWith(fontFamily: 'FixtureCJK'),
        ),
      ),
    ),
  );
  final key = GlobalKey();
  final scroll = ScrollController();
  addTearDown(scroll.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: RepaintBoundary(
        key: key,
        child: Scaffold(
          backgroundColor: theme.colorScheme.surface,
          appBar: AppBar(title: const Text('手动站点体检')),
          body: ListView(
            controller: scroll,
            padding: const EdgeInsets.all(24),
            children: [
              SiteSelfCheckPanel(
                service: service,
                sites: sites,
                store: store,
                scopeKey: 'visibility',
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (key, scroll);
}

Future<void> reveal(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey('self-check-result-$key')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadFixtureFonts);
  testWidgets(
    'collapsed full report exposes each stage and search-empty caveat despite success score',
    (tester) async {
      final site = sample('partial');
      await mount(tester, [site], [partial(site)]);
      await reveal(tester, site.key);
      for (final phase in SiteCheckPhase.values) {
        expect(
          find.byKey(
            ValueKey('self-check-stage-summary-${site.key}-${phase.name}'),
          ),
          findsOneWidget,
        );
      }
      final row = find.byKey(ValueKey('self-check-result-${site.key}'));
      expect(
        find.descendant(of: row, matching: find.text('搜索 无结果')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.textContaining('搜索无结果')),
        findsWidgets,
      );
      expect(
        find.descendant(of: row, matching: find.text('首集地址 未启用')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'quick report marks unexecuted detail search and play as untested',
    (tester) async {
      final site = sample('quick');
      final report = SiteCheckReport(
        site: site,
        status: SiteCheckStatus.success,
        stages: [
          step(SiteCheckPhase.runtime, SiteCheckStageStatus.success),
          step(SiteCheckPhase.home, SiteCheckStageStatus.success, count: 1),
          step(SiteCheckPhase.category, SiteCheckStageStatus.success, count: 1),
        ],
      );
      await mount(tester, [site], [report]);
      await reveal(tester, site.key);
      for (final phase in ['详情', '搜索', '首集地址']) {
        expect(find.text('$phase 未检查'), findsOneWidget);
      }
    },
  );
  testWidgets(
    'empty results remain visibly different from request failure and timeout',
    (tester) async {
      final a = sample('empty');
      final b = sample('failed');
      final c = sample('timeout');
      await mount(
        tester,
        [a, b, c],
        [
          empty(a),
          SiteCheckReport(
            site: b,
            status: SiteCheckStatus.failed,
            stages: [
              step(
                SiteCheckPhase.home,
                SiteCheckStageStatus.failed,
                reason: '请求失败',
              ),
            ],
          ),
          SiteCheckReport(
            site: c,
            status: SiteCheckStatus.timedOut,
            stages: [
              step(
                SiteCheckPhase.home,
                SiteCheckStageStatus.timedOut,
                reason: '步骤超过等待预算',
              ),
            ],
          ),
        ],
      );
      for (final text in ['首页 无结果', '首页 失败', '首页 超时']) {
        expect(find.text(text), findsOneWidget);
      }
    },
  );
  testWidgets(
    'category overview never hides an earlier failed attempt behind later success',
    (tester) async {
      final site = sample('category');
      await mount(
        tester,
        [site],
        [
          SiteCheckReport(
            site: site,
            status: SiteCheckStatus.limited,
            stages: [
              step(SiteCheckPhase.home, SiteCheckStageStatus.success, count: 1),
              step(SiteCheckPhase.category, SiteCheckStageStatus.failed),
              step(
                SiteCheckPhase.category,
                SiteCheckStageStatus.success,
                count: 2,
              ),
            ],
          ),
        ],
      );
      await reveal(tester, site.key);
      expect(find.text('分类 部分通过'), findsOneWidget);
    },
  );
  for (final brightness in [Brightness.dark, Brightness.light]) {
    for (final size in [const Size(984, 665), const Size(420, 860)]) {
      testWidgets(
        'capture stage summaries ${brightness.name} ${size.width.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final a = sample('partial');
          final b = sample('empty');
          final (key, scroll) = await mount(
            tester,
            [a, b],
            [partial(a), empty(b)],
            brightness: brightness,
          );
          await reveal(tester, 'empty');
          final y = tester
              .getTopLeft(find.byKey(const ValueKey('self-check-result-empty')))
              .dy;
          scroll.jumpTo(
            (scroll.offset + y - kToolbarHeight - 16).clamp(
              0,
              scroll.position.maxScrollExtent,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final phase = Platform.environment['SITE_CHECK_VISIBILITY_CAPTURE'];
          if (phase != null) {
            await tester.runAsync(() async {
              final boundary =
                  key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await boundary.toImage(pixelRatio: 1);
              final data = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final dir = Directory('../../.local/site-check-visibility/$phase')
                ..createSync(recursive: true);
              await File(
                '${dir.path}/${brightness.name}-${size.width.toInt()}.png',
              ).writeAsBytes(data!.buffer.asUint8List());
              image.dispose();
            });
          }
        },
      );
    }
  }
}
