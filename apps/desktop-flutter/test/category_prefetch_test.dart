import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

class _ScriptedHttpClient extends http.BaseClient {
  _ScriptedHttpClient(this.handler);

  final FutureOr<Object> Function(Uri uri) handler;
  final List<Uri> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    final out = await handler(request.url);
    if (out is int) {
      return http.StreamedResponse(const Stream.empty(), out);
    }
    final bytes = utf8.encode(out is String ? out : jsonEncode(out));
    return http.StreamedResponse(
      Stream.value(bytes),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }
}

Map<String, Object?> _homePayload() => {
  'class': [
    {'type_id': '1', 'type_name': '电影'},
    {'type_id': '2', 'type_name': '剧集'},
  ],
  'list': [
    {'vod_id': 'home-1', 'vod_name': '首页影片'},
  ],
};

Map<String, Object?> _categoryPage(
  String typeId,
  int page, {
  required int count,
  int pageCount = 10,
  bool includeRemarks = false,
}) => {
  'page': page,
  'pagecount': pageCount,
  'list': [
    for (var i = 1; i <= count; i++)
      {
        'vod_id': 'cat-$typeId-p$page-$i',
        'vod_name': '影片 $typeId-$page-$i',
        if (includeRemarks) 'vod_remarks': '更新至第$i集',
      },
  ],
};

void main() {
  late Directory temp;
  late AppState state;
  late _ScriptedHttpClient client;

  Future<void> boot(
    FutureOr<Object> Function(Uri uri) handler, {
    WidgetTester? tester,
  }) async {
    temp = Directory.systemTemp.createTempSync('webhtv_cat_prefetch_');
    client = _ScriptedHttpClient(handler);
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/webhtv-pc',
          'data': '${temp.path}/webhtv-pc',
          'cache': '${temp.path}/webhtv-pc/cache',
          'state': '${temp.path}/webhtv-pc/logs',
        },
      ),
      log: LogService(),
      httpClient: client,
    );
    Future<void> setup() async {
      await state.bootstrap();
      await state.importConfig(
        jsonEncode({
          'name': '预载测试配置',
          'sites': [
            {
              'key': 'prefetch_site',
              'name': '预载测试站',
              'type': 1,
              'api': 'http://127.0.0.1:19978/vod/api?key=prefetch_site',
              'searchable': 1,
              'filterable': 1,
            },
          ],
        }),
        displayName: '预载测试配置',
      );
    }

    if (tester != null) {
      await tester.runAsync(setup);
    } else {
      await setup();
    }
    client.requests.clear();
  }

  Future<void> pumpBrowse(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (_, _) => BrowsePage(state: state),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> drainFrames(WidgetTester tester, {int count = 6}) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  tearDown(() {
    state.dispose();
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('不足一屏时自动静默补足下一页，并受最多连续补足 2 页上限约束', (tester) async {
    await boot((uri) {
      final q = uri.queryParameters;
      if (!q.containsKey('t')) return _homePayload();
      final pg = int.tryParse(q['pg'] ?? '1') ?? 1;
      // 每页仅 3 条，即使补 2 页总计 9 条仍不足 2 屏，用于验证上限保护。
      return _categoryPage(q['t']!, pg, count: 3, pageCount: 20);
    }, tester: tester);

    await tester.runAsync(() => state.loadCategory('1'));
    expect(state.categoryPage, 1);
    expect(state.categoryResult!.list, hasLength(3));

    await pumpBrowse(tester);
    await drainFrames(tester, count: 10);

    // 首屏(1) + 最多 2 次自动补足(2, 3) = 3 页（9 条），不得失控一直刷到第 20 页。
    expect(state.categoryPage, 3);
    expect(state.categoryResult!.list, hasLength(9));
    final pagesRequested = client.requests
        .where((u) => u.queryParameters['t'] == '1')
        .map((u) => u.queryParameters['pg'] ?? '1')
        .toList();
    expect(pagesRequested, ['1', '2', '3']);

    // 校验 CustomScrollView 启用了 1 屏视口外预构建用于海报预热。
    final scrollView = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    expect(
      scrollView.scrollCacheExtent,
      const ScrollCacheExtent.viewport(1.0),
    );
  });

  testWidgets('长列表进入动态水位线（>700px）即提前预载下一页，且追加 remark 不改变行高', (tester) async {
    await boot((uri) {
      final q = uri.queryParameters;
      if (!q.containsKey('t')) return _homePayload();
      final pg = int.tryParse(q['pg'] ?? '1') ?? 1;
      // 第 1 页 60 条无 remarks（远超 2.2 屏，首屏不自动补足）；第 2 页带 remarks。
      return _categoryPage(
        q['t']!,
        pg,
        count: 60,
        pageCount: 5,
        includeRemarks: pg >= 2,
      );
    }, tester: tester);

    await tester.runAsync(() => state.loadCategory('1'));
    await pumpBrowse(tester, size: const Size(1280, 900));
    await drainFrames(tester);

    expect(state.categoryPage, 1, reason: '首屏高度已大于 2.2 屏，不触发多余首屏补足');

    double currentRowExtent() {
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      return delegate.mainAxisExtent!;
    }

    final extentBefore = currentRowExtent();
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ),
    );
    final pos = scrollable.position;
    // 滚动到距底部 1000px（大于旧的 700px 固定阈值，但在新动态水位线 1.8*viewport 内）。
    final targetOffset = pos.maxScrollExtent - 1000;
    expect(targetOffset, greaterThan(0));
    pos.jumpTo(targetOffset);
    await drainFrames(tester);

    expect(
      state.categoryPage,
      2,
      reason: '距底 1000px 时应在动态水位线内提前预载第 2 页',
    );
    expect(state.categoryResult!.list, hasLength(120));
    expect(
      currentRowExtent(),
      closeTo(extentBefore, 0.001),
      reason: '第 2 页新增 vod_remarks 后网格行高必须恒定，不能引发滚动跳动',
    );
  });

  testWidgets('追加失败在页脚显示重试按钮而不是“已经到底啦”，点击后恢复翻页', (tester) async {
    var failPage2 = true;
    await boot((uri) {
      final q = uri.queryParameters;
      if (!q.containsKey('t')) return _homePayload();
      final pg = int.tryParse(q['pg'] ?? '1') ?? 1;
      if (pg == 2 && failPage2) return 500;
      return _categoryPage(q['t']!, pg, count: 6, pageCount: 5);
    }, tester: tester);

    await tester.runAsync(() => state.loadCategory('1'));
    await pumpBrowse(tester);
    await drainFrames(tester);

    expect(state.categoryPage, 1);
    expect(state.categoryAppendError, isNotNull);
    expect(state.categoryHasMore, isTrue);
    expect(find.byKey(const ValueKey('category-load-more-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('category-list-end')), findsNothing);

    final reqCountAfterFail = client.requests.length;
    // 恢复正常后再点击重试，能无缝拉出第 2 页（及不足缓冲时的后续补足）。
    failPage2 = false;
    await tester.tap(find.byKey(const ValueKey('category-load-more-retry')));
    await drainFrames(tester, count: 10);

    expect(client.requests.length, greaterThan(reqCountAfterFail));
    expect(state.categoryAppendError, isNull);
    expect(state.categoryPage, greaterThanOrEqualTo(2));
    expect(state.categoryResult!.list.length, greaterThanOrEqualTo(12));
  });

  test('进入同站点详情页时主动取消在途分类预载，保留 hasMore 且不写错', () async {
    final page2Gate = Completer<void>();
    await boot((uri) async {
      final q = uri.queryParameters;
      if (q.containsKey('ids')) {
        return {
          'list': [
            {
              'vod_id': q['ids'],
              'vod_name': '测试影片',
              'vod_play_from': '主线',
              'vod_play_url': r'第1集$https://example.invalid/1.m3u8',
            },
          ],
        };
      }
      if (!q.containsKey('t')) return _homePayload();
      final pg = int.tryParse(q['pg'] ?? '1') ?? 1;
      if (pg == 2 && !page2Gate.isCompleted) {
        await page2Gate.future;
      }
      return _categoryPage(q['t']!, pg, count: 6, pageCount: 5);
    });

    await state.loadCategory('1');
    final prefetch = state.loadMoreCategory();
    expect(state.categoryLoadingMore, isTrue);

    // 模拟用户点进影片详情：立即取消在途分类预载并让出站点通道。
    final vod = state.categoryResult!.list.first;
    await state.loadDetail(vod);
    await prefetch;

    expect(state.categoryLoadingMore, isFalse);
    expect(state.categoryAppendError, isNull);
    expect(state.categoryHasMore, isTrue, reason: '取消预载不得把列表误判为到底');
    expect(state.categoryPage, 1);

    // 放行旧请求后再次调用 loadMoreCategory，可正常加载第 2 页。
    page2Gate.complete();
    await state.loadMoreCategory();
    expect(state.categoryPage, 2);
    expect(state.categoryResult!.list, hasLength(12));
  });

  testWidgets('覆盖子路由期间（如 DetailPage 压顶）AppState 通知不得触发后台分类预载', (tester) async {
    await boot((uri) {
      final q = uri.queryParameters;
      if (!q.containsKey('t')) return _homePayload();
      final pg = int.tryParse(q['pg'] ?? '1') ?? 1;
      // 分类 2 仅返回 3 条（正常可见时会立刻 auto-fill 第 2 页），用于严格验证路由守卫。
      final count = q['t'] == '2' ? 3 : 60;
      return _categoryPage(q['t']!, pg, count: count, pageCount: 5);
    }, tester: tester);

    await tester.runAsync(() => state.loadCategory('1'));
    await pumpBrowse(tester, size: const Size(1280, 900));
    await drainFrames(tester);
    expect(state.categoryPage, 1);

    // 先把分类列表滚到接近底部，但覆盖一个新路由模拟详情页压在上方。
    final context = tester.element(find.byType(BrowsePage));
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Overlay Detail')),
        ),
      ),
    );
    await drainFrames(tester);
    expect(find.text('Overlay Detail'), findsOneWidget);

    // 覆顶路由期间即使有新的短分类数据/状态通知，也不应触发后台 loadMoreCategory。
    final reqBefore = client.requests.length;
    await tester.runAsync(() => state.loadCategory('2'));
    await drainFrames(tester);
    final page2ReqsWhileCovered = client.requests
        .skip(reqBefore)
        .where((u) => u.queryParameters['t'] == '2' && u.queryParameters['pg'] == '2')
        .length;
    expect(
      page2ReqsWhileCovered,
      0,
      reason: 'BrowsePage 不在当前顶层路由时不得后台触发分类预载',
    );
  });

  testWidgets('同分类刷新后重置自动补足计数，可重新自动补足短首屏', (tester) async {
    await boot((uri) {
      final q = uri.queryParameters;
      if (!q.containsKey('t')) return _homePayload();
      final pg = int.tryParse(q['pg'] ?? '1') ?? 1;
      return _categoryPage(q['t']!, pg, count: 3, pageCount: 10);
    }, tester: tester);

    await tester.runAsync(() => state.loadCategory('1'));
    await pumpBrowse(tester);
    await drainFrames(tester, count: 10);
    expect(state.categoryPage, 3);

    // 同分类刷新（site/type/filters 均不变），应重置自动补足计数并再次补足到第 3 页。
    await tester.runAsync(() => state.loadCategory('1'));
    await drainFrames(tester, count: 10);
    expect(state.categoryPage, 3);
    expect(state.categoryResult!.list, hasLength(9));
  });
}
