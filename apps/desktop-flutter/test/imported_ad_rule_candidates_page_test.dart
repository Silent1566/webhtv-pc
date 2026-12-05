import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/ad_rule_library.dart';
import 'package:webhtv_pc/core/imported_ad_rule_candidates.dart';
import 'package:webhtv_pc/ui/ad_rule_library_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

void main() {
  late Directory temp;
  late AdRuleLibraryStore library;
  late ImportedAdRuleCandidateStore candidates;
  final boundaryKey = GlobalKey();

  setUp(() {
    temp = Directory.systemTemp.createTempSync('candidate-ui-');
    library = AdRuleLibraryStore(path: '${temp.path}/library.json');
    candidates = ImportedAdRuleCandidateStore(
      path: '${temp.path}/candidates.json',
    );
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void seed({bool details = false}) {
    for (final host in ['ads.one.test', 'ads.two.test']) {
      expect(
        candidates.merge(
          analyzeInterfaceAdRules(
            config: {
              'ads': [host],
            },
            sourceName: '示例订阅',
            sourceUrl: 'https://subscription.test/config?token=secret',
          ),
          library: library,
        ),
        isTrue,
      );
    }
    if (details) {
      expect(
        candidates.merge(
          analyzeInterfaceAdRules(
            config: {
              'rules': [
                {
                  'name': '广告分片',
                  'hosts': ['media.example.com'],
                  'exclude': [r'/ad/.*.ts'],
                  'regex': [r'/content/.*.ts'],
                },
              ],
            },
            sourceName: '示例订阅',
            sourceUrl: 'https://subscription.test/config',
          ),
          library: library,
        ),
        isTrue,
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    Size size = const Size(1024, 640),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(brightness),
          home: AdRuleLibraryPage(store: library, candidateStore: candidates),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    final entry = find.byKey(const ValueKey('ad-rule-candidates-open'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  Future<void> selectAll(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('candidate-select-all')));
    await tester.pumpAndSettle();
  }

  testWidgets('pending count and unchecked defaults never mutate on cancel', (
    tester,
  ) async {
    seed();
    await pumpPage(tester);
    expect(find.text('订阅规则候选（2）'), findsOneWidget);
    await open(tester);
    expect(find.text('示例订阅', findRichText: true), findsWidgets);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '导入（默认关闭）'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入并启用'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .every((box) => box.value == false),
      isTrue,
    );
    await selectAll(tester);
    await selectAll(tester);
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .every((box) => box.value == false),
      isTrue,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(candidates.pending, hasLength(2));
    expect(library.entries, isEmpty);
  });

  testWidgets(
    'legacy ads candidate with empty reasons shows accurate fallback',
    (tester) async {
      seed();
      final file = File('${temp.path}/candidates.json');
      final saved = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final entry in saved['entries'] as List) {
        (entry as Map)['reasons'] = <String>[];
      }
      file.writeAsStringSync(jsonEncode(saved));
      candidates = ImportedAdRuleCandidateStore(path: file.path);
      await pumpPage(tester);
      await open(tester);
      expect(find.text('识别依据：来自订阅配置 ads 广告主机列表'), findsNWidgets(2));
    },
  );

  for (final enabled in [false, true]) {
    testWidgets('batch import enabled=$enabled persists and refreshes page', (
      tester,
    ) async {
      seed();
      await pumpPage(tester);
      await open(tester);
      await selectAll(tester);
      await tester.tap(find.text(enabled ? '导入并启用' : '导入（默认关闭）'));
      await tester.pumpAndSettle();
      expect(library.entries, hasLength(2));
      expect(
        library.entries.every((entry) => entry.enabled == enabled),
        isTrue,
      );
      expect(candidates.pending, isEmpty);
      expect(find.textContaining('已处理 2 条候选'), findsOneWidget);
      expect(find.text('暂无待确认候选'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('订阅规则候选（0）'), findsOneWidget);
    });
  }

  testWidgets('ignore selected only leaves other candidates pending', (
    tester,
  ) async {
    seed();
    await pumpPage(tester);
    await open(tester);
    await tester.tap(
      find.byKey(ValueKey('candidate-select-${candidates.pending.first.id}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('忽略'));
    await tester.pumpAndSettle();
    expect(candidates.pending, hasLength(1));
    expect(library.entries, isEmpty);
    expect(find.text('已忽略 1 条候选'), findsOneWidget);
  });

  testWidgets(
    'empty candidate store explains collection without auto enabling',
    (tester) async {
      await pumpPage(tester);
      await open(tester);
      expect(find.text('暂无待确认候选'), findsOneWidget);
      expect(find.textContaining('不会自动启用'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'corrupted candidate file is protected and recovery requires confirmation',
    (tester) async {
      File('${temp.path}/candidates.json').writeAsStringSync('{broken');
      candidates = ImportedAdRuleCandidateStore(
        path: '${temp.path}/candidates.json',
      );
      await pumpPage(tester);
      await open(tester);
      expect(find.textContaining('候选文件无法读取'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '导入（默认关闭）'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('备份候选文件并重新开始'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(
        File('${temp.path}/candidates.json').readAsStringSync(),
        '{broken',
      );
      await tester.tap(find.text('备份候选文件并重新开始'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认重新开始'));
      await tester.pumpAndSettle();
      expect(candidates.writable, isTrue);
      expect(find.textContaining('原文件备份在'), findsOneWidget);
      expect(
        temp.listSync().whereType<File>().any(
          (file) => file.path.contains('.corrupt-'),
        ),
        isTrue,
      );
    },
  );

  testWidgets('corrupted library disables import with recovery direction', (
    tester,
  ) async {
    seed();
    File(library.path).writeAsStringSync('{broken');
    library = AdRuleLibraryStore(path: library.path);
    await pumpPage(tester);
    await open(tester);
    await selectAll(tester);
    expect(find.textContaining('请返回规则库备份原文件并重新开始'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '导入（默认关闭）'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入并启用'))
          .onPressed,
      isNull,
    );
    expect(File(library.path).readAsStringSync(), '{broken');
  });

  for (final operation in ['import', 'ignore']) {
    testWidgets(
      '$operation write failure keeps selection and avoids false success',
      (tester) async {
        seed();
        final path = operation == 'import'
            ? library.path
            : '${temp.path}/candidates.json';
        if (File(path).existsSync()) File(path).deleteSync();
        Directory(path).createSync();
        await pumpPage(tester);
        await open(tester);
        await selectAll(tester);
        await tester.tap(find.text(operation == 'import' ? '导入（默认关闭）' : '忽略'));
        await tester.pumpAndSettle();
        expect(candidates.pending, hasLength(2));
        expect(find.textContaining('未完成'), findsOneWidget);
        expect(find.textContaining('检查文件权限后重试'), findsOneWidget);
        expect(
          tester
              .widget<Checkbox>(
                find.byKey(const ValueKey('candidate-select-all')),
              )
              .value,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'candidate-state write failure explains partial import and retries without duplicates',
    (tester) async {
      seed();
      final candidateFile = File('${temp.path}/candidates.json');
      candidateFile.deleteSync();
      final blockingDirectory = Directory(candidateFile.path)..createSync();
      await pumpPage(tester);
      await open(tester);
      await selectAll(tester);
      await tester.tap(find.text('导入（默认关闭）'));
      await tester.pumpAndSettle();
      expect(library.entries, hasLength(2));
      expect(candidates.pending, hasLength(2));
      expect(find.textContaining('部分规则可能已写入规则库'), findsOneWidget);
      expect(find.textContaining('已处理 2 条候选'), findsNothing);
      blockingDirectory.deleteSync();
      await tester.tap(find.text('导入并启用'));
      await tester.pumpAndSettle();
      expect(candidates.pending, isEmpty);
      expect(library.entries, hasLength(2));
      expect(library.entries.every((entry) => !entry.enabled), isTrue);
      expect(find.textContaining('已有规则保持原设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    for (final size in [const Size(1024, 640), const Size(1440, 900)]) {
      testWidgets(
        'candidate details render without overflow ${brightness.name} ${size.width}',
        (tester) async {
          seed(details: true);
          final fontPath = Platform.environment['CANDIDATE_CAPTURE_FONT'];
          if (fontPath != null) {
            for (final family in ['Roboto', 'Noto Sans CJK SC']) {
              final loader = FontLoader(family)
                ..addFont(
                  Future.value(
                    ByteData.sublistView(File(fontPath).readAsBytesSync()),
                  ),
                );
              await loader.load();
            }
            final icons = FontLoader('MaterialIcons')
              ..addFont(
                Future.value(
                  ByteData.sublistView(
                    File(
                      '../../.tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
                    ).readAsBytesSync(),
                  ),
                ),
              );
            await icons.load();
          }
          await pumpPage(tester, brightness: brightness, size: size);
          await open(tester);
          expect(candidates.pending, hasLength(3));
          expect(find.textContaining('风险'), findsWidgets);
          final details = find.byKey(
            ValueKey('candidate-details-${candidates.pending.last.id}'),
          );
          await tester.ensureVisible(details);
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.textContaining('清单适用域'), findsOneWidget);
          expect(
            find.text('正片保护（excludeUrlRegex）：\n/content/.*.ts'),
            findsOneWidget,
          );
          expect(
            find.text('广告匹配（segmentUrlRegex）：\n/ad/.*.ts'),
            findsOneWidget,
          );
          expect(find.textContaining('media.example.com'), findsOneWidget);
          expect(find.textContaining('secret'), findsNothing);
          expect(
            tester.widget<ExpansionTile>(details).expandedAlignment,
            Alignment.centerLeft,
          );
          await tester.ensureVisible(
            find.text('正片保护（excludeUrlRegex）：\n/content/.*.ts'),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (Platform.environment['CANDIDATE_CAPTURE'] == '1') {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await tester.runAsync(() async {
              final image = await boundary.toImage(pixelRatio: 1);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final file = File(
                '../../.local/validation-artifacts/ad-rule-candidates/after-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}.png',
              );
              file.parent.createSync(recursive: true);
              file.writeAsBytesSync(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
        },
      );
    }
  }
}
