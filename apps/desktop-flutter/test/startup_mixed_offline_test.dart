import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/startup_interaction_trace.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/poster_image.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';

// 不 bootstrap、不装配站源。只替换数据入口；页面投影、滚动和导航走生产代码。
class _ReplayState extends AppState with ExternalMetaOff {
  _ReplayState(AppPaths paths, this.database, this.mock)
    : super(
        paths: paths,
        log: MemoryOnlyLogService(),
        httpClient: mock,
        warmAutoRoutes: false,
      );

  @override
  final AppDatabase database;
  final MockClient mock;
  int recentReads = 0;
  int historyRows = 0;
  int started = 0;
  int finished = 0;
  final stageUs = <StartupTask, int>{};
  final stageRuns = <StartupTask, int>{};

  @override
  T measureStartup<T>(StartupTask task, T Function() action) {
    final watch = Stopwatch()..start();
    try {
      return super.measureStartup(task, action);
    } finally {
      stageUs[task] = (stageUs[task] ?? 0) + watch.elapsedMicroseconds;
      stageRuns[task] = (stageRuns[task] ?? 0) + 1;
    }
  }

  @override
  final Site selectedSite = Site(
    key: 'offline',
    name: '合成站点',
    type: 1,
    api: 'https://fixture.invalid/browse',
  );

  @override
  bool get hasConfig => true;
  @override
  TmdbConfig get tmdbConfig => const TmdbConfig(enabled: false);
  @override
  Future<void> startupConfigRefresh() async {}
  @override
  Future<void> maybeAutoCheckForUpdates() async {}
  @override
  Future<Vod?> historyVod(PlaybackHistory row) async => null;

  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) {
    recentReads++;
    return database.recentHistory(limit: limit, sourceKey: sourceKey ?? '');
  }

  @override
  List<PlaybackHistory> historyLibrary({String? sourceKey}) {
    final rows = database.allHistory(sourceKey: sourceKey ?? '');
    historyRows = rows.length;
    return rows;
  }

  @override
  List<FavoriteEntry> favorites({String? kind}) =>
      database.listFavorites(kind: kind);

  @override
  LoadPhase get contentPhase =>
      started > finished ? LoadPhase.loading : LoadPhase.idle;

  @override
  Future<void> loadHome(Site site) =>
      startupInteractionTrace!.siteHome(() async {
        started++;
        notifyListeners();
        final result = await startupWait(
          StartupWait.httpResponse,
          () => mock.get(Uri.parse(site.api)),
        );
        if (result.statusCode != 200) throw StateError('mock response failed');
        finished++;
        notifyListeners();
      });
}

void _seed(AppDatabase db) {
  for (var i = 0; i < 1000; i++) {
    final series = i ~/ 10;
    db.upsertHistory(
      siteKey: 'offline',
      vodId: 'v$series',
      vodName: '作品$series',
      flag: 'test',
      episodeName: '第${i % 10 + 1}集',
      episodeId: 'e$i',
      positionMs: 10000,
      durationMs: 60000,
      updatedAt: i + 1,
      tmdbId: series + 1,
      mediaType: 'tv',
    );
    db.upsertFavorite(
      kind: 'vod',
      siteKey: 'offline',
      targetId: 'f$i',
      title: '收藏$i',
      updatedAt: i + 1,
    );
  }
}

Future<String> _replay(
  WidgetTester tester,
  AppDatabase db,
  Directory temp, {
  required bool mixed,
}) async {
  final scenario = mixed ? 'mixed' : 'idle';
  final paths = AppPaths.resolve(
    overrides: {
      for (final key in [
        'config',
        'data',
        'cache',
        'state',
        'local',
        'roaming',
      ])
        key: '${temp.path}/$scenario/$key',
    },
  );
  await tester.runAsync(() async {
    await Directory(paths.configDir).create(recursive: true);
    await File('${paths.configDir}/usage-boundary-accepted')
        .writeAsString('test');
  });
  final requests = <Uri>[];
  final response = Completer<http.Response>();
  final mock = MockClient((request) {
    requests.add(request.url);
    return response.future;
  });
  final state = _ReplayState(paths, db, mock);
  final start = tester.binding.clock.now();
  int simulatedMs() =>
      tester.binding.clock.now().difference(start).inMilliseconds;
  final events = <String>[];
  final trace = StartupInteractionTrace(events.add, elapsedMs: simulatedMs);
  state.startupInteractionTrace = trace;
  final home = find.byKey(const ValueKey('home-scroll'));
  int selected() =>
      tester.widget<ShellDock>(find.byType(ShellDock)).selectedIndex;
  final wallUs = <String, int>{};
  // Stopwatch 只量测试宿主上的操作和 pump，非设备上屏、帧率或网络耗时。
  Future<void> measure(String name, Future<void> Function() action) async {
    final watch = Stopwatch()..start();
    await action();
    watch.stop();
    wallUs[name] = (wallUs[name] ?? 0) + watch.elapsedMicroseconds;
  }

  try {
    final app = MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      builder: (context, child) => RepaintBoundary(
        key: const ValueKey('offline-shell-snapshot'),
        child: ShellNavigationHost(child: child!),
      ),
      home: AppShell(
        state: state,
        startup: const StartupArguments(),
        interactionTrace: trace,
      ),
    );
    await measure('mount', () => tester.pumpWidget(app));
    // AppShell 异步检查临时目录标记。真实 I/O 等待不计入首页构建。
    for (var i = 0; i < 100 && home.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await measure('homeBuild', () => tester.pump());
    }
    expect(home, findsOneWidget);
    await tester.pump();
    expect(state.recentReads, greaterThan(0));
    expect(selected(), ShellSection.home.index);
    expect(simulatedMs(), 0);

    // 对齐两组的整秒刻度，扣除唤起 Dock 的模拟时间。trace 只采前 20 秒。
    for (var second = 1; second <= 25; second++) {
      final delta = Duration(milliseconds: second * 1000 - simulatedMs());
      await measure('ticks', () => tester.pump(delta));
      if (!mixed) continue;
      if (second == 3) {
        final scroll = tester
            .state<ScrollableState>(
              find
                  .descendant(of: home, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        expect(scroll.axis, Axis.vertical);
        final before = scroll.pixels;
        final wheel = PointerScrollEvent(
          kind: PointerDeviceKind.mouse,
          position: tester.getCenter(home),
          scrollDelta: const Offset(0, 240),
        );
        await measure('wheel', () async {
          await tester.sendEventToBinding(wheel);
          await tester.pump();
        });
        expect(scroll.pixels, greaterThan(before));
        expect(
          find.byKey(const ValueKey('home-rail-sliver-resume')),
          findsOneWidget,
        );
      }
      const switches = {
        5: (ShellSection.browse, BrowsePage),
        8: (ShellSection.history, HistoryPage),
        11: (ShellSection.favorites, FavoritesPage),
        14: (ShellSection.home, HomePage),
      };
      final step = switches[second];
      if (step != null) {
        final (section, page) = step;
        if (section == ShellSection.browse) {
          expect(state.started, 0);
          expect(requests, isEmpty);
        }
        final target = find.byKey(ValueKey('shell-dock-item-${section.index}'));
        final shell = tester.getRect(find.byType(AppShell));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: shell.center);
        try {
          await mouse.moveTo(Offset(shell.center.dx, shell.bottom - 1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await mouse.moveTo(tester.getCenter(target));
          await tester.pump();
          final point = tester.getCenter(target);
          await measure(section.name, () async {
            await measure('${section.name}Input', () async {
              await mouse.down(point);
              await mouse.up();
            });
            await measure('${section.name}First', () => tester.pump());
            await measure('${section.name}Second', () => tester.pump());
          });
        } finally {
          await mouse.removePointer();
        }
        expect(selected(), section.index);
        expect(find.byType(page), findsOneWidget);
        expect(requests, [Uri.parse(state.selectedSite.api)]);
        expect(state.started, 1);
        expect(state.finished, 0);
        expect(response.isCompleted, isFalse);
        if (section == ShellSection.browse) {
          expect(find.byType(LoadingBlock), findsOneWidget);
        } else if (section == ShellSection.history) {
          expect(state.historyRows, 1000);
          await _expectGrid(
            tester,
            'history-grid',
            100,
            '作品99',
            '作品0',
            measure,
          );
        } else if (section == ShellSection.favorites) {
          await _expectGrid(
            tester,
            'favorites-grid',
            1000,
            '收藏999',
            '收藏0',
            measure,
          );
        }
      }
      if (second == 16) {
        expect(home, findsOneWidget);
        response.complete(http.Response('{"list":[]}', 200));
        await tester.pump();
        await tester.pump();
        expect(state.finished, 1);
      }
    }
    expect(simulatedMs(), 25000);
    expect(tester.takeException(), isNull);
    expect(selected(), ShellSection.home.index);
    expect(home, findsOneWidget);
    expect(requests.length, mixed ? 1 : 0);
    expect(state.started, requests.length);
    expect(state.finished, requests.length);
    final summary = events
        .singleWhere((s) => s.startsWith('event=startup_responsiveness '))
        .split(' ');
    expect(summary, contains('elapsedMs=20000'));
    expect(summary, contains('scrollFrames=${mixed ? 1 : 0}'));
    expect(summary, contains('dockFrames=${mixed ? 4 : 0}'));
    return 'OFFLINE_MIXED scenario=$scenario simMs=${simulatedMs()} '
        'historyPageRows=${state.historyRows} mockRequests=${requests.length} '
        'mockFinished=${state.finished} '
        '${state.stageUs.entries.map((e) => '${e.key.name}Us=${e.value} ${e.key.name}Count=${state.stageRuns[e.key]}').join(' ')} '
        '${summary.singleWhere((s) => s.startsWith('scrollFrames='))} '
        '${summary.singleWhere((s) => s.startsWith('dockFrames='))} '
        '${wallUs.entries.map((e) => '${e.key}WallUs=${e.value}').join(' ')}';
  } finally {
    if (!response.isCompleted) response.complete(http.Response('{}', 200));
    try {
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      trace.dispose();
      state.dispose();
      mock.close();
    }
  }
}

Future<void> _capture(WidgetTester tester, String key) async {
  const stage = String.fromEnvironment('SHELL_CAPTURE_STAGE');
  if (stage != 'before' && stage != 'after') return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('offline-shell-snapshot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        '../../.local/home-pagination/shell-$key-r8-$stage.png',
      );
      file.createSync(exclusive: true);
      file.writeAsBytesSync(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _expectGrid(
  WidgetTester tester,
  String key,
  int count,
  String first,
  String last,
  Future<void> Function(String, Future<void> Function()) measure,
) async {
  final grid = find.byKey(ValueKey(key));
  final bounds = tester.getRect(grid);
  final cards = find.descendant(
    of: grid,
    matching: find.byType(PosterImage, skipOffstage: false),
    skipOffstage: false,
  );
  final mounted = cards.evaluate().length;
  final outside = List.generate(
    mounted,
    (i) => tester.getRect(cards.at(i)),
  ).where((card) => !card.overlaps(bounds)).length;
  debugPrint('GRID_IN_SHELL key=$key mounted=$mounted outside=$outside');
  expect(mounted, greaterThan(0));
  expect(outside, 0, reason: '1280×800 的首帧不额外挂载整个屏外行');
  expect(
    tester.widget<GridView>(grid).childrenDelegate.estimatedChildCount,
    count,
  );
  expect(find.descendant(of: grid, matching: find.text(first)), findsOneWidget);
  await _capture(tester, key);
  final scroll = tester
      .state<ScrollableState>(
        find.descendant(of: grid, matching: find.byType(Scrollable)).first,
      )
      .position;
  await measure('${key}Scroll', () async {
    scroll.jumpTo(240);
    await tester.pump();
  });
  expect(scroll.pixels, 240);
  for (final offset in [480.0, 720.0, 960.0, 720.0, 480.0, 240.0]) {
    scroll.jumpTo(offset);
    await tester.pump();
    expect(scroll.pixels, offset);
    expect(
      cards.evaluate().any((e) {
        final box = e.renderObject! as RenderBox;
        return (box.localToGlobal(Offset.zero) & box.size).overlaps(bounds);
      }),
      isTrue,
    );
  }
  scroll.jumpTo(scroll.maxScrollExtent);
  await tester.pump();
  expect(find.descendant(of: grid, matching: find.text(last)), findsOneWidget);
  scroll.jumpTo(0);
  await tester.pump();
  expect(find.descendant(of: grid, matching: find.text(first)), findsOneWidget);
}

void main() {
  const enabled = bool.fromEnvironment('WEBHTV_OFFLINE_BENCH');
  if (!enabled) return;

  testWidgets('离线对照：首页停留与在途浏览请求期间的 Dock 切换', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('window_manager');
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'isFullScreen' || 'isMaximized' => false,
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('webhtv-mixed-'),
    ))!;
    addTearDown(() => temp.delete(recursive: true));
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    _seed(db);
    expect(db.allHistory(), hasLength(1000));
    expect(db.listFavorites(), hasLength(1000));
    const samples = int.fromEnvironment('OFFLINE_PAIRS', defaultValue: 1);
    expect(samples, inInclusiveRange(1, 10));
    for (var i = 0; i < samples; i++) {
      final idle = await _replay(tester, db, temp, mixed: false);
      final mixed = await _replay(tester, db, temp, mixed: true);
      expect(tester.takeException(), isNull);
      debugPrint('$idle pair=$i');
      debugPrint('$mixed pair=$i');
    }
  });
}
