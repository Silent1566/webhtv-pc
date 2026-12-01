/// 首页 hero 的续播条目：历史行没存 TMDB 身份时按片名补身份（背景 + 简介），
/// 匹配不到时保留已存海报，不为首页补文案唤醒历史站点运行时。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/home_hero.dart';
import 'package:webhtv_pc/ui/home_cards.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/home_hd_art_fixture.dart';

const String imageBase = 'https://image.tmdb.org/t/p/w500';
const String backdropBase = 'https://image.tmdb.org/t/p/w780';

const Map<String, Object?> detail = {
  'id': 42,
  'name': '一马当先',
  'poster_path': '/metadata-poster.jpg',
  'backdrop_path': '/metadata-backdrop.jpg',
  'overview': '元数据提供的剧情简介',
  'genres': [
    {'id': 18, 'name': '剧情'},
  ],
  'first_air_date': '2026-11-01',
  'vote_average': 8.3,
};

PlaybackHistory historyRow(
  int index, {
  int tmdbId = 0,
  String mediaType = '',
}) => PlaybackHistory(
  id: index + 1,
  siteKey: 'site',
  vodId: 'vod$index',
  vodName: '一马当先$index',
  vodPic: 'https://source.example/poster$index.jpg',
  flag: 'line',
  episodeName: '第1集',
  episodeId: 'e$index',
  positionMs: 60000,
  durationMs: 600000,
  updatedAt: 1000 + index,
  tmdbId: tmdbId,
  mediaType: mediaType,
);

class _ResumeHomeState extends AppState {
  _ResumeHomeState(
    Directory dir,
    this.metadata, {
    int rowCount = 1,
    bool rowHasIdentity = false,
  }) : rows = [
         for (var i = 0; i < rowCount; i++)
           historyRow(
             i,
             tmdbId: rowHasIdentity ? 42 : 0,
             mediaType: rowHasIdentity ? 'tv' : '',
           ),
       ],
       super(
         paths: AppPaths.resolve(
           overrides: {
             'config': dir.path,
             'data': dir.path,
             'cache': dir.path,
             'state': dir.path,
           },
         ),
         log: MemoryOnlyLogService(),
       );

  final TmdbService metadata;
  final List<PlaybackHistory> rows;

  /// 身份匹配的假结论：null 表示「匹配不到」。
  TmdbItem? matched;

  /// 站源详情（只有简介，没有 16:9 图）。
  Vod? sourceVod;

  int matchCalls = 0;
  int sourceCalls = 0;

  MetaPipeline _pipeline = MetaPipeline.defaults;

  @override
  MetaPipeline get metaPipeline => _pipeline;

  void setPipeline(MetaPipeline value) {
    _pipeline = value;
    notifyListeners();
  }

  @override
  bool get externalMetaEnabled => false;

  @override
  TmdbService get tmdbService => metadata;

  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) =>
      rows;

  @override
  Future<TmdbItem?> historyTmdbItem(
    PlaybackHistory row, {
    bool Function()? isCurrent,
  }) async {
    matchCalls++;
    return matched;
  }

  @override
  Future<Vod?> historyVod(PlaybackHistory row) async {
    sourceCalls++;
    return sourceVod;
  }
}

void main() {
  late Directory dir;
  late TmdbService metadata;
  late _ResumeHomeState state;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('home-resume-meta');
    metadata = TmdbService(
      config: () => const TmdbConfig(
        apiKey: 'test-key',
        imageBase: imageBase,
        backdropBase: backdropBase,
      ),
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(detail),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );
    state = _ResumeHomeState(dir, metadata);
  });

  tearDown(() {
    state.dispose();
    metadata.close();
    dir.deleteSync(recursive: true);
  });

  void replaceState(_ResumeHomeState next) {
    state.dispose();
    state = next;
  }

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (_, _) => HomePage(
              heroImageLoader: loadHdHeroFixture,
              state: state,
              onOpenBrowse: () {},
              onOpenHistory: () {},
              onOpenFollowing: () {},
              onImportConfig: () {},
              onSearch: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  HomeItem hero(WidgetTester tester) =>
      tester.widget<HomeHero>(find.byType(HomeHero)).items.first;

  Future<HomeItem> railItem(WidgetTester tester) async {
    final rail = find.byType(HomeRailView);
    if (rail.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        rail,
        240,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('home-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
    }
    return tester.widget<HomeRailView>(rail.first).rail.items.first;
  }

  testWidgets('历史行没有 TMDB 身份：按片名匹配后补上背景与简介', (tester) async {
    state.matched = const TmdbItem(
      tmdbId: 42,
      mediaType: TmdbMediaType.tv,
      title: '一马当先',
    );
    await pumpHome(tester);

    expect(state.matchCalls, 1);
    final item = hero(tester);
    expect(item.backdrop, '$backdropBase/metadata-backdrop.jpg');
    expect(item.overview, '元数据提供的剧情简介');
    expect(find.text('元数据提供的剧情简介'), findsOneWidget);
    expect(item.title, '一马当先', reason: '标题用刮削名，与详情页头部一致');
    expect(find.text('一马当先'), findsOneWidget);
    expect(find.text('一马当先0'), findsNothing, reason: '站点原名（带后缀）不该再出现在 hero');
    expect(state.sourceCalls, 0, reason: '匹配到身份就不必再读站点');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('匹配不到身份：首页保留历史海报但不主动访问旧站点补简介', (tester) async {
    state.sourceVod = Vod(
      vodId: 'vod0',
      vodName: '一马当先0',
      vodContent: '站源提供的剧情简介',
    );
    await pumpHome(tester);

    expect(state.matchCalls, 1);
    expect(state.sourceCalls, 0, reason: '首页展示不应唤醒用户尚未使用的历史站点');
    expect(find.byType(HomeHero), findsNothing);
    final item = await railItem(tester);
    expect(item.overview, isEmpty);
    expect(
      item.backdrop,
      'https://source.example/poster0.jpg',
      reason: '与详情页一样按背景字段兜底，未伪造横版素材',
    );
    expect(item.poster, 'https://source.example/poster0.jpg');
    expect(
      find.text('站源提供的剧情简介'),
      findsNothing,
      reason: '轨道保留简介数据，但无合格图时顶部hero不渲染简介',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('用户把爬虫源移出展示字段来源时，不读站点', (tester) async {
    var pipeline = MetaPipeline.defaults;
    for (final field in MetaField.values) {
      final rule = pipeline.ruleOf(field);
      pipeline = pipeline.withRule(
        rule.copyWith(
          order: rule.order
              .where((kind) => kind != MetaSourceKind.source)
              .toList(),
        ),
      );
    }
    state.setPipeline(pipeline);
    state.sourceVod = Vod(
      vodId: 'vod0',
      vodName: '一马当先0',
      vodContent: '站源提供的剧情简介',
    );
    await pumpHome(tester);

    expect(state.matchCalls, 1);
    expect(state.sourceCalls, 0, reason: '用户已经关掉了站源简介');
    expect((await railItem(tester)).overview, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('用户把 TMDB 移出「标题」来源时保留站点原名', (tester) async {
    state.matched = const TmdbItem(
      tmdbId: 42,
      mediaType: TmdbMediaType.tv,
      title: '一马当先',
    );
    var pipeline = MetaPipeline.defaults;
    final rule = pipeline.ruleOf(MetaField.title);
    pipeline = pipeline.withRule(
      rule.copyWith(
        order: rule.order.where((kind) => kind != MetaSourceKind.tmdb).toList(),
      ),
    );
    state.setPipeline(pipeline);
    await pumpHome(tester);

    final item = hero(tester);
    expect(item.title, '一马当先0', reason: '标题来源里没有 TMDB 就不能换成刮削名');
    expect(item.overview, '元数据提供的剧情简介', reason: '简介规则没动，仍可用 TMDB');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('已经带身份的行不重复匹配', (tester) async {
    replaceState(_ResumeHomeState(dir, metadata, rowHasIdentity: true));
    await pumpHome(tester);

    expect(state.matchCalls, 0);
    expect(state.sourceCalls, 0);
    final item = hero(tester);
    expect(item.backdrop, '$backdropBase/metadata-backdrop.jpg');
    expect(item.overview, '元数据提供的剧情简介');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('详情匹配后历史补上身份，已挂载的首页应重新解析背景', (tester) async {
    await pumpHome(tester);
    expect(find.byType(HomeHero), findsNothing);
    expect(
      (await railItem(tester)).backdrop,
      'https://source.example/poster0.jpg',
    );
    expect(state.matchCalls, 1);

    // 与 AppState.rememberHistoryIdentity 一样：更新历史身份后通知监听器，HomePage
    // 留在同一棵树里，不能靠销毁页面重开才看到新元数据。
    state.rows[0] = historyRow(0, tmdbId: 42, mediaType: 'tv');
    state.matched = const TmdbItem(
      tmdbId: 42,
      mediaType: TmdbMediaType.tv,
      title: '一马当先',
    );
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(hero(tester).backdrop, '$backdropBase/metadata-backdrop.jpg');
    expect(hero(tester).overview, '元数据提供的剧情简介');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('已加载元数据的续播也必须立即响应背景字段停用', (tester) async {
    replaceState(_ResumeHomeState(dir, metadata, rowHasIdentity: true));
    await pumpHome(tester);
    expect(hero(tester).backdrop, '$backdropBase/metadata-backdrop.jpg');

    final pipeline = MetaPipeline.defaults;
    state.setPipeline(
      pipeline.withRule(
        pipeline.ruleOf(MetaField.backdrop).copyWith(order: []),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(HomeHero), findsNothing);
    expect((await railItem(tester)).backdrop, isNull);
    expect((await railItem(tester)).poster, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('无合格横图时有界补位，受轨道20条上限约束而非整份历史', (tester) async {
    replaceState(_ResumeHomeState(dir, metadata, rowCount: 140));
    await pumpHome(tester);

    expect(state.matchCalls, 20);
    expect(find.byType(HomeHero), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
