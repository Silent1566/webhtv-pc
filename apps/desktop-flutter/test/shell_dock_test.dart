import 'dart:io';
import 'dart:ui' as ui;

import 'support/test_fonts.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/glass_surface.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/theme.dart';

const _labels = ['首页', '点播', '直播', '搜索', '最近观看', '收藏', '追剧', '设置'];

Finder _item(int index) => find.byKey(ValueKey('shell-dock-item-$index'));
Finder _icon(int index) =>
    find.descendant(of: _item(index), matching: find.byType(Icon)).first;
Rect _paintedRect(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

Future<void> _pumpDock(
  WidgetTester tester, {
  int selectedIndex = 0,
  int updateCount = 0,
  double width = 900,
  double textScale = 1,
  bool disableAnimations = false,
  bool accessibleNavigation = false,
  Brightness brightness = Brightness.dark,
  ValueChanged<int>? onSelected,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 600),
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
          accessibleNavigation: accessibleNavigation,
        ),
        child: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: width,
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: RepaintBoundary(
                  key: const ValueKey('dock-capture'),
                  child: ShellDock(
                    selectedIndex: selectedIndex,
                    updateCount: updateCount,
                    onDestinationSelected: onSelected ?? (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await loadFixtureFonts();
    final cjk = firstExisting(cjkFontCandidates());
    if (cjk == null) return;
    final bytes = ByteData.sublistView(await cjk.readAsBytes());
    for (final family in ['Roboto', 'Microsoft YaHei UI', 'Noto Sans CJK SC']) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
  });

  testWidgets('render task-specific dock evidence with real font glyphs', (
    tester,
  ) async {
    final output = Platform.environment['ATRIUM_DOCK_EVIDENCE'];
    if (output == null) return;
    expectFontsAvailableOrSkip();
    Future<void> capture(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('dock-capture')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          await File('$output/$name.png')
              .writeAsBytes(bytes.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    }

    await _pumpDock(tester, selectedIndex: 6, updateCount: 12);
    await capture('dock-dark');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(_item(3)));
    await tester.pumpAndSettle();
    await capture('dock-dark-hover');
    await mouse.moveTo(Offset.zero);
    await _pumpDock(
      tester,
      selectedIndex: 6,
      updateCount: 12,
      brightness: Brightness.light,
    );
    await capture('dock-light');
    await _pumpDock(
      tester,
      width: 300,
      textScale: 2,
      selectedIndex: 6,
      updateCount: 12,
    );
    await tester.ensureVisible(_item(6));
    await tester.pumpAndSettle();
    await capture('dock-compact-text2');
  }, skip: Platform.environment['ATRIUM_DOCK_EVIDENCE'] == null);

  testWidgets('surface plus bottom gap fits scroll tail clearance', (
    tester,
  ) async {
    await _pumpDock(tester);
    final height = tester
        .getSize(find.byKey(const ValueKey('shell-dock')))
        .height;
    expect(
      height + kShellDockBottomGap,
      lessThanOrEqualTo(kShellDockContentClearance),
    );
  });

  testWidgets('compact keyboard traversal reveals all eight destinations', (
    tester,
  ) async {
    final selected = <int>[];
    await _pumpDock(tester, width: 300, textScale: 2, onSelected: selected.add);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    for (var index = 0; index < 8; index++) {
      await tester.pumpAndSettle();
      expect(_item(index).hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    expect(selected, List.generate(8, (i) => i));
    await tester.pumpAndSettle();
    expect(_item(0).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('eight persistent labels are ordered real 48px targets', (
    tester,
  ) async {
    await _pumpDock(tester);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    double previousRight = 0;
    for (var i = 0; i < _labels.length; i++) {
      expect(
        find.descendant(of: _item(i), matching: find.text(_labels[i])),
        findsOneWidget,
      );
      final rect = tester.getRect(_item(i));
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(rect.left, greaterThanOrEqualTo(previousRight));
      expect(_item(i).hitTestable(), findsOneWidget);
      previousRight = rect.right;
    }
  });

  testWidgets('buttons announce current state and actual update count', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pumpDock(tester, selectedIndex: 6, updateCount: 12);
    for (var i = 0; i < _labels.length; i++) {
      final node = tester.getSemantics(_item(i));
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isEnabled, ui.Tristate.isTrue);
      expect(
        node.flagsCollection.isSelected,
        i == 6 ? ui.Tristate.isTrue : ui.Tristate.isFalse,
      );
      expect(node.label, contains(_labels[i]));
    }
    expect(tester.getSemantics(_item(6)).label, contains('12'));
    expect(
      find.descendant(of: _item(6), matching: find.text('12')),
      findsOneWidget,
    );
    await _pumpDock(tester, updateCount: 0);
    expect(find.text('0'), findsNothing);
    semantics.dispose();
  });

  testWidgets('each pointer target calls its destination', (tester) async {
    final selected = <int>[];
    await _pumpDock(tester, onSelected: selected.add);
    for (var i = 0; i < _labels.length; i++) {
      await tester.tap(_item(i));
      await tester.pumpAndSettle();
    }
    expect(selected, List.generate(8, (i) => i));
  });

  testWidgets('Tab arrows Enter and Space operate real buttons', (
    tester,
  ) async {
    final selected = <int>[];
    await _pumpDock(tester, onSelected: selected.add);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(selected, [0, 1, 2, 7, 0]);
  });

  testWidgets('actual hover changes only icon paint, never targets or labels', (
    tester,
  ) async {
    await _pumpDock(tester);
    final before = List.generate(8, (i) => tester.getRect(_item(i)));
    final labels = List.generate(
      8,
      (i) => tester.getRect(find.text(_labels[i])),
    );
    final icons = List.generate(8, (i) => _paintedRect(tester, _icon(i)));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(before[3].center);
    await tester.pumpAndSettle();
    final hovered = _paintedRect(tester, _icon(3));
    expect(hovered.width, closeTo(icons[3].width * 1.15, .01));
    expect(hovered.center.dy, closeTo(icons[3].center.dy - 3, .01));
    for (var i = 0; i < 8; i++) {
      expect(tester.getRect(_item(i)), before[i]);
      expect(tester.getRect(find.text(_labels[i])), labels[i]);
      if (i != 3) expect(_paintedRect(tester, _icon(i)), icons[i]);
    }
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(_paintedRect(tester, _icon(3)), icons[3]);
  });

  testWidgets(
    'keyboard focus lifts only focused icon with stable target bounds',
    (tester) async {
      await _pumpDock(tester);
      final target = tester.getRect(_item(0));
      final icon = _paintedRect(tester, _icon(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final focused = _paintedRect(tester, _icon(0));
      expect(focused.width, closeTo(icon.width * 1.15, .01));
      expect(focused.center.dy, closeTo(icon.center.dy - 3, .01));
      expect(tester.getRect(_item(0)), target);
    },
  );

  for (final accessible in [false, true]) {
    testWidgets(
      'reduced motion removes hover and focus movement ($accessible)',
      (tester) async {
        await _pumpDock(
          tester,
          disableAnimations: !accessible,
          accessibleNavigation: accessible,
        );
        final icon = _paintedRect(tester, _icon(0));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(_item(0)));
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(_paintedRect(tester, _icon(0)), icon);
      },
    );
  }

  testWidgets('large-text update badge stays inside dock clipping bounds', (
    tester,
  ) async {
    await _pumpDock(
      tester,
      width: 300,
      textScale: 2,
      selectedIndex: 6,
      updateCount: 12,
    );
    await tester.ensureVisible(_item(6));
    await tester.pumpAndSettle();
    final surface = tester.getRect(find.byKey(const ValueKey('shell-dock')));
    final count = _paintedRect(tester, find.text('12'));
    expect(count.top, greaterThanOrEqualTo(surface.top + 4));
    expect(count.bottom, lessThanOrEqualTo(surface.bottom - 4));
  });

  testWidgets('compact large text scrolls to every untruncated destination', (
    tester,
  ) async {
    final selected = <int>[];
    await _pumpDock(tester, width: 300, textScale: 2, onSelected: selected.add);
    expect(tester.takeException(), isNull);
    final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar));
    expect(scrollbar.thumbVisibility, isTrue);
    for (var i = 0; i < 8; i++) {
      await tester.ensureVisible(_item(i));
      await tester.pumpAndSettle();
      expect(_item(i).hitTestable(), findsOneWidget);
      final text = tester.widget<Text>(find.text(_labels[i]));
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      await tester.tap(_item(i));
    }
    expect(selected, List.generate(8, (i) => i));
    expect(
      tester.getSize(find.byKey(const ValueKey('shell-dock'))).height,
      lessThanOrEqualTo(80),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('one bounded borderless material owns the only backdrop filter', (
    tester,
  ) async {
    await _pumpDock(tester);
    expect(find.byType(GlassSurface), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);
    final glass = tester.widget<GlassSurface>(find.byType(GlassSurface));
    expect(glass.radius, 28);
    expect(glass.rimAlpha, 0);
    expect(glass.rimWash, 0);
    expect(glass.sheenAlpha, 0);
    final materials = tester.widgetList<Material>(
      find.descendant(
        of: find.byKey(const ValueKey('shell-dock')),
        matching: find.byType(Material),
      ),
    );
    expect(materials, isNotEmpty);
    expect(materials.every((m) => m.elevation == 0), isTrue);
  });
}
