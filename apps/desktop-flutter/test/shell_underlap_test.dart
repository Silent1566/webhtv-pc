import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/search_site_scope.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/live_service.dart';
import 'package:webhtv_pc/state/search_state.dart';
import 'package:webhtv_pc/ui/following_page.dart';
import 'package:webhtv_pc/ui/glass_surface.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart' show GlassPane;
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/app_motion.dart';
import 'package:webhtv_pc/ui/tokens.dart';
import 'package:webhtv_pc/ui/glass_chrome.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/widget_settle.dart';
import 'support/test_fonts.dart';

class _State extends AppState {
  _State({required super.paths})
    : super(log: MemoryOnlyLogService(), liveService: _Lives());

  String? wallpaper;
  String? _browseCategory;
  final fixtureSite = Site(
    key: 'test',
    name: '测试站',
    type: 1,
    api: 'https://fixture.test/api',
    searchable: true,
  );
  final fixtureVods = List.generate(
    48,
    (i) => Vod(vodId: 'v$i', vodName: '测试影片 $i'),
  );
  @override
  AppConfig? get config =>
      AppConfig(sites: [fixtureSite], wallpaper: wallpaper);
  @override
  bool get hasConfig => true;
  @override
  Site? get selectedSite => fixtureSite;
  @override
  bool get externalMetaEnabled => false;
  @override
  SiteResult? get homeResult => SiteResult(
    classes: const [VodClass(typeId: 'one', typeName: '电影')],
    filters: const {
      'one': [
        VodFilterGroup(
          key: 'genre',
          name: '类型',
          options: [VodFilterOption(name: '喜剧', value: 'comedy')],
        ),
      ],
    },
    list: fixtureVods,
  );
  @override
  String? get selectedTypeId => _browseCategory;
  @override
  SiteResult? get categoryResult => homeResult;
  @override
  Future<void> loadCategory(
    String typeId, {
    int page = 1,
    Map<String, String>? filters,
  }) async {
    _browseCategory = typeId;
    notifyListeners();
  }

  @override
  void enterCurrentVod() {}
  @override
  List<LiveSource> get liveSources =>
      List.generate(64, (i) => LiveSource(name: '信号 $i', type: 2));
  @override
  List<Following> get followings => List.generate(
    24,
    (i) => Following(
      seriesKey: 'series$i',
      season: 1,
      siteKey: 'test',
      vodId: 'v$i',
      vodName: '测试追剧 $i',
    ),
  );
  @override
  Future<void> loadHome(Site site) async {}
  @override
  MultiSiteSearchOutcome? activeSearch;
  @override
  Future<MultiSiteSearchOutcome> searchAll(
    String keyword, {
    String? siteKey,
    String? group,
    SearchSiteScope? scope,
    int? maxConcurrency,
    Duration timeout = const Duration(seconds: 20),
    bool quick = false,
  }) async {
    final outcome = MultiSiteSearchOutcome(
      runId: 1,
      keyword: keyword,
      siteKey: siteKey ?? '',
      group: group ?? scope?.group ?? '',
      siteKeys: scope?.siteKeys,
      results: [
        if (scope == null || scope.includes(fixtureSite.key))
          SiteSearchEntry(
            siteKey: fixtureSite.key,
            siteName: fixtureSite.name,
            result: SiteResult(list: fixtureVods),
          ),
      ],
    );
    outcome.finished = true;
    activeSearch = outcome;
    notifyListeners();
    return outcome;
  }

  @override
  Future<void> startupConfigRefresh() async {}

  @override
  Future<void> maybeAutoCheckForUpdates() async {}
}

class _Lives extends LiveService {
  @override
  Future<LiveLoadResult> load(
    LiveSource source, {
    bool useCache = true,
  }) async => LiveLoadResult(
    playlist: LivePlaylist(
      sourceName: source.name,
      groups: [
        LiveGroup(
          name: '测试频道',
          channels: List.generate(
            64,
            (i) => LiveChannel(
              name: '频道 $i',
              urls: ['https://fixture.test/live/$i'],
            ),
          ),
        ),
      ],
    ),
    source: source,
    latency: Duration.zero,
  );
}

Future<void> _tapDock(WidgetTester tester, Finder target) async {
  final shell = tester.getRect(find.byType(AppShell));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: shell.center);
  try {
    await mouse.moveTo(Offset(shell.center.dx, shell.bottom - 1));
    await tester.pump();
    await tester.pump(AppMotion.fast);
    await tester.ensureVisible(target);
    await mouse.moveTo(tester.getCenter(target));
    await tester.pump();
    await tester.pump(AppMotion.fast);
    await mouse.down(tester.getCenter(target));
    await mouse.up();
  } finally {
    await mouse.removePointer();
    await tester.pump();
  }
}

void main() {
  setUpAll(() async {
    await loadFixtureFonts();
    final cjk = firstExisting(cjkFontCandidates());
    if (cjk == null) return;
    final bytes = ByteData.sublistView(await cjk.readAsBytes());
    for (final family in ['Roboto', 'Microsoft YaHei UI', 'Noto Sans CJK SC']) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
  });
  testWidgets('统一顶栏固定，七页滚动留在各自工具栏下且壁纸不改变布局', (tester) async {
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('shell-underlap'),
    ))!;
    final paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'cache': '${temp.path}/cache',
        'data': '${temp.path}/data',
        'state': '${temp.path}/state',
      },
    );
    final state = _State(paths: paths);
    addTearDown(() async {
      state.dispose();
      await temp.delete(recursive: true);
    });
    await tester.runAsync(() async {
      await state.bootstrap();
      await File('${paths.configDir}/usage-boundary-accepted')
          .writeAsString('test');
      for (var i = 0; i < 48; i++) {
        state.database!.upsertFavorite(
          kind: 'vod',
          siteKey: 'test',
          targetId: 'v$i',
          title: '影片 $i',
        );
        state.database!.upsertHistory(
          siteKey: 'test',
          vodId: 'v$i',
          vodName: '观看记录 $i',
          flag: '线路',
          episodeName: '第1集',
          episodeId: 'e$i',
          positionMs: 1000,
          durationMs: 5000,
          sourceKey: state.activeSourceKey,
        );
      }
    });
    tester.view.physicalSize = const Size(1440, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final captureKey = GlobalKey();
    final theme = buildAppTheme(
      Platform.environment['SHELL_UNDERLAP_DARK'] == '1'
          ? Brightness.dark
          : Brightness.light,
    );
    Future<void> mount() => tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
            primaryTextTheme: theme.primaryTextTheme.apply(
              fontFamily: 'FixtureCJK',
            ),
          ),
          home: AppShell(state: state, startup: const StartupArguments()),
        ),
      ),
    );
    await mount();
    await settle(tester);
    Finder key(String value) => find.byKey(ValueKey(value));
    final bar = find.byType(GlassTopBar);
    final dock = find.byType(ShellDock);
    final content = find.byType(AppShellTransition);
    final glass = find.descendant(of: bar, matching: find.byType(GlassSurface));
    final barRect = tester.getRect(bar);
    expect(barRect.top, tester.getTopLeft(find.byType(AppShell)).dy);
    expect(barRect.height, kShellContentTopInset);

    void expectFixedHeader(String scene) {
      expect(bar, findsOneWidget, reason: scene);
      expect(
        tester.widget<GlassTopBar>(bar).style,
        GlassTopBarStyle.integrated,
      );
      expect(glass, findsNothing, reason: scene);
      expect(tester.getRect(bar), barRect, reason: scene);
      expect(key('topbar-push').hitTestable(), findsOneWidget, reason: scene);
      expect(tester.getTopLeft(content).dy, barRect.bottom, reason: scene);
      final clip = find.ancestor(of: content, matching: find.byType(ClipRect));
      expect(
        tester.widget<ClipRect>(clip.first).clipBehavior,
        isNot(Clip.none),
      );
    }

    expectFixedHeader('home');
    final home = find.descendant(
      of: key('home-scroll'),
      matching: find.byType(Viewport),
    );
    expect(tester.getTopLeft(home).dy, barRect.bottom);
    final homeDockButton = find.descendant(
      of: key('shell-dock-item-0'),
      matching: find.byType(InkWell),
    );
    tester.widget<InkWell>(homeDockButton).focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(tester.widget<ShellDock>(dock).selectedIndex, 1);
    expectFixedHeader('browse via keyboard');

    final shots = Directory(
      Platform.environment['SHELL_UNDERLAP_CAPTURE_DIR'] ??
          '../../.superpowers/sdd/2026-11-26-style-spike/layout-2/captures',
    );
    final probes = <String, Object?>{};
    Future<void> capture(String key) async {
      if (Platform.environment['CAPTURE_SHELL_UNDERLAP'] != '1') return;
      await tester.runAsync(() async {
        await shots.create(recursive: true);
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage();
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          await File('${shots.path}/$key.png')
              .writeAsBytes(bytes.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    }

    Finder prefix(String value) => find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key as ValueKey<String>).value.startsWith(value),
    );
    final scenarios = [
      (
        id: 'browse',
        label: '点播',
        fixed: key('browse-tab-default'),
        scroll: find.byType(CustomScrollView),
        item: prefix('vod-card-'),
      ),
      (
        id: 'live',
        label: '直播',
        fixed: find.textContaining('未声明 EPG 地址'),
        scroll: key('live-channel-list'),
        item: find.textContaining(RegExp(r'^频道 \d+$')),
      ),
      (
        id: 'search',
        label: '搜索',
        fixed: key('search-input'),
        scroll: key('search-result-list'),
        item: prefix('search-result-test-'),
      ),
      (
        id: 'history',
        label: '最近观看',
        fixed: find.byType(TextField),
        scroll: key('history-grid'),
        item: prefix('history-row-'),
      ),
      (
        id: 'favorites',
        label: '收藏',
        fixed: key('favorites-delete-switch'),
        scroll: key('favorites-grid'),
        item: prefix('favorite-card-'),
      ),
      (
        id: 'following',
        label: '追剧',
        fixed: key('following-check-all'),
        scroll: key('following-list'),
        item: find.byType(FollowingCard),
      ),
      (
        id: 'settings',
        label: '设置',
        fixed: key('settings-category-maintenance'),
        scroll: key('settings-category-content-maintenance'),
        item: key('settings-python-environment-open'),
      ),
    ];
    final picture = (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      for (var i = 0; i < 16; i++) {
        canvas.drawRect(
          Rect.fromLTWH(i * 8.0, 0, 8, 80),
          Paint()
            ..color = i.isEven
                ? const Color(0xff8da6c9)
                : const Color(0xffffdcc3),
        );
      }
      final picture = recorder.endRecording();
      try {
        return await picture.toImage(128, 80);
      } finally {
        picture.dispose();
      }
    }))!;
    addTearDown(picture.dispose);
    for (final scene in scenarios) {
      final nav = find.descendant(of: dock, matching: find.text(scene.label));
      if (scene.id != 'browse') {
        await _tapDock(tester, nav);
        await settle(tester);
      }
      expect(
        tester.widget<ShellDock>(dock).selectedIndex,
        ShellDock.labels.indexOf(scene.label),
        reason: scene.id,
      );
      expectFixedHeader(scene.id);
      if (scene.id == 'search') {
        await tester.enterText(scene.fixed, '测试影片');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settle(tester);
      }
      if (scene.id == 'settings') {
        await tester.ensureVisible(key('settings-category-maintenance'));
        await tester.pumpAndSettle();
        await tester.tap(key('settings-category-maintenance').hitTestable());
        await settle(tester);
      }
      final isBrowse = scene.id == 'browse';
      final fixed = scene.fixed.first;
      final fixedRect = tester.getRect(fixed);
      expect(
        fixedRect.top,
        greaterThanOrEqualTo(barRect.bottom),
        reason: scene.id,
      );
      final area = scene.scroll.first;
      final viewport = find
          .descendant(of: area, matching: find.byType(Viewport))
          .first;
      final viewportRect = tester.getRect(viewport);
      final contentRect = tester.getRect(content);
      final toolbar = switch (scene.id) {
        'browse' => key('browse-refresh'),
        'live' => key('live-group-toggle'),
        _ => fixed,
      };
      if (scene.id == 'settings') {
        expect(viewportRect.left, greaterThanOrEqualTo(fixedRect.right));
      } else {
        expect(
          viewportRect.top,
          greaterThanOrEqualTo(tester.getRect(toolbar).bottom),
          reason: scene.id,
        );
      }
      expect(
        viewportRect.top,
        greaterThanOrEqualTo(contentRect.top),
        reason: scene.id,
      );
      expect(contentRect.bottom, tester.getRect(find.byType(AppShell)).bottom);
      expect(
        viewportRect.bottom,
        scene.id == 'search' || scene.id == 'settings'
            ? contentRect.bottom - AppSpace.lg
            : contentRect.bottom,
        reason: scene.id,
      );
      expect(tester.widget<Viewport>(viewport).clipBehavior, isNot(Clip.none));

      final secondary = switch (scene.id) {
        'live' => (row: find.text('信号 0'), toolbar: find.byTooltip('刷新当前直播源')),
        'search' => (row: key('search-site-all'), toolbar: fixed),
        _ => null,
      };
      if (secondary != null) {
        final secondaryList = find.ancestor(
          of: secondary.row,
          matching: find.byType(ListView),
        );
        final secondaryViewport = find.descendant(
          of: secondaryList,
          matching: find.byType(Viewport),
        );
        expect(
          tester.getTopLeft(secondaryViewport).dy,
          greaterThanOrEqualTo(tester.getRect(secondary.toolbar).bottom),
          reason: scene.id,
        );
      }
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: area, matching: find.byType(Scrollable)).first,
      );
      final item = scene.item.first;
      final stableItem = tester.widget(item).key == null
          ? item
          : find.byKey(tester.widget(item).key!);
      final itemRect = tester.getRect(stableItem);
      expect(
        itemRect.top,
        greaterThanOrEqualTo(viewportRect.top),
        reason: scene.id,
      );

      void expectStableGeometry() {
        expectFixedHeader(scene.id);
        expect(tester.getRect(viewport), viewportRect, reason: scene.id);
        expect(tester.getRect(fixed), fixedRect, reason: scene.id);
      }

      await capture('${scene.id}-no-wallpaper');
      final url = 'https://fixture.test/${scene.id}.png';
      final provider = NetworkImage(url);
      final frame = Completer<ImageInfo>();
      final cache = PaintingBinding.instance.imageCache;
      cache.putIfAbsent(
        provider,
        () => OneFrameImageStreamCompleter(frame.future),
      );
      addTearDown(() => cache.evict(provider));
      state.wallpaper = url;
      await mount();
      await settle(tester);
      expectStableGeometry();
      expect(tester.getRect(stableItem), itemRect, reason: scene.id);
      frame.complete(ImageInfo(image: picture.clone()));
      await settle(tester);
      expectStableGeometry();
      expect(tester.getRect(stableItem), itemRect, reason: scene.id);
      await capture('${scene.id}-top');

      final max = scroll.position.maxScrollExtent;
      expect(max, greaterThan(0), reason: scene.id);
      final needed = itemRect.top - viewportRect.top + itemRect.height / 2;
      scroll.position.jumpTo(needed.clamp(0, max).toDouble());
      await tester.pump();
      final crossedRect = tester.getRect(stableItem);
      expect(crossedRect.top, lessThan(viewportRect.top), reason: scene.id);
      expect(
        crossedRect.bottom,
        greaterThan(viewportRect.top),
        reason: scene.id,
      );
      final viewportObject = tester.renderObject(viewport);
      final hiddenItem = tester.hitTestOnBinding(
        Offset(crossedRect.center.dx, (crossedRect.top + viewportRect.top) / 2),
      );
      expect(
        hiddenItem.path.any((entry) => entry.target == viewportObject),
        isFalse,
        reason: scene.id,
      );
      final headerHit = tester.hitTestOnBinding(barRect.center);
      expect(
        headerHit.path.map((entry) => entry.target),
        contains(tester.renderObject(key('shell-top-bar-hit-region'))),
        reason: scene.id,
      );
      expect(
        headerHit.path.map((entry) => entry.target),
        isNot(contains(viewportObject)),
      );
      expectStableGeometry();
      await capture('${scene.id}-underlap');
      scroll.position.jumpTo(max);
      await settle(tester);
      final bottom = scroll.position.pixels;
      expect(scroll.position.extentAfter, 0, reason: scene.id);
      expectStableGeometry();
      expect(fixed.hitTestable(), findsOneWidget, reason: scene.id);
      final lastItem = switch (scene.id) {
        'browse' => key('vod-card-${state.fixtureVods.last.vodId}'),
        'settings' => key('settings-spider-debug-log'),
        _ => scene.item.last,
      };
      final lastRect = tester.getRect(lastItem);
      final visibleTail = lastRect.intersect(viewportRect);
      expect(visibleTail.isEmpty, isFalse, reason: scene.id);
      expect(
        lastRect.bottom,
        lessThanOrEqualTo(tester.getRect(dock).top),
        reason: scene.id,
      );
      final offset = visibleTail.center - lastRect.center;
      expect(
        lastItem.hitTestable(
          at: Alignment(
            2 * offset.dx / lastRect.width,
            2 * offset.dy / lastRect.height,
          ),
        ),
        findsOneWidget,
        reason:
            '${scene.id}: the visible tail must remain reachable above the Dock',
      );
      state.wallpaper = null;
      await mount();
      await settle(tester);
      expectStableGeometry();
      expect(scroll.position.pixels, bottom, reason: scene.id);
      if (isBrowse) {
        await tester.tap(key('browse-tab-one'));
        await settle(tester);
        final toggle = key('category-filter-menu');
        expect(toggle.hitTestable(), findsOneWidget);
        final collapsedTop = tester.getTopLeft(viewport.first).dy;
        await tester.tap(toggle);
        await settle(tester);
        final chip = find.text('喜剧');
        expect(chip.hitTestable(), findsOneWidget);
        expect(
          find.ancestor(of: chip, matching: find.byType(GlassPane)),
          findsNothing,
        );
        expect(
          tester.getTopLeft(viewport.first).dy,
          greaterThan(tester.getBottomLeft(chip).dy),
        );
        await capture('browse-filters-open');
        await tester.tap(toggle);
        await settle(tester);
        expect(chip, findsNothing);
        expect(tester.getTopLeft(viewport.first).dy, collapsedTop);
      }
      probes[scene.id] = {
        'fixedTop': fixedRect.top,
        'initialItemTop': itemRect.top,
        'viewportTop': viewportRect.top,
        'scrolledItemTop': crossedRect.top,
        'maxScroll': bottom,
        'lastItemBottom': lastRect.bottom,
        'gateGeometryStable': true,
      };
    }
    if (Platform.environment['CAPTURE_SHELL_UNDERLAP'] == '1') {
      await tester.runAsync(
        () => File('${shots.parent.path}/probes.json')
            .writeAsString(const JsonEncoder.withIndent('  ').convert(probes)),
      );
    }
  });
}
