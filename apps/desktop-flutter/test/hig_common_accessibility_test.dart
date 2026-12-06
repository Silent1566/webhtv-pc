import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

const _captureKey = ValueKey('common-capture');
const _longLabel = '很长的站点分组名称用于验证范围控件在放大字体下不会挤压搜索输入框';
const _title = '没有找到匹配的搜索结果，请尝试其他关键词';
const _message =
    '当前分组包含多个内容来源，可以切换全部来源或修改关键词后重新搜索。'
    '放大字体时这些说明也应完整显示，不应被裁切或覆盖操作按钮。';
const _action = '切换全部来源';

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

Widget _empty({VoidCallback? onTap, bool long = true}) => EmptyState(
  title: long ? _title : '暂无结果',
  message: long ? _message : '请尝试其他关键词',
  action: TextButton(onPressed: onTap ?? () {}, child: const Text(_action)),
);

Future<void> _capture(WidgetTester tester, String name) async {
  final dir = Platform.environment['HIG_COMMON_EVIDENCE_DIR'];
  final phase = Platform.environment['HIG_COMMON_PHASE'];
  final only = Platform.environment['HIG_COMMON_CAPTURE_ONLY'];
  if (dir == null || phase == null || (only != null && only != name)) return;
  final image = (await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_captureKey),
    );
    return boundary.toImage();
  }))!;
  await tester.runAsync(() async {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await Directory(dir).create(recursive: true);
    final file = File('$dir/$name-$phase.png');
    expect(file.existsSync(), isFalse, reason: 'Do not overwrite evidence');
    await file.writeAsBytes(bytes.buffer.asUint8List());
  });
  image.dispose();
}

void _expectFullLabel(WidgetTester tester, String label) {
  final text = find.text(label);
  final paragraph = tester.renderObject<RenderParagraph>(text);
  expect(paragraph.didExceedMaxLines, isFalse);
  expect(
    paragraph.getBoxesForSelection(
      TextSelection(baseOffset: label.length - 1, extentOffset: label.length),
    ),
    isNotEmpty,
    reason: 'The final character is laid out, not ellipsized',
  );
  expect(tester.getSemantics(text).label, contains(label));
}

void main() {
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    expect(firstExisting(iconFontCandidates()), isNotNull);
    await loadFixtureFonts();
    await loadFixtureFonts(cjkFamily: 'Roboto');
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 1.5, 2.0]) {
      for (final selectable in [false, true]) {
        testWidgets(
          'long chip wraps ${brightness.name} $scale selectable=$selectable',
          (tester) async {
            var taps = 0;
            await _mount(
              tester,
              SizedBox(
                width: 260,
                child: Wrap(
                  children: [
                    TagChip(
                      label: _longLabel,
                      icon: Icons.folder_outlined,
                      selectable: selectable,
                      selected: selectable,
                      onTap: selectable ? () => taps++ : null,
                    ),
                  ],
                ),
              ),
              brightness: brightness,
              scale: scale,
            );
            expect(tester.takeException(), isNull);
            _expectFullLabel(tester, _longLabel);
            final labelRect = tester.getRect(find.text(_longLabel));
            final chipRect = tester.getRect(find.byType(TagChip));
            expect(labelRect.right, lessThanOrEqualTo(chipRect.right));
            expect(labelRect.bottom, lessThanOrEqualTo(chipRect.bottom));
            expect(labelRect.height, greaterThan(20 * scale));
            if (selectable) {
              final node = tester.getSemantics(find.text(_longLabel));
              expect(
                node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
                isTrue,
              );
              await tester.tap(find.text(_longLabel));
              expect(taps, 1);
            }
          },
        );
      }
      for (final height in [672.0, 160.0]) {
        testWidgets(
          'empty state scrolls ${brightness.name} $scale height=$height',
          (tester) async {
            var taps = 0;
            await _mount(
              tester,
              SizedBox(
                width: 320,
                height: height,
                child: _empty(onTap: () => taps++),
              ),
              brightness: brightness,
              scale: scale,
            );
            expect(tester.takeException(), isNull);
            _expectFullLabel(tester, _title);
            await tester.ensureVisible(find.text(_message));
            await tester.pumpAndSettle();
            _expectFullLabel(tester, _message);
            if (height == 160) {
              await tester.sendEventToBinding(
                PointerScrollEvent(
                  position: tester.getCenter(find.byType(EmptyState)),
                  scrollDelta: const Offset(0, 1000),
                ),
              );
              await tester.pumpAndSettle();
            }
            expect(find.text(_action).hitTestable(), findsOneWidget);
            final node = tester.getSemantics(find.text(_action));
            expect(node.label, contains(_action));
            expect(
              node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
              isTrue,
            );
            await tester.tap(find.text(_action));
            expect(taps, 1);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets('chips retain intrinsic width in unbounded horizontal parents', (
    tester,
  ) async {
    for (final selectable in [false, true]) {
      await _mount(
        tester,
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              TagChip(
                label: _longLabel,
                icon: Icons.folder_outlined,
                selectable: selectable,
              ),
            ],
          ),
        ),
        scale: 2,
      );
      expect(tester.takeException(), isNull);
      _expectFullLabel(tester, _longLabel);
      expect(tester.getSize(find.byType(TagChip)).width, greaterThan(592));
    }
  });

  testWidgets(
    'empty state composes inside an unbounded vertical scroll parent',
    (tester) async {
      var taps = 0;
      await _mount(
        tester,
        SizedBox(
          width: 320,
          height: 160,
          child: SingleChildScrollView(child: _empty(onTap: () => taps++)),
        ),
        scale: 2,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text(_action));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_action));
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty state supports unbounded width and height', (
    tester,
  ) async {
    await _mount(
      tester,
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SingleChildScrollView(child: _empty()),
      ),
      scale: 2,
    );
    expect(tester.takeException(), isNull);
  });

  for (final scenario in ['dark-2x', 'light-2x', 'dark-normal']) {
    testWidgets('capture $scenario', (tester) async {
      final normal = scenario == 'dark-normal';
      await _mount(
        tester,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagChip(
              label: normal ? '纪录片' : _longLabel,
              icon: Icons.folder_outlined,
            ),
            const SizedBox(height: 16),
            TagChip(
              label: normal ? '收藏分组' : _longLabel,
              icon: Icons.bookmark_outline,
              selectable: true,
              selected: true,
              onTap: () {},
            ),
            const SizedBox(height: 24),
            SizedBox(height: 240, child: _empty(long: !normal)),
          ],
        ),
        brightness: scenario == 'light-2x' ? Brightness.light : Brightness.dark,
        scale: normal ? 1 : 2,
      );
      final error = tester.takeException();
      await _capture(tester, scenario);
      expect(error, isNull);
    });
  }
}
