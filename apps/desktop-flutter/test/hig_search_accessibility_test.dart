import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/state/app_state.dart';

import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/search_result_view.dart';

/// 站点配置：`甲站[盘]` / `丁站[盘]` 同属「盘」，`乙站[采]` 属「采」，`丙站` 无分组。
const String _configJson = '''
{
  "name": "搜索页测试",
  "sites": [
    {"key": "ui-a", "name": "甲站[盘]", "type": 1, "api": "http://127.0.0.1:1/api/type1/", "searchable": 1},
    {"key": "ui-b", "name": "乙站[采]", "type": 1, "api": "http://127.0.0.1:1/api/type1/", "searchable": 1},
    {"key": "ui-c", "name": "丙站", "type": 1, "api": "http://127.0.0.1:1/api/type1/", "searchable": 1},
    {"key": "ui-d", "name": "丁站[盘]", "type": 1, "api": "http://127.0.0.1:1/api/type1/", "searchable": 1}
  ]
}
''';

ThemeData _fixtureTheme(ThemeData theme) => theme.copyWith(
  textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
  primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: 'FixtureCJK'),
  inputDecorationTheme: theme.inputDecorationTheme.copyWith(
    hintStyle: theme.textTheme.bodyLarge?.copyWith(fontFamily: 'FixtureCJK'),
    labelStyle: theme.textTheme.bodyLarge?.copyWith(fontFamily: 'FixtureCJK'),
  ),
  textButtonTheme: TextButtonThemeData(
    style: theme.textButtonTheme.style?.copyWith(
      textStyle: WidgetStatePropertyAll(
        theme.textTheme.labelLarge?.copyWith(fontFamily: 'FixtureCJK'),
      ),
    ),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: theme.filledButtonTheme.style?.copyWith(
      textStyle: WidgetStatePropertyAll(
        theme.textTheme.labelLarge?.copyWith(fontFamily: 'FixtureCJK'),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late AppState state;
  late _FakeSiteClient siteClient;
  late _FakeSuggestService fakeSuggest;
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    reportFixtureFonts();
    await loadFixtureFonts();
    await loadFixtureFonts(cjkFamily: 'Roboto');
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
  });
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('webhtv-search-ui');
    siteClient = _FakeSiteClient();
    fakeSuggest = _FakeSuggestService();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${tempDir.path}/webhtv-pc',
          'data': '${tempDir.path}/webhtv-pc',
          'cache': '${tempDir.path}/webhtv-pc/cache',
          'state': '${tempDir.path}/webhtv-pc/logs',
        },
      ),
      log: LogService(),
      httpClient: siteClient,
      searchSuggestService: fakeSuggest,
    );
  });

  tearDown(() async {
    state.dispose();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  /// 装配 UI 偏好（历史/相似度）并导入站点配置。
  ///
  /// 全部包在 [WidgetTester.runAsync] 里：`testWidgets` 的函数体跑在
  /// **fake-async 区**，真实文件 I/O 的完成回调永远不会被投递（实测：直接
  /// `await store.load()` 会把测试挂死）。`setUp` 里只做临时目录创建。
  ///
  /// 不调 `bootstrap()`：与 `phase2_search_test.dart` 同样的轻量路径，
  /// `importConfig` 会自行装配站点服务。
  Future<void> prepare(
    WidgetTester tester, {
    List<String> history = const [],
    int? similarity,
    String configJson = _configJson,
  }) async {
    await tester.runAsync(() async {
      final store = UiPreferencesStore(
        path: p.join(tempDir.path, 'settings.json'),
      );
      await store.load();
      for (final keyword in history.reversed) {
        await store.rememberSearchKeyword(keyword);
      }
      if (similarity != null) await store.rememberSearchSimilarity(similarity);
      state.attachUiPreferences(store);
      final ok = await state.importConfig(configJson);
      expect(ok, isTrue, reason: '配置导入应成功');
    });
  }

  for (final (size, scale) in [
    (const Size(640, 720), 2.0),
    (const Size(1024, 768), 1.0),
  ]) {
    testWidgets(
      'long group scope and results remain usable at ${size.width.toInt()}px ${scale}x',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        const longGroup = '很长的站点分组名称用于验证范围控件在放大字体下不会挤压搜索输入框';
        await prepare(
          tester,
          configJson: _configJson.replaceAll('[盘]', '[$longGroup]'),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(body: SearchPage(state: state)),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('search-scope')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('search-scope-group-$longGroup')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Selected scope label fits',
        );
        final input = find.byKey(const ValueKey('search-input'));
        final scope = find.byKey(const ValueKey('search-scope'));
        expect(tester.getSize(input).width, greaterThanOrEqualTo(220));
        expect(tester.getSize(scope).width, lessThanOrEqualTo(size.width / 2));
        if (scale == 1) {
          expect(
            tester.getCenter(input).dy,
            closeTo(tester.getCenter(scope).dy, 1),
            reason: 'Controls stay inline at regular desktop widths',
          );
        }
        expect(find.byTooltip('搜索范围：分组：$longGroup'), findsOneWidget);
        await tester.enterText(input, '键盘测试');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Shared long group chip and empty state fit',
        );
      },
    );
  }

  const phase = String.fromEnvironment('SEARCH_HIG_CAPTURE');
  const root = '../../.superpowers/sdd/2026-12-05-apple-hig-refinement/search';
  Future<void> mountSearch(
    WidgetTester tester,
    Size size,
    double scale, {
    bool shell = false,
    Key? captureKey,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = _fixtureTheme(buildAppTheme(Brightness.dark));
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: RepaintBoundary(
          key: captureKey,
          child: Scaffold(
            backgroundColor: theme.colorScheme.surface,
            body: ShellDockInsets(
              bottom: shell ? 96 : 0,
              child: SearchPage(state: state, shellUnderlap: shell),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('long history and posters reachable above shell Dock at 2x', (
    tester,
  ) async {
    final history = [
      for (var i = 0; i < 6; i++) '${List.filled(20, '中文').join()}$i',
    ];
    await prepare(tester, history: history);
    final captureKey = GlobalKey();
    await mountSearch(
      tester,
      const Size(1024, 640),
      2,
      shell: true,
      captureKey: captureKey,
    );
    final exception = tester.takeException();
    Future<void> capture() async {
      if (phase.isEmpty) return;
      await tester.runAsync(() async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File('$root/$phase-history-1024x640-2.0-dark.png');
        if (file.existsSync()) throw StateError('Refusing to overwrite $file');
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    if (phase == 'before-review') await capture();
    expect(exception, isNull);
    final lastHistory = find.byKey(ValueKey('search-history-${history.last}'));
    final landing = find.byKey(const ValueKey('search-landing-scroll'));
    await tester.scrollUntilVisible(
      lastHistory,
      120,
      scrollable: find.descendant(
        of: landing,
        matching: find.byType(Scrollable),
      ),
    );
    expect(lastHistory.hitTestable(), findsOneWidget);
    final poster = find.byKey(const ValueKey('search-hot-movie-0'));
    await tester.scrollUntilVisible(
      poster,
      150,
      scrollable: find.descendant(
        of: landing,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.drag(landing, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(poster.hitTestable(), findsOneWidget);
    final scroll = tester.state<ScrollableState>(
      find.descendant(of: landing, matching: find.byType(Scrollable)),
    );
    expect(scroll.position.pixels, closeTo(scroll.position.maxScrollExtent, 1));
    expect(
      tester.getBottomLeft(poster).dy,
      lessThanOrEqualTo(tester.getBottomLeft(landing).dy - 96 + 1),
    );
    if (phase == 'after-review') await capture();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'focused composing input keeps IME client through resize and search loading',
    (tester) async {
      await prepare(tester);
      await mountSearch(tester, const Size(1024, 768), 1);
      final input = find.byKey(const ValueKey('search-input'));
      final editable = find.descendant(
        of: input,
        matching: find.byType(EditableText),
      );
      await tester.showKeyboard(input);
      const value = TextEditingValue(
        text: '拼音zhong',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 2, end: 7),
      );
      tester.testTextInput.updateEditingValue(value);
      await tester.pump();
      final original = tester.state<EditableTextState>(editable);
      final focus = tester.widget<EditableText>(editable).focusNode;
      void expectInputConnected() {
        expect(tester.state<EditableTextState>(editable), same(original));
        expect(tester.widget<EditableText>(editable).focusNode, same(focus));
        expect(focus.hasPrimaryFocus, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(tester.widget<EditableText>(editable).controller.value, value);
      }

      expectInputConnected();
      tester.view.physicalSize = const Size(640, 720);
      await tester.pump();
      expectInputConnected();
      tester.view.physicalSize = const Size(850, 720);
      await tester.pump();
      final scope = find.byKey(const ValueKey('search-scope'));
      expect(
        tester.getCenter(input).dy,
        closeTo(tester.getCenter(scope).dy, 1),
      );
      siteClient.hold = Completer<void>();
      unawaited(state.searchAll(value.text));
      await tester.pump();
      expect(find.byKey(const ValueKey('search-cancel')), findsOneWidget);
      expect(
        tester.getCenter(scope).dy,
        greaterThan(tester.getCenter(input).dy),
      );
      expectInputConnected();
      state.cancelSearch();
      siteClient.hold!.complete();
      await tester.pumpAndSettle();
      expectInputConnected();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(640, 720),
    const Size(1024, 768),
    const Size(1440, 900),
  ]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      for (final brightness in Brightness.values) {
        final scenario =
            '${size.width.toInt()}x${size.height.toInt()}-${scale.toStringAsFixed(1)}-${brightness.name}';
        testWidgets('search adapts $scenario', (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await prepare(tester);
          final captureKey = GlobalKey();
          final theme = buildAppTheme(brightness);
          await tester.pumpWidget(
            MaterialApp(
              theme: _fixtureTheme(theme),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: RepaintBoundary(
                key: captureKey,
                child: Scaffold(
                  backgroundColor: theme.colorScheme.surface,
                  body: SearchPage(state: state),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          final errors = <Object>[];
          Object? error;
          while ((error = tester.takeException()) != null) {
            errors.add(error!);
          }
          if (phase.isNotEmpty &&
              ((size.width == 640 && scale == 2) ||
                  (size.width == 1440 && scale == 1))) {
            await tester.runAsync(() async {
              final boundary =
                  captureKey.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await boundary.toImage(pixelRatio: 1);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final file = File('$root/$phase-$scenario.png');
              await file.parent.create(recursive: true);
              if (file.existsSync()) {
                throw StateError('Refusing to overwrite $file');
              }
              await file.writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          expect(errors, isEmpty, reason: scenario);
          final heading = find.text('热门推荐');
          final headingBox = tester.renderObject<RenderParagraph>(heading);
          expect(
            headingBox.size.height,
            greaterThanOrEqualTo(
              headingBox.getMaxIntrinsicHeight(headingBox.size.width),
            ),
            reason: 'Header must not clip scaled text',
          );
          for (final key in [
            'search-input',
            'search-scope',
            'search-hot-tab-movie',
            'search-hot-tab-series',
            'search-hot-tab-variety',
            'search-hot-shuffle',
          ]) {
            expect(
              find.byKey(ValueKey(key)).hitTestable(),
              findsOneWidget,
              reason: '$scenario $key',
            );
          }
          final caption = find
              .descendant(
                of: find.byType(PosterCard).first,
                matching: find.byType(Text),
              )
              .first;
          expect(
            MediaQuery.textScalerOf(tester.element(caption)).scale(14),
            14 * scale,
            reason: 'Poster titles follow system text scaling',
          );
          final input = find.byKey(const ValueKey('search-input'));
          expect(tester.getSize(input).width, greaterThanOrEqualTo(220));
          await tester.tap(find.byKey(const ValueKey('search-hot-tab-series')));
          await tester.pump();
          expect(
            find.byKey(const ValueKey('search-hot-series-0')),
            findsOneWidget,
          );
          final firstCard = find.byKey(const ValueKey('search-hot-series-0'));
          final beforeShuffle = tester.widget(firstCard);
          await tester.tap(find.byKey(const ValueKey('search-hot-shuffle')));
          await tester.pump();
          expect(tester.widget(firstCard), isNot(same(beforeShuffle)));
          await tester.tap(find.byKey(const ValueKey('search-scope')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('search-scope-group-盘')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const ValueKey('search-scope')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('search-scope-all')));
          await tester.pumpAndSettle();
          await tester.enterText(input, '键盘测试');
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(siteClient.searchRequests, greaterThan(0));
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(FocusManager.instance.primaryFocus, isNotNull);
          await tester.tap(find.byKey(const ValueKey('search-clear-input')));
          await tester.pumpAndSettle();
          siteClient.hold = Completer<void>();
          await tester.enterText(input, '鼠标测试');
          await tester.tap(find.text('搜索'));
          await tester.pump();
          expect(
            find.byKey(const ValueKey('search-cancel')).hitTestable(),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const ValueKey('search-cancel')));
          await tester.pump();
          siteClient.hold!.complete();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          debugDefaultTargetPlatformOverride = null;
        });
      }
    }
  }
}

class _FakeSiteClient extends http.BaseClient {
  int searchRequests = 0;

  /// 已请求过的 `pg` 值（升序去重），供断言「自动续翻是否只该翻一次」。
  final List<int> requestedPages = [];

  /// 非 null 时挂住响应，用来构造「搜索**在途**」状态。
  ///
  /// 为什么需要：假客户端的响应在一个微任务内就返回，而「在途」正是
  /// 「取消」按钮仅在此时显示；也不能靠 `unawaited(tester.xxx)`
  /// 制造在途（`WidgetTester` 的 API 受保护，必须 await）。
  Completer<void>? hold;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final gate = hold;
    if (gate != null) await gate.future;
    final query = request.url.queryParameters;
    final payload = query.containsKey('wd')
        ? _searchPayload(query)
        : {'class': [], 'list': []};
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(jsonEncode(payload))),
      200,
    );
  }

  Map<String, Object?> _searchPayload(Map<String, String> query) {
    searchRequests++;
    final page = int.tryParse(query['pg'] ?? '1') ?? 1;
    if (!requestedPages.contains(page)) requestedPages.add(page);
    return {
      'page': page,
      'pagecount': 3,
      'limit': 20,
      'total': 3,
      'list': [
        {
          'vod_id': 'demo-$page',
          'vod_name': page == 1 ? '测试视频' : '测试视频$page',
          'vod_pic': '',
          'vod_remarks': '第 $page 集',
        },
      ],
    };
  }
}

/// 假联想/榜单服务：不打外网，返回可断言的固定词表。
///
/// [hotCount] 可调：验证「按宽高恰好铺满」与「换一批」需要**比一屏更大**的
/// 候选池（默认 12 条）；而「池子不比一屏大」时需要调小，那时不该出现「换一批」。
class _FakeSuggestService extends SearchSuggestService {
  _FakeSuggestService()
    : super(client: http.Client(), timeout: const Duration(seconds: 1));

  /// 榜单候选池条数（用例直接调它，无需构造参数）。
  int hotCount = 30;

  static const List<String> _numerals = [
    '一',
    '二',
    '三',
    '四',
    '五',
    '六',
    '七',
    '八',
    '九',
    '十',
    '十一',
    '十二',
  ];

  @override
  Future<List<SearchSuggestItem>> suggest(String keyword) async => [
    SearchSuggestItem(title: '$keyword 联想词一'),
    SearchSuggestItem(title: '$keyword 联想词二'),
  ];

  @override
  Future<List<SearchSuggestItem>> hotRank(HotRankCategory category) async => [
    for (var i = 0; i < hotCount; i++)
      SearchSuggestItem(
        title: '${category.label}热榜第${_numerals[i % _numerals.length]}条',
        cover: null,
        subtitle: category == HotRankCategory.variety
            ? '2026-10-13期'
            : (i == 0 ? '全47集' : (i == 1 ? '全22集' : '全${40 + i}集')),
        // 只有第一条有评分：验证「没评分就不画空角标」。
        score: i == 0 ? '5.3' : null,
        detailUrl: 'http://www.360kan.com/tv/${category.name}-$i.html',
        rank: i + 1,
      ),
  ];
}
