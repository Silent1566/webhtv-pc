import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/startup_probe.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/poster_caption_metrics.dart';
import 'package:webhtv_pc/ui/poster_image.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';

// 只统计 historyCaptionMeasure 同步段内的缩放请求，排除真实卡片渲染。
// 用一个标题 + 一个副标题的冷测作基准，不绑定引擎每次 layout 的调用次数。
class _Scaler extends TextScaler {
  const _Scaler(this.state, {this.small = 1});
  final _HistoryState state;
  final double small;

  @override
  double scale(double fontSize) {
    state.scaleCalls++;
    return fontSize <= 11 ? fontSize * small : fontSize;
  }

  @override
  double get textScaleFactor => 1;
}

class _HistoryState extends AppState with ExternalMetaOff {
  _HistoryState(int count)
    : rows = List.generate(count, _row),
      super(
        paths: AppPaths.resolve(
          overrides: {
            for (final key in ['config', 'data', 'cache', 'state'])
              key: '${Directory.systemTemp.path}/caption-fixture/$key',
          },
        ),
        log: MemoryOnlyLogService(),
      );

  final List<PlaybackHistory> rows;
  late TextScaler scaler = _Scaler(this);
  int scaleCalls = 0;
  final samples = <int>[];
  final micros = <StartupTask, int>{};

  @override
  List<PlaybackHistory> historyLibrary({String? sourceKey}) => rows;

  @override
  List<FavoriteEntry> favorites({String? kind}) => [
    for (final row in rows)
      FavoriteEntry(
        id: row.id,
        kind: 'vod',
        siteKey: row.siteKey,
        targetId: row.vodId,
        title: row.vodName,
        subtitle: row.episodeName,
        updatedAt: row.updatedAt,
      ),
  ];

  @override
  T measureStartup<T>(StartupTask task, T Function() action) {
    final before = scaleCalls;
    final watch = const bool.fromEnvironment('WEBHTV_OFFLINE_BENCH')
        ? (Stopwatch()..start())
        : null;
    final result = super.measureStartup(task, action);
    if (watch != null) micros[task] = watch.elapsedMicroseconds;
    if (task == StartupTask.historyCaptionMeasure) {
      samples.add(scaleCalls - before);
    }
    return result;
  }
}

PlaybackHistory _row(int i, {String? title, String? subtitle}) =>
    PlaybackHistory(
      id: i + 1,
      siteKey: 'fixture',
      vodId: 'v$i',
      vodName: title ?? '作品$i',
      flag: 'test',
      episodeName: subtitle ?? '第${i + 1}集',
      episodeId: 'e$i',
      positionMs: 10000,
      durationMs: 60000,
      updatedAt: 10000 - i,
      tmdbId: i + 1,
      mediaType: 'tv',
    );

Future<void> _mount(
  WidgetTester tester,
  _HistoryState state, {
  double width = 1400,
  int page = 0,
  Locale locale = const Locale('en', 'US'),
  TextDirection direction = TextDirection.ltr,
  String? font,
  bool bold = false,
  bool favorites = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => RepaintBoundary(
        key: const ValueKey('offline-history-snapshot'),
        child: child,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Localizations.override(
            context: context,
            locale: locale,
            child: Directionality(
              textDirection: direction,
              child: MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: state.scaler, boldText: bold),
                child: Theme(
                  data: ThemeData(fontFamily: font),
                  child: SizedBox(
                    width: width,
                    child: favorites
                        ? FavoritesPage(state: state)
                        : HistoryPage(key: ValueKey(page), state: state),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<_HistoryState> _open(WidgetTester tester, int count) async {
  await tester.binding.setSurfaceSize(const Size(1400, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final state = _HistoryState(count);
  addTearDown(state.dispose);
  await _mount(tester, state);
  return state;
}

void _expectExactExtent(WidgetTester tester, _HistoryState state) {
  final grid = find.byKey(const ValueKey('history-grid'));
  final delegate =
      tester.widget<GridView>(grid).gridDelegate
          as SliverGridDelegateWithFixedCrossAxisCount;
  final poster = tester.getSize(find.byType(PosterImage).first);
  final exact = posterCaptionExtent(
    tester.element(grid),
    width: poster.width,
    minimum: 40,
    captions: state.rows.map(
      (row) => (title: row.vodName, subtitle: row.episodeName),
    ),
  );
  expect(
    delegate.mainAxisExtent,
    closeTo(poster.height + 4 + AppSpace.xs + exact, 1e-8),
  );
}

Future<void> _fontsChanged(WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/system',
    const JSONMessageCodec().encodeMessage({'type': 'fontsChange'}),
    (_) {},
  );
  await tester.pump();
}

Future<void> _capture(WidgetTester tester, String page) async {
  const stage = String.fromEnvironment('HISTORY_CAPTURE_STAGE');
  if (stage != 'before' && stage != 'after') return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('offline-history-snapshot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('../../.local/home-pagination/$page-r8-$stage.png');
      file.createSync(exclusive: true);
      file.writeAsBytesSync(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  for (final favorites in [false, true]) {
    testWidgets('网格首帧只构建可见行且可滚动到末项、回到起点：favorites=$favorites', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final state = _HistoryState(1000);
      addTearDown(state.dispose);
      await _mount(tester, state, favorites: favorites);
      final grid = find.byKey(
        ValueKey(favorites ? 'favorites-grid' : 'history-grid'),
      );
      final viewport = tester.getRect(grid);
      final cards = find.descendant(
        of: grid,
        matching: find.byType(PosterImage),
      );
      final mounted = cards.evaluate().length;
      final offscreen = List.generate(
        mounted,
        (i) => tester.getTopLeft(cards.at(i)).dy,
      ).where((y) => y >= viewport.bottom).length;
      debugPrint(
        'GRID_FIRST favorites=$favorites mounted=$mounted offscreen=$offscreen',
      );
      expect(mounted, greaterThan(0));
      final scroll = tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)).first,
          )
          .position;
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pump();
      expect(find.text('作品999'), findsOneWidget);
      scroll.jumpTo(0);
      await tester.pump();
      expect(find.text('作品0'), findsOneWidget);
      expect(offscreen, 0);
    });
  }

  testWidgets('收藏冷挂载不逐项排版，且保留全部 1000 个独立标题', (tester) async {
    final state = _HistoryState(1000);
    addTearDown(state.dispose);
    await _mount(tester, state, favorites: true);
    final grid = tester.widget<GridView>(
      find.byKey(const ValueKey('favorites-grid')),
    );
    expect(grid.childrenDelegate.estimatedChildCount, 1000);
    expect(find.text('作品0'), findsOneWidget);
    final coldCalls = state.scaleCalls;
    await _capture(tester, 'favorites');
    debugPrint('favorites rows=1000 totalScaleCalls=$coldCalls');
    expect(coldCalls, lessThan(1000));
  });

  testWidgets('冷历史长列表按批测字，缩放、截断及混合文字仍与逐行测量完全一致', (tester) async {
    final state = await _open(tester, 1);
    final context = tester.element(find.byKey(const ValueKey('history-grid')));
    final cache = PosterCaptionCache();
    final special = [
      '普通标题',
      '🚀长标题',
      'A中🚀ب',
      'abc',
      'a\nb',
      '',
      '季末…',
      '第2集  ',
      '剧集' * 55,
    ];
    final captions = [
      for (var i = 0; i < 257; i++) (title: '标题 $i', subtitle: '第$i集'),
      for (final s in special) (title: s, subtitle: s),
    ];
    for (final width in [151.0, 83.5, 275.0]) {
      final before = state.scaleCalls;
      final actual = posterCaptionExtent(
        context,
        width: width,
        minimum: 0,
        captions: captions,
        cache: cache,
      );
      final calls = state.scaleCalls - before;
      final reference = posterCaptionExtent(
        context,
        width: width,
        minimum: 0,
        captions: captions,
      );
      expect(actual, reference);
      expect(
        calls,
        lessThan((state.scaleCalls - before - calls) ~/ 2),
        reason: '冷布局不能继续对每个单行标题逐条调用排版',
      );
      // 每次先按整批排版，避免上一次单项查询替换掉待验证的缓存。
      for (final row in [
        captions.first,
        captions[128],
        captions[256],
        ...captions.skip(257),
      ]) {
        final primed = PosterCaptionCache();
        posterCaptionExtent(
          context,
          width: width,
          minimum: 0,
          captions: captions,
          cache: primed,
        );
        final expected = posterCaptionExtent(
          context,
          width: width,
          minimum: 0,
          captions: [row],
        );
        final beforeHit = state.scaleCalls;
        final got = posterCaptionExtent(
          context,
          width: width,
          minimum: 0,
          captions: [row],
          cache: primed,
        );
        expect(state.scaleCalls, beforeHit);
        expect(got, expected);
      }
    }
  });

  if (const bool.fromEnvironment('WEBHTV_OFFLINE_BENCH')) {
    testWidgets('OFFLINE_HISTORY full grid cold and unchanged metadata', (
      tester,
    ) async {
      const font = 'HistoryOfflineCJK';
      await tester.runAsync(() async {
        expectFontsAvailableOrSkip();
        await loadFixtureFonts(cjkFamily: font);
      });
      await tester.binding.setSurfaceSize(const Size(1400, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final state = _HistoryState(1000);
      addTearDown(state.dispose);
      for (var run = 0; run < 6; run++) {
        final watch = Stopwatch()..start();
        await _mount(tester, state, page: run, font: font);
        final cold = watch.elapsedMicroseconds;
        final coldMeasure = state.micros[StartupTask.historyCaptionMeasure]!;
        final coldGroup = state.micros[StartupTask.historyGroup]!;
        final coldCalls = state.samples.last;
        if (run == 1) await _capture(tester, 'history');
        expect(
          tester
              .widget<GridView>(find.byKey(const ValueKey('history-grid')))
              .childrenDelegate
              .estimatedChildCount,
          1000,
        );
        watch.reset();
        state.historyMetadataRevision.value++;
        await tester.pump();
        watch.stop();
        expect(coldCalls, isPositive);
        expect(state.samples.last, 0);
        _expectExactExtent(tester, state);
        debugPrintSynchronously(
          'OFFLINE_HISTORY count=1000 run=$run coldUs=$cold groupUs=$coldGroup '
          'measureUs=$coldMeasure scaleCalls=$coldCalls sameUs=${watch.elapsedMicroseconds} '
          'sameMeasureUs=${state.micros[StartupTask.historyCaptionMeasure]}',
        );
      }
    });
  }

  for (final count in [0, 100, 1000]) {
    testWidgets('历史 $count 条：相同文本的元数据刷新不再重复测字', (tester) async {
      final state = await _open(tester, count);
      final cold = state.samples.singleOrNull ?? 0;
      state.historyMetadataRevision.value++;
      await tester.pump();
      debugPrint('history rows=$count captionScaleCalls=${state.samples}');
      if (count == 0) {
        expect(state.samples, isEmpty);
      } else {
        expect(cold, isPositive);
        expect(state.samples, [cold, 0]);
        _expectExactExtent(tester, state);
      }
    });
  }

  testWidgets('100 组聚合历史也要批量排版，元数据刷新继续全命中', (tester) async {
    final state = await _open(tester, 100);
    expect(state.samples.single, lessThan(100));
    _expectExactExtent(tester, state);
    state.historyMetadataRevision.value++;
    await tester.pump();
    expect(state.samples.last, 0);
    _expectExactExtent(tester, state);
  });

  testWidgets('同一条记录改标题或集名只重测新文本；更换页面重新测量', (tester) async {
    final state = await _open(tester, 1);
    final pair = state.samples.single;
    expect(pair, isPositive);
    state.rows.addAll(List.generate(99, (i) => _row(i + 1)));
    state.historyMetadataRevision.value++;
    await tester.pump();
    expect(state.samples.last, pair * 99);
    state.rows[0] = _row(0, title: '新标题');
    state.historyMetadataRevision.value++;
    await tester.pump();
    expect(find.text('新标题'), findsOneWidget);
    final title = state.samples.last;
    expect(title, greaterThan(0));
    state.rows[0] = _row(0, title: '新标题', subtitle: '特别篇');
    state.historyMetadataRevision.value++;
    await tester.pump();
    final subtitle = state.samples.last;
    expect(subtitle, greaterThan(0));
    expect(title + subtitle, pair);
    await _mount(tester, state, page: 1);
    // 重挂载必须重新排版；整批冷测现在每种样式只需一次。
    expect(state.samples.last, pair);
    _expectExactExtent(tester, state);
  });

  testWidgets('宽度、方向、语言、字体、加粗和非线性缩放变化均按当前环境测量', (tester) async {
    final state = await _open(tester, 4);
    final cold = state.samples.single;
    Future<void> check() async {
      expect(state.samples.last, cold);
      _expectExactExtent(tester, state);
      state.historyMetadataRevision.value++;
      await tester.pump();
      expect(state.samples.last, 0);
    }

    await check();
    await _mount(tester, state, width: 1320);
    await check();
    await _mount(tester, state, width: 1320, direction: TextDirection.rtl);
    await check();
    const gb = Locale('en', 'GB');
    await _mount(
      tester,
      state,
      width: 1320,
      direction: TextDirection.rtl,
      locale: gb,
    );
    await check();
    Future<void> withFont({bool bold = false}) => _mount(
      tester,
      state,
      width: 1320,
      direction: TextDirection.rtl,
      locale: gb,
      font: 'Ahem',
      bold: bold,
    );
    await withFont();
    await check();
    await withFont(bold: true);
    await check();
    state.scaler = _Scaler(state, small: 2.5);
    await withFont(bold: true);
    await check();
    await _fontsChanged(tester);
    await check();
    await tester.pumpWidget(const SizedBox.shrink());
    await _fontsChanged(tester);
    expect(tester.takeException(), isNull);
  });
}
