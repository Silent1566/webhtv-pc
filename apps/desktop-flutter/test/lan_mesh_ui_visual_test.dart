import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';

import 'lan_mesh_ui_test.dart'
    show
        MeshUiTestState,
        meshUiHarness,
        meshUiResult,
        meshUiTestKey,
        openMeshUi,
        tapMeshUi;
import 'support/test_fonts.dart';

const _capture = ValueKey('mesh-ui-after-capture');

// Synthetic UI-only captures. Set MESH_UI_EVIDENCE_DIR to this task's own temp
// directory to save PNGs; ordinary test runs neither read nor write user data.
Future<void> _captureAfter(WidgetTester tester, String name) async {
  final directory = Platform.environment['MESH_UI_EVIDENCE_DIR'];
  if (directory == null || directory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_capture),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final output = File('$directory/$name.png');
      await output.parent.create(recursive: true);
      await output.writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    for (final family in ['Microsoft YaHei UI', 'Roboto']) {
      await loadFixtureFonts(cjkFamily: family);
    }
  });

  for (final brightness in Brightness.values) {
    for (final size in [const Size(1200, 900), const Size(600, 500)]) {
      testWidgets(
        '${brightness.name} ${size.width.toInt()}x${size.height.toInt()} opt-in form is readable and all actions stay reachable',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final state = MeshUiTestState();
          addTearDown(state.dispose);
          var calls = 0;
          await tester.pumpWidget(
            RepaintBoundary(
              key: _capture,
              child: meshUiHarness(
                state: state,
                brightness: brightness,
                synchronize:
                    ({
                      required host,
                      required port,
                      required secret,
                      required modules,
                      required isCurrent,
                    }) async {
                      calls++;
                      return meshUiResult;
                    },
                cancel: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          final prefix =
              'after-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}';
          await _captureAfter(tester, '$prefix-entry');
          await openMeshUi(tester);
          expect(calls, 0);
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey('lan-mesh-sync')).hitTestable(),
            findsOneWidget,
          );
          await _captureAfter(tester, '$prefix-form');
          await tester.ensureVisible(
            find.byKey(const ValueKey('lan-mesh-address')),
          );
          await tester.enterText(
            find.byKey(const ValueKey('lan-mesh-address')),
            '192.168.1.20:9978',
          );
          await tester.ensureVisible(
            find.byKey(const ValueKey('lan-mesh-key')),
          );
          await tester.enterText(
            find.byKey(const ValueKey('lan-mesh-key')),
            meshUiTestKey,
          );
          await tester.ensureVisible(
            find.byKey(const ValueKey('lan-mesh-keep')),
          );
          await tester.tap(find.byKey(const ValueKey('lan-mesh-keep')));
          await tester.pumpAndSettle();
          await _captureAfter(tester, '$prefix-selection');
          expect(calls, 0);
          await tapMeshUi(tester, const ValueKey('lan-mesh-sync'));
          await tester.pumpAndSettle();
          expect(calls, 1);
          expect(find.textContaining('对端已读取索引，不代表已导入'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('lan-mesh-cancel')).hitTestable(),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(
            find.byKey(const ValueKey('lan-mesh-message')),
          );
          await tester.pumpAndSettle();
          await _captureAfter(tester, '$prefix-result');
          await tapMeshUi(tester, const ValueKey('lan-mesh-close'));
          await tester.pumpAndSettle();
        },
      );
    }
  }

  testWidgets(
    '600x500 with 1.6x text scrolls and exposes safe error and cancellation states',
    (tester) async {
      tester.view.physicalSize = const Size(600, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = MeshUiTestState();
      addTearDown(state.dispose);
      final finish = Completer<MeshResult>();
      var calls = 0;
      var cancels = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: _capture,
          child: meshUiHarness(
            state: state,
            brightness: Brightness.light,
            textScale: 1.6,
            synchronize:
                ({
                  required host,
                  required port,
                  required secret,
                  required modules,
                  required isCurrent,
                }) {
                  calls++;
                  return finish.future;
                },
            cancel: () {
              cancels++;
            },
          ),
        ),
      );
      await openMeshUi(tester);
      expect(tester.takeException(), isNull);
      await tapMeshUi(tester, const ValueKey('lan-mesh-history'));
      await tapMeshUi(tester, const ValueKey('lan-mesh-sync'));
      expect(calls, 0);
      await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-error')));
      await tester.pumpAndSettle();
      await _captureAfter(tester, 'after-light-600x500-scale1.6-error');
      await tester.ensureVisible(
        find.byKey(const ValueKey('lan-mesh-address')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('lan-mesh-address')),
        '192.168.1.20:9978',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-key')));
      await tester.enterText(
        find.byKey(const ValueKey('lan-mesh-key')),
        meshUiTestKey,
      );
      await tapMeshUi(tester, const ValueKey('lan-mesh-sync'));
      expect(calls, 1);
      await tester.ensureVisible(find.text('正在进行本次同步，可随时取消。'));
      await tester.pumpAndSettle();
      await _captureAfter(tester, 'after-light-600x500-scale1.6-busy');
      expect(
        find.byKey(const ValueKey('lan-mesh-cancel')).hitTestable(),
        findsOneWidget,
      );
      await tapMeshUi(tester, const ValueKey('lan-mesh-cancel'));
      expect(cancels, 1);
      finish.complete(meshUiResult);
      await tester.pumpAndSettle();
      expect(find.textContaining('对端已读取索引'), findsNothing);
      expect(tester.takeException(), isNull);
      await tapMeshUi(tester, const ValueKey('lan-mesh-close'));
      await tester.pumpAndSettle();
    },
  );
}
