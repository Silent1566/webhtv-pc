import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/epg.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/epg_service.dart';
import 'package:webhtv_pc/services/live_service.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/search_state.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/following_calendar_page.dart';
import 'package:webhtv_pc/ui/following_page.dart';
import 'package:webhtv_pc/ui/live_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/search_result_view.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/theme.dart';

const _size = Size(1280, 640);
const _clearance = 96.0;

class _HotFixture extends SearchSuggestService {
  @override
  Future<List<SearchSuggestItem>> hotRank(HotRankCategory category) async => [
    for (var i = 0; i < 30; i++) SearchSuggestItem(title: 'Hot $i'),
  ];

  @override
  Future<List<SearchSuggestItem>> suggest(String keyword) async => [
    for (var i = 0; i < 20; i++) SearchSuggestItem(title: 'Suggest $i'),
  ];
}

class _LiveFixture extends LiveService {
  @override
  Future<LiveLoadResult> load(
    LiveSource source, {
    bool useCache = true,
  }) async => LiveLoadResult(
    source: source,
    latency: Duration.zero,
    playlist: LivePlaylist(
      sourceName: source.name,
      epg: 'https://fixture.invalid/epg',
      groups: [
        for (var g = 0; g < 12; g++)
          LiveGroup(
            name: 'Group $g',
            channels: [
              LiveChannel(
                name: 'Channel $g',
                epgId: 'fixture',
                urls: [
                  for (var i = 0; i < 20; i++) 'https://fixture.invalid/$g/$i',
                ],
              ),
            ],
          ),
      ],
    ),
  );
}

class _EpgFixture extends EpgService {
  _EpgFixture({required super.cacheDir});

  @override
  Future<EpgLoadResult> load({
    required String url,
    List<LiveChannel> liveChannels = const [],
    String sourceName = '',
    bool forceRefresh = false,
  }) async => EpgLoadResult(
    url: url,
    fromCache: false,
    latency: Duration.zero,
    guide: EpgGuide(
      channels: {
        'fixture': EpgChannelGuide(
          channelId: 'fixture',
          programs: [
            for (var i = 0; i < 20; i++)
              EpgProgram(
                title: 'Program $i',
                startMs: i * 3600000,
                stopMs: (i + 1) * 3600000,
              ),
          ],
        ),
      },
      totalPrograms: 20,
      skippedPrograms: 0,
      sourceName: sourceName,
    ),
  );
}

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  double? bottom,
  Size size = _size,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: Scaffold(
        body: bottom == null
            ? child
            : ShellDockInsets(bottom: bottom, child: child),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

ScrollableState _scroll(WidgetTester tester, Finder region) =>
    tester.state<ScrollableState>(
      find.descendant(of: region, matching: find.byType(Scrollable)).first,
    );

Future<void> _end(WidgetTester tester, Finder region) async {
  final position = _scroll(tester, region).position;
  position.jumpTo(position.maxScrollExtent);
  await tester.pump();
}

void _aboveDock(WidgetTester tester, Finder action, {Size size = _size}) {
  expect(action, findsOneWidget);
  expect(
    tester.getRect(action).bottom,
    lessThanOrEqualTo(size.height - _clearance),
  );
  expect(action.hitTestable(), findsOneWidget);
}

MultiSiteSearchOutcome _results() {
  final result = MultiSiteSearchOutcome(
    runId: 1,
    keyword: 'Fixture',
    totalSites: 20,
    results: [
      for (var site = 0; site < 20; site++)
        SiteSearchEntry(
          siteKey: 's$site',
          siteName: 'Site $site',
          groups: const ['Fixture group'],
          hasMore: true,
          result: SiteResult(
            list: [
              for (var i = 0; i < 20; i++)
                Vod(vodId: 'v$i', vodName: 'Fixture $site-$i'),
            ],
          ),
        ),
    ],
  );
  result.finished = true;
  return result;
}

void main() {
  late AppState state;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('secondary-dock-tail-');
    final paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/logs',
      },
    );
    final epg = _EpgFixture(cacheDir: paths.cacheDir);
    final hot = _HotFixture();
    final live = _LiveFixture();
    addTearDown(() {
      epg.close();
      hot.close();
      live.close();
    });
    state = AppState(
      paths: paths,
      log: LogService(),
      searchSuggestService: hot,
      liveService: live,
      epgService: epg,
    );
    await state.bootstrap();
  });

  tearDown(() => state.dispose());

  void seedFollowing() {
    for (var i = 0; i < 12; i++) {
      final item = state.followFromDetail(
        site: Site(
          key: 'fixture',
          name: 'Fixture',
          type: 4,
          api: 'https://fixture.invalid/vod',
        ),
        vod: Vod(vodId: 'v$i', vodName: 'Series $i'),
        flag: 'Line',
        sourceFlag: 'Line',
        releasedEpisode: 12,
      )!;
      final now = DateTime.now();
      state.database!.upsertFollowing(
        item.copyWith(
          latestReleasedEpisode: 12,
          seasonReleasedEpisodes: 12,
          nextAirAtMs: DateTime(
            now.year,
            now.month,
            now.day,
            12,
          ).millisecondsSinceEpoch,
          status: FollowingStatus.returning,
        ),
      );
    }
    state.notifyListeners();
  }

  Future<void> seedLive() async {
    await state.importConfig(
      jsonEncode({
        'name': 'Dock fixture',
        'sites': [
          {
            'key': 'fixture',
            'name': 'Fixture',
            'type': 1,
            'api': 'https://fixture.invalid/vod',
          },
        ],
        'lives': [
          for (var i = 0; i < 20; i++)
            {
              'name': 'Source $i',
              'type': 1,
              'url': 'https://fixture.invalid/$i.m3u',
            },
        ],
      }),
      displayName: 'Dock fixture',
    );
  }

  testWidgets('hot grid gains only a scroll tail, not a smaller viewport', (
    tester,
  ) async {
    Future<void> mount(double? bottom) => _mount(
      tester,
      SearchPage(key: UniqueKey(), state: state, shellUnderlap: true),
      bottom: bottom,
    );
    await mount(null);
    final grid = find.byType(GridView);
    final base = _scroll(tester, grid).position;
    final viewport = base.viewportDimension;
    final top = tester.getTopLeft(grid);
    final originalGrid = tester.widget<GridView>(grid);
    final delegate =
        originalGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    final count = originalGrid.childrenDelegate.estimatedChildCount!;
    final rows = (count / delegate.crossAxisCount).ceil();
    final contentHeight =
        rows * delegate.mainAxisExtent! +
        (rows - 1) * delegate.mainAxisSpacing +
        (originalGrid.padding! as EdgeInsets).top;
    await mount(96);
    expect(_scroll(tester, grid).position.viewportDimension, viewport);
    expect(tester.getTopLeft(grid), top);
    expect((tester.widget<GridView>(grid).padding! as EdgeInsets).bottom, 96);
    expect(
      _scroll(tester, grid).position.maxScrollExtent,
      closeTo((contentHeight + 96 - viewport).clamp(0, double.infinity), .01),
    );
    await _end(tester, grid);
    final cards = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'search-hot-movie-',
          ),
    );
    _aboveDock(tester, cards.last);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search suggestions stay transient and have no dock tail', (
    tester,
  ) async {
    await _mount(
      tester,
      SearchPage(state: state, shellUnderlap: true),
      bottom: 96,
    );
    await tester.enterText(find.byType(TextField).first, 'Fixture');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final suggestions = find.ancestor(
      of: find.byKey(const ValueKey('search-suggest-0')),
      matching: find.byType(ListView),
    );
    expect(suggestions, findsOneWidget);
    expect(tester.widget<ListView>(suggestions).padding, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'merged and grouped results expose last cards and paging footer',
    (tester) async {
      var selected = '';
      var loaded = 0;
      final outcome = _results();
      await _mount(
        tester,
        SearchResultView(
          outcome: outcome,
          keyPrefix: 'tail',
          showSimilarity: false,
          showSummary: false,
          itemKeyOf: (site, id) => '$site-$id',
          onTapItem: (site, vod) => selected = '$site-${vod.vodId}',
          onLoadMore: (_) async {
            loaded++;
            return false;
          },
        ),
        bottom: 96,
      );
      final result = find.byKey(const ValueKey('tail-result-list'));
      await _end(tester, result);
      _aboveDock(tester, find.byKey(const ValueKey('tail-all-paging-hint')));
      final lastCard = find.byKey(const ValueKey('s19-v19'));
      _aboveDock(tester, lastCard);
      await tester.tap(lastCard);
      expect(selected, 's19-v19');
      final siteList = find.ancestor(
        of: find.byKey(const ValueKey('tail-site-all')),
        matching: find.byType(ListView),
      );
      await _end(tester, siteList);
      final lastSite = find.byKey(const ValueKey('tail-site-s19'));
      _aboveDock(tester, lastSite);
      await tester.tap(lastSite);
      await tester.pump();
      await _end(tester, result);
      _aboveDock(tester, find.byKey(const ValueKey('s19-v19')));
      final footer = find.byKey(const ValueKey('tail-load-more'));
      _aboveDock(tester, footer);
      final beforeTap = loaded;
      await tester.tap(footer);
      await tester.pump();
      expect(loaded, beforeTap + 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'standalone result view and explicit zero scope have identical metrics',
    (tester) async {
      final outcome = _results();
      Future<void> mount(double? bottom) => _mount(
        tester,
        SearchResultView(
          key: UniqueKey(),
          outcome: outcome,
          keyPrefix: 'zero',
          itemKeyOf: (site, id) => '$site-$id',
          onTapItem: (_, _) {},
          contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 20),
        ),
        bottom: bottom,
      );
      await mount(null);
      final result = find.byKey(const ValueKey('zero-result-list'));
      final base = _scroll(tester, result).position;
      final metrics = (base.viewportDimension, base.maxScrollExtent);
      await mount(0);
      final zero = _scroll(tester, result).position;
      expect((zero.viewportDimension, zero.maxScrollExtent), metrics);
      expect(
        tester.widget<ListView>(result).padding,
        const EdgeInsets.fromLTRB(8, 12, 8, 20),
      );
    },
  );

  testWidgets(
    'following list keeps top and viewport while last menu clears dock',
    (tester) async {
      seedFollowing();
      Future<void> mount(double? bottom) => _mount(
        tester,
        FollowingPage(key: UniqueKey(), state: state, shellUnderlap: true),
        bottom: bottom,
      );
      await mount(null);
      final list = find.byKey(const ValueKey('following-list'));
      final base = _scroll(tester, list).position;
      final metrics = (base.viewportDimension, base.maxScrollExtent);
      final top = tester.getTopLeft(list);
      await mount(96);
      final padded = _scroll(tester, list).position;
      expect(padded.viewportDimension, metrics.$1);
      expect(padded.maxScrollExtent, metrics.$2 + 96);
      expect(tester.getTopLeft(list), top);
      await _end(tester, list);
      final last = find
          .byWidgetPredicate(
            (widget) =>
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'following-menu-',
                ) &&
                widget is PopupMenuButton<String>,
          )
          .last;
      _aboveDock(tester, last);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(find.text('取消追剧'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'calendar main list adds tail and standalone calendar stays zero',
    (tester) async {
      seedFollowing();
      Future<void> mount(double? bottom) => _mount(
        tester,
        FollowingCalendarView(key: UniqueKey(), state: state),
        bottom: bottom,
      );
      await mount(null);
      final list = find.byKey(const ValueKey('calendar-list'));
      final base = _scroll(tester, list).position;
      final metrics = (base.viewportDimension, base.maxScrollExtent);
      final padding = tester.widget<ListView>(list).padding;
      await mount(0);
      expect(tester.widget<ListView>(list).padding, padding);
      await mount(96);
      final padded = _scroll(tester, list).position;
      expect(padded.viewportDimension, metrics.$1);
      expect(padded.maxScrollExtent, closeTo(metrics.$2 + 96, .01));
      await _end(tester, list);
      final last = find
          .byWidgetPredicate(
            (widget) =>
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'calendar-entry-',
                ),
          )
          .last;
      _aboveDock(tester, last);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings body and vertical category rail have independent tails',
    (tester) async {
      const size = Size(1280, 400);
      Future<void> mount(double? bottom) => _mount(
        tester,
        SettingsPage(key: UniqueKey(), state: state, shellUnderlap: true),
        bottom: bottom,
        size: size,
      );
      await mount(null);
      final body = find.byKey(
        const ValueKey('settings-category-content-preferences'),
      );
      final nav = find.byType(SingleChildScrollView).first;
      final bodyBase = _scroll(tester, body).position;
      final metrics = (bodyBase.viewportDimension, bodyBase.maxScrollExtent);
      final navExtent = _scroll(tester, nav).position.maxScrollExtent;
      await mount(96);
      expect(_scroll(tester, body).position.viewportDimension, metrics.$1);
      expect(_scroll(tester, body).position.maxScrollExtent, metrics.$2 + 96);
      expect(_scroll(tester, nav).position.maxScrollExtent, navExtent + 96);
      await _end(tester, body);
      final lastAction = find.byKey(const ValueKey('settings-search-thread'));
      _aboveDock(tester, lastAction, size: size);
      await tester.tap(lastAction);
      await tester.pumpAndSettle();
      expect(find.text('搜索线程'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      final offset = _scroll(tester, body).position.pixels;
      await _end(tester, nav);
      final maintenance = find.byKey(
        const ValueKey('settings-category-maintenance'),
      );
      _aboveDock(tester, maintenance, size: size);
      await tester.tap(maintenance);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('settings-category-content-maintenance')),
        findsOneWidget,
      );
      _scroll(tester, nav).position.jumpTo(0);
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('settings-category-preferences')),
      );
      await tester.pump();
      await tester.pump();
      expect(_scroll(tester, body).position.pixels, offset);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'live source channel group EPG and line panes clear dock independently',
    (tester) async {
      await tester.runAsync(seedLive);
      await _mount(
        tester,
        LivePage(state: state, shellUnderlap: true),
        bottom: 96,
      );
      final sources = find.ancestor(
        of: find.text('Source 0'),
        matching: find.byType(ListView),
      );
      expect(
        (tester.widget<ListView>(sources).padding! as EdgeInsets).bottom,
        96,
      );
      await _end(tester, sources);
      _aboveDock(tester, find.text('Source 19'));
      await tester.tap(find.text('Source 19'));
      await tester.pump();
      await tester.pump();
      final channels = find.byKey(const ValueKey('live-channel-list'));
      await _end(tester, channels);
      final lastDetails = find.byTooltip('详情与节目单 Channel 11');
      _aboveDock(tester, lastDetails);
      await tester.tap(lastDetails);
      await tester.pump();
      final epg = find.ancestor(
        of: find.text('Program 0'),
        matching: find.byType(ListView),
      );
      await _end(tester, epg);
      _aboveDock(tester, find.text('Program 19'));
      await tester.tap(find.text('线路'));
      await tester.pumpAndSettle();
      final lines = find.ancestor(
        of: find.text('线路 1'),
        matching: find.byType(ListView),
      );
      await _end(tester, lines);
      _aboveDock(tester, find.text('线路 20'));
      await tester.tap(find.byKey(const ValueKey('live-group-toggle')));
      await tester.pump();
      final groups = find.byKey(const ValueKey('live-group-list'));
      await _end(tester, groups);
      _aboveDock(tester, find.text('Group 11'));
      await tester.tap(find.text('Group 11'));
      await tester.pump();
      expect(find.byKey(const ValueKey('live-channel-list')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final mode in ['filtered', 'loading', 'no-more']) {
    testWidgets('scoped $mode result keeps its real footer above dock', (
      tester,
    ) async {
      final original = _results().results.first;
      final entry = original.copyWith(
        loadingMore: mode == 'loading',
        hasMore: mode != 'no-more',
      );
      final outcome = MultiSiteSearchOutcome(
        runId: 2,
        keyword: 'Exact unmatched title',
        totalSites: 1,
        results: [entry],
      )..finished = true;
      var loads = 0;
      await _mount(
        tester,
        SearchResultView(
          outcome: outcome,
          keyPrefix: 'footer',
          showSummary: false,
          initialSimilarity: mode == 'filtered' ? 100 : 0,
          itemKeyOf: (site, id) => '$site-$id',
          onTapItem: (_, _) {},
          onLoadMore: (_) async {
            loads++;
            return false;
          },
        ),
        bottom: 96,
      );
      await tester.tap(find.byKey(const ValueKey('footer-site-s0')));
      await tester.pump();
      final result = find.byKey(const ValueKey('footer-result-list'));
      expect(result, findsOneWidget);
      final footer = mode == 'loading'
          ? find.text('正在加载第 2 页…')
          : find.byKey(
              ValueKey(
                mode == 'no-more' ? 'footer-no-more' : 'footer-load-more',
              ),
            );
      expect(
        footer,
        findsOneWidget,
        reason: 'Footer is eagerly built even before scrolling',
      );
      await tester.ensureVisible(footer);
      await _end(tester, result);
      _aboveDock(tester, footer);
      if (mode == 'filtered') {
        expect(find.text('该站点当前筛选下没有可见结果'), findsOneWidget);
        expect(
          loads,
          1,
          reason: 'One bounded automatic request on filtered site selection',
        );
        await tester.tap(footer);
        await tester.pump();
        expect(loads, 2);
      } else {
        expect(loads, 0);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('standalone live panels do not acquire shell tail', (
    tester,
  ) async {
    await tester.runAsync(seedLive);
    await _mount(tester, LivePage(state: state));
    final lists = tester.widgetList<ListView>(find.byType(ListView));
    expect(lists, isNotEmpty);
    for (final list in lists) {
      expect(list.padding, isNull);
    }
    await tester.tap(find.byTooltip('详情与节目单 Channel 0'));
    await tester.pump();
    final programs = find.ancestor(
      of: find.text('Program 0'),
      matching: find.byType(ListView),
    );
    expect(tester.widget<ListView>(programs).padding, isNull);
    await tester.tap(find.text('线路'));
    await tester.pumpAndSettle();
    final lines = find.ancestor(
      of: find.text('线路 1'),
      matching: find.byType(ListView),
    );
    expect(tester.widget<ListView>(lines).padding, isNull);
    await tester.tap(find.byKey(const ValueKey('live-group-toggle')));
    await tester.pump();
    expect(
      tester
          .widget<ListView>(find.byKey(const ValueKey('live-group-list')))
          .padding,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });
}
