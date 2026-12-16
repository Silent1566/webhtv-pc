/// 换源浮层的行为契约。
///
/// 这里的假站点是刻意的：浮层本身不发请求、也不持有站点表，一切数据经
/// onSearch / outcomeOf / onProbe 进来，所以「流式到达」「搜索失败」
/// 「部分解析成功」「重试」这些分支都能在测试里稳定复现——不需要真站点，
/// 也不会因为网络抖动变红。
///
/// 特别注意两件事：
/// 1. 用一个假的 `ValueNotifier<MultiSiteSearchOutcome?>` 充当全局搜索状态，
///    每次给它赋新快照就等于「又有站点返回了」；
/// 2. **不要** import browse_pages.dart：它只是接线方，浮层自己的行为
///    必须能脱开它单独验证。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/playback_lines.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_swap.dart';
import 'package:webhtv_pc/core/search_site_scope.dart';
import 'package:webhtv_pc/ui/search_site_selector.dart';
import 'package:webhtv_pc/ui/search_result_view.dart';
import 'package:webhtv_pc/state/search_state.dart';
import 'package:webhtv_pc/ui/poster_image.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/source_field.dart';
import 'package:webhtv_pc/ui/source_swap_sheet.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'support/test_fonts.dart';

VodPlayLine _line(String flag, {int episodes = 1}) {
  return VodPlayLine(
    flag: flag,
    episodes: [
      for (var i = 1; i <= episodes; i += 1)
        VodEpisode(name: '第$i集', url: 'https://example.test/$flag/$i'),
    ],
  );
}

SwapCandidate _candidate(String siteKey, String vodId) {
  return SwapCandidate(
    siteKey: siteKey,
    siteName: '$siteKey 站',
    vodId: vodId,
    vodName: '示例剧',
    vodYear: '2026',
  );
}

Vod _vod(String vodId, {String? pic = '', String name = '示例剧'}) {
  return Vod(vodId: vodId, vodName: name, vodPic: pic, vodYear: '2026');
}

/// 一个站点条目。groups 是刻意的「站点给它的归类」，浮层的分组 chip 只能
/// 从这些值里派生出来。
SiteSearchEntry _entry(
  String siteKey, {
  List<String> groups = const <String>[],
  List<Vod> vods = const <Vod>[],
  AppError? error,
}) {
  return SiteSearchEntry(
    siteKey: siteKey,
    siteName: '$siteKey 站',
    groups: groups,
    result: SiteResult(list: vods),
    error: error,
  );
}

int _nextRunId = 0;

MultiSiteSearchOutcome _outcome({
  required List<SiteSearchEntry> entries,
  bool finished = false,
  String keyword = '示例剧',
  int totalSites = 0,
}) {
  final outcome = MultiSiteSearchOutcome(
    runId: ++_nextRunId,
    keyword: keyword,
    results: entries,
    totalSites: totalSites,
  );
  outcome.finished = finished;
  return outcome;
}

/// 默认快照：两个站点各一条候选，且都搜完了。
ValueNotifier<MultiSiteSearchOutcome?> _twoEntriesSnapshot() {
  return ValueNotifier<MultiSiteSearchOutcome?>(
    _outcome(
      entries: <SiteSearchEntry>[
        _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
        _entry('site-b', groups: const ['剧集'], vods: [_vod('200')]),
      ],
      finished: true,
    ),
  );
}

void _useViewport(WidgetTester tester, double width, double height) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void _useTallViewport(WidgetTester tester) => _useViewport(tester, 1400, 1200);

/// 打开浮层，并把它 pop 出来的 Future 交回给测试。
///
/// searchListenable 就是 [snapshot] 本身：测试给 snapshot.value 赋新快照，
/// 浮层就当作「又有站点返回了」重建一次。
Future<Future<List<SwapRow>?>> _openSheet(
  WidgetTester tester, {
  ValueNotifier<MultiSiteSearchOutcome?>? snapshot,
  required Future<List<VodPlayLine>> Function(SwapCandidate candidate) onProbe,
  SourceSwapProbe? onProbeResult,
  SourceSwapBrowseFolder? onBrowseFolder,
  SourceSwapSearch? onSearch,
  List<String>? calls,
  List<SearchSiteOption>? siteOptions,
  List<String>? initialSiteKeys,
  Future<void> Function(List<String> siteKeys)? onSiteSelectionConfirmed,
  String keyword = '示例剧',
  SourceStatus Function(String siteKey)? statusOf,
  // 加载态里有一个无限循环的 spinner，pumpAndSettle 永远等不到静止，
  // 需要观察加载态的用例改成显式推帧走完入场动画。
  bool settle = true,
  Brightness brightness = Brightness.dark,
  double textScale = 1,
}) async {
  final listenable = snapshot ?? ValueNotifier<MultiSiteSearchOutcome?>(null);
  late Future<List<SwapRow>?> popped;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              key: const ValueKey('open-swap-sheet'),
              onPressed: () {
                popped = showSourceSwapSheet(
                  context,
                  keyword: keyword,
                  searchListenable: listenable,
                  outcomeOf: () => listenable.value,
                  onSearch: (text, scope) {
                    calls?.add(text);
                    return onSearch == null
                        ? Future<void>.value()
                        : onSearch(text, scope);
                  },
                  onProbe: (candidate) async => onProbeResult == null
                      ? PlaybackLines(lines: await onProbe(candidate))
                      : await onProbeResult(candidate),
                  onBrowseFolder: onBrowseFolder,
                  statusOf: statusOf,
                  siteOptions: siteOptions,
                  initialSiteKeys: initialSiteKeys,
                  onSiteSelectionConfirmed: onSiteSelectionConfirmed,
                );
              },
              child: const Text('换源'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-swap-sheet')));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
  return popped;
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pump();
}

bool _checked(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey(key));
  if (key.startsWith('search-site-check-')) {
    return tester.widget<CheckboxListTile>(finder).value ?? false;
  }
  return tester.widget<Checkbox>(finder).value ?? false;
}

void main() {
  if (Platform.environment['SWAP_BULK_CAPTURE'] == '1') {
    setUpAll(() async {
      expectFontsAvailableOrSkip();
      expect(firstExisting(iconFontCandidates()), isNotNull);
      for (final family in [
        'Roboto',
        'Noto Sans CJK SC',
        'Microsoft YaHei UI',
      ]) {
        await loadFixtureFonts(cjkFamily: family);
      }
    });
    for (final brightness in Brightness.values) {
      testWidgets('capture bulk selection $brightness', (tester) async {
        _useTallViewport(tester);
        await _openSheet(
          tester,
          snapshot: _twoEntriesSnapshot(),
          brightness: brightness,
          onProbe: (_) async => [],
        );
        await _tapKey(tester, 'source-swap-select-visible');
        await tester.pumpAndSettle();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('source-swap-sheet-boundary')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              '../../.local/swap-bulk-evidence/after-${brightness.name}.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        expect(tester.takeException(), isNull);
      });
    }
  }
  if (Platform.environment['SWAP_FOLDER_CAPTURE'] == '1') {
    setUpAll(() async {
      expectFontsAvailableOrSkip();
      expect(firstExisting(iconFontCandidates()), isNotNull);
      for (final family in [
        'Roboto',
        'Noto Sans CJK SC',
        'Microsoft YaHei UI',
      ]) {
        await loadFixtureFonts(cjkFamily: family);
      }
    });
    for (final brightness in Brightness.values) {
      testWidgets('capture folder swap $brightness', (tester) async {
        _useTallViewport(tester);
        final folder = Vod(
          vodId: 'baidu-dir',
          vodName: '百度网盘',
          vodTag: 'folder',
          vodRemarks: '126条结果',
        );
        final child = Vod(
          vodId: 'baidu-item-1',
          vodName: '凡人修仙传全系列合集',
          vodRemarks: '百度',
        );
        final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            keyword: '凡人修仙传',
            entries: [
              _entry('pan', groups: const ['盘'], vods: [folder]),
              _entry(
                'site-b',
                groups: const ['影视'],
                vods: [_vod('200', name: '凡人修仙传')],
              ),
            ],
            finished: true,
          ),
        );
        await _openSheet(
          tester,
          keyword: '凡人修仙传',
          snapshot: snapshot,
          brightness: brightness,
          onProbe: (_) async => [_line('网盘线路', episodes: 4)],
          onBrowseFolder: (_, _) async => child,
        );
        await _tapKey(tester, 'source-swap-row-pan-baidu-dir');
        await tester.pumpAndSettle();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('source-swap-sheet-boundary')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              '../../.local/search-folder-evidence/swap-folder-${brightness.name}.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        expect(tester.takeException(), isNull);
      });
    }
  }
  group('SwapRow', () {
    test('episodeCount 累加所有线路的分集', () {
      final row = SwapRow(
        candidate: _candidate('a', '1'),
        stage: SwapStage.ready,
        lines: [_line('A', episodes: 3), _line('B', episodes: 2)],
      );
      expect(row.episodeCount, 5);
      expect(row.ready, isTrue);
    });

    test('ready 要求解析完成且确实有线路', () {
      expect(SwapRow(candidate: _candidate('a', '1')).ready, isFalse);
      expect(
        SwapRow(candidate: _candidate('a', '1'), stage: SwapStage.ready).ready,
        isFalse,
      );
      expect(
        SwapRow(
          candidate: _candidate('a', '1'),
          stage: SwapStage.ready,
          lines: [_line('A')],
        ).ready,
        isTrue,
      );
      expect(
        SwapRow(
          candidate: _candidate('a', '1'),
          stage: SwapStage.failed,
          lines: [_line('A')],
        ).ready,
        isFalse,
      );
    });

    test('copyWith 只改传入字段', () {
      final row = SwapRow(
        candidate: _candidate('a', '1'),
        stage: SwapStage.probing,
        lines: [_line('A')],
        error: '旧错误',
        selected: true,
      );
      final patched = row.copyWith(stage: SwapStage.ready);
      expect(patched.stage, SwapStage.ready);
      expect(patched.lines, row.lines);
      expect(patched.error, '旧错误');
      expect(patched.selected, isTrue);
      expect(patched.candidate, same(row.candidate));
    });
  });

  group('showSourceSwapSheet', () {
    const sites = [
      SearchSiteOption(siteKey: 'site-a', name: '甲站'),
      SearchSiteOption(siteKey: 'site-b', name: '乙站'),
      SearchSiteOption(
        siteKey: 'disabled',
        name: '停用站',
        enabled: false,
        disabledReason: '不可搜索',
      ),
    ];

    testWidgets('配置站点后打开不搜索，应用新范围后立即搜索并隐藏旧快照', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      final snapshot = _twoEntriesSnapshot();
      await _openSheet(
        tester,
        snapshot: snapshot,
        siteOptions: sites,
        onProbe: (_) async => [],
        calls: calls,
      );
      expect(calls, isEmpty);
      expect(find.text('搜索站点 · 2 / 2'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsNothing,
      );
      snapshot.value = _outcome(
        entries: [
          _entry('site-a', vods: [_vod('100')]),
        ],
        finished: true,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsNothing,
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-check-site-a');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();
      expect(calls, ['示例剧']);
      expect(find.text('搜索站点 · 1 / 2'), findsOneWidget);
    });

    testWidgets('应用站点范围后立即触发搜索', (tester) async {
      _useTallViewport(tester);
      final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(null);
      final events = <String>[];
      final submitted = <(String, SearchSiteScope)>[];
      await _openSheet(
        tester,
        snapshot: snapshot,
        siteOptions: sites,
        initialSiteKeys: const ['site-a'],
        onProbe: (_) async => [],
        onSearch: (keyword, scope) async {
          events.add('search');
          submitted.add((keyword, scope));
          snapshot.value = _outcome(
            entries: [],
            finished: true,
            keyword: keyword,
          );
        },
        onSiteSelectionConfirmed: (_) async => events.add('saved'),
      );
      final compactHeight = tester
          .getSize(find.byKey(const ValueKey('source-swap-sheet-boundary')))
          .height;

      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-clear');
      await _tapKey(tester, 'search-site-check-site-b');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();

      expect(events, ['saved', 'search']);
      expect(submitted, hasLength(1));
      expect(submitted.single.$1, '示例剧');
      expect(submitted.single.$2.siteKeys, {'site-b'});
      expect(
        find.byKey(const ValueKey('source-swap-search-progress')),
        findsNothing,
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey('source-swap-sheet-boundary')))
            .height,
        greaterThan(compactHeight),
      );
    });

    testWidgets('尚未搜索时换源浮层采用紧凑高度', (tester) async {
      _useTallViewport(tester);
      await _openSheet(tester, siteOptions: sites, onProbe: (_) async => []);

      final height = tester
          .getSize(find.byKey(const ValueKey('source-swap-sheet-boundary')))
          .height;
      expect(height, lessThan(500));
    });

    testWidgets('确认的站点勾选在关闭后恢复，并与当前可搜索站点取交集', (tester) async {
      _useTallViewport(tester);
      var remembered = <String>[];
      final selected = <List<String>>[];
      final calls = <String>[];
      const availableSites = [
        SearchSiteOption(siteKey: 'site-a', name: '甲站'),
        SearchSiteOption(siteKey: 'site-b', name: '乙站'),
        SearchSiteOption(siteKey: 'site-c', name: '丙站'),
        SearchSiteOption(siteKey: 'disabled', name: '停用站', enabled: false),
      ];

      final closed = await _openSheet(
        tester,
        siteOptions: availableSites,
        onProbe: (_) async => [],
        calls: calls,
        onSiteSelectionConfirmed: (keys) async {
          remembered = keys;
          selected.add(keys);
        },
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-clear');
      await _tapKey(tester, 'search-site-check-site-b');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();

      expect(remembered, ['site-b']);
      expect(selected, hasLength(1));
      expect(calls, ['示例剧']);
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
      await closed;

      await _openSheet(
        tester,
        siteOptions: availableSites,
        initialSiteKeys: [...remembered, 'removed-site'],
        onProbe: (_) async => [],
        calls: calls,
      );
      expect(find.text('搜索站点 · 1 / 3'), findsOneWidget);
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      expect(_checked(tester, 'search-site-check-site-a'), isFalse);
      expect(_checked(tester, 'search-site-check-site-b'), isTrue);
      expect(_checked(tester, 'search-site-check-site-c'), isFalse);
      expect(_checked(tester, 'search-site-check-disabled'), isFalse);
      expect(calls, ['示例剧']);
    });

    testWidgets('取消站点选择不写偏好且下次仍是取消前范围', (tester) async {
      _useTallViewport(tester);
      final saved = <String>['site-b'];
      var saves = 0;
      await _openSheet(
        tester,
        siteOptions: sites,
        initialSiteKeys: saved,
        onProbe: (_) async => [],
        onSiteSelectionConfirmed: (keys) async {
          saved
            ..clear()
            ..addAll(keys);
          saves++;
        },
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-check-site-a');
      await _tapKey(tester, 'search-site-cancel');
      await tester.pumpAndSettle();
      expect(saves, 0);
      expect(saved, ['site-b']);

      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      expect(_checked(tester, 'search-site-check-site-a'), isFalse);
      expect(_checked(tester, 'search-site-check-site-b'), isTrue);
      await _tapKey(tester, 'search-site-cancel');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
    });

    testWidgets('恢复的显式空勾选保持为空并禁用搜索', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      await _openSheet(
        tester,
        siteOptions: sites,
        initialSiteKeys: const [],
        onProbe: (_) async => [],
        calls: calls,
      );

      expect(find.text('搜索站点 · 0 / 2'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('source-swap-search')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('source-swap-query')));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(calls, isEmpty);
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
    });

    testWidgets('应用、搜索按钮和 Enter 精确传递所选站点，同关键词可以再次提交', (tester) async {
      _useTallViewport(tester);
      final submitted = <(String, SearchSiteScope)>[];
      final snapshot = _twoEntriesSnapshot();
      await _openSheet(
        tester,
        snapshot: snapshot,
        siteOptions: sites,
        onProbe: (_) async => [],
        onSearch: (keyword, scope) async {
          submitted.add((keyword, scope));
          snapshot.value = _outcome(entries: [], finished: true);
        },
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-check-site-a');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-search');
      await tester.pumpAndSettle();
      expect(submitted.length, 2);
      expect(submitted[0].$1, '示例剧');
      expect(submitted[0].$2.siteKeys, {'site-b'});
      expect(submitted[1].$2.siteKeys, {'site-b'});
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-clear');
      await _tapKey(tester, 'search-site-check-site-a');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();
      expect(submitted.length, 3);
      expect(submitted[2].$2.siteKeys, {'site-a'});
      await tester.tap(find.byKey(const ValueKey('source-swap-query')));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(submitted.length, 4);
      expect(submitted[3].$1, '示例剧');
      expect(submitted[3].$2.siteKeys, {'site-a'});
      expect(submitted[0].$2.siteKeys, {'site-b'});
    });

    testWidgets('清空配置勾选禁用搜索和 Enter，取消选择保留原范围', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        siteOptions: sites,
        onProbe: (_) async => [],
        calls: calls,
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-clear');
      await _tapKey(tester, 'search-site-cancel');
      await tester.pumpAndSettle();
      expect(find.text('搜索站点 · 2 / 2'), findsOneWidget);
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-clear');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('source-swap-search')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('source-swap-query')));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(calls, isEmpty);
    });

    testWidgets('显式空配置不允许搜索，未配置入口提交 unrestricted scope', (tester) async {
      _useTallViewport(tester);
      final scopes = <SearchSiteScope>[];
      await _openSheet(
        tester,
        siteOptions: const [],
        onProbe: (_) async => [],
        onSearch: (_, scope) async => scopes.add(scope),
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('source-swap-search')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('source-swap-query')));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      expect(scopes, isEmpty);
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
      await _openSheet(
        tester,
        onProbe: (_) async => [],
        onSearch: (_, scope) async => scopes.add(scope),
      );
      await _tapKey(tester, 'source-swap-search');
      expect(scopes.single.siteKeys, isNull);
    });

    testWidgets('站点选择器支持筛选、全选和禁用语义，矮窗口操作可达', (tester) async {
      _useViewport(tester, 700, 340);
      await _openSheet(tester, siteOptions: sites, onProbe: (_) async => []);
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();

      await tester.enterText(
        find.byKey(const ValueKey('search-site-filter')),
        '甲',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('search-site-check-site-b')),
        findsNothing,
      );
      await _tapKey(tester, 'search-site-clear');
      await _tapKey(tester, 'search-site-all');
      await tester.enterText(
        find.byKey(const ValueKey('search-site-filter')),
        '',
      );
      await tester.pump();
      expect(
        tester.getSemantics(
          find.byKey(const ValueKey('search-site-check-site-a')),
        ),
        matchesSemantics(
          label: '甲站',
          hasCheckedState: true,
          isChecked: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasSelectedState: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      semantics.dispose();
      await tester.enterText(
        find.byKey(const ValueKey('search-site-filter')),
        '停用站',
      );
      await tester.pump();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('search-site-check-disabled')),
            )
            .onChanged,
        isNull,
      );
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();
      expect(find.text('搜索站点 · 2 / 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('分组、站名筛选与勾选组合为实际搜索范围', (tester) async {
      _useViewport(tester, 700, 340);
      final scopes = <SearchSiteScope>[];
      await _openSheet(
        tester,
        siteOptions: const [
          SearchSiteOption(siteKey: 'disk-a', name: '甲站', groups: ['盘']),
          SearchSiteOption(siteKey: 'disk-b', name: '乙站', groups: ['盘', '采']),
          SearchSiteOption(siteKey: 'api-c', name: '丙站', groups: ['采']),
          SearchSiteOption(siteKey: 'plain', name: '无标签站'),
          SearchSiteOption(
            siteKey: 'disabled',
            name: '停用站',
            groups: ['盘'],
            enabled: false,
          ),
        ],
        onProbe: (_) async => [],
        onSearch: (_, scope) async => scopes.add(scope),
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();

      Future<void> chooseGroup(String key) async {
        await _tapKey(tester, 'search-site-group');
        await tester.pumpAndSettle();
        await _tapKey(tester, key);
        await tester.pumpAndSettle();
      }

      await chooseGroup('search-site-group-盘');
      expect(
        find.byKey(const ValueKey('search-site-check-api-c')),
        findsNothing,
      );
      await _tapKey(tester, 'search-site-clear');
      await chooseGroup('search-site-group-采');
      expect(
        find.text('已选 1 / 2'),
        findsOneWidget,
        reason: '清空本组不应清空其它分组的独立站点',
      );
      await chooseGroup('search-site-group-盘');
      await _tapKey(tester, 'search-site-all');
      await tester.enterText(
        find.byKey(const ValueKey('search-site-filter')),
        '乙',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('search-site-check-disk-a')),
        findsNothing,
      );
      final diskB = find.byKey(const ValueKey('search-site-check-disk-b'));
      final list = find.descendant(
        of: find.byKey(const ValueKey('search-site-list')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      await tester.scrollUntilVisible(
        diskB.hitTestable(),
        40,
        scrollable: list,
      );
      await _tapKey(tester, 'search-site-check-disk-b');
      await _tapKey(tester, 'search-site-apply');
      await tester.pumpAndSettle();
      expect(scopes, hasLength(1));
      expect(scopes.single.siteKeys, {'disk-a'});
      expect(scopes.single.group, '盘');
      expect(tester.takeException(), isNull);
    });

    testWidgets('站点 Apply 立即重搜并清除旧的选中行状态', (tester) async {
      _useTallViewport(tester);
      final snapshot = _twoEntriesSnapshot();
      final retry = Completer<void>();
      var searches = 0;
      await _openSheet(
        tester,
        snapshot: snapshot,
        siteOptions: sites,
        onProbe: (_) async => [_line('线路', episodes: 4)],
        onSearch: (_, scope) {
          searches++;
          if (searches == 1) {
            snapshot.value = _outcome(
              entries: [
                _entry('site-a', vods: [_vod('100')]),
              ],
              finished: true,
            );
            return Future<void>.value();
          }
          return retry.future;
        },
      );
      await _tapKey(tester, 'source-swap-search');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(find.text('4 集'), findsOneWidget);
      expect(find.text('并入 1 条线路'), findsOneWidget);

      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'search-site-apply');
      await tester.pump();
      expect(searches, 2);
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsNothing,
      );
      expect(find.text('4 集'), findsNothing);
      expect(find.text('并入 1 条线路'), findsNothing);
      expect(find.byType(LoadingBlock), findsOneWidget);
      snapshot.value = _outcome(
        entries: [
          _entry('site-b', vods: [_vod('200')]),
        ],
        finished: true,
      );
      retry.complete();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsOneWidget,
      );
    });

    testWidgets('发布未完成批次后抛错停止进度并提供重试', (tester) async {
      _useTallViewport(tester);
      final snapshot = _twoEntriesSnapshot();
      var searches = 0;
      await _openSheet(
        tester,
        snapshot: snapshot,
        siteOptions: sites,
        onProbe: (_) async => [],
        onSearch: (_, _) async {
          searches++;
          snapshot.value = _outcome(
            entries: [
              _entry('site-a', vods: [_vod('100')]),
            ],
            finished: false,
          );
          snapshot.notifyListeners();
          throw StateError('batch failed after partial snapshot');
        },
      );
      await _tapKey(tester, 'source-swap-search');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-search-error')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-search-progress')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('source-swap-search-progress-bar')),
        findsNothing,
      );
      expect(find.text('搜索未完成，以下为已返回的结果'), findsOneWidget);
      await _tapKey(tester, 'source-swap-search-retry');
      await tester.pumpAndSettle();
      expect(searches, 2);
      expect(
        find.byKey(const ValueKey('source-swap-search-error')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-search-progress')),
        findsNothing,
      );
    });

    testWidgets('整批搜索抛错停止加载并给出可重试状态', (tester) async {
      _useTallViewport(tester);
      var searches = 0;
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        siteOptions: sites,
        onProbe: (_) async => [],
        onSearch: (_, _) async {
          searches++;
          throw StateError('batch failure');
        },
      );
      await _tapKey(tester, 'source-swap-search');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-search-error')),
        findsOneWidget,
      );
      expect(find.byType(LoadingBlock), findsNothing);
      final retry = find.byKey(const ValueKey('source-swap-search-retry'));
      expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(searches, 2);
      expect(
        find.byKey(const ValueKey('source-swap-search-error')),
        findsOneWidget,
      );
    });

    testWidgets('有配置时显式搜索的增量快照保留勾选与解析状态', (tester) async {
      _useTallViewport(tester);
      final snapshot = _twoEntriesSnapshot();
      var searches = 0;
      await _openSheet(
        tester,
        snapshot: snapshot,
        siteOptions: sites,
        onProbe: (_) async => [_line('线路', episodes: 4)],
        onSearch: (_, scope) async {
          searches++;
          snapshot.value = _outcome(
            entries: [
              _entry('site-a', vods: [_vod('100')]),
            ],
            finished: true,
          );
        },
      );
      await _tapKey(tester, 'source-swap-search');
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      final active = snapshot.value!;
      active.update([
        _entry('site-a', vods: [_vod('100')]),
        _entry('site-b', vods: [_vod('200')]),
      ]);
      snapshot.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('4 集'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-a-100'), isTrue);
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsOneWidget,
      );
      expect(searches, 1);
    });

    testWidgets('站点勾选支持 Space，Esc 取消不改变搜索范围', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      await _openSheet(
        tester,
        siteOptions: sites,
        onProbe: (_) async => [],
        calls: calls,
      );
      await _tapKey(tester, 'source-swap-sites');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('search-site-check-site-a')),
            )
            .value,
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-site-selector')), findsNothing);
      expect(find.text('搜索站点 · 2 / 2'), findsOneWidget);
      expect(calls, isEmpty);
    });

    testWidgets('sheet edges are unpainted with a selected source', (
      tester,
    ) async {
      _useViewport(tester, 1024, 640);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => [_line('线路')],
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source-swap-commit')), findsOneWidget);
      final sheet = find.byKey(const ValueKey('source-swap-sheet'));
      final lines = find.descendant(
        of: sheet,
        matching: find.byWidgetPredicate((widget) {
          if (widget is! Container || widget.constraints?.maxHeight != 1) {
            return false;
          }
          return widget.color != null && widget.color != Colors.transparent;
        }),
      );
      expect(lines, findsNothing);
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
      expect(await popped, isNull);
    });

    testWidgets('打开浮层不搜索，等待用户主动提交', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      // 永不完成的 onSearch：浮层不能因为「搜索没回来」就卡住不显示。
      final pending = Completer<void>();
      await _openSheet(
        tester,
        onProbe: (candidate) async => [_line('线路')],
        onSearch: (keyword, scope) => pending.future,
        calls: calls,
        settle: false,
      );

      expect(calls, isEmpty);
      expect(find.byType(LoadingBlock), findsNothing);
      expect(find.byKey(const ValueKey('source-swap-empty')), findsNothing);
    });

    testWidgets('宽度自适应窗口（1120 封顶，不再被 640 夹住）', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      final size = tester.getSize(
        find.byKey(const ValueKey('source-swap-sheet')),
      );
      // min(1400 - 32 * 2, 1120) = 1120：旧实现被 Material 的 640 上限夹住。
      expect(size.width, 1120);
      expect(size.height, 820);
    });

    testWidgets('窄窗口按可用宽度收窄', (tester) async {
      _useViewport(tester, 700, 1000);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      final size = tester.getSize(
        find.byKey(const ValueKey('source-swap-sheet')),
      );
      expect(size.width, 700 - AppSpace.xxl * 2);
    });

    testWidgets('高度取 min(可用高度 * 0.86, 820)', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      final size = tester.getSize(
        find.byKey(const ValueKey('source-swap-sheet')),
      );
      // 1200 * 0.86 = 1032，被 820 夹住。
      expect(size.height, 820);
    });

    testWidgets('不填实底（玻璃本体）、顶圆角 14、顶部保留 1px 间距', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );

      final sheet = find.byKey(const ValueKey('source-swap-sheet'));
      final container = tester.widget<Container>(sheet);
      final decoration = container.decoration! as BoxDecoration;
      // 暗色也是玻璃（ink-1）：本体不填实底 —— 实底会把玻璃盖住。
      expect(decoration.color, isNull);
      expect(
        find.ancestor(of: sheet, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      expect(
        decoration.borderRadius,
        const BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
      );

      final column = tester.widget<Column>(
        find.descendant(of: sheet, matching: find.byType(Column)).first,
      );
      expect(tester.getSize(find.byWidget(column.children.first)).height, 1);
    });

    testWidgets('矮窗口按 0.86 缩放', (tester) async {
      _useViewport(tester, 900, 500);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      final size = tester.getSize(
        find.byKey(const ValueKey('source-swap-sheet')),
      );
      expect(size.height, closeTo(500 * 0.86, 0.01));
    });

    testWidgets('流式到达：先 A 后 A+B，已勾选的 A 不被冲掉', (tester) async {
      _useTallViewport(tester);
      final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(
        _outcome(
          entries: <SiteSearchEntry>[
            _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
          ],
        ),
      );
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (candidate) async => [_line('线路')],
        settle: false,
      );

      // 只有 A 到货：A 的行立刻可见，且没有遮罩挡住它。
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsNothing,
      );
      expect(find.byType(LoadingBlock), findsNothing);
      // 进行中显示站点完成进度，且不是遮罩。
      expect(
        find.byKey(const ValueKey('source-swap-search-progress')),
        findsOneWidget,
      );
      expect(find.text('正在搜索 · 已返回 1 个站点'), findsOneWidget);

      // 用户先把 A 勾上。
      await _tapKey(tester, 'source-swap-check-site-a-100');
      expect(_checked(tester, 'source-swap-check-site-a-100'), isTrue);

      // B 到货并整体搜完。
      snapshot.value = _outcome(
        entries: <SiteSearchEntry>[
          _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
          _entry('site-b', groups: const ['剧集'], vods: [_vod('200')]),
        ],
        finished: true,
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsOneWidget,
      );
      // 关键：A 的状态按 (siteKey, vodId) 复用了，没有被新快照重置。
      expect(_checked(tester, 'source-swap-check-site-a-100'), isTrue);
      expect(
        find.byKey(const ValueKey('source-swap-search-progress')),
        findsNothing,
      );
    });

    testWidgets('流式到达：已解析好的行也保持 ready', (tester) async {
      _useTallViewport(tester);
      final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(
        _outcome(
          entries: <SiteSearchEntry>[
            _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
          ],
          finished: true,
        ),
      );
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (candidate) async => [_line('线路', episodes: 4)],
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(find.text('4 集'), findsOneWidget);

      // 第二个站点到货后，A 的解析结果与勾选都还在。
      snapshot.value = _outcome(
        entries: <SiteSearchEntry>[
          _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
          _entry('site-b', groups: const ['剧集'], vods: [_vod('200')]),
        ],
        finished: true,
      );
      await tester.pump();
      expect(find.text('4 集'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-a-100'), isTrue);
      expect(find.text('并入 1 条线路'), findsOneWidget);
    });

    testWidgets('点分组 chip 只做本地筛选，绝不重新搜索', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
        calls: calls,
      );
      expect(calls, isEmpty);

      await _tapKey(tester, 'source-swap-group-电影');
      await tester.pumpAndSettle();
      // 这次修复的核心证据：切换分组一次请求都不该发。
      expect(calls, isEmpty);
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsNothing,
      );

      await _tapKey(tester, 'source-swap-group-all');
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsOneWidget,
      );
    });

    testWidgets('分组 chip 从结果里派生，不是外部传入的全集', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: <SiteSearchEntry>[
              _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
            ],
            finished: true,
          ),
        ),
        onProbe: (candidate) async => [_line('线路')],
      );

      expect(
        find.byKey(const ValueKey('source-swap-group-all')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-group-电影')),
        findsOneWidget,
      );
      // 结果里没有剧集 → 不该凭空出现一个空分区。
      expect(find.byKey(const ValueKey('source-swap-group-剧集')), findsNothing);
    });

    testWidgets('分组筛选后没有行 → 空态区分「这个分组没有结果」', (tester) async {
      _useTallViewport(tester);
      final snapshot = _twoEntriesSnapshot();
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (candidate) async => [_line('线路')],
      );
      await _tapKey(tester, 'source-swap-group-电影');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source-swap-empty')), findsNothing);

      // 新一批结果里电影分组消失了，但用户选中的分组还留着 → 明确的空态，
      // 而不是静默显示一个空列表。
      snapshot.value = _outcome(
        entries: <SiteSearchEntry>[
          _entry('site-b', groups: const ['剧集'], vods: [_vod('200')]),
        ],
        finished: true,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('source-swap-empty')), findsOneWidget);
      expect(find.text('这个分组没有结果'), findsOneWidget);
    });

    testWidgets('搜完 0 条显示空态', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(entries: const <SiteSearchEntry>[], finished: true),
        ),
        onProbe: (candidate) async => [_line('线路')],
      );
      expect(find.byKey(const ValueKey('source-swap-empty')), findsOneWidget);
      expect(find.text('没有找到其它来源'), findsOneWidget);
    });

    testWidgets('失败站点如实计数，不静默丢弃', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: <SiteSearchEntry>[
              _entry('site-a', groups: const ['电影'], vods: [_vod('100')]),
              _entry('site-b', error: AppError(AppErrorKind.siteHttp, '连接超时')),
              _entry('site-c', error: AppError(AppErrorKind.siteHttp, '证书无效')),
              _entry('site-d', groups: const ['剧集']),
            ],
            finished: true,
          ),
        ),
        onProbe: (candidate) async => [_line('线路')],
      );

      expect(
        find.byKey(const ValueKey('source-swap-search-failures')),
        findsOneWidget,
      );
      // site-b / site-c 是真失败；site-d 成功但 0 条，不算失败。
      expect(find.text('另有 2 个站点搜索失败'), findsOneWidget);
    });

    testWidgets('全站失败时仍然显示失败计数而不是「没有找到」', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: <SiteSearchEntry>[
              _entry('site-a', error: AppError(AppErrorKind.siteHttp, '连接超时')),
            ],
            finished: true,
          ),
        ),
        onProbe: (candidate) async => [_line('线路')],
      );
      expect(find.text('另有 1 个站点搜索失败'), findsOneWidget);
      expect(find.byKey(const ValueKey('source-swap-empty')), findsOneWidget);
    });

    testWidgets('候选行显示标准海报卡，url 取自候选 vodPic', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: <SiteSearchEntry>[
              _entry(
                'site-a',
                groups: const ['电影'],
                vods: [
                  _vod('100', pic: ' https://img.test/a.jpg '),
                  _vod('101', pic: ''),
                ],
              ),
            ],
            finished: true,
          ),
        ),
        onProbe: (candidate) async => [_line('线路')],
      );

      final poster = find.byKey(
        const ValueKey('source-swap-poster-site-a-100'),
      );
      expect(poster, findsOneWidget);
      final image = tester.widget<PosterImage>(
        find.descendant(of: poster, matching: find.byType(PosterImage)),
      );
      // 候选里带着首尾空格也算同一张图，但要 trim 过再交给 PosterImage。
      expect(image.url, 'https://img.test/a.jpg');
      // 与搜索页结果区同一张标准卡：140×190 竖版海报。
      expect(image.width, 140);
      expect(image.height, 190);
      final box = tester.getSize(poster);
      expect(box.width, 140);
      expect(box.height, 190);
      expect(box.width / box.height, closeTo(140 / 190, 0.001));

      // 没有海报的候选画占位，不拼一个空字符串 URL。
      final placeholder = tester.widget<PosterImage>(
        find.descendant(
          of: find.byKey(const ValueKey('source-swap-poster-site-a-101')),
          matching: find.byType(PosterImage),
        ),
      );
      expect(placeholder.url, isNull);
    });

    testWidgets('搜索中显示完成站点数与线性进度', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: [
              _entry('site-a', vods: [_vod('100')]),
              _entry('site-b', error: AppError(AppErrorKind.siteHttp, '连接超时')),
            ],
            finished: false,
            totalSites: 10,
          ),
        ),
        onProbe: (_) async => [_line('线路')],
        settle: false,
      );
      expect(
        find.byKey(const ValueKey('source-swap-search-progress')),
        findsOneWidget,
      );
      expect(find.textContaining('已完成 2 / 10 个站点'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('source-swap-search-progress-bar')),
      );
      expect(bar.value, closeTo(0.2, 0.001));
    });

    testWidgets('批量解析期间显示已完成数量与进度', (tester) async {
      _useTallViewport(tester);
      final gates = <String, Completer<List<VodPlayLine>>>{
        'site-a': Completer<List<VodPlayLine>>(),
        'site-b': Completer<List<VodPlayLine>>(),
      };
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) => gates[candidate.siteKey]!.future,
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pump();
      expect(find.text('正在解析 0/2'), findsOneWidget);

      gates['site-a']!.complete([_line('A 线路')]);
      await tester.pump();
      await tester.pump();
      expect(find.text('正在解析 1/2'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('source-swap-probe-progress')),
      );
      expect(bar.value, closeTo(0.5, 0.001));

      gates['site-b']!.complete([_line('B 线路')]);
      await tester.pumpAndSettle();
      expect(find.text('并入 2 条线路'), findsOneWidget);
    });

    testWidgets('分组很多时相似度控件仍独立成行且不被挤出可视区', (tester) async {
      _useViewport(tester, 1000, 700);
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: [
              for (var index = 0; index < 30; index += 1)
                _entry(
                  'site-$index',
                  groups: ['分组$index'],
                  vods: [_vod('id-$index')],
                ),
            ],
            finished: true,
          ),
        ),
        onProbe: (_) async => [_line('线路')],
      );
      final groups = find.byKey(const ValueKey('source-swap-filter-groups'));
      final similarity = find.byKey(
        const ValueKey('source-swap-filter-similarity'),
      );
      expect(groups, findsOneWidget);
      expect(similarity, findsOneWidget);
      expect(
        tester.getSize(groups).height,
        lessThanOrEqualTo(96.1),
        reason: '分组区必须有高度上限，不能无限向上挤占相似度与结果区',
      );
      expect(
        tester.getTopLeft(similarity).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(groups).dy),
        reason: '相似度筛选必须单独占行，排在全部分组之后',
      );
      expect(
        find
            .byKey(const ValueKey('source-swap-similarity-custom'))
            .hitTestable(),
        findsOneWidget,
        reason: '分组很多时「自定义…」仍然必须可点',
      );
    });

    testWidgets('勾选后才出现动作条，文案带条数', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      expect(find.byKey(const ValueKey('source-swap-commit')), findsNothing);

      await _tapKey(tester, 'source-swap-check-site-a-100');
      expect(find.text('已选 1 条候选'), findsOneWidget);
      expect(find.text('解析所选 · 1 条'), findsOneWidget);

      await _tapKey(tester, 'source-swap-check-site-a-100');
      expect(find.text('已选 1 条候选'), findsNothing);
    });

    testWidgets('解析期间行内显示「解析中…」', (tester) async {
      _useTallViewport(tester);
      final gate = Completer<List<VodPlayLine>>();
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) => gate.future,
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      expect(find.text('解析中…'), findsOneWidget);

      gate.complete([_line('线路')]);
      await tester.pumpAndSettle();
      expect(find.text('解析中…'), findsNothing);
      expect(find.text('1 集'), findsOneWidget);
    });

    testWidgets('解析返回空线路按失败处理，不冒充 ready', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => const <VodPlayLine>[],
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();

      expect(find.text('无分集'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-a-100')),
        findsOneWidget,
      );
      // 还没 ready，所以按钮不能变成「并入」。
      expect(find.text('重试失败 · 1 个'), findsOneWidget);
    });

    testWidgets('全流程：一条成功一条失败 → 重试失败行 → 并入，返回行集正确', (tester) async {
      _useTallViewport(tester);
      var siteBFails = true;
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async {
          if (candidate.siteKey == 'site-b' && siteBFails) {
            throw AppError(AppErrorKind.siteHttp, '目标站返回 500');
          }
          return [
            _line(
              '${candidate.siteKey} 线路',
              episodes: candidate.siteKey == 'site-a' ? 2 : 3,
            ),
          ];
        },
      );

      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();

      // 网络失败与真实无分集分开呈现，不能把请求错误说成内容为空。
      expect(find.text('2 集'), findsOneWidget);
      expect(find.text('解析失败'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-b-200')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-a-100')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('source-swap-partial-dialog')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-partial-cancel');
      await tester.pumpAndSettle();
      expect(find.text('并入可用 · 1 条线路'), findsOneWidget);

      // 失败原因进 tooltip（AppError 取 userMessage）。
      final tooltips = tester
          .widgetList<Tooltip>(find.byType(Tooltip))
          .map((tooltip) => tooltip.message ?? '')
          .toList();
      expect(tooltips.any((message) => message.contains('目标站返回 500')), isTrue);

      // 单行重试：只重跑失败那一行。
      siteBFails = false;
      await _tapKey(tester, 'source-swap-retry-site-b-200');
      await tester.pumpAndSettle();
      expect(find.text('无分集'), findsNothing);
      expect(find.text('3 集'), findsOneWidget);
      expect(find.text('并入 2 条线路'), findsOneWidget);

      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();

      final rows = await popped;
      expect(rows, isNotNull);
      expect(rows!.length, 2);
      expect(rows.every((row) => row.ready), isTrue);
      expect(rows.every((row) => row.selected), isTrue);
      expect(
        rows
            .map((row) => '${row.candidate.siteKey}-${row.candidate.vodId}')
            .toSet(),
        <String>{'site-a-100', 'site-b-200'},
      );
      expect(rows.map((row) => row.candidate.vodName).toSet(), <String>{'示例剧'});
      // 线路 flag 原样交回，调用方才能用它做外部线路的 key。
      expect(
        rows.expand((row) => row.lines).map((line) => line.flag).toSet(),
        <String>{'site-a 线路', 'site-b 线路'},
      );
      // 浮层已关闭，且没有留下未解析的行。
      expect(find.byKey(const ValueKey('source-swap-sheet')), findsNothing);
    });

    testWidgets('文件夹结果在默认相似度下可见、不被全选误勾，浏览选中的子项跨刷新保活并可并线', (tester) async {
      _useTallViewport(tester);
      final folder = Vod(
        vodId: 'baidu-dir',
        vodName: '百度网盘',
        vodTag: 'folder',
        vodRemarks: '126条结果',
      );
      final child = Vod(
        vodId: 'baidu-item-1',
        vodName: '凡人修仙传全系列合集',
        vodRemarks: '百度',
      );
      final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(
        _outcome(
          keyword: '凡人修仙传',
          entries: [
            _entry('pan', vods: [folder]),
          ],
          finished: false,
        ),
      );
      final browsed = <(String, String)>[];
      final popped = await _openSheet(
        tester,
        keyword: '凡人修仙传',
        snapshot: snapshot,
        onProbe: (candidate) async => [_line('网盘线路', episodes: 4)],
        settle: false,
        onBrowseFolder: (siteKey, target) async {
          browsed.add((siteKey, target.vodId));
          return child;
        },
      );
      // 名称与查询词无关的目录项在默认相似度(30%)下仍可见，且无勾选框。
      expect(find.text('百度网盘'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-swap-check-pan-baidu-dir')),
        findsNothing,
      );
      // 只有目录项时不显示全选动作。
      expect(
        find.byKey(const ValueKey('source-swap-select-visible')),
        findsNothing,
      );
      // 点击目录触发浏览，返回的子条目自动登记并勾选。
      await _tapKey(tester, 'source-swap-row-pan-baidu-dir');
      await tester.pump();
      expect(browsed, [('pan', 'baidu-dir')]);
      expect(find.text('凡人修仙传全系列合集'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-pan-baidu-item-1'), isTrue);
      // 即使切到精确(100%)，目录里主动挑出的子项也保持可见；普通匹配项仍受约束。
      await _tapKey(tester, 'source-swap-similarity-100');
      await tester.pump();
      expect(find.text('凡人修仙传全系列合集'), findsOneWidget);
      expect(find.text('百度网盘'), findsOneWidget);
      // 流式搜索继续投递其它站点后，目录里选出的子条目仍然保留且保持勾选。
      snapshot.value = _outcome(
        keyword: '凡人修仙传',
        entries: [
          _entry('pan', vods: [folder]),
          _entry('site-b', vods: [_vod('200', name: '凡人修仙传')]),
        ],
        finished: true,
      );
      await tester.pump();
      expect(_checked(tester, 'source-swap-check-pan-baidu-item-1'), isTrue);
      // 全选当前结果只勾选可选影片，不会给目录项加选状态。
      await _tapKey(tester, 'source-swap-select-visible');
      await tester.pump();
      expect(_checked(tester, 'source-swap-check-pan-baidu-item-1'), isTrue);
      expect(_checked(tester, 'source-swap-check-site-b-200'), isTrue);
      expect(
        find.byKey(const ValueKey('source-swap-check-pan-baidu-dir')),
        findsNothing,
      );
      // 取消 site-b，只提交目录子项。
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await tester.pump();
      // 解析并并入。
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      final committed = await popped;
      expect(committed, isNotNull);
      expect(committed!.single.candidate.siteKey, 'pan');
      expect(committed.single.candidate.vodId, 'baidu-item-1');
    });

    testWidgets('同款相似度筛选可放宽并切换为完全一致，不重新搜索', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: [
              _entry(
                'site-a',
                vods: [
                  _vod('exact'),
                  _vod('extra', name: '示例剧花絮'),
                  _vod('other', name: '完全不同的作品'),
                ],
              ),
            ],
            finished: true,
          ),
        ),
        onProbe: (_) async => [_line('线路')],
        calls: calls,
      );
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-other')),
        findsNothing,
      );
      await _tapKey(tester, 'source-swap-similarity-0');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-other')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-similarity-100');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-exact')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-extra')),
        findsNothing,
      );
      expect(calls, isEmpty);
    });

    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('long source captions follow system scale $scale', (
        tester,
      ) async {
        _useViewport(tester, 640, 720);
        final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            keyword: '示例剧一个很长的标题验证字体缩放与完整文字区域',
            entries: [
              _entry(
                'site-a',
                vods: [_vod('long', name: '示例剧一个很长的标题验证字体缩放与完整文字区域')],
              ),
            ],
            finished: true,
          ),
        );
        await _openSheet(
          tester,
          snapshot: snapshot,
          keyword: '示例剧一个很长的标题验证字体缩放与完整文字区域',
          textScale: scale,
          onProbe: (_) async => [_line('线路')],
        );
        final card = find.byType(PosterCard).first;
        expect(card, findsOneWidget);
        final caption = find
            .descendant(of: card, matching: find.byType(Text))
            .first;
        expect(
          MediaQuery.textScalerOf(tester.element(caption)).scale(14),
          14 * scale,
        );
        expect(tester.getSize(card).height, greaterThanOrEqualTo(254));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('窄窗口与放大文字仍可全选并清除当前结果', (tester) async {
      _useViewport(tester, 800, 1000);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        textScale: 1.5,
        onProbe: (_) async => [],
      );
      expect(tester.takeException(), isNull);
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.text('已选 2 条候选'), findsOneWidget);
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.byKey(const ValueKey('source-swap-commit')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('批量选择不选未来到达结果，部分选择时补选当前结果', (tester) async {
      _useTallViewport(tester);
      final snapshot = _twoEntriesSnapshot();
      var probes = 0;
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (_) async {
          probes++;
          return [];
        },
      );
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.text('清除当前结果选择'), findsOneWidget);
      final previous = snapshot.value!;
      snapshot.value = MultiSiteSearchOutcome(
        runId: previous.runId,
        keyword: previous.keyword,
        results: [
          ...previous.results,
          _entry('site-c', vods: [_vod('300')]),
        ],
      )..finished = true;
      await tester.pumpAndSettle();
      expect(_checked(tester, 'source-swap-check-site-c-300'), isFalse);
      expect(find.text('已选 2 条候选'), findsOneWidget);
      expect(find.text('全选当前结果'), findsOneWidget);
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.text('已选 3 条候选'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-c-300'), isTrue);
      await _tapKey(tester, 'source-swap-select-visible');
      for (final check in tester.widgetList<Checkbox>(find.byType(Checkbox))) {
        expect(check.value, isFalse);
      }
      expect(find.byKey(const ValueKey('source-swap-commit')), findsNothing);
      expect(probes, 0);
    });

    testWidgets('无可见候选或未启用批量选择时不显示全选动作', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: ValueNotifier(
          _outcome(
            entries: [
              _entry('site-a', vods: [_vod('other', name: '完全不同的作品')]),
            ],
            finished: true,
          ),
        ),
        onProbe: (_) async => [],
      );
      expect(
        find.byKey(const ValueKey('source-swap-select-visible')),
        findsNothing,
      );
      await _tapKey(tester, 'source-swap-similarity-0');
      expect(
        find.byKey(const ValueKey('source-swap-select-visible')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: Scaffold(
            body: SearchResultView(
              outcome: _twoEntriesSnapshot().value!,
              keyPrefix: 'ordinary-search',
              itemKeyOf: (site, id) => '$site-$id',
              onTapItem: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ordinary-search-select-visible')),
        findsNothing,
      );
      expect(find.byType(PosterCard), findsNWidgets(2));
    });

    testWidgets('批量选择仅作用于当前站点分组相似度可见结果', (tester) async {
      _useTallViewport(tester);
      final probes = <String>[];
      await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: [
              _entry(
                'site-a',
                groups: const ['电影'],
                vods: [
                  _vod('a-exact'),
                  _vod('a-extra', name: '示例剧花絮'),
                ],
              ),
              _entry('site-b', groups: const ['剧集'], vods: [_vod('b-exact')]),
            ],
            finished: true,
          ),
        ),
        onProbe: (candidate) async {
          probes.add(candidate.vodId);
          return [_line('线路')];
        },
      );

      await _tapKey(tester, 'source-swap-similarity-100');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-select-visible')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.text('已选 2 条候选'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-a-a-exact'), isTrue);
      expect(_checked(tester, 'source-swap-check-site-b-b-exact'), isTrue);
      expect(probes, isEmpty);

      await _tapKey(tester, 'source-swap-site-site-a');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.text('已选 1 条候选'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-a-a-exact'), isFalse);
      expect(
        find.byKey(const ValueKey('source-swap-check-site-b-b-exact')),
        findsNothing,
      );

      await _tapKey(tester, 'source-swap-site-all');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-similarity-100');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-group-电影');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-select-visible');
      expect(find.text('已选 2 条候选'), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-a-a-exact'), isTrue);
      expect(
        find.byKey(const ValueKey('source-swap-check-site-b-b-exact')),
        findsNothing,
      );
      await _tapKey(tester, 'source-swap-group-all');
      await _tapKey(tester, 'source-swap-similarity-0');
      await tester.pumpAndSettle();
      expect(_checked(tester, 'source-swap-check-site-a-a-extra'), isFalse);
      expect(_checked(tester, 'source-swap-check-site-b-b-exact'), isTrue);
      expect(probes, isEmpty);
    });

    testWidgets('相似度隐藏已选候选后仍可解析并入', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: ValueNotifier<MultiSiteSearchOutcome?>(
          _outcome(
            entries: [
              _entry(
                'site-a',
                vods: [
                  _vod('exact'),
                  _vod('extra', name: '示例剧花絮'),
                ],
              ),
            ],
            finished: true,
          ),
        ),
        onProbe: (_) async => [_line('线路')],
      );
      await _tapKey(tester, 'source-swap-check-site-a-extra');
      await _tapKey(tester, 'source-swap-similarity-100');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-extra')),
        findsNothing,
      );
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect((await popped)!.single.candidate.vodId, 'extra');
    });

    testWidgets('分组隐藏已选候选后批量解析仍包含全部已选项', (tester) async {
      _useTallViewport(tester);
      final probed = <String>[];
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async {
          probed.add(candidate.siteKey);
          return [_line('线路')];
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-group-电影');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(probed.toSet(), {'site-a', 'site-b'});
      expect((await popped)!.length, 2);
    });

    testWidgets('部分失败集中提示原因，确认后只返回可用线路', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async {
          if (candidate.siteKey == 'site-b') {
            throw AppError(AppErrorKind.siteHttp, '目标站返回 500');
          }
          return [_line('主线路', episodes: 2), _line('备用线路')];
        },
      );
      var closed = false;
      unawaited(popped.then((_) => closed = true));
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      final dialog = find.byKey(const ValueKey('source-swap-partial-dialog'));
      expect(dialog, findsOneWidget);
      expect(find.text('等待确认…'), findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.textContaining('site-b 站')),
        findsWidgets,
      );
      expect(
        find.descendant(of: dialog, matching: find.textContaining('目标站返回 500')),
        findsWidgets,
      );
      expect(closed, isFalse);
      await _tapKey(tester, 'source-swap-partial-commit');
      await tester.pumpAndSettle();
      final rows = (await popped)!;
      expect(rows.single.candidate.siteKey, 'site-a');
      expect(rows.single.lines.length, 2);
      expect(
        rows.single.lines.every((line) => line.episodes.isNotEmpty),
        isTrue,
      );
      expect(find.byKey(const ValueKey('source-swap-sheet')), findsNothing);
    });

    testWidgets('返回检查不并入，批量重试只重新解析失败来源', (tester) async {
      _useTallViewport(tester);
      var failing = true;
      final attempts = <String, int>{};
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async {
          attempts.update(
            candidate.siteKey,
            (count) => count + 1,
            ifAbsent: () => 1,
          );
          if (candidate.siteKey == 'site-b' && failing) {
            throw AppError(AppErrorKind.siteHttp, '暂时不可用');
          }
          return [_line('线路')];
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-partial-cancel');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source-swap-sheet')), findsOneWidget);
      expect(_checked(tester, 'source-swap-check-site-a-100'), isTrue);
      expect(_checked(tester, 'source-swap-check-site-b-200'), isTrue);
      failing = false;
      await _tapKey(tester, 'source-swap-retry-failed');
      await tester.pumpAndSettle();
      expect(attempts, {'site-a': 1, 'site-b': 2});
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      final rows = (await popped)!;
      expect(rows.length, 2);
      expect(rows.every((row) => row.error == null), isTrue);
    });

    testWidgets('批量解析期间提交禁用，不会重复发起解析', (tester) async {
      _useTallViewport(tester);
      final gate = Completer<List<VodPlayLine>>();
      var attempts = 0;
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) {
          attempts++;
          return gate.future;
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('source-swap-commit')),
      );
      expect(button.onPressed, isNull);
      final bulk = tester.widget<TagChip>(
        find.byWidgetPredicate(
          (widget) =>
              widget is TagChip &&
              widget.keyValue == 'source-swap-select-visible',
        ),
      );
      expect(bulk.onTap, isNull);
      expect(attempts, 1);
      gate.complete([_line('线路')]);
      await tester.pumpAndSettle();
    });

    testWidgets('只有空分集的线路算失败，不提供并入入口', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => [VodPlayLine(flag: '空线路', episodes: const [])],
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-a-100')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-swap-partial-dialog')),
        findsNothing,
      );
      expect(find.textContaining('并入 1 条线路'), findsNothing);
    });

    testWidgets('关闭浮层后在途解析失败不会再弹确认', (tester) async {
      _useTallViewport(tester);
      final gate = Completer<List<VodPlayLine>>();
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) => candidate.siteKey == 'site-a'
            ? Future.value([_line('线路')])
            : gate.future,
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-commit');
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
      expect(await popped, isNull);
      gate.completeError(AppError(AppErrorKind.siteHttp, '连接超时'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-partial-dialog')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('并入保留解析结果中每条线路的条目路由', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => [],
        onProbeResult: (_) async => PlaybackLines(
          lines: [_line('资源线路')],
          routes: {
            '资源线路': const SwapLineRoute(
              siteKey: 'site-a',
              siteName: 'site-a 站',
              vodId: 'share:child',
            ),
          },
        ),
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect((await popped)!.single.routes['资源线路']?.vodId, 'share:child');
    });

    testWidgets('来源内部部分线路失败也确认后才并入可用部分', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => [],
        onProbeResult: (_) async => PlaybackLines(
          lines: [_line('资源线路')],
          warnings: [AppError(AppErrorKind.siteNetwork, 'UC 线路加载失败')],
        ),
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      final dialog = find.byKey(const ValueKey('source-swap-partial-dialog'));
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.textContaining('UC 线路加载失败')),
        findsWidgets,
      );
      await _tapKey(tester, 'source-swap-partial-commit');
      await tester.pumpAndSettle();
      final row = (await popped)!.single;
      expect(row.ready, isTrue);
      expect(row.lines.length, 1);
      expect(row.warnings.single.message, 'UC 线路加载失败');
    });

    testWidgets('部分失败来源重试再次失败时保留已解析的可用线路', (tester) async {
      _useTallViewport(tester);
      var attempt = 0;
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => [],
        onProbeResult: (_) async {
          attempt += 1;
          if (attempt == 1) {
            return PlaybackLines(
              lines: [_line('资源线路', episodes: 2)],
              warnings: [AppError(AppErrorKind.siteNetwork, '备用线路加载失败')],
            );
          }
          throw AppError(AppErrorKind.siteHttp, '目标站暂时不可用');
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-partial-cancel');
      await tester.pumpAndSettle();
      expect(find.text('2 集 · 部分失败'), findsOneWidget);
      await _tapKey(tester, 'source-swap-retry-failed');
      await tester.pumpAndSettle();
      expect(
        find.text('2 集 · 部分失败'),
        findsOneWidget,
        reason: '重试失败不能把上一次已经解析出的线路一起清掉',
      );
      expect(find.text('解析失败'), findsNothing);
      // 重试后仍是部分失败：确认框会再次出现，本来就该由它决定是否并入。
      expect(
        find.byKey(const ValueKey('source-swap-partial-dialog')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-partial-commit');
      await tester.pumpAndSettle();
      expect((await popped)!.single.lines.single.episodes.length, 2);
    });

    testWidgets('失败与未解析同时存在时先解析全部，而不是只重试失败', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async {
          if (candidate.siteKey == 'site-a') {
            throw AppError(AppErrorKind.siteHttp, '暂时不可用');
          }
          return [_line('线路')];
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-partial-dialog')),
        findsNothing,
      );
      expect(find.text('重试失败 · 1 个'), findsOneWidget);
      await _tapKey(tester, 'source-swap-check-site-b-200');
      expect(find.text('重试失败 · 1 个'), findsNothing);
      expect(find.text('解析所选 · 2 条'), findsOneWidget);
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-partial-dialog')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-partial-commit');
      await tester.pumpAndSettle();
      expect((await popped)!.single.candidate.siteKey, 'site-b');
    });

    testWidgets('部分失败来源重试遇到空结果仍保留已解析线路', (tester) async {
      _useTallViewport(tester);
      var attempt = 0;
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => [],
        onProbeResult: (_) async {
          attempt += 1;
          if (attempt == 1) {
            return PlaybackLines(
              lines: [_line('资源线路', episodes: 2)],
              warnings: [AppError(AppErrorKind.siteNetwork, '备用线路加载失败')],
            );
          }
          return PlaybackLines.empty;
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-partial-cancel');
      await tester.pumpAndSettle();
      await _tapKey(tester, 'source-swap-retry-failed');
      await tester.pumpAndSettle();
      expect(find.text('2 集 · 部分失败'), findsOneWidget);
      expect(find.text('无分集'), findsNothing);
      await _tapKey(tester, 'source-swap-partial-commit');
      await tester.pumpAndSettle();
      expect((await popped)!.single.lines.single.episodes.length, 2);
    });

    testWidgets('不可重试状态在流式快照到达后仍然保留', (tester) async {
      _useTallViewport(tester);
      final snapshot = ValueNotifier<MultiSiteSearchOutcome?>(
        _outcome(
          entries: [
            _entry('site-a', vods: [_vod('100')]),
          ],
          finished: true,
        ),
      );
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (_) async => throw AppError(
          AppErrorKind.siteUnsupported,
          '该结果是目录，请先进入详情选择可播放条目',
        ),
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-a-100')),
        findsNothing,
      );
      snapshot.value = _outcome(
        entries: [
          _entry('site-a', vods: [_vod('100')]),
        ],
        finished: true,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-a-100')),
        findsNothing,
      );
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('source-swap-commit')),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('可用来源与不可重试目录混合时只并入可用部分并说明原因', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async {
          if (candidate.siteKey == 'site-b') {
            throw AppError(
              AppErrorKind.siteUnsupported,
              '该结果是目录，请先进入详情选择可播放条目',
            );
          }
          return [_line('线路', episodes: 2)];
        },
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-check-site-b-200');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      final dialog = find.byKey(const ValueKey('source-swap-partial-dialog'));
      expect(dialog, findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-swap-retry-failed')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('目录类结果请进入详情选择条目'),
        ),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-partial-commit');
      await tester.pumpAndSettle();
      expect((await popped)!.single.candidate.siteKey, 'site-a');
    });

    testWidgets('不可重试的目录候选不显示重试入口也不冒充可并入', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (_) async => throw AppError(
          AppErrorKind.siteUnsupported,
          '该结果是目录，请先进入详情选择可播放条目',
        ),
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-retry-site-a-100')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('source-swap-retry-failed')),
        findsNothing,
      );
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('source-swap-commit')),
      );
      expect(button.onPressed, isNull);
      expect(find.text('无可用线路'), findsOneWidget);
    });

    testWidgets('关闭按钮 pop(null)，不返回空列表', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      await _tapKey(tester, 'source-swap-close');
      await tester.pumpAndSettle();
      expect(await popped, isNull);
    });

    testWidgets('点遮罩 pop(null)', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      // 浮层必须贴底：底边贴着视口底、高度 = min(视口 * 0.86, 820)。
      // 之前用 Center 包浮层，Center 撑满整个路由区域，浮层被竖直居中悬在
      // 屏幕中间，它的透明区域盖住了遮罩——点遮罩根本关不掉。这条断言就是
      // 那次回归的护栏。
      final rect = tester.getRect(
        find.byKey(const ValueKey('source-swap-sheet')),
      );
      expect(rect.bottom, moreOrLessEquals(1200));
      expect(rect.top, moreOrLessEquals(1200 - 820));
      // 浮层上方就是遮罩。
      await tester.tapAt(Offset(rect.center.dx, rect.top - 40));
      await tester.pumpAndSettle();
      expect(await popped, isNull);
      expect(find.byKey(const ValueKey('source-swap-sheet')), findsNothing);
    });

    testWidgets('Esc pop(null)', (tester) async {
      _useTallViewport(tester);
      final popped = await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await popped, isNull);
    });

    testWidgets('未配置站点时重复关键词批次清除同 key 的旧选择和解析状态', (tester) async {
      _useTallViewport(tester);
      final snapshot = _twoEntriesSnapshot();
      final firstSearch = Completer<void>();
      var searches = 0;
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (_) async => [_line('线路', episodes: 4)],
        onSearch: (keyword, scope) async {
          searches++;
          expect(scope.siteKeys, isNull);
          if (searches == 1) return firstSearch.future;
          if (searches == 2) {
            snapshot.value = _outcome(
              entries: [
                _entry('site-a', vods: [_vod('100', name: keyword)]),
              ],
              finished: true,
              keyword: keyword,
            );
          }
        },
      );
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsOneWidget,
      );
      await _tapKey(tester, 'source-swap-check-site-a-100');
      await _tapKey(tester, 'source-swap-commit');
      await tester.pumpAndSettle();
      expect(find.text('4 集'), findsOneWidget);
      expect(find.text('并入 1 条线路'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('source-swap-query')),
        '另一个片名',
      );
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsNothing,
      );
      expect(find.text('并入 1 条线路'), findsNothing);
      expect(find.byType(LoadingBlock), findsOneWidget);
      await _tapKey(tester, 'source-swap-search');
      firstSearch.complete();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-a-100')),
        findsOneWidget,
      );
      expect(_checked(tester, 'source-swap-check-site-a-100'), isFalse);
      expect(find.text('4 集'), findsNothing);
      expect(find.text('并入 1 条线路'), findsNothing);
      expect(searches, 2);
    });

    testWidgets('回车提交关键词，并清空分组筛选', (tester) async {
      _useTallViewport(tester);
      final calls = <String>[];
      final snapshot = _twoEntriesSnapshot();
      await _openSheet(
        tester,
        snapshot: snapshot,
        onProbe: (candidate) async => [_line('线路')],
        calls: calls,
        onSearch: (keyword, _) async {
          snapshot.value = _outcome(
            entries: [
              _entry('site-b', vods: [_vod('200', name: keyword)]),
            ],
            finished: true,
            keyword: keyword,
          );
        },
      );
      await _tapKey(tester, 'source-swap-group-电影');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsNothing,
      );

      // 用户主动改关键词回车：这一次才允许发请求。
      await tester.enterText(
        find.byKey(const ValueKey('source-swap-query')),
        '另一个片名',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(calls, <String>['另一个片名']);
      // 新关键词 = 新一批结果，旧的本地筛选被清掉（回到「全部」）。
      expect(
        find.byKey(const ValueKey('source-swap-row-site-b-200')),
        findsOneWidget,
      );
    });

    testWidgets('行尾状态点用 statusOf 的来源色', (tester) async {
      _useTallViewport(tester);
      await _openSheet(
        tester,
        snapshot: _twoEntriesSnapshot(),
        onProbe: (candidate) async => [_line('线路')],
        statusOf: (siteKey) =>
            siteKey == 'site-a' ? SourceStatus.ok : SourceStatus.failed,
      );

      final row = find.byKey(const ValueKey('source-swap-row-site-a-100'));
      final dot = tester
          .widgetList<Container>(
            find.descendant(of: row, matching: find.byType(Container)),
          )
          .firstWhere((container) {
            final constraints = container.constraints;
            return constraints != null &&
                constraints.maxWidth == 6 &&
                constraints.maxHeight == 6;
          });
      final decoration = dot.decoration! as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(2));

      final context = tester.element(row);
      expect(decoration.color, sourceStatusColor(context, SourceStatus.ok));
      expect(
        decoration.color,
        isNot(sourceStatusColor(context, SourceStatus.failed)),
      );
    });
  });
}
