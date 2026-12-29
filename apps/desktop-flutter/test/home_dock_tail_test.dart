import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/home_cards.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'support/detail_test_seams.dart';
import 'support/widget_settle.dart';

class _TailState extends AppState {
  _TailState({required super.paths}) : super(log: MemoryOnlyLogService());

  final site = Site(
    key: 'tail',
    name: 'Tail fixture',
    type: 1,
    api: 'https://fixture.invalid/api',
  );
  bool paged = false;
  Completer<void>? hotReady;
  bool empty = false;
  int loadMoreCalls = 0;

  @override
  AppConfig? get config => AppConfig(sites: [site]);
  @override
  bool get hasConfig => true;
  @override
  Site? get selectedSite => site;
  @override
  bool get externalMetaEnabled => false;
  @override
  String? get selectedTypeId => paged ? 'movie' : null;
  @override
  SiteResult? get homeResult => SiteResult(
    classes: const [VodClass(typeId: 'movie', typeName: 'Movies')],
    list: empty
        ? const []
        : List.generate(
            36,
            (index) => Vod(vodId: 'v$index', vodName: 'Fixture $index'),
          ),
  );
  @override
  SiteResult? get categoryResult => homeResult;
  @override
  bool get categoryHasMore => paged;
  @override
  Future<void> loadMoreCategory() async => loadMoreCalls++;
  @override
  void enterCurrentVod() {}
  @override
  Future<void> loadHome(Site site) async {}
  @override
  Future<List<SearchSuggestItem>> homeHotRank(HotRankCategory category) async {
    final gate = hotReady;
    if (gate == null) return const [];
    await gate.future;
    return List.generate(
      30,
      (i) => SearchSuggestItem(title: '${category.name}热门$i'),
    );
  }
}

void main() {
  late Directory temp;
  late _TailState state;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('home-dock-tail-');
    state = _TailState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'cache': '${temp.path}/cache',
          'data': '${temp.path}/data',
          'state': '${temp.path}/state',
        },
      ),
    );
    await state.bootstrap();
    for (var index = 0; index < 36; index++) {
      state.database!.upsertHistory(
        siteKey: 'tail',
        vodId: 'v$index',
        vodName: 'History $index',
        flag: 'line',
        episodeName: 'Episode 1',
        episodeId: 'e$index',
        positionMs: 1000,
        durationMs: 10000,
        sourceKey: state.activeSourceKey,
      );
      state.database!.upsertFavorite(
        kind: 'vod',
        siteKey: 'tail',
        targetId: 'v$index',
        title: 'Favorite $index',
      );
    }
  });

  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester,
    Widget page, {
    bool scoped = true,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(
                child: scoped
                    ? ShellDockInsets(
                        bottom: kShellDockContentClearance,
                        child: page,
                      )
                    : page,
              ),
              if (scoped)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: kShellDockBottomGap,
                  child: Center(
                    child: ShellDock(
                      selectedIndex: 0,
                      onDestinationSelected: (_) {},
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
  }

  ScrollableState scrollOf(WidgetTester tester, Finder area) =>
      tester.state<ScrollableState>(
        find.descendant(of: area, matching: find.byType(Scrollable)).first,
      );

  Finder cards(String prefix) => find.byWidgetPredicate(
    (widget) =>
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value.startsWith(prefix),
  );

  void expectFullViewport(WidgetTester tester, Finder area) {
    final viewport = find
        .descendant(of: area, matching: find.byType(Viewport))
        .first;
    expect(tester.getRect(viewport).bottom, 800);
  }

  Future<void> expectMidScrollBehindDock(
    WidgetTester tester,
    Finder area,
    Finder items,
  ) async {
    final scroll = scrollOf(tester, area);
    scroll.position.jumpTo(scroll.position.maxScrollExtent / 2);
    await tester.pump();
    expectFullViewport(tester, area);
    final dock = tester.getRect(find.byType(ShellDock));
    expect(
      items.evaluate().any(
        (element) =>
            tester.getRect(find.byWidget(element.widget)).overlaps(dock),
      ),
      isTrue,
      reason: 'Real cards continue through the Dock band at ordinary scroll',
    );
  }

  testWidgets('首页三榜同时到达时不创建远离首屏的海报，滚动后仍可用', (tester) async {
    final gate = state.hotReady = Completer<void>();
    await mount(
      tester,
      HomePage(
        state: state,
        onOpenBrowse: () {},
        onOpenHistory: () {},
        onOpenFollowing: () {},
        onImportConfig: () {},
        onSearch: (_) {},
        heroImageLoader: (_, _) async => null,
      ),
    );
    final all = find.byType(HomeRailView, skipOffstage: false);
    expect(all, findsOneWidget);
    final firstRailCards = find.descendant(
      of: all.first,
      matching: find.byType(HomePosterCard, skipOffstage: false),
      skipOffstage: false,
    );
    final before = tester.widgetList<HomePosterCard>(firstRailCards).toList();
    expect(before, isNotEmpty);
    gate.complete();
    await tester.idle();
    await tester.pump();
    expect(all, findsNWidgets(4));
    final after = tester.widgetList<HomePosterCard>(firstRailCards).toList();
    expect(after.map((c) => c.item.key), before.map((c) => c.item.key));
    final rebuilt = after.where((card) => !before.contains(card)).length;
    expect(rebuilt, 0, reason: '三榜返回时不重建已有的 ${before.length} 张未变海报');
    final area = find.byKey(const ValueKey('home-scroll'));
    final position = scrollOf(tester, area).position;
    final rails = tester.widgetList<HomeRailView>(all);
    expect(rails.skip(1).map((view) => view.rail.items.length), [30, 30, 30]);
    final last = find.byKey(
      const ValueKey('home-rail-sliver-hotVariety'),
      skipOffstage: false,
    );
    final posters = find.descendant(
      of: last,
      skipOffstage: false,
      matching: find.byType(HomePosterCard, skipOffstage: false),
    );
    final bottom = tester.getBottomLeft(area).dy;
    final distance = tester.getTopLeft(all.last).dy - bottom;
    expect(distance, greaterThan(250));
    expect(posters, findsNothing);
    final extent = position.maxScrollExtent;
    // 真正派发滚轮：最后一行进入预取区但还没露头时，海报就应挂载。
    await tester.sendEventToBinding(
      PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        position: tester.getCenter(area),
        scrollDelta: Offset(0, distance - 100),
      ),
    );
    await tester.pump();
    expect(position.pixels, greaterThan(0));
    expect(tester.getTopLeft(all.last).dy, greaterThan(bottom));
    expect(posters, findsWidgets);
    position.jumpTo(extent);
    await settle(tester);
    expect(posters, findsWidgets);
    expect(position.maxScrollExtent, extent);
    final row = scrollOf(tester, last).position;
    row.jumpTo(240);
    await tester.pump();
    position.jumpTo(0);
    await settle(tester);
    position.jumpTo(extent);
    await settle(tester);
    expect(scrollOf(tester, last).position.pixels, 240);
  });

  for (final scoped in [false, true]) {
    testWidgets('Home final sliver adds only scoped tail: $scoped', (
      tester,
    ) async {
      var openedHistory = 0;
      await mount(
        tester,
        HomePage(
          state: state,
          onOpenBrowse: () {},
          onOpenHistory: () => openedHistory++,
          onOpenFollowing: () {},
          onImportConfig: () {},
          onSearch: (_) {},
          heroImageLoader: (_, _) async => null,
        ),
        scoped: scoped,
      );
      final area = find.byKey(const ValueKey('home-scroll'));
      final view = tester.widget<CustomScrollView>(area);
      final tail = view.slivers.last as SliverToBoxAdapter;
      expect(
        (tail.child! as SizedBox).height,
        AppSpace.xxl + (scoped ? kShellDockContentClearance : 0),
      );
      expectFullViewport(tester, area);
      final scroll = scrollOf(tester, area);
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await settle(tester);
      final rail = find.byType(HomeRailView).last;
      if (scoped) {
        expect(
          tester.getRect(rail).bottom,
          lessThanOrEqualTo(tester.getRect(find.byType(ShellDock)).top),
        );
      }
      final action = find.descendant(of: rail, matching: find.text('查看全部'));
      expect(action.hitTestable(), findsOneWidget);
      await tester.tap(action);
      expect(openedHistory, 1);
    });

    testWidgets('Browse tail follows pagination footer: $scoped', (
      tester,
    ) async {
      state.paged = true;
      await mount(tester, BrowsePage(state: state), scoped: scoped);
      final area = find.descendant(
        of: find.byType(BrowsePage),
        matching: find.byType(CustomScrollView),
      );
      final view = tester.widget<CustomScrollView>(area);
      final tail = view.slivers.last as SliverToBoxAdapter;
      expect(
        tail.child,
        isA<SizedBox>(),
        reason: 'The end clearance must follow, not replace, pagination',
      );
      expect((tail.child! as SizedBox).height, scoped ? 96 : 0);
      expectFullViewport(tester, area);
      if (scoped) {
        await expectMidScrollBehindDock(tester, area, cards('vod-card-'));
      }
      final scroll = scrollOf(tester, area);
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await settle(tester);
      final footer = find.byKey(const ValueKey('category-load-more'));
      if (scoped) {
        expect(
          tester.getRect(footer).bottom,
          lessThanOrEqualTo(tester.getRect(find.byType(ShellDock)).top),
        );
      }
      expect(footer.hitTestable(), findsOneWidget);
      final calls = state.loadMoreCalls;
      await tester.tap(footer);
      expect(state.loadMoreCalls, greaterThan(calls));
    });

    for (final history in [true, false]) {
      final name = history ? 'history' : 'favorites';
      testWidgets('$name GridView tail and last pointer action: $scoped', (
        tester,
      ) async {
        await mount(
          tester,
          history ? HistoryPage(state: state) : FavoritesPage(state: state),
          scoped: scoped,
        );
        final area = find.byKey(ValueKey('$name-grid'));
        final grid = tester.widget<GridView>(area);
        expect(
          grid.padding!.resolve(TextDirection.ltr).bottom,
          AppSpace.lg + (scoped ? 96 : 0),
        );
        expectFullViewport(tester, area);
        final items = cards(history ? 'history-row-' : 'favorite-card-');
        if (scoped) await expectMidScrollBehindDock(tester, area, items);
        final scroll = scrollOf(tester, area);
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await settle(tester);
        var last = items.last;
        await tester.longPress(last);
        await settle(tester);
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await settle(tester);
        last = items.last;
        if (scoped) {
          expect(
            tester.getRect(last).bottom,
            lessThanOrEqualTo(tester.getRect(find.byType(ShellDock)).top),
          );
        }
        expect(last.hitTestable(), findsOneWidget);
        final count = history
            ? state.recentHistory().length
            : state.favorites().length;
        await tester.tap(last);
        await settle(tester);
        expect(
          history ? state.recentHistory().length : state.favorites().length,
          count - 1,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Empty Browse stays full height with scoped scroll tail', (
    tester,
  ) async {
    state.empty = true;
    await mount(tester, BrowsePage(state: state));
    expect(tester.getRect(find.byType(BrowsePage)).bottom, 800);
    final area = find.descendant(
      of: find.byType(BrowsePage),
      matching: find.byType(CustomScrollView),
    );
    expectFullViewport(tester, area);
  });
}
