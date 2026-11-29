/// Dock capacity, destination ordering, and keyboard contract regression.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/theme.dart';

void main() {
  Future<void> pumpDock(
    WidgetTester tester,
    Size window, {
    ValueChanged<int>? onSelected,
    double textScale = 1,
    int updateCount = 0,
  }) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Stack(
            children: [
              const Positioned.fill(
                child: SizedBox(key: ValueKey('content-viewport')),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: kShellDockBottomGap,
                child: Center(
                  child: ShellDock(
                    selectedIndex: ShellSection.home.index,
                    onDestinationSelected: onSelected ?? (_) {},
                    updateCount: updateCount,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder item(int index) => find.byKey(ValueKey('shell-dock-item-$index'));

  test('首页排在第一位（selectedIndex 与 destinations 顺序强耦合）', () {
    expect(ShellSection.home.index, 0);
    expect(ShellSection.values.first, ShellSection.home);
  });

  testWidgets('最小窗口 1024×640 下全部八项可见且内容延伸到 Dock 后方', (tester) async {
    await pumpDock(tester, const Size(1024, 640));
    final dock = tester.getRect(find.byType(ShellDock));
    expect(dock.bottom, 640 - kShellDockBottomGap);
    expect(dock.center.dx, 512);
    expect(
      tester.getRect(find.byKey(const ValueKey('content-viewport'))).bottom,
      640,
    );
    for (var index = 0; index < ShellDock.labels.length; index++) {
      final target = tester.getRect(item(index));
      expect(target.left, greaterThanOrEqualTo(dock.left));
      expect(target.right, lessThanOrEqualTo(dock.right));
      expect(target.width, greaterThanOrEqualTo(48));
      expect(target.height, greaterThanOrEqualTo(48));
      expect(
        find
            .descendant(
              of: item(index),
              matching: find.text(ShellDock.labels[index]),
            )
            .hitTestable(),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗大字横向滚动后仍可激活最后一项', (tester) async {
    final selected = <int>[];
    await pumpDock(
      tester,
      const Size(480, 320),
      textScale: 1.8,
      onSelected: selected.add,
    );
    final dock = tester.getRect(find.byType(ShellDock));
    expect(
      tester.getRect(item(7)).right,
      greaterThan(dock.right),
      reason: '压力场景确实需要横向滚动，不能靠隐藏入口通过',
    );
    await tester.ensureVisible(item(7));
    await tester.pumpAndSettle();
    await tester.tap(item(7));
    expect(selected, [ShellSection.settings.index]);
    expect(tester.getRect(item(7)).right, lessThanOrEqualTo(dock.right));
    expect(tester.takeException(), isNull);
  });

  testWidgets('改名与新增都在位：首页 + 点播，当前目的地有公开选中语义', (tester) async {
    final semantics = tester.ensureSemantics();

    await pumpDock(tester, const Size(1280, 800));
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('点播'), findsOneWidget);
    expect(
      tester.widget<ShellDock>(find.byType(ShellDock)).selectedIndex,
      ShellSection.home.index,
    );
    expect(
      tester.getSemantics(item(0)),
      matchesSemantics(
        label: '首页',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
        isFocusable: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('Dock 只放看片链路 + 设置：顺序与 ShellSection 一一对应', (tester) async {
    await pumpDock(tester, const Size(1280, 800));
    expect(ShellSection.values.map((section) => section.name).toList(), [
      'home',
      'browse',
      'live',
      'search',
      'history',
      'favorites',
      'following',
      'settings',
    ]);
    const labels = ['首页', '点播', '直播', '搜索', '最近观看', '收藏', '追剧', '设置'];
    expect(ShellDock.labels, labels);
    final dock = find.byType(ShellDock);
    for (final (index, label) in labels.indexed) {
      expect(
        find.descendant(of: item(index), matching: find.text(label)),
        findsOneWidget,
      );
      if (index > 0) {
        expect(
          tester.getCenter(item(index)).dx,
          greaterThan(tester.getCenter(item(index - 1)).dx),
        );
      }
    }
    for (final gone in ['Spider', '日志', 'AI / 阅读器']) {
      expect(
        find.descendant(of: dock, matching: find.text(gone)),
        findsNothing,
        reason: '$gone 已收进设置，不得再占一个 Dock 入口',
      );
    }
    expect(find.byType(NavigationRail), findsNothing);
  });

  testWidgets('Dock 焦点方向键及 Enter Space 激活真实目的地', (tester) async {
    final selected = <int>[];
    await pumpDock(tester, const Size(1280, 800), onSelected: selected.add);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(selected, [1]);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(selected, [1, 2]);
    expect(tester.takeException(), isNull);
  });
}
