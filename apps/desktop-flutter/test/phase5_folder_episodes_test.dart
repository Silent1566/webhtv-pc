import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/recommendation_detail_route.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/detail_test_seams.dart';
import 'support/player_page_harness.dart';

const _tmdbConfig = TmdbConfig(
  apiBase: 'https://fixture.invalid/3',
  apiKey: 'fixture-key',
  disabledSites: [],
);

class _FolderState extends AppState {
  _FolderState({
    required super.paths,
    required super.log,
    super.httpClient,
    super.tmdbService,
  });
  bool scrape = false;
  @override
  TmdbConfig get tmdbConfig => scrape ? _tmdbConfig : super.tmdbConfig;

  bool instantPlayback = false;

  @override
  Future<PlaybackDecision?> resolvePlayback({
    required String episodeTarget,
    String? flag,
    String? vodId,
    int? qualityIndex,
    bool Function()? isCurrent,
    Site? siteOverride,
    String? preferredParseName,
    SiteService? serviceOverride,
  }) {
    if (instantPlayback) {
      return Future.value(
        const PlaybackDecision(
          action: PlaybackAction.direct,
          url: 'http://127.0.0.1:1/fixture.mp4',
        ),
      );
    }
    return super.resolvePlayback(
      episodeTarget: episodeTarget,
      flag: flag,
      vodId: vodId,
      qualityIndex: qualityIndex,
      isCurrent: isCurrent,
      siteOverride: siteOverride,
      preferredParseName: preferredParseName,
      serviceOverride: serviceOverride,
    );
  }
}

void main() {
  late Directory temp;
  late _FolderState state;
  final calls = <Uri>[];
  final failures = <String>{};
  Completer<http.Response>? delayed;
  Completer<http.Response>? secondDelayed;
  Completer<http.Response>? heldPlay;
  Completer<void>? heldSeason;
  Completer<void>? heldSearch;
  var delayedResource = 'baidu';
  var secondDelayedResource = '';
  var sharedEntryUrl = false;
  var sameEpisodeNames = false;
  var includeSpecials = false;
  var useS01Names = false;
  var seasonRequests = 0;
  const sharedTarget = 'http://127.0.0.1:1/shared';
  final parent = Vod(
    vodId: 'atvp_detail:series',
    vodName: '原始作品名',
    vodTag: 'folder',
  );

  Map<String, Object?> detail(String resource) => {
    'list': [
      {
        'vod_id': 'atvp_resume:$resource',
        'vod_name': '分享资源标题',
        'vod_tag': 'file',
        // 真实网关里多个资源都可能返回同一个 flag，显示时要区分，播放时要原样发送。
        'vod_play_from': '丫仙女',
        'vod_play_url': state.scrape
            ? resource == 'quark'
                  ? (useS01Names ? 'S01E02\$$resource@2' : '第2集\$$resource@2')
                  : (useS01Names
                        ? 'S01E01\$$resource@1#S01E03\$$resource@3'
                        : '第1集\$$resource@1#第3集\$$resource@3')
            : '${sameEpisodeNames ? '第1集' : '${resource}01'}\$${sharedEntryUrl ? sharedTarget : '$resource@1'}#${resource}02\$$resource@2',
      },
    ],
  };
  http.Response response(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  setUp(() async {
    calls.clear();
    seasonRequests = 0;
    failures.clear();
    delayed = null;
    secondDelayed = null;
    heldPlay = null;
    heldSeason = null;
    heldSearch = null;
    delayedResource = 'baidu';
    secondDelayedResource = '';
    sharedEntryUrl = false;
    sameEpisodeNames = false;
    includeSpecials = false;
    useS01Names = false;
    temp = Directory.systemTemp.createTempSync('webhtv-folder-lines');
    final client = MockClient((request) async {
      calls.add(request.url);
      final q = request.url.queryParameters;
      if (q.containsKey('play')) {
        if (q['play'] == 'held-first' && heldPlay != null) return heldPlay!.future;
        return response({'code': -1, 'msg': '已捕获播放目标'});
      }
      if (q.containsKey('wd')) {
        if (heldSearch != null) await heldSearch!.future;
        return response({
          'list': [
            {
              'vod_id': parent.vodId,
              'vod_name': parent.vodName,
              'vod_tag': 'folder',
            },
          ],
        });
      }
      if (q.containsKey('ids')) {
        final resource = Uri.parse(q['ids']!).pathSegments.last;
        if (resource == delayedResource && delayed != null) {
          return delayed!.future;
        }
        if (resource == secondDelayedResource && secondDelayed != null) {
          return secondDelayed!.future;
        }
        if (failures.contains(resource)) {
          return response({'code': -1, 'msg': '资源暂时不可用'});
        }
        return response(detail(resource));
      }
      if (q.containsKey('t')) {
        return response({
          'list': [
            for (final resource in ['baidu', 'quark', 'uc'])
              {
                'vod_id': 'https://share.example/$resource',
                'vod_name': resource,
                'vod_tag': 'file',
              },
          ],
        });
      }
      return response({'list': []});
    });
    state = _FolderState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/webhtv-pc',
          'data': '${temp.path}/webhtv-pc',
          'cache': '${temp.path}/webhtv-pc/cache',
          'state': '${temp.path}/webhtv-pc/logs',
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: client,
      tmdbService: TmdbService(
        config: () => _tmdbConfig,
        client: MockClient((request) async {
          final path = request.url.path;
          final data = {
            'id': 42,
            'name': parent.vodName,
            'media_type': 'tv',
            'seasons': [
              if (includeSpecials) {'season_number': 0, 'episode_count': 1},
              {'season_number': 1, 'episode_count': 3},
            ],
          };
          if (path.contains('/search/')) return response({'results': [data]});
          if (path.endsWith('/tv/42')) return response(data);
          if (path.endsWith('/season/0')) {
            return response({
              'id': 40,
              'season_number': 0,
              'episodes': [
                {
                  'id': 500,
                  'episode_number': 1,
                  'season_number': 0,
                  'name': '特别篇1',
                  'overview': '特别篇简介',
                },
              ],
            });
          }
          if (path.endsWith('/season/1')) {
            seasonRequests++;
            if (heldSeason != null) await heldSeason!.future;
            return response({
              'id': 43,
              'season_number': 1,
              'episodes': [
                for (var i = 1; i <= 3; i++) {
                  'id': 50 + i,
                  'episode_number': i,
                  'season_number': 1,
                  'name': '刮削$i',
                  'overview': '简介$i',
                },
              ],
            });
          }
          return response({'results': []});
        }),
      ),
    );
    await bootstrapWithoutExternalMeta(state);
    await state.importConfig(
      jsonEncode({
        'sites': [
          {
            'key': 'bridge',
            'name': '桥接站点',
            'type': 4,
            'api': 'http://127.0.0.1:19978/vod/api?key=bridge',
          },
        ],
      }),
    );
    calls.clear();
  });

  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  Future<void> openDetail(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(state: state, vod: parent),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pumpAndSettle();
  }

  testWidgets('桥接详情自动展示标准线路与分集，切线路无需点分享资源', (tester) async {
    await openDetail(tester);
    expect(find.textContaining('选择资源'), findsNothing);
    expect(find.textContaining('baidu（2 集）'), findsOneWidget);
    expect(find.textContaining('quark（2 集）'), findsOneWidget);
    expect(find.textContaining('uc（2 集）'), findsOneWidget);
    expect(find.textContaining('baidu01'), findsWidgets);
    expect(calls.where((u) => u.queryParameters.containsKey('ids')).length, 3);
    expect(calls.where((u) => u.queryParameters.containsKey('play')), isEmpty);
    expect(state.detailResult!.list.single.vodId, parent.vodId);
    expect(state.selectedVod?.vodName, parent.vodName);

    await tester.tap(find.textContaining('uc（2 集）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('uc02'), findsWidgets);
    expect(find.textContaining('baidu01'), findsNothing);
    expect(calls.where((u) => u.queryParameters.containsKey('ids')).length, 3);
    await tester.tap(find.textContaining('uc02').first);
    await tester.pumpAndSettle();
    final play = calls.singleWhere(
      (u) => u.queryParameters.containsKey('play'),
    );
    expect(play.queryParameters['play'], 'uc@2');
    expect(play.queryParameters['flag'], '丫仙女');
  });

  TmdbEpisodeStrip strip(WidgetTester tester) =>
      tester.widget<TmdbEpisodeStrip>(find.byType(TmdbEpisodeStrip));

  Future<void> showScraped(WidgetTester tester, Vod vod) async {
    state.scrape = true;
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: DetailPage(state: state, vod: vod)));
    await tester.pump();
    await tester.pump();
    if (find.byType(Scrollable).evaluate().isNotEmpty) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
    }
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('渐进刮削：首条线路未返回前只读预览，到达后只显示真实集号', (tester) async {
    final gate = delayed = Completer<http.Response>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('baidu')));
    });
    await showScraped(
      tester,
      Vod(
        vodId: parent.vodId,
        vodName: parent.vodName,
        vodTag: parent.vodTag,
        extra: const {'media_type': 'tv', 'tmdb_id': 42},
      ),
    );
    expect(state.detailPhase, LoadPhase.loading);
    expect(state.tmdb.episodesBySeason[1], hasLength(3));
    expect(find.byType(TmdbEpisodeStrip), findsOneWidget);
    expect(strip(tester).onTap, isNull);
    expect(strip(tester).onLongPress, isNull);
    expect(strip(tester).actionLabel, isEmpty);
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(find.byKey(const ValueKey('detail-hero-play')), findsNothing);
    expect(find.byKey(const ValueKey('detail-no-line-empty')), findsNothing);
    delayed = null;
    gate.complete(response(detail('baidu')));
    await tester.pumpAndSettle();
    expect(strip(tester).onTap, isNotNull);
    expect(strip(tester).cards.map((card) => card.number), [1, 3]);
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(seasonRequests, 1);
  });

  testWidgets('渐进刮削：普通目录不等慢线路，缺第 2 集不串标题和播放目标', (tester) async {
    delayedResource = 'quark';
    final gate = delayed = Completer<http.Response>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    await showScraped(tester, parent);
    expect(state.detailLinesLoading, isTrue);
    expect(state.tmdb.hasMatch, isTrue);
    final early = strip(tester);
    expect(early.cards.map((card) => card.number), [1, 3]);
    expect(early.cards.last.title, contains('刮削3'));
    expect(early.cards.last.overview, '简介3');
    expect(seasonRequests, 1);
    early.onTap!(1, early.cards.last);
    await tester.pump();
    gate.complete(response(detail('quark')));
    await tester.pumpAndSettle();
    expect(calls.map((url) => url.queryParameters['play']), contains('baidu@3'));
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(seasonRequests, 1);
  });

  testWidgets('渐进刮削：分集请求未完成时切线，迟到线路不抢回选择或重复刮削', (tester) async {
    delayedResource = 'uc';
    final last = delayed = Completer<http.Response>();
    final season = heldSeason = Completer<void>();
    addTearDown(() {
      if (!season.isCompleted) season.complete();
      if (!last.isCompleted) last.complete(response(detail('uc')));
    });
    await showScraped(tester, parent);
    expect(state.detailLinesLoading, isTrue);
    expect(seasonRequests, 1);
    expect(strip(tester).cards.map((card) => card.number), [1, 3]);
    await tester.tap(find.textContaining('quark（1 集）'));
    await tester.pump();
    expect(strip(tester).cards.single.number, 2);
    season.complete();
    await tester.pump();
    await tester.pump();
    expect(state.detailLinesLoading, isTrue);
    expect(strip(tester).cards.single.title, contains('刮削2'));
    last.complete(response(detail('uc')));
    await tester.pumpAndSettle();
    expect(state.detailLinesLoading, isFalse);
    expect(strip(tester).cards.single.title, contains('刮削2'));
    expect(seasonRequests, 1);
  });

  testWidgets('渐进刮削：推荐入口命中桥接目录后，首条线路到达不回退成季度待定与无刮削状态', (tester) async {
    state.scrape = true;
    includeSpecials = true;
    useS01Names = true;
    final searchGate = heldSearch = Completer<void>();
    delayedResource = 'baidu';
    final firstLine = delayed = Completer<http.Response>();
    secondDelayedResource = 'quark';
    final secondLine = secondDelayed = Completer<http.Response>();
    addTearDown(() {
      if (!searchGate.isCompleted) searchGate.complete();
      if (!firstLine.isCompleted) firstLine.complete(response(detail('baidu')));
      if (!secondLine.isCompleted) secondLine.complete(response(detail('quark')));
    });
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => openRecommendationDetail(
                context,
                state,
                TmdbItem(
                  tmdbId: 42,
                  mediaType: TmdbMediaType.tv,
                  title: parent.vodName,
                ),
                site: state.selectedSite,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 站源搜索命中桥接目录，此时首条分享链尚未返回，页面先用 TMDB 元数据预览刮削卡片。
    searchGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
    await tester.pump();
    // 第一阶段：预览期已经显示刮削卡片。
    expect(strip(tester).cards.any((card) => card.title.contains('刮削3')), isTrue);

    final regressions = <String>[];
    void recordSnapshot() {
      final current = state.detailResult?.list.firstOrNull;
      final hasLines = current != null && state.playLinesOf(current).isNotEmpty;
      if (hasLines && (state.tmdb.selectedSeason < 0 || state.tmdb.episodes.isEmpty)) {
        regressions.add('season=${state.tmdb.selectedSeason},episodes=${state.tmdb.episodes.length},loading=${state.detailLinesLoading}');
      }
    }
    state.addListener(recordSnapshot);
    state.tmdb.addListener(recordSnapshot);
    addTearDown(() {
      state.removeListener(recordSnapshot);
      state.tmdb.removeListener(recordSnapshot);
    });

    // 第二阶段：第一条线路返回，第二条线路仍在加载。
    firstLine.complete(response(detail('baidu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(state.detailLinesLoading, isTrue);
    expect(find.textContaining('季度待定'), findsNothing);
    expect(strip(tester).cards.map((card) => card.number), [1, 3]);
    expect(strip(tester).cards.first.title, contains('刮削1'));
    expect(strip(tester).cards.last.title, contains('刮削3'));

    // 第三阶段：剩余线路加载完成，期间也不能回退到无刮削或季度待定。
    secondLine.complete(response(detail('quark')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(state.detailLinesLoading, isFalse);
    expect(find.textContaining('季度待定'), findsNothing);
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(regressions, isEmpty, reason: '有线路后出现无刮削/季度待定中间态: $regressions');
  });

  testWidgets('渐进刮削：预览切到首条线路及全量线路完成时都不出现无刮削闪烁帧', (tester) async {
    includeSpecials = true;
    useS01Names = true;
    delayedResource = 'baidu';
    final firstLine = delayed = Completer<http.Response>();
    secondDelayedResource = 'quark';
    final secondLine = secondDelayed = Completer<http.Response>();
    addTearDown(() {
      if (!firstLine.isCompleted) firstLine.complete(response(detail('baidu')));
      if (!secondLine.isCompleted) secondLine.complete(response(detail('quark')));
    });
    await showScraped(
      tester,
      Vod(
        vodId: parent.vodId,
        vodName: parent.vodName,
        vodTag: parent.vodTag,
        extra: const {'media_type': 'tv', 'tmdb_id': 42},
      ),
    );
    expect(state.detailPhase, LoadPhase.loading);
    expect(strip(tester).cards.any((card) => card.title.contains('刮削3')), isTrue);

    final regressions = <String>[];
    void recordSnapshot() {
      final current = state.detailResult?.list.firstOrNull;
      final hasLines = current != null && state.playLinesOf(current).isNotEmpty;
      if (hasLines && (state.tmdb.selectedSeason < 0 || state.tmdb.episodes.isEmpty)) {
        regressions.add('season=${state.tmdb.selectedSeason},episodes=${state.tmdb.episodes.length},loading=${state.detailLinesLoading}');
      }
    }
    state.addListener(recordSnapshot);
    state.tmdb.addListener(recordSnapshot);
    addTearDown(() {
      state.removeListener(recordSnapshot);
      state.tmdb.removeListener(recordSnapshot);
    });

    firstLine.complete(response(detail('baidu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(state.detailLinesLoading, isTrue);
    expect(strip(tester).cards.last.title, contains('刮削3'));

    secondLine.complete(response(detail('quark')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(state.detailLinesLoading, isFalse);
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(regressions, isEmpty, reason: '过渡帧出现无刮削/季度待定: $regressions');
  });

  testWidgets('渐进刮削：普通目录首条已刮削后，剩余线路完成时不再把卡片清空重刮', (tester) async {
    includeSpecials = true;
    useS01Names = true;
    delayedResource = 'quark';
    final secondLine = delayed = Completer<http.Response>();
    addTearDown(() {
      if (!secondLine.isCompleted) secondLine.complete(response(detail('quark')));
    });
    await showScraped(tester, parent);
    expect(state.detailLinesLoading, isTrue);
    expect(strip(tester).cards.last.title, contains('刮削3'));

    final regressions = <String>[];
    void recordSnapshot() {
      if (state.tmdb.selectedSeason < 0 || state.tmdb.episodes.isEmpty) {
        regressions.add('season=${state.tmdb.selectedSeason},episodes=${state.tmdb.episodes.length},loading=${state.detailLinesLoading}');
      }
    }
    state.addListener(recordSnapshot);
    state.tmdb.addListener(recordSnapshot);
    addTearDown(() {
      state.removeListener(recordSnapshot);
      state.tmdb.removeListener(recordSnapshot);
    });

    secondLine.complete(response(detail('quark')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(state.detailLinesLoading, isFalse);
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(regressions, isEmpty, reason: '全量线路完成时清空了已刮削状态: $regressions');
  });

  testWidgets('渐进刮削：普通非目录站源预览显示后，详情返回时不回退到无刮削状态', (tester) async {
    includeSpecials = true;
    useS01Names = true;
    delayedResource = 'plain-1';
    Map<String, Object?> plainDetail() => {
      'list': [
        {
          'vod_id': 'plain-1',
          'vod_name': parent.vodName,
          'vod_play_from': 'baidu',
          'vod_play_url': r'S01E01$baidu@1#S01E03$baidu@3',
        },
      ],
    };
    final detailGate = delayed = Completer<http.Response>();
    addTearDown(() {
      if (!detailGate.isCompleted) {
        detailGate.complete(response(plainDetail()));
      }
    });
    final plainVod = Vod(
      vodId: 'plain-1',
      vodName: parent.vodName,
      extra: const {'media_type': 'tv', 'tmdb_id': 42},
    );
    await showScraped(tester, plainVod);
    expect(state.detailPhase, LoadPhase.loading);
    expect(strip(tester).cards.any((card) => card.title.contains('刮削3')), isTrue);

    final regressions = <String>[];
    void recordSnapshot() {
      final current = state.detailResult?.list.firstOrNull;
      final hasLines = current != null && state.playLinesOf(current).isNotEmpty;
      if (hasLines && (state.tmdb.selectedSeason < 0 || state.tmdb.episodes.isEmpty)) {
        regressions.add('season=${state.tmdb.selectedSeason},episodes=${state.tmdb.episodes.length}');
      }
    }
    state.addListener(recordSnapshot);
    state.tmdb.addListener(recordSnapshot);
    addTearDown(() {
      state.removeListener(recordSnapshot);
      state.tmdb.removeListener(recordSnapshot);
    });

    detailGate.complete(response(plainDetail()));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(state.detailPhase, LoadPhase.ready);
    expect(find.textContaining('季度待定'), findsNothing);
    expect(strip(tester).cards.map((card) => card.number), [1, 3]);
    expect(strip(tester).cards.last.title, contains('刮削3'));
    expect(regressions, isEmpty, reason: '普通站源详情返回时回退到无刮削: $regressions');
  });

  testWidgets('桥接详情不等慢线路就可以看到已加载剧集', (tester) async {
    final gate = delayed = Completer<http.Response>();
    delayedResource = 'quark';
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(state: state, vod: parent),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      calls
          .where((url) => url.queryParameters.containsKey('ids'))
          .map(
            (url) => Uri.parse(url.queryParameters['ids']!).pathSegments.last,
          ),
      ['baidu', 'quark'],
      reason: '第一条已完成，第二条仍在途；保持串行，不提前发第三条',
    );
    expect(gate.isCompleted, isFalse);
    expect(find.byKey(const ValueKey('detail-hero-play')), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pump();
    expect(find.textContaining('baidu01'), findsWidgets);
    expect(find.textContaining('quark（2 集）'), findsNothing);
    expect(find.byKey(const ValueKey('detail-lines-loading')), findsOneWidget);
    expect(state.detailLinesLoading, isTrue);
    final snapshot = state.detailResult!;
    final resolving = state
        .resolvePlayback(
          episodeTarget: 'baidu@2',
          flag: '丫仙女',
          vodId: parent.vodId,
        )
        .then<Object?>((value) => value, onError: (Object error) => error);
    await tester.pump();
    expect(
      calls.where((u) => u.queryParameters.containsKey('play')),
      isEmpty,
      reason: '已加载线路的播放不能和在途分享链详情并发',
    );

    gate.complete(response(detail('quark')));
    expect(await resolving, isA<AppError>());
    await tester.pumpAndSettle();
    expect(find.textContaining('quark（2 集）'), findsOneWidget);
    expect(find.textContaining('uc（2 集）'), findsOneWidget);
    expect(find.textContaining('baidu01'), findsWidgets);
    expect(find.byKey(const ValueKey('detail-lines-loading')), findsNothing);
    expect(state.detailLinesLoading, isFalse);
    expect(
      state.playLinesOf(snapshot.list.first),
      hasLength(1),
      reason: '已发布的快照不会被后续资源原地修改',
    );
    final relevant = calls
        .where(
          (url) =>
              url.queryParameters.containsKey('ids') ||
              url.queryParameters.containsKey('play'),
        )
        .toList();
    expect(
      relevant.map(
        (url) =>
            url.queryParameters['play'] ??
            Uri.parse(url.queryParameters['ids']!).pathSegments.last,
      ),
      ['baidu', 'quark', 'baidu@2', 'uc'],
    );
    expect(relevant[2].queryParameters['flag'], '丫仙女');
  });

  testWidgets('目录加载结束后不再串行阻塞同站的普通播放', (tester) async {
    await state.loadDetail(parent);
    final gate = heldPlay = Completer<http.Response>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response({'code': -1, 'msg': '已结束'}));
    });
    final first = state.resolvePlayback(
      episodeTarget: 'held-first', flag: '丫仙女', vodId: parent.vodId,
    ).then<Object?>((value) => value, onError: (Object error) => error);
    await tester.pump();
    expect(calls.where((url) => url.queryParameters['play'] == 'held-first'), hasLength(1));
    final second = state.resolvePlayback(
      episodeTarget: 'ordinary-second', flag: '丫仙女', vodId: parent.vodId,
    ).then<Object?>((value) => value, onError: (Object error) => error);
    await tester.pump();
    expect(calls.where((url) => url.queryParameters['play'] == 'ordinary-second'), hasLength(1),
        reason: '目录已结束，新的普通播放不能等已过期的旧解析返回');
    gate.complete(response({'code': -1, 'msg': '已结束'}));
    await Future.wait([first, second]);
  });

  testWidgets('同页刷新使排队早播的旧详情快照失效', (tester) async {
    final gate = delayed = Completer<http.Response>();
    delayedResource = 'quark';
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    await tester.pumpWidget(MaterialApp(home: DetailPage(state: state, vod: parent)));
    await tester.pump();
    final previousRun = state.detailLoadTrace!.runId;
    expect(state.detailLinesLoading, isTrue);
    await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
    await tester.pump();
    expect(calls.where((url) => url.queryParameters.containsKey('play')), isEmpty);
    await tester.tap(find.byTooltip('刷新详情'));
    await tester.pump();
    expect(state.detailLoadTrace!.runId, greaterThan(previousRun));
    gate.complete(response(detail('quark')));
    await tester.pumpAndSettle();
    expect(calls.where((url) => url.queryParameters.containsKey('play')), isEmpty,
        reason: '刷新后不派发旧快照的早播请求');
    expect(find.byType(PlayerPage), findsNothing);
  });

  testWidgets('早播不从不完整线路推断跨源种子，也不透传播放器', (tester) async {
    installMediaKitMocks(tester);
    installWindowManagerMocks(tester);
    state.instantPlayback = true;
    sharedEntryUrl = true;
    final gate = delayed = Completer<http.Response>();
    delayedResource = 'quark';
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(
          state: state,
          vod: parent,
          resumeSeed: const ResumeSeed(
            flag: 'foreign',
            episodeId: sharedTarget,
            episodeName: '旧集',
            positionMs: 30000,
            durationMs: 100000,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(state.detailLinesLoading, isTrue);
    await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
    await tester.pump();
    await settlePlayerPage(tester);
    final request = tester.widget<PlayerPage>(find.byType(PlayerPage)).request;
    expect(request.episodeTarget, sharedTarget);
    expect(
      request.startPosition,
      isNull,
      reason: '同一 URL 可能在迟到线路里重复，不得在半份数据上迁移进度',
    );
    expect(request.resumeSeed, isNull, reason: '播放器也不能拿半份线路重新推断同一个跨源种子');
    gate.complete(response(detail('quark')));
    Navigator.of(tester.element(find.byType(PlayerPage))).pop();
    await settlePlayerPage(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('早播不按同名剧集借用迟到线路的本地历史', (tester) async {
    installMediaKitMocks(tester);
    installWindowManagerMocks(tester);
    state.instantPlayback = true;
    sameEpisodeNames = true;
    state.recordProgress(
      vod: parent,
      flag: '丫仙女',
      episodeName: '第1集',
      episodeId: 'quark@1',
      position: const Duration(seconds: 30),
      duration: const Duration(seconds: 100),
    );
    final gate = delayed = Completer<http.Response>();
    delayedResource = 'quark';
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(state: state, vod: parent),
      ),
    );
    await tester.pump();
    expect(state.detailLinesLoading, isTrue);
    await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
    await tester.pump();
    await settlePlayerPage(tester);
    final request = tester.widget<PlayerPage>(find.byType(PlayerPage)).request;
    expect(request.episodeTarget, 'baidu@1');
    expect(
      request.startPosition,
      isNull,
      reason: 'baidu 第1集不应继承 quark 同名集的30秒进度',
    );
    gate.complete(response(detail('quark')));
    Navigator.of(tester.element(find.byType(PlayerPage))).pop();
    await settlePlayerPage(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('退出后取消尚未发出的排队播放，不占用新请求', (tester) async {
    final gate = delayed = Completer<http.Response>();
    delayedResource = 'quark';
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    final loading = state.loadDetail(parent);
    await tester.pump();
    var active = true;
    final play = state
        .resolvePlayback(
          episodeTarget: 'baidu@2',
          flag: '丫仙女',
          vodId: parent.vodId,
          isCurrent: () => active,
        )
        .then<Object?>((value) => value, onError: (Object error) => error);
    await tester.pump();
    expect(
      calls.where((url) => url.queryParameters.containsKey('play')),
      isEmpty,
    );
    active = false;
    state.clearDetail();
    gate.complete(response(detail('quark')));
    await loading;
    expect(await play, isNull);
    expect(
      state
          .siteHealth()
          .singleWhere((row) => row.siteKey == 'bridge')
          .playTotal,
      0,
      reason: '尚未派发的取消不应降低站点播放成功率',
    );
    expect(
      calls.where((url) => url.queryParameters.containsKey('play')),
      isEmpty,
      reason: '排队期间失去页面归属，不能再给网关发送播放',
    );
  });

  testWidgets('渐进进度观察者失败不妨碍其他线路加载', (tester) async {
    final result = await state.siteService!.folderDetail(
      state.selectedSite!,
      parent,
      onProgress: (_) => throw StateError('observer failure'),
    );
    expect(state.playLinesOf(result.value.list.single), hasLength(3));
    expect(
      calls.where((url) => url.queryParameters.containsKey('ids')),
      hasLength(3),
    );
  });

  testWidgets('渐进加载期间退出不会追加线路或继续第三条请求', (tester) async {
    final gate = delayed = Completer<http.Response>();
    delayedResource = 'quark';
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(response(detail('quark')));
    });
    final pending = state.loadDetail(parent);
    await tester.pump();
    expect(state.detailLinesLoading, isTrue);
    expect(state.playLinesOf(state.detailResult!.list.single), hasLength(1));
    state.clearDetail();
    gate.complete(response(detail('quark')));
    await pending;
    expect(state.detailResult, isNull);
    expect(state.selectedVod, isNull);
    expect(
      calls.where((u) => u.queryParameters.containsKey('ids')),
      hasLength(2),
    );
  });

  for (final manual in [false, true]) {
    testWidgets('渐进线路不提前抢占历史，手动选择优先=$manual', (tester) async {
      final gate = delayed = Completer<http.Response>();
      delayedResource = 'quark';
      addTearDown(() {
        if (!gate.isCompleted) gate.complete(response(detail('quark')));
      });
      tester.view.physicalSize = const Size(1400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(
            state: state,
            vod: parent,
            historyFlag: '丫仙女',
            historyEpisodeId: 'quark@2',
          ),
        ),
      );
      await tester.pump();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
      await tester.pump();
      expect(find.textContaining('baidu01'), findsWidgets);
      expect(find.textContaining('quark02'), findsNothing);
      if (manual) {
        await tester.tap(find.textContaining('baidu（2 集）'));
        await tester.pump();
      }
      gate.complete(response(detail('quark')));
      await tester.pumpAndSettle();
      expect(find.textContaining(manual ? 'baidu01' : 'quark02'), findsWidgets);
      expect(find.textContaining(manual ? 'quark02' : 'baidu01'), findsNothing);
    });
  }

  testWidgets('一个资源失败仍展示其余线路，刷新详情可重试', (tester) async {
    failures.add('baidu');
    await openDetail(tester);
    expect(state.detailPhase, LoadPhase.ready);
    expect(state.playLinesOf(state.selectedVod!).length, 2);
    expect(find.textContaining('quark（2 集）'), findsOneWidget);
    expect(find.textContaining('uc（2 集）'), findsOneWidget);
    expect(state.detailError?.userMessage, contains('baidu'));
    expect(state.log.export(), contains('baidu'));
    failures.clear();
    await tester.tap(find.byTooltip('刷新详情'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(state.detailError, isNull);
    expect(find.textContaining('baidu（2 集）'), findsOneWidget);
  });

  testWidgets('全部资源失败显示详情错误，不伪装成成功的空目录', (tester) async {
    failures.addAll(['baidu', 'quark', 'uc']);
    await openDetail(tester);
    expect(state.detailPhase, LoadPhase.failed);
    expect(state.detailError, isNotNull);
    expect(state.detailResult, isNull);
    expect(find.textContaining('选择资源'), findsNothing);
    expect(calls.where((u) => u.queryParameters.containsKey('play')), isEmpty);
  });

  testWidgets('离开详情后停止后续资源展开，晚到响应不写回', (tester) async {
    delayed = Completer<http.Response>();
    final pending = state.loadDetail(parent);
    await tester.pump();
    expect(calls.where((u) => u.queryParameters.containsKey('ids')).length, 1);
    state.clearDetail();
    delayed!.complete(response(detail('baidu')));
    await pending;
    expect(state.detailResult, isNull);
    expect(state.selectedVod, isNull);
    expect(calls.where((u) => u.queryParameters.containsKey('ids')).length, 1);
  });
}
