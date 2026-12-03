import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/app_update.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/spider_router.dart' show SiteAvailability;
import 'package:webhtv_pc/services/storage.dart'
    show ConfigRecord, HealthAction, SiteHealth;
import 'package:webhtv_pc/services/unidbg_runtime.dart'
    show UnidbgJarPin, UnidbgRuntime;
import 'package:webhtv_pc/state/app_state.dart' show AppState, SiteListItem;
import 'package:webhtv_pc/state/sync_state.dart' show SyncState;
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/settings_navigation.dart';
import 'support/settings_row_navigation.dart';

class _SummaryReadCounts {
  int savedConfigs = 0;
  int siteHealth = 0;
  int shellRuntimeInstalled = 0;
  int tmdbConfig = 0;
  int syncState = 0;
  int appUpdateIdentity = 0;
  final List<Duration> runtimeReadFrames = [];

  Map<String, int> get snapshot => {
    'savedConfigs': savedConfigs,
    'siteHealth': siteHealth,
    'shellRuntimeInstalled': shellRuntimeInstalled,
    'tmdbConfig': tmdbConfig,
    'syncState': syncState,
    'appUpdateIdentity': appUpdateIdentity,
  };

  void reset() {
    savedConfigs = 0;
    siteHealth = 0;
    shellRuntimeInstalled = 0;
    tmdbConfig = 0;
    syncState = 0;
    appUpdateIdentity = 0;
    runtimeReadFrames.clear();
  }
}

class _CountingSettingsState extends AppState {
  _CountingSettingsState({
    required AppPaths paths,
    required this.reads,
    required MockClient appClient,
    required this._runtimeClient,
  }) : _appClient = appClient,
       super(
         paths: paths,
         log: LogService(),
         externalPlayerDetector: () => const [],
         warmAutoRoutes: false,
         httpClient: appClient,
       );

  final _SummaryReadCounts reads;
  final MockClient _appClient;
  final MockClient _runtimeClient;
  late final List<UnidbgJarPin> _runtimePins = [
    for (var index = 0; index < 18; index++)
      UnidbgJarPin(
        path: 'fixture/runtime-$index.jar',
        fileName: 'runtime-$index.jar',
        bytes: 1,
        sha256: ''.padLeft(64, '0'),
      ),
  ];
  late final UnidbgRuntime _runtime = UnidbgRuntime(
    client: _runtimeClient,
    dirProvider: () => Directory(paths.dataDir),
    log: log,
    pins: _runtimePins,
  );
  final List<SiteListItem> _summarySites = [
    SiteListItem(
      site: Site(
        key: 'site-a',
        name: '站点 A',
        type: 0,
        api: 'https://a.invalid',
      ),
      availability: const SiteAvailability(
        available: true,
        runtimeName: 'fixture',
      ),
    ),
    SiteListItem(
      site: Site(
        key: 'site-b',
        name: '站点 B',
        type: 0,
        api: 'https://b.invalid',
      ),
      availability: const SiteAvailability(
        available: true,
        runtimeName: 'fixture',
      ),
    ),
  ];

  @override
  List<ConfigRecord> get savedConfigs {
    reads.savedConfigs++;
    return super.savedConfigs;
  }

  @override
  List<SiteHealth> siteHealth() {
    reads.siteHealth++;
    return super.siteHealth();
  }

  @override
  bool get shellRuntimeInstalled {
    reads.shellRuntimeInstalled++;
    reads.runtimeReadFrames.add(WidgetsBinding.instance.currentFrameTimeStamp);
    return _runtime.isInstalledSync;
  }

  @override
  List<SiteListItem> get siteItems => _summarySites;

  @override
  TmdbConfig get tmdbConfig {
    reads.tmdbConfig++;
    return super.tmdbConfig;
  }

  @override
  SyncState get syncState {
    reads.syncState++;
    return super.syncState;
  }

  @override
  AppUpdateIdentity get appUpdateIdentity {
    reads.appUpdateIdentity++;
    return super.appUpdateIdentity;
  }

  void notifySummaryChange() => notifyListeners();

  void closeTestClients() {
    _appClient.close();
    _runtimeClient.close();
  }
}

void main() {
  late Directory temp;
  late _CountingSettingsState state;
  late _SummaryReadCounts reads;
  var notifications = 0;
  var hostBuilds = 0;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('settings-lazy-work-');
    final root = p.join(temp.path, 'profile');
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(root, 'config'),
        'data': p.join(root, 'data'),
        'cache': p.join(root, 'cache'),
        'state': p.join(root, 'logs'),
      },
    );
    expect(
      [
        paths.configDir,
        paths.dataDir,
        paths.cacheDir,
        paths.logDir,
      ].every((path) => p.isWithin(temp.path, path)),
      isTrue,
      reason:
          'Settings bootstrap and probes must stay in the owned temp directory',
    );
    reads = _SummaryReadCounts();
    state = _CountingSettingsState(
      paths: paths,
      reads: reads,
      appClient: MockClient(
        (_) async => throw StateError('Unexpected app HTTP request'),
      ),
      runtimeClient: MockClient(
        (_) async => throw StateError('Unexpected runtime HTTP request'),
      ),
    );
    await state.bootstrap();

    final database = state.database!;
    for (var index = 0; index < 2; index++) {
      database.saveConfig(
        name: '测试配置 ${index + 1}',
        origin: 'fixture://config-${index + 1}',
        json: const <String, Object?>{},
        siteCount: 2,
        liveCount: 0,
        makeActive: false,
      );
      if (index == 0) {
        database.recordHealth(
          siteKey: 'site-a',
          action: HealthAction.home,
          success: true,
        );
      }
    }

    final runtimeDirectory = Directory(
      p.join(paths.dataDir, 'runtime', UnidbgRuntime.dirName),
    );
    runtimeDirectory.createSync(recursive: true);
    for (final pin in state._runtimePins) {
      File(p.join(runtimeDirectory.path, pin.fileName)).writeAsBytesSync([1]);
    }
    reads.reset();
    notifications = 0;
    hostBuilds = 0;
    state.addListener(() => notifications++);
  });

  tearDown(() {
    state.dispose();
    state.closeTestClients();
    temp.deleteSync(recursive: true);
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          hostBuilds++;
          return MaterialApp(
            theme: buildAppTheme(
              state.themeMode == 'light' ? Brightness.light : Brightness.dark,
            ),
            home: Scaffold(body: SettingsPage(state: state)),
          );
        },
      ),
    );
    await pumpSettingsSettled(tester);
  }

  Map<String, int> emptyReads() => {
    'savedConfigs': 0,
    'siteHealth': 0,
    'shellRuntimeInstalled': 0,
    'tmdbConfig': 0,
    'syncState': 0,
    'appUpdateIdentity': 0,
  };

  String summary(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(ValueKey(key))).data!;

  testWidgets(
    'only selected settings category reads its summaries and refreshes them from state',
    (tester) async {
      await pumpSettings(tester);
      expect(
        reads.snapshot,
        emptyReads(),
        reason: 'Opening preferences must not query hidden config, health, runtime, connection, or update summaries',
      );

      // A persisted theme change notifies the host without touching hidden summaries.
      expect(await tester.runAsync(() => state.setThemeMode('light')), isTrue);
      await pumpSettingsSettled(tester);
      expect(reads.snapshot, emptyReads());
      expect(
        tester
            .widget<SegmentedButton<ThemeMode>>(
              find.byKey(const ValueKey('settings-theme-mode')),
            )
            .selected,
        {ThemeMode.light},
      );

      await selectSettingsCategory(tester, 'sites');
      await pumpSettingsSettled(tester);
      expect(
        reads.snapshot,
        {
          'savedConfigs': 1,
          'siteHealth': 1,
          'shellRuntimeInstalled': 1,
          'tmdbConfig': 0,
          'syncState': 0,
          'appUpdateIdentity': 0,
        },
        reason: 'Sites owns the database and local-runtime summaries; other categories stay unread',
      );
      expect(
        summary(tester, 'settings-config-management-summary'),
        '未启用配置 · 已保存 2 个配置',
      );
      expect(find.text('2 个站点 · 已有 1 个站点的实测记录'), findsOneWidget);
      expect(
        summary(tester, 'settings-runtime-dependencies-summary'),
        contains('加固壳解包运行时（已装）'),
      );

      final sitesReadsBefore = reads.savedConfigs;
      final notificationsBefore = notifications;
      final hostBuildsBefore = hostBuilds;
      final framesBefore = reads.runtimeReadFrames.length;
      state.database!.saveConfig(
        name: '测试配置 3',
        origin: 'fixture://config-3',
        json: const <String, Object?>{},
        siteCount: 2,
        liveCount: 0,
        makeActive: false,
      );
      state.database!.recordHealth(
        siteKey: 'site-b',
        action: HealthAction.home,
        success: true,
      );
      File(p.join(state._runtime.dir, state._runtimePins.first.fileName))
          .deleteSync();
      state.notifySummaryChange();
      await pumpSettingsSettled(tester);
      final notificationDelta = notifications - notificationsBefore;
      final hostBuildDelta = hostBuilds - hostBuildsBefore;
      final selectedReadDelta = reads.savedConfigs - sitesReadsBefore;
      final readFrames = reads.runtimeReadFrames
          .skip(framesBefore)
          .take(12)
          .map((time) => time.inMicroseconds)
          .join(',');
      debugPrint(
        'Settings sites refresh: notifications=$notificationDelta '
        'hostBuilds=$hostBuildDelta selectedEvaluations=$selectedReadDelta '
        'frameMicros=[$readFrames]',
      );
      expect(notificationDelta, greaterThan(0));
      expect(hostBuildDelta, greaterThan(0));
      expect(
        selectedReadDelta,
        greaterThan(0),
        reason: 'Selected sites must evaluate fresh values after a real state notification',
      );
      // Inherited theme animation can rebuild visible controls more than once per notify.
      expect(
        reads.snapshot,
        {
          'savedConfigs': reads.savedConfigs,
          'siteHealth': reads.savedConfigs,
          'shellRuntimeInstalled': reads.savedConfigs,
          'tmdbConfig': 0,
          'syncState': 0,
          'appUpdateIdentity': 0,
        },
        reason: 'Every selected sites evaluation reads its three summaries together, with no hidden reads',
      );
      expect(
        summary(tester, 'settings-config-management-summary'),
        '未启用配置 · 已保存 3 个配置',
      );
      expect(find.text('2 个站点 · 已有 2 个站点的实测记录'), findsOneWidget);
      expect(
        summary(tester, 'settings-runtime-dependencies-summary'),
        contains('加固壳解包运行时（未装）'),
      );

      reads.reset();
      await selectSettingsCategory(tester, 'connections');
      await pumpSettingsSettled(tester);
      expect(reads.tmdbConfig, greaterThan(0));
      expect(
        reads.snapshot,
        {
          'savedConfigs': 0,
          'siteHealth': 0,
          'shellRuntimeInstalled': 0,
          'tmdbConfig': reads.tmdbConfig,
          'syncState': reads.tmdbConfig,
          'appUpdateIdentity': 0,
        },
        reason: 'Connections reads TMDB and sync together on each visible evaluation, not hidden summaries',
      );
      expect(
        summary(tester, 'settings-tmdb-summary'),
        '未配置：填写 API Key 或 Access Token 后启用',
      );
      expect(
        summary(tester, 'settings-android-summary'),
        '未接入：可扫描局域网，或手动输入安卓设备地址',
      );

      reads.reset();
      await selectSettingsCategory(tester, 'maintenance');
      await pumpSettingsSettled(tester);
      expect(reads.appUpdateIdentity, greaterThan(0));
      expect(
        reads.snapshot,
        {
          'savedConfigs': 0,
          'siteHealth': 0,
          'shellRuntimeInstalled': 0,
          'tmdbConfig': 0,
          'syncState': 0,
          'appUpdateIdentity': reads.appUpdateIdentity,
        },
        reason: 'Maintenance evaluates its update summary while leaving hidden summaries unread',
      );
      expect(
        find.byKey(const ValueKey('settings-update-summary')),
        findsOneWidget,
      );

      for (final category in ['playback', 'danmaku']) {
        reads.reset();
        await selectSettingsCategory(tester, category);
        await pumpSettingsSettled(tester);
        expect(
          reads.snapshot,
          emptyReads(),
          reason: '$category must not evaluate hidden tracked summaries',
        );
        expect(
          find.byKey(ValueKey('settings-category-content-$category')),
          findsOneWidget,
        );
      }

      reads.reset();
      await selectSettingsCategory(tester, 'preferences');
      await pumpSettingsSettled(tester);
      await tester.runAsync(() => state.setSearchThread(37));
      await pumpSettingsSettled(tester);
      expect(
        reads.snapshot,
        emptyReads(),
        reason: 'Returning to preferences and handling a new state/theme rebuild cannot rebuild hidden summaries',
      );
      expect(
        summary(tester, 'settings-search-thread-summary'),
        contains('并发线程：37'),
      );
      expect(
        tester
            .widget<SegmentedButton<ThemeMode>>(
              find.byKey(const ValueKey('settings-theme-mode')),
            )
            .selected,
        {ThemeMode.light},
      );
    },
  );
}
