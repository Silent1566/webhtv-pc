import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/navigation_playback_settings_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

String navigationUiFixture({
  String name = 'UI 测试配置',
  bool extraSource = false,
}) => jsonEncode({
  'name': name,
  'sites': [
    {
      'key': 'a',
      'name': '电影 · 甲来源名字很长但应完整换行显示',
      'type': 1,
      'api': 'http://source.test/a',
    },
    {'key': 'b', 'name': '剧集 · 乙来源', 'type': 1, 'api': 'http://source.test/b'},
    {'key': 'c', 'name': '电影 · 丙来源', 'type': 1, 'api': 'http://source.test/c'},
    {
      'key': 'disabled',
      'name': '禁用来源',
      'type': 1,
      'api': 'http://source.test/disabled',
      'changeable': 0,
    },
    if (extraSource)
      {
        'key': 'new',
        'name': '新增来源',
        'type': 1,
        'api': 'http://source.test/new',
      },
  ],
});

http.Client navigationUiClient() =>
    MockClient((_) async => http.Response('{"list":[]}', 200));

void main() {
  test(
    'playback options use concise actions instead of implementation history',
    () {
      expect(NavigationPlaybackMode.values.map(navigationPlaybackModeLabel), [
        '手动找源',
        '按源设置',
        '自动找源',
        '直接搜索',
      ]);
    },
  );
  late Directory temp;
  late AppState state;
  late LogService log;
  setUp(() async {
    temp = Directory.systemTemp.createTempSync('nav-ui-');
    log = LogService();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/state',
        },
      ),
      log: log,
      httpClient: navigationUiClient(),
    );
    await state.bootstrap();
  });
  tearDown(() async {
    state.dispose();
    await log.dispose();
    temp.deleteSync(recursive: true);
  });
  Finder key(String id) => find.byKey(ValueKey(id));
  Future<void> open(
    WidgetTester tester, {
    bool config = true,
    Brightness brightness = Brightness.dark,
  }) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (config) {
      await tester.runAsync(() => state.importConfig(navigationUiFixture()));
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (_, _) => SettingsPage(
              state: state,
              initialCategory: SettingsCategory.playback,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(key('settings-navigation-playback-open'), findsOneWidget);
    expect(find.text('导航站播放与找源'), findsOneWidget);
    await tester.tap(key('settings-navigation-playback-open'));
    await tester.pumpAndSettle();
    expect(key('navigation-playback-settings-page'), findsOneWidget);
    expect(find.text('导航站播放与找源'), findsOneWidget);
    expect(find.text('自动找源'), findsOneWidget);
    expect(find.text('自动找源来源'), findsOneWidget);
    expect(
      find.textContaining('自动找源不受原导航站换源开关限制，目标来源仍须满足资格要求。'),
      findsOneWidget,
    );
  }

  Future<void> tap(WidgetTester tester, String id) async {
    await tester.ensureVisible(key(id));
    await tester.runAsync(() async {
      await tester.tap(key(id));
      await tester.pumpAndSettle();
    });
    await tester.pumpAndSettle();
  }

  void blockSettingsWrite() {
    final path = state.paths.settingsPath;
    expect(path, startsWith(temp.path));
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
    Directory(path).createSync();
  }

  testWidgets(
    'review visible failure remains in viewport at scrolled source operation',
    (tester) async {
      await open(tester);
      tester.view.physicalSize = const Size(600, 500);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        key('navigation-all-sources'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(tester, 'navigation-all-sources');
      await tester.scrollUntilVisible(
        key('navigation-source-check-b'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      blockSettingsWrite();
      await tap(tester, 'navigation-source-check-b');
      expect(state.navigationPlaybackSelection.selectedSiteKeys, isEmpty);
      expect(find.text('保存失败，已恢复上次保存的设置').hitTestable(), findsOneWidget);
      await tap(tester, 'navigation-source-down-b');
      expect(find.text('保存失败，已恢复上次保存的设置').hitTestable(), findsOneWidget);
    },
  );
  testWidgets('source count shortcuts offer 1 3 5 10 useful source limits', (
    tester,
  ) async {
    await open(tester);
    expect(key('navigation-max-sources-preset-30'), findsNothing);
    for (final count in [1, 3, 5, 10]) {
      await tap(tester, 'navigation-max-sources-preset-$count');
      expect(state.navigationPlaybackSettings.maxMatchedSources, count);
    }
  });
  testWidgets(
    'source count draft and error survive unrelated mode source saves',
    (tester) async {
      await open(tester);
      await tester.enterText(key('navigation-max-sources'), '21');
      await tap(tester, 'navigation-max-sources-save');
      for (final id in [
        'navigation-all-sources',
        'navigation-source-check-a',
      ]) {
        await tap(tester, id);
        expect(
          tester
              .widget<TextField>(key('navigation-max-sources'))
              .controller!
              .text,
          '21',
        );
        expect(find.text('请输入 1–20 的整数'), findsOneWidget);
      }
      await tap(tester, 'navigation-mode');
      await tester.runAsync(() async {
        await tester.tap(find.text('手动找源').last);
        await tester.pumpAndSettle();
      });
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '21',
      );
      expect(find.text('请输入 1–20 的整数'), findsOneWidget);
      await tester.enterText(key('navigation-max-sources'), '12');
      await tap(tester, 'navigation-all-sources');
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '12',
      );
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(maxMatchedSources: 10),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '10',
      );
      expect(find.text('请输入 1–20 的整数'), findsNothing);
      await tester.enterText(key('navigation-max-sources'), '13');
      await tap(tester, 'navigation-mode');
      await tester.runAsync(() async {
        await tester.tap(find.text('直接搜索').last);
        await tester.pumpAndSettle();
      });
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '13',
      );
      blockSettingsWrite();
      await tap(tester, 'navigation-source-check-b');
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '13',
      );
    },
  );
  for (final fail in [false, true]) {
    testWidgets(
      'final review intentional Tab focus move survives slow save fail=$fail',
      (tester) async {
        await open(tester);
        if (fail) blockSettingsWrite();
        final icon = find.descendant(
          of: key('navigation-source-down-a'),
          matching: find.byType(Icon),
        );
        final original = Focus.of(tester.element(icon));
        original.requestFocus();
        await tester.pump();
        final release = Completer<void>();
        tester.widget<IconButton>(key('navigation-source-down-a')).onPressed!();
        await tester.pump();
        expect(find.text('正在保存…'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final intentional = FocusManager.instance.primaryFocus;
        expect(intentional, isNot(same(original)));
        expect(intentional?.context, isNotNull);
        release.complete();
        await tester.runAsync(() async {
          await release.future;
        });
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(intentional));
        expect(
          state.navigationPlaybackSources.first.site.key,
          fail ? 'a' : 'b',
        );
      },
    );
  }
  for (final brightness in Brightness.values) {
    testWidgets(
      'final review snackbar close icon contrasts with current surface ${brightness.name}',
      (tester) async {
        await open(tester, config: false);
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: SettingsPage(
                state: state,
                initialCategory: SettingsCategory.playback,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(key('settings-navigation-playback-open'));
        await tester.pumpAndSettle();
        blockSettingsWrite();
        await tap(tester, 'navigation-max-sources-preset-10');
        final snack = tester.widget<SnackBar>(find.byType(SnackBar));
        final scheme = Theme.of(tester.element(find.byType(SnackBar)))
            .colorScheme;
        expect(snack.closeIconColor, scheme.onSurface);
        final foreground = snack.closeIconColor!;
        final background = Theme.of(tester.element(find.byType(SnackBar)))
            .snackBarTheme
            .backgroundColor!;
        final a = foreground.computeLuminance();
        final b = background.computeLuminance();
        final ratio =
            (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
        expect(ratio, greaterThanOrEqualTo(4.5));
        // ignore: avoid_print
        print(
          'snackbar ${brightness.name}: $foreground on $background contrast=$ratio',
        );
      },
    );
  }
  for (final fail in [false, true]) {
    testWidgets(
      'review keyboard reorder focus survives pending and completion fail=$fail',
      (tester) async {
        await open(tester);
        if (fail) blockSettingsWrite();
        final button = key('navigation-source-down-a');
        final icon = find.descendant(of: button, matching: find.byType(Icon));
        Focus.of(tester.element(icon)).requestFocus();
        await tester.pump();
        expect(Focus.of(tester.element(icon)).hasFocus, isTrue);
        final release = Completer<void>();
        final operation = tester.widget<IconButton>(button).onPressed!;
        operation();
        await tester.pump();
        operation();
        await tester.pump();
        expect(find.text('正在保存…'), findsOneWidget);
        expect(Focus.of(tester.element(icon)).hasFocus, isTrue);
        release.complete();
        await tester.runAsync(() async {
          await release.future;
        });
        await tester.pumpAndSettle();
        expect(
          state.navigationPlaybackSources.first.site.key,
          fail ? 'a' : 'b',
        );
        final moved = find.descendant(
          of: key('navigation-source-down-a'),
          matching: find.byType(Icon),
        );
        expect(Focus.of(tester.element(moved)).hasFocus, isTrue);
        await tester.runAsync(() async {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
        });
        await tester.pumpAndSettle();
        expect(
          state.navigationPlaybackSelection.prioritySiteKeys,
          fail ? isEmpty : ['b', 'c', 'a', 'disabled'],
        );
        if (!fail) {
          await tester.runAsync(() async {
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pumpAndSettle();
          });
          await tester.pumpAndSettle();
          final fallback = find.descendant(
            of: key('navigation-source-up-a'),
            matching: find.byType(Icon),
          );
          expect(Focus.of(tester.element(fallback)).hasFocus, isTrue);
          expect(state.navigationPlaybackSelection.prioritySiteKeys.last, 'a');
        }
      },
    );
  }

  testWidgets(
    'settings omit timeout and priority wait and persist source quota',
    (tester) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            mode: NavigationPlaybackMode.sourceAware,
          ),
        ),
      );
      await open(tester);
      expect(key('navigation-wait'), findsNothing);
      expect(key('navigation-timeout'), findsNothing);
      expect(find.textContaining('匹配超时'), findsNothing);
      expect(find.text('应用超时'), findsNothing);
      expect(find.textContaining('等待排序靠前'), findsNothing);
      expect(
        navigationPlaybackSummary(state),
        '按源设置 · 全部来源 · 最多 3 个来源 · 完整度 ≥80%',
      );
      await tap(tester, 'navigation-max-sources-preset-10');
      expect(state.navigationPlaybackSettings.maxMatchedSources, 10);
      final root =
          jsonDecode(File(state.paths.settingsPath).readAsStringSync()) as Map;
      expect(root['ui']['navigationPlayback']['maxMatchedSources'], 10);
      expect(
        (root['ui']['navigationPlayback'] as Map).containsKey(
          'waitForHigherPriority',
        ),
        isFalse,
      );
    },
  );
  testWidgets(
    'mode options recommend discovery without migrating explicit choices',
    (tester) async {
      for (final mode in NavigationPlaybackMode.values) {
        await tester.runAsync(
          () => state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings.copyWith(mode: mode),
          ),
        );
        await open(tester);
        final dropdown = tester.widget<DropdownButton<NavigationPlaybackMode>>(
          find.byType(DropdownButton<NavigationPlaybackMode>),
        );
        expect(dropdown.value, mode);
        expect(dropdown.items!.map((item) => item.value), [
          NavigationPlaybackMode.autoPlay,
          NavigationPlaybackMode.legacy,
          NavigationPlaybackMode.search,
          NavigationPlaybackMode.sourceAware,
        ]);
        expect(dropdown.items!.map((item) => (item.child as Text).data), [
          '自动找源（推荐）',
          '手动找源',
          '直接搜索',
          '按源设置（兼容）',
        ]);
        expect(state.navigationPlaybackSettings.mode, mode);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    },
  );
  for (final brightness in Brightness.values) {
    testWidgets(
      'mode keyboard control remains accessible in short narrow ${brightness.name}',
      (tester) async {
        await tester.runAsync(
          () => state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings.copyWith(
              mode: NavigationPlaybackMode.sourceAware,
            ),
          ),
        );
        await open(tester, brightness: brightness);
        tester.view.physicalSize = const Size(480, 320);
        await tester.pumpAndSettle();
        final modeFocus = tester
            .widgetList<Focus>(
              find.descendant(
                of: key('navigation-mode'),
                matching: find.byType(Focus),
              ),
            )
            .firstWhere((focus) => focus.focusNode != null)
            .focusNode!;
        modeFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('自动找源（推荐）'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.runAsync(() async {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
        });
        await tester.pumpAndSettle();
        expect(
          state.navigationPlaybackSettings.mode,
          NavigationPlaybackMode.search,
        );
        expect(find.text('直接搜索').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('all four mechanisms persist exact modes', (tester) async {
    await open(tester);
    for (final mode in NavigationPlaybackMode.values) {
      await tap(tester, 'navigation-mode');
      await tester.runAsync(() async {
        await tester.tap(
          find.text(switch (mode) {
            NavigationPlaybackMode.legacy => '手动找源',
            NavigationPlaybackMode.sourceAware => '按源设置（兼容）',
            NavigationPlaybackMode.autoPlay => '自动找源（推荐）',
            NavigationPlaybackMode.search => '直接搜索',
          }).last,
        );
        await tester.pumpAndSettle();
      });
      await tester.pumpAndSettle();
      expect(state.navigationPlaybackSettings.mode, mode);
      final saved =
          jsonDecode(File(state.paths.settingsPath).readAsStringSync()) as Map;
      expect(saved['ui']['navigationPlayback']['mode'], mode.name);
      expect(
        find.text(switch (mode) {
          NavigationPlaybackMode.legacy => '打开详情后手动查找并选择来源，不主动搜索。',
          NavigationPlaybackMode.sourceAware =>
            '按站点属性处理：导航源按片名搜索，由你选择播放来源；普通播放源照常进入详情播放。',
          NavigationPlaybackMode.autoPlay => '打开详情后自动查找来源，找到线路逐条显示；点击播放或选集才播放。',
          NavigationPlaybackMode.search => '按片名打开搜索结果，由你选择来源；保留季度和集数。',
        }),
        findsOneWidget,
      );
    }
  });
  testWidgets(
    'source count validates inline and persists 1 through 20 with shortcuts',
    (tester) async {
      await open(tester);
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '3',
      );
      for (final invalid in ['', '0', '21', '1.5', 'abc']) {
        await tester.enterText(key('navigation-max-sources'), invalid);
        await tap(tester, 'navigation-max-sources-save');
        expect(find.text('请输入 1–20 的整数'), findsOneWidget);
        expect(state.navigationPlaybackSettings.maxMatchedSources, 3);
      }
      for (final valid in ['1', '20']) {
        await tester.enterText(key('navigation-max-sources'), valid);
        await tap(tester, 'navigation-max-sources-save');
        expect(
          state.navigationPlaybackSettings.maxMatchedSources,
          int.parse(valid),
        );
        expect(find.text('请输入 1–20 的整数'), findsNothing);
      }
      await tap(tester, 'navigation-max-sources-preset-5');
      expect(state.navigationPlaybackSettings.maxMatchedSources, 5);
    },
  );
  testWidgets(
    'quality validates threshold, persists false, and reloads independent controls',
    (tester) async {
      await open(tester);
      expect(key('navigation-prefer-complete'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(key('navigation-prefer-complete')).value,
        isTrue,
      );
      expect(
        tester
            .widget<TextField>(key('navigation-min-completeness'))
            .controller!
            .text,
        '80',
      );
      for (final invalid in ['', '0', '101', '80.5', 'abc']) {
        await tester.enterText(key('navigation-min-completeness'), invalid);
        await tap(tester, 'navigation-min-completeness-save');
        expect(find.text('请输入 1–100 的整数百分比'), findsOneWidget);
        expect(
          state.navigationPlaybackSettings.minEpisodeCompletenessPercent,
          80,
        );
      }
      for (final valid in ['1', '100', '90']) {
        await tester.enterText(key('navigation-min-completeness'), valid);
        await tap(tester, 'navigation-min-completeness-save');
        expect(
          state.navigationPlaybackSettings.minEpisodeCompletenessPercent,
          int.parse(valid),
        );
        expect(find.text('请输入 1–100 的整数百分比'), findsNothing);
      }
      await tap(tester, 'navigation-prefer-complete');
      expect(state.navigationPlaybackSettings.preferCompleteSources, isFalse);
      expect(
        tester.widget<TextField>(key('navigation-min-completeness')).enabled,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(key('navigation-min-completeness-save'))
            .onPressed,
        isNull,
      );
      expect(navigationPlaybackSummary(state), contains('集数完整度优先已关闭'));
      await tap(tester, 'navigation-max-sources-preset-5');
      final reloadLog = LogService();
      final reloaded = AppState(
        paths: state.paths,
        log: reloadLog,
        httpClient: navigationUiClient(),
      );
      await tester.runAsync(reloaded.bootstrap);
      expect(reloaded.navigationPlaybackSettings.maxMatchedSources, 5);
      expect(
        reloaded.navigationPlaybackSettings.preferCompleteSources,
        isFalse,
      );
      expect(
        reloaded.navigationPlaybackSettings.minEpisodeCompletenessPercent,
        90,
      );
      reloaded.dispose();
      await reloadLog.dispose();
      await tap(tester, 'navigation-prefer-complete');
      expect(
        tester.widget<TextField>(key('navigation-min-completeness')).enabled,
        isTrue,
      );
      expect(
        tester
            .widget<TextField>(key('navigation-min-completeness'))
            .controller!
            .text,
        '90',
      );
    },
  );

  testWidgets(
    'numeric drafts and errors survive complementary and ordinary preference saves',
    (tester) async {
      await open(tester);
      await tester.enterText(key('navigation-max-sources'), '21');
      await tap(tester, 'navigation-max-sources-save');
      await tester.enterText(key('navigation-min-completeness'), '101');
      await tap(tester, 'navigation-min-completeness-save');
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '21',
      );
      expect(find.text('请输入 1–20 的整数'), findsOneWidget);
      await tap(tester, 'navigation-max-sources-preset-5');
      expect(
        tester
            .widget<TextField>(key('navigation-min-completeness'))
            .controller!
            .text,
        '101',
      );
      expect(find.text('请输入 1–100 的整数百分比'), findsOneWidget);
      await tester.enterText(key('navigation-max-sources'), '7');
      await tester.enterText(key('navigation-min-completeness'), '90');
      await tap(tester, 'navigation-min-completeness-save');
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '7',
      );
      await tester.enterText(key('navigation-min-completeness'), '101');
      await tap(tester, 'navigation-min-completeness-save');
      await tap(tester, 'navigation-prefer-complete');
      await tap(tester, 'navigation-prefer-complete');
      await tester.runAsync(() => state.setSearchThread(4));
      await tester.pumpAndSettle();
      await tap(tester, 'navigation-source-down-a');
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '7',
      );
      expect(
        tester
            .widget<TextField>(key('navigation-min-completeness'))
            .controller!
            .text,
        '101',
      );
      expect(find.text('请输入 1–100 的整数百分比'), findsOneWidget);
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            minEpisodeCompletenessPercent: 75,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(key('navigation-min-completeness'))
            .controller!
            .text,
        '75',
      );
      expect(find.text('请输入 1–100 的整数百分比'), findsNothing);
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '7',
      );
    },
  );

  testWidgets(
    'failed quality writes restore accepted values and same-value retry succeeds',
    (tester) async {
      await open(tester);
      blockSettingsWrite();
      await tap(tester, 'navigation-prefer-complete');
      expect(state.navigationPlaybackSettings.preferCompleteSources, isTrue);
      expect(
        tester.widget<SwitchListTile>(key('navigation-prefer-complete')).value,
        isTrue,
      );
      await tester.enterText(key('navigation-min-completeness'), '90');
      await tap(tester, 'navigation-min-completeness-save');
      expect(
        state.navigationPlaybackSettings.minEpisodeCompletenessPercent,
        80,
      );
      expect(
        tester
            .widget<TextField>(key('navigation-min-completeness'))
            .controller!
            .text,
        '80',
      );
      expect(find.text('保存失败，已恢复上次保存的设置'), findsOneWidget);
      final blocked = Directory(state.paths.settingsPath);
      expect(blocked.path, startsWith(temp.path));
      blocked.deleteSync();
      await tester.enterText(key('navigation-min-completeness'), '90');
      await tap(tester, 'navigation-min-completeness-save');
      await tap(tester, 'navigation-prefer-complete');
      expect(
        state.navigationPlaybackSettings.minEpisodeCompletenessPercent,
        90,
      );
      expect(state.navigationPlaybackSettings.preferCompleteSources, isFalse);
    },
  );

  testWidgets(
    'quality copy explains distinct quotas, aired season baseline, and manual playback',
    (tester) async {
      await open(tester);
      expect(find.text('最多匹配来源'), findsOneWidget);
      expect(find.text('集数完整度优先'), findsOneWidget);
      expect(find.text('最低集数完整度'), findsOneWidget);
      expect(find.textContaining('独立站源'), findsOneWidget);
      expect(find.textContaining('达到上限即停止剩余搜索'), findsOneWidget);
      expect(find.textContaining('少集来源'), findsOneWidget);
      expect(find.textContaining('同一季度'), findsOneWidget);
      expect(find.textContaining('已播集数'), findsOneWidget);
      expect(find.textContaining('手动选择线路只播放该线路'), findsOneWidget);
    },
  );

  testWidgets(
    'custom empty scope stays empty and sources reflect disabled reason',
    (tester) async {
      await open(tester);
      await tap(tester, 'navigation-all-sources');
      expect(state.navigationPlaybackSelection.allSources, isFalse);
      expect(state.navigationPlaybackSelection.selectedSiteKeys, isEmpty);
      expect(find.textContaining('未选自动找源来源，本轮不会自动匹配'), findsOneWidget);
      expect(find.textContaining('来源不允许自动换源'), findsOneWidget);
      expect(
        tester
            .widget<Checkbox>(key('navigation-source-check-disabled'))
            .onChanged,
        isNull,
      );
      await tap(tester, 'navigation-source-check-a');
      expect(state.navigationPlaybackSelection.selectedSiteKeys, {'a'});
      await tap(tester, 'navigation-select-all');
      expect(
        state.navigationPlaybackSelection.selectedSiteKeys,
        containsAll(['a', 'b', 'c']),
      );
      await tap(tester, 'navigation-clear-selection');
      expect(state.navigationPlaybackSelection.selectedSiteKeys, isEmpty);
      expect(state.navigationPlaybackSelection.allSources, isFalse);
    },
  );
  testWidgets(
    'filter preserves hidden selection and order with explicit reorder disabled',
    (tester) async {
      await open(tester);
      await tap(tester, 'navigation-all-sources');
      await tap(tester, 'navigation-source-check-a');
      await tap(tester, 'navigation-source-down-a');
      final priority = state.navigationPlaybackSelection.prioritySiteKeys;
      await tester.enterText(key('navigation-source-filter'), '乙');
      await tester.pumpAndSettle();
      expect(key('navigation-source-row-a'), findsNothing);
      expect(key('navigation-source-row-b'), findsOneWidget);
      await tap(tester, 'navigation-source-check-b');
      expect(state.navigationPlaybackSelection.selectedSiteKeys, {'a', 'b'});
      expect(state.navigationPlaybackSelection.prioritySiteKeys, priority);
      expect(find.textContaining('筛选期间暂停排序'), findsOneWidget);
      expect(
        tester.widget<IconButton>(key('navigation-source-up-b')).onPressed,
        isNull,
      );
      await tester.enterText(key('navigation-source-filter'), '');
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(key('navigation-source-check-a')).value,
        isTrue,
      );
    },
  );
  testWidgets('up down and handle drag reorder independently of scope resets', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'navigation-all-sources');
    await tap(tester, 'navigation-source-check-a');
    await tap(tester, 'navigation-source-down-a');
    expect(state.navigationPlaybackSelection.prioritySiteKeys.take(2), [
      'b',
      'a',
    ]);
    await tap(tester, 'navigation-source-up-a');
    expect(state.navigationPlaybackSelection.prioritySiteKeys.first, 'a');
    final beforeNameDrag = state.navigationPlaybackSelection.prioritySiteKeys;
    await tester.drag(find.textContaining('1. 电影').first, const Offset(0, 110));
    await tester.pumpAndSettle();
    expect(state.navigationPlaybackSelection.prioritySiteKeys, beforeNameDrag);
    await tester.ensureVisible(key('navigation-source-drag-a'));
    final start = tester.getCenter(key('navigation-source-drag-a'));
    final end = tester.getCenter(key('navigation-source-drag-c'));
    await tester.runAsync(() async {
      final gesture = await tester.startGesture(start);
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await tester.pumpAndSettle();
    });
    await tester.pumpAndSettle();
    expect(
      state.navigationPlaybackSelection.prioritySiteKeys.first,
      isNot('a'),
    );
    expect(state.navigationPlaybackSelection.selectedSiteKeys, {'a'});
    final order = state.navigationPlaybackSelection.prioritySiteKeys;
    await tap(tester, 'navigation-restore-all');
    expect(state.navigationPlaybackSelection.allSources, isTrue);
    expect(state.navigationPlaybackSelection.prioritySiteKeys, order);
    await tap(tester, 'navigation-restore-order');
    expect(state.navigationPlaybackSelection.prioritySiteKeys, isEmpty);
    expect(state.navigationPlaybackSelection.selectedSiteKeys, {'a'});
    expect(state.navigationPlaybackSources.first.site.key, 'a');
  });
  testWidgets(
    'no configuration disables scope but permits global controls without default override',
    (tester) async {
      await open(tester, config: false);
      expect(find.textContaining('尚未加载点播配置'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(key('navigation-all-sources')).onChanged,
        isNull,
      );
      await tap(tester, 'navigation-max-sources-preset-10');
      expect(state.navigationPlaybackSettings.maxMatchedSources, 10);
      expect(state.navigationPlaybackSettings.byConfig, isEmpty);
    },
  );
  testWidgets(
    'scopes do not leak across configs and unavailable checkbox intent survives',
    (tester) async {
      await open(tester);
      final scope = state.navigationPlaybackScopeKey;
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.withConfig(
            scope,
            NavigationSourceSelection(
              allSources: false,
              selectedSiteKeys: {'a', 'disabled'},
              prioritySiteKeys: ['b', 'a'],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(key('navigation-source-check-disabled')).value,
        isTrue,
      );
      await tap(tester, 'navigation-source-check-c');
      expect(state.navigationPlaybackSelection.selectedSiteKeys, {
        'a',
        'c',
        'disabled',
      });
      final second = File('${temp.path}/second.json')
        ..writeAsStringSync(
          navigationUiFixture(name: '第二配置', extraSource: true),
        );
      await tester.runAsync(() => state.importConfig(second.path));
      await tester.pumpAndSettle();
      expect(state.navigationPlaybackScopeKey, isNot(scope));
      expect(state.navigationPlaybackSelection.allSources, isTrue);
      expect(state.navigationPlaybackSelection.includes('new'), isTrue);
      expect(
        state.navigationPlaybackSettings.forConfig(scope).selectedSiteKeys,
        {'a', 'c', 'disabled'},
      );
      await tap(tester, 'navigation-all-sources');
      expect(state.navigationPlaybackSelection.includes('new'), isFalse);
    },
  );
  testWidgets(
    'keyboard activates named priority controls without changing selection',
    (tester) async {
      await open(tester);
      final semantics = tester.ensureSemantics();
      expect(
        tester
            .getSemantics(key('navigation-source-down-a'))
            .getSemanticsData()
            .tooltip,
        contains('下移'),
      );
      final icon = find.descendant(
        of: key('navigation-source-down-a'),
        matching: find.byType(Icon),
      );
      Focus.of(tester.element(icon)).requestFocus();
      await tester.pump();
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
      });
      await tester.pumpAndSettle();
      expect(state.navigationPlaybackSelection.prioritySiteKeys.first, 'b');
      expect(state.navigationPlaybackSelection.allSources, isTrue);
      semantics.dispose();
    },
  );
  testWidgets(
    'narrow short windows keep all detail content scrollable without overflow',
    (tester) async {
      await open(tester);
      for (final size in [const Size(480, 700), const Size(480, 320)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.scrollUntilVisible(
          key('navigation-source-row-disabled'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          key('navigation-source-check-disabled').hitTestable(),
          findsOneWidget,
        );
      }
    },
  );
  testWidgets('source scope identifies actual imported record display name', (
    tester,
  ) async {
    await open(tester);
    await tester.runAsync(
      () => state.importConfig(navigationUiFixture(), displayName: '用户命名的配置'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('当前配置：用户命名的配置'), findsOneWidget);
  });
  testWidgets('failed mode and source saves retain accepted visible values', (
    tester,
  ) async {
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.sourceAware,
        ),
      ),
    );
    await open(tester);
    final path = state.paths.settingsPath;
    expect(path, startsWith(temp.path));
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
    Directory(path).createSync();
    await tap(tester, 'navigation-mode');
    await tester.runAsync(() async {
      await tester.tap(find.text('直接搜索').last);
      await tester.pumpAndSettle();
    });
    await tester.pumpAndSettle();
    expect(
      state.navigationPlaybackSettings.mode,
      NavigationPlaybackMode.sourceAware,
    );
    expect(find.text('直接搜索'), findsNothing);
    expect(find.text('按源设置（兼容）'), findsOneWidget);
    await tap(tester, 'navigation-all-sources');
    expect(state.navigationPlaybackSelection.allSources, isTrue);
    expect(
      tester.widget<SwitchListTile>(key('navigation-all-sources')).value,
      isTrue,
    );
    await tap(tester, 'navigation-source-down-a');
    expect(state.navigationPlaybackSources.first.site.key, 'a');
    expect(state.navigationPlaybackSelection.prioritySiteKeys, isEmpty);
  });
  testWidgets(
    'failed persistence reverts controls and reports error without fake success',
    (tester) async {
      await open(tester, config: false);
      final path = state.paths.settingsPath;
      expect(path, startsWith(temp.path));
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
      Directory(path).createSync();
      await tap(tester, 'navigation-max-sources-preset-10');
      expect(state.navigationPlaybackSettings.maxMatchedSources, 3);
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '3',
      );
      expect(find.text('保存失败，已恢复上次保存的设置'), findsOneWidget);
      await tester.enterText(key('navigation-max-sources'), '7');
      await tap(tester, 'navigation-max-sources-save');
      expect(
        tester
            .widget<TextField>(key('navigation-max-sources'))
            .controller!
            .text,
        '3',
      );
      expect(state.navigationPlaybackSettings.maxMatchedSources, 3);
    },
  );
}
