/// TmdbIdentityService 同名真人剧/动漫/连载消歧与自动缓存守卫测试。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/tmdb_enrichment_service.dart';
import 'package:webhtv_pc/services/tmdb_identity_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';

TmdbConfig _config({bool smartMatch = true}) =>
    TmdbConfig(enabled: true, apiKey: 'test-key', smartMatch: smartMatch);

Map<String, Object?> _tvSearchResult({
  required int id,
  required String name,
  String firstAirDate = '',
  List<int> genreIds = const [],
  double voteAverage = 8.0,
}) => {
  'id': id,
  'media_type': 'tv',
  'name': name,
  'first_air_date': firstAirDate,
  'vote_average': voteAverage,
  'original_language': 'zh',
  'origin_country': ['CN'],
  'genre_ids': genreIds,
};

Map<String, Object?> _movieSearchResult({
  required int id,
  required String title,
  String releaseDate = '',
  List<int> genreIds = const [],
}) => {
  'id': id,
  'media_type': 'movie',
  'title': title,
  'release_date': releaseDate,
  'vote_average': 8.0,
  'original_language': 'zh',
  'genre_ids': genreIds,
};

Map<String, Object?> _tvDetail({
  required int id,
  required String name,
  required int totalEpisodes,
  required String status,
  required bool inProduction,
  required List<int> genreIds,
  required List<int> seasonCounts,
  String firstAirDate = '',
  String lastAirDate = '',
  List<String> castNames = const [],
}) => {
  'id': id,
  'name': name,
  'original_name': name,
  'number_of_episodes': totalEpisodes,
  'status': status,
  'in_production': inProduction,
  if (firstAirDate.isNotEmpty) 'first_air_date': firstAirDate,
  if (lastAirDate.isNotEmpty) 'last_air_date': lastAirDate,
  'origin_country': ['CN'],
  'genres': [
    for (final gid in genreIds) {'id': gid, 'name': gid == 16 ? '动画' : '剧情'},
  ],
  'seasons': [
    for (var i = 0; i < seasonCounts.length; i++)
      {'season_number': i + 1, 'episode_count': seasonCounts[i]},
  ],
  if (castNames.isNotEmpty)
    'credits': {
      'cast': [
        for (var i = 0; i < castNames.length; i++)
          {'id': i + 1, 'name': castNames[i]},
      ],
      'crew': const [],
    },
};

List<VodPlayLine> _lines(int count, {String flag = '正片'}) => count <= 0
    ? const []
    : [
        VodPlayLine(
          flag: flag,
          episodes: [
            for (var i = 1; i <= count; i++)
              VodEpisode(name: '第$i集', url: 'u$i'),
          ],
        ),
      ];

http.Client _fakeClient({
  required List<Map<String, Object?>> searchResults,
  required Map<String, Map<String, Object?>> details,
  List<Uri>? requests,
}) => MockClient((request) async {
  requests?.add(request.url);
  final path = request.url.path;
  if (path.endsWith('/search/multi')) {
    return http.Response(
      jsonEncode({'results': searchResults}),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
  for (final entry in details.entries) {
    if (path.endsWith(entry.key)) {
      return http.Response(
        jsonEncode(entry.value),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
  }
  return http.Response('{}', 404);
});

void main() {
  _reviewRegressions();
  group('TmdbIdentityService 同名真人剧与动漫自动匹配', () {
    test('无分类无年份时通过集数强区分 140 集连载动漫与 30 集完结真人剧', () async {
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18, 10765],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16, 10759],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18, 10765],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 145,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16, 10759],
            seasonCounts: const [21, 55, 48, 21],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: InMemoryTmdbMatchStore(),
      );
      final outcome = await service.match(
        TmdbMatchRequest(
          siteKey: 'bili',
          vodId: 'v1',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          vodRemarks: '更新至第140集',
          playLines: _lines(140),
        ),
      );
      expect(outcome.item?.tmdbId, 106449);
    });

    test('显式动漫分类即使集数较少也优先命中动画条目', () async {
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 145,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16],
            seasonCounts: const [145],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: InMemoryTmdbMatchStore(),
      );
      final outcome = await service.match(
        TmdbMatchRequest(
          siteKey: 'site',
          vodId: 'v2',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          vodTypeName: '国产动漫',
          vodRemarks: '更新至第3集',
          playLines: _lines(3),
        ),
      );
      expect(outcome.item?.tmdbId, 106449);
    });

    test('连载初期与相近集数存在动画/真人冲突时判歧义不盲猜', () async {
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 101,
            name: '同名作品',
            firstAirDate: '2025-01-01',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 202,
            name: '同名作品',
            firstAirDate: '2024-01-01',
            genreIds: const [16],
          ),
        ],
        details: {
          '/tv/101': _tvDetail(
            id: 101,
            name: '同名作品',
            totalEpisodes: 24,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [24],
          ),
          '/tv/202': _tvDetail(
            id: 202,
            name: '同名作品',
            totalEpisodes: 26,
            status: 'Ended',
            inProduction: false,
            genreIds: const [16],
            seasonCounts: const [26],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: InMemoryTmdbMatchStore(),
      );
      final early = await service.match(
        TmdbMatchRequest(
          siteKey: 's',
          vodId: 'early',
          sourceTitle: '同名作品',
          vodName: '同名作品',
          vodTypeName: '剧集',
          vodRemarks: '更新至第6集',
          playLines: _lines(6),
        ),
      );
      expect(early.result, isA<TmdbMatchMiss>());
      expect((early.result as TmdbMatchMiss).reason, TmdbMissReason.ambiguous);

      final close = await service.match(
        TmdbMatchRequest(
          siteKey: 's',
          vodId: 'close',
          sourceTitle: '同名作品',
          vodName: '同名作品',
          vodTypeName: '剧集',
          playLines: _lines(25),
        ),
      );
      expect(close.result, isA<TmdbMatchMiss>());
      expect((close.result as TmdbMatchMiss).reason, TmdbMissReason.ambiguous);
    });

    test('智能模式下站源带 2025/2026 更新年仍能找回持续连载的 2020 老番，真人剧命中 2025', () async {
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18, 10765],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16, 10759],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18, 10765],
            seasonCounts: const [30],
            firstAirDate: '2025-07-27',
            lastAirDate: '2025-08-15',
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 204,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16, 10759],
            seasonCounts: const [21, 55, 48, 80],
            firstAirDate: '2020-07-25',
            lastAirDate: '2026-12-01',
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(smartMatch: true),
        service: TmdbService(
          config: () => _config(smartMatch: true),
          client: client,
        ),
        store: InMemoryTmdbMatchStore(),
      );

      final anime2025 = await service.match(
        TmdbMatchRequest(
          siteKey: 's1',
          vodId: 'a2025',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          vodTypeName: '国产动漫',
          vodRemarks: '更新至第204集',
          vodYear: '2025',
          playLines: _lines(204),
        ),
      );
      expect(anime2025.item?.tmdbId, 106449);

      final anime2026 = await service.match(
        TmdbMatchRequest(
          siteKey: 's2',
          vodId: 'a2026',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          vodRemarks: '更新至第204集',
          vodYear: '2026',
          playLines: _lines(204),
        ),
      );
      expect(anime2026.item?.tmdbId, 106449);

      final live2025 = await service.match(
        TmdbMatchRequest(
          siteKey: 's3',
          vodId: 'l2025',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          vodTypeName: '电视剧',
          vodRemarks: '30集全',
          vodYear: '2025',
          playLines: _lines(30),
        ),
      );
      expect(live2025.item?.tmdbId, 243224);
    });

    test('严格模式不把更新年当作首播年，且已完结老番不会仅靠类型覆盖 2025 冲突源', () async {
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 211,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16],
            seasonCounts: const [211],
            firstAirDate: '2020-07-25',
            lastAirDate: '2026-12-01',
          ),
        },
      );
      final strict = TmdbIdentityService(
        config: () => _config(smartMatch: false),
        service: TmdbService(
          config: () => _config(smartMatch: false),
          client: client,
        ),
        store: InMemoryTmdbMatchStore(),
      );
      expect(
        (await strict.match(
          TmdbMatchRequest(
            siteKey: 's',
            vodId: 'v',
            sourceTitle: '凡人修仙传',
            vodName: '凡人修仙传',
            vodTypeName: '动漫',
            vodRemarks: '更新至204话',
            vodYear: '2025',
            playLines: _lines(204),
          ),
        )).item,
        isNull,
      );

      final oldEndedClient = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 2,
            name: '同名作品',
            firstAirDate: '2025-01-01',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 1,
            name: '同名作品',
            firstAirDate: '2002-01-01',
            genreIds: const [16],
          ),
        ],
        details: {
          '/tv/1': _tvDetail(
            id: 1,
            name: '同名作品',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [16],
            seasonCounts: const [30],
            firstAirDate: '2002-01-01',
            lastAirDate: '2002-06-01',
          ),
          '/tv/2': _tvDetail(
            id: 2,
            name: '同名作品',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
            firstAirDate: '2025-01-01',
            lastAirDate: '2025-06-01',
          ),
        },
      );
      final smart = TmdbIdentityService(
        config: () => _config(smartMatch: true),
        service: TmdbService(
          config: () => _config(smartMatch: true),
          client: oldEndedClient,
        ),
        store: InMemoryTmdbMatchStore(),
      );
      expect(
        (await smart.match(
          TmdbMatchRequest(
            siteKey: 's',
            vodId: 'old',
            sourceTitle: '同名作品',
            vodName: '同名作品',
            vodTypeName: '动漫',
            vodRemarks: '全30集',
            vodYear: '2025',
            playLines: _lines(30),
          ),
        )).item,
        isNull,
      );
    });

    test('不兼容自动缓存被拦截并重匹配，手动缓存始终保留且零请求', () async {
      final store = InMemoryTmdbMatchStore();
      const liveItem = TmdbItem(
        tmdbId: 243224,
        mediaType: TmdbMediaType.tv,
        title: '凡人修仙传',
        subtitle: '2025',
        genreIds: [18, 10765],
      );
      store.putManual(
        siteKey: 'bili',
        vodId: 'auto1',
        sourceTitles: ['另一条线'],
        item: const TmdbItem(
          tmdbId: 88,
          mediaType: TmdbMediaType.tv,
          title: '另一部剧',
        ),
        matchedAt: 1,
      );
      store.putAuto(
        siteKey: 'bili',
        vodId: 'auto1',
        sourceTitle: '凡人修仙传',
        item: liveItem,
        matchedAt: 2,
      );
      final requests = <Uri>[];
      final client = _fakeClient(
        requests: requests,
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18, 10765],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16, 10759],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18, 10765],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 204,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16, 10759],
            seasonCounts: const [21, 55, 48, 80],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: store,
      );

      // 自动缓存：发现 30 集完结真人剧与 204 集源不兼容 → 丢弃并重匹配为动漫 106449
      final autoOutcome = await service.match(
        TmdbMatchRequest(
          siteKey: 'bili',
          vodId: 'auto1',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          playLines: _lines(204),
        ),
      );
      expect(autoOutcome.item?.tmdbId, 106449);
      expect(
        requests
            .map((uri) => uri.path)
            .any((path) => path.endsWith('/search/multi')),
        isTrue,
      );
      expect(
        store
            .find(siteKey: 'bili', vodId: 'auto1', sourceTitle: '凡人修仙传')
            ?.identity
            .tmdbId,
        106449,
      );
      expect(
        store
            .find(siteKey: 'bili', vodId: 'auto1', sourceTitle: '另一条线')
            ?.isManual,
        isTrue,
        reason: 'discarding an incompatible auto alias must preserve sibling manual binding',
      );
    });

    test('preDetail 阶段对双 TV 平局延迟锁死，不污染缓存，待详情到位后再按演员/集数消歧', () async {
      final store = InMemoryTmdbMatchStore();
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 1,
            name: '同名剧',
            firstAirDate: '2025-01-01',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 2,
            name: '同名剧',
            firstAirDate: '2020-01-01',
            genreIds: const [18],
          ),
        ],
        details: {
          '/tv/1': _tvDetail(
            id: 1,
            name: '同名剧',
            totalEpisodes: 24,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [24],
            castNames: const ['演员甲'],
          ),
          '/tv/2': _tvDetail(
            id: 2,
            name: '同名剧',
            totalEpisodes: 24,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [24],
            castNames: const ['演员乙'],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: store,
      );

      final pre = await service.match(
        const TmdbMatchRequest(
          siteKey: 's',
          vodId: 'v',
          sourceTitle: '同名剧',
          vodName: '同名剧',
          preDetail: true,
        ),
      );
      expect(pre.result, isA<TmdbMatchMiss>());
      expect(store.find(siteKey: 's', vodId: 'v', sourceTitle: '同名剧'), isNull);

      final full = await service.match(
        TmdbMatchRequest(
          siteKey: 's',
          vodId: 'v',
          sourceTitle: '同名剧',
          vodName: '同名剧',
          vodActor: '演员乙',
          playLines: _lines(24),
        ),
      );
      expect(full.item?.tmdbId, 2);
    });

    test('年番尾标保留动画类别信号且搜索干净片名，多集源排斥同名电影', () async {
      final client = _fakeClient(
        searchResults: [
          _movieSearchResult(
            id: 99,
            title: '凡人修仙传',
            releaseDate: '2025-01-01',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16],
          ),
        ],
        details: {
          '/movie/99': {
            'id': 99,
            'title': '凡人修仙传',
            'genres': [
              {'id': 18, 'name': '剧情'},
            ],
          },
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 204,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16],
            seasonCounts: const [21, 55, 48, 80],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: InMemoryTmdbMatchStore(),
      );
      final outcome = await service.match(
        TmdbMatchRequest(
          siteKey: 's',
          vodId: 'annual',
          sourceTitle: '凡人修仙传 年番4',
          vodName: '凡人修仙传 年番4',
          playLines: _lines(12),
        ),
      );
      expect(outcome.item?.tmdbId, 106449);
    });

    test('跨站全局标题自动缓存被另一形态拦截后，两站各自保留正确匹配且全局标冲突', () async {
      final store = InMemoryTmdbMatchStore();
      const liveItem = TmdbItem(
        tmdbId: 243224,
        mediaType: TmdbMediaType.tv,
        title: '凡人修仙传',
        subtitle: '2025',
        genreIds: [18],
      );
      store.putAuto(
        siteKey: 'youku',
        vodId: 'live_v',
        sourceTitle: '凡人修仙传',
        item: liveItem,
        matchedAt: 1,
      );
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 204,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16],
            seasonCounts: const [21, 55, 48, 80],
          ),
        },
      );
      final service = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: store,
      );
      final bili = await service.match(
        TmdbMatchRequest(
          siteKey: 'bili',
          vodId: 'anime_v',
          sourceTitle: '凡人修仙传',
          vodName: '凡人修仙传',
          playLines: _lines(204),
        ),
      );
      expect(bili.item?.tmdbId, 106449);
      expect(
        store
            .find(siteKey: 'youku', vodId: 'live_v', sourceTitle: '凡人修仙传')
            ?.identity
            .tmdbId,
        243224,
      );
      expect(
        store
            .find(siteKey: 'bili', vodId: 'anime_v', sourceTitle: '凡人修仙传')
            ?.identity
            .tmdbId,
        106449,
      );
      expect(
        store.find(siteKey: 'third', vodId: 'other', sourceTitle: '凡人修仙传'),
        isNull,
        reason: 'cross-site animation/live-action evidence must mark the shared title domain ambiguous',
      );
      expect(
        store.cache.conflicts,
        contains(TmdbCacheKey.normalizeSourceTitle('凡人修仙传')),
      );
    });
  });

  group('TmdbState.loadForVod 透传站源证据、preDetail 延迟与污染缓存清理', () {
    test('preDetail 平局不锁死，详情到位后按 type_name/集数命中动漫；不兼容缓存淘汰后清掉旧详情', () async {
      final store = InMemoryTmdbMatchStore();
      final client = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18],
          ),
          _tvSearchResult(
            id: 106449,
            name: '凡人修仙传',
            firstAirDate: '2020-07-25',
            genreIds: const [16],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
          '/tv/106449': _tvDetail(
            id: 106449,
            name: '凡人修仙传',
            totalEpisodes: 204,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16],
            seasonCounts: const [21, 55, 48, 80],
          ),
        },
      );
      final tmdbService = TmdbService(config: () => _config(), client: client);
      final state = TmdbState(
        config: () => _config(),
        service: tmdbService,
        identityService: TmdbIdentityService(
          config: () => _config(),
          service: tmdbService,
          store: store,
        ),
        seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
        enrichmentService: TmdbEnrichmentService(
          service: tmdbService,
          config: () => _config(),
        ),
      );
      addTearDown(state.dispose);

      // 1) preDetail 阶段仅拿到列表条目，无分类无线路 → 延迟锁死
      final listing = Vod(vodId: 'v1', vodName: '凡人修仙传');
      await state.loadForVod(
        listing,
        siteKey: 'bili',
        lines: const [],
        preDetail: true,
      );
      expect(state.hasMatch, isFalse);

      // 2) 站点详情到达，带国产动漫 + 204 集正片 → 命中动漫 106449
      final full = Vod(
        vodId: 'v1',
        vodName: '凡人修仙传',
        vodRemarks: '更新至第204集',
        extra: {'type_name': '国产动漫'},
      );
      await state.loadForVod(full, siteKey: 'bili', lines: _lines(204));
      expect(state.identity?.tmdbId, 106449);
      expect(state.detail?['id'], 106449);

      // 3) 若先前自动缓存命中了真人剧 243224，重入详情时发现不兼容且无可用候选 → 清掉旧详情
      final missClient = _fakeClient(
        searchResults: [
          _tvSearchResult(
            id: 243224,
            name: '凡人修仙传',
            firstAirDate: '2025-07-27',
            genreIds: const [18],
          ),
        ],
        details: {
          '/tv/243224': _tvDetail(
            id: 243224,
            name: '凡人修仙传',
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
        },
      );
      final poisonedStore = InMemoryTmdbMatchStore()
        ..putAuto(
          siteKey: 'bili',
          vodId: 'v2',
          sourceTitle: '凡人修仙传',
          item: const TmdbItem(
            tmdbId: 243224,
            mediaType: TmdbMediaType.tv,
            title: '凡人修仙传',
            subtitle: '2025',
            genreIds: [18],
          ),
          matchedAt: 1,
        );
      final missService = TmdbService(
        config: () => _config(),
        client: missClient,
      );
      final state2 = TmdbState(
        config: () => _config(),
        service: missService,
        identityService: TmdbIdentityService(
          config: () => _config(),
          service: missService,
          store: poisonedStore,
        ),
        seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
        enrichmentService: TmdbEnrichmentService(
          service: missService,
          config: () => _config(),
        ),
      );
      addTearDown(state2.dispose);
      await state2.loadForVod(
        Vod(vodId: 'v2', vodName: '凡人修仙传'),
        siteKey: 'bili',
        lines: const [],
        preDetail: true,
      );
      expect(state2.identity?.tmdbId, 243224);
      expect(state2.detail?['id'], 243224);
      await state2.loadForVod(
        Vod(vodId: 'v2', vodName: '凡人修仙传', extra: {'type_name': '国产动漫'}),
        siteKey: 'bili',
        lines: _lines(204),
      );
      expect(state2.hasMatch, isFalse);
      expect(state2.detail, isNull, reason: '不兼容自动缓存被作废后不得残留旧真人剧详情');
    });
  });
}

void _reviewRegressions() {
  const title = '同名作品';
  Map<String, Object?> result(int id, int year, int genre) => _tvSearchResult(
    id: id,
    name: title,
    firstAirDate: '$year-01-01',
    genreIds: [genre],
  );
  Map<String, Object?> detail(int id, int year, int genre) => _tvDetail(
    id: id,
    name: title,
    totalEpisodes: 24,
    status: 'Ended',
    inProduction: false,
    genreIds: [genre],
    seasonCounts: [24],
    firstAirDate: '$year-01-01',
  );

  void missCase(
    String label,
    List<Map<String, Object?>> results,
    Map<String, Map<String, Object?>> details, {
    String? kind,
    String? year,
    bool preDetail = false,
    bool smart = true,
    bool checkAmbiguous = false,
  }) {
    test(label, () async {
      final store = InMemoryTmdbMatchStore();
      final client = _fakeClient(searchResults: results, details: details);
      final matcher = TmdbIdentityService(
        config: () => _config(smartMatch: smart),
        service: TmdbService(
          config: () => _config(smartMatch: smart),
          client: client,
        ),
        store: store,
      );
      final outcome = await matcher.match(
        TmdbMatchRequest(
          siteKey: 's',
          vodId: 'v',
          sourceTitle: title,
          vodName: preDetail ? null : title,
          vodTypeName: kind,
          vodYear: year,
          preDetail: preDetail,
        ),
      );
      expect(outcome.item, isNull);
      expect(outcome.result, isA<TmdbMatchMiss>());
      if (checkAmbiguous) {
        expect(
          (outcome.result as TmdbMatchMiss).reason,
          TmdbMissReason.ambiguous,
        );
      }
      expect(store.find(siteKey: 's', vodId: 'v', sourceTitle: title), isNull);
    });
  }

  group('review regressions: incomplete evidence and current manual ownership', () {
    missCase(
      'known live-action candidate is rejected even when detail returns 404',
      [result(2, 2025, 18)],
      {},
      kind: '动漫',
      year: '2025',
    );
    missCase(
      'failed animation detail cannot give live-action a split-score advantage',
      [result(2, 2025, 18), result(1, 2020, 16)],
      {'/tv/2': detail(2, 2025, 18)},
      checkAmbiguous: true,
    );
    missCase(
      'preDetail smart near-year TV tie does not bind before source details',
      [result(2, 2024, 18), result(3, 2024, 18)],
      {'/tv/2': detail(2, 2024, 18), '/tv/3': detail(3, 2024, 18)},
      preDetail: true,
      year: '2025',
      checkAmbiguous: true,
    );
    missCase(
      'strict same-year TV tie does not silently choose the first result',
      [result(2, 2025, 18), result(3, 2025, 18)],
      {'/tv/2': detail(2, 2025, 18), '/tv/3': detail(3, 2025, 18)},
      smart: false,
      year: '2025',
      checkAmbiguous: true,
    );
    missCase(
      'ended older anime does not qualify through a current last-air year',
      [result(1, 2020, 16)],
      {
        '/tv/1': {...detail(1, 2020, 16), 'last_air_date': '2025-01-01'},
      },
      kind: '动漫',
      year: '2025',
    );

    test('single movie survives duplicate versions of episode one', () async {
      final client = _fakeClient(
        searchResults: [_movieSearchResult(id: 4, title: title)],
        details: {
          '/movie/4': {'id': 4, 'title': title},
        },
      );
      final matcher = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: InMemoryTmdbMatchStore(),
      );
      final outcome = await matcher.match(
        TmdbMatchRequest(
          siteKey: 's',
          vodId: 'movie',
          sourceTitle: title,
          playLines: [
            VodPlayLine(
              flag: '正片',
              episodes: [
                for (final quality in ['480p', '720p', '1080p'])
                  VodEpisode(name: '第1集 $quality', url: quality),
              ],
            ),
          ],
        ),
      );
      expect(outcome.item?.tmdbId, 4);
    });

    for (final authFailure in [false, true]) {
      test(
        authFailure
            ? 'cached detail auth failures still propagate'
            : 'cached detail cancellation still preserves the cache',
        () async {
          var current = true;
          final store = InMemoryTmdbMatchStore();
          store.putAuto(
            siteKey: 's',
            vodId: 'v',
            sourceTitle: title,
            item: const TmdbItem(
              tmdbId: 2,
              mediaType: TmdbMediaType.tv,
              title: title,
            ),
            matchedAt: 1,
          );
          final client = MockClient((request) async {
            current = false;
            return http.Response(
              authFailure ? '{}' : jsonEncode(detail(2, 2025, 18)),
              authFailure ? 401 : 200,
              headers: {'content-type': 'application/json'},
            );
          });
          final matcher = TmdbIdentityService(
            config: () => _config(),
            service: TmdbService(config: () => _config(), client: client),
            store: store,
          );
          await expectLater(
            matcher.match(
              const TmdbMatchRequest(
                siteKey: 's',
                vodId: 'v',
                sourceTitle: title,
              ),
              isCurrent: () => authFailure || current,
            ),
            throwsA(
              authFailure
                  ? isA<TmdbAuthException>()
                  : isA<TmdbCancelledException>(),
            ),
          );
          expect(
            store
                .find(siteKey: 's', vodId: 'v', sourceTitle: title)
                ?.identity
                .tmdbId,
            2,
          );
        },
      );
    }
    test('manual binding written while cached detail is in flight wins the outcome', () async {
      final store = InMemoryTmdbMatchStore();
      store.putAuto(
        siteKey: 's',
        vodId: 'v',
        sourceTitle: title,
        item: const TmdbItem(
          tmdbId: 2,
          mediaType: TmdbMediaType.tv,
          title: title,
        ),
        matchedAt: 1,
      );
      final client = MockClient((request) async {
        store.putManual(
          siteKey: 's',
          vodId: 'v',
          sourceTitles: [title],
          item: const TmdbItem(
            tmdbId: 1,
            mediaType: TmdbMediaType.tv,
            title: title,
          ),
          matchedAt: 2,
        );
        return http.Response(
          jsonEncode(detail(2, 2025, 18)),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final matcher = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: store,
      );
      final outcome = await matcher.match(
        const TmdbMatchRequest(siteKey: 's', vodId: 'v', sourceTitle: title),
      );
      expect(outcome.item?.tmdbId, 1);
      expect(outcome.level, 'manual');
      expect(
        store.find(siteKey: 's', vodId: 'v', sourceTitle: title)?.isManual,
        isTrue,
      );
    });

    test(
      'manual binding written during a fresh search wins the returned identity',
      () async {
        final store = InMemoryTmdbMatchStore();
        final client = MockClient((request) async {
          store.putManual(
            siteKey: 's',
            vodId: 'v',
            sourceTitles: [title],
            item: const TmdbItem(
              tmdbId: 1,
              mediaType: TmdbMediaType.tv,
              title: title,
            ),
            matchedAt: 2,
          );
          final payload = request.url.path.endsWith('/search/multi')
              ? {
                  'results': [result(2, 2025, 18)],
                }
              : detail(2, 2025, 18);
          return http.Response(
            jsonEncode(payload),
            200,
            headers: {'content-type': 'application/json'},
          );
        });
        final matcher = TmdbIdentityService(
          config: () => _config(),
          service: TmdbService(config: () => _config(), client: client),
          store: store,
        );
        final outcome = await matcher.match(
          const TmdbMatchRequest(siteKey: 's', vodId: 'v', sourceTitle: title),
        );
        expect(outcome.item?.tmdbId, 1);
        expect(outcome.level, 'manual');
      },
    );

    test('season-year validation and disambiguation share at most six detail requests', () async {
      final requests = <Uri>[];
      final client = _fakeClient(
        requests: requests,
        searchResults: [for (var id = 1; id <= 8; id++) result(id, 2020, 18)],
        details: {
          for (var id = 1; id <= 8; id++)
            '/tv/$id': {
              ...detail(id, 2020, 18),
              'seasons': [
                {
                  'season_number': 2,
                  'episode_count': 24,
                  'air_date': '2025-01-01',
                },
              ],
            },
        },
      );
      final matcher = TmdbIdentityService(
        config: () => _config(),
        service: TmdbService(config: () => _config(), client: client),
        store: InMemoryTmdbMatchStore(),
      );
      await matcher.match(
        const TmdbMatchRequest(
          siteKey: 's',
          vodId: 'v',
          sourceTitle: title,
          vodName: '$title 第二季',
          vodYear: '2025',
        ),
      );
      final details = requests
          .where((uri) => !uri.path.contains('search'))
          .toList();
      expect(details.length, lessThanOrEqualTo(6));
      expect(
        details.map((uri) => uri.path).toSet().length,
        details.length,
        reason: 'season-year and scoring must reuse the same per-request detail evidence',
      );
    });
  });
}
