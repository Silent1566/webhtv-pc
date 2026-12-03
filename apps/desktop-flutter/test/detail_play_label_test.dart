import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart'
    show cjkFontCandidates, firstExisting, iconFontCandidates;
import 'tmdb_source_state_test.dart' show sourceVod;

File captureFont(String variable, List<String> candidates, {String hint = ''}) {
  final override = Platform.environment[variable]?.trim() ?? '';
  final paths = override.isEmpty ? candidates : [override];
  final font = firstExisting(paths);
  if (font == null) {
    throw StateError(
      'COMPACT_PLAY_CAPTURE_STAGE requires a font fixture. '
      'Set $variable to a readable local font file. $hint '
      'Searched: ${paths.join(', ')}',
    );
  }
  return font;
}

Vod labelVod({
  String sourceName = '18',
  int episodeCount = 18,
  String title = '命运交汇',
  String airDate = '2026-11-28',
  bool movie = false,
  bool variety = false,
  int season = 1,
  bool dateEpisode = false,
}) {
  final count = movie || dateEpisode ? 1 : episodeCount;
  final detail = <String, Object?>{
    'id': 42,
    if (movie) 'title': '测试电影' else 'name': '测试节目',
    'genres': [
      {'id': variety ? 10764 : 18, 'name': variety ? 'Reality' : '剧情'},
    ],
    if (movie) 'release_date': airDate,
    if (movie) 'runtime': 120,
    if (!movie) 'number_of_seasons': season,
    if (!movie) 'number_of_episodes': count,
    if (!movie)
      'seasons': [
        {
          'season_number': season,
          'episode_count': count,
          'episodes': [
            for (var i = 1; i <= count; i++)
              {
                'id': 4200 + i,
                'season_number': season,
                'episode_number': i,
                'name': i == count ? title : '刮削标题 $i',
                'air_date': airDate,
              },
          ],
        },
      ],
  };
  final seeded = sourceVod(
    tv: !movie,
    seasonNumber: movie ? 0 : season,
    detail: detail,
    complete: [
      'core',
      'credits',
      'images',
      'external_ids',
      'videos',
      'recommendations',
      'similar',
      if (!movie) 'season:$season',
      if (!movie) 'season_videos:$season',
    ],
  );
  return Vod(
    vodId: 'label-vod',
    vodName: movie ? '测试电影' : '测试节目',
    vodPlayFrom: '线路一',
    vodPlayUrl: [
      for (var i = 1; i <= count; i++)
        '${i == count
            ? sourceName
            : season > 1
            ? 'S0${season}E$i'
            : '$i'}\$https://play.test/$i',
    ].join('#'),
    extra: {
      ...seeded.extra,
      'type_name': movie
          ? '电影'
          : variety
          ? '综艺'
          : '电视剧',
    },
  );
}

void main() {
  late Directory dir;
  late AppState state;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('webhtv-detail-play-label');
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${dir.path}/config',
          'data': '${dir.path}/data',
          'cache': '${dir.path}/cache',
          'state': '${dir.path}/logs',
        },
      ),
      log: MemoryOnlyLogService(),
    );
    await bootstrapWithoutExternalMeta(state);
  });

  tearDown(() async {
    state.dispose();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  void history(Vod vod, {int positionMs = 30000, bool completed = false}) {
    final raw = vod.vodPlayUrl!.split('#').last.split(r'$');
    state.database!.upsertHistory(
      siteKey: '',
      vodId: vod.vodId,
      vodName: vod.vodName,
      flag: '线路一',
      episodeName: raw.first,
      episodeId: raw.last,
      positionMs: positionMs,
      durationMs: 100000,
      completed: completed,
    );
  }

  Future<void> pump(
    WidgetTester tester,
    Vod vod, {
    bool scraped = true,
    bool capture = false,
    Size size = const Size(1400, 2000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    state.seedDetailForTest(vod: vod);
    if (scraped) {
      await tester.runAsync(() => state.tmdb.loadForVod(vod, siteKey: ''));
      expect(state.tmdb.belongsTo(vod.vodId), isTrue);
    }
    ThemeData? captureTheme;
    if (capture) {
      final font = captureFont(
        'COMPACT_PLAY_CJK_FONT',
        cjkFontCandidates(),
        hint: 'Use a CJK TTF, TTC, or OTF font installed on this machine.',
      );
      final bytes = await tester.runAsync(font.readAsBytes);
      await (FontLoader(
        'CaptureCJK',
      )..addFont(Future.value(ByteData.sublistView(bytes!)))).load();
      final icons = captureFont(
        'COMPACT_PLAY_ICON_FONT',
        iconFontCandidates(),
        hint: 'Use MaterialIcons-Regular.otf, or set FLUTTER_ROOT to the current Flutter SDK.',
      );
      final iconBytes = await tester.runAsync(icons.readAsBytes);
      await (FontLoader(
        'MaterialIcons',
      )..addFont(Future.value(ByteData.sublistView(iconBytes!)))).load();
      final base = buildAppTheme(Brightness.dark);
      final style = base.filledButtonTheme.style!;
      captureTheme = base.copyWith(
        textTheme: base.textTheme.apply(fontFamily: 'CaptureCJK'),
        filledButtonTheme: FilledButtonThemeData(
          style: style.copyWith(
            textStyle: WidgetStatePropertyAll(
              style.textStyle!.resolve({})!.copyWith(fontFamily: 'CaptureCJK'),
            ),
          ),
        ),
        tooltipTheme: base.tooltipTheme.copyWith(
          textStyle: base.tooltipTheme.textStyle?.copyWith(
            fontFamily: 'CaptureCJK',
          ),
        ),
      );
    }
    final app = MaterialApp(
      theme: captureTheme,
      home: DetailPage(state: state, vod: vod),
    );
    await tester.pumpWidget(
      capture
          ? RepaintBoundary(
              key: const ValueKey('play-label-capture'),
              child: app,
            )
          : app,
    );
    await tester.pump();
    state.seedDetailForTest(vod: vod);
    await tester.pump();
  }

  Finder heroInfo(String text) => find.descendant(
    of: find.byKey(const ValueKey('detail-hero-play-presentation')),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Text && widget.data == text ||
          widget is Tooltip && widget.message == text,
    ),
  );

  Future<void> captureButton(WidgetTester tester, String stage) async {
    final rect = tester.getRect(find.byKey(const ValueKey('detail-hero-play')));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('play-label-capture')),
    );
    await tester.runAsync(() async {
      final full = await boundary.toImage(pixelRatio: 1);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        full,
        rect,
        ui.Rect.fromLTWH(0, 0, rect.width, rect.height),
        ui.Paint(),
      );
      final picture = recorder.endRecording();
      final cropped = await picture.toImage(
        rect.width.ceil(),
        rect.height.ceil(),
      );
      final bytes = await cropped.toByteData(format: ui.ImageByteFormat.png);
      final out = File('../../.local/compact-play-$stage.png');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(bytes!.buffer.asUint8List());
      cropped.dispose();
      picture.dispose();
      full.dispose();
    });
  }

  testWidgets('主按钮短文案且完整标题放入悬停提示', (tester) async {
    const title = 'Crush夹菜我转桌';
    final vod = labelVod(sourceName: '2', episodeCount: 2, title: title);
    history(vod);
    final stage = Platform.environment['COMPACT_PLAY_CAPTURE_STAGE'] ?? '';
    await pump(
      tester,
      vod,
      capture: stage.isNotEmpty,
      size: const Size(1000, 700),
    );
    if (stage.isNotEmpty) await captureButton(tester, stage);
    final hero = find.byKey(const ValueKey('detail-hero-play'));
    expect(
      find.descendant(of: hero, matching: find.text('继续播放 · 第2集')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: hero, matching: find.textContaining(title)),
      findsNothing,
    );
    final tooltip = tester.widget<Tooltip>(
      find.byKey(const ValueKey('detail-hero-play-tooltip')),
    );
    expect(tooltip.message, '继续播放 · 第2集 · Crush夹菜我转桌');
  });

  for (final sample in [
    (
      name: '剧集刮削标题',
      variety: false,
      label: '播放第一集',
      tooltip: '播放 · 第1集 · 首集标题',
    ),
    (name: '综艺刮削标题', variety: true, label: '播放第一期', tooltip: '播放 · 第1期 · 首集标题'),
  ]) {
    testWidgets('无历史首目标保留${sample.name}提示而主按钮保持简短', (tester) async {
      final vod = labelVod(
        sourceName: '1',
        episodeCount: 1,
        title: '首集标题',
        variety: sample.variety,
      );
      await pump(tester, vod);
      final hero = find.byKey(const ValueKey('detail-hero-play'));
      expect(
        find.descendant(of: hero, matching: find.text(sample.label)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: hero, matching: find.textContaining('首集标题')),
        findsNothing,
      );
      final tooltip = find.byKey(const ValueKey('detail-hero-play-tooltip'));
      expect(tooltip, findsOneWidget, reason: '没有历史不应丢弃首集的完整刮削标题');
      expect(tester.widget<Tooltip>(tooltip).message, sample.tooltip);
      expect(state.selectedVod?.vodPlayUrl, vod.vodPlayUrl);
    });
  }

  for (final sample in [
    (type: '电视剧', source: '序章：开始的地方', label: '播放第一集', tooltip: '播放 · 序章：开始的地方'),
    (type: '综艺', source: '春日音乐会', label: '播放第一期', tooltip: '播放 · 春日音乐会'),
    (
      type: '剧情',
      source: '作品.1080p.mkv',
      label: '立即播放',
      tooltip: '立即播放 · 作品.1080p.mkv',
    ),
  ]) {
    testWidgets('无历史首目标保留源名提示：${sample.type}', (tester) async {
      final vod = Vod(
        vodId: 'first-source-target',
        vodName: '未刮削作品',
        vodPlayFrom: '线路一',
        vodPlayUrl: '${sample.source}\$https://play.test/first',
        extra: {'type_name': sample.type},
      );
      await pump(tester, vod, scraped: false);
      final hero = find.byKey(const ValueKey('detail-hero-play'));
      expect(
        find.descendant(of: hero, matching: find.text(sample.label)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: hero, matching: find.text(sample.source)),
        findsNothing,
      );
      final tooltip = find.byKey(const ValueKey('detail-hero-play-tooltip'));
      expect(tooltip, findsOneWidget, reason: '没有刮削或历史时仍能查看完整源名');
      expect(tester.widget<Tooltip>(tooltip).message, sample.tooltip);
      expect(state.selectedVod?.vodPlayUrl, vod.vodPlayUrl);
    });
  }

  testWidgets('无历史首目标的数字占位不生成重复的集号提示', (tester) async {
    final vod = labelVod(sourceName: '1', episodeCount: 1, title: 'Episode 1');
    await pump(tester, vod);
    final hero = find.byKey(const ValueKey('detail-hero-play'));
    expect(
      find.descendant(of: hero, matching: find.text('播放第一集')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('detail-hero-play-tooltip')),
      findsNothing,
    );
  });

  testWidgets('纯数字源集名18规范化为第18集', (tester) async {
    final vod = labelVod();
    history(vod);
    await pump(tester, vod, scraped: false);
    expect(heroInfo('继续播放 · 第18集'), findsOneWidget);
  });

  testWidgets('剧集优先显示对应刮削标题且保留集号', (tester) async {
    final vod = labelVod();
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放 · 第18集 · 命运交汇'), findsOneWidget);
  });

  testWidgets('第二季保留季号而不重复卡片E前缀', (tester) async {
    final vod = labelVod(sourceName: 'S02E18', season: 2);
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放 · 第2季第18集 · 命运交汇'), findsOneWidget);
  });

  testWidgets('没有真实刮削标题不重复集号或日期占位', (tester) async {
    final vod = labelVod(title: 'Episode 18');
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放 · 第18集'), findsOneWidget);
  });

  testWidgets('综艺使用期和刮削标题', (tester) async {
    final vod = labelVod(variety: true);
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放 · 第18期 · 命运交汇'), findsOneWidget);
  });

  testWidgets('综艺日期源名保留日期和下篇，但不按位置套用节目主题', (tester) async {
    final vod = labelVod(
      sourceName: '20261128（下）',
      title: '主题晚会',
      variety: true,
      dateEpisode: true,
    );
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放 · 2026-11-28期（下篇）'), findsOneWidget);
    expect(heroInfo('主题晚会'), findsNothing);
  });

  for (final sample in [
    (
      name: '综艺日期格式边界：经典节目年份',
      source: '19980101（上）',
      date: '1998-01-01',
      want: '继续播放 · 1998-01-01期（上篇）',
    ),
    (
      name: '综艺日期格式边界：中文及单数字月日',
      source: '2026年1月5日（上）',
      date: '2026-01-05',
      want: '继续播放 · 2026-01-05期（上篇）',
    ),
  ]) {
    testWidgets(sample.name, (tester) async {
      final vod = labelVod(
        sourceName: sample.source,
        title: '节目主题',
        airDate: sample.date,
        variety: true,
        dateEpisode: true,
      );
      history(vod);
      await pump(tester, vod);
      expect(heroInfo(sample.want), findsOneWidget);
    });
  }

  testWidgets('电影无历史显示播放正片而不是第一集或文件名', (tester) async {
    final vod = labelVod(movie: true, sourceName: '测试电影.2160p.mkv');
    await pump(tester, vod);
    expect(heroInfo('播放正片'), findsOneWidget);
  });

  testWidgets('电影有有效历史只显示继续播放', (tester) async {
    final vod = labelVod(movie: true, sourceName: '测试电影.2160p.mkv');
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放'), findsOneWidget);
  });

  testWidgets('电影已看完仍显示播放正片而不声称续播', (tester) async {
    final vod = labelVod(movie: true, sourceName: '正片');
    history(vod, positionMs: 100000, completed: true);
    await pump(tester, vod);
    expect(heroInfo('播放正片'), findsOneWidget);
  });

  testWidgets('剧情等题材标签不能把未知电影猜成电视剧', (tester) async {
    final vod = Vod(
      vodId: 'unknown-work',
      vodName: '未知作品',
      vodPlayFrom: '线路一',
      vodPlayUrl: r'作品.1080p.mkv$https://play.test/movie',
      extra: const {'type_name': '剧情'},
    );
    await pump(tester, vod, scraped: false);
    expect(heroInfo('立即播放'), findsOneWidget);
  });

  testWidgets('显式电影类型在刮削到达前也不显示假集号', (tester) async {
    final vod = Vod(
      vodId: 'pending-movie',
      vodName: '电影',
      vodPlayFrom: '线路一',
      vodPlayUrl: r'正片$https://play.test/movie',
      extra: const {'media_type': 'movie'},
    );
    await pump(tester, vod, scraped: false);
    expect(heroInfo('播放正片'), findsOneWidget);
  });

  testWidgets('已命中的剧集零进度仍显示对应刮削集名', (tester) async {
    final vod = labelVod();
    history(vod, positionMs: 0);
    await pump(tester, vod);
    expect(heroInfo('播放 · 第18集 · 命运交汇'), findsOneWidget);
  });

  testWidgets('首个可用文件实际是18集时不误称第一集', (tester) async {
    final vod = Vod(
      vodId: 'partial-series',
      vodName: '电视剧',
      vodPlayFrom: '线路一',
      vodPlayUrl: r'18$https://play.test/18',
      extra: const {'type_name': '电视剧'},
    );
    await pump(tester, vod, scraped: false);
    expect(heroInfo('播放 · 第18集'), findsOneWidget);
  });

  testWidgets('刮削信息迟到后按钮自动更新且源名不变', (tester) async {
    final full = labelVod();
    final raw = Vod(
      vodId: full.vodId,
      vodName: full.vodName,
      vodPlayFrom: full.vodPlayFrom,
      vodPlayUrl: full.vodPlayUrl,
      extra: const {'type_name': '电视剧'},
    );
    history(raw);
    await pump(tester, raw, scraped: false);
    expect(heroInfo('继续播放 · 第18集'), findsOneWidget);
    await tester.runAsync(() => state.tmdb.loadForVod(full, siteKey: ''));
    await tester.pump();
    expect(heroInfo('继续播放 · 第18集 · 命运交汇'), findsOneWidget);
    expect(state.selectedVod?.vodPlayUrl, raw.vodPlayUrl);
  });

  testWidgets('上一部电影的刮削状态不污染当前电视剧按钮', (tester) async {
    final movie = labelVod(movie: true);
    final other = Vod(
      vodId: 'another-work',
      vodName: movie.vodName,
      vodPlayFrom: movie.vodPlayFrom,
      vodPlayUrl: movie.vodPlayUrl,
      extra: movie.extra,
    );
    state.seedDetailForTest(vod: other);
    await tester.runAsync(() => state.tmdb.loadForVod(other, siteKey: ''));
    expect(state.tmdb.belongsTo(other.vodId), isTrue);
    final full = labelVod();
    final raw = Vod(
      vodId: full.vodId,
      vodName: full.vodName,
      vodPlayFrom: full.vodPlayFrom,
      vodPlayUrl: full.vodPlayUrl,
      extra: const {'type_name': '电视剧'},
    );
    history(raw);
    await pump(tester, raw, scraped: false);
    expect(heroInfo('继续播放 · 第18集'), findsOneWidget);
  });

  testWidgets('混季线路按原始下标找到第二季18集而不是过滤后下标', (tester) async {
    final second = labelVod(sourceName: 'S02E18', season: 2);
    final first = [
      for (var i = 1; i <= 18; i++) 'S01E$i\$https://play.test/season1/$i',
    ].join('#');
    final mixed = Vod(
      vodId: second.vodId,
      vodName: second.vodName,
      vodPlayFrom: second.vodPlayFrom,
      vodPlayUrl: '$first#${second.vodPlayUrl!}',
      extra: second.extra,
    );
    state.seedDetailForTest(vod: second);
    await tester.runAsync(() => state.tmdb.loadForVod(second, siteKey: ''));
    expect(state.tmdb.selectedSeason, 2);
    history(mixed);
    await pump(tester, mixed, scraped: false);
    expect(state.tmdb.selectedSeason, 2);
    expect(heroInfo('继续播放 · 第2季第18集 · 命运交汇'), findsOneWidget);
  });

  testWidgets('使用刮削名称后点击仍播源18且续播查询仍命中原URL', (tester) async {
    final vod = labelVod();
    history(vod);
    await pump(tester, vod);
    await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
    final dialog = find.byKey(const ValueKey('detail-playback-failed'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (dialog.evaluate().isNotEmpty) break;
    }
    expect(
      find.descendant(of: dialog, matching: find.text('18')),
      findsOneWidget,
    );
    expect(
      state.resumePositionFor(
        siteKey: '',
        vodId: vod.vodId,
        flag: '线路一',
        episodeId: 'https://play.test/18',
        episodeName: '18',
      ),
      const Duration(seconds: 30),
    );
  });

  for (final genre in ['喜剧', '动画', '电影解说']) {
    testWidgets('未知类型的题材或内容分类保守回退：$genre', (tester) async {
      final vod = Vod(
        vodId: 'unknown-genre',
        vodName: '未知作品',
        vodPlayFrom: '线路一',
        vodPlayUrl: r'作品.1080p.mkv$https://play.test/movie',
        extra: {'type_name': genre},
      );
      await pump(tester, vod, scraped: false);
      expect(heroInfo('立即播放'), findsOneWidget);
    });
  }

  testWidgets('手工匹配用刮削目标号和标题但历史仍是源18', (tester) async {
    final vod = labelVod();
    history(vod);
    await pump(tester, vod);
    final line = state.tmdb.playLines.single;
    await tester.runAsync(
      () => state.matchEpisodeManually(
        vod: vod,
        line: line,
        sourceIndex: 17,
        sourceName: '18',
        seasonNumber: 1,
        episodeNumber: 9,
        spread: false,
        siteKey: '',
      ),
    );
    expect(state.hasEpisodeBindings(vod, line), isTrue);
    await tester.pump();
    expect(heroInfo('继续播放 · 第9集 · 刮削标题 9'), findsOneWidget);
    expect(
      state.resumePositionFor(
        siteKey: '',
        vodId: vod.vodId,
        flag: '线路一',
        episodeId: 'https://play.test/18',
        episodeName: '18',
      ),
      const Duration(seconds: 30),
    );
  });

  testWidgets('长刮削标题在窄窗口中不产生布局异常', (tester) async {
    final vod = labelVod(title: List.filled(80, '节目名称').join());
    history(vod);
    await pump(tester, vod, size: const Size(640, 900));
    expect(tester.takeException(), isNull);
  });

  testWidgets('单个播放文件的电视剧仍按剧集显示', (tester) async {
    final vod = labelVod(sourceName: '第1集', dateEpisode: true);
    history(vod);
    await pump(tester, vod);
    expect(heroInfo('继续播放 · 第1集 · 命运交汇'), findsOneWidget);
  });
}
