import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/shell_dock_auto_hide.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/theme.dart';

final _dock = find.byType(ShellDock);
Finder _item(int index) => find.byKey(ValueKey('shell-dock-item-$index'));

class _Root extends StatefulWidget {
  const _Root({super.key});

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  int selected = 0;
  int updates = 2;
  bool bound = true;
  final events = <String>[];

  void update(VoidCallback change) => setState(change);

  @override
  Widget build(BuildContext context) {
    final child = Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          Text('root-$selected'),
          const Positioned.fill(child: ShellNavigationDock()),
        ],
      ),
    );
    if (!bound) return child;
    return ShellNavigationBinding(
      selectedIndex: selected,
      updateCount: updates,
      onReturnToRoot: () => events.add('cleanup'),
      onDestinationSelected: (index) {
        events.add('select-$index');
        setState(() => selected = index);
      },
      child: child,
    );
  }
}

Widget _detail(String name) => ShellNavigationPage(
  child: Scaffold(
    appBar: AppBar(title: Text(name)),
    body: Builder(
      builder: (context) => Text(
        'tail-${ShellNavigationPage.bottomInsetOf(context)}',
        key: const ValueKey('tail'),
      ),
    ),
  ),
);

Future<void> _mount(
  WidgetTester tester,
  GlobalKey<_RootState> root,
  GlobalKey<NavigatorState> nav, {
  bool host = true,
  bool nested = false,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      navigatorKey: nested ? null : nav,
      builder: (context, child) =>
          host ? ShellNavigationHost(child: child!) : child!,
      home: nested
          ? Navigator(
              key: nav,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('startup')),
              ),
            )
          : const Scaffold(body: Text('startup')),
    ),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(builder: (_) => _Root(key: root)),
  );
  await tester.pumpAndSettle();
}

Future<void> _push(
  WidgetTester tester,
  NavigatorState nav,
  Widget child,
) async {
  unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => child)));
  await tester.pumpAndSettle();
}

class _PendingPopRoute extends MaterialPageRoute<void> {
  _PendingPopRoute(this.gate) : super(builder: (_) => _detail('pending'));

  final Completer<RoutePopDisposition> gate;

  @override
  Future<RoutePopDisposition> willPop() => gate.future;
}

void main() {
  testWidgets('host binding mirrors state without replacing the Dock state', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav);
    final state = tester.state(_dock);
    expect(tester.widget<ShellDock>(_dock).updateCount, 2);
    root.currentState!.update(() {
      root.currentState!.selected = 6;
      root.currentState!.updates = 7;
    });
    await tester.pumpAndSettle();
    expect(tester.widget<ShellDock>(_dock).selectedIndex, 6);
    expect(tester.widget<ShellDock>(_dock).updateCount, 7);
    expect(tester.state(_dock), same(state));
    expect(find.byType(ShellDockAutoHide), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final nested in [false, true]) {
    testWidgets('unwinds exact nonfirst root with nested Navigator=$nested', (
      tester,
    ) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav, nested: nested);
      final rootState = root.currentState!;
      final rootRoute = ModalRoute.of(root.currentContext!)!;
      expect(rootRoute.isFirst, isFalse);
      await _push(tester, nav.currentState!, _detail('source'));
      await _push(tester, nav.currentState!, _detail('person'));
      expect(find.text('tail-96.0'), findsOneWidget);
      expect(_dock, findsOneWidget);
      rootState.update(() => rootState.updates = 9);
      await tester.pumpAndSettle();
      expect(tester.widget<ShellDock>(_dock).updateCount, 9);
      await tester.tap(_item(3));
      await tester.pumpAndSettle();
      expect(find.text('root-3'), findsOneWidget);
      expect(find.text('person'), findsNothing);
      expect(root.currentState, same(rootState));
      expect(ModalRoute.of(root.currentContext!), same(rootRoute));
      expect(rootState.events, ['cleanup', 'select-3']);
      expect(rootRoute.isCurrent, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'same destination returns root but root selection skips cleanup',
    (tester) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav);
      await tester.tap(_item(0));
      await tester.pumpAndSettle();
      expect(root.currentState!.events, ['select-0']);
      await _push(tester, nav.currentState!, _detail('source'));
      await tester.tap(_item(0));
      await tester.pumpAndSettle();
      expect(root.currentState!.events, ['select-0', 'cleanup', 'select-0']);
      expect(find.text('root-0'), findsOneWidget);
    },
  );

  testWidgets(
    'normal native back preserves state without intentional exit cleanup',
    (tester) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav);
      await _push(tester, nav.currentState!, _detail('source'));
      await _push(tester, nav.currentState!, _detail('person'));
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('source'), findsOneWidget);
      expect(root.currentState!.events, isEmpty);
      expect(find.text('tail-96.0'), findsOneWidget);
    },
  );

  testWidgets('standalone binding keeps root dock but detail has zero inset', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav, host: false);
    expect(_dock, findsOneWidget);
    await _push(tester, nav.currentState!, _detail('unbound detail'));
    expect(_dock, findsNothing);
    expect(find.text('tail-0.0'), findsOneWidget);
  });

  testWidgets('unbound host is layout-equivalent and creates no Dock', (
    tester,
  ) async {
    final child = SizedBox(key: GlobalKey(), width: 123, height: 147);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => ShellNavigationHost(child: child!),
        home: Center(child: ShellNavigationPage(child: child)),
      ),
    );
    expect(tester.getSize(find.byKey(child.key!)), const Size(123, 147));
    expect(_dock, findsNothing);
    expect(find.byType(Stack), findsNothing);
  });

  testWidgets('binding detach and reattach update active detail inset safely', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav);
    await _push(tester, nav.currentState!, _detail('source'));
    root.currentState!.update(() => root.currentState!.bound = false);
    await tester.pumpAndSettle();
    expect(find.text('tail-0.0'), findsOneWidget);
    expect(_dock, findsNothing);
    root.currentState!.update(() => root.currentState!.bound = true);
    await tester.pumpAndSettle();
    expect(find.text('tail-96.0'), findsOneWidget);
    expect(_dock, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('modal and player do not expose underlying shared Dock', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav);
    await _push(tester, nav.currentState!, _detail('source'));
    tester.view.physicalSize = const Size(420, 800);
    await tester.pumpAndSettle();
    final detailContext = tester.element(find.byKey(const ValueKey('tail')));
    final dockState = tester.state(_dock);
    final autoHideState = tester.state(find.byType(ShellDockAutoHide));
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: _dock, matching: find.byType(Scrollable)).first,
        )
        .position;
    scroll.jumpTo(scroll.maxScrollExtent / 2);
    final activate = tester.widget<ShellDock>(_dock).onDestinationSelected;
    tester
        .widget<InkWell>(
          find.descendant(of: _item(4), matching: find.byType(InkWell)),
        )
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    final focus = FocusManager.instance.primaryFocus;
    final offset = scroll.pixels;
    expect(offset, greaterThan(0));
    unawaited(
      showDialog<void>(
        context: detailContext,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.state(_dock), same(dockState));
    expect(tester.state(find.byType(ShellDockAutoHide)), same(autoHideState));
    expect(_item(0).hitTestable(), findsNothing);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot(startsWith('Dock ')),
    );
    activate(7);
    await tester.pump();
    expect(root.currentState!.events, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot(startsWith('Dock ')),
    );
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(tester.state(_dock), same(dockState));
    expect(tester.state(find.byType(ShellDockAutoHide)), same(autoHideState));
    expect(scroll.pixels, offset);
    expect(FocusManager.instance.primaryFocus, same(focus));
    await _push(
      tester,
      nav.currentState!,
      const Scaffold(body: Text('player')),
    );
    expect(find.text('player'), findsOneWidget);
    expect(_dock, findsNothing);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('source'), findsOneWidget);
    expect(_dock, findsOneWidget);
  });

  testWidgets(
    'ancestor navigator veto cannot switch nested root and can be retried',
    (tester) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav, nested: true);
      final context = root.currentContext!;
      final outer = Navigator.of(context, rootNavigator: true);
      var canPop = false;
      late StateSetter updatePop;
      unawaited(
        outer.push(
          MaterialPageRoute<void>(
            builder: (_) => StatefulBuilder(
              builder: (_, update) {
                updatePop = update;
                return PopScope<void>(
                  canPop: canPop,
                  child: _detail('ancestor veto'),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_item(4));
      await tester.pumpAndSettle();
      expect(find.text('ancestor veto'), findsOneWidget);
      expect(root.currentState!.events, isEmpty);
      updatePop(() => canPop = true);
      await tester.pumpAndSettle();
      tester
          .widget<InkWell>(
            find.descendant(of: _item(4), matching: find.byType(InkWell)),
          )
          .focusNode!
          .requestFocus();
      await tester.pumpAndSettle();
      expect(_item(4).hitTestable(), findsOneWidget);
      await tester.tap(_item(4));
      await tester.pumpAndSettle();
      expect(find.text('root-4'), findsOneWidget);
      expect(root.currentState!.events, ['cleanup', 'select-4']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'saved nested root command cannot dismiss covering ancestor modal',
    (tester) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav, nested: true);
      final activate = tester.widget<ShellDock>(_dock).onDestinationSelected;
      unawaited(
        showDialog<void>(
          context: root.currentContext!,
          builder: (_) => const AlertDialog(content: Text('ancestor modal')),
        ),
      );
      await tester.pumpAndSettle();
      activate(4);
      await tester.pumpAndSettle();
      expect(find.text('ancestor modal'), findsOneWidget);
      expect(root.currentState!.events, isEmpty);
      expect(root.currentState!.selected, 0);
    },
  );

  testWidgets('pending ancestor pop cannot invoke disposed nested binding', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav, nested: true);
    final state = root.currentState!;
    final outer = Navigator.of(root.currentContext!, rootNavigator: true);
    final gate = Completer<RoutePopDisposition>();
    unawaited(outer.push(_PendingPopRoute(gate)));
    await tester.pumpAndSettle();
    await tester.tap(_item(4));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    gate.complete(RoutePopDisposition.pop);
    await tester.pump(const Duration(seconds: 3));
    expect(state.events, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid activation runs only one unwind and destination handler', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav);
    await _push(tester, nav.currentState!, _detail('source'));
    final activate = tester.widget<ShellDock>(_dock).onDestinationSelected;
    activate(4);
    activate(5);
    await tester.pumpAndSettle();
    expect(root.currentState!.events, ['cleanup', 'select-4']);
  });

  testWidgets(
    'vetoed pop never switches underlying destination or clears state',
    (tester) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav);
      await _push(
        tester,
        nav.currentState!,
        PopScope<void>(canPop: false, child: _detail('veto')),
      );
      await tester.tap(_item(2));
      await tester.pumpAndSettle();
      expect(find.text('veto'), findsOneWidget);
      expect(root.currentState!.events, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('late native pop completion cannot call disposed binding', (
    tester,
  ) async {
    final root = GlobalKey<_RootState>();
    final nav = GlobalKey<NavigatorState>();
    await _mount(tester, root, nav);
    final rootState = root.currentState!;
    final gate = Completer<RoutePopDisposition>();
    unawaited(nav.currentState!.push(_PendingPopRoute(gate)));
    await tester.pumpAndSettle();
    await tester.tap(_item(7));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    gate.complete(RoutePopDisposition.pop);
    await tester.pump(const Duration(seconds: 3));
    expect(rootState.events, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'saved detail callbacks cannot run after binding or host disposal',
    (tester) async {
      final root = GlobalKey<_RootState>();
      final nav = GlobalKey<NavigatorState>();
      await _mount(tester, root, nav);
      final rootState = root.currentState!;
      await _push(tester, nav.currentState!, _detail('source'));
      final activate = tester.widget<ShellDock>(_dock).onDestinationSelected;
      await tester.pumpWidget(const SizedBox());
      activate(7);
      await tester.pump(const Duration(seconds: 3));
      expect(rootState.events, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
