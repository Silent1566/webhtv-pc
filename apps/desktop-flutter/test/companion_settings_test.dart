import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

void main() {
  late Directory temp;
  late AppState state;
  final captureKey = GlobalKey();
  final phase = Platform.environment['COMPANION_SETTINGS_CAPTURE'];
  setUpAll(() async {
    await loadFixtureFonts();
    await loadFixtureFonts(cjkFamily: 'Roboto');
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
  });
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('companion-settings-');
    state = AppState(paths: AppPaths.resolve(overrides: {
      'config': '${temp.path}/config',
      'data': '${temp.path}/data',
      'cache': '${temp.path}/cache',
      'state': '${temp.path}/state',
    }), log: LogService());
    await state.bootstrap();
  });
  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  Future<void> capture(WidgetTester tester, String name) async {
    if (phase != 'before' && phase != 'after') return;
    expectFontsAvailableOrSkip();
    await tester.runAsync(() async {
      final root = tester.renderObject<RenderRepaintBoundary>(find.byKey(captureKey));
      final image = await root.toImage();
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('${Directory.systemTemp.path}/companion-$name-$phase.png').writeAsBytes(data.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Future<void> openSettings(WidgetTester tester, {bool record = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(Brightness.dark);
    await tester.pumpWidget(MaterialApp(
      theme: theme.copyWith(textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK')),
      builder: (context, child) => RepaintBoundary(key: captureKey, child: child!),
      home: Scaffold(body: SettingsPage(state: state)),
    ));
    await tester.pumpAndSettle();
    if (record) await capture(tester, 'settings');
    expect(state.aiReady, isFalse);
    final entry = find.text('影伴陪看').hitTestable();
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  testWidgets('打开默认设置就能点击影伴陪看，不用播放或配置全局 AI', (tester) async {
    await openSettings(tester, record: true);
    expect(find.text('本机连接'), findsOneWidget);
    expect(find.text('http://127.0.0.1:8765'), findsOneWidget);
    expect(find.textContaining('本次令牌'), findsOneWidget);
    expect(find.text('测试连接并获取角色').hitTestable(), findsOneWidget);
    expect(find.textContaining('默认角色'), findsWidgets);
    expect(find.textContaining('右键 → AI 陪看 → 本机只读 MCP'), findsOneWidget);
    expect(find.text('开始陪看'), findsNothing);
    await capture(tester, 'settings-detail');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
