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
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/toast.dart';

void main() {
  setUpAll(() async {
    if (const bool.fromEnvironment('NAV_DETAIL_VISUAL')) {
      expectFontsAvailableOrSkip();
      await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
      await loadFixtureFonts(cjkFamily: 'Roboto');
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
      client.gateB = Completer<void>();
      await mount(tester);
      final selectorFinder = find.byType(TmdbLineSelector);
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

  testWidgets(
    'zero discovered lines stays on detail and emits one common notification',
    (tester) async {
      client.noMatch = true;
      await mount(tester);
      expect(find.byType(DetailPage), findsOneWidget);
      expect(find.byType(SearchPage), findsNothing);
      expect(
        toastCenter.toasts.where((toast) => toast.message.contains('未找到匹配线路')),
        hasLength(1),
      );
      await pump(tester);
      expect(
        toastCenter.toasts.where((toast) => toast.message.contains('未找到匹配线路')),
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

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
      tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
      await tester.pump();
      await reveal(tester, selectorFinder);
      final pendingSelector = tester.widget<TmdbLineSelector>(selectorFinder);
      expect(pendingSelector.selectedFlag, '自动匹配');
      expect(
        pendingSelector.lines
            .singleWhere((line) => line.flag == '自动匹配')
            .episodes,
        isEmpty,
      );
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
    'manual mode and sourceAware-disabled origin do not start discovery',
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
        await mount(tester);
        expect(
          client.calls.where((uri) => uri.queryParameters.containsKey('wd')),
          isEmpty,
        );
        expect(find.byType(SearchPage), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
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
    await tester.pumpWidget(MaterialApp(home: BrowsePage(state: state)));
    await pump(tester);
    await tester.tap(find.text('电影').first);
    await pump(tester);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byType(DetailPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

class _FlowClient extends http.BaseClient {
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
            'vod_name': '电影',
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
