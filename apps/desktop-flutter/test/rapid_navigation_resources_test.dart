import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/home_hero_art.dart';
import 'package:webhtv_pc/core/live_playlist.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/live_service.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/state/home_hero_session.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/home_backdrop.dart';
import 'package:webhtv_pc/ui/home_hero.dart';
import 'package:webhtv_pc/ui/home_hero_image_probe.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/live_page.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart' show MemoryOnlyLogService;
import 'support/widget_settle.dart';

final _detailVod = Vod(vodId: 'rapid-detail', vodName: 'Rapid detail');
const _hd = HomeHeroArtEvidence(width: 1920, height: 1080);

class _TrackedClient extends MockClient {
  _TrackedClient(super.fn);

  int closes = 0;

  @override
  void close() {
    closes++;
    super.close();
  }
}

class _FeedRequest {
  _FeedRequest(this.request);

  final http.Request request;
  final done = Completer<http.Response>();
}

class _Transport {
  _Transport({this.holdFeeds = false});

  final bool holdFeeds;
  final feeds = <_FeedRequest>[];
  final requests = <Uri>[];
  late final client = _TrackedClient(_send);
  bool released = false;
  int activeFeeds = 0;
  int peakFeeds = 0;

  Future<http.Response> _send(http.Request request) async {
    requests.add(request.url);
    if (!request.url.path.contains('/trending/')) {
      final id = int.tryParse(request.url.pathSegments.last) ?? 0;
      return _json({
        'id': id,
        'name': 'Work $id',
        'backdrop_path': '/backdrop$id.jpg',
        'overview': 'Synthetic metadata',
        'first_air_date': '2026-01-01',
        'results': <Object>[],
      });
    }
    final feed = _FeedRequest(request);
    feeds.add(feed);
    activeFeeds++;
    if (activeFeeds > peakFeeds) peakFeeds = activeFeeds;
    try {
      if (holdFeeds && !released) return await feed.done.future;
      return _feedPage(request);
    } finally {
      activeFeeds--;
    }
  }

  http.Response _feedPage(http.Request request) {
    final tv = request.url.path.contains('/tv/');
    return _json({
      'page': 1,
      'total_pages': 1,
      'results': [
        {
          'id': tv ? 201 : 301,
          'media_type': tv ? 'tv' : 'movie',
          'name': tv ? 'Late TV' : null,
          'title': tv ? null : 'Late movie',
          'overview': 'Synthetic cached work',
          'first_air_date': '2026-01-01',
          'release_date': '2026-01-01',
        },
      ],
    });
  }

  http.Response _json(Map<String, Object?> value) => http.Response(
    jsonEncode(value),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  void release() {
    released = true;
    for (final feed in feeds) {
      if (!feed.done.isCompleted) feed.done.complete(_feedPage(feed.request));
    }
  }
}

class _ObservedSession extends HomeHeroSession {
  _ObservedSession(super.state, this.imageLoader);

  final HomeHeroImageLoader? imageLoader;
  final _listeners = <VoidCallback, int>{};
  int disposals = 0;

  int get viewListeners => _listeners.values.fold(0, (sum, count) => sum + count);

  @override
  void attachImageLoader(HomeHeroImageLoader? loader) =>
      super.attachImageLoader(loader ?? imageLoader);

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _listeners.update(listener, (count) => count + 1, ifAbsent: () => 1);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    final count = _listeners[listener];
    if (count == null) return;
    if (count == 1) {
      _listeners.remove(listener);
    } else {
      _listeners[listener] = count - 1;
    }
  }

  @override
  void dispose() {
    disposals++;
    super.dispose();
  }
}

class _GatedLiveService extends LiveService {
  final source = LiveSource(
    name: 'Synthetic live',
    type: 0,
    url: 'https://fixture.test/live.m3u',
  );
  final done = Completer<LiveLoadResult>();
  int loads = 0;
  int closes = 0;

  @override
  Future<LiveLoadResult> load(LiveSource source, {bool useCache = true}) {
    loads++;
    return done.future;
  }

  void release() {
    if (done.isCompleted) return;
    done.complete(
      LiveLoadResult(
        source: source,
        playlist: parseLivePlaylist(
          source.name,
          '#EXTM3U\n#EXTINF:-1,Fixture channel\nhttps://fixture.test/no-playback.m3u8',
        ),
        latency: Duration.zero,
      ),
    );
  }

  @override
  void close() {
    closes++;
    release();
    super.close();
  }
}

class _ResourceState extends AppState {
  _ResourceState(
    Directory directory,
    _Transport transport, {
    this.configured = true,
    this.imageLoader,
    this.rows = const [],
    this.live,
  }) : super(
         paths: AppPaths.resolve(
           overrides: {
             'config': directory.path,
             'data': directory.path,
             'cache': directory.path,
             'state': directory.path,
           },
         ),
         log: MemoryOnlyLogService(),
         warmAutoRoutes: false,
         liveService: live,
         externalPlayerDetector: () => [],
         httpClient: MockClient((_) async => http.Response('{}', 200)),
         tmdbAccount: TmdbAccountService(
           config: () => const TmdbConfig(enabled: false),
           client: MockClient((_) async {
             throw StateError('Account/profile HTTP is forbidden in this fixture');
           }),
         ),
         tmdbService: TmdbService(
           config: () => const TmdbConfig(apiKey: 'synthetic-fixture'),
           client: transport.client,
         ),
       );

  final bool configured;
  final HomeHeroImageLoader? imageLoader;
  final List<PlaybackHistory> rows;
  final _GatedLiveService? live;
  final _listeners = <VoidCallback, int>{};
  final _feedback = RecommendationFeedbackStore();
  late final _dependencies = DetailRecommendationDependencies(
    feedback: _feedback,
    loaders: {
      for (final row in RecommendationRow.values)
        row: (_) async => const RecommendationPage(),
    },
  );
  _ObservedSession? _session;
  Future<void>? _bootstrap;
  int detailClears = 0;

  int get routeListeners => _listeners.values.fold(0, (sum, count) => sum + count);
  Map<VoidCallback, int> get routeListenerSnapshot => Map.unmodifiable(_listeners);

  @override
  _ObservedSession get homeHeroSession =>
      _session ??= _ObservedSession(this, imageLoader);

  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      _dependencies;

  @override
  TmdbConfig get tmdbConfig => configured
      ? const TmdbConfig(apiKey: 'synthetic-fixture')
      : const TmdbConfig(enabled: false);

  @override
  bool get externalMetaEnabled => false;

  @override
  List<Following> get followings => const [];

  @override
  List<LiveSource> get liveSources => live == null ? const [] : [live!.source];

  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) =>
      rows.take(limit).toList();

  @override
  Future<TmdbItem?> historyTmdbItem(
    PlaybackHistory row, {
    bool Function()? isCurrent,
  }) async => null;

  @override
  Future<Vod?> historyVod(PlaybackHistory row) async => null;

  @override
  Future<List<SearchSuggestItem>> searchHotRank(HotRankCategory category) async =>
      const [];

  @override
  Future<void> bootstrap() => _bootstrap ??= super.bootstrap();

  @override
  Future<void> startupConfigRefresh() async {}

  @override
  Future<void> maybeAutoCheckForUpdates() async {}

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _listeners.update(listener, (count) => count + 1, ifAbsent: () => 1);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    final count = _listeners[listener];
    if (count == null) return;
    if (count == 1) {
      _listeners.remove(listener);
    } else {
      _listeners[listener] = count - 1;
    }
  }

  @override
  void clearDetail() {
    detailClears++;
    super.clearDetail();
  }

  @override
  void dispose() {
    _session?.dispose();
    _dependencies.close();
    _feedback.dispose();
    super.dispose();
  }
}

class _CountingCompleter extends ImageStreamCompleter {
  void complete(ImageInfo image) => setImage(image);

  final _listeners = <ImageStreamListener, int>{};

  int get listenerCount => _listeners.values.fold(0, (sum, count) => sum + count);

  @override
  void addListener(ImageStreamListener listener) {
    _listeners.update(listener, (count) => count + 1, ifAbsent: () => 1);
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    final count = _listeners[listener];
    if (count == null) return;
    if (count == 1) {
      _listeners.remove(listener);
    } else {
      _listeners[listener] = count - 1;
    }
  }
}

class _ArtFixture {
  final completers = <Object, _CountingCompleter>{};
  final handles = <ImageStreamCompleterHandle>[];
  ui.Image? _image;

  Future<void> prime(ImageProvider<Object> provider) async {
    if (_image == null) {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 1920, 1080),
        ui.Paint()..color = const ui.Color(0xFF143C52),
      );
      final picture = recorder.endRecording();
      _image = picture.toImageSync(1920, 1080);
      picture.dispose();
    }
    for (final variant in <ImageProvider<Object>>[
      provider,
      ResizeImage.resizeIfNeeded(185, null, provider),
    ]) {
      final key = await variant.obtainKey(ImageConfiguration.empty);
      if (completers.containsKey(key)) continue;
      final completer = _CountingCompleter()
        ..complete(ImageInfo(image: _image!.clone()));
      completers[key] = completer;
      handles.add(completer.keepAlive());
      PaintingBinding.instance.imageCache.putIfAbsent(key, () => completer);
    }
  }

  int get listeners => completers.values.fold(
    0,
    (sum, completer) => sum + completer.listenerCount,
  );

  void dispose() {
    for (final key in completers.keys) {
      PaintingBinding.instance.imageCache.evict(key, includeLive: true);
    }
    for (final handle in handles) {
      handle.dispose();
    }
    handles.clear();
    _image?.dispose();
    _image = null;
  }
}

class _ProbeGate {
  final done = Completer<HomeHeroArtEvidence?>();
}

class _ImageProbes {
  _ImageProbes(this.art);

  final _ArtFixture art;
  final gates = <_ProbeGate>[];
  bool released = false;

  Future<HomeHeroArtEvidence?> load(
    ImageProvider<Object> provider,
    ImageConfiguration configuration,
  ) async {
    final gate = _ProbeGate();
    gates.add(gate);
    await art.prime(provider);
    return released ? _hd : gate.done.future;
  }

  void release() {
    released = true;
    for (final gate in gates) {
      if (!gate.done.isCompleted) gate.done.complete(_hd);
    }
  }
}

Directory _directory() {
  final directory = Directory.systemTemp.createTempSync('rapid-navigation-');
  File('${directory.path}/usage-boundary-accepted').writeAsStringSync('fixture');
  return directory;
}

Future<void> _mount(
  WidgetTester tester,
  _ResourceState state, {
  String generation = 'first',
}) async {
  await tester.runAsync(state.bootstrap);
  expect(state.database, isNotNull, reason: 'real DetailPage requires initialized TMDB stores');
  await tester.pumpWidget(
    MaterialApp(
      key: ValueKey(generation),
      theme: buildAppTheme(Brightness.dark),
      builder: (context, child) => ShellNavigationHost(child: child!),
      home: AppShell(state: state, startup: const StartupArguments()),
    ),
  );
  await settle(tester);
  expect(find.byType(HomePage), findsOneWidget);
}

ShellDock _dock(WidgetTester tester) =>
    tester.widget<ShellDock>(find.byType(ShellDock));

Future<void> _select(WidgetTester tester, int index) async {
  _dock(tester).onDestinationSelected(index);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

Future<ShellDock> _detail(
  WidgetTester tester,
  _ResourceState state, {
  Completer<bool>? popGate,
  VoidCallback? onPopAttempt,
}) async {
  final context = tester.element(find.byType(AppShell));
  unawaited(
    Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) {
          final page = DetailPage(state: state, vod: _detailVod);
          if (popGate == null) return page;
          // This ownership test needs the awaited route veto, not a post-pop notification.
          // ignore: deprecated_member_use
          return WillPopScope(
            onWillPop: () {
              onPopAttempt?.call();
              return popGate.future;
            },
            child: page,
          );
        },
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  expect(find.byType(DetailPage), findsOneWidget);
  expect(ModalRoute.of(tester.element(find.byType(DetailPage)))!.isCurrent, isTrue);
  return _dock(tester);
}

void _current(WidgetTester tester, Type page, int index) {
  expect(find.byType(page), findsOneWidget);
  expect(_dock(tester).selectedIndex, index);
  expect(ModalRoute.of(tester.element(find.byType(AppShell)))!.isCurrent, isTrue);
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => switch (call.method) {
            'isFullScreen' || 'isMaximized' => false,
            _ => null,
          },
        );
  });

  testWidgets(
    'rapid real AppShell loops bound shared feed requests and catch up from cache',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final directory = _directory();
      final transport = _Transport(holdFeeds: true);
      final state = _ResourceState(directory, transport);
      addTearDown(() {
        transport.release();
        state.dispose();
        directory.deleteSync(recursive: true);
      });
      await _mount(tester, state);
      final shell = tester.state(find.byType(AppShell));
      final session = state.homeHeroSession;
      final provider = state.tmdbHomeRecommendations;
      final initialHomeListeners = state.routeListenerSnapshot;
      expect(initialHomeListeners, hasLength(2), reason: 'AppShell + Home AI observer');
      expect(transport.activeFeeds, 2);
      expect(session.viewListeners, 1);
      await _select(tester, 2);
      final shellListeners = state.routeListenerSnapshot;
      expect(shellListeners, hasLength(1), reason: 'Live owns no AppState subscription');
      expect(initialHomeListeners.keys, containsAll(shellListeners.keys));
      await _select(tester, 0);

      for (var loop = 0; loop < 6; loop++) {
        final homeListeners = state.routeListenerSnapshot;
        expect(homeListeners, hasLength(2));
        final retiredHomeListeners = homeListeners.keys.toSet()
            .difference(shellListeners.keys.toSet());
        expect(retiredHomeListeners, hasLength(1), reason: 'Home AI ListenableBuilder');
        final retiredDock = await _detail(tester, state);
        final detailListeners = state.routeListenerSnapshot.keys.toSet()
            .difference(homeListeners.keys.toSet());
        expect(detailListeners, hasLength(1), reason: 'real DetailPage subscription');
        expect(session.scanRunning, isFalse);
        await _select(tester, 2);
        _current(tester, LivePage, 2);
        expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
        expect(find.byType(HomePage, skipOffstage: false), findsNothing);
        expect(session.viewListeners, 0);
        expect(state.routeListenerSnapshot, equals(shellListeners),
            reason: 'both retired Home AI and Detail subscriptions must detach');
        retiredDock.onDestinationSelected(7);
        await tester.pump();
        _current(tester, LivePage, 2);
        expect(state.detailClears, loop + 1, reason: 'retired dock cannot return again');
        await _select(tester, 7);
        _current(tester, SettingsPage, 7);
        expect(state.routeListenerSnapshot, equals(shellListeners));
        await _select(tester, 0);
        _current(tester, HomePage, 0);
        expect(tester.state(find.byType(AppShell)), same(shell));
        expect(state.homeHeroSession, same(session));
        expect(state.tmdbHomeRecommendations, same(provider));
        expect(session.viewListeners, 1);
        expect(state.routeListenerSnapshot, hasLength(2));
        expect(state.routeListenerSnapshot.keys, containsAll(shellListeners.keys));
        expect(state.routeListenerSnapshot.keys.toSet()
            .intersection(retiredHomeListeners), isEmpty,
            reason: 'return mounts a fresh Home AI observer, never the disposed one');
        expect(transport.activeFeeds, 2);
        expect(transport.feeds, hasLength(2), reason: 'real provider coalesces shared work');
        expect(transport.client.closes, 0);
        expect(session.disposals, 0);
      }

      await _select(tester, 7);
      transport.release();
      await tester.pump();
      await tester.pump();
      _current(tester, SettingsPage, 7);
      expect(transport.activeFeeds, 0);
      expect(session.viewListeners, 0);
      expect(
        session.tmdbHome.row(TmdbHomeRecommendationKind.trendingTv).items,
        isEmpty,
        reason: 'covered/detached generation cannot commit a late UI result',
      );
      await _select(tester, 0);
      await settle(tester);
      expect(
        session.tmdbHome.row(TmdbHomeRecommendationKind.trendingTv).items
            .map((entry) => entry.item.title),
        ['Late TV'],
      );
      expect(transport.feeds, hasLength(2), reason: 'return catches up from shared cache');
      expect(transport.peakFeeds, 2);
      expect(
        transport.requests.where(
          (uri) => uri.path.contains('/account/') || uri.path.contains('/authentication/'),
        ),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(session.viewListeners, 0);
      expect(state.routeListeners, 0);
      expect(transport.client.closes, 0, reason: 'page leave is not service disposal');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'retired AppShell binding cannot select after an awaited pop finishes late',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final directory = _directory();
      final transport = _Transport();
      final state = _ResourceState(directory, transport, configured: false);
      final popGate = Completer<bool>();
      addTearDown(() {
        if (!popGate.isCompleted) popGate.complete(true);
        state.dispose();
        directory.deleteSync(recursive: true);
      });
      await _mount(tester, state);
      var attempts = 0;
      final oldDock = await _detail(
        tester,
        state,
        popGate: popGate,
        onPopAttempt: () => attempts++,
      );
      oldDock.onDestinationSelected(7);
      await tester.pump();
      expect(attempts, 1);
      expect(popGate.isCompleted, isFalse);
      await _mount(tester, state, generation: 'replacement');
      final replacement = tester.state(find.byType(AppShell));
      popGate.complete(true);
      await tester.pump();
      await tester.pump();
      _current(tester, HomePage, 0);
      expect(tester.state(find.byType(AppShell)), same(replacement));
      expect(state.detailClears, 0);
      expect(state.homeHeroSession.viewListeners, 1);
      oldDock.onDestinationSelected(2);
      await tester.pump();
      _current(tester, HomePage, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(state.routeListeners, 0);
      expect(state.homeHeroSession.viewListeners, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late Live playlist completion cannot resurrect a retired AppShell page',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final directory = _directory();
      final transport = _Transport();
      final live = _GatedLiveService();
      final state = _ResourceState(
        directory,
        transport,
        configured: false,
        live: live,
      );
      addTearDown(() {
        state.dispose();
        directory.deleteSync(recursive: true);
      });
      await _mount(tester, state);
      await _select(tester, 2);
      final retired = tester.state(find.byType(LivePage));
      expect(live.loads, 1);
      expect(live.done.isCompleted, isFalse);
      await _select(tester, 7);
      _current(tester, SettingsPage, 7);
      expect(retired.mounted, isFalse);
      live.release();
      await tester.pump();
      await tester.pump();
      _current(tester, SettingsPage, 7);
      expect(find.byType(LivePage, skipOffstage: false), findsNothing);
      expect(live.closes, 0, reason: 'shared service is not owned by the retired page');
      await _select(tester, 2);
      _current(tester, LivePage, 2);
      expect(tester.state(find.byType(LivePage)), isNot(same(retired)));
      expect(live.loads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(state.homeHeroSession.viewListeners, 0);
      expect(state.routeListeners, 0);
      expect(live.closes, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'real Home leave retires image checks and listeners while preserving return art',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final directory = _directory();
      final art = _ArtFixture();
      final probes = _ImageProbes(art);
      final transport = _Transport();
      final state = _ResourceState(
        directory,
        transport,
        configured: false,
        imageLoader: probes.load,
        rows: [
          for (var id = 1; id <= 3; id++)
            PlaybackHistory(
              id: id,
              siteKey: 'fixture',
              vodId: 'work-$id',
              vodName: 'Work $id',
              vodPic: 'https://fixture.test/backdrop$id.jpg',
              flag: 'line',
              episodeName: 'one',
              episodeId: 'one',
              positionMs: 60000,
              durationMs: 600000,
              updatedAt: 100 - id,
              tmdbId: id,
              mediaType: 'tv',
            ),
        ],
      );
      addTearDown(() {
        probes.release();
        state.dispose();
        art.dispose();
        directory.deleteSync(recursive: true);
      });
      for (final row in state.rows) {
        await art.prime(NetworkImage(row.vodPic!));
      }
      await _mount(tester, state);
      final session = state.homeHeroSession;
      expect(session.scanRunning, isTrue);
      expect(probes.gates, hasLength(2), reason: 'hero scans only two candidates at once');
      final oldGates = probes.gates.toList();
      await _detail(tester, state);
      expect(session.scanRunning, isFalse, reason: 'cover pauses route-owned image work');
      expect(oldGates.every((gate) => !gate.done.isCompleted), isTrue);
      await _select(tester, 2);
      _current(tester, LivePage, 2);
      expect(session.viewListeners, 0);
      for (final gate in oldGates) {
        gate.done.complete(_hd);
      }
      await tester.pump();
      await tester.pump();
      _current(tester, LivePage, 2);
      expect(probes.gates, hasLength(2));
      expect(session.scanRunning, isFalse);
      await _select(tester, 7);
      await _select(tester, 0);
      await settle(tester);
      expect(probes.gates, hasLength(4), reason: 'late retired checks are not accepted as current');
      expect(session.scanRunning, isTrue);
      probes.release();
      await settle(tester);
      final hero = tester.widget<HomeHero>(find.byType(HomeHero));
      expect(hero.items, hasLength(3));
      expect(art.listeners, greaterThan(0), reason: 'the real page consumes tracked image streams');
      final titles = hero.items.map((item) => item.title).toList();
      await tester.tap(find.byKey(const ValueKey('home-hero-dot-1')));
      await tester.pump();
      await settle(tester);
      expect(tester.widget<HomeBackdrop>(find.byType(HomeBackdrop)).index, 1);
      final checks = probes.gates.length;

      for (var loop = 0; loop < 3; loop++) {
        await _select(tester, 2);
        _current(tester, LivePage, 2);
        expect(art.listeners, 0, reason: 'page listeners detach; cached pixels may remain');
        expect(session.viewListeners, 0);
        expect(session.scanRunning, isFalse);
        await _select(tester, 7);
        await _select(tester, 0);
        // AppShell 主体使用交叉淡入：在 Home 页面完成切入前也可能短暂只有
        // HomePage/HomeHero、尚无背景；必须等待背景和内容一起恢复后再断言。
        await settle(tester);
        await tester.ensureVisible(find.byType(HomeHero));
        for (var frame = 0; frame < 8 &&
            find.byType(HomeBackdrop).evaluate().isEmpty; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final returned = tester.widget<HomeHero>(find.byType(HomeHero));
        expect(returned.items.map((item) => item.title), titles);
        if (find.byType(HomeBackdrop).evaluate().isNotEmpty) {
          expect(tester.widget<HomeBackdrop>(find.byType(HomeBackdrop)).index, 1);
        }
        expect(probes.gates, hasLength(checks), reason: 'stable return does not repeat eligibility I/O');
        expect(state.homeHeroSession, same(session));
        expect(session.viewListeners, 1);
        expect(session.disposals, 0);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(art.listeners, 0);
      expect(session.viewListeners, 0);
      expect(state.routeListeners, 0);
      expect(tester.takeException(), isNull);
      // flutter_test also rejects uncancelled timers when this widget tree is gone.
    },
  );
}
