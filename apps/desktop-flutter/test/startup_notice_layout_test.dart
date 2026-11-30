import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/session_recovery.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/config_source_status.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/app_motion.dart';
import 'package:webhtv_pc/ui/config_source_status_view.dart';
import 'package:webhtv_pc/ui/glass_chrome.dart';
import 'package:webhtv_pc/ui/glass_dialog.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/toast.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';
import 'support/widget_settle.dart';

const _recoveryTitle = '上次运行未正常退出';
const _recoveryPlayback = SessionPlaybackContext(
  siteKey: 'notice-fixture',
  vodId: 'movie-1',
  vodName: '测试影片',
  flag: '测试线路',
  episodeName: '第1集',
  episodeId: 'e1',
  positionMs: 1000,
  durationMs: 60000,
  updatedAtMs: 0,
);

class _NoticeState extends AppState {
  _NoticeState({required super.paths}) : super(log: MemoryOnlyLogService());

  String siteName = '测试站';
  String? configName;

  @override
  ConfigRecord? get activeRecord => configName == null
      ? null
      : ConfigRecord(
          id: 1,
          name: configName!,
          origin: '/fixture/config.json',
          updatedAt: DateTime(2026),
          siteCount: 1,
          liveCount: 0,
        );
  Site get site => Site(
    key: 'notice-fixture',
    name: siteName,
    type: 1,
    api: 'https://fixture.invalid/api',
  );
  ConfigSourceStatus? sourceWarning;
  bool withPosters = false;
  ({String episodeTarget, String? flag, String? vodId})? recoveryRequest;

  @override
  AppConfig get config => AppConfig(sites: [site]);
  @override
  AppConfig get effectiveConfig => config;
  @override
  bool get hasConfig => true;
  @override
  Site? get selectedSite => site;
  @override
  bool get externalMetaEnabled => false;
  @override
  SiteResult? get homeResult => SiteResult(
    classes: const [
      VodClass(typeId: 'movie', typeName: '电影'),
      VodClass(typeId: 'series', typeName: '电视剧'),
    ],
    list: withPosters
        ? List.generate(
            48,
            (index) => Vod(vodId: 'v$index', vodName: '影片 $index'),
          )
        : const [],
  );
  @override
  ConfigSourceStatus? get restoredConfigSourceStatus => sourceWarning;

  @override
  void dismissRestoredConfigSourceWarning() {
    sourceWarning = null;
    notifyListeners();
  }

  void showSourceWarning({bool long = false}) {
    sourceWarning = ConfigSourceStatus(
      recordId: 1,
      name: long ? List.filled(18, '本地配置来源已移动，请恢复文件').join('；') : '本地配置',
      availability: ConfigSourceAvailability.missing,
    );
    notifyListeners();
  }

  @override
  void enterCurrentVod() {}
  @override
  Future<void> loadHome(Site site) async {}
  @override
  Future<void> selectSite(Site site) async {}

  @override
  Future<PlaybackDecision?> resolvePlayback({
    required String episodeTarget,
    String? flag,
    String? vodId,
    Site? siteOverride,
    SiteService? serviceOverride,
    bool Function()? isCurrent,
    int? qualityIndex,
    String? preferredParseName,
  }) async {
    recoveryRequest = (episodeTarget: episodeTarget, flag: flag, vodId: vodId);
    return null;
  }

  @override
  Future<void> startupConfigRefresh() async {}
  @override
  Future<void> maybeAutoCheckForUpdates() async {}
}

Future<void> finishTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(AppMotion.slow);
  await tester.pump();
}

void main() {
  late Directory temp;
  late _NoticeState state;
  final capture = GlobalKey();
  const phase = String.fromEnvironment('NOTICE_CAPTURE_PHASE');
  final evidence = Platform.environment['NOTICE_EVIDENCE'];

  setUpAll(() async {
    await loadFixtureFonts();
    final cjk = firstExisting(cjkFontCandidates());
    if (cjk == null) return;
    final bytes = ByteData.sublistView(await cjk.readAsBytes());
    for (final family in ['Roboto', 'Microsoft YaHei UI', 'Noto Sans CJK SC']) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
  });

  setUp(() async {
    dismissAllToasts();
    temp = await Directory.systemTemp.createTemp('startup-notice-');
    state = _NoticeState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'cache': '${temp.path}/cache',
          'data': '${temp.path}/data',
          'state': '${temp.path}/state',
        },
      ),
    );
  });

  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester, {
    bool recovery = false,
    bool withPlayback = true,
    bool crashLog = false,
    Size size = const Size(1280, 800),
    double textScale = 1,
    Brightness brightness = Brightness.dark,
  }) async {
    await tester.runAsync(() async {
      if (recovery) {
        final marker = SessionMarker(
          version: SessionMarker.formatVersion,
          pid: -1,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
          appVersion: 'fixture',
          playback: withPlayback ? _recoveryPlayback : null,
        );
        final data = Directory(state.paths.dataDir)
          ..createSync(recursive: true);
        await File('${data.path}/session.json')
            .writeAsString(jsonEncode(marker.toJson()));
        if (crashLog) {
          await File('${data.path}/crash.log')
              .writeAsString('fixture crash log');
        }
      }
      await state.bootstrap();
      await File('${state.paths.configDir}/usage-boundary-accepted')
          .writeAsString('fixture');
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(brightness);
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
            primaryTextTheme: theme.primaryTextTheme.apply(
              fontFamily: 'FixtureCJK',
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ShellNavigationHost(child: AppMotionScope(child: child!)),
                const ToastHost(),
              ],
            ),
          ),
          home: AppShell(state: state, startup: const StartupArguments()),
        ),
      ),
    );
    // AppShell checks acceptance with real I/O; do not settle the toast timer.
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (find.byType(AppShellTransition).evaluate().isEmpty) {
      if (DateTime.now().isAfter(deadline)) fail('AppShell did not start');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await finishTransition(tester);
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (evidence == null || phase.isEmpty) return;
    await tester.runAsync(() async {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      await File('$evidence/$name-$phase.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Finder rail(String label) =>
      find.descendant(of: find.byType(ShellDock), matching: find.text(label));

  Finder inToastHost(Finder finder) =>
      find.descendant(of: find.byType(ToastHost), matching: finder);

  final recoveryToast = inToastHost(find.text(_recoveryTitle));
  final toastResume = inToastHost(
    find.byKey(const ValueKey('recovery-resume')),
  );
  final toastLog = inToastHost(find.byKey(const ValueKey('recovery-show-log')));
  final toastIgnore = inToastHost(
    find.byKey(const ValueKey('recovery-dismiss')),
  );
  final historyResume = find.byKey(const ValueKey('history-recovery-resume'));
  final historyIgnore = find.byKey(const ValueKey('history-recovery-dismiss'));
  final shellContent = find.byType(AppShellTransition);
  final header = find.byType(GlassTopBar);
  final dock = find.byType(ShellDock);

  Finder recoveryCard() =>
      find.ancestor(of: recoveryToast, matching: find.byType(GlassPane)).first;

  Finder configNoticeViewport() => find
      .ancestor(
        of: find.byType(RestoredConfigSourceBanner),
        matching: find.byType(SingleChildScrollView),
      )
      .first;

  Future<void> goTo(WidgetTester tester, String label) async {
    final target = rail(label);
    if (target.hitTestable().evaluate().isEmpty) {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final viewport = tester.view.physicalSize / tester.view.devicePixelRatio;
      await mouse.addPointer(location: Offset.zero);
      try {
        await mouse.moveTo(
          Offset(tester.getCenter(dock).dx, viewport.height - 1),
        );
        await finishTransition(tester);
      } finally {
        await mouse.removePointer();
      }
    }
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await finishTransition(tester);
  }

  void expectCornerToast(WidgetTester tester, Size viewport) {
    expect(recoveryToast, findsOneWidget);
    expect(find.text(_recoveryTitle), findsOneWidget);
    final rect = tester.getRect(recoveryCard());
    expect(rect.right, closeTo(viewport.width - kToastInset, 0.01));
    final dockRect = tester.getRect(dock);
    expect(
      rect.bottom,
      lessThanOrEqualTo(dockRect.top - AppSpace.sm),
      reason: 'recovery toast $rect must leave a gap above dock $dockRect',
    );
    expect(rail('点播').hitTestable(), findsOneWidget);
    expect(rect.width, lessThan(viewport.width / 2));
    expect(rect.top, greaterThan(tester.getRect(header).bottom));
  }

  void expectUncovered(WidgetTester tester, Finder control, Finder banner) {
    final controlRect = tester.getRect(control);
    final bannerRect = tester.getRect(banner);
    debugPrint('notice-layout control=$controlRect; notice=$bannerRect');
    expect(
      {
        'rectangles overlap': controlRect.overlaps(bannerRect),
        'control receives hit': control.hitTestable().evaluate().isNotEmpty,
      },
      {'rectangles overlap': false, 'control receives hit': true},
      reason: 'control=$controlRect; notice=$bannerRect',
    );
  }

  testWidgets(
    'recovery toast stays in the corner across navigation and log viewing',
    (tester) async {
      await mount(tester, recovery: true, crashLog: true);
      final marker = state.pendingRecovery;
      expect(marker?.playback?.vodId, 'movie-1');
      expectCornerToast(tester, const Size(1280, 800));
      final card = tester.element(recoveryCard());
      expect(tester.getRect(shellContent).top, tester.getRect(header).bottom);
      expect(toastResume.hitTestable(), findsOneWidget);
      expect(toastLog.hitTestable(), findsOneWidget);
      expect(toastIgnore.hitTestable(), findsOneWidget);

      await goTo(tester, '点播');
      await goTo(tester, '最近观看');
      await shot(tester, 'history-recovery-1280x800-dark');
      expectCornerToast(tester, const Size(1280, 800));
      expect(tester.element(recoveryCard()), same(card));
      final toolbar = find.byKey(const ValueKey('history-viewing-report'));
      expectUncovered(tester, toolbar, recoveryCard());
      final input = find.descendant(
        of: find.byType(HistoryPage),
        matching: find.byType(TextField),
      );
      expect(input.hitTestable(), findsOneWidget);
      final inputRect = tester.getRect(input);
      final toolbarRect = tester.getRect(toolbar);
      await tester.enterText(input, '仍可搜索');
      await finishTransition(tester);
      final editable = find.descendant(
        of: input,
        matching: find.byType(EditableText),
      );
      final inputState = tester.state<EditableTextState>(editable);

      await tester.tap(toastLog);
      await finishTransition(tester);
      final logDialog = find.byType(GlassAlertDialog);
      expect(logDialog, findsOneWidget);
      expect(find.text('崩溃日志（最近一段）'), findsOneWidget);
      expect(find.text('fixture crash log'), findsOneWidget);
      expect(state.pendingRecovery, same(marker));
      expect(recoveryToast, findsNothing);
      final toastActions = [toastResume, toastLog, toastIgnore];
      for (final action in toastActions) {
        expect(action.hitTestable(), findsNothing);
      }
      final closeLog = find.descendant(
        of: logDialog,
        matching: find.widgetWithText(TextButton, '关闭'),
      );
      expect(closeLog.hitTestable(), findsOneWidget);
      await tester.tap(closeLog);
      await finishTransition(tester);
      expect(logDialog, findsNothing);
      expect(recoveryToast, findsOneWidget);
      expect(tester.element(recoveryCard()), same(card));
      for (final action in toastActions) {
        expect(action.hitTestable(), findsOneWidget);
      }
      expect(state.pendingRecovery, same(marker));

      await tester.tap(toastIgnore);
      await finishTransition(tester);
      expect(recoveryToast, findsNothing);
      expect(state.pendingRecovery, isNull);
      expect(tester.state<EditableTextState>(editable), same(inputState));
      expect(tester.widget<EditableText>(editable).controller.text, '仍可搜索');
      expect(tester.getRect(input), inputRect);
      expect(tester.getRect(toolbar), toolbarRect);
      expect(tester.getRect(shellContent).top, tester.getRect(header).bottom);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a recovery marker without playback still offers Ignore', (
    tester,
  ) async {
    await mount(tester, recovery: true, withPlayback: false);
    expect(state.pendingRecovery, isNotNull);
    expectCornerToast(tester, const Size(1280, 800));
    expect(inToastHost(find.text('没有可恢复的播放进度。')), findsOneWidget);
    expect(toastResume, findsNothing);
    expect(toastLog, findsNothing);
    expect(toastIgnore.hitTestable(), findsOneWidget);

    await tester.tap(toastIgnore);
    await finishTransition(tester);
    expect(recoveryToast, findsNothing);
    expect(state.pendingRecovery, isNull);
  });

  testWidgets('toast Resume acknowledges recovery and resolves the old entry', (
    tester,
  ) async {
    await mount(tester, recovery: true);
    expect(toastLog, findsNothing);
    await tester.tap(toastResume);
    await finishTransition(tester);
    expect(recoveryToast, findsNothing);
    expect(state.pendingRecovery, isNull);
    expect(state.recoveryRequest, (
      episodeTarget: 'e1',
      flag: '测试线路',
      vodId: 'movie-1',
    ));
  });

  for (final hide in ['close', 'timeout', 'eviction']) {
    testWidgets('toast $hide hides recovery without acknowledging it', (
      tester,
    ) async {
      await mount(tester, recovery: true);
      final marker = state.pendingRecovery;
      expect(marker, isNotNull);
      expect(recoveryToast, findsOneWidget);
      switch (hide) {
        case 'close':
          final close = find.descendant(
            of: recoveryCard(),
            matching: find.byIcon(Icons.close),
          );
          expect(close.hitTestable(), findsOneWidget);
          await tester.tap(close);
        case 'timeout':
          await tester.pump(kToastErrorDuration);
        case 'eviction':
          for (var i = 0; i < kToastMaxVisible; i++) {
            showToast('其他通知 $i');
          }
      }
      await finishTransition(tester);
      expect(recoveryToast, findsNothing);
      expect(state.pendingRecovery, same(marker));
      if (hide == 'timeout') {
        expect(rail('最近观看').hitTestable(), findsNothing);
      }

      await goTo(tester, '最近观看');
      expect(recoveryToast, findsNothing);
      expect(historyResume.hitTestable(), findsOneWidget);
      expect(historyIgnore.hitTestable(), findsOneWidget);
      await tester.tap(hide == 'timeout' ? historyResume : historyIgnore);
      await finishTransition(tester);
      expect(recoveryToast, findsNothing);
      expect(historyResume, findsNothing);
      expect(historyIgnore, findsNothing);
      expect(state.pendingRecovery, isNull);
      expect(
        state.recoveryRequest,
        hide == 'timeout'
            ? (episodeTarget: 'e1', flag: '测试线路', vodId: 'movie-1')
            : isNull,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'config notice leaves browse category bar hittable and dismissal restores geometry',
    (tester) async {
      await mount(tester);
      await tester.tap(rail('点播'));
      await settle(tester);
      final category = find.byKey(const ValueKey('browse-tab-movie'));
      final original = tester.getRect(category);
      final topbar = tester.getRect(find.byType(GlassTopBar));
      final navigation = tester.getRect(find.byType(ShellDock));
      expect(tester.getRect(find.byType(AppShellTransition)).bottom, 800);
      await shot(tester, 'browse-normal-1280x800-dark');
      state.showSourceWarning();
      await settle(tester);
      await shot(tester, 'browse-config-1280x800-dark');
      expectUncovered(
        tester,
        category,
        find.byType(RestoredConfigSourceBanner),
      );
      expect(tester.getRect(find.byType(GlassTopBar)), topbar);
      expect(tester.getRect(find.byType(ShellDock)), navigation);
      await tester.tap(find.byKey(const ValueKey('config-source-dismiss')));
      await settle(tester);
      expect(find.byType(RestoredConfigSourceBanner), findsNothing);
      expect(tester.getRect(category), original);
      expect(tester.getRect(shellContent).top, tester.getRect(header).bottom);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'notice leaves last browse item reachable and keeps scroll state when closed',
    (tester) async {
      state.withPosters = true;
      state.showSourceWarning();
      await mount(tester);
      await tester.tap(rail('点播'));
      await settle(tester);
      final scroll = find.byType(CustomScrollView);
      final scrollable = find
          .descendant(of: scroll, matching: find.byType(Scrollable))
          .first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      await tester.drag(scroll, const Offset(0, -500));
      await settle(tester);
      expect(scrollState.position.pixels, greaterThan(0));
      scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
      await tester.pump();
      final last = find.byKey(const ValueKey('vod-card-v47'));
      expect(last.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(last).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(ShellDock)).top),
      );
      final offset = scrollState.position.pixels;
      await tester.tap(find.byKey(const ValueKey('config-source-dismiss')));
      await settle(tester);
      expect(tester.state<ScrollableState>(scrollable), same(scrollState));
      expect(
        scrollState.position.pixels,
        closeTo(offset.clamp(0, scrollState.position.maxScrollExtent), 0.01),
      );
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [const Size(1024, 640), const Size(720, 600)]) {
    testWidgets(
      'long config and site labels keep titlebar actions reachable at $size with large text',
      (tester) async {
        state.siteName = '真实配置中的长站点名称：纪录片与电视剧播放站点';
        state.configName = '同时保留的很长本地配置名称：包含多个播放站点与直播源';
        await mount(tester, size: size, textScale: 1.6);
        await shot(
          tester,
          'topbar-long-labels-${size.width.toInt()}x${size.height.toInt()}-1.6-dark',
        );
        expect(tester.takeException(), isNull);
        final push = find.byKey(const ValueKey('topbar-push'));
        expect(push.hitTestable(), findsOneWidget);
        expect(tester.getRect(push).right, lessThanOrEqualTo(size.width));
        expect(find.byTooltip('站点：${state.siteName}'), findsOneWidget);
        expect(find.byTooltip('当前配置：${state.configName}'), findsOneWidget);
        expect(
          find.text('v$appVersion'),
          findsNothing,
          reason: '紧凑大字布局优先保留配置、站点与推送动作，而不是版本',
        );
        for (final label in [
          '配置：${state.configName}',
          '站点：${state.siteName}',
        ]) {
          final action = find.widgetWithText(TextButton, label);
          expect(action.hitTestable(), findsOneWidget);
          final bounds = tester.getRect(action);
          expect(bounds.left, greaterThanOrEqualTo(0));
          expect(bounds.right, lessThanOrEqualTo(size.width));
          expect(bounds.width, greaterThanOrEqualTo(48));
          expect(bounds.height, greaterThanOrEqualTo(48));
        }
      },
    );
  }
  for (final brightness in Brightness.values) {
    testWidgets(
      'config banner and recovery toast coexist at 720x600 1.6x text in ${brightness.name}',
      (tester) async {
        const viewport = Size(720, 600);
        await mount(
          tester,
          recovery: true,
          crashLog: true,
          size: viewport,
          textScale: 1.6,
          brightness: brightness,
        );
        await goTo(tester, '点播');
        final card = tester.element(recoveryCard());
        state.showSourceWarning(long: true);
        await finishTransition(tester);
        await shot(tester, 'browse-two-long-720x600-1.6-${brightness.name}');
        expect(tester.takeException(), isNull);
        expectCornerToast(tester, viewport);
        expect(tester.element(recoveryCard()), same(card));
        final category = find.byKey(const ValueKey('browse-tab-movie'));
        expectUncovered(tester, category, recoveryCard());
        for (final action in [toastResume, toastLog, toastIgnore]) {
          expect(action.hitTestable(), findsOneWidget);
        }

        final warningViewport = configNoticeViewport();
        final warningRect = tester.getRect(warningViewport);
        final categoryRect = tester.getRect(category);
        expect(categoryRect.top, greaterThanOrEqualTo(warningRect.bottom));
        expect(warningRect.top, tester.getRect(header).bottom);
        expect(tester.getRect(header).bottom, kShellContentTopInset);
        await tester.tap(toastIgnore);
        await finishTransition(tester);
        expect(recoveryToast, findsNothing);
        expect(tester.getRect(warningViewport), warningRect);
        expect(tester.getRect(category), categoryRect);

        await tester.drag(warningViewport, const Offset(0, -1200));
        await settle(tester);
        final configDismiss = find.byKey(
          const ValueKey('config-source-dismiss'),
        );
        expect(configDismiss.hitTestable(), findsOneWidget);
        await tester.tap(configDismiss);
        await settle(tester);
        expect(find.byType(RestoredConfigSourceBanner), findsNothing);
        expect(category.hitTestable(), findsOneWidget);
        expect(tester.getRect(shellContent).top, kShellContentTopInset);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
