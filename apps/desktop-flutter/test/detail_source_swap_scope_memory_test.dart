import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';

void main() {
  late Directory tempDir;
  late AppState state;

  setUp(() async {
    dismissAllToasts();
    tempDir = await Directory.systemTemp.createTemp(
      'detail-source-swap-scope-',
    );
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${tempDir.path}/config',
          'data': '${tempDir.path}/data',
          'cache': '${tempDir.path}/cache',
          'state': '${tempDir.path}/state',
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({'list': []}),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
      warmAutoRoutes: false,
    );
    await bootstrapWithoutExternalMeta(state);
    expect(
      await state.importConfig('''
{"name":"Source swap preference test","sites":[
 {"key":"site-a","name":"甲站","type":1,"api":"https://fixture.test/site","searchable":1},
 {"key":"site-b","name":"乙站","type":1,"api":"https://fixture.test/site","searchable":1}
]}
'''),
      isTrue,
    );
  });

  tearDown(() async {
    dismissAllToasts();
    state.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<void> openDetail(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => Stack(
          fit: StackFit.expand,
          children: [child ?? const SizedBox.shrink(), const ToastHost()],
        ),
        home: DetailPage(
          state: state,
          vod: Vod(vodId: 'not-found', vodName: 'Preference test'),
        ),
      ),
    );
    state.seedDetailForTest(phase: LoadPhase.ready);
    await tester.pumpAndSettle();
  }

  Future<void> openSelector(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('detail-no-line-swap')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('detail-no-line-swap')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-swap-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('source-swap-sites')));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'detail source swap restores confirmed site preference after reopen',
    (tester) async {
      await openDetail(tester);
      await openSelector(tester);
      expect(find.text('搜索站点 · 2 / 2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('search-site-clear')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('search-site-check-site-b')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('search-site-apply')));
      await tester.pumpAndSettle();
      expect(state.sourceSwapSearchSiteKeys, ['site-b']);
      expect(find.text('搜索站点 · 1 / 2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('source-swap-close')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      await openDetail(tester);
      await openSelector(tester);
      expect(find.text('搜索站点 · 1 / 2'), findsOneWidget);
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('search-site-check-site-a')),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('search-site-check-site-b')),
            )
            .value,
        isTrue,
      );
    },
  );
}
