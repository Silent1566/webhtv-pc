import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/ad_rule_library.dart';
import 'package:webhtv_pc/core/imported_ad_rule_candidates.dart';
import 'package:webhtv_pc/ui/ad_rule_library_page.dart';
import 'package:webhtv_pc/ui/settings_layout.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/wallpaper_backdrop.dart';

void main() {
  late Directory temp;
  late AdRuleLibraryStore store;
  late String path;
  final boundaryKey = GlobalKey();
  final backdropKey = GlobalKey();

  setUp(() {
    temp = Directory.systemTemp.createTempSync('ad-rule-batch-');
    path = '${temp.path}/library.json';
    store = AdRuleLibraryStore(path: path);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void seed() {
    for (var i = 1; i <= 3; i++) {
      expect(
        store.add(
          AdRuleEntry(
            id: 'rule-$i',
            name: '示例订阅 · ads.$i.example',
            ads: ['ads.$i.example'],
            enabled: i == 2,
            createdAt: 123,
          ),
        ),
        isTrue,
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    Size size = const Size(1024, 768),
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
          builder: (context, child) => Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                key: backdropKey,
                child: const DefaultGlassBackdrop(),
              ),
              child!,
            ],
          ),
          home: AdRuleLibraryPage(
            store: store,
            candidateStore: ImportedAdRuleCandidateStore(
              path: '${temp.path}/candidates.json',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    expect(finder, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  test(
    'atomic bulk store operations preserve fields and reject stale selections',
    () {
      seed();
      final untouched = store.entries[1].toJson();
      expect(store.setEnabledAll(['rule-1', 'missing'], true), isFalse);
      expect(store.removeAll(['rule-1', 'missing']), isFalse);
      expect(store.entries, hasLength(3));
      expect(store.entries.first.enabled, isFalse);
      expect(store.setEnabledAll([], true), isFalse);
      expect(store.removeAll([]), isFalse);
      expect(store.setEnabledAll(['rule-1', 'rule-1', 'rule-3'], true), isTrue);
      expect(store.entries.map((entry) => entry.enabled), [true, true, true]);
      expect(store.entries[1].toJson(), untouched);
      expect(store.entries.first.createdAt, 123);
      expect(store.entries.first.name, '示例订阅 · ads.1.example');
      expect(store.entries.first.ads, ['ads.1.example']);
      final before = File(path).readAsStringSync();
      final blocker = Directory('$path.tmp')..createSync();
      expect(store.setEnabledAll(['rule-1', 'rule-3'], true), isTrue);
      expect(store.setEnabledAll(['rule-1', 'rule-3'], false), isFalse);
      expect(store.removeAll(['rule-1', 'rule-3']), isFalse);
      expect(store.entries.map((entry) => entry.enabled), [true, true, true]);
      expect(File(path).readAsStringSync(), before);
      blocker.deleteSync();
      expect(store.removeAll(['rule-1', 'rule-1', 'rule-3']), isTrue);
      expect(store.entries.single.toJson(), untouched);
      expect(AdRuleLibraryStore(path: path).entries.single.toJson(), untouched);
    },
  );

  test('unreadable store refuses all bulk writes', () {
    File(path).writeAsStringSync('{broken');
    store = AdRuleLibraryStore(path: path);
    expect(store.setEnabledAll(['rule-1'], true), isFalse);
    expect(store.removeAll(['rule-1']), isFalse);
    expect(File(path).readAsStringSync(), '{broken');
  });

  testWidgets('batch selection starts empty and exits without changing rules', (
    tester,
  ) async {
    seed();
    final before = File(path).readAsStringSync();
    await pumpPage(tester);
    expect(find.byKey(const ValueKey('ad-rule-select-rule-1')), findsNothing);
    await tap(tester, 'ad-rule-batch-enter');
    expect(find.text('已选 0 / 3'), findsOneWidget);
    for (final key in [
      'ad-rule-batch-enable',
      'ad-rule-batch-disable',
      'ad-rule-batch-delete',
    ]) {
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(ValueKey(key))).onPressed,
        isNull,
      );
    }
    await tap(tester, 'ad-rule-select-rule-1');
    expect(find.text('已选 1 / 3'), findsOneWidget);
    await tap(tester, 'ad-rule-batch-select-all');
    expect(find.text('已选 3 / 3'), findsOneWidget);
    await tap(tester, 'ad-rule-batch-select-all');
    expect(find.text('已选 0 / 3'), findsOneWidget);
    await tap(tester, 'ad-rule-select-rule-3');
    await tap(tester, 'ad-rule-batch-exit');
    expect(find.byKey(const ValueKey('ad-rule-select-rule-1')), findsNothing);
    expect(File(path).readAsStringSync(), before);
    await tap(tester, 'ad-rule-batch-enter');
    expect(find.text('已选 0 / 3'), findsOneWidget);
  });

  testWidgets('batch enable and disable persist only selected rules', (
    tester,
  ) async {
    seed();
    final untouched = store.entries[1].toJson();
    await pumpPage(tester);
    await tap(tester, 'ad-rule-batch-enter');
    await tap(tester, 'ad-rule-select-rule-1');
    await tap(tester, 'ad-rule-select-rule-3');
    await tap(tester, 'ad-rule-batch-enable');
    expect(store.entries.every((entry) => entry.enabled), isTrue);
    expect(find.text('已选 2 / 3'), findsOneWidget);
    await tap(tester, 'ad-rule-batch-disable');
    expect(store.entries.map((entry) => entry.enabled), [false, true, false]);
    expect(store.entries[1].toJson(), untouched);
    expect(
      AdRuleLibraryStore(path: path).entries.map((entry) => entry.enabled),
      [false, true, false],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'batch delete confirms count and cancellation preserves selection',
    (tester) async {
      seed();
      await pumpPage(tester);
      await tap(tester, 'ad-rule-batch-enter');
      await tap(tester, 'ad-rule-select-rule-1');
      await tap(tester, 'ad-rule-select-rule-3');
      await tap(tester, 'ad-rule-batch-delete');
      expect(find.textContaining('2 个规则集'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(store.entries, hasLength(3));
      expect(find.text('已选 2 / 3'), findsOneWidget);
      await tap(tester, 'ad-rule-batch-delete');
      await tap(tester, 'ad-rule-batch-confirm-delete');
      expect(store.entries.single.id, 'rule-2');
      expect(AdRuleLibraryStore(path: path).entries.single.id, 'rule-2');
      expect(find.text('已选 0 / 1'), findsOneWidget);
    },
  );

  for (final action in ['enable', 'delete']) {
    testWidgets(
      'batch $action write failure preserves all entries and selection',
      (tester) async {
        seed();
        final before = File(path).readAsStringSync();
        await pumpPage(tester);
        await tap(tester, 'ad-rule-batch-enter');
        await tap(tester, 'ad-rule-batch-select-all');
        final blocker = Directory('$path.tmp')..createSync();
        await tap(tester, 'ad-rule-batch-$action');
        if (action == 'delete') {
          await tap(tester, 'ad-rule-batch-confirm-delete');
        }
        expect(store.entries, hasLength(3));
        expect(store.entries.map((entry) => entry.enabled), [
          false,
          true,
          false,
        ]);
        expect(File(path).readAsStringSync(), before);
        expect(find.text('已选 3 / 3'), findsOneWidget);
        expect(find.textContaining('失败，规则库未改动'), findsOneWidget);
        blocker.deleteSync();
        await tap(tester, 'ad-rule-batch-$action');
        if (action == 'delete') {
          await tap(tester, 'ad-rule-batch-confirm-delete');
          expect(store.entries, isEmpty);
          expect(find.text('还没有本地规则'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('ad-rule-batch-exit')),
            findsNothing,
          );
        } else {
          expect(store.entries.every((entry) => entry.enabled), isTrue);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('empty or unreadable library disables batch entry', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.byKey(const ValueKey('ad-rule-batch-enter')),
          )
          .onPressed,
      isNull,
    );
    File(path).writeAsStringSync('{broken');
    store = AdRuleLibraryStore(path: path);
    await pumpPage(tester);
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.byKey(const ValueKey('ad-rule-batch-enter')),
          )
          .onPressed,
      isNull,
    );
    expect(File(path).readAsStringSync(), '{broken');
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'library transparent chrome and shared cards ${brightness.name}',
      (tester) async {
        seed();
        for (var i = 4; i <= 12; i++) {
          expect(
            store.add(
              AdRuleEntry(
                id: 'rule-$i',
                name: '规则 $i',
                ads: ['ads.$i.example'],
                createdAt: 123,
              ),
            ),
            isTrue,
          );
        }
        await pumpPage(
          tester,
          brightness: brightness,
          size: const Size(942, 661),
        );
        void expectTransparentHeader() {
          final appBar = tester.widget<AppBar>(find.byType(AppBar));
          expect(appBar.backgroundColor, Colors.transparent);
          expect(appBar.surfaceTintColor, Colors.transparent);
          expect(appBar.elevation, 0);
          expect(appBar.scrolledUnderElevation, 0);
          expect(appBar.forceMaterialTransparency, isTrue);
          expect(appBar.flexibleSpace, isNull);
          final material = tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(AppBar),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(material.type, MaterialType.transparency);
        }

        expectTransparentHeader();
        final tile = find.byKey(const ValueKey('ad-rule-entry-rule-1'));
        expect(tester.widget(tile), isA<SettingsGlassCard>());
        await tap(tester, 'ad-rule-batch-enter');
        await tap(tester, 'ad-rule-batch-select-all');
        expect(find.text('已选 12 / 12'), findsOneWidget);
        await tester.drag(find.byType(ListView).first, const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels,
          greaterThan(0),
        );
        expectTransparentHeader();
        expect(tester.takeException(), isNull);
      },
    );
    for (final size in [
      const Size(942, 661),
      const Size(1268, 740),
      const Size(1440, 900),
    ]) {
      testWidgets('batch layout ${brightness.name} ${size.width}', (
        tester,
      ) async {
        seed();
        for (var i = 4; i <= 59; i++) {
          store.add(
            AdRuleEntry(
              id: 'rule-$i',
              name: '示例订阅 · ads.$i.example',
              ads: ['ads.$i.example'],
              enabled: false,
            ),
          );
        }
        final capture = Platform.environment['AD_RULE_BATCH_CAPTURE'];
        final fontPath = Platform.environment['AD_RULE_BATCH_FONT'];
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
          final loader = FontLoader('MaterialIcons')
            ..addFont(
              Future.value(
                ByteData.sublistView(
                  File(
                    '../../.tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
                  ).readAsBytesSync(),
                ),
              ),
            );
          await loader.load();
        }
        await pumpPage(tester, brightness: brightness, size: size);
        Future<void> captureFrame(String mode) async {
          if (capture == null) return;
          await tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              '../../.local/validation-artifacts/ad-rule-batch/$capture-$mode-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}.png',
            );
            file.parent.createSync(recursive: true);
            file.writeAsBytesSync(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await captureFrame('normal');
        if (capture != null) {
          await tester.runAsync(() async {
            final backdrop =
                backdropKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await backdrop.toImage(pixelRatio: 1);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            File(
              '../../.local/validation-artifacts/ad-rule-batch/backdrop-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}.png',
            ).writeAsBytesSync(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
        if (capture == 'before') return;
        await tap(tester, 'ad-rule-batch-enter');
        await tap(tester, 'ad-rule-batch-select-all');
        expect(find.text('已选 59 / 59'), findsOneWidget);
        expect(tester.takeException(), isNull);
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(0);
        await tester.pumpAndSettle();
        await captureFrame('selected');
        await tester.drag(find.byType(ListView).first, const Offset(0, -360));
        await tester.pumpAndSettle();
        await captureFrame('scrolled');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
