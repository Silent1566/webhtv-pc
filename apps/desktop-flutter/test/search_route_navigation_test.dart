import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'detail_shell_navigation_visual_test.dart' show mountFlowRoot;
import 'site_picker_origin_visual_test.dart'
    show StationFixture, loadStationFonts;
import 'support/widget_settle.dart';

Widget searchRoute(SearchPage child) => SearchRoutePage(child: child);

Future<void> wakeDock(WidgetTester tester) async {
  final dock = find.byKey(const ValueKey('shell-dock'));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  final viewport = tester.view.physicalSize / tester.view.devicePixelRatio;
  await mouse.addPointer(location: const Offset(10, 300));
  await mouse.moveTo(
    Offset(tester.getRect(dock).center.dx, viewport.height - 1),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await mouse.removePointer();
}

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  final phase = Platform.environment['SEARCH_NAV_CAPTURE'];
  if (phase == null) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        '../../.local/search-route-navigation/$phase-$name.png',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    if (Platform.environment.containsKey('SEARCH_NAV_CAPTURE')) {
      await loadStationFonts();
    }
  });

  Future<StationFixture> fixture(WidgetTester tester) async {
    final result = (await tester.runAsync(StationFixture.create))!;
    addTearDown(result.dispose);
    return result;
  }

  testWidgets('pushed search has back to its caller and one shared dock', (
    tester,
  ) async {
    final data = await fixture(tester);
    await mountFlowRoot(tester, data.state);
    final root = tester.state(find.byType(AppShell));
    final navigator = Navigator.of(tester.element(find.byType(AppShell)));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Search caller')),
        ),
      ),
    );
    await settle(tester);
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => searchRoute(SearchPage(state: data.state)),
        ),
      ),
    );
    await settle(tester);
    expect(find.byType(AppBar), findsNothing);
    final toolbar = find.byKey(const ValueKey('search-input-row'));
    final back = find.byKey(const ValueKey('search-route-back'));
    final input = find.byKey(const ValueKey('search-input'));
    expect(toolbar, findsOneWidget);
    expect(find.descendant(of: toolbar, matching: back), findsOneWidget);
    final backRect = tester.getRect(back);
    final inputRect = tester.getRect(input);
    expect(backRect.right, lessThanOrEqualTo(inputRect.left));
    expect(
      backRect.center.dy,
      inInclusiveRange(inputRect.top, inputRect.bottom),
    );
    expect(find.byKey(const ValueKey('search-clear-input')), findsNothing);
    expect(find.text('返回推荐'), findsNothing);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    expect(
      shellDockBottomInsetOf(tester.element(find.byType(SearchPage))),
      kShellDockContentClearance,
    );
    await tester.tap(find.byKey(const ValueKey('search-route-back')));
    await settle(tester);
    expect(find.text('Search caller'), findsOneWidget);
    expect(find.byType(SearchPage), findsNothing);
    expect(
      tester.state(find.byType(AppShell, skipOffstage: false)),
      same(root),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pushed search dock returns to exact shell and destination', (
    tester,
  ) async {
    final data = await fixture(tester);
    await mountFlowRoot(tester, data.state, nonFirst: true);
    final root = tester.state(find.byType(AppShell));
    final navigator = Navigator.of(tester.element(find.byType(AppShell)));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Search caller')),
        ),
      ),
    );
    await settle(tester);
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => searchRoute(SearchPage(state: data.state)),
        ),
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    await wakeDock(tester);
    await tester.tap(find.byKey(const ValueKey('shell-dock-item-7')));
    await settle(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(SearchPage), findsNothing);
    expect(find.text('Search caller'), findsNothing);
    expect(tester.state(find.byType(AppShell)), same(root));
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('embedded shell search does not gain another appbar or dock', (
    tester,
  ) async {
    final data = await fixture(tester);
    await mountFlowRoot(tester, data.state);
    await wakeDock(tester);
    await tester.tap(find.byKey(const ValueKey('shell-dock-item-3')));
    await settle(tester);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(find.byType(ShellHeader), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'pushed search without shell still has back and no phantom dock',
    (tester) async {
      final data = await fixture(tester);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: buildAppTheme(Brightness.light),
          home: const Scaffold(body: Text('Standalone caller')),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => searchRoute(SearchPage(state: data.state)),
          ),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('shell-dock')), findsNothing);
      expect(
        shellDockBottomInsetOf(tester.element(find.byType(SearchPage))),
        0,
      );
      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await settle(tester);
      expect(find.text('Standalone caller'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'narrow route keeps inline back and input clear separate at large text',
    (tester) async {
      final data = await fixture(tester);
      final root = await mountFlowRoot(
        tester,
        data.state,
        size: const Size(800, 700),
      );
      unawaited(
        Navigator.of(tester.element(find.byType(AppShell))).push(
          MaterialPageRoute<void>(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.5)),
              child: SearchRoutePage(
                title: '搜索：很长的作品名称',
                child: SearchPage(
                  state: data.state,
                  initialKeyword: '三体',
                  useExistingResults: true,
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('搜索：很长的作品名称'), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      expect(find.text('返回推荐'), findsNothing);
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      final input = find.byKey(const ValueKey('search-input'));
      final clear = find.byKey(const ValueKey('search-clear-input'));
      expect(find.descendant(of: input, matching: clear), findsOneWidget);
      expect(tester.getRect(input).contains(tester.getCenter(clear)), isTrue);
      expect(tester.takeException(), isNull);
      await wakeDock(tester);
      await capture(tester, root, 'narrow-large-text');
      await tester.tap(clear);
      await settle(tester);
      expect(find.byType(SearchRoutePage), findsOneWidget);
      expect(find.text('热门推荐'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-clear-input')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await settle(tester);
      expect(find.byType(SearchRoutePage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('search navigation capture ${brightness.name}', (tester) async {
      final data = await fixture(tester);
      final root = await mountFlowRoot(
        tester,
        data.state,
        brightness: brightness,
        size: const Size(1280, 800),
      );
      unawaited(
        Navigator.of(tester.element(find.byType(AppShell))).push(
          MaterialPageRoute<void>(
            builder: (_) => searchRoute(SearchPage(state: data.state)),
          ),
        ),
      );
      await settle(tester);
      if (find.byKey(const ValueKey('shell-dock')).evaluate().isNotEmpty) {
        await wakeDock(tester);
      }
      expect(tester.takeException(), isNull);
      await capture(tester, root, brightness.name);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
