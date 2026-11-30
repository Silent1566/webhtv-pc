import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/glass_surface.dart';
import 'package:webhtv_pc/ui/origin_panel.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'site_picker_origin_visual_test.dart' as fixture;
import 'support/widget_settle.dart';

Finder get button => fixture.stationButton;
Finder get dialog => fixture.stationDialog;
Finder get surface =>
    find.descendant(of: dialog, matching: find.byType(GlassSurface));

void main() {
  late fixture.StationFixture shell;

  setUpAll(fixture.loadStationFonts);
  setUp(() async => shell = await fixture.StationFixture.create());
  tearDown(() async => shell.dispose());

  testWidgets(
    'station button owns a stable laid-out GlobalKey across rebuilds',
    (tester) async {
      await shell.mount(tester);
      final key = tester.widget<TextButton>(button).key;
      expect(key, isA<GlobalKey>());
      final originalState = tester.state(button);
      await shell.mount(tester, brightness: Brightness.light);
      expect(tester.widget<TextButton>(button).key, same(key));
      expect(tester.state(button), same(originalState));
      expect(
        panelOriginRect(tester.element(button), key! as GlobalKey),
        tester.getRect(button),
      );
    },
  );

  testWidgets(
    'actual station trigger moves only the large dialog from its direction',
    (tester) async {
      await shell.mount(tester, nested: true, brightness: Brightness.light);
      final root = Navigator.of(
        tester.element(find.byType(AppShell)),
        rootNavigator: true,
      );
      final background = tester.getRect(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final route = ModalRoute.of(tester.element(dialog))!;
      expect(route, isA<OriginDialogRoute<Object?>>());
      expect(route.navigator, same(root));
      expect(route.barrierColor, fixture.stationBarrier);
      expect(Theme.of(tester.element(dialog)).brightness, Brightness.light);
      expect(route.traversalEdgeBehavior, TraversalEdgeBehavior.closedLoop);
      final entering = tester.getRect(surface);
      expect(tester.getRect(button), background);
      await settle(tester);
      final settled = tester.getRect(surface);
      expect(entering.size, settled.size);
      expect(entering.left, lessThan(settled.left));
      expect(entering.top, lessThan(settled.top));
      expect(settled.width, greaterThan(700));
      expect(settled.height, greaterThan(500));
      expect(route.transitionDuration, AppMotion.base);
      expect(route.reverseTransitionDuration, AppMotion.fast);
      expect(tester.widget<SitePickerDialog>(dialog).selectedKey, 'alpha');
      await tester.tapAt(const Offset(1180, 850));
      await settle(tester);
      expect(dialog, findsNothing);
      expect(shell.state.selectedSite?.key, 'alpha');
    },
  );

  testWidgets(
    'rapid callbacks open one route and release guard after dismiss',
    (tester) async {
      await shell.mount(tester);
      final activate = tester.widget<TextButton>(button).onPressed!;
      activate();
      activate();
      await settle(tester);
      expect(dialog, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(SitePickerDialog, skipOffstage: false), findsNothing);
      activate();
      await settle(tester);
      expect(dialog, findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '关闭'));
      await settle(tester);
      activate();
      await settle(tester);
      expect(dialog, findsOneWidget);
    },
  );

  testWidgets(
    'dismiss and immediate callback cannot overlap a reversing route',
    (tester) async {
      await shell.mount(tester);
      final activate = tester.widget<TextButton>(button).onPressed!;
      activate();
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      activate();
      await tester.pump();
      expect(
        find.byType(SitePickerDialog, skipOffstage: false),
        findsOneWidget,
      );
      await settle(tester);
      expect(dialog, findsNothing);
      activate();
      await settle(tester);
      expect(dialog, findsOneWidget);
    },
  );

  testWidgets(
    'pending station load releases modal guard without clearing the next guard',
    (tester) async {
      await shell.mount(tester);
      final gate = Completer<void>();
      shell.state.homeGate = gate;
      await tester.tap(button);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('site-option-beta')));
      await settle(tester);
      expect(dialog, findsNothing);
      expect(shell.state.selectedSite?.key, 'beta');
      final current = find.widgetWithText(TextButton, '站点：乙[动画]');
      final activate = tester.widget<TextButton>(current).onPressed!;
      activate();
      await settle(tester);
      expect(dialog, findsOneWidget);
      gate.complete();
      await settle(tester);
      activate();
      await tester.pump();
      expect(
        find.byType(SitePickerDialog, skipOffstage: false),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'keyboard activation, closed focus loop, Escape and focus return reopen',
    (tester) async {
      await shell.mount(tester);
      FocusNode? focus;
      final buttonElement = tester.element(button);
      for (var i = 0; i < 12 && focus == null; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final candidate = FocusManager.instance.primaryFocus;
        candidate?.context?.visitAncestorElements((element) {
          if (element == buttonElement) focus = candidate;
          return focus == null;
        });
      }
      expect(focus, isNotNull, reason: 'station must be reachable using Tab');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(dialog, findsOneWidget);
      final route = ModalRoute.of(tester.element(dialog));
      final search = find.descendant(
        of: dialog,
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(search).focusNode.hasFocus, isTrue);
      for (var i = 0; i < 24; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          ModalRoute.of(FocusManager.instance.primaryFocus!.context!),
          same(route),
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(dialog, findsNothing);
      expect(focus!.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(tester);
      expect(dialog, findsOneWidget);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'narrow large-text station remains searchable and selectable ${brightness.name}',
      (tester) async {
        await shell.mount(
          tester,
          brightness: brightness,
          size: const Size(600, 420),
          textScale: 1.4,
        );
        await tester.tap(button);
        await settle(tester);
        final bounds = tester.getRect(surface);
        expect(bounds.left, greaterThanOrEqualTo(0));
        expect(bounds.top, greaterThanOrEqualTo(0));
        expect(bounds.right, lessThanOrEqualTo(600));
        expect(bounds.bottom, lessThanOrEqualTo(420));
        expect(tester.takeException(), isNull);
        await tester.enterText(find.byKey(const ValueKey('site-search')), '乙');
        await settle(tester);
        expect(find.byKey(const ValueKey('site-option-alpha')), findsNothing);
        final beta = find
            .byKey(const ValueKey('site-option-beta'))
            .hitTestable();
        expect(beta, findsOneWidget);
        await tester.tap(beta);
        await settle(tester);
        expect(dialog, findsNothing);
        expect(shell.state.selectedSite?.key, 'beta');
      },
    );
  }

  testWidgets(
    'reduced motion station route has no spatial travel or route delay',
    (tester) async {
      await shell.mount(tester, reducedMotion: true);
      await tester.tap(button);
      await tester.pump();
      final route = ModalRoute.of(tester.element(dialog))!;
      expect(route, isA<OriginDialogRoute<Object?>>());
      expect(route.transitionDuration, Duration.zero);
      expect(route.reverseTransitionDuration, Duration.zero);
      final first = tester.getRect(surface);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(surface), first);
    },
  );

  testWidgets('banner path does not fabricate a station-button origin', (
    tester,
  ) async {
    shell = (await tester.runAsync(() async {
      await shell.dispose();
      return fixture.StationFixture.create(bridge: true);
    }))!;
    await shell.mount(tester);
    final banner = find.byKey(const ValueKey('bridge-restore-switch-source'));
    expect(banner, findsOneWidget);
    await tester.tap(banner);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final entering = tester.getRect(surface);
    expect(
      ModalRoute.of(tester.element(dialog)),
      isA<OriginDialogRoute<Object?>>(),
    );
    await settle(tester);
    expect(tester.getRect(surface), entering);
  });

  testWidgets(
    'unavailable station keeps its reason and cannot select or dismiss',
    (tester) async {
      shell.state.betaUnavailable = true;
      await shell.mount(tester);
      await tester.tap(button);
      await settle(tester);
      final beta = find.byKey(const ValueKey('site-option-beta'));
      expect(tester.widget<ListTile>(beta).enabled, isFalse);
      expect(find.text('运行时未安装'), findsOneWidget);
      await tester.tap(beta);
      await settle(tester);
      expect(dialog, findsOneWidget);
      expect(shell.state.selectedSite?.key, 'alpha');
      tester.view.physicalSize = const Size(760, 560);
      await settle(tester);
      final bounds = tester.getRect(surface);
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.top, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(760));
      expect(bounds.bottom, lessThanOrEqualTo(560));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unconfigured shell keeps station button disabled', (
    tester,
  ) async {
    shell = (await tester.runAsync(() async {
      await shell.dispose();
      return fixture.StationFixture.create(empty: true);
    }))!;
    await shell.mount(tester);
    final emptyButton = find.widgetWithText(TextButton, '选择站点');
    expect(tester.widget<TextButton>(emptyButton).onPressed, isNull);
    await tester.tap(emptyButton);
    await settle(tester);
    expect(dialog, findsNothing);
  });
}
