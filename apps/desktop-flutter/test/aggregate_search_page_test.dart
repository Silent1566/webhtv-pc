import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';

import 'package:flutter/services.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/search_state.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/search_result_view.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';

class _Suggestions extends SearchSuggestService {
  @override
  Future<List<SearchSuggestItem>> hotRank(HotRankCategory category) async => [];
  @override
  Future<List<SearchSuggestItem>> suggest(String keyword) async => [];
}

void main() {
  late Directory directory;
  late AppState state;
  late List<String> searchSites;
  final root = GlobalKey();

  setUpAll(() async {
    for (final family in ['FixtureCJK', 'Microsoft YaHei UI', 'Roboto']) {
      await loadFixtureFonts(cjkFamily: family);
    }
  });
  setUp(() async {
    searchSites = [];
    directory = await Directory.systemTemp.createTemp(
      'aggregate-search-group-',
    );
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': directory.path,
          'data': directory.path,
          'cache': directory.path,
          'state': directory.path,
        },
      ),
      log: MemoryOnlyLogService(),
      searchSuggestService: _Suggestions(),
      httpClient: MockClient((request) async {
        if (request.url.queryParameters.containsKey('wd')) {
          searchSites.add(request.url.pathSegments.last);
        }
        return http.Response(
          jsonEncode({'list': <Object>[]}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await state.importConfig(
      jsonEncode({
        'sites': [
          for (final key in ['a', 'b', 'c'])
            {
              'key': key,
              'name': '测试站 $key',
              'type': 1,
              'api': 'http://127.0.0.1:1/$key',
              'searchable': 1,
            },
        ],
      }),
    );
  });
  tearDown(() async {
    state.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(1024, 640),
    Brightness brightness = Brightness.dark,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final theme = buildAppTheme(brightness);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          platform: TargetPlatform.windows,
          textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
          primaryTextTheme: theme.primaryTextTheme.apply(
            fontFamily: 'FixtureCJK',
          ),
        ),
        builder: (context, child) => RepaintBoundary(key: root, child: child!),
        home: Scaffold(
          backgroundColor: theme.colorScheme.surface,
          body: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final target = Platform.environment['AGGREGATE_SEARCH_CAPTURE'];
    if (target == null) return;
    await tester.runAsync(() async {
      final boundary =
          root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$target/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  testWidgets(
    'merged card refreshes source choices and forwards exact original result',
    (tester) async {
      final a = Vod(
        vodId: 'a1',
        vodName: '庆余年',
        vodRemarks: '高清 国语',
        vodYear: '2019',
      );
      final b = Vod(vodId: 'b1', vodName: '慶餘年', vodRemarks: '4K 粤语');
      final c = Vod(vodId: 'c1', vodName: '庆余年 高清', vodRemarks: '蓝光');
      final outcome = MultiSiteSearchOutcome(
        runId: 7,
        keyword: '庆余年',
        totalSites: 3,
        results: [
          SiteSearchEntry(
            siteKey: 'a',
            siteName: '甲站',
            result: SiteResult(list: [a]),
          ),
          SiteSearchEntry(
            siteKey: 'b',
            siteName: '乙站',
            result: SiteResult(list: [b]),
          ),
        ],
      );
      var merge = true;
      (String, Vod)? selected;
      late StateSetter update;
      await mount(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return SearchResultView(
              outcome: outcome,
              keyPrefix: 'search',
              itemKeyOf: (site, id) => 'item-$site-$id',
              mergeResults: merge,
              onMergeChanged: (value) async => setState(() => merge = value),
              onTapItem: (site, vod) => selected = (site, vod),
            );
          },
        ),
      );
      expect(find.byType(PosterCard), findsOneWidget);
      expect(find.text('2个源'), findsOneWidget);
      await capture(tester, 'merged-card-dark');
      await tester.tap(find.byType(PosterCard));
      await tester.pumpAndSettle();
      expect(find.text('甲站'), findsWidgets);
      expect(find.textContaining('4K 粤语'), findsWidgets);
      outcome.update([
        ...outcome.results,
        SiteSearchEntry(
          siteKey: 'c',
          siteName: '丙站',
          result: SiteResult(list: [c]),
        ),
      ]);
      update(() {});
      await tester.pumpAndSettle();
      final choice = find.byKey(const ValueKey('aggregate-source-c-c1'));
      expect(choice, findsOneWidget);
      await capture(tester, 'live-source-dialog-dark');
      await tester.tap(choice);
      await tester.pumpAndSettle();
      expect(selected?.$1, 'c');
      expect(selected?.$2, same(c));
      await tester.tap(find.byKey(const ValueKey('search-site-a')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-merge-results')), findsNothing);
      expect(find.byType(PosterCard), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search-site-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-merge-results')));
      await tester.pumpAndSettle();
      expect(merge, isFalse);
      expect(find.byType(PosterCard), findsNWidgets(3));
    },
  );

  testWidgets(
    'saved participant list scopes requests but explicit site always wins',
    (tester) async {
      await tester.runAsync(
        () => state.setAggregateSearchPreferences(
          aggregate: true,
          siteKeys: ['b'],
        ),
      );
      await mount(tester, SearchPage(state: state));
      await tester.enterText(find.byKey(const ValueKey('search-input')), '三体');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(searchSites, ['b']);
      await tester.pumpWidget(const SizedBox());
      searchSites.clear();
      await mount(
        tester,
        SearchPage(state: state, initialKeyword: '三体', initialSiteKey: 'c'),
      );
      expect(searchSites, ['c']);
      expect(state.activeSearch?.siteKey, 'c');
    },
  );

  testWidgets(
    'default current site applies only to a new search and manual all remains available',
    (tester) async {
      final site = state.siteByKey('a')!;
      await tester.runAsync(() async {
        await state.selectSite(site);
        await state.setAggregateSearchPreferences(aggregate: false);
      });
      await mount(tester, SearchPage(state: state));
      expect(find.text('当前站点：测试站 a'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('search-input')), '三体');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(searchSites, ['a']);
      await tester.tap(find.byKey(const ValueKey('search-scope')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-scope-all')));
      await tester.pumpAndSettle();
      expect(searchSites, ['a', 'a', 'b', 'c']);
    },
  );

  testWidgets(
    'default current site cannot bypass an empty or excluding participant list',
    (tester) async {
      await tester.runAsync(() async {
        await state.selectSite(state.siteByKey('a')!);
        await state.setAggregateSearchPreferences(
          aggregate: false,
          siteKeys: [],
        );
      });
      await mount(tester, SearchPage(state: state));
      await tester.enterText(find.byKey(const ValueKey('search-input')), '三体');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(searchSites, isEmpty);
      expect(state.activeSearch?.siteKeys, isEmpty);
      await tester.pumpWidget(const SizedBox());
      searchSites.clear();
      await tester.runAsync(() async {
        await state.setAggregateSearchPreferences(
          aggregate: false,
          siteKeys: ['b'],
        );
      });
      await mount(tester, SearchPage(state: state));
      await tester.enterText(find.byKey(const ValueKey('search-input')), '三体');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(searchSites, ['b']);
    },
  );

  testWidgets(
    'changing participants while a default site is shown respects the new list',
    (tester) async {
      await tester.runAsync(() async {
        await state.selectSite(state.siteByKey('a')!);
        await state.setAggregateSearchPreferences(aggregate: false);
      });
      await mount(tester, SearchPage(state: state));
      expect(find.text('当前站点：测试站 a'), findsOneWidget);
      await tester.runAsync(
        () => state.setAggregateSearchPreferences(siteKeys: []),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('search-input')), '三体');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(searchSites, isEmpty);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'narrow ${brightness.name} settings and source picker fit and support keyboard',
      (tester) async {
        await mount(
          tester,
          SearchPage(state: state),
          size: const Size(480, 640),
          brightness: brightness,
        );
        await tester.tap(
          find.byKey(const ValueKey('search-aggregate-settings')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture(tester, 'settings-narrow-${brightness.name}');
        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();
        final outcome = MultiSiteSearchOutcome(
          runId: 9,
          keyword: '三体',
          totalSites: 2,
          results: [
            for (final key in ['a', 'b'])
              SiteSearchEntry(
                siteKey: key,
                siteName: '测试站 $key',
                result: SiteResult(
                  list: [
                    Vod(
                      vodId: key,
                      vodName: '三体',
                      vodRemarks: key == 'a' ? '国语 高清' : '粤语 4K',
                    ),
                  ],
                ),
              ),
          ],
        );
        String? selected;
        await mount(
          tester,
          SearchResultView(
            outcome: outcome,
            keyPrefix: 'search',
            itemKeyOf: (site, id) => 'item-$site-$id',
            mergeResults: true,
            onMergeChanged: (_) async {},
            onTapItem: (site, _) => selected = site,
          ),
          size: const Size(480, 640),
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.byType(PosterCard));
        await tester.pumpAndSettle();
        await capture(tester, 'source-picker-narrow-${brightness.name}');
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(selected, 'a');
      },
    );
  }

  testWidgets(
    'useExistingResults retains explicit all/group scope despite new current-site default',
    (tester) async {
      await tester.runAsync(() async {
        await state.selectSite(state.siteByKey('a')!);
        await state.setAggregateSearchPreferences(aggregate: false);
        await state.searchAll('三体', group: '盘');
      });
      await mount(
        tester,
        SearchPage(
          state: state,
          initialKeyword: '三体',
          useExistingResults: true,
        ),
      );
      expect(find.text('分组：盘'), findsOneWidget);
      expect(find.text('当前站点：测试站 a'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => state.searchAll('三体'));
      await mount(
        tester,
        SearchPage(
          state: state,
          initialKeyword: '三体',
          useExistingResults: true,
        ),
      );
      expect(find.text('全部站点'), findsWidgets);
      expect(find.text('当前站点：测试站 a'), findsNothing);
    },
  );

  testWidgets(
    'cancelled search clears an open source picker and cannot call a stale source',
    (tester) async {
      final outcome = MultiSiteSearchOutcome(
        runId: 10,
        keyword: '三体',
        totalSites: 2,
        results: [
          for (final key in ['a', 'b'])
            SiteSearchEntry(
              siteKey: key,
              siteName: '测试站 $key',
              result: SiteResult(
                list: [Vod(vodId: key, vodName: '三体')],
              ),
            ),
        ],
      );
      var selections = 0;
      late StateSetter update;
      await mount(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return SearchResultView(
              outcome: outcome,
              keyPrefix: 'search',
              itemKeyOf: (site, id) => 'item-$site-$id',
              mergeResults: true,
              onMergeChanged: (_) async {},
              onTapItem: (_, _) => selections++,
            );
          },
        ),
      );
      await tester.tap(find.byType(PosterCard));
      await tester.pumpAndSettle();
      update(() => outcome.cancelled = true);
      await tester.pumpAndSettle();
      expect(find.text('本次搜索已结束，请关闭后重新选择结果。'), findsOneWidget);
      expect(find.byKey(const ValueKey('aggregate-source-a-a')), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(selections, 0);
    },
  );

  testWidgets('capture search page and flat results baseline', (tester) async {
    for (final brightness in Brightness.values) {
      await mount(tester, SearchPage(state: state), brightness: brightness);
      await capture(tester, 'page-${brightness.name}');
      final outcome = MultiSiteSearchOutcome(
        runId: 1,
        keyword: '庆余年',
        totalSites: 2,
        results: [
          for (final key in ['a', 'b'])
            SiteSearchEntry(
              siteKey: key,
              siteName: '测试站 $key',
              result: SiteResult(
                list: [
                  Vod(
                    vodId: key,
                    vodName: '庆余年',
                    vodYear: '2019',
                    vodRemarks: key == 'a' ? '高清 国语' : '4K 粤语',
                  ),
                ],
              ),
            ),
        ],
      )..finished = true;
      await mount(
        tester,
        SearchResultView(
          outcome: outcome,
          keyPrefix: 'search',
          itemKeyOf: (site, id) => 'item-$site-$id',
          onTapItem: (_, _) {},
        ),
        brightness: brightness,
      );
      await capture(tester, 'results-${brightness.name}');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'search page exposes aggregate settings and participant management',
    (tester) async {
      await mount(tester, SearchPage(state: state));
      final settings = find.byKey(const ValueKey('search-aggregate-settings'));
      expect(settings, findsOneWidget);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('聚合搜索'), findsOneWidget);
      expect(find.text('默认全站搜索'), findsOneWidget);
      expect(find.text('合并同名结果'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('aggregate-search-sites')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-site-selector')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
}
