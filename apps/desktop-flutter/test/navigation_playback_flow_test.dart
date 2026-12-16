import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/services/tmdb_identity_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/services/tmdb_enrichment_service.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';

import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/navigation_playback_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/source_swap_sheet.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/toast.dart';

void main() {
  setUpAll(() async {
    if (const bool.fromEnvironment('NAV_DETAIL_VISUAL') ||
        Platform.environment.containsKey('NAV_DISCOVERY_CAPTURE')) {
      expectFontsAvailableOrSkip();
      await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
      await loadFixtureFonts(cjkFamily: 'Roboto');
      await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
    }
  });
  late Directory temp;
  late _DetailState state;
  late _FlowClient client;
  setUp(() async {
    dismissAllToasts();
    temp = Directory.systemTemp.createTempSync('navigation-detail-flow-');
    client = _FlowClient();
    state = _DetailState(
      paths: AppPaths.resolve(
        overrides: {
          'config': temp.path,
          'data': temp.path,
          'cache': temp.path,
          'state': temp.path,
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: client,
    );
    await state.bootstrap();
    await state.setExternalMetaEnabled(false);
    await state.importConfig(
      jsonEncode({
        'sites': [
          {
            'key': 'nav',
            'name': '导航',
            'type': 1,
            'api': 'http://test/nav',
            'indexs': 1,
            'changeable': 0,
          },
          {'key': 'a', 'name': '来源A', 'type': 1, 'api': 'http://test/a'},
          {'key': 'b', 'name': '来源B', 'type': 1, 'api': 'http://test/b'},
        ],
      }),
    );
    await state.setNavigationPlaybackSettings(
      state.navigationPlaybackSettings.copyWith(
        mode: NavigationPlaybackMode.autoPlay,
      ),
    );
  });
  tearDown(() {
    dismissAllToasts();
    state.dispose();
    temp.deleteSync(recursive: true);
  });
  Vod vod() => Vod(vodId: 'nav-film', vodName: '电影', vodYear: '2026');
  Future<void> pump(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => Stack(children: [child!, const ToastHost()]),
        home: DetailPage(state: state, vod: vod()),
      ),
    );
    await pump(tester);
  }

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(finder);
    await tester.pump();
  }

  testWidgets('sourceAware browse click searches instead of opening detail', (
    tester,
  ) async {
    client.includeHome = true;
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.sourceAware,
        ),
      ),
    );
    await state.loadHome(state.selectedSite!);
    await tester.pumpWidget(MaterialApp(home: BrowsePage(state: state)));
    await pump(tester);
    await tester.tap(find.text('电影').first);
    await pump(tester);
    expect(find.byType(SearchRoutePage), findsOneWidget);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byType(DetailPage), findsNothing);
    expect(client.playCalls, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'auto navigation card opens detail immediately and never auto plays',
    (tester) async {
      client.includeHome = true;
      client.gate = Completer<void>();
      await state.loadHome(state.selectedSite!);
      await tester.pumpWidget(MaterialApp(home: BrowsePage(state: state)));
      await pump(tester);
      await tester.tap(find.text('电影').first);
      await pump(tester);
      expect(find.byType(DetailPage), findsOneWidget);
      expect(find.byType(NavigationPlaybackPage), findsNothing);
      expect(find.byType(SearchPage), findsNothing);
      expect(client.playCalls, isEmpty);
      client.gate!.complete();
      await pump(tester);
      expect(client.playCalls, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'background lines append without taking the default or selected line',
    (tester) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            preferCompleteSources: false,
          ),
        ),
      );
      client.gate = Completer<void>();
      client.gateB = Completer<void>();
      await mount(tester);
      final selectorFinder = find.byType(TmdbLineSelector);
      expect(selectorFinder, findsNothing);
      client.gate!.complete();
      await pump(tester);
      await reveal(tester, selectorFinder);
      var selector = tester.widget<TmdbLineSelector>(selectorFinder);
      expect(selector.lines.first.flag, '自动匹配');
      expect(selector.selectedFlag, '自动匹配');
      expect(selector.lines.map((line) => line.flag), ['自动匹配', '来源A · 正片']);
      final external = selector.lines.last;
      selector.onChanged!(external);
      await pump(tester);
      client.gateB!.complete();
      await pump(tester);
      selector = tester.widget<TmdbLineSelector>(selectorFinder);
      expect(selector.lines.map((line) => line.flag), [
        '自动匹配',
        '来源A · 正片',
        '来源B · 正片',
      ]);
      expect(selector.selectedFlag, external.flag);
      expect(client.playCalls, isEmpty);
      expect(state.selectedSite!.key, 'nav');
      await tester.pumpWidget(const SizedBox());
    },
  );

  Future<void> mountDiscovery(
    WidgetTester tester, {
    bool preload = true,
    bool narrow = false,
    String vodId = 'nav-film',
    Site? siteOverride,
    ResumeSeed? resumeSeed,
  }) async {
    client.tv = true;
    tester.view.physicalSize = narrow
        ? const Size(600, 900)
        : const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final item = Vod(
      vodId: vodId,
      vodName: client.navTitle,
      vodYear: '2026',
      extra: {'media_type': 'tv', 'tmdb_id': 42},
    );
    if (preload) {
      await tester.runAsync(
        () => state.tmdb.loadForVod(
          item,
          siteKey: 'nav',
          siteName: '导航',
          navSource: true,
        ),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(narrow ? Brightness.light : Brightness.dark),
        builder: (context, child) => RepaintBoundary(
          key: const ValueKey('discovery-capture'),
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(narrow ? 1.3 : 1)),
            child: ColoredBox(
              color: buildAppTheme(narrow ? Brightness.light : Brightness.dark)
                  .colorScheme
                  .surface,
              child: Stack(children: [child!, const ToastHost()]),
            ),
          ),
        ),
        home: DetailPage(
          state: state,
          vod: item,
          siteOverride: siteOverride,
          resumeSeed: resumeSeed,
        ),
      ),
    );
    await pump(tester);
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(400);
    await tester.pump();
  }

  int searchCount() =>
      client.calls.where((u) => u.queryParameters.containsKey('wd')).length;

  void tapEpisode(WidgetTester tester, [int index = 0]) {
    final strip = tester.widget<TmdbEpisodeStrip>(
      find.byKey(const ValueKey('tmdb-episode-strip-nav-nav-film')),
    );
    strip.onTap!(index, strip.cards[index]);
  }

  testWidgets('刮削剧名用于搜索、收集线路和自动选集', (tester) async {
    client.navTitle = '站源别名 第一季';
    await mountDiscovery(tester);
    expect(state.tmdb.detailData?.title, '电影');
    expect(
      client.calls.map((uri) => uri.queryParameters['wd']).whereType<String>(),
      ['电影', '电影'],
    );
    tapEpisode(tester);
    await pump(tester);
    expect(state.played, isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首次打开时关闭完整度优先也按刮削剧名找源', (tester) async {
    client.navTitle = '站源别名 第一季';
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(preferCompleteSources: false),
      ),
    );
    await mountDiscovery(tester, preload: false);
    expect(state.tmdb.detailData?.title, '电影');
    expect(
      client.calls.map((uri) => uri.queryParameters['wd']).whereType<String>(),
      ['电影', '电影'],
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('刮削剧名预填换源框，允许手动改词', (tester) async {
    client.navTitle = '站源别名 第一季';
    client.noMatch = true;
    await mountDiscovery(tester);
    await tester.tap(find.byKey(const ValueKey('navigation-manual-finder')));
    await pump(tester);
    final query = find.byKey(const ValueKey('source-swap-query'));
    expect(tester.widget<TextField>(query).controller!.text, '电影');
    await tester.enterText(query, '手动关键词');
    await tester.tap(find.byKey(const ValueKey('source-swap-search')));
    await pump(tester);
    expect(client.calls.last.queryParameters['wd'], '手动关键词');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'completed discovery hides success notice and keeps line switching',
    (tester) async {
      await mountDiscovery(tester);
      expect(find.byType(TmdbLineSelector), findsOneWidget);
      expect(
        find.byKey(const ValueKey('navigation-discovery-status')),
        findsNothing,
      );
      expect(find.text('已找到匹配来源，请选择线路或播放'), findsNothing);
      expect(find.text('重新查找'), findsNothing);
      final selector = tester.widget<TmdbLineSelector>(
        find.byType(TmdbLineSelector),
      );
      selector.onChanged!(selector.lines.last);
      await pump(tester);
      expect(
        tester
            .widget<TmdbLineSelector>(find.byType(TmdbLineSelector))
            .selectedFlag,
        selector.lines.last.flag,
      );
      await tester.tap(find.byKey(const ValueKey('tmdb-line-swap')));
      await pump(tester);
      expect(find.byType(SourceSwapSheet), findsOneWidget);
      expect(state.played, isEmpty);
      expect(searchCount(), 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('discovery progress disappears after remaining sources finish', (
    tester,
  ) async {
    client.gateB = Completer<void>();
    await mountDiscovery(tester);
    expect(find.byType(TmdbLineSelector), findsOneWidget);
    expect(find.text('正在查找播放来源…'), findsOneWidget);
    client.gateB!.complete();
    await pump(tester);
    expect(find.byType(TmdbLineSelector), findsOneWidget);
    expect(
      find.byKey(const ValueKey('navigation-discovery-status')),
      findsNothing,
    );
    expect(find.text('重新查找'), findsNothing);
    expect(state.played, isEmpty);
    expect(searchCount(), 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'discovery empty is inline with manual finder and explicit retry',
    (tester) async {
      client.noMatch = true;
      await mountDiscovery(tester);
      expect(find.text('未找到匹配来源'), findsOneWidget);
      expect(find.byType(TmdbLineSelector), findsNothing);
      expect(find.text('手动找源'), findsOneWidget);
      expect(find.text('重新查找'), findsOneWidget);
      expect(toastCenter.toasts, isEmpty);
      expect(searchCount(), 2);
      await tester.tap(find.text('手动找源'));
      await pump(tester);
      expect(find.byType(SourceSwapSheet), findsOneWidget);
      expect(state.played, isEmpty);
      expect(find.byType(SearchPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final missingEpisode in [false, true]) {
    testWidgets(
      'early play reuses one discovery batch missingEpisode=$missingEpisode',
      (tester) async {
        client.gate = Completer<void>();
        client.noMatch = !missingEpisode;
        state.tmdbClient.seasonEpisodeCount = 3;
        await mountDiscovery(tester);
        expect(find.text('正在查找播放来源…'), findsOneWidget);
        expect(find.byType(TmdbLineSelector), findsNothing);
        expect(state.played, isEmpty);
        tapEpisode(tester, 2);
        await pump(tester);
        expect(searchCount(), 2);
        client.gate!.complete();
        await pump(tester);
        expect(searchCount(), 2);
        expect(state.played, isEmpty);
        expect(find.byType(SearchPage), findsNothing);
        expect(find.textContaining('未找到该集的匹配来源'), findsOneWidget);
        expect(find.text('重新查找'), findsOneWidget);
        expect(find.text('已找到匹配来源，请选择线路或播放'), findsNothing);
        tapEpisode(tester, 2);
        await pump(tester);
        expect(searchCount(), 2);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'explicit retry after discovery stops preserves manual selection',
    (tester) async {
      await mountDiscovery(tester);
      var selector = tester.widget<TmdbLineSelector>(
        find.byType(TmdbLineSelector),
      );
      final chosen = selector.lines.last;
      selector.onChanged!(chosen);
      final replacement = state.createNavigationPlaybackSession(
        state.navigationPlaybackTargetFor(
          Vod(vodId: 'other', vodName: 'Other'),
        ),
      );
      addTearDown(replacement.dispose);
      await pump(tester);
      expect(find.textContaining('查找已停止'), findsOneWidget);
      client.gate = Completer<void>();
      final retry = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '重新查找'),
      );
      retry.onPressed!();
      retry.onPressed!();
      await pump(tester);
      expect(searchCount(), 4);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '重新查找'))
            .onPressed,
        isNull,
      );
      client.gate!.complete();
      await pump(tester);
      selector = tester.widget<TmdbLineSelector>(find.byType(TmdbLineSelector));
      expect(selector.selectedFlag, chosen.flag);
      expect(selector.lines, hasLength(3));
      expect(state.played, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'retry preserves sheet-added line and manual failure never selects another source',
    (tester) async {
      client.noMatch = true;
      await mountDiscovery(tester);
      await tester.tap(find.text('手动找源'));
      await pump(tester);
      final sheet = find.byType(SourceSwapSheet);
      Navigator.of(tester.element(sheet)).pop([
        SwapRow(
          candidate: const SwapCandidate(
            siteKey: 'b',
            siteName: '来源B',
            vodId: 'manual-film',
            vodName: '电影',
          ),
          stage: SwapStage.ready,
          selected: true,
          lines: [
            VodPlayLine(
              flag: '手选线路',
              episodes: [
                VodEpisode(name: '第1集', url: 'http://media.test/manual/1.mp4'),
              ],
            ),
          ],
        ),
      ]);
      await pump(tester);
      final before = tester.widget<TmdbLineSelector>(
        find.byType(TmdbLineSelector),
      );
      expect(before.selectedFlag, '来源B · 手选线路');
      final replacement = state.createNavigationPlaybackSession(
        state.navigationPlaybackTargetFor(
          Vod(vodId: 'other', vodName: 'Other'),
        ),
      );
      addTearDown(replacement.dispose);
      await pump(tester);
      expect(find.textContaining('查找已停止'), findsOneWidget);
      final searches = searchCount();
      client.noMatch = false;
      await tester.tap(find.text('重新查找'));
      await pump(tester);
      final after = tester.widget<TmdbLineSelector>(
        find.byType(TmdbLineSelector),
      );
      expect(after.selectedFlag, before.selectedFlag);
      expect(
        after.lines.map((line) => line.flag),
        contains(before.selectedFlag),
      );
      expect(after.lines, hasLength(4));
      expect(searchCount(), searches + 2);
      state.resolveError = AppError(AppErrorKind.siteHttp, 'fixture HTTP 400');
      final strip = tester.widget<TmdbEpisodeStrip>(
        find.byType(TmdbEpisodeStrip),
      );
      strip.onTap!(0, strip.cards.first);
      await pump(tester);
      expect(state.played, ['b:http://media.test/manual/1.mp4']);
      expect(
        tester
            .widget<TmdbLineSelector>(find.byType(TmdbLineSelector))
            .selectedFlag,
        before.selectedFlag,
      );
      expect(searchCount(), searches + 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'empty automatic scope explains selection and does not retry searches',
    (tester) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.withConfig(
            state.navigationPlaybackScopeKey,
            NavigationSourceSelection(allSources: false),
          ),
        ),
      );
      await mountDiscovery(tester);
      expect(find.textContaining('未选择自动找源的来源'), findsOneWidget);
      expect(find.text('正在查找播放来源…'), findsNothing);
      expect(searchCount(), 0);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '重新查找'))
            .onPressed,
        isNull,
      );
      expect(find.text('手动找源'), findsOneWidget);
      tapEpisode(tester);
      await pump(tester);
      expect(searchCount(), 0);
      expect(state.played, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'all sources but none eligible is not described as an empty selection',
    (tester) async {
      await tester.runAsync(
        () => state.importConfig(
          jsonEncode({
            'sites': [
              {
                'key': 'nav',
                'name': '导航',
                'type': 1,
                'api': 'http://test/nav',
                'indexs': 1,
              },
              {
                'key': 'a',
                'name': '来源A',
                'type': 1,
                'api': 'http://test/a',
                'changeable': 0,
              },
            ],
          }),
        ),
      );
      await mountDiscovery(tester);
      expect(find.textContaining('暂无符合自动找源条件的来源'), findsOneWidget);
      expect(find.textContaining('未选择自动找源的来源'), findsNothing);
      expect(searchCount(), 0);
      expect(find.text('手动找源'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('metadata pending mode remains frozen when the request starts', (
    tester,
  ) async {
    state.detailGate = Completer<void>();
    client.noMatch = true;
    await mount(tester);
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.search,
        ),
      ),
    );
    state.detailGate!.complete();
    await pump(tester);
    expect(find.text('播放（自动选源）'), findsOneWidget);
    expect(find.text('搜索站源'), findsNothing);
    expect(searchCount(), 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('running round keeps its mode until explicit retry', (
    tester,
  ) async {
    client.gate = Completer<void>();
    await mountDiscovery(tester);
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.search,
        ),
      ),
    );
    await pump(tester);
    tapEpisode(tester);
    await pump(tester);
    expect(find.byType(SearchPage), findsNothing);
    client.gate!.complete();
    await pump(tester);
    expect(searchCount(), 2);
    expect(state.played, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'cancelled discovery stops loading and explicit retry rejects stale lines',
    (tester) async {
      client.gate = Completer<void>();
      await mountDiscovery(tester);
      final replacement = state.createNavigationPlaybackSession(
        state.navigationPlaybackTargetFor(
          Vod(vodId: 'other', vodName: 'Other'),
        ),
      );
      addTearDown(replacement.dispose);
      await pump(tester);
      expect(find.textContaining('查找已停止'), findsOneWidget);
      expect(find.text('正在查找播放来源…'), findsNothing);
      client.noMatch = true;
      client.gate!.complete();
      await pump(tester);
      expect(find.byType(TmdbLineSelector), findsNothing);
      await tester.tap(find.text('重新查找'));
      await pump(tester);
      expect(searchCount(), 4);
      expect(find.text('未找到匹配来源'), findsOneWidget);
      expect(state.played, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'metadata delay shows pending and early play starts only one batch',
    (tester) async {
      state.detailGate = Completer<void>();
      client.gate = Completer<void>();
      await mount(tester);
      expect(searchCount(), 0);
      await reveal(tester, find.text('正在查找播放来源…'));
      expect(find.text('正在查找播放来源…'), findsOneWidget);
      final play = tester.widget<FilledButton>(
        find.byKey(const ValueKey('detail-navigation-play')),
      );
      play.onPressed!();
      await pump(tester);
      expect(searchCount(), 2);
      state.detailGate!.complete();
      client.noMatch = true;
      client.gate!.complete();
      await pump(tester);
      await tester.pump(const Duration(seconds: 4));
      expect(searchCount(), 2);
      expect(state.played, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'covered metadata delay stops honestly and retries only explicitly',
    (tester) async {
      state.detailGate = Completer<void>();
      client.noMatch = true;
      await mount(tester);
      final navigator = Navigator.of(tester.element(find.byType(DetailPage)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        ),
      );
      await pump(tester);
      state.detailGate!.complete();
      await pump(tester);
      expect(searchCount(), 0);
      navigator.pop();
      await pump(tester);
      await reveal(
        tester,
        find.byKey(const ValueKey('navigation-discovery-status')),
      );
      expect(find.text('正在查找播放来源…'), findsNothing);
      expect(find.textContaining('查找已停止'), findsOneWidget);
      tapEpisode(tester);
      await pump(tester);
      expect(searchCount(), 0);
      await tester.tap(find.text('重新查找'));
      await pump(tester);
      expect(searchCount(), 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'changing to legacy during discovery keeps playback CTA until retry',
    (tester) async {
      client.noMatch = true;
      client.gate = Completer<void>();
      await mountDiscovery(tester);
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            mode: NavigationPlaybackMode.legacy,
          ),
        ),
      );
      await pump(tester);
      expect(
        find.byKey(const ValueKey('detail-navigation-play')),
        findsOneWidget,
      );
      expect(find.text('播放（自动选源）'), findsOneWidget);
      client.gate!.complete();
      await pump(tester);
      expect(state.played, isEmpty);
      await tester.tap(find.text('重新查找'));
      await pump(tester);
      expect(
        find.byKey(const ValueKey('detail-navigation-play')),
        findsNothing,
      );
      expect(searchCount(), 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final narrow in [false, true]) {
    for (final scenario in ['pending', 'empty', 'disabled', 'results']) {
      testWidgets('discovery capture $scenario narrow=$narrow', (tester) async {
        if (scenario == 'pending') client.gate = Completer<void>();
        if (scenario == 'empty') client.noMatch = true;
        if (scenario == 'disabled') {
          await tester.runAsync(
            () => state.setNavigationPlaybackSettings(
              state.navigationPlaybackSettings.copyWith(
                mode: NavigationPlaybackMode.sourceAware,
              ),
            ),
          );
        }
        await mountDiscovery(tester, narrow: narrow);
        final phase = Platform.environment['NAV_DISCOVERY_CAPTURE'];
        if (phase != null) {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey('discovery-capture')),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final variant = narrow ? 'narrow-light' : 'wide-dark';
              final file = File(
                '../../.local/nav-discovery-ux/detail/$phase-$variant-$scenario.png',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        if (scenario == 'pending') client.gate!.complete();
        await pump(tester);
      });
    }
  }

  testWidgets(
    'default TV card maps a sole-season feed without season labels and selects the most complete source',
    (tester) async {
      client.tv = true;
      client.seasonlessTvEpisodes = true;
      client.episodeCountA = 3;
      client.episodeCountB = 8;
      client.gateB = Completer<void>();
      state.tmdbClient.seasonEpisodeCount = 40;
      state.tmdbClient.lastAiredNumber = 10;
      const capture = bool.fromEnvironment('NAV_DETAIL_VISUAL');
      const narrow = bool.fromEnvironment('NAV_DETAIL_NARROW');
      if (capture) {
        tester.view.physicalSize = narrow
            ? const Size(600, 900)
            : const Size(1280, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
      }
      final tvVod = Vod(
        vodId: 'nav-film',
        vodName: '电影',
        vodYear: '2026',
        extra: {'media_type': 'tv', 'tmdb_id': 42},
      );
      await tester.runAsync(
        () => state.tmdb.loadForVod(
          tvVod,
          siteKey: 'nav',
          siteName: '导航',
          navSource: true,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(narrow ? Brightness.light : Brightness.dark),
          builder: (_, child) => RepaintBoundary(
            key: const ValueKey('detail-flow-capture'),
            child: ColoredBox(
              color: buildAppTheme(narrow ? Brightness.light : Brightness.dark)
                  .colorScheme
                  .surface,
              child: child!,
            ),
          ),
          home: DetailPage(state: state, vod: tvVod),
        ),
      );
      await pump(tester);
      final selectorFinder = find.byType(TmdbLineSelector);
      await tester.scrollUntilVisible(
        find.byType(TmdbEpisodeHeader),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await pump(tester);
      expect(state.played, isEmpty);
      if (capture) await _capture(tester, narrow, 'default');
      final strip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(const ValueKey('tmdb-episode-strip-nav-nav-film')),
      );
      strip.onTap!(0, strip.cards.first);
      await pump(tester);
      expect(state.played, isEmpty);
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pump();
      expect(selectorFinder, findsNothing);
      client.gateB!.complete();
      await pump(tester);
      expect(state.played, ['b:http://media.test/b/1.mp4']);
      expect(
        client.calls.where(
          (uri) => uri.path == '/b' && uri.queryParameters.containsKey('wd'),
        ),
        hasLength(1),
      );
      await reveal(tester, selectorFinder);
      var selector = tester.widget<TmdbLineSelector>(selectorFinder);
      final a = selector.lines.singleWhere(
        (line) => line.flag.startsWith('来源A'),
      );
      selector.onChanged!(a);
      await pump(tester);
      if (capture) await _capture(tester, narrow, 'selected');
      final aStrip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(ValueKey('tmdb-episode-strip-${a.flag}')),
      );
      aStrip.onTap!(0, aStrip.cards.first);
      await pump(tester);
      expect(state.played.last, 'a:http://media.test/a/1.mp4');
      expect(state.played, hasLength(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'config replacement cannot replay cached source lines through a new site',
    (tester) async {
      client.tv = true;
      final tvVod = Vod(
        vodId: 'nav-film',
        vodName: '电影',
        vodYear: '2026',
        extra: {'media_type': 'tv', 'tmdb_id': 42},
      );
      await tester.runAsync(
        () => state.tmdb.loadForVod(
          tvVod,
          siteKey: 'nav',
          siteName: '导航',
          navSource: true,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(state: state, vod: tvVod),
        ),
      );
      await pump(tester);
      await reveal(tester, find.byType(TmdbLineSelector));
      final defaultStrip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(const ValueKey('tmdb-episode-strip-nav-nav-film')),
      );
      await tester.runAsync(
        () => state.importConfig(
          jsonEncode({
            'sites': [
              {
                'key': 'nav',
                'name': '导航',
                'type': 1,
                'api': 'http://new.test/nav',
                'indexs': 1,
              },
              {'key': 'a', 'name': '新A', 'type': 1, 'api': 'http://new.test/a'},
            ],
          }),
        ),
      );
      defaultStrip.onTap!(0, defaultStrip.cards.first);
      await pump(tester);
      expect(state.played, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'selecting a real line cancels a pending default intent immediately',
    (tester) async {
      client.tv = true;
      client.seasonB = 2;
      client.gateA = Completer<void>();
      final tvVod = Vod(
        vodId: 'nav-film',
        vodName: '电影',
        vodYear: '2026',
        extra: {'media_type': 'tv', 'tmdb_id': 42},
      );
      await tester.runAsync(
        () => state.tmdb.loadForVod(
          tvVod,
          siteKey: 'nav',
          siteName: '导航',
          navSource: true,
        ),
      );
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            preferCompleteSources: false,
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(state: state, vod: tvVod),
        ),
      );
      await pump(tester);
      final selectorFinder = find.byType(TmdbLineSelector);
      await reveal(tester, selectorFinder);
      final defaultStrip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(const ValueKey('tmdb-episode-strip-nav-nav-film')),
      );
      defaultStrip.onTap!(0, defaultStrip.cards.first);
      await pump(tester);
      expect(state.played, isEmpty);
      final selector = tester.widget<TmdbLineSelector>(selectorFinder);
      final b = selector.lines.last;
      selector.onChanged!(b);
      await pump(tester);
      final bStrip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(ValueKey('tmdb-episode-strip-${b.flag}')),
      );
      bStrip.onTap!(0, bStrip.cards.first);
      await pump(tester);
      expect(state.played, ['b:http://media.test/b/1.mp4']);
      client.gateA!.complete();
      await pump(tester);
      expect(state.played, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'sourceAware navigation detail searches only after explicit action',
    (tester) async {
      for (final mode in [
        NavigationPlaybackMode.legacy,
        NavigationPlaybackMode.sourceAware,
      ]) {
        await tester.runAsync(
          () => state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings.copyWith(mode: mode),
          ),
        );
        client.calls.clear();
        if (mode == NavigationPlaybackMode.sourceAware) {
          await mountDiscovery(tester);
        } else {
          await mount(tester);
        }
        expect(
          client.calls.where((uri) => uri.queryParameters.containsKey('wd')),
          isEmpty,
        );
        expect(find.byType(SearchPage), findsNothing);
        if (mode == NavigationPlaybackMode.sourceAware) {
          expect(
            find.byKey(const ValueKey('navigation-discovery-status')),
            findsNothing,
          );
          expect(find.textContaining('当前导航源未开启自动找源'), findsNothing);
          final manualSwap = find.byKey(
            const ValueKey('detail-navigation-play'),
          );
          expect(manualSwap, findsOneWidget);
          expect(
            find.byKey(const ValueKey('navigation-manual-finder')),
            findsNothing,
          );
          await tester.tap(manualSwap);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byType(SearchRoutePage), findsOneWidget);
          expect(find.byType(SearchPage), findsOneWidget);
          expect(searchCount(), greaterThan(0));
          expect(state.played, isEmpty);
        }
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  for (final changeable in [false, true]) {
    testWidgets(
      'sourceAware episode target preserves identity and manual external route changeable=$changeable',
      (tester) async {
        await tester.runAsync(
          () => state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings.copyWith(
              mode: NavigationPlaybackMode.sourceAware,
            ),
          ),
        );
        final origin = Site.fromJson({
          'key': 'nav',
          'name': '导航',
          'api': 'http://test/nav',
          'type': 1,
          'indexs': 1,
          'changeable': changeable ? 1 : 0,
        })!;
        await mountDiscovery(tester, siteOverride: origin);
        expect(searchCount(), 0);
        expect(state.played, isEmpty);
        tapEpisode(tester, 1);
        await pump(tester);
        expect(find.byType(SearchRoutePage), findsOneWidget);
        final search = tester.widget<SearchPage>(find.byType(SearchPage));
        expect(
          search.navigationTarget?.identity,
          TmdbIdentity.of(TmdbMediaType.tv, 42),
        );
        expect(search.navigationTarget?.seasonNumber, 1);
        expect(search.navigationTarget?.episodeNumber, 2);
        expect(search.navigationTarget?.resumeSeed, isNull);
        expect(searchCount(), 3);
        expect(state.played, isEmpty);
        final result = find.text('电影').last;
        await tester.ensureVisible(result);
        await tester.tap(result);
        await pump(tester);
        final detail = tester.widget<DetailPage>(find.byType(DetailPage));
        expect(detail.siteOverride?.key, 'b');
        expect(detail.navigationTarget?.episodeNumber, 2);
        expect(find.byType(SearchPage), findsNothing);
        expect(find.text('搜索站源'), findsNothing);
        expect(find.byType(TmdbEpisodeStrip), findsNothing);
        final ordinaryPlay = find.byKey(const ValueKey('detail-hero-play'));
        expect(ordinaryPlay, findsOneWidget);
        await tester.tap(ordinaryPlay);
        await pump(tester);
        expect(state.played, isNotEmpty);
        expect(state.played.every((item) => item.startsWith('b:')), isTrue);
        expect(state.selectedSite?.key, 'nav');
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('sourceAware hero preserves resume seed and frozen mode', (
    tester,
  ) async {
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.sourceAware,
        ),
      ),
    );
    const seed = ResumeSeed(
      flag: '第一季',
      episodeId: 'episode-2',
      episodeName: '第2集',
      positionMs: 120000,
      durationMs: 1800000,
    );
    await mountDiscovery(tester, resumeSeed: seed);
    expect(searchCount(), 0);
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.autoPlay,
        ),
      ),
    );
    final action = find.byKey(const ValueKey('detail-navigation-play'));
    await tester.ensureVisible(action);
    await tester.tap(action);
    await pump(tester);
    final target = tester
        .widget<SearchPage>(find.byType(SearchPage))
        .navigationTarget!;
    expect(target.resumeSeed, same(seed));
    expect(target.identity, TmdbIdentity.of(TmdbMediaType.tv, 42));
    expect(state.played, isEmpty);
    expect(searchCount(), 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'sourceAware synthetic recommendation ignores incidental navigation site',
    (tester) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            mode: NavigationPlaybackMode.sourceAware,
          ),
        ),
      );
      await mountDiscovery(tester, vodId: '');
      expect(searchCount(), 2);
      expect(find.byType(SearchPage), findsNothing);
      expect(find.text('搜索站源'), findsNothing);
      expect(find.byType(TmdbLineSelector), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('leaving detail drops late background lines and notices', (
    tester,
  ) async {
    client.gate = Completer<void>();
    await mount(tester);
    await tester.pumpWidget(const SizedBox());
    client.noMatch = true;
    client.gate!.complete();
    await pump(tester);
    expect(client.playCalls, isEmpty);
    expect(
      toastCenter.toasts.where((toast) => toast.message.contains('未找到匹配线路')),
      isEmpty,
    );
  });

  testWidgets('direct search mode still opens search instead of detail', (
    tester,
  ) async {
    client.includeHome = true;
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.search,
        ),
      ),
    );
    await state.loadHome(state.selectedSite!);
    client.calls.clear();
    await tester.pumpWidget(MaterialApp(home: BrowsePage(state: state)));
    await pump(tester);
    await tester.tap(find.text('电影').first);
    await pump(tester);
    expect(find.byType(SearchRoutePage), findsOneWidget);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byType(DetailPage), findsNothing);
    expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
    final searchPage = tester.widget<SearchPage>(find.byType(SearchPage));
    expect(searchPage.navigationTarget?.vod.vodId, 'nav-film');
    expect(
      client.calls
          .where((uri) => uri.queryParameters.containsKey('wd'))
          .map((uri) => uri.path),
      unorderedEquals(['/nav', '/a', '/b']),
    );
    await tester.tap(find.byKey(const ValueKey('search-route-back')));
    await pump(tester);
    expect(find.byType(SearchPage), findsNothing);
    expect(find.byType(BrowsePage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'detail direct search opens SearchRoutePage and back returns to detail',
    (tester) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            mode: NavigationPlaybackMode.search,
          ),
        ),
      );
      await mount(tester);
      client.calls.clear();
      await tester.tap(find.byKey(const ValueKey('detail-navigation-play')));
      await pump(tester);
      expect(find.byType(SearchRoutePage), findsOneWidget);
      expect(find.byType(SearchPage), findsOneWidget);
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      final searchPage = tester.widget<SearchPage>(find.byType(SearchPage));
      expect(searchPage.navigationTarget?.vod.vodId, 'nav-film');
      expect(
        client.calls
            .where((uri) => uri.queryParameters.containsKey('wd'))
            .map((uri) => uri.path),
        unorderedEquals(['/nav', '/a', '/b']),
      );
      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await pump(tester);
      expect(find.byType(SearchPage), findsNothing);
      expect(find.byType(DetailPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'NavigationPlaybackPage search compatibility branch wraps SearchRoutePage',
    (tester) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(
            mode: NavigationPlaybackMode.search,
          ),
        ),
      );
      final target = state.navigationPlaybackTargetFor(
        vod(),
        origin: state.selectedSite,
      );
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('Compat caller')),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => NavigationPlaybackPage(
              state: state,
              target: target,
              originSite: state.selectedSite,
            ),
          ),
        ),
      );
      await pump(tester);
      expect(find.byType(SearchRoutePage), findsOneWidget);
      expect(find.byType(SearchPage), findsOneWidget);
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      final searchPage = tester.widget<SearchPage>(find.byType(SearchPage));
      expect(searchPage.initialKeyword, '电影');
      expect(searchPage.navigationTarget, same(target));
      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await pump(tester);
      expect(find.text('Compat caller'), findsOneWidget);
      expect(find.byType(SearchPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _FlowClient extends http.BaseClient {
  String navTitle = '电影';
  bool noMatch = false;
  bool includeHome = false;
  Completer<void>? gate;
  Completer<void>? gateB;
  Completer<void>? gateA;
  bool tv = false;
  bool seasonlessTvEpisodes = false;
  int seasonB = 1;
  int episodeCountA = 2;
  int episodeCountB = 2;
  final calls = <Uri>[];
  List<Uri> get playCalls =>
      calls.where((uri) => uri.queryParameters.containsKey('play')).toList();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls.add(request.url);
    final q = request.url.queryParameters;
    final isNav = request.url.path == '/nav';
    if (!isNav && q.containsKey('wd')) {
      await gate?.future;
      if (request.url.path == '/b') await gateB?.future;
      if (request.url.path == '/a') await gateA?.future;
    }
    final body = {
      'page': 1,
      'pagecount': 1,
      'list': [
        if ((isNav && (includeHome || q.containsKey('ids'))) ||
            (!isNav &&
                !noMatch &&
                (q.containsKey('wd') || q.containsKey('ids'))))
          {
            'vod_id': isNav ? 'nav-film' : 'film',
            'vod_name': isNav ? navTitle : '电影',
            'vod_year': '2026',
            if (!isNav && q.containsKey('ids'))
              'vod_play_from': tv
                  ? (seasonlessTvEpisodes
                        ? '高清'
                        : (request.url.path == '/b' && seasonB == 2
                              ? '第二季'
                              : '第一季'))
                  : '正片',
            if (!isNav && q.containsKey('ids'))
              'vod_play_url': tv
                  ? [
                      for (
                        var i = 1;
                        i <=
                            (request.url.path == '/b'
                                ? episodeCountB
                                : episodeCountA);
                        i++
                      )
                        seasonlessTvEpisodes
                            ? '第$i集\$http://media.test${request.url.path}/$i.mp4'
                            : 'S0${request.url.path == '/b' ? seasonB : 1}E$i\$http://media.test${request.url.path}/$i.mp4',
                    ].join('#')
                  : r'正片$http://media.test/movie.mp4',
          },
      ],
    };
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
    );
  }
}

class _DetailState extends AppState with ExternalMetaOff {
  _DetailState({
    required super.paths,
    required super.log,
    required super.httpClient,
  });
  Completer<void>? detailGate;
  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {
    await detailGate?.future;
    return super.loadDetail(
      vod,
      serviceOverride: serviceOverride,
      siteOverride: siteOverride,
    );
  }

  Object? resolveError;
  final played = <String>[];
  final tmdbClient = _TmdbClient();
  late final TmdbState _fixtureTmdb = _buildTmdb(tmdbClient);
  @override
  TmdbState get tmdb => _fixtureTmdb;
  @override
  Future<void> reloadTmdb({
    List<VodPlayLine>? lines,
    String? selectedLineFlag,
    TmdbSeasonSourceScope? seasonSourceScope,
  }) async {}
  @override
  Future<PlaybackDecision?> resolvePlayback({
    required String episodeTarget,
    String? flag,
    String? vodId,
    int? qualityIndex,
    bool Function()? isCurrent,
    Site? siteOverride,
    String? preferredParseName,
    SiteService? serviceOverride,
  }) async {
    played.add('${siteOverride?.key}:$episodeTarget');
    if (resolveError != null) throw resolveError!;
    throw AppError(
      AppErrorKind.siteCancelled,
      'fixture stops before native playback',
    );
  }
}

TmdbState _buildTmdb(_TmdbClient client) {
  const config = TmdbConfig(apiKey: 'fixture');
  final service = TmdbService(config: () => config, client: client);
  return TmdbState(
    config: () => config,
    service: service,
    identityService: TmdbIdentityService(
      config: () => config,
      service: service,
      store: InMemoryTmdbMatchStore(),
    ),
    seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
    enrichmentService: TmdbEnrichmentService(
      service: service,
      config: () => config,
    ),
  );
}

class _TmdbClient extends http.BaseClient {
  int seasonEpisodeCount = 2;
  int? lastAiredNumber;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    final Object body;
    if (path.endsWith('/search/multi')) {
      body = {
        'results': [
          {
            'id': 42,
            'media_type': 'tv',
            'name': '电影',
            'first_air_date': '2026-01-01',
          },
        ],
      };
    } else if (path.endsWith('/tv/42')) {
      body = {
        'id': 42,
        'name': '电影',
        'first_air_date': '2026-01-01',
        'seasons': [
          {'season_number': 1, 'episode_count': seasonEpisodeCount},
        ],
        if (lastAiredNumber != null)
          'last_episode_to_air': {
            'season_number': 1,
            'episode_number': lastAiredNumber,
          },
      };
    } else if (path.endsWith('/season/1')) {
      body = {
        'season_number': 1,
        'episodes': [
          for (var i = 1; i <= seasonEpisodeCount; i++)
            {'episode_number': i, 'season_number': 1, 'name': '第$i集'},
        ],
      };
    } else {
      body = {'results': []};
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
    );
  }
}

Future<void> _capture(WidgetTester tester, bool narrow, String state) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('detail-flow-capture')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory('../../.local/navigation-detail-v2/detail-visual')
      ..createSync(recursive: true);
    final scenario = narrow ? 'narrow-light' : 'wide-dark';
    await File('${dir.path}/detail-$scenario-$state-after.png')
        .writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}
