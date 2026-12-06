import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/settings_layout.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

const _captureKey = ValueKey('settings-capture');
const _rowKey = ValueKey('settings-navigation');
const _dropdownKey = ValueKey('settings-choice');

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  Brightness brightness = Brightness.dark,
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(640, 720);
  addTearDown(tester.view.reset);
  final theme = buildAppTheme(brightness);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
      ),
      builder: (context, child) => RepaintBoundary(
        key: _captureKey,
        child: MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
      home: Scaffold(
        backgroundColor: theme.colorScheme.surface,
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Align(alignment: Alignment.topLeft, child: child),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _row({VoidCallback? onTap}) => SettingsNavRow(
  key: _rowKey,
  icon: Icons.play_circle_outline,
  title: '播放设置',
  subtitle: '调整播放速度和字幕',
  onTap: onTap ?? () {},
);

Widget _dropdown({
  String value = 'normal',
  ValueChanged<String?>? onChanged,
  bool enabled = true,
  bool expanded = true,
  String normalLabel = '标准速度',
}) => SettingsDropdown<String>(
  key: enabled ? _dropdownKey : const ValueKey('disabled-choice'),
  value: value,
  isExpanded: expanded,
  onChanged: enabled ? onChanged ?? (_) {} : null,
  items: [
    DropdownMenuItem(value: 'normal', child: Text(normalLabel)),
    const DropdownMenuItem(
      value: 'unavailable',
      enabled: false,
      child: Text('不可用速度'),
    ),
    const DropdownMenuItem(value: 'fast', child: Text('快速播放')),
  ],
);

Finder get _trigger => find
    .descendant(of: find.byKey(_dropdownKey), matching: find.byType(TextButton))
    .first;

Future<ui.Image> _image(WidgetTester tester) async => tester
    .runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_captureKey),
      );
      return boundary.toImage();
    })
    .then((image) => image!);

Future<void> _capture(WidgetTester tester, String name) async {
  final dir = Platform.environment['HIG_SETTINGS_EVIDENCE_DIR'];
  final phase = Platform.environment['HIG_SETTINGS_PHASE'];
  if (dir == null || phase == null) return;
  final only = Platform.environment['HIG_SETTINGS_CAPTURE_ONLY'];
  final skip = Platform.environment['HIG_SETTINGS_CAPTURE_SKIP'];
  if ((only != null && name != only) || name == skip) return;
  expectFontsAvailableOrSkip();
  expect(firstExisting(iconFontCandidates()), isNotNull);
  expect(tester.takeException(), isNull);
  final image = await _image(tester);
  await tester.runAsync(() async {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await Directory(dir).create(recursive: true);
    final file = File('$dir/$name-$phase.png');
    expect(file.existsSync(), isFalse, reason: 'Do not overwrite evidence');
    await file.writeAsBytes(bytes.buffer.asUint8List());
  });
  image.dispose();
}

void main() {
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    await loadFixtureFonts();
    await loadFixtureFonts(cjkFamily: 'Roboto');
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
  });

  testWidgets('navigation row exposes one named button and semantic action', (
    tester,
  ) async {
    var calls = 0;
    await _mount(tester, _row(onTap: () => calls++));
    final node = tester.getSemantics(find.bySemanticsLabel('播放设置\n调整播放速度和字幕'));
    expect(node.label, '播放设置\n调整播放速度和字幕');
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
    node.owner!.performAction(node.id, ui.SemanticsAction.tap);
    await tester.pump();
    expect(calls, 1);
  });

  testWidgets(
    'navigation row keyboard focus is visible and Enter activates once',
    (tester) async {
      var calls = 0;
      await _mount(tester, _row(onTap: () => calls++));
      final before = await _image(tester);
      final beforeBytes = await tester.runAsync(() => before.toByteData());
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final after = await _image(tester);
      final afterBytes = await tester.runAsync(() => after.toByteData());
      expect(
        afterBytes!.buffer.asUint8List(),
        isNot(orderedEquals(beforeBytes!.buffer.asUint8List())),
      );
      before.dispose();
      after.dispose();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(calls, 1);
    },
  );

  testWidgets('dropdown announces value, collapsed and expanded state', (
    tester,
  ) async {
    await _mount(tester, _dropdown());
    var node = tester.getSemantics(_trigger);
    expect(node.label, '标准速度');
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.flagsCollection.isExpanded != ui.Tristate.none, isTrue);
    expect(node.flagsCollection.isExpanded, ui.Tristate.isFalse);
    await tester.tap(_trigger);
    await tester.pumpAndSettle();
    node = tester.getSemantics(_trigger);
    expect(node.flagsCollection.isExpanded, ui.Tristate.isTrue);
  });

  testWidgets('dropdown menu exposes selected and disabled options', (
    tester,
  ) async {
    await _mount(tester, _dropdown());
    await tester.tap(_trigger);
    await tester.pumpAndSettle();
    final selected = tester.getSemantics(
      find.descendant(
        of: find.widgetWithText(MenuItemButton, '标准速度'),
        matching: find.byType(TextButton),
      ),
    );
    final disabled = tester.getSemantics(
      find.descendant(
        of: find.widgetWithText(MenuItemButton, '不可用速度'),
        matching: find.byType(TextButton),
      ),
    );
    expect(
      selected.getSemanticsData().flagsCollection.isSelected ==
          ui.Tristate.isTrue,
      isTrue,
    );
    expect(
      disabled.getSemanticsData().flagsCollection.isEnabled != ui.Tristate.none,
      isTrue,
    );
    expect(
      disabled.getSemanticsData().flagsCollection.isEnabled ==
          ui.Tristate.isTrue,
      isFalse,
    );
  });

  testWidgets('disabled dropdown exposes its value but cannot open', (
    tester,
  ) async {
    await _mount(tester, _dropdown(enabled: false));
    final trigger = find.byType(TextButton);
    final node = tester.getSemantics(trigger);
    expect(node.label, '标准速度');
    expect(node.flagsCollection.isEnabled != ui.Tristate.none, isTrue);
    expect(node.flagsCollection.isEnabled == ui.Tristate.isTrue, isFalse);
    expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isFalse);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(find.byType(MenuItemButton), findsNothing);
  });

  for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
    testWidgets(
      'dropdown ${key.keyLabel} opens, arrows skip disabled, activation returns focus',
      (tester) async {
        String? changed;
        await _mount(tester, _dropdown(onChanged: (value) => changed = value));
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
        expect(find.byType(MenuItemButton), findsNWidgets(3));
        expect(
          tester
              .widget<MenuItemButton>(
                find.widgetWithText(MenuItemButton, '标准速度'),
              )
              .focusNode!
              .hasFocus,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<MenuItemButton>(
                find.widgetWithText(MenuItemButton, '快速播放'),
              )
              .focusNode!
              .hasFocus,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<MenuItemButton>(
                find.widgetWithText(MenuItemButton, '标准速度'),
              )
              .focusNode!
              .hasFocus,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(changed, 'fast');
        expect(find.byType(MenuItemButton), findsNothing);
        expect(tester.widget<TextButton>(_trigger).focusNode!.hasFocus, isTrue);
      },
    );
  }

  testWidgets(
    'Escape cancels without changing value and restores trigger focus',
    (tester) async {
      var calls = 0;
      await _mount(tester, _dropdown(onChanged: (_) => calls++));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(find.byType(MenuItemButton), findsNothing);
      expect(tester.widget<TextButton>(_trigger).focusNode!.hasFocus, isTrue);
    },
  );

  for (final expanded in [false, true]) {
    testWidgets(
      'long dropdown labels fit 640 window at scale 2 expanded=$expanded',
      (tester) async {
        await _mount(
          tester,
          _dropdown(expanded: expanded, normalLabel: '使用系统默认播放速度并保留每个视频的独立设置'),
          scale: 2,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(_trigger);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final option = find.widgetWithText(
          MenuItemButton,
          '使用系统默认播放速度并保留每个视频的独立设置',
        );
        final rect = tester.getRect(option);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(640));
      },
    );
  }

  for (final menu in [false, true]) {
    testWidgets('capture edge ${menu ? 'menu' : 'trigger'}', (tester) async {
      const label = '使用系统默认播放速度并保留每个视频的独立设置';
      final items = [
        const DropdownMenuItem(value: 'normal', child: Text(label)),
      ];
      await _mount(
        tester,
        SettingsDropdown<String>(
          key: _dropdownKey,
          value: 'normal',
          items: items,
          isExpanded: menu,
          onChanged: (_) {},
        ),
        scale: 2,
      );
      expect(tester.takeException(), isNull);
      if (menu) {
        await tester.tap(_trigger);
        await tester.pumpAndSettle();
        final right = tester.getRect(find.byType(MenuItemButton)).right;
        expect(right, lessThanOrEqualTo(640));
      }
      await _capture(tester, 'dark-edge-${menu ? 'menu' : 'trigger'}-scale2');
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('capture settings ${brightness.name}', (tester) async {
      Widget scene() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('设置'),
          const SizedBox(height: 24),
          _row(),
          const SizedBox(height: 24),
          const Text('播放速度'),
          _dropdown(),
          const SizedBox(height: 24),
          const Text('不可用选项仍保留当前值'),
          _dropdown(enabled: false),
        ],
      );
      await _mount(tester, scene(), brightness: brightness);
      await _capture(tester, '${brightness.name}-normal-scale1');
      await _mount(tester, scene(), brightness: brightness, scale: 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await _capture(tester, '${brightness.name}-focus-scale2');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await _capture(tester, '${brightness.name}-menu-scale2');
      expect(tester.takeException(), isNull);
    });
  }
}
