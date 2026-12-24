import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_ratings.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/detail_rating_service.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/imdb_rating_service.dart';
import 'package:webhtv_pc/services/mdblist_service.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_enrichment_service.dart';
import 'package:webhtv_pc/services/tmdb_identity_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/detail_ratings_section.dart';
import 'package:webhtv_pc/ui/tmdb_detail_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

const _settings = TmdbConfig(apiKey: 'fixture');
const _playUrl =
    '第1集\$https://fixture.test/1.mp4#第2集\$https://fixture.test/2.mp4';

final _vodA = Vod(
  vodId: 'source-a',
  vodName: '甲作品',
  vodContent: '甲的简介。',
  vodPlayFrom: '高清线路',
  vodPlayUrl: _playUrl,
);

final _vodB = Vod(
  vodId: 'source-b',
  vodName: '乙作品',
  vodContent: '乙的简介。',
  vodPlayFrom: '高清线路',
  vodPlayUrl: _playUrl,
);

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// 真实 [ImdbRatingService] + 受控传输：按 imdb_id 给分，并记录实际查过的编号。
http.Client _imdbClient(Map<String, String> ratings, List<String> requested) =>
    MockClient((request) async {
      final body = request.body;
      final id =
          RegExp(r'tt\d{7,}').firstMatch(body)?.group(0) ??
          RegExp(r'tt\d{7,}').firstMatch(request.url.toString())?.group(0) ??
          '';
      requested.add(id);
      final value = double.tryParse(ratings[id] ?? '');
      return _json({
        'data': {
          'title': value == null
              ? null
              : {
                  'ratingsSummary': {
                    'aggregateRating': value,
                    'voteCount': 12345,
                  },
                },
        },
      });
    });

Map<String, Object?> _detailFixture(
  int id,
  String title,
  String imdbId,
  double voteAverage,
) => {
  'id': id,
  'title': title,
  'original_title': '$title Original',
  'overview': '$title 的 TMDB 简介。',
  'release_date': '2024-01-01',
  'vote_average': voteAverage,
  'runtime': 108,
  // 真实 TMDB 详情带 append=external_ids；IMDb 分只能按它换编号。
  'external_ids': {'imdb_id': imdbId},
  'translations': {
    'translations': [
      {
        'iso_639_1': 'en',
        'data': {'title': title},
      },
    ],
  },
};

/// 受控 TMDB：按标题命中详情，详情响应里的 external_ids 决定 IMDb 编号。
http.Client _tmdbClient(Map<int, Map<String, Object?>> details) =>
    MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/search/multi')) {
        final query = request.url.queryParameters['query'] ?? '';
        final id = details.entries
            .firstWhere(
              (entry) => query.contains(entry.value['title']! as String),
              orElse: () => details.entries.first,
            )
            .key;
        return _json({
          'results': [
            {
              'id': id,
              'media_type': 'movie',
              'title': details[id]!['title'],
              'release_date': '2024-01-01',
            },
          ],
        });
      }
      if (path.endsWith('/videos')) return _json({'results': <Object>[]});
      final matched = RegExp(r'/(?:movie|tv)/(\d+)').firstMatch(path);
      final id = int.tryParse(matched?.group(1) ?? '') ?? details.keys.first;
      return _json(details[id] ?? details.values.first);
    });

/// 旧链路（DetailRatingService）的受控实现：不发网络，只给固定值。
class _ScriptedRatings implements DetailRatingService {
  _ScriptedRatings(this.values);

  final DetailRatingValues values;
  int calls = 0;
  final List<String> seenMdblistKeys = [];

  @override
  Future<DetailRatingValues> fetch(
    DetailRatingRequest request, {
    required String omdbApiKey,
    String mdblistApiKey = '',
  }) async {
    calls++;
    seenMdblistKeys.add(mdblistApiKey);
    return values;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FixtureState extends AppState {
  _FixtureState({
    required Directory dir,
    required this._tmdbState,
    required TmdbService tmdbService,
    required this._legacyRatings,
    TmdbConfig config = _settings,
    ExternalMetaService? external,
  }) : _tmdbService = tmdbService,
       _tmdbConfig = config,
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
         tmdbService: tmdbService,
         externalMetaService: external,
       );

  final TmdbState _tmdbState;
  final TmdbService _tmdbService;
  final DetailRatingService _legacyRatings;
  TmdbConfig _tmdbConfig;
  final List<String> openedUrls = [];

  @override
  TmdbConfig get tmdbConfig => _tmdbConfig;

  void setTmdbConfigForTest(TmdbConfig config) {
    _tmdbConfig = config;
    notifyListeners();
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    openedUrls.add(url);
    return true;
  }

  @override
  TmdbState get tmdb => _tmdbState;

  @override
  TmdbService get tmdbService => _tmdbService;

  @override
  DetailRatingService get detailRatingService => _legacyRatings;

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}
}

class _Harness {
  _Harness({
    required this.state,
    required this.tmdb,
    required this.requests,
    required this.ratings,
  });

  final _FixtureState state;
  final TmdbState tmdb;
  final List<String> requests;
  final _ScriptedRatings ratings;
}

/// 挂载真实 DetailPage：真实 AppState/评分管线 + 受控 HTTP。
Future<_Harness> _pumpDetail(
  WidgetTester tester, {
  required Vod vod,
  required Vod loadFor,
  required http.Client tmdbClient,
  required _ScriptedRatings ratings,
  required Map<String, String> imdbRatings,
}) async {
  tester.view.physicalSize = const Size(1280, 950);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final dir = Directory.systemTemp.createTempSync('imdb-detail');
  final requests = <String>[];
  final imdb = ImdbRatingService(
    // 零存活期：重新打开 IMDb 源时必须真的再查一次（否则断言看到的是缓存）。
    cacheTtl: Duration.zero,
    client: _imdbClient(imdbRatings, requests),
  );
  final service = TmdbService(config: () => _settings, client: tmdbClient);
  final tmdb = TmdbState(
    config: () => _settings,
    service: service,
    identityService: TmdbIdentityService(
      config: () => _settings,
      service: service,
      store: InMemoryTmdbMatchStore(),
    ),
    seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
    enrichmentService: TmdbEnrichmentService(
      service: service,
      config: () => _settings,
    ),
  );
  late _FixtureState state;
  final external = ExternalMetaService(
    enabled: () => state.externalMetaEnabled,
    pipeline: () => state.metaPipeline,
    imdbRating: (imdbId) => imdb.byImdbId(imdbId),
  );
  state = _FixtureState(
    dir: dir,
    tmdbState: tmdb,
    tmdbService: service,
    legacyRatings: ratings,
    external: external,
  );
  addTearDown(() {
    state.dispose();
    tmdb.dispose();
    service.close();
    imdb.close();
    deleteTempDirBestEffortSync(dir);
  });

  await tester.runAsync(state.bootstrap);
  await tmdb.loadForVod(loadFor, siteKey: 'current', siteName: '当前站源');
  state.seedDetailForTest(vod: vod);

  final theme = buildAppTheme(Brightness.dark);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
      ),
      home: DetailPage(state: state, vod: vod),
    ),
  );
  await _settleIo(tester);
  return _Harness(
    state: state,
    tmdb: tmdb,
    requests: requests,
    ratings: ratings,
  );
}

Future<void> _settleIo(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
}

List<String> _ratingLabels(WidgetTester tester) => tester
    .widgetList<TagChip>(
      find.descendant(
        of: find.byKey(const ValueKey('detail-rating-tags')),
        matching: find.byType(TagChip),
      ),
    )
    .map((chip) => chip.label)
    .toList();

Finder _imdbInRatingRow() => find.descendant(
  of: find.byKey(const ValueKey('detail-rating-tags')),
  matching: find.textContaining('IMDb'),
);

void main() {
  setUpAll(() async {
    await loadFixtureFonts();
  });

  testWidgets(
    'pipeline IMDb score replaces the legacy duplicate in place and follows the source switch',
    (tester) async {
      final harness = await _pumpDetail(
        tester,
        vod: _vodA,
        loadFor: _vodA,
        tmdbClient: _tmdbClient({
          21: _detailFixture(21, _vodA.vodName, 'tt1234567', 8.4),
        }),
        ratings: _ScriptedRatings(
          const DetailRatingValues(
            doubanRating: 8.8,
            imdb: '8.4',
            rottenTomatoes: '91%',
            metacritic: '82/100',
          ),
        ),
        imdbRatings: const {'tt1234567': '8.1'},
      );

      expect(harness.ratings.calls, greaterThan(0), reason: '旧链路应确实给出过 IMDb 分');
      expect(harness.requests, ['tt1234567']);
      // 同一个 IMDb 只出现一次，且用的是管线分；站名顺序保持固定。
      expect(_ratingLabels(tester), [
        'TMDB 8.4',
        '豆瓣 8.8',
        'IMDb 8.1',
        '烂番茄 91%',
        'Metacritic 82/100',
      ]);
      expect(find.text('IMDb 8.4'), findsNothing);
      expect(find.text('IMDb 8.1'), findsOneWidget);
      expect(harness.state.imdbRatingEnabled, isTrue);
      expect(
        tester.getBottomLeft(find.text('IMDb 8.1')).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('tmdb-detail-hero-overview')))
              .dy,
        ),
        reason: '评分行在简介上方',
      );

      await tester.runAsync(
        () => harness.state.setMetaPipeline(
          harness.state.metaPipeline.toggleSource(
            MetaField.rating,
            MetaSourceKind.imdb,
          ),
        ),
      );
      await _settleIo(tester);
      expect(harness.state.imdbRatingEnabled, isFalse);
      expect(_imdbInRatingRow(), findsNothing, reason: '停用 IMDb 源后旧链路的分也不得残留');
      expect(_ratingLabels(tester), [
        'TMDB 8.4',
        '豆瓣 8.8',
        '烂番茄 91%',
        'Metacritic 82/100',
      ]);
      expect(harness.requests, ['tt1234567'], reason: '停用后不得再发 IMDb 请求');

  await tester.runAsync(
    () => harness.state.setMetaPipeline(
      harness.state.metaPipeline.toggleSource(
        MetaField.rating,
        MetaSourceKind.imdb,
      ),
    ),
  );
  await _settleIo(tester);
  // 重新启用后 IMDb 位于 MetaField.rating 末尾，详情页严格跟随用户设置顺序。
  expect(_ratingLabels(tester), [
    'TMDB 8.4',
    '豆瓣 8.8',
    '烂番茄 91%',
    'Metacritic 82/100',
    'IMDb 8.1',
  ]);
      expect(harness.requests, ['tt1234567', 'tt1234567']);
      expect(harness.state.imdbRatingEnabled, isTrue);

      // 总开关关闭：IMDb 不请求、不显示（旧链路的分一并隐藏）。
      await tester.runAsync(
        () => harness.state.setExternalMetaEnabled(false),
      );
      await _settleIo(tester);
      expect(_imdbInRatingRow(), findsNothing);
      expect(_ratingLabels(tester), [
        'TMDB 8.4',
        '豆瓣 8.8',
        '烂番茄 91%',
        'Metacritic 82/100',
      ]);
      expect(harness.requests.length, 2);
      expect(harness.state.imdbRatingEnabled, isFalse);

      await tester.runAsync(() => harness.state.setExternalMetaEnabled(true));
      await _settleIo(tester);
      expect(find.text('IMDb 8.1'), findsOneWidget);
      expect(harness.requests, ['tt1234567', 'tt1234567', 'tt1234567']);
      expect(harness.state.imdbRatingEnabled, isTrue);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  testWidgets(
    'late TMDB external_ids triggers an IMDb lookup for this work only',
    (tester) async {
      final harness = await _pumpDetail(
        tester,
        vod: _vodB,
        // 先让全局 TMDB 状态停在上一部作品上：本页首帧不得借用它的 imdb_id。
        loadFor: _vodA,
        tmdbClient: _tmdbClient({
          21: _detailFixture(21, _vodA.vodName, 'tt0000001', 8.4),
          22: _detailFixture(22, _vodB.vodName, 'tt0000002', 7.9),
        }),
        ratings: _ScriptedRatings(DetailRatingValues.empty),
        imdbRatings: const {'tt0000001': '8.1', 'tt0000002': '7.3'},
      );

      expect(harness.tmdb.belongsTo(_vodA.vodId), isTrue);
      expect(find.byKey(const ValueKey('detail-rating-tags')), findsNothing);
      expect(
        harness.requests,
        isEmpty,
        reason: '上一部作品的 tt0000001 不得被本页评分查询使用',
      );

      await harness.tmdb.loadForVod(
        _vodB,
        siteKey: 'current',
        siteName: '当前站源',
      );
      await _settleIo(tester);

      expect(harness.tmdb.belongsTo(_vodB.vodId), isTrue);
      expect(harness.requests, ['tt0000002']);
      expect(find.text('IMDb 7.3'), findsOneWidget);
      expect(find.text('IMDb 8.1'), findsNothing);
      expect(_ratingLabels(tester), ['TMDB 7.9', 'IMDb 7.3']);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  testWidgets(
    'MDBList multi-platform scores render in pipeline order, respond to hide/reorder/mode/key changes, and expose direct links',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 950);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final dir = Directory.systemTemp.createTempSync('mdblist-detail');
      final seenKeys = <String>[];
      final mdblistClient = MockClient((request) async {
        final key = request.url.queryParameters['apikey'] ?? '';
        seenKeys.add(key);
        return _json({
          'score': key == 'mdb-key-2' ? 92 : 86,
          'ids': {
            'trakt': '100',
            'imdb': 'tt1234567',
            'mal': 5114,
          },
          'ratings': [
            {'source': 'imdb', 'value': 8.3, 'votes': 2400000},
            {
              'source': 'tomatoes',
              'value': 91,
              'votes': 320,
              'url': '/m/jia_work',
            },
            {'source': 'popcorn', 'value': 94, 'votes': 50000},
            {
              'source': 'metacritic',
              'value': 82,
              'votes': 60,
              'url': '/movie/jia-work',
            },
            {
              'source': 'trakt',
              'value': 80,
              'votes': 15000,
              'url': 'https://trakt.tv/movies/jia-work',
            },
            {
              'source': 'letterboxd',
              'value': 4.1,
              'votes': 88000,
              'url': 'https://letterboxd.com/film/jia-work/',
            },
            {
              'source': 'myanimelist',
              'value': 8.8,
              'votes': 120000,
              'url': 'https://myanimelist.net/anime/5114',
            },
            {
              'source': 'rogerebert',
              'value': 3.5,
              'url': 'https://www.rogerebert.com/reviews/jia-work',
            },
          ],
        });
      });
      final mdblist = MdblistService(client: mdblistClient);
      final tmdbClient = _tmdbClient({
        21: _detailFixture(21, _vodA.vodName, 'tt1234567', 8.4),
      });
      const initialConfig = TmdbConfig(
        apiKey: 'fixture',
        mdblistApiKey: 'mdb-key-1',
      );
      final service = TmdbService(
        config: () => initialConfig,
        client: tmdbClient,
      );
      final tmdb = TmdbState(
        config: () => initialConfig,
        service: service,
        identityService: TmdbIdentityService(
          config: () => initialConfig,
          service: service,
          store: InMemoryTmdbMatchStore(),
        ),
        seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
        enrichmentService: TmdbEnrichmentService(
          service: service,
          config: () => initialConfig,
        ),
      );
      late _FixtureState state;
      final ratingService = DetailRatingService(
        mdblist: mdblist,
        douban: ({required title, required mediaType, required year}) async =>
            8.9,
        enabledRatingSources: () => state.enabledDetailRatingSources,
      );
      final external = ExternalMetaService(
        enabled: () => state.externalMetaEnabled,
        pipeline: () => state.metaPipeline,
      );
      state = _FixtureState(
        dir: dir,
        tmdbState: tmdb,
        tmdbService: service,
        legacyRatings: ratingService,
        config: initialConfig,
        external: external,
      );
      addTearDown(() {
        state.dispose();
        tmdb.dispose();
        service.close();
        ratingService.close();
        mdblist.close();
        deleteTempDirBestEffortSync(dir);
      });

      await tester.runAsync(state.bootstrap);
      await tmdb.loadForVod(_vodA, siteKey: 'current', siteName: '当前站源');
      state.seedDetailForTest(vod: _vodA);

      final theme = buildAppTheme(Brightness.dark);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
          ),
          home: DetailPage(state: state, vod: _vodA),
        ),
      );
      await _settleIo(tester);

      expect(seenKeys, ['mdb-key-1']);
      expect(_ratingLabels(tester), [
        'TMDB 8.4',
        '豆瓣 8.9',
        'IMDb 8.3',
        '烂番茄 91%',
        '爆米花 94%',
        'Metacritic 82/100',
        'Trakt 80%',
        'Letterboxd 4.1/5',
        'MAL 8.8',
        'RogerEbert 3.5/4',
        'MDBList 8.6',
      ]);

      // 自定义排序并关闭 Letterboxd：评分标签跟随排序与隐藏，页尾外链保留 Letterboxd 入口。
      await tester.runAsync(
        () => state.setMetaPipeline(
          state.metaPipeline.withRule(
            const MetaFieldRule(
              field: MetaField.rating,
              mode: MetaFieldMode.aggregate,
              order: [
                MetaSourceKind.mdblist,
                MetaSourceKind.trakt,
                MetaSourceKind.tmdb,
                MetaSourceKind.imdb,
              ],
            ),
          ),
        ),
      );
      await _settleIo(tester);

      expect(_ratingLabels(tester), [
        'MDBList 8.6',
        'Trakt 80%',
        'TMDB 8.4',
        'IMDb 8.3',
      ]);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('detail-rating-tags')),
          matching: find.textContaining('Letterboxd'),
        ),
        findsNothing,
      );
      // 滚动到页尾外链区验证外链顺延保留并可打开。
      final scrollView = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView).first,
      );
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byWidget(scrollView),
          matching: find.byType(Scrollable),
        ).first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await _settleIo(tester);
      expect(find.byType(DetailRatingsSection), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-ratings-mdblist')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-ratings-trakt')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-ratings-letterboxd')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('detail-ratings-trakt')));
      await tester.tap(find.byKey(const ValueKey('detail-ratings-trakt')));
      await tester.pump();
      expect(state.openedUrls.last, 'https://trakt.tv/movies/jia-work');
      await tester.ensureVisible(
        find.byKey(const ValueKey('detail-ratings-letterboxd')),
      );
      await tester.tap(find.byKey(const ValueKey('detail-ratings-letterboxd')));
      await tester.pump();
      expect(state.openedUrls.last, 'https://letterboxd.com/film/jia-work/');
      scrollable.position.jumpTo(0);
      await _settleIo(tester);

      // 切换到优先模式：只展示顺序中的第一个有效评分（MDBList）。
      await tester.runAsync(
        () => state.setMetaPipeline(
          state.metaPipeline.withRule(
            const MetaFieldRule(
              field: MetaField.rating,
              mode: MetaFieldMode.priority,
              order: [
                MetaSourceKind.mdblist,
                MetaSourceKind.trakt,
                MetaSourceKind.tmdb,
              ],
            ),
          ),
        ),
      );
      await _settleIo(tester);
      expect(_ratingLabels(tester), ['MDBList 8.6']);

      // 更换 mdblistApiKey 后立即触发重查并刷新评分。
      state.setTmdbConfigForTest(
        const TmdbConfig(apiKey: 'fixture', mdblistApiKey: 'mdb-key-2'),
      );
      await _settleIo(tester);
      expect(seenKeys.last, 'mdb-key-2');
      expect(_ratingLabels(tester), ['MDBList 9.2']);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  testWidgets(
    'TmdbDetailPage passes mdblistApiKey, refreshes on key update, and honors ratingSourceOrder/ratingMode',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 950);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final tmdbClient = _tmdbClient({
        21: _detailFixture(21, _vodA.vodName, 'tt1234567', 8.4),
      });
      final service = TmdbService(config: () => _settings, client: tmdbClient);
      final seenKeys = <String>[];
      final mdblist = MdblistService(
        client: MockClient((request) async {
          final key = request.url.queryParameters['apikey'] ?? '';
          seenKeys.add(key);
          return _json({
            'score': key == 'mdb-v2' ? 91 : 85,
            'ratings': [
              {'source': 'letterboxd', 'value': 4.2, 'votes': 12000},
              {'source': 'imdb', 'value': 8.3, 'votes': 500000},
            ],
          });
        }),
      );
      final ratingService = DetailRatingService(mdblist: mdblist);
      addTearDown(() {
        service.close();
        ratingService.close();
        mdblist.close();
      });

      final identity = TmdbIdentity.of(TmdbMediaType.movie, 21)!;
      final theme = buildAppTheme(Brightness.dark);
      Widget buildPage({
        required String mdblistApiKey,
        required List<RatingSource> order,
        MetaFieldMode mode = MetaFieldMode.aggregate,
      }) => MaterialApp(
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
        ),
        home: TmdbDetailPage(
          service: service,
          identity: identity,
          ratingService: ratingService,
          mdblistApiKey: mdblistApiKey,
          ratingSourceOrder: order,
          ratingMode: mode,
        ),
      );

      await tester.pumpWidget(
        buildPage(
          mdblistApiKey: 'mdb-v1',
          order: const [
            RatingSource.letterboxd,
            RatingSource.mdblist,
            RatingSource.tmdb,
          ],
        ),
      );
      await _settleIo(tester);
      expect(seenKeys, ['mdb-v1']);
      expect(_ratingLabels(tester), [
        'Letterboxd 4.2/5',
        'MDBList 8.5',
        'TMDB 8.4',
      ]);

      // 更新 mdblistApiKey 并切换到 priority 模式。
      await tester.pumpWidget(
        buildPage(
          mdblistApiKey: 'mdb-v2',
          order: const [
            RatingSource.mdblist,
            RatingSource.letterboxd,
            RatingSource.tmdb,
          ],
          mode: MetaFieldMode.priority,
        ),
      );
      await _settleIo(tester);
      expect(seenKeys, ['mdb-v1', 'mdb-v2']);
      expect(_ratingLabels(tester), ['MDBList 9.1']);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );
}
