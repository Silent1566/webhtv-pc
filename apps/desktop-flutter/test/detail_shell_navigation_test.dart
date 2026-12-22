import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/detail_recommendations.dart';
import 'package:webhtv_pc/ui/glass_dialog.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/tmdb_detail_page.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/tmdb_episode_detail.dart';

import 'detail_shell_navigation_visual_test.dart'
    show flowVod, flowPersonService, mountFlowRoot;
import 'site_picker_origin_visual_test.dart'
    show StationFixture, StationFixtureState, loadStationFonts;
import 'support/detail_test_seams.dart';
import 'support/libmpv_guard.dart';
import 'support/player_page_harness.dart';
import 'support/widget_settle.dart';

final _dock = find.byKey(const ValueKey('shell-dock'));
Finder _item(int index) => find.byKey(ValueKey('shell-dock-item-$index'));

double _opacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find.ancestor(of: _dock, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

Future<void> _wake(WidgetTester tester, {bool dwell = false}) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  await mouse.addPointer(location: const Offset(10, 300));
  final rect = tester.getRect(_dock);
  await mouse.moveTo(
    Offset(rect.center.dx, dwell ? rect.top + 2 : size.height - 1),
  );
  await tester.pump();
  if (dwell) {
    await tester.pump(const Duration(milliseconds: 149));
    expect(_opacity(tester), 0);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 300));
  expect(_opacity(tester), 1);
  await mouse.removePointer();
}

Future<void> _choose(WidgetTester tester, int index) async {
  await _wake(tester);
  await tester.tap(_item(index));
  await settle(tester);
}

Future<StationFixture> _mount(
  WidgetTester tester, {
  bool nonFirst = false,
}) async {
  final fixture = (await tester.runAsync(StationFixture.create))!;
  addTearDown(fixture.dispose);
  await mountFlowRoot(tester, fixture.state, nonFirst: nonFirst);
  return fixture;
}

Future<void> _source(WidgetTester tester, AppState state) async {
  Navigator.of(tester.element(find.byType(AppShell))).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => DetailPage(state: state, vod: flowVod),
    ),
  );
  await settle(tester);
  state.seedDetailForTest(vod: flowVod);
  await settle(tester);
  expect(find.byType(DetailPage), findsOneWidget);
  expect(_dock, findsOneWidget);
  expect(find.byType(ShellHeader), findsNothing);
}

TmdbService _mediaService() => TmdbService(
  config: () => const TmdbConfig(apiKey: 'local-fixture'),
  client: MockClient((request) async {
    final path = request.url.path;
    final Map<String, Object?> data;
    if (path.contains('/episode/')) {
      data = {
        'id': 421,
        'name': '相逢',
        'season_number': 1,
        'episode_number': 1,
        'overview': '本地单集详情',
        'guest_stars': [],
        'images': {'stills': []},
      };
    } else if (path.endsWith('/season/1')) {
      data = {
        'id': 420,
        'season_number': 1,
        'episodes': [
          {
            'id': 421,
            'name': '相逢',
            'season_number': 1,
            'episode_number': 1,
            'overview': '本地单集详情',
            'air_date': '2026-01-01',
          },
        ],
      };
    } else if (path.endsWith('/tv/42')) {
      data = {
        'id': 42,
        'name': '山海之间',
        'overview': '本地剧集详情',
        'first_air_date': '2026-01-01',
        'number_of_seasons': 1,
        'seasons': [
          {'id': 420, 'season_number': 1, 'episode_count': 1, 'name': '第1季'},
        ],
        'credits': {
          'cast': [
            {'id': 7, 'name': '林一', 'character': '旅人'},
          ],
          'crew': [],
        },
        'images': {'backdrops': [], 'posters': []},
        'videos': {'results': []},
        'recommendations': {'results': []},
        'similar': {'results': []},
      };
    } else {
      data = {'results': []};
    }
    return http.Response(
      jsonEncode(data),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }),
);

const _tv = TmdbItem(tmdbId: 42, mediaType: TmdbMediaType.tv, title: '山海之间');

Future<void> _tmdb(WidgetTester tester) async {
  final context = tester.element(find.byType(DetailPage));
  Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => TmdbDetailPage(
        service: _mediaService(),
        identity: _tv.identity!,
        initialItem: _tv,
      ),
    ),
  );
  await settle(tester);
  expect(find.byType(TmdbDetailPage), findsOneWidget);
  expect(_dock, findsOneWidget);
}

Future<void> _person(WidgetTester tester, BuildContext context) async {
  Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => TmdbPersonPage(
        service: flowPersonService(),
        person: const TmdbPerson(personId: 7, name: '林一'),
      ),
    ),
  );
  await settle(tester);
  expect(find.byType(TmdbPersonPage), findsOneWidget);
  expect(_dock, findsOneWidget);
}

void _expectRoot(
  WidgetTester tester,
  State rootState,
  ModalRoute<dynamic>? rootRoute,
  int index,
) {
  expect(find.byType(DetailPage), findsNothing);
  expect(find.byType(TmdbDetailPage), findsNothing);
  expect(find.byType(TmdbPersonPage), findsNothing);
  expect(
    find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_EpisodeDetailsPage',
    ),
    findsNothing,
  );
  expect(tester.state(find.byType(AppShell)), same(rootState));
  expect(ModalRoute.of(tester.element(find.byType(AppShell))), same(rootRoute));
  expect(rootRoute!.isCurrent, isTrue);
  expect(find.byType(AppShell), findsOneWidget);
  expect(tester.widget<ShellDock>(find.byType(ShellDock)).selectedIndex, index);
  const pages = [
    'HomePage',
    'BrowsePage',
    'LivePage',
    'SearchPage',
    'HistoryPage',
    'FavoritesPage',
    'FollowingPage',
    'SettingsPage',
  ];
  final page = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == pages[index],
  );
  expect(page, findsOneWidget);
  expect(
    tester.getRect(page).overlaps(const Rect.fromLTWH(0, 64, 1280, 736)),
    isTrue,
  );
  expect(tester.takeException(), isNull);
}

class _PendingDetailState extends AppState with ExternalMetaOff {
  _PendingDetailState({required super.paths, required http.Client client})
    : super(
        log: MemoryOnlyLogService(),
        httpClient: client,
        warmAutoRoutes: false,
      );

  final detailLoads = <String>[];

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) {
    detailLoads.add(vod.vodId);
    return super.loadDetail(
      vod,
      serviceOverride: serviceOverride,
      siteOverride: siteOverride,
    );
  }

  @override
  Future<void> loadHome(Site site) async {}
  @override
  Future<void> startupConfigRefresh() async {}
  @override
  Future<void> maybeAutoCheckForUpdates() async {}
}

class _CountingStationState extends StationFixtureState {
  _CountingStationState({required super.paths});

  int browseEntries = 0;
  int detailClears = 0;

  @override
  void enterCurrentVod() {
    browseEntries++;
    super.enterCurrentVod();
  }

  @override
  void clearDetail() {
    detailClears++;
    super.clearDetail();
  }
}

void main() {
  setUpAll(loadStationFonts);

  testWidgets(
    'actual nested browsing exits to every visible root destination, including same index',
    (tester) async {
      final fixture = await _mount(tester, nonFirst: true);
      final root = tester.state(find.byType(AppShell));
      final route = ModalRoute.of(tester.element(find.byType(AppShell)));
      expect(route!.isFirst, isFalse);
      fixture.state.database!.upsertFollowing(
        Following(
          seriesKey: 'flow-unread',
          season: 0,
          siteKey: 'alpha',
          vodId: 'unread',
          vodName: '本地追剧',
          latestReleasedEpisode: 3,
        ),
      );
      for (var index = 0; index < 8; index++) {
        await _source(tester, fixture.state);
        if (index == 0) {
          await _tmdb(tester);
          await _person(tester, tester.element(find.byType(TmdbDetailPage)));
          unawaited(
            showTmdbEpisodeDetails(
              tester.element(find.byType(TmdbPersonPage)),
              card: const TmdbEpisodeCard(
                number: 1,
                seasonNumber: 1,
                title: '相逢',
              ),
              sourceName: '本地单集',
              item: _tv,
              service: _mediaService(),
              actionLabel: '搜索站源',
            ),
          );
          await settle(tester);
          expect(
            find.byKey(const ValueKey('tmdb-episode-details')),
            findsOneWidget,
          );
          expect(_dock, findsOneWidget);
        }
        expect(
          tester.widget<ShellDock>(find.byType(ShellDock)).updateCount,
          fixture.state.followingUpdateCount,
        );
        expect(
          find.descendant(of: _item(6), matching: find.text('1')),
          findsOneWidget,
        );
        await _choose(tester, index);
        _expectRoot(tester, root, route, index);
        expect(fixture.state.detailResult, isNull);
      }
      await _source(tester, fixture.state);
      await _choose(tester, 7);
      _expectRoot(tester, root, route, 7);
      expect(fixture.state.followingUpdateCount, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'native Back pops one level and preserves source scroll before Dock root exit',
    (tester) async {
      final fixture = await _mount(tester);
      final root = tester.state(find.byType(AppShell));
      await _source(tester, fixture.state);
      final sourceState = tester.state(find.byType(DetailPage));
      final scroll = find
          .descendant(
            of: find.byType(DetailPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(scroll, const Offset(0, -500));
      await tester.pumpAndSettle();
      final position = tester.state<ScrollableState>(scroll).position.pixels;
      await _person(tester, tester.element(find.byType(DetailPage)));
      await tester.pageBack();
      await settle(tester);
      expect(tester.state(find.byType(DetailPage)), same(sourceState));
      expect(tester.state<ScrollableState>(scroll).position.pixels, position);
      expect(fixture.state.detailResult, isNotNull);
      expect(
        tester.state(find.byType(AppShell, skipOffstage: false)),
        same(root),
      );
      expect(_dock, findsOneWidget);
      await _choose(tester, 0);
      expect(find.byType(DetailPage), findsNothing);
      expect(fixture.state.detailResult, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'actual source dual-zone dwell and edge wake plus real Tab retain full viewport',
    (tester) async {
      final fixture = await _mount(tester);
      await _source(tester, fixture.state);
      expect(tester.getRect(find.byType(DetailPage)).bottom, 800);
      expect(
        ShellNavigationPage.bottomInsetOf(
          tester.element(find.byType(DetailPage)),
        ),
        96,
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacity(tester), 0);
      await _wake(tester, dwell: true);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacity(tester), 0);
      await _wake(tester);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacity(tester), 0);
      var dockFocused = false;
      for (var i = 0; i < 40 && !dockFocused; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        final focus = FocusManager.instance.primaryFocus?.context;
        dockFocused =
            focus != null &&
            focus.findAncestorWidgetOfExactType<ShellDock>() != null;
      }
      expect(dockFocused, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacity(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  for (final modal in ['dialog', 'confirmation', 'photo']) {
    testWidgets(
      'actual detail $modal native barrier prevents Dock hit and focus leakage',
      (tester) async {
        final fixture = await _mount(tester);
        await _source(tester, fixture.state);
        final detail = tester.state(find.byType(DetailPage));
        final context = tester.element(find.byType(DetailPage));
        final nav = Navigator.of(context);
        final route = ModalRoute.of(context);
        final savedDestination = tester
            .widget<ShellDock>(find.byType(ShellDock))
            .onDestinationSelected;
        if (modal == 'photo') {
          unawaited(
            showTmdbPhotoViewer(
              context,
              urls: ['https://fixture.test/photo.png'],
              url: 'https://fixture.test/photo.png',
              title: '本地图片',
            ),
          );
        } else {
          unawaited(
            showGlassDialog<void>(
              context: context,
              barrierDismissible: modal != 'confirmation',
              builder: (dialogContext) => GlassAlertDialog(
                title: Text(modal),
                content: const Text('详情上的原生模态路由'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('关闭弹窗'),
                  ),
                ],
              ),
            ),
          );
        }
        await settle(tester);
        expect(route!.isCurrent, isFalse);
        if (_dock.evaluate().isNotEmpty) {
          expect(ModalRoute.of(tester.element(_dock)), same(route));
          expect(
            find.descendant(of: find.byType(DetailPage), matching: _dock),
            findsOneWidget,
          );
        }
        expect(_item(0).hitTestable(), findsNothing);
        if (_dock.evaluate().isNotEmpty) {
          final render = tester.renderObject(_dock);
          expect(
            tester
                .hitTestOnBinding(const Offset(640, 770))
                .path
                .any((entry) => identical(entry.target, render)),
            isFalse,
          );
        }
        for (var i = 0; i < 12; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final focus = FocusManager.instance.primaryFocus?.context;
          expect(focus?.findAncestorWidgetOfExactType<ShellDock>(), isNull);
        }
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(640, 799));
        await tester.pump(const Duration(milliseconds: 200));
        expect(_item(0).hitTestable(), findsNothing);
        if (_dock.evaluate().isNotEmpty) {
          final render = tester.renderObject(_dock);
          expect(
            tester
                .hitTestOnBinding(const Offset(640, 770))
                .path
                .any((entry) => identical(entry.target, render)),
            isFalse,
          );
        }
        await mouse.removePointer();
        savedDestination(4);
        await tester.pump();
        expect(route.isCurrent, isFalse);
        expect(find.byType(DetailPage), findsOneWidget);
        if (modal == 'confirmation') {
          await tester.tapAt(const Offset(640, 799));
          await tester.pump();
          expect(route.isCurrent, isFalse);
        }
        nav.pop();
        await settle(tester);
        expect(tester.state(find.byType(DetailPage)), same(detail));
        expect(route.isCurrent, isTrue);
        expect(_dock, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets(
    'actual PlayerPage above eligible detail has zero Dock and closes to same detail',
    (tester) async {
      final fixture = await _mount(tester);
      await _source(tester, fixture.state);
      final detail = tester.state(find.byType(DetailPage));
      installMediaKitMocks(tester);
      final nav = Navigator.of(tester.element(find.byType(DetailPage)));
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(
            state: fixture.state,
            request: PlaybackRequest.localFile(
              path: '${fixture.temp.path}/controlled-unavailable.mp4',
            ),
          ),
        ),
      );
      await settlePlayerPage(tester, times: 4);
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(_dock, findsNothing);
      expect(
        shellDockBottomInsetOf(tester.element(find.byType(PlayerPage))),
        0,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 799));
      await tester.pump(const Duration(milliseconds: 250));
      expect(_dock, findsNothing);
      await mouse.removePointer();
      nav.pop();
      await settlePlayerPage(tester, times: 4);
      expect(tester.state(find.byType(DetailPage)), same(detail));
      expect(_dock, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await settlePlayerPage(tester, times: 4);
      expect(tester.takeException(), isNull);
    },
    skip: libmpvUnavailableReason != null,
  );

  testWidgets(
    'actual root search reset and settings reentry survive detail and live theme change',
    (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      final theme = ValueNotifier(Brightness.dark);
      addTearDown(theme.dispose);
      await mountFlowRoot(tester, fixture.state, theme: theme);
      final root = tester.state(find.byType(AppShell));
      tester.widget<HomePage>(find.byType(HomePage)).onSearch('保留搜索来源');
      await settle(tester);
      expect(
        tester.widget<SearchPage>(find.byType(SearchPage)).initialKeyword,
        '保留搜索来源',
      );
      final searchState = tester.state(find.byType(SearchPage));
      await _source(tester, fixture.state);
      await tester.tap(find.byTooltip('返回'));
      await settle(tester);
      expect(tester.state(find.byType(SearchPage)), same(searchState));
      await _source(tester, fixture.state);
      theme.value = Brightness.light;
      await settle(tester);
      expect(
        Theme.of(tester.element(find.byType(DetailPage))).brightness,
        Brightness.light,
      );
      expect(_dock, findsOneWidget);
      await _choose(tester, 3);
      expect(
        tester.widget<SearchPage>(find.byType(SearchPage)).initialKeyword,
        isNull,
      );
      expect(tester.state(find.byType(AppShell)), same(root));
      await _choose(tester, 7);
      await tester.tap(
        find.byKey(const ValueKey('settings-category-playback')),
      );
      await settle(tester);
      expect(
        find.byKey(const ValueKey('settings-category-content-playback')),
        findsOneWidget,
      );
      final settingsState = tester.state(find.byType(SettingsCategoriesBody));
      await _source(tester, fixture.state);
      await tester.tap(find.byTooltip('返回'));
      await settle(tester);
      expect(
        tester.state(find.byType(SettingsCategoriesBody)),
        same(settingsState),
      );
      expect(
        find.byKey(const ValueKey('settings-category-content-playback')),
        findsOneWidget,
      );
      await _source(tester, fixture.state);
      await _choose(tester, 0);
      await _choose(tester, 7);
      expect(
        find.byKey(const ValueKey('settings-category-content-preferences')),
        findsOneWidget,
      );
      expect(tester.state(find.byType(AppShell)), same(root));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'real AppState pending detail completes after Dock exit without stale result or route',
    (tester) async {
      final response = Completer<http.Response>();
      final started = Completer<void>();
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('detail-dock-pending-'),
      ))!;
      final state = _PendingDetailState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${temp.path}/config',
            'data': '${temp.path}/data',
            'cache': '${temp.path}/cache',
            'state': '${temp.path}/state',
          },
        ),
        client: MockClient((request) async {
          if (request.url.queryParameters['ids'] == flowVod.vodId) {
            if (!started.isCompleted) started.complete();
            return response.future;
          }
          return http.Response('{"list":[]}', 200);
        }),
      );
      addTearDown(() async {
        state.dispose();
        await temp.delete(recursive: true);
      });
      await tester.runAsync(() async {
        await state.bootstrap();
        await File('${state.paths.configDir}/usage-boundary-accepted')
            .writeAsString('flow fixture');
        final id = state.database!.saveConfig(
          name: 'pending fixture',
          origin: 'https://fixture.test/config.json',
          json: {
            'sites': [
              {
                'key': 'pending',
                'name': '本地站点',
                'type': 1,
                'api': 'https://fixture.test/api',
                'searchable': 1,
              },
            ],
          },
          siteCount: 1,
          makeActive: false,
        );
        expect(await state.activateConfigRecord(id), isTrue);
      });
      await mountFlowRoot(tester, state);
      final root = tester.state(find.byType(AppShell));
      Navigator.of(tester.element(find.byType(AppShell))).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(state: state, vod: flowVod),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => started.future.timeout(const Duration(seconds: 3)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(state.detailPhase, LoadPhase.loading);
      expect(_dock, findsOneWidget);
      await _choose(tester, 4);
      expect(state.detailResult, isNull);
      expect(find.byType(DetailPage), findsNothing);
      response.complete(
        http.Response(
          jsonEncode({
            'list': [
              {'vod_id': flowVod.vodId, 'vod_name': '迟到详情'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await settle(tester);
      expect(state.detailResult, isNull);
      expect(state.selectedVod, isNull);
      expect(state.detailPhase, LoadPhase.idle);
      expect(find.byType(DetailPage), findsNothing);
      expect(find.text('迟到详情'), findsNothing);
      expect(tester.state(find.byType(AppShell)), same(root));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual recommendation Dock unwind cancels parent restore before source dispatch',
    (tester) async {
      var originRequests = 0;
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('detail-dock-recommendation-'),
      ))!;
      final state = _PendingDetailState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${temp.path}/config',
            'data': '${temp.path}/data',
            'cache': '${temp.path}/cache',
            'state': '${temp.path}/state',
          },
        ),
        client: MockClient((request) async {
          final query = request.url.queryParameters;
          if (query['ids'] == flowVod.vodId) {
            originRequests++;
            return http.Response(
              jsonEncode({
                'list': [
                  {
                    'vod_id': flowVod.vodId,
                    'vod_name': flowVod.vodName,
                    'vod_content': '真实父页详情',
                    'vod_play_from': 'local',
                    'vod_play_url': r'第1集$https://fixture.test/source.mp4',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (query['ids'] == 'recommendation-child' ||
              query.containsKey('wd')) {
            return http.Response(
              jsonEncode({
                'list': [
                  {
                    'vod_id': 'recommendation-child',
                    'vod_name': '导航剧',
                    'vod_play_from': 'local',
                    'vod_play_url': r'第1集$https://fixture.test/child.mp4',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"list":[]}', 200);
        }),
      );
      addTearDown(() async {
        state.dispose();
        await temp.delete(recursive: true);
      });
      await tester.runAsync(() async {
        await state.bootstrap();
        await File('${state.paths.configDir}/usage-boundary-accepted')
            .writeAsString('recommendation flow');
        final id = state.database!.saveConfig(
          name: 'recommendation fixture',
          origin: 'https://fixture.test/config.json',
          json: {
            'sites': [
              {
                'key': 'local',
                'name': '本地站点',
                'type': 1,
                'api': 'https://fixture.test/api',
                'searchable': 1,
              },
            ],
          },
          siteCount: 1,
          makeActive: false,
        );
        expect(await state.activateConfigRecord(id), isTrue);
      });
      await mountFlowRoot(tester, state);
      final root = tester.state(find.byType(AppShell));
      Navigator.of(tester.element(find.byType(AppShell))).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(state: state, vod: flowVod),
        ),
      );
      await settle(tester);
      expect(originRequests, 1);
      expect(state.detailRequestVodId, flowVod.vodId);
      await tester.drag(
        find
            .descendant(
              of: find.byType(DetailPage),
              matching: find.byType(Scrollable),
            )
            .first,
        const Offset(0, -5000),
      );
      await settle(tester);
      final recommendations = tester.widget<DetailRecommendations>(
        find.byType(DetailRecommendations),
      );
      recommendations.onOpenItem!(
        const TmdbItem(tmdbId: 1399, mediaType: TmdbMediaType.tv, title: '导航剧'),
      );
      await settle(tester);
      expect(
        tester.widget<DetailPage>(find.byType(DetailPage)).vod.vodId,
        'recommendation-child',
      );
      expect(find.byType(DetailPage, skipOffstage: false), findsNWidgets(2));
      await _choose(tester, 4);
      expect(find.byType(DetailPage), findsNothing);
      expect(state.detailResult, isNull);
      expect(state.detailLoads, [
        flowVod.vodId,
        '',
        'recommendation-child',
        flowVod.vodId,
      ]);
      expect(
        originRequests,
        1,
        reason: 'multi-pop cleanup invalidates restore before a second source HTTP request',
      );
      await settle(tester);
      expect(state.detailResult, isNull);
      expect(state.selectedVod, isNull);
      expect(state.detailPhase, LoadPhase.idle);
      expect(find.byType(DetailPage), findsNothing);
      expect(tester.state(find.byType(AppShell)), same(root));
      expect(tester.widget<ShellDock>(find.byType(ShellDock)).selectedIndex, 4);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rapid valid detail callbacks call real root handler once and ignore detached origin',
    (tester) async {
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('detail-dock-rapid-'),
      ))!;
      final state = _CountingStationState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${temp.path}/config',
            'data': '${temp.path}/data',
            'cache': '${temp.path}/cache',
            'state': '${temp.path}/state',
          },
        ),
      );
      addTearDown(() async {
        state.dispose();
        await temp.delete(recursive: true);
      });
      await tester.runAsync(() async {
        await state.bootstrap();
        await File('${state.paths.configDir}/usage-boundary-accepted')
            .writeAsString('rapid flow');
      });
      await mountFlowRoot(tester, state);
      final root = tester.state(find.byType(AppShell));
      final route = ModalRoute.of(tester.element(find.byType(AppShell)));
      await _source(tester, state);
      await _wake(tester);
      expect(_item(1).hitTestable(), findsOneWidget);
      final callback = tester
          .widget<ShellDock>(find.byType(ShellDock))
          .onDestinationSelected;
      final clears = state.detailClears;
      callback(1);
      callback(1);
      await settle(tester);
      _expectRoot(tester, root, route, 1);
      expect(state.browseEntries, 1);
      expect(state.detailClears, clears + 1);
      expect(state.detailResult, isNull);
      callback(1);
      await tester.pump();
      expect(state.browseEntries, 1);
      await _source(tester, state);
      await tester.pumpWidget(const SizedBox.shrink());
      callback(1);
      await tester.pump(const Duration(seconds: 3));
      expect(state.browseEntries, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
