/// 启动首页与站点请求解耦，站点内容只在用户进入点播或选择站点后加载。
///
/// 使用真实 `AppShell`、`AppState` 与捕获客户端验证冷启动不加载站点，同时保留
/// 用户明确进入点播后的首页请求，以及已有结果的幂等行为。

/// 装配注意（踩过三次，务必保留）：
/// - **一切真实 I/O（`createTemp`、`bootstrap`、`importConfig`）都放在 `setUp` 里**。
///   `testWidgets` 用的是 fake-async binding，直接在测试体里 `await` 真实文件/DB I/O
///   会**永久挂起**（现象：`Test timed out`，且连 `print` 都不输出）；`setUp` 在
///   fake-async 区之外，`await` 正常完成。这与 `integration_test`（真实 async
///   binding）不同，不能照搬那边的写法。
/// - 收敛循环**不能用 `pumpAndSettle`**：加载态含 `CircularProgressIndicator` 这类
///   无限动画，`pumpAndSettle` 会一直等它停，直接撞 10 分钟默认超时。改用有界轮次。
/// - 捕获客户端是纯内存实现（无真实 socket），其 `Future` 由微任务完成，
///   `tester.pump` 能推进，因此**可以**留在测试体里。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/home_page.dart';

import 'support/widget_settle.dart';

/// 捕获请求并返回固定首页响应的假 HTTP 客户端（widget 测试不可做真实 socket I/O）。
class _CapturingClient extends http.BaseClient {
  final List<Uri> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(jsonEncode(_homePayload()))),
      200,
    );
  }
}

/// 首页响应：带 `class` 与推荐 `list`（有内容 → 不会触发「自动进第一个分类」）。
Map<String, Object?> _homePayload() => {
  'class': [
    {'type_id': '1', 'type_name': '电影'},
  ],
  'list': [
    {'vod_id': 'v1', 'vod_name': '冷启动影片', 'vod_pic': ''},
  ],
};

const String _configJson = '''
{
  "name": "启动加载测试配置",
  "sites": [
    {
      "key": "startup_site",
      "name": "启动站点",
      "type": 4,
      "api": "http://127.0.0.1:19978/vod/api?key=startup_site",
      "searchable": 1
    }
  ]
}
''';

Future<void> _mountShell(WidgetTester tester, AppState state) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: AppShell(state: state, startup: const StartupArguments()),
    ),
  );
  // 有界收敛改走共享助手：判据是「没有帧在排队」，慢 runner 上不会泵不到位。
  await settle(tester);
}

void main() {
  late Directory temp;
  late AppPaths paths;

  /// 冷启动实例：`bootstrap` 只恢复配置与站点，**不拉首页**。
  late AppState coldState;
  late _CapturingClient coldClient;

  /// 已有首页结果的实例（导入时已拉过一次）。
  late AppState warmState;
  late _CapturingClient warmClient;

  setUp(() async {
    // `setUp` 不在 fake-async 区内，这里的真实 I/O 可以正常 await 完成。
    temp = await Directory.systemTemp.createTemp('webhtv-startup-home');
    paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/webhtv-pc',
        'data': '${temp.path}/webhtv-pc',
        'cache': '${temp.path}/webhtv-pc/cache',
        'state': '${temp.path}/webhtv-pc/logs',
      },
    );

    // 1) 先落盘一份配置（导入本身会拉一次首页，与冷启动无关）。
    final seeder = AppState(
      paths: paths,
      log: LogService(),
      httpClient: _CapturingClient(),
    );
    await seeder.bootstrap();
    final seeded = await seeder.importConfig(_configJson, displayName: '启动');
    expect(seeded, isTrue, reason: seeder.lastError?.logLine);
    seeder.dispose();

    // 2) 冷启动：同一数据目录重新打开。
    coldClient = _CapturingClient();
    coldState = AppState(
      paths: paths,
      log: LogService(),
      httpClient: coldClient,
    );
    await coldState.bootstrap();

    // 3) 暖实例：另开一份数据目录并导入（导入后 homeResult 非空）。
    warmClient = _CapturingClient();
    warmState = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}${Platform.pathSeparator}warm/webhtv-pc',
          'data': '${temp.path}${Platform.pathSeparator}warm/webhtv-pc',
          'cache': '${temp.path}${Platform.pathSeparator}warm/webhtv-pc/cache',
          'state': '${temp.path}${Platform.pathSeparator}warm/webhtv-pc/logs',
        },
      ),
      log: LogService(),
      httpClient: warmClient,
    );
    await warmState.bootstrap();
    final warmImported = await warmState.importConfig(
      _configJson,
      displayName: '暖',
    );
    expect(warmImported, isTrue, reason: warmState.lastError?.logLine);
  });

  tearDown(() async {
    coldState.dispose();
    warmState.dispose();
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets('冷启动：恢复上次站点，但进入 Home 时不请求站点首页', (tester) async {
    expect(coldState.selectedSite?.key, 'startup_site');
    expect(coldState.homeResult, isNull);
    expect(coldClient.requests, isEmpty);

    await _mountShell(tester, coldState);

    expect(coldState.selectedSite?.key, 'startup_site');
    expect(coldState.homeResult, isNull);
    expect(
      coldClient.requests,
      isEmpty,
      reason: '启动进入 Home 不得自动请求最后使用站点的首页或分类',
    );
  });

  testWidgets('详情覆盖期间 Shell 状态通知不会重建后台 Home', (tester) async {
    await _mountShell(tester, coldState);
    final shell = tester.element(find.byType(AppShell)) as StatefulElement;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Text('detail overlay fixture'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    coldState.notifyListeners();

    expect(shell.dirty, isFalse, reason: '隐藏 Home 下的后台站点状态不得触发完整页面重建');
    await tester.pump();
    expect(find.text('detail overlay fixture'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    coldState.notifyListeners();
    expect(shell.dirty, isTrue, reason: '回到首页后必须恢复正常状态刷新');
    await tester.pump();
  });

  testWidgets('详情覆盖期间 Hero 状态通知不会重建 Home 页面', (tester) async {
    await _mountShell(tester, coldState);
    final home = tester.element(find.byType(HomePage)) as StatefulElement;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Text('detail overlay fixture'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    coldState.homeHeroSession.invalidateMetadata();

    expect(home.dirty, isFalse, reason: '详情页盖住 Home 时，首页后台元数据不能让隐藏页面重建');
    await tester.pump();
    expect(find.text('detail overlay fixture'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    coldState.homeHeroSession.invalidateMetadata();
    expect(home.dirty, isTrue, reason: '回到首页后必须展示最新元数据');
    await tester.pump();
  });

  testWidgets('用户进入点播时才加载恢复的站点', (tester) async {
    await _mountShell(tester, coldState);
    expect(coldClient.requests, isEmpty);

    tester.widget<ShellDock>(find.byType(ShellDock)).onDestinationSelected(1);
    await settle(tester);

    expect(coldClient.requests, hasLength(1));
    expect(coldState.homeResult?.list.single.vodName, '冷启动影片');
  });

  testWidgets('进入点播前同key站点更新时使用最新地址加载', (tester) async {
    await _mountShell(tester, coldState);
    tester.widget<ShellDock>(find.byType(ShellDock)).onDestinationSelected(1);
    final updated = await tester.runAsync(
      () => coldState.addInjectedSites(
        jsonEncode([
          {
            'key': 'startup_site',
            'name': '刷新后的站点',
            'type': 4,
            'api': 'http://127.0.0.1:19979/new/api?key=startup_site',
            'searchable': 1,
          },
        ]),
      ),
    );
    expect(updated, 1);
    expect(coldState.selectedSite?.name, '刷新后的站点');

    await settle(tester);

    expect(coldClient.requests, hasLength(1));
    expect(coldClient.requests.single.port, 19979);
    expect(coldClient.requests.single.path, '/new/api');
    expect(coldState.homeResult?.list.single.vodName, '冷启动影片');
  });

  testWidgets('读取站点投影不启动整份配置的可用性扫描', (tester) async {
    var notifications = 0;
    void countNotifications() => notifications++;
    coldState.addListener(countNotifications);
    addTearDown(() => coldState.removeListener(countNotifications));

    expect(coldState.siteItems, hasLength(1));
    await tester.pump();

    expect(notifications, 0, reason: '读取站点列表是纯投影，不应隐式启动配置级预检并重建 Home');
  });

  testWidgets('幂等：已有首页结果时挂载 AppShell 不得重复请求', (tester) async {
    expect(warmState.homeResult, isNotNull, reason: '导入后应已有首页结果');
    // 只看挂载之后的请求。
    warmClient.requests.clear();

    await _mountShell(tester, warmState);

    expect(
      warmClient.requests,
      isEmpty,
      reason: '已有 homeResult 时不得重复拉首页（幂等守卫）',
    );
  });
}
