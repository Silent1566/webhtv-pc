@Tags(['native'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/companion/client.dart';
import 'package:webhtv_pc/services/companion/preferences.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'support/libmpv_guard.dart';
import 'support/player_page_harness.dart';

Future<void> _record(WidgetTester tester, String kind) async {
  final phase = Platform.environment['COMPANION_PROOF'];
  if (phase != 'before' && phase != 'after') return;
  final root = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(playerPageCaptureRootKey),
  );
  await tester.runAsync(() async {
    final image = await root.toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${Directory.systemTemp.path}/companion-$kind-$phase.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  testWidgets('右键 AI 陪看可直接打开影伴设置', (tester) async {
    await pumpPlayerPage(tester);
    await tester.tapAt(const Offset(300, 80), buttons: kSecondaryButton);
    await settlePlayerPage(tester);
    await tester.tap(find.text('AI 陪看'));
    await settlePlayerPage(tester);
    await tester.tap(find.text('影伴设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('跳过片段'), findsNothing);
    expect(find.byType(TextField), findsWidgets);
    expect(find.byTooltip('关闭影伴'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: libmpvUnavailableReason != null);
  testWidgets('播放画面右键 → AI 陪看 → 影伴陪看，无需先启动 AI 服务', (tester) async {
    await pumpPlayerPage(tester);
    await tester.tapAt(const Offset(300, 80), buttons: kSecondaryButton);
    await settlePlayerPage(tester);
    expect(find.text('跳过片段'), findsOneWidget);
    await _record(tester, 'context');
    await tester.tap(find.text('AI 陪看'));
    await settlePlayerPage(tester);
    expect(find.text('影伴设置'), findsOneWidget);
    expect(find.text('本机只读 MCP'), findsOneWidget);
    await _record(tester, 'flyout');
    await tester.tap(find.text('影伴陪看'));
    await settlePlayerPage(tester);
    expect(find.text('跳过片段'), findsNothing);
    expect(find.byTooltip('关闭影伴'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: libmpvUnavailableReason != null);
  testWidgets('本机 MCP 独立于聊天，须显式开启且关闭后隐藏接入信息', (tester) async {
    await pumpPlayerPage(tester);
    await tester.tapAt(const Offset(300, 80), buttons: kSecondaryButton);
    await settlePlayerPage(tester);
    await tester.tap(find.text('AI 陪看'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('本机只读 MCP'), findsOneWidget);
    await tester.tap(find.text('本机只读 MCP'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('获取角色'), findsNothing);
    expect(find.text('开启只读共享'), findsOneWidget);
    expect(find.textContaining('http://127.0.0.1:'), findsNothing);
    await _record(tester, 'mcp');
    await tester.tap(find.text('开启只读共享'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(find.text('关闭只读共享'), findsOneWidget);
    expect(find.byTooltip('显示令牌'), findsOneWidget);
    expect(find.textContaining('http://127.0.0.1:'), findsOneWidget);
    await tester.tap(find.byTooltip('显示令牌'));
    await tester.pump();
    expect(find.byTooltip('隐藏令牌'), findsOneWidget);
    await tester.tap(find.text('关闭只读共享'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(find.byTooltip('隐藏令牌'), findsNothing);
    expect(find.text('开启只读共享'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: libmpvUnavailableReason != null);
  testWidgets('影伴输入保留真实编辑键且隔离播放器快捷键', (tester) async {
    await pumpPlayerPage(tester);
    final state = tester.state<State<PlayerPage>>(find.byType(PlayerPage));
    await tester.tap(find.byTooltip('AI 陪看 / 推荐 / 广告规则'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('影伴陪看'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final field = find.byType(TextField).first;
    await tester.tap(field);
    tester.testTextInput.enterText('剧情ABC');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text, '剧情AB');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);

    final controller = debugPlayerController(state);
    final volume = controller.volume;
    expect(volume, greaterThanOrEqualTo(5));
    tester.testTextInput.enterText('保留');
    await tester.pump();
    final spaceHandledWhileEditing = await tester.sendKeyDownEvent(
      LogicalKeyboardKey.space,
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    expect(spaceHandledWhileEditing, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(controller.volume, volume);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byTooltip('关闭影伴'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player');
    final spaceHandledAfterClose = await tester.sendKeyDownEvent(
      LogicalKeyboardKey.space,
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    expect(spaceHandledAfterClose, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(controller.volume, volume - 5);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: libmpvUnavailableReason != null);

  testWidgets('播放器内显式进入影伴，展示分享范围，关闭返回播放器', (tester) async {
    // This singleton is shared across widget tests, unlike the harness files.
    final preferences = CompanionPreferences.instance;
    final previousAddress = preferences.address;
    addTearDown(() => preferences.updateAddress(previousAddress));
    preferences.updateAddress(CompanionClient.defaultAddress);

    await pumpPlayerPage(tester);
    final state = tester.state<State<PlayerPage>>(find.byType(PlayerPage));
    expect(debugCompanionPlaybackSnapshot(state), isNull);
    await tester.tap(find.byTooltip('AI 陪看 / 推荐 / 广告规则'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('当前影片推荐'), findsOneWidget);
    await _record(tester, 'menu');
    expect(find.text('影伴陪看'), findsOneWidget);
    await tester.tap(find.text('影伴陪看'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('获取角色'), findsOneWidget);
    expect(find.textContaining('120 秒'), findsOneWidget);
    expect(find.textContaining('视频关键帧'), findsOneWidget);
    final addressField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == '影伴地址（仅数字环回）',
    );
    expect(addressField, findsOneWidget);
    expect(
      tester.widget<TextField>(addressField).controller!.text,
      'http://127.0.0.1:8765',
    );
    expect(
      tester
          .widgetList<TextField>(find.byType(TextField))
          .where((f) => f.obscureText),
      hasLength(1),
    );
    await _record(tester, 'panel');
    await tester.tap(find.byTooltip('关闭影伴'));
    await tester.pump();
    expect(find.text('获取角色'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: libmpvUnavailableReason != null);
}
