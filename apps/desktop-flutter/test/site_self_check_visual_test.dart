import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/ui/site_self_check_panel.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'site_self_check_test.dart' show ProbeRouter, content;
import 'site_check_panel_management_test.dart' show PanelRuntime, tapKey;
import 'support/test_fonts.dart';

void main() {
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    await loadFixtureFonts();
  });
  for (final scenario in [
    (
      name: 'light-ready',
      size: const Size(1024, 800),
      brightness: Brightness.light,
      run: false,
      expand: false,
      full: false,
      blocked: false,
      options: false,
    ),
    (
      name: 'dark-results',
      size: const Size(1024, 900),
      brightness: Brightness.dark,
      run: true,
      expand: true,
      full: false,
      blocked: false,
      options: false,
    ),
    (
      name: 'narrow-ready',
      size: const Size(420, 860),
      brightness: Brightness.light,
      run: false,
      expand: false,
      full: false,
      blocked: false,
      options: false,
    ),
    (
      name: 'narrow-long-error',
      size: const Size(420, 860),
      brightness: Brightness.dark,
      run: true,
      expand: true,
      full: false,
      blocked: false,
      options: false,
    ),
    (
      name: 'full-results',
      size: const Size(1024, 900),
      brightness: Brightness.light,
      run: true,
      expand: true,
      full: true,
      blocked: false,
      options: false,
    ),
    (
      name: 'full-blocked-narrow',
      size: const Size(420, 860),
      brightness: Brightness.dark,
      run: true,
      expand: false,
      full: true,
      blocked: true,
      options: false,
    ),
    (
      name: 'full-settings-narrow',
      size: const Size(420, 860),
      brightness: Brightness.dark,
      run: false,
      expand: false,
      full: true,
      blocked: false,
      options: true,
    ),
  ]) {
    testWidgets('render ${scenario.name} without overflow', (tester) async {
      tester.view.physicalSize = scenario.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sites = [
        Site(
          key: 'ok',
          name: '内容示例站',
          type: 1,
          api: 'https://fixture.invalid',
          searchable: true,
        ),
        Site(
          key: 'bad',
          name: '长错误示例站 · 需要检查访问与配置',
          type: 1,
          api: 'https://fixture.invalid',
          searchable: true,
        ),
        Site(key: 'missing', name: '尚未安装的运行时', type: 3, api: 'csp_fixture'),
      ];
      final runtime = PanelRuntime()
        ..onHome = (site, _) async {
          if (site.key == 'bad') {
            throw AppError(
              AppErrorKind.siteNetwork,
              '首页请求失败，请检查网络连接或稍后重试。详细原因：远端服务拒绝了当前请求；${List.filled(12, '请检查配置与认证信息。').join()}',
            );
          }
          return SiteResult(
            classes: const [VodClass(typeId: '1', typeName: '电影')],
            list: content().list,
          );
        };
      final router = ProbeRouter(runtime, unavailable: {'missing'});
      addTearDown(router.dispose);
      final service = SiteService(
        appConfig: AppConfig(sites: sites),
        router: router,
      );
      final base = buildAppTheme(scenario.brightness);
      final theme = base.copyWith(
        textTheme: base.textTheme.apply(fontFamily: 'FixtureCJK'),
        primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'FixtureCJK'),
        chipTheme: base.chipTheme.copyWith(
          labelStyle: base.chipTheme.labelStyle?.copyWith(
            fontFamily: 'FixtureCJK',
          ),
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
          helperStyle: base.textTheme.bodySmall?.copyWith(
            fontFamily: 'FixtureCJK',
          ),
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
      final boundaryKey = GlobalKey();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: RepaintBoundary(
            key: boundaryKey,
            child: Scaffold(
              backgroundColor: theme.colorScheme.surface,
              appBar: AppBar(title: const Text('站点健康')),
              body: ListView(
                controller: scroll,
                padding: const EdgeInsets.all(24),
                children: [
                  SiteSelfCheckPanel(
                    service: service,
                    sites: sites,
                    blockedSiteKeys: scenario.blocked ? {'bad'} : const {},
                    onSetBlocked: (_, _) async => true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (scenario.full) {
        await tapKey(tester, 'self-check-mode-full');
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const ValueKey('self-check-mode-full')),
              )
              .selected,
          isTrue,
        );
      }
      if (scenario.options) {
        await tester.ensureVisible(
          find.byKey(const ValueKey('self-check-options')),
        );
        await tester.tap(find.byKey(const ValueKey('self-check-options')));
        await tester.pumpAndSettle();
        final optionsTop = tester.getTopLeft(find.text('体检设置')).dy;
        scroll.jumpTo(
          (scroll.offset + optionsTop - 180).clamp(
            0,
            scroll.position.maxScrollExtent,
          ),
        );
        await tester.pumpAndSettle();
        final modeTop = tester
            .getTopLeft(find.byKey(const ValueKey('self-check-mode-full')))
            .dy;
        final titleTop = tester.getTopLeft(find.text('体检设置')).dy;
        expect(modeTop, greaterThanOrEqualTo(kToolbarHeight));
        expect(titleTop, lessThan(250));
      }
      if (scenario.run) {
        await tapKey(tester, 'self-check-select-all');
        await tapKey(tester, 'self-check-start');
        expect(
          find.byKey(const ValueKey('self-check-result-ok')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('self-check-result-bad')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('self-check-result-ok')),
            matching: find.textContaining(scenario.full ? '全量结果' : '快速结果'),
          ),
          findsOneWidget,
        );
      }
      if (scenario.expand) {
        final row = find.byKey(const ValueKey('self-check-result-bad'));
        final host = find.byType(ListView).first;
        await tester.dragUntilVisible(row, host, const Offset(0, -300));
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        final error = find.textContaining('首页请求失败');
        await tester.dragUntilVisible(error, host, const Offset(0, -300));
        await tester.pumpAndSettle();
      }
      if (scenario.blocked) {
        await tester.ensureVisible(
          find.byKey(const ValueKey('self-check-blocked')),
        );
        await tester.pumpAndSettle();
      }
      if (scenario.full && scenario.run) {
        expect(runtime.details, contains('ok'));
        expect(runtime.searches, contains('爱:ok'));
      }
      expect(tester.takeException(), isNull);
      if (Platform.environment['SITE_SELF_CHECK_CAPTURE'] == '1') {
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final dir = Directory('../../.local/site-check-after');
          await dir.create(recursive: true);
          await File('${dir.path}/site-self-check-after-${scenario.name}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
