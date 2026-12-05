import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_enrichment_service.dart';
import 'package:webhtv_pc/services/tmdb_identity_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/toast.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';

void main() {
  setUpAll(() async {
    if (Platform.environment.containsKey('NAV_MATCH_LINES_CAPTURE')) {
      expectFontsAvailableOrSkip();
      for (final family in [
        'Roboto',
        'Microsoft YaHei UI',
        'Noto Sans CJK SC',
      ]) {
        await loadFixtureFonts(cjkFamily: family);
      }
    }
  });
  late Directory temp;
  late _FailureState state;
  late _TargetClient client;

  setUp(() async {
    dismissAllToasts();
    temp = Directory.systemTemp.createTempSync('navigation-playback-failure-');
    client = _TargetClient();
    state = _FailureState(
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
        preferCompleteSources: false,
      ),
    );
  });

  tearDown(() {
    dismissAllToasts();
    state.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> mountNavDetail(
    WidgetTester tester, {
    _NativeFreePlayerTransitions? playerTransitions,
  }) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final item = Vod(
      vodId: 'nav-film',
      vodName: '电影',
      vodYear: '2026',
      extra: {'media_type': 'tv', 'tmdb_id': 42},
    );
    await tester.runAsync(
      () => state.tmdb.loadForVod(
        item,
        siteKey: 'nav',
        siteName: '导航',
        navSource: true,
      ),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('target-match-detail-capture'),
        child: MaterialApp(
          theme: buildAppTheme(Brightness.dark).copyWith(
            pageTransitionsTheme: playerTransitions == null
                ? null
                : PageTransitionsTheme(
                    builders: {
                      for (final platform in TargetPlatform.values)
                        platform: playerTransitions,
                    },
                  ),
          ),
          builder: (_, child) => Stack(children: [child!, const ToastHost()]),
          home: DetailPage(state: state, vod: item),
        ),
      ),
    );
    await pump(tester);
    expect(state.attempts, isEmpty);
  }

  Future<void> tapFirstEpisode(WidgetTester tester) async {
    final stripFinder = find.byKey(
      const ValueKey('tmdb-episode-strip-nav-nav-film'),
    );
    await tester.scrollUntilVisible(
      stripFinder,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    final strip = tester.widget<TmdbEpisodeStrip>(stripFinder);
    strip.onTap!(0, strip.cards.first);
    await pump(tester);
  }

  for (final mode in [NavigationPlaybackMode.autoPlay]) {
    testWidgets(
      'target matches remain selectable after returning from playback mode=$mode',
      (tester) async {
        await tester.runAsync(
          () => state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings.copyWith(mode: mode),
          ),
        );
        final transitions = _NativeFreePlayerTransitions();
        client.includeAncillary = true;
        client.gateB = Completer<void>();
        final resolveA = Completer<PlaybackDecision?>();
        state.pendingResolves['a'] = resolveA;
        await mountNavDetail(tester, playerTransitions: transitions);
        if (mode == NavigationPlaybackMode.autoPlay) {
          await tester.scrollUntilVisible(
            find.byType(TmdbLineSelector),
            300,
            scrollable: find.byType(Scrollable).first,
          );
        } else {
          expect(find.byType(TmdbLineSelector), findsNothing);
        }
        await tapFirstEpisode(tester);
        resolveA.complete(
          const PlaybackDecision(
            action: PlaybackAction.direct,
            url: 'http://media.test/a/resolved.mp4',
          ),
        );
        await pump(tester);
        expect(
          find.byKey(const ValueKey('native-free-player')),
          findsOneWidget,
        );
        expect(transitions.request?.siteKey, 'a');
        expect(
          transitions.request?.lineRoutes.values.any(
            (route) => route.siteKey == 'a',
          ),
          isTrue,
        );

        client.gateB!.complete();
        await pump(tester);
        Navigator.of(
          tester.element(find.byKey(const ValueKey('native-free-player'))),
        ).pop();
        await pump(tester);
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(360);
        await tester.pump();
        final capture = Platform.environment['NAV_MATCH_LINES_CAPTURE'];
        if (capture != null) {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey('target-match-detail-capture')),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final file = File('../../.local/nav-match-lines/$capture.png');
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }
        expect(find.byType(TmdbLineSelector), findsOneWidget);
        final selector = tester.widget<TmdbLineSelector>(
          find.byType(TmdbLineSelector),
        );
        expect(selector.lines.map((line) => line.flag), [
          '自动匹配',
          '来源A · 第一季',
          '来源B · 第一季',
        ]);
        expect(selector.episodeCounts['来源A · 第一季'], 2);
        expect(selector.episodeCounts['来源B · 第一季'], 2);
        expect(selector.selectedFlag, '自动匹配');
        expect(
          find.byKey(const ValueKey('nav-source-episode-swap')),
          findsNothing,
          reason: '真实线路栏已有换源入口，不重复显示',
        );
        expect(state.selectedSite?.key, 'nav');

        selector.onChanged!(selector.lines.last);
        await pump(tester);
        final strips = tester.widgetList<TmdbEpisodeStrip>(
          find.byType(TmdbEpisodeStrip),
        );
        expect(strips, hasLength(1));
        final strip = strips.single;
        strip.onTap!(0, strip.cards.first);
        await pump(tester);
        expect(state.attempts.last, 'b:http://media.test/b/1.mp4');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'matching appends lines before resolution and ignores covered-route arrivals mode=$mode',
      (tester) async {
        await tester.runAsync(
          () => state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings.copyWith(mode: mode),
          ),
        );
        final resolveA = Completer<PlaybackDecision?>();
        state.pendingResolves['a'] = resolveA;
        client.gateB = Completer<void>();
        await mountNavDetail(tester);
        if (mode == NavigationPlaybackMode.autoPlay) {
          await tester.scrollUntilVisible(
            find.byType(TmdbLineSelector),
            300,
            scrollable: find.byType(Scrollable).first,
          );
        } else {
          expect(find.byType(TmdbLineSelector), findsNothing);
        }
        await tapFirstEpisode(tester);
        expect(
          tester
              .widget<TmdbLineSelector>(find.byType(TmdbLineSelector))
              .lines
              .map((line) => line.flag),
          ['自动匹配', '来源A · 第一季'],
        );
        final navigator = Navigator.of(tester.element(find.byType(DetailPage)));
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
        await pump(tester);
        client.gateB!.complete();
        resolveA.completeError(AppError(AppErrorKind.siteHttp, 'late error'));
        await pump(tester);
        navigator.pop();
        await pump(tester);
        expect(
          tester
              .widget<TmdbLineSelector>(find.byType(TmdbLineSelector))
              .lines
              .map((line) => line.flag),
          ['自动匹配', '来源A · 第一季'],
        );
        expect(state.attempts, ['a:http://media.test/a/1.mp4']);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('replaced discovery rejects cached-line resolution success', (
    tester,
  ) async {
    await tester.runAsync(
      () => state.setNavigationPlaybackSettings(
        state.navigationPlaybackSettings.copyWith(
          mode: NavigationPlaybackMode.autoPlay,
        ),
      ),
    );
    final transitions = _NativeFreePlayerTransitions();
    final pending = Completer<PlaybackDecision?>();
    state.pendingResolves['a'] = pending;
    await mountNavDetail(tester, playerTransitions: transitions);
    await tapFirstEpisode(tester);
    expect(state.attempts, ['a:http://media.test/a/1.mp4']);
    final replacement = state.createNavigationPlaybackSession(
      state.navigationPlaybackTargetFor(Vod(vodId: 'other', vodName: 'Other')),
    );
    addTearDown(replacement.dispose);
    pending.complete(
      const PlaybackDecision(
        action: PlaybackAction.direct,
        url: 'http://media.test/a/resolved.mp4',
      ),
    );
    await pump(tester);
    expect(find.byKey(const ValueKey('native-free-player')), findsNothing);
    expect(state.attempts, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'cached automatic line error stays on detail without hidden fallback',
    (tester) async {
      client.gateB = Completer<void>();
      state.failures['a'] = AppError(
        AppErrorKind.siteHttp,
        'HTTP 400',
        statusCode: 400,
      );
      state.failures['b'] = AppError(
        AppErrorKind.siteCancelled,
        'fixture stops before native playback',
      );
      await mountNavDetail(tester);

      await tapFirstEpisode(tester);
      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      client.gateB!.complete();
      await pump(tester);

      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      expect(
        find.byKey(const ValueKey('detail-playback-failed')),
        findsOneWidget,
      );
      expect(find.byType(PlayerPage), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'cached resolution failure leaves manual swap available without uncaught error',
    (tester) async {
      client.gateB = Completer<void>();
      state.failures['a'] = AppError(
        AppErrorKind.siteHttp,
        'HTTP 400',
        statusCode: 400,
      );
      state.failures['b'] = StateError('connection reset');
      await mountNavDetail(tester);

      await tapFirstEpisode(tester);
      client.gateB!.complete();
      await pump(tester);

      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.byType(DetailPage), findsOneWidget);
      expect(
        find.byKey(const ValueKey('detail-playback-failed')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      final swap = find.byKey(const ValueKey('detail-playback-failed-swap'));
      await tester.ensureVisible(swap);
      await tester.tap(swap);
      await pump(tester);
      expect(find.byKey(const ValueKey('source-swap-sheet')), findsOneWidget);
      expect(state.attempts, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'explicit siteCancelled stops immediately without attempting second candidate',
    (tester) async {
      state.failures['a'] = AppError(AppErrorKind.siteCancelled, '用户取消');
      state.failures['b'] = AppError(
        AppErrorKind.siteCancelled,
        'fixture stops before native playback',
      );
      await mountNavDetail(tester);

      await tapFirstEpisode(tester);

      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      expect(find.byType(PlayerPage), findsNothing);
      expect(
        toastCenter.toasts.where(
          (toast) => toast.message.contains('未找到该集的匹配线路，请手动换源。'),
        ),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'leaving detail while candidate resolution fails stops with no next attempt or stale toast',
    (tester) async {
      final pendingResolve = Completer<PlaybackDecision?>();
      state.pendingResolves['a'] = pendingResolve;
      state.failures['b'] = AppError(
        AppErrorKind.siteCancelled,
        'fixture stops before native playback',
      );
      await mountNavDetail(tester);

      await tapFirstEpisode(tester);
      expect(state.attempts, ['a:http://media.test/a/1.mp4']);

      await tester.pumpWidget(const SizedBox());
      pendingResolve.completeError(
        AppError(AppErrorKind.siteHttp, 'HTTP 400', statusCode: 400),
      );
      await pump(tester);

      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      expect(toastCenter.toasts, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'null cached-line resolution asks for recovery without hidden fallback',
    (tester) async {
      final pending = Completer<PlaybackDecision?>();
      state.pendingResolves['a'] = pending;
      await mountNavDetail(tester);
      await tapFirstEpisode(tester);
      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      pending.complete(null);
      await pump(tester);
      expect(state.attempts, ['a:http://media.test/a/1.mp4']);
      expect(
        find.byKey(const ValueKey('detail-playback-failed')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final obsolete in [
    'covered route',
    'replaced config',
    'replaced session',
  ]) {
    for (final outcome in ['error', 'success']) {
      testWidgets('$obsolete ignores late resolution $outcome', (tester) async {
        final pending = Completer<PlaybackDecision?>();
        state.pendingResolves['a'] = pending;
        await mountNavDetail(tester);
        await tapFirstEpisode(tester);
        expect(state.attempts, ['a:http://media.test/a/1.mp4']);

        if (obsolete == 'covered route') {
          unawaited(
            Navigator.of(tester.element(find.byType(DetailPage))).push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Other page')),
              ),
            ),
          );
          await pump(tester);
        } else if (obsolete == 'replaced config') {
          await tester.runAsync(
            () => state.importConfig(
              jsonEncode({
                'sites': [
                  {
                    'key': 'nav',
                    'name': '新导航',
                    'type': 1,
                    'api': 'http://new.test/nav',
                    'indexs': 1,
                    'changeable': 0,
                  },
                  {
                    'key': 'b',
                    'name': '新B',
                    'type': 1,
                    'api': 'http://new.test/b',
                  },
                ],
              }),
            ),
          );
        } else {
          final replacement = state.createNavigationPlaybackSession(
            state.navigationPlaybackTargetFor(
              Vod(vodId: 'other', vodName: 'Other'),
            ),
          );
          addTearDown(replacement.dispose);
        }
        if (outcome == 'error') {
          pending.completeError(
            AppError(AppErrorKind.siteHttp, 'late HTTP 400'),
          );
        } else {
          pending.complete(
            const PlaybackDecision(
              action: PlaybackAction.direct,
              url: 'http://media.test/late.mp4',
            ),
          );
        }
        await pump(tester);
        expect(state.attempts, ['a:http://media.test/a/1.mp4']);
        expect(find.byType(PlayerPage), findsNothing);
        expect(toastCenter.toasts, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}

// Replace only the native player body; keep the real push/pop route lifecycle.
class _NativeFreePlayerTransitions extends PageTransitionsBuilder {
  PlaybackRequest? request;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (route is MaterialPageRoute<T>) {
      final page = route.builder(context);
      if (page is PlayerPage) {
        request = page.request;
        return const Scaffold(
          key: ValueKey('native-free-player'),
          body: Text('Native player boundary'),
        );
      }
    }
    return child;
  }
}

class _FailureState extends AppState with ExternalMetaOff {
  _FailureState({
    required super.paths,
    required super.log,
    required super.httpClient,
  });

  final attempts = <String>[];
  final failures = <String, Object>{};
  final pendingResolves = <String, Completer<PlaybackDecision?>>{};
  final _tmdbClient = _FailureTmdbClient();
  late final TmdbState _fixtureTmdb = _buildTmdb(_tmdbClient);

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
    final siteKey = siteOverride?.key ?? '';
    attempts.add('$siteKey:$episodeTarget');
    final pending = pendingResolves.remove(siteKey);
    if (pending != null) return pending.future;
    final failure = failures[siteKey];
    if (failure != null) throw failure;
    throw AppError(AppErrorKind.siteCancelled, 'fixture default stop');
  }
}

class _TargetClient extends http.BaseClient {
  Completer<void>? gateB;
  bool includeAncillary = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final q = request.url.queryParameters;
    final isNav = request.url.path == '/nav';
    if (!isNav && q.containsKey('wd') && request.url.path == '/b') {
      await gateB?.future;
    }
    final body = {
      'page': 1,
      'pagecount': 1,
      'list': [
        if (isNav && q.containsKey('ids') ||
            (!isNav && (q.containsKey('wd') || q.containsKey('ids'))))
          {
            'vod_id': isNav ? 'nav-film' : 'film',
            'vod_name': '电影',
            'vod_year': '2026',
            if (!isNav && q.containsKey('ids'))
              'vod_play_from': includeAncillary ? r'第一季$$$花絮$$$空线路' : '第一季',
            if (!isNav && q.containsKey('ids'))
              'vod_play_url':
                  [
                    for (var i = 1; i <= 2; i++)
                      'S01E$i\$http://media.test${request.url.path}/$i.mp4',
                  ].join('#') +
                  (includeAncillary
                      ? r'$$$预告$http://media.test/trailer.mp4$$$'
                      : ''),
          },
      ],
    };
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
    );
  }
}

TmdbState _buildTmdb(http.Client client) {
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

class _FailureTmdbClient extends http.BaseClient {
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
          {'season_number': 1, 'episode_count': 2},
        ],
      };
    } else if (path.endsWith('/season/1')) {
      body = {
        'season_number': 1,
        'episodes': [
          for (var i = 1; i <= 2; i++)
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
