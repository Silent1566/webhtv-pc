/// 详情页「换源」接线门禁（错误条 CTA → 浮层 → 并入 → 清空）。
///
/// 站点是 `type=1` HTTP API + 注入的假客户端：`testWidgets` 的 fake-async 区
/// 推不动真实 socket，注入 `httpClient` 是仓库既有的可测性口子
/// （`phase3_search_page_test.dart` 同一模式）。
///
/// 浮层打开时是无限旋转的加载指示器，`pumpAndSettle` 会 timeout，必须显式推帧。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/site_group_rules.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/history_entry_detail.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';

/// 站点配置：`主站[盘]` 承载详情页自己的线路（不可搜），`换源站[盘]` 可搜。
const String _configJson = '''
{
  "name": "详情换源测试",
  "sites": [
    {"key": "ui-main", "name": "主站[盘]", "type": 1, "api": "http://127.0.0.1:1/api/type1/", "searchable": 0},
    {"key": "ui-swap", "name": "换源站[盘]", "type": 1, "api": "http://127.0.0.1:1/api/type1/", "searchable": 1}
  ]
}
''';

void main() {
  late Directory tempDir;
  late AppState state;
  late _SwapSiteClient siteClient;

  setUp(() async {
    // `toastCenter` 是进程级单例：上一条用例留下的通知会漏进这一条。
    dismissAllToasts();
    tempDir = await Directory.systemTemp.createTemp('webhtv-detail-swap');
    siteClient = _SwapSiteClient();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${tempDir.path}/webhtv-pc',
          'data': '${tempDir.path}/webhtv-pc',
          'cache': '${tempDir.path}/webhtv-pc/cache',
          'state': '${tempDir.path}/webhtv-pc/logs',
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: siteClient,
    );
    // 详情页 `initState` 会碰 `state.tmdb`（TMDB 身份服务由 bootstrap 装配）。
    await bootstrapWithoutExternalMeta(state);
  });

  tearDown(() async {
    // 先收通知再销毁状态：通知的 `onDismiss` 会回调 `clearDetailError()`，
    // 状态先死就会炸「A AppState was used after being disposed」。
    dismissAllToasts();
    state.dispose();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  /// 显式推帧：浮层里的 `CircularProgressIndicator` 是无限动画，
  /// `pumpAndSettle` 必然 timeout。
  Future<void> pumpFrames(WidgetTester tester, {int times = 12}) async {
    for (var i = 0; i < times; i += 1) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> prepare(
    WidgetTester tester, {
    String configJson = _configJson,
  }) async {
    await tester.runAsync(() async {
      final ok = await state.importConfig(configJson);
      expect(ok, isTrue, reason: '配置导入应成功');
    });
  }

  /// 详情页自己的条目：一条线路一集（外部线路两集，并入后应胜出）。
  Vod detailVod() => Vod(
    vodId: 'main-1',
    vodName: '换源目标影片',
    vodPlayFrom: 'orig',
    vodPlayUrl: '原第1集\$http://127.0.0.1:1/media/o1.mp4',
  );

  Future<void> pumpDetail(WidgetTester tester, {ResumeSeed? seed}) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        // 通知宿主按生产同一位置挂：`builder` 在 Navigator 之上，错误通知
        // （带「换源」动作）因此盖在所有路由与浮层之上（见 `lib/ui/app.dart`）。
        // 不挂宿主，详情错误与「换源」入口在测试里根本不存在。
        builder: (context, child) => Stack(
          fit: StackFit.expand,
          children: [child ?? const SizedBox.shrink(), const ToastHost()],
        ),
        home: DetailPage(state: state, vod: detailVod(), resumeSeed: seed),
      ),
    );
    await pumpFrames(tester);
  }

  Future<void> scrollPastHero(WidgetTester tester) async {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await pumpFrames(tester, times: 4);
  }

  /// 打开浮层 → 勾选 → 解析 → 并入，走完整的真实接线。
  Future<void> swapInThroughSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('detail-swap-source')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('source-swap-sheet')),
      findsOneWidget,
      reason: '错误条 CTA 必须升起换源浮层',
    );
    expect(state.activeSearch, isNull);
    await tester.tap(find.byKey(const ValueKey('source-swap-search')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('source-swap-row-ui-swap-swap-1')),
      findsOneWidget,
      reason: '浮层应搜到换源站的候选',
    );
    await tester.tap(
      find.byKey(const ValueKey('source-swap-check-ui-swap-swap-1')),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('source-swap-commit')));
    await pumpFrames(tester);
    expect(find.textContaining('2 集'), findsWidgets, reason: '解析后该候选显示集数');
    await tester.tap(find.byKey(const ValueKey('source-swap-commit')));
    await pumpFrames(tester);
  }

  testWidgets('最近观看重开导航源里的换源历史时保留可播放线路和续播入口', (tester) async {
    final navSwapConfig = _configJson.replaceFirst(
      '"searchable": 1}',
      '"searchable": 1, "indexs": 1}',
    );
    await prepare(tester, configJson: navSwapConfig);
    await pumpDetail(tester);
    await swapInThroughSheet(tester);
    state.recordProgress(
      vod: Vod(vodId: 'swap-1', vodName: '换源目标影片'),
      flag: 'ext',
      episodeName: '换源第2集',
      episodeId: 'http://127.0.0.1:1/media/e2.mp4',
      position: const Duration(seconds: 40),
      duration: const Duration(seconds: 100),
      siteKey: 'ui-swap',
      sourceKey: state.activeSourceKey,
    );
    await pumpFrames(tester);
    final item = state.recentHistory(limit: 1).single;
    siteClient.includeNavigationIndex = true;
    unawaited(
      openHistoryDetail(
        tester.element(find.byType(DetailPage).first),
        state,
        item,
      ),
    );
    await pumpFrames(tester);

    expect(state.selectedSite?.key, 'ui-swap');
    expect(
      siteClient.detailIds.where((id) => id == 'swap-1').length,
      greaterThan(1),
      reason: 'history reopen should load the candidate site detail again',
    );
    final hero = find.byKey(const ValueKey('detail-hero-play'));
    expect(hero, findsOneWidget);
    expect(
      find.descendant(of: hero, matching: find.text('继续播放 · 第2集')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Tooltip>(
            find.byKey(const ValueKey('detail-hero-play-tooltip')),
          )
          .message,
      '继续播放 · 换源第2集',
    );
    await scrollPastHero(tester);
    expect(
      find.textContaining('换源第1集'),
      findsWidgets,
      reason: 'history-matched line should remain visible after reopening its entry',
    );
    expect(
      find.textContaining('导航索引'),
      findsNothing,
      reason: 'restoring a playback line must not expose unrelated index lines',
    );
  });

  testWidgets('入口续播经真实换源并入后，新进度不受同名历史数量和未来时间戳影响', (tester) async {
    await prepare(tester);
    for (var i = 0; i < 45; i++) {
      state.database!.upsertHistory(
        siteKey: 'old-site-$i',
        vodId: 'old-$i',
        vodName: detailVod().vodName,
        flag: 'old',
        episodeName: '第1集',
        episodeId: 'old-$i',
        positionMs: 30000,
        durationMs: 100000,
        updatedAt: 9999999999999 + i,
        sourceKey: state.activeSourceKey,
      );
    }
    await pumpDetail(
      tester,
      seed: const ResumeSeed(
        flag: 'orig',
        episodeId: 'http://127.0.0.1:1/media/o1.mp4',
        episodeName: '原第1集',
        positionMs: 30000,
        durationMs: 100000,
      ),
    );
    await swapInThroughSheet(tester);
    state.recordProgress(
      vod: Vod(vodId: 'swap-1', vodName: '详情别名'),
      flag: 'ext',
      episodeName: '第2集',
      episodeId: 'http://127.0.0.1:1/media/e2.mp4',
      position: const Duration(seconds: 40),
      duration: const Duration(seconds: 100),
      siteKey: 'ui-swap',
      sourceKey: state.activeSourceKey,
    );
    await pumpFrames(tester);
    final hero = find.byKey(const ValueKey('detail-hero-play'));
    expect(
      find.descendant(of: hero, matching: find.text('继续播放 · 第2集')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Tooltip>(
            find.byKey(const ValueKey('detail-hero-play-tooltip')),
          )
          .message,
      '继续播放 · 换源第2集',
    );
    expect(
      state.resumePositionFor(
        siteKey: 'ui-swap',
        vodId: 'swap-1',
        flag: 'ext',
        episodeId: 'http://127.0.0.1:1/media/e2.mp4',
        episodeName: '第2集',
        sourceKey: state.activeSourceKey,
      ),
      const Duration(seconds: 40),
      reason: '文案精简不能改写换源后的真实目标或最新进度',
    );
  });

  testWidgets('并入线路的新记录只显示一次，不同时充当本次进度和其他源候选', (tester) async {
    await prepare(tester);
    await pumpDetail(tester);
    await swapInThroughSheet(tester);
    state.recordProgress(
      vod: Vod(vodId: 'swap-1', vodName: detailVod().vodName),
      flag: 'ext',
      episodeName: '换源第2集',
      episodeId: 'http://127.0.0.1:1/media/e2.mp4',
      position: const Duration(seconds: 40),
      duration: const Duration(seconds: 100),
      siteKey: 'ui-swap',
      sourceKey: state.activeSourceKey,
    );
    await pumpFrames(tester);
    await scrollPastHero(tester);
    expect(
      find.byKey(const ValueKey('tmdb-episode-card-换源站[盘] · ext-recent-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('tmdb-episode-card-换源站[盘] · ext-foreign-1')),
      findsNothing,
    );
  });

  testWidgets('错误条上有换源主 CTA，点开升起换源浮层', (tester) async {
    await prepare(tester);
    await pumpDetail(tester);

    expect(state.detailError, isNotNull, reason: '主站详情失败 → 应该出现错误条');
    // 错误不再画在页面里，而是推到右下角通知：用户看到的东西必须还在。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('toast-host')),
        matching: find.textContaining('需要登录'),
      ),
      findsOneWidget,
      reason: '详情错误必须以通知的形式到达用户',
    );
    expect(
      find.byKey(const ValueKey('detail-swap-source')),
      findsOneWidget,
      reason: '错误条必须给出「换源」这个动作',
    );

    await tester.tap(find.byKey(const ValueKey('detail-swap-source')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('source-swap-sheet')), findsOneWidget);
  });

  testWidgets('换源按自定义分组搜索，仅组内站点参与请求', (tester) async {
    final config = jsonDecode(_configJson) as Map<String, dynamic>;
    (config['sites'] as List).add({
      'key': 'ui-other',
      'name': '其他站[官]',
      'type': 1,
      'api': 'http://127.0.0.1:1/api/other/',
      'searchable': 1,
    });
    await prepare(tester, configJson: jsonEncode(config));
    expect(
      await tester.runAsync(
        () => state.setSiteGroupSettings(
          const SiteGroupSettings(
            rules: [
              SiteGroupRule(id: 'custom', name: '自定义', pattern: r'^(换源)站'),
            ],
          ),
        ),
      ),
      isTrue,
    );
    await pumpDetail(tester);
    await tester.tap(find.byKey(const ValueKey('detail-swap-source')));
    await pumpFrames(tester, times: 4);
    await tester.tap(find.byKey(const ValueKey('source-swap-sites')));
    await pumpFrames(tester, times: 4);
    expect(find.byKey(const ValueKey('search-site-group')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-site-group')));
    await pumpFrames(tester, times: 4);
    await tester.tap(find.byKey(const ValueKey('search-site-group-换源')));
    await pumpFrames(tester, times: 4);
    expect(
      find.byKey(const ValueKey('search-site-check-ui-other')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('search-site-check-ui-swap')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('search-site-apply')));
    await pumpFrames(tester, times: 4);
    expect(siteClient.searchKeywords, isEmpty);
    expect(state.activeSearch, isNull);

    await tester.tap(find.byKey(const ValueKey('source-swap-search')));
    await pumpFrames(tester);
    final batch = state.activeSearch!;
    expect(batch.siteKeys, {'ui-swap'});
    expect(batch.group, '换源');
    expect(batch.results.map((entry) => entry.siteKey), ['ui-swap']);
    expect(siteClient.searchKeywords, [detailVod().vodName]);
    expect(siteClient.searchKeywords, [detailVod().vodName]);
  });

  testWidgets('关闭未提交的换源不取消后来发起的其它搜索', (tester) async {
    await prepare(tester);
    await pumpDetail(tester);
    await tester.tap(find.byKey(const ValueKey('detail-swap-source')));
    await pumpFrames(tester);
    expect(state.activeSearch, isNull);

    final response = siteClient.searchResponse = Completer<void>();
    final search = state.searchAll(detailVod().vodName);
    final batch = state.activeSearch!;
    try {
      await pumpFrames(tester, times: 4);
      expect(siteClient.searchKeywords, [detailVod().vodName]);
      expect(batch.finished, isFalse);
      expect(
        find.byKey(const ValueKey('source-swap-row-ui-swap-swap-1')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('source-swap-close')));
      await pumpFrames(tester, times: 4);
      expect(state.activeSearch, same(batch));
      expect(batch.cancelled, isFalse);
      expect(batch.finished, isFalse);
    } finally {
      response.complete();
      await search;
    }
    expect(batch.succeededCount, 1);
  });

  testWidgets('勾选并解析后并入：外部线路带站点色点且被选中', (tester) async {
    await prepare(tester);
    await pumpDetail(tester);
    await swapInThroughSheet(tester);
    await scrollPastHero(tester);

    expect(
      find.byKey(const ValueKey('source-swap-sheet')),
      findsNothing,
      reason: '并入后浮层应关闭',
    );
    expect(
      find.byKey(const ValueKey('tmdb-line-external-换源站[盘] · ext')),
      findsOneWidget,
      reason: '外部线路行首必须有站点健康色点',
    );
    expect(
      find.textContaining('换源站[盘] · ext'),
      findsWidgets,
      reason: '外部线路以「站点名 · 原线路名」并入',
    );
    expect(
      find.textContaining('换源第1集'),
      findsWidgets,
      reason: '集数最多的外部线路应被选中（2 集 > 1 集）',
    );
    expect(find.byKey(const ValueKey('detail-clear-external')), findsOneWidget);
  });

  testWidgets('清空外部线路：外部线路消失并回到默认线路', (tester) async {
    await prepare(tester);
    await pumpDetail(tester);
    await swapInThroughSheet(tester);
    await scrollPastHero(tester);

    await tester.tap(find.byKey(const ValueKey('detail-clear-external')));
    await pumpFrames(tester);
    await scrollPastHero(tester);

    expect(
      find.byKey(const ValueKey('tmdb-line-external-换源站[盘] · ext')),
      findsNothing,
      reason: '清空后外部线路必须从线路列表消失',
    );
    expect(
      find.byKey(const ValueKey('detail-clear-external')),
      findsNothing,
      reason: '没有外部线路时不应留下清空入口',
    );
    expect(
      find.textContaining('原第1集'),
      findsWidgets,
      reason: '清空后应回到默认（原）线路的集序',
    );
  });
}

/// 假站点客户端：`type=1` 的搜索与详情都走这里，不碰真实 socket。
class _SwapSiteClient extends http.BaseClient {
  /// 详情请求的 `ids` 参数（供断言「播放定向到哪个站点」时复用）。
  final List<String> detailIds = [];

  /// 搜索请求的 `wd` 参数。
  final List<String> searchKeywords = [];
  Completer<void>? searchResponse;
  bool includeNavigationIndex = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final query = request.url.queryParameters;
    final keyword = query['wd'];
    Map<String, Object?> payload;
    if (keyword != null) {
      searchKeywords.add(keyword);
      await searchResponse?.future;
      payload = {
        'page': 1,
        'pagecount': 1,
        'limit': 20,
        'total': 1,
        'list': [
          {
            'vod_id': 'swap-1',
            'vod_name': '换源目标影片',
            'vod_pic': '',
            'vod_remarks': '',
          },
        ],
      };
    } else if (query['ac'] == 'detail') {
      final id = query['ids'] ?? '';
      detailIds.add(id);
      payload = id == 'swap-1'
          ? {
              'list': [
                {
                  'vod_id': 'swap-1',
                  'vod_name': '换源目标影片',
                  'vod_play_from': includeNavigationIndex
                      ? '导航索引\$\$\$ext'
                      : 'ext',
                  'vod_play_url':
                      '${includeNavigationIndex ? '片单\$index-only\$\$\$' : ''}'
                      '换源第1集\$http://127.0.0.1:1/media/e1.mp4#换源第2集\$http://127.0.0.1:1/media/e2.mp4',
                },
              ],
            }
          // 主站详情失败：错误条是换源 CTA 的入口，这里必须真的失败。
          : {'code': 1, 'msg': '站点业务错误:需要登录'};
    } else {
      payload = {'list': []};
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(jsonEncode(payload))),
      200,
    );
  }
}
