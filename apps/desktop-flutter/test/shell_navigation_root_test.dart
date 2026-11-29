import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/following_page.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/live_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/ui/tmdb_episode_detail.dart';

import 'site_picker_origin_visual_test.dart' show StationFixture;
import 'support/widget_settle.dart';
import 'support/detail_test_seams.dart' show MemoryOnlyLogService;

class _ProductionState extends AppState {
  _ProductionState(AppPaths paths)
    : super(paths: paths, log: MemoryOnlyLogService(), warmAutoRoutes: false);

  String mode = 'dark';
  int clearDetailCalls = 0;

  @override
  void clearDetail() {
    clearDetailCalls++;
    super.clearDetail();
  }

  @override
  String get themeMode => mode;

  @override
  bool get externalMetaEnabled => false;

  @override
  Future<void> bootstrap() async {}

  @override
  Future<void> startupConfigRefresh() async {}

  @override
  Future<void> maybeAutoCheckForUpdates() async {}

  @override
  Future<bool> setThemeMode(String value) async {
    mode = value;
    notifyListeners();
    return true;
  }
}

Future<StationFixture> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('window_manager'),
    (call) async => switch (call.method) {
      'isFullScreen' || 'isMaximized' => false,
      _ => null,
    },
  );
  final fixture = (await tester.runAsync(StationFixture.create))!;
  addTearDown(fixture.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      builder: (context, child) => ShellNavigationHost(child: child!),
      home: AppShell(state: fixture.state, startup: const StartupArguments()),
    ),
  );
  await settle(tester);
  return fixture;
}

Future<void> _open(WidgetTester tester) async {
  final context = tester.element(find.byType(AppShell));
  unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ShellNavigationPage(
          child: Scaffold(body: Text('eligible route')),
        ),
      ),
    ),
  );
  await settle(tester);
}

Future<void> _select(WidgetTester tester, int index) async {
  await tester.tap(find.byKey(ValueKey('shell-dock-item-$index')));
  await settle(tester);
}

void main() {
  for (final innerDetail in [false, true]) {
    testWidgets(
      'actual rootNavigator episode exits nested AppShell innerDetail=$innerDetail',
      (tester) async {
        final fixture = await _mount(tester);
        await tester.pumpWidget(const SizedBox());
        final state = _ProductionState(fixture.state.paths);
        addTearDown(state.dispose);
        final outer = GlobalKey<NavigatorState>();
        final inner = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            navigatorKey: outer,
            builder: (context, child) => ShellNavigationHost(child: child!),
            home: const Scaffold(body: Text('outer startup')),
          ),
        );
        unawaited(
          outer.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => Navigator(
                key: inner,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('inner startup')),
                ),
              ),
            ),
          ),
        );
        await settle(tester);
        final outerAnchor = ModalRoute.of(inner.currentContext!)!;
        unawaited(
          inner.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  AppShell(state: state, startup: const StartupArguments()),
            ),
          ),
        );
        await settle(tester);
        final shellState = tester.state(find.byType(AppShell));
        final shellContext = tester.element(find.byType(AppShell));
        final shellRoute = ModalRoute.of(shellContext)!;
        expect(shellRoute.isFirst, isFalse);
        expect(outerAnchor.isFirst, isFalse);
        if (innerDetail) await _open(tester);
        final origin = innerDetail
            ? tester.element(find.text('eligible route'))
            : shellContext;
        unawaited(
          showTmdbEpisodeDetails(
            origin,
            card: const TmdbEpisodeCard(
              number: 1,
              title: 'nested real episode',
            ),
          ),
        );
        await settle(tester);
        final episode = find.byKey(const ValueKey('tmdb-episode-details'));
        expect(episode, findsOneWidget);
        expect(Navigator.of(tester.element(episode)), same(outer.currentState));
        expect(shellRoute.isCurrent, !innerDetail);
        await _select(tester, 4);
        expect(episode, findsNothing);
        expect(find.byType(HistoryPage), findsOneWidget);
        expect(find.text('eligible route'), findsNothing);
        expect(tester.state(find.byType(AppShell)), same(shellState));
        expect(
          ModalRoute.of(tester.element(find.byType(AppShell))),
          same(shellRoute),
        );
        expect(
          Navigator.of(tester.element(find.byType(AppShell))),
          same(inner.currentState),
        );
        expect(outerAnchor.isCurrent, isTrue);
        expect(shellRoute.isCurrent, isTrue);
        expect(state.clearDetailCalls, 1);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'actual AppShell routes all eight detail selections through original handler',
    (tester) async {
      await _mount(tester);
      final rootState = tester.state(find.byType(AppShell));
      final rootContext = tester.element(find.byType(AppShell));
      final navigator = Navigator.of(rootContext);
      final route = ModalRoute.of(rootContext);
      final destinations = <Type>[
        HomePage,
        BrowsePage,
        LivePage,
        SearchPage,
        HistoryPage,
        FavoritesPage,
        FollowingPage,
        SettingsPage,
      ];
      for (var index = 0; index < 8; index++) {
        await _open(tester);
        expect(find.byType(ShellDock), findsOneWidget);
        await _select(tester, index);
        expect(find.text('eligible route'), findsNothing);
        expect(find.byType(destinations[index]), findsOneWidget);
        expect(
          tester.widget<ShellDock>(find.byType(ShellDock)).selectedIndex,
          index,
        );
        expect(tester.state(find.byType(AppShell)), same(rootState));
        final currentContext = tester.element(find.byType(AppShell));
        expect(Navigator.of(currentContext), same(navigator));
        expect(ModalRoute.of(currentContext), same(route));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'detail exit resets pending search and preserves settings reentry policy',
    (tester) async {
      await _mount(tester);
      tester
          .widget<HomePage>(find.byType(HomePage))
          .onSearch('fixture keyword');
      await settle(tester);
      expect(
        tester.widget<SearchPage>(find.byType(SearchPage)).initialKeyword,
        'fixture keyword',
      );
      await _open(tester);
      await _select(tester, 3);
      expect(
        tester.widget<SearchPage>(find.byType(SearchPage)).initialKeyword,
        isNull,
      );
      await _select(tester, 7);
      final firstKey = tester
          .widget<SettingsPage>(find.byType(SettingsPage))
          .key;
      await tester.tap(
        find.byKey(const ValueKey('settings-category-playback')),
      );
      await settle(tester);
      await _open(tester);
      await _select(tester, 7);
      expect(
        tester.widget<SettingsPage>(find.byType(SettingsPage)).key,
        firstKey,
      );
      expect(
        find.byKey(const ValueKey('settings-category-content-playback')),
        findsOneWidget,
      );
      await _select(tester, 0);
      await _open(tester);
      await _select(tester, 7);
      expect(
        tester.widget<SettingsPage>(find.byType(SettingsPage)).key,
        isNot(firstKey),
      );
      expect(
        find.byKey(const ValueKey('settings-category-content-preferences')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WebHtvApp owns host above Navigator and preserves session through theme change',
    (tester) async {
      final fixture = await _mount(tester);
      await tester.pumpWidget(const SizedBox());
      final state = _ProductionState(fixture.state.paths);
      await tester.pumpWidget(WebHtvApp(stateFactory: () => state));
      await settle(tester);
      final navigator = Navigator.of(tester.element(find.byType(AppShell)));
      final rootState = tester.state(find.byType(AppShell));
      expect(find.byType(ShellNavigationHost), findsOneWidget);
      await _open(tester);
      await state.setThemeMode('light');
      await settle(tester);
      expect(find.byType(ShellDock), findsOneWidget);
      await _select(tester, 0);
      expect(find.byType(HomePage), findsOneWidget);
      expect(
        Navigator.of(tester.element(find.byType(AppShell))),
        same(navigator),
      );
      expect(tester.state(find.byType(AppShell)), same(rootState));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
