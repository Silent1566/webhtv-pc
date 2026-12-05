/// 去广告分类的控件、规则来源与偏好写入回归。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/ad_rule_library.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

void main() {
  late Directory temp;
  late AppState state;
  late UiPreferencesStore preferences;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('webhtv-ad-block-page');
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(temp.path, 'config'),
        'data': p.join(temp.path, 'data'),
        'cache': p.join(temp.path, 'cache'),
        'state': p.join(temp.path, 'logs'),
      },
    );
    state = AppState(paths: paths, log: LogService());
    preferences = UiPreferencesStore(path: paths.settingsPath);
    await preferences.load();
    state.attachUiPreferences(preferences);
  });

  tearDown(() async {
    state.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: ListenableBuilder(
          listenable: state,
          builder: (context, child) => Scaffold(
            body: SettingsPage(
              state: state,
              initialCategory: SettingsCategory.adBlock,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('分类集中展示：总开关、启发式、规则库与统计', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(const ValueKey('ad-block-enabled')), findsOneWidget);
    expect(find.byKey(const ValueKey('ad-block-heuristic')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ad-block-rule-library-open')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('ad-block-stats-open')), findsOneWidget);
    // 启发式默认关闭：副标题必须把「默认关闭 + 会误删」写出来。
    expect(find.textContaining('默认关闭'), findsOneWidget);
  });

  testWidgets('配置规则为空仍显示本地规则；规则开关落盘，不更改启发式开关', (tester) async {
    expect(
      state.adRuleLibrary.add(
        AdRuleEntry(
          id: 'local-rule',
          name: '本地规则',
          ads: const ['ads.example.com'],
          createdAt: 123,
        ),
      ),
      isTrue,
    );
    expect(
      await tester.runAsync(() => state.setAdBlockHeuristicEnabled(true)),
      isTrue,
    );
    await pumpPage(tester);
    expect(find.text('当前配置：0 个广告主机 · 0 条 HLS 规则'), findsOneWidget);
    expect(find.text('1 组规则 · 1 组启用'), findsOneWidget);
    final master = find.byKey(const ValueKey('ad-block-enabled'));
    expect(tester.widget<SwitchListTile>(master).value, isTrue);

    await tester.tap(master);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();

    final reloaded = UiPreferencesStore(path: preferences.path);
    await tester.runAsync(reloaded.load);
    expect(reloaded.adBlockEnabled, isFalse);
    expect(reloaded.adBlockHeuristicEnabled, isTrue);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('ad-block-heuristic')),
          )
          .value,
      isTrue,
    );
    expect(find.text('配置与本地规则已停用，不影响启发式开关'), findsOneWidget);
    expect(state.adBlockEnabled, isFalse);
    expect(tester.widget<SwitchListTile>(master).value, isFalse);
    expect(state.adRuleLibrary.entries.single.enabled, isTrue);
    expect(find.text('1 组规则 · 1 组启用'), findsOneWidget);
  });

  testWidgets('启发式开关默认关，打开后写顶层 adBlock.heuristic', (tester) async {
    await pumpPage(tester);
    expect(state.adBlockHeuristicEnabled, isFalse);
    expect(preferences.adBlockHeuristicEnabled, isFalse);

    await tester.tap(find.byKey(const ValueKey('ad-block-heuristic')));
    await tester.pumpAndSettle();
    // 偏好写入走真实事件循环，与 phase9 偏好测试同一处理方式。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    expect(state.adBlockHeuristicEnabled, isTrue);
    final raw = File(preferences.path).readAsStringSync();
    expect(raw.contains('"heuristic"'), isTrue);
    expect(raw.contains('"heuristic": true'), isTrue);
  });

  testWidgets('去广告分类在同一页面即时回显启发式开关', (tester) async {
    await pumpPage(tester);
    SwitchListTile heuristic() => tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('ad-block-heuristic')),
    );
    expect(heuristic().value, isFalse, reason: '前置：默认关闭');

    await tester.tap(find.byKey(const ValueKey('ad-block-heuristic')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();

    expect(state.adBlockHeuristicEnabled, isTrue, reason: '状态必须真的改了');
    expect(heuristic().value, isTrue, reason: '分类容器应在 AppState 通知时重建开关');

    // 再关回去：两个方向都要能回显。
    await tester.tap(find.byKey(const ValueKey('ad-block-heuristic')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(heuristic().value, isFalse);
  });
}
