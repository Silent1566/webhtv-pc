import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_detail_page.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/tmdb_episode_detail.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'site_picker_origin_visual_test.dart' show StationFixture;
import 'support/widget_settle.dart';

const _viewport = Size(1280, 800);
final _dock = find.byKey(const ValueKey('shell-dock'));
final _identity = TmdbIdentity.of(TmdbMediaType.movie, 42)!;

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

TmdbService _service({Future<http.Response> Function(http.Request)? respond}) =>
    TmdbService(
      config: () => const TmdbConfig(apiKey: 'fixture'),
      client: MockClient(
        respond ??
            (request) async {
              if (request.url.path.contains('/person/')) {
                return _json({
                  'id': 7,
                  'name': 'Adapter person',
                  'biography': List.filled(
                    40,
                    'A real person biography.',
                  ).join(' '),
                  'combined_credits': {
                    'cast': [
                      for (var i = 0; i < 24; i++)
                        {
                          'id': 100 + i,
                          'media_type': 'movie',
                          'title': 'Work $i',
                          'release_date': '2024-01-01',
                          'character': 'Actor',
                        },
                    ],
                    'crew': [],
                  },
                });
              }
              if (request.url.path.endsWith('/videos')) {
                return _json({'results': []});
              }
              return _json({
                'id': 42,
                'title': 'Adapter movie',
                'overview': List.filled(50, 'Movie overview.').join(' '),
                'credits': {'cast': [], 'crew': []},
                'images': {'backdrops': [], 'posters': []},
                'recommendations': {'results': []},
                'similar': {'results': []},
                'videos': {'results': []},
              });
            },
      ),
    );

Future<({StationFixture fixture, GlobalKey<NavigatorState> navigator})> _mount(
  WidgetTester tester, {
  required bool bound,
  bool hostOnly = false,
}) async {
  tester.view.physicalSize = _viewport;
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
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      theme: buildAppTheme(Brightness.dark),
      builder: bound || hostOnly
          ? (context, child) => ShellNavigationHost(child: child!)
          : null,
      home: bound
          ? AppShell(state: fixture.state, startup: const StartupArguments())
          : const Scaffold(body: Text('Standalone root')),
    ),
  );
  await settle(tester);
  return (fixture: fixture, navigator: navigator);
}

Future<void> _push(
  WidgetTester tester,
  GlobalKey<NavigatorState> navigator,
  Widget page,
) async {
  unawaited(
    navigator.currentState!.push<void>(
      MaterialPageRoute<void>(builder: (_) => page),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _mainScroll() => find
    .byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.down,
    )
    .first;

EdgeInsets _tail(WidgetTester tester, String kind) {
  if (kind == 'source') {
    final scroll = tester.widget<CustomScrollView>(
      find
          .ancestor(of: _mainScroll(), matching: find.byType(CustomScrollView))
          .first,
    );
    return scroll.slivers.whereType<SliverPadding>().last.padding as EdgeInsets;
  }
  if (kind == 'person') {
    final list = tester.widget<ListView>(
      find.ancestor(of: _mainScroll(), matching: find.byType(ListView)).first,
    );
    return list.padding! as EdgeInsets;
  }
  final scroll = tester.widget<SingleChildScrollView>(
    find
        .ancestor(
          of: _mainScroll(),
          matching: find.byType(SingleChildScrollView),
        )
        .first,
  );
  return (scroll.padding ?? EdgeInsets.zero) as EdgeInsets;
}

double _dockOpacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find.ancestor(of: _dock, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

Future<void> _wake(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 2));
  await tester.pump(const Duration(milliseconds: 220));
  expect(_dockOpacity(tester), 0);
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(3, 400));
  await mouse.moveTo(const Offset(640, 799));
  await tester.pump(const Duration(milliseconds: 150));
  await mouse.moveTo(const Offset(640, 770));
  await tester.pump(const Duration(milliseconds: 220));
  expect(_dockOpacity(tester), 1);
  await mouse.removePointer();
}

Future<void> _openKind(
  WidgetTester tester,
  ({StationFixture fixture, GlobalKey<NavigatorState> navigator}) harness,
  String kind, {
  ValueChanged<TmdbItem>? onOpenItem,
}) async {
  final service = _service();
  switch (kind) {
    case 'source':
      await _push(
        tester,
        harness.navigator,
        DetailPage(
          state: harness.fixture.state,
          vod: Vod(
            vodId: 'adapter',
            vodName: 'Adapter source',
            vodContent: List.filled(80, 'Source overview.').join(' '),
          ),
        ),
      );
    case 'tmdb':
      await _push(
        tester,
        harness.navigator,
        TmdbDetailPage(service: service, identity: _identity),
      );
    case 'person':
      await _push(
        tester,
        harness.navigator,
        TmdbPersonPage(
          service: service,
          person: const TmdbPerson(personId: 7, name: 'Adapter person'),
          onOpenItem: onOpenItem,
        ),
      );
    case 'episode':
      final context = harness.navigator.currentState!.overlay!.context;
      unawaited(
        showTmdbEpisodeDetails(
          context,
          card: TmdbEpisodeCard(
            number: 1,
            title: 'Adapter episode',
            overview: List.filled(180, 'Episode overview.').join(' '),
          ),
        ),
      );
      await tester.pumpAndSettle();
  }
}

void main() {
  for (final kind in ['source', 'tmdb', 'person', 'episode']) {
    for (final bound in [false, true]) {
      testWidgets(
        '$kind ${bound ? 'bound 96 tail and wake' : 'standalone zero added tail'}',
        (tester) async {
          final harness = await _mount(tester, bound: bound);
          await _openKind(tester, harness, kind);
          expect(find.byType(ShellNavigationPage), findsOneWidget);
          final context = tester.element(_mainScroll());
          expect(ShellNavigationPage.bottomInsetOf(context), bound ? 96 : 0);
          final baseline = switch (kind) {
            'person' => 16.0,
            'episode' => AppSpace.lg,
            _ => 0.0,
          };
          final padding = _tail(tester, kind);
          expect(padding.bottom, baseline + (bound ? 96 : 0));
          expect(
            padding.top,
            kind == 'episode'
                ? AppSpace.lg
                : kind == 'person'
                ? 16
                : 0,
          );
          expect(
            tester.getRect(find.byType(Scaffold).first).bottom,
            _viewport.height,
          );
          final safeBottom = kind == 'episode'
              ? MediaQuery.paddingOf(
                  tester.element(find.byType(Scaffold).first),
                ).bottom
              : 0.0;
          expect(
            tester.getRect(_mainScroll()).bottom,
            _viewport.height - safeBottom,
          );
          expect(find.byType(AppBar), findsOneWidget);
          if (bound) {
            expect(_dock, findsOneWidget);
            await _wake(tester);
          } else {
            expect(_dock, findsNothing);
          }
          if (kind == 'tmdb') expect(find.text('播放'), findsNothing);
          harness.navigator.currentState!.pop();
          await tester.pumpAndSettle();
          expect(find.byType(ShellNavigationPage), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
      );
    }
  }

  testWidgets(
    'unbound host leaves a real person page without Dock or added tail',
    (tester) async {
      final harness = await _mount(tester, bound: false, hostOnly: true);
      await _openKind(tester, harness, 'person');
      expect(
        ShellNavigationPage.bottomInsetOf(tester.element(_mainScroll())),
        0,
      );
      expect(_tail(tester, 'person').bottom, 16);
      expect(_dock, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  for (final bound in [false, true]) {
    testWidgets(
      'person last real work stays clickable at maximum scroll bound=$bound',
      (tester) async {
        final harness = await _mount(tester, bound: bound);
        TmdbItem? opened;
        await _openKind(
          tester,
          harness,
          'person',
          onOpenItem: (item) => opened = item,
        );
        final scroll = tester.state<ScrollableState>(_mainScroll()).position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pump();
        final works = find.byWidgetPredicate(
          (widget) =>
              widget is InkWell &&
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'tmdb-person-work-',
              ),
        );
        final last = works.last;
        final rect = tester.getRect(last);
        if (bound) {
          await _wake(tester);
          expect(rect.bottom, lessThanOrEqualTo(tester.getRect(_dock).top));
        } else {
          expect(rect.bottom, lessThanOrEqualTo(_viewport.height));
        }
        final tile = tester.widget<InkWell>(last);
        expect(tile.onTap, isNotNull);
        await tester.tap(last);
        expect(opened, isNotNull);
        expect(opened!.tmdbId, inInclusiveRange(100, 123));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }

  for (final bound in [false, true]) {
    testWidgets(
      'episode final action stays clickable at maximum scroll bound=$bound',
      (tester) async {
        final harness = await _mount(tester, bound: bound);
        var actions = 0;
        unawaited(
          showTmdbEpisodeDetails(
            harness.navigator.currentState!.overlay!.context,
            card: TmdbEpisodeCard(
              number: 2,
              title: 'Final action episode',
              overview: List.filled(180, 'Long episode overview.').join(' '),
            ),
            onAction: () => actions++,
          ),
        );
        await tester.pumpAndSettle();
        final scroll = tester.state<ScrollableState>(_mainScroll()).position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pump();
        final action = find.byKey(const ValueKey('tmdb-episode-action'));
        if (bound) {
          await _wake(tester);
          expect(
            tester.getRect(action).bottom,
            lessThanOrEqualTo(tester.getRect(_dock).top),
          );
        }
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(actions, 1);
        expect(
          find.byKey(const ValueKey('tmdb-episode-details')),
          findsNothing,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'source loading and failed fallback retain wakeable Dock and native back',
    (tester) async {
      final harness = await _mount(tester, bound: true);
      await _openKind(tester, harness, 'source');
      harness.fixture.state.seedDetailForTest(phase: LoadPhase.loading);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      expect(find.byType(ShellNavigationPage), findsOneWidget);
      await _wake(tester);
      harness.fixture.state.seedDetailForTest(
        vod: Vod(vodId: 'adapter', vodName: 'Failed source fallback'),
        phase: LoadPhase.failed,
        error: AppError(AppErrorKind.siteNetwork, 'Fixture source failure'),
      );
      await tester.pump();
      expect(harness.fixture.state.detailPhase, LoadPhase.failed);
      expect(_tail(tester, 'source').bottom, 96);
      await _wake(tester);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(DetailPage), findsNothing);
      expect(harness.fixture.state.detailPhase, LoadPhase.idle);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  for (final pendingLoad in [false, true]) {
    testWidgets(
      'episode Dock Tab focus preserves Escape and cancellation pending=$pendingLoad',
      (tester) async {
        final harness = await _mount(tester, bound: true);
        await _openKind(tester, harness, 'person');
        final parent = tester.state(find.byType(TmdbPersonPage));
        final parentScroll = tester
            .state<ScrollableState>(_mainScroll())
            .position;
        parentScroll.jumpTo(180);
        await tester.pump();
        final pending = Completer<http.Response>();
        unawaited(
          showTmdbEpisodeDetails(
            harness.navigator.currentState!.overlay!.context,
            card: const TmdbEpisodeCard(
              number: 1,
              seasonNumber: 1,
              title: 'Keyboard episode',
            ),
            item: const TmdbItem(
              tmdbId: 42,
              mediaType: TmdbMediaType.tv,
              title: 'Keyboard series',
            ),
            service: pendingLoad
                ? _service(respond: (_) => pending.future)
                : null,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        bool dockFocused() =>
            FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<ShellDock>() !=
            null;
        for (var tabs = 0; tabs < 24 && !dockFocused(); tabs++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(
          dockFocused(),
          isTrue,
          reason: 'real Tab reaches a visible Dock item',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('tmdb-episode-details')),
          findsNothing,
        );
        expect(tester.state(find.byType(TmdbPersonPage)), same(parent));
        expect(parentScroll.pixels, 180);
        if (pendingLoad) {
          pending.complete(
            _json({
              'id': 421,
              'season_number': 1,
              'episode_number': 1,
              'name': 'Late cancelled episode',
            }),
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('Late cancelled episode'), findsNothing);
        expect(
          find.byKey(const ValueKey('tmdb-episode-details')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'pending episode retains Dock, error fallback, and Escape cancellation',
    (tester) async {
      final harness = await _mount(tester, bound: true);
      final pending = Completer<http.Response>();
      unawaited(
        showTmdbEpisodeDetails(
          harness.navigator.currentState!.overlay!.context,
          card: const TmdbEpisodeCard(
            number: 1,
            seasonNumber: 1,
            title: 'Pending episode',
          ),
          item: const TmdbItem(
            tmdbId: 42,
            mediaType: TmdbMediaType.tv,
            title: 'Episode series',
          ),
          service: _service(respond: (_) => pending.future),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await _wake(tester);
      pending.complete(_json({'error': 'fixture error'}, 500));
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Pending episode'), findsWidgets);
      expect(_dock, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tmdb-episode-details')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  for (final kind in ['tmdb', 'person']) {
    testWidgets('$kind loading and error keep wakeable Dock and native back', (
      tester,
    ) async {
      final harness = await _mount(tester, bound: true);
      final pending = Completer<http.Response>();
      final service = _service(respond: (_) => pending.future);
      final page = kind == 'tmdb'
          ? TmdbDetailPage(service: service, identity: _identity)
          : TmdbPersonPage(
              service: service,
              person: const TmdbPerson(personId: 7, name: 'Adapter person'),
            );
      unawaited(
        harness.navigator.currentState!.push<void>(
          MaterialPageRoute<void>(builder: (_) => page),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(ShellNavigationPage), findsOneWidget);
      await _wake(tester);
      pending.complete(_json({'error': 'fixture error'}, 500));
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      expect(find.byType(ShellNavigationPage), findsOneWidget);
      await _wake(tester);
      await tester.tap(find.byType(BackButton).first);
      await tester.pumpAndSettle();
      expect(find.byType(ShellNavigationPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
