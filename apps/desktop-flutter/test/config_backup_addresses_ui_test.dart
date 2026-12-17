/// 配置备用地址的界面契约：导入区输入、编辑弹窗回填/保存、桥接只读、列表展示。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/config_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';
import 'support/widget_settle.dart';

void main() {
  late Directory tempDir;
  late AppState state;
  final capturePhase = Platform.environment['CONFIG_IMPORT_CAPTURE_PHASE'];

  setUpAll(() async {
    if (capturePhase != null) {
      await loadFixtureFonts();
      await loadFixtureFonts(cjkFamily: 'Roboto');
      await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
    }
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('webhtv-config-backup-ui');
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${tempDir.path}/webhtv-pc',
          'data': '${tempDir.path}/webhtv-pc',
          'cache': '${tempDir.path}/webhtv-pc/cache',
          'state': '${tempDir.path}/webhtv-pc/logs',
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
    );
    await state.bootstrap();
  });

  tearDown(() async {
    state.dispose();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  int seedLocal(String name, {List<String> backupUrls = const []}) =>
      state.database!.saveConfig(
        name: name,
        origin: 'https://example.test/$name.json',
        json: {
          'sites': [
            {
              'key': 'k-$name',
              'name': '站点',
              'type': 0,
              'api': 'https://example.test/$name/',
            },
          ],
        },
        siteCount: 1,
        backupUrls: backupUrls,
      );

  int seedBridge(String name) => state.database!.saveConfig(
    name: name,
    origin: 'http://192.168.50.50:4567/sub/2024/0',
    json: const {'sites': <Object?>[]},
    sourceKey: 'bridge|dev-uuid|iface-$name',
    bridgeDevice: 'dev-uuid',
    bridgeInterfaceKey: 'iface-$name',
    backupUrls: const ['https://backup.example/config.json'],
  );

  Future<void> openPage(
    WidgetTester tester, {
    Size size = const Size(1280, 1600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: ConfigPage(state: state),
      ),
    );
    await settle(tester);
  }

  Finder importRow(int index) =>
      find.byKey(ValueKey('config-import-backups-row-$index'));

  Future<void> addBackup(WidgetTester tester, {bool edit = false}) async {
    final add = find.byKey(
      ValueKey('config-${edit ? 'edit' : 'import'}-backups-add'),
    );
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
  }

  List<String> backupTexts(WidgetTester tester, {bool edit = false}) => tester
      .widgetList<TextField>(
        find.descendant(
          of: find.byKey(
            ValueKey('config-${edit ? 'edit' : 'import'}-backups'),
          ),
          matching: find.byType(TextField),
        ),
      )
      .map((field) => field.controller!.text)
      .toList();

  testWidgets('导入主地址为 URL 时保持紧凑，JSON 文本时随内容展开', (tester) async {
    final phase = capturePhase;
    final boundaryKey = GlobalKey();
    final compactCapture =
        Platform.environment['CONFIG_IMPORT_CAPTURE_VARIANT'] ==
        'compact-light';
    final captureSize = phase == null
        ? const Size(1303, 464)
        : compactCapture
        ? const Size(780, 600)
        : const Size(1303, 720);
    tester.view.physicalSize = captureSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(
      compactCapture ? Brightness.light : Brightness.dark,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: phase == null
            ? theme
            : theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
                primaryTextTheme: theme.primaryTextTheme.apply(
                  fontFamily: 'FixtureCJK',
                ),
              ),
        home: RepaintBoundary(
          key: boundaryKey,
          child: ConfigPage(state: state),
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(find.byType(TextField).at(0), '家用配置');
    await tester.tap(find.byType(TextField).at(1));
    await tester.enterText(
      find.byType(TextField).at(1),
      'http://config.example/tv',
    );
    await addBackup(tester);
    await tester.enterText(importRow(0), 'http://backup-a.example/tv');
    await addBackup(tester);
    await tester.enterText(importRow(1), 'http://backup-b.example/tv');
    await tester.pumpAndSettle();

    Future<void> capture(String tag) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.runAsync(() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final stem =
            '$tag-${theme.brightness.name}-'
            '${captureSize.width.toInt()}x${captureSize.height.toInt()}';
        final file = File(
          '../../.local/config-address-editor-review/$stem.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        final primary = find.byType(TextField).at(1);
        final action = find.widgetWithText(FilledButton, '导入');
        await File('../../.local/config-address-editor-review/$stem.json')
            .writeAsString(
              jsonEncode({
                'primaryHeight': tester.getSize(primary).height,
                'backupRows': backupTexts(tester).length,
                'backupRowHeight': tester
                    .getSize(
                      find.byKey(const ValueKey('config-import-backups-row-0')),
                    )
                    .height,
                'actionTop': tester.getRect(action).top,
                'actionBottom': tester.getRect(action).bottom,
                'viewportHeight': captureSize.height,
              }),
            );
        image.dispose();
      });
    }

    if (phase == 'before') await capture('before');
    final urlRect = tester.getRect(find.byType(TextField).at(1));
    expect(urlRect.height, lessThan(100), reason: '单行配置 URL 不应占据大块空白编辑区');
    await tester.ensureVisible(find.widgetWithText(FilledButton, '导入'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.widgetWithText(FilledButton, '导入')).bottom,
      lessThanOrEqualTo(captureSize.height),
    );
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1280, 900);
    await tester.pump();
    await tester.enterText(
      find.byType(TextField).at(1),
      '{\n  "name": "配置",\n  "sites": [],\n  "flags": [],\n  "url": "fixture"\n}',
    );
    await tester.pump();
    expect(
      tester.getRect(find.byType(TextField).at(1)).height,
      greaterThan(urlRect.height),
      reason: '多行 JSON 应获得可用编辑空间',
    );
    if (phase == 'after') {
      tester.view.physicalSize = captureSize;
      await tester.pump();
      await tester.enterText(
        find.byType(TextField).at(1),
        'http://config.example/tv',
      );
      await tester.pump();
      await capture('after');
    }
  });

  testWidgets('批量粘贴后逐条显示，折叠保留草稿，移除只影响对应地址', (tester) async {
    await openPage(tester);
    expect(importRow(0), findsNothing);
    await addBackup(tester);
    await tester.enterText(
      importRow(0),
      'https://a.test/tv\n\r\n https://b.test/tv \r\nhttps://c.test/tv',
    );
    await tester.pumpAndSettle();
    expect(backupTexts(tester), [
      'https://a.test/tv',
      'https://b.test/tv',
      'https://c.test/tv',
    ]);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(const ValueKey('config-import-toggle')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('移除备用地址 2'));
    await tester.pumpAndSettle();
    expect(backupTexts(tester), ['https://a.test/tv', 'https://c.test/tv']);
    expect(find.byTooltip('移除备用地址 3'), findsNothing);
  });

  testWidgets('新增自动聚焦，回车继续录入，空行不会重复添加', (tester) async {
    await openPage(tester);
    await addBackup(tester);
    expect(tester.widget<TextField>(importRow(0)).focusNode!.hasFocus, isTrue);
    await tester.enterText(importRow(0), 'https://one.test');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(importRow(1)).focusNode!.hasFocus, isTrue);
    await addBackup(tester);
    expect(importRow(2), findsNothing);
    await tester.enterText(importRow(1), 'https://two.test');
    await tester.tap(find.byTooltip('移除备用地址 1'));
    await tester.pumpAndSettle();
    expect(backupTexts(tester), ['https://two.test']);
    expect(tester.widget<TextField>(importRow(0)).focusNode!.hasFocus, isTrue);
  });

  testWidgets('编辑时可调整优先级，保存后按新顺序回填，取消不改记录', (tester) async {
    final id = seedLocal(
      '有序',
      backupUrls: ['https://a.test', 'https://b.test', 'https://c.test'],
    );
    await openPage(tester, size: const Size(780, 520));
    Future<void> edit() async {
      await tester.tap(find.byKey(ValueKey('config-edit-$id')));
      await settle(tester);
    }

    await edit();
    expect(backupTexts(tester, edit: true), [
      'https://a.test',
      'https://b.test',
      'https://c.test',
    ]);
    expect(find.textContaining('最多尝试'), findsNothing);
    await tester.ensureVisible(find.byTooltip('上移备用地址 3'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('上移备用地址 3'));
    await tester.pumpAndSettle();
    expect(backupTexts(tester, edit: true), [
      'https://a.test',
      'https://c.test',
      'https://b.test',
    ]);
    await tester.ensureVisible(find.byTooltip('下移备用地址 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下移备用地址 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('config-edit-save')));
    await settle(tester);
    final expected = ['https://c.test', 'https://a.test', 'https://b.test'];
    expect(state.database!.listConfigs().single.backupUrls, expected);
    await edit();
    expect(backupTexts(tester, edit: true), expected);
    await tester.tap(find.byTooltip('移除备用地址 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(state.database!.listConfigs().single.backupUrls, expected);
  });

  testWidgets('编辑中批量插入不覆盖后续地址，保存排除重复项和主地址', (tester) async {
    final id = seedLocal(
      '带备用',
      backupUrls: [
        'https://example.test/b1.json',
        'https://example.test/b2.json',
      ],
    );
    await openPage(tester);
    await tester.tap(find.byKey(ValueKey('config-edit-$id')));
    await settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('config-edit-backups-row-0')),
      ' https://example.test/b3.json \nhttps://example.test/带备用.json\nhttps://example.test/b3.json',
    );
    await tester.pumpAndSettle();
    expect(
      backupTexts(tester, edit: true).last,
      'https://example.test/b2.json',
    );
    await tester.tap(find.byKey(const ValueKey('config-edit-save')));
    await settle(tester);
    final record = state.database!.listConfigs().single;
    expect(record.id, id);
    expect(record.origin, 'https://example.test/带备用.json');
    expect(record.backupUrls, [
      'https://example.test/b3.json',
      'https://example.test/b2.json',
    ]);
  });

  testWidgets('编辑弹窗：桥接源备用地址只读，没有增删或排序操作', (tester) async {
    final bridge = seedBridge('桥接源');
    await openPage(tester);
    await tester.tap(find.byKey(ValueKey('config-edit-$bridge')));
    await settle(tester);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('config-edit-backups-row-0')),
          )
          .enabled,
      isFalse,
    );
    expect(find.byKey(const ValueKey('config-edit-backups-add')), findsNothing);
    expect(find.byTooltip('移除备用地址 1'), findsNothing);
    expect(find.textContaining('由安卓设备决定'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
  });

  testWidgets('导入按可见顺序保存，移除的备用地址不会重新出现', (tester) async {
    await openPage(tester);
    await tester.enterText(
      find.byType(TextField).at(1),
      jsonEncode({
        'name': 'UI导入',
        'sites': [
          {
            'key': 'ui-site',
            'name': 'UI站点',
            'type': 0,
            'api': 'https://example.test/ui/',
          },
        ],
      }),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await addBackup(tester);
      await tester.enterText(importRow(i), 'https://example.test/b$i.json');
    }
    await tester.tap(find.byTooltip('移除备用地址 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '导入'));
    await tester.pumpAndSettle();
    final record = state.database!.listConfigs().single;
    expect(record.origin, 'inline://json');
    expect(record.backupUrls, [
      'https://example.test/b0.json',
      'https://example.test/b2.json',
    ]);
  });

  testWidgets('较矮窗口展开导入区不产生布局溢出', (tester) async {
    seedLocal('甲');
    seedLocal('乙');
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: ConfigPage(state: state),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('config-import-toggle')));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('短表单的滚动视口铺满内容区，背景不随内容高度截断', (tester) async {
    await openPage(tester, size: const Size(1303, 720));
    final viewport = tester.getRect(find.byType(CustomScrollView).first);
    expect(viewport.bottom, moreOrLessEquals(720, epsilon: 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('短窄窗口及大字模式可滚动到导入动作且不丢输入', (tester) async {
    tester.view.physicalSize = const Size(640, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: ConfigPage(state: state),
      ),
    );
    await settle(tester);
    final primary = find.widgetWithText(TextField, '配置 URL / 本地路径 / JSON 文本');
    await tester.ensureVisible(primary);
    await tester.enterText(primary, 'https://config.example/tv');
    await tester.pump();
    final importButton = find.widgetWithText(FilledButton, '导入');
    await tester.ensureVisible(importButton);
    await tester.pumpAndSettle();
    expect(tester.getRect(importButton).bottom, lessThanOrEqualTo(480));
    expect(
      tester.widget<TextField>(primary).controller!.text,
      'https://config.example/tv',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('JSON 与地址切换保持同一控制器、焦点和选区', (tester) async {
    await openPage(tester);
    final primary = find.widgetWithText(TextField, '配置 URL / 本地路径 / JSON 文本');
    await tester.enterText(primary, 'https://config.example/tv');
    await tester.pump();
    final controller = tester.widget<TextField>(primary).controller!;
    const json = '{"sites":[]}';
    await tester.enterText(primary, json);
    await tester.pump();
    expect(tester.widget<TextField>(primary).controller, same(controller));
    expect(controller.text, json);
    expect(controller.selection.baseOffset, json.length);
    final editable = find.descendant(
      of: primary,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    await tester.enterText(primary, 'https://config.example/tv');
    await tester.pump();
    expect(tester.getRect(primary).height, lessThan(100));
    expect(tester.widget<TextField>(primary).controller, same(controller));
    expect(tester.takeException(), isNull);
  });
  testWidgets('配置列表保持按视口加载，滚动后仍可访问末项', (tester) async {
    var lastId = 0;
    for (var i = 0; i < 40; i++) {
      lastId = seedLocal('配置-$i');
    }
    await openPage(tester, size: const Size(780, 600));
    final lastRow = find.byKey(ValueKey('config-row-1'));
    expect(lastId, isPositive);
    expect(lastRow, findsNothing, reason: '首屏不应创建所有配置行并触发逐行检查');
    await tester.scrollUntilVisible(
      lastRow,
      250,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 60,
    );
    await settle(tester);
    expect(lastRow, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('窄窗大字下多个备用地址可逐条操作，删空后仍可新增', (tester) async {
    tester.view.physicalSize = const Size(640, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: ConfigPage(state: state),
      ),
    );
    await settle(tester);
    await addBackup(tester);
    await tester.enterText(importRow(0), 'https://one.example/config.json');
    await addBackup(tester);
    await tester.enterText(importRow(1), 'https://two.example/config.json');
    for (final index in [1, 0]) {
      final remove = find.byTooltip('移除备用地址 ${index + 1}');
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
    }
    expect(importRow(0), findsNothing);
    await addBackup(tester);
    expect(importRow(0), findsOneWidget);
    expect(tester.widget<TextField>(importRow(0)).focusNode!.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });
  testWidgets('列表元数据展示备用地址数量', (tester) async {
    seedLocal(
      '两条备用',
      backupUrls: [
        'https://example.test/b1.json',
        'https://example.test/b2.json',
      ],
    );
    await openPage(tester);
    expect(find.textContaining('备用 2'), findsWidgets);
  });
  for (final brightness in [Brightness.dark, Brightness.light]) {
    for (final scenario in ['import-empty', 'edit-two']) {
      testWidgets('visual backup editor $scenario ${brightness.name}', (
        tester,
      ) async {
        if (scenario == 'edit-two') {
          seedLocal(
            '家用配置',
            backupUrls: [
              'http://backup-a.example/tv',
              'http://backup-b.example/tv',
            ],
          );
        }
        final boundaryKey = GlobalKey();
        tester.view.physicalSize = const Size(780, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final theme = buildAppTheme(brightness);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
                primaryTextTheme: theme.primaryTextTheme.apply(
                  fontFamily: 'FixtureCJK',
                ),
              ),
              home: ConfigPage(state: state),
            ),
          ),
        );
        await settle(tester);
        if (scenario == 'edit-two') {
          final id = state.savedConfigs.single.id;
          await tester.tap(find.byKey(ValueKey('config-edit-$id')));
          await settle(tester);
        }
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            '../../.local/config-address-editor-review/$capturePhase-$scenario-${brightness.name}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }, skip: capturePhase == null);
    }
  }
}
