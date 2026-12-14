/// 同名真人剧/动漫自动匹配策略纯逻辑测试（对齐安卓 PR #652）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_match_policy.dart';
import 'package:webhtv_pc/core/tmdb_title.dart';

TmdbItem _tvItem(
  int id,
  String title,
  String year, [
  List<int> genreIds = const [],
]) => TmdbItem(
  tmdbId: id,
  mediaType: TmdbMediaType.tv,
  title: title,
  subtitle: year,
  rating: 8.0,
  originalLanguage: 'zh',
  originCountry: 'CN',
  genreIds: genreIds,
);

Map<String, Object?> _tvDetail({
  required int totalEpisodes,
  required String status,
  required bool inProduction,
  required List<int> genreIds,
  required List<int> seasonCounts,
  String name = '同名作品',
  String firstAirDate = '',
  String lastAirDate = '',
  List<String> seasonAirDates = const [],
  List<String> originCountries = const ['CN'],
  List<String> castNames = const [],
  List<String> creatorNames = const [],
}) => {
  'name': name,
  'original_name': name,
  'number_of_episodes': totalEpisodes,
  'status': status,
  'in_production': inProduction,
  if (firstAirDate.isNotEmpty) 'first_air_date': firstAirDate,
  if (lastAirDate.isNotEmpty) 'last_air_date': lastAirDate,
  'origin_country': originCountries,
  'genres': [
    for (final id in genreIds) {'id': id, 'name': id == 16 ? '动画' : '剧情'},
  ],
  'seasons': [
    for (var i = 0; i < seasonCounts.length; i++)
      {
        'season_number': i + 1,
        'episode_count': seasonCounts[i],
        if (i < seasonAirDates.length && seasonAirDates[i].isNotEmpty)
          'air_date': seasonAirDates[i],
      },
  ],
  if (castNames.isNotEmpty || creatorNames.isNotEmpty)
    'credits': {
      'cast': [
        for (var i = 0; i < castNames.length; i++)
          {'id': i + 1, 'name': castNames[i]},
      ],
      'crew': [
        for (var i = 0; i < creatorNames.length; i++)
          {'id': i + 100, 'name': creatorNames[i], 'job': 'Director'},
      ],
    },
};

VodPlayLine _numberedLine(String flag, int count) => VodPlayLine(
  flag: flag,
  episodes: [
    for (var i = 1; i <= count; i++) VodEpisode(name: '第$i集', url: 'u$i'),
  ],
);

void main() {
  test('single numbered episode remains one across three quality versions', () {
    final source = extractSourceEpisodeEvidence(
      playLines: [
        VodPlayLine(
          flag: '正片',
          episodes: [
            for (final quality in ['480p', '720p', '1080p'])
              VodEpisode(name: '第1集 $quality', url: quality),
          ],
        ),
      ],
    );
    expect(source.observedCount, 1);
    expect(source.capacityRequired, 1);
    expect(source.hasSignal, isFalse);
  });
  test('ended series cannot earn a last-air-date broadcast year bonus', () {
    final item = _tvItem(1, '同名作品', '2020', [16]);
    final detail = _tvDetail(
      totalEpisodes: 24,
      status: 'Ended',
      inProduction: false,
      genreIds: [16],
      seasonCounts: [24],
      firstAirDate: '2020-01-01',
      lastAirDate: '2025-01-01',
    );
    expect(activeBroadcastYearBonus(2025, item, detail), 0);
  });
  group('年番尾标清洗', () {
    test('剥离尾部年番标记但保留纯年番与前缀年番片名', () {
      expect(cleanTitle('凡人修仙传 年番4'), '凡人修仙传');
      expect(cleanTitle('凡人修仙传年番'), '凡人修仙传');
      expect(cleanTitle('年番'), '年番');
      expect(cleanTitle('年番之外'), '年番之外');
      final evidence = extractSourceEpisodeEvidence(
        keyword: '凡人修仙传',
        title: '凡人修仙传 年番4',
        playLines: [_numberedLine('正片', 204)],
      );
      expect(evidence.explicitSeason, -1);
    });
  });

  group('动画/真人源类别识别', () {
    test('识别简繁中文与英文边界，不误判泛型分类与英文子串', () {
      expect(
        detectSourceKind(typeName: '国产动漫', title: '凡人修仙传'),
        SourceKind.animation,
      );
      expect(
        detectSourceKind(typeName: '國產動漫', title: '凡人修仙傳'),
        SourceKind.animation,
      );
      expect(detectSourceKind(title: '凡人修仙传 Anime'), SourceKind.animation);
      expect(
        detectSourceKind(typeName: '国产剧', title: '凡人修仙传'),
        SourceKind.liveAction,
      );
      expect(
        detectSourceKind(typeName: '动漫改编', title: '凡人修仙传 真人版'),
        SourceKind.liveAction,
      );
      expect(
        detectSourceKind(typeName: '剧集', title: '凡人修仙传', remarks: '更新至第140集'),
        SourceKind.unknown,
      );
      expect(detectSourceKind(title: 'Nova'), SourceKind.unknown);
    });
  });

  group('TMDB 动画判定与平局守卫', () {
    test('从 genreIds 与 detail.genres 识别动画并检测冲突', () {
      final animeItem = _tvItem(1, '凡人修仙传', '2020', [16, 10759]);
      final liveItem = _tvItem(2, '凡人修仙传', '2025', [18, 10765]);
      final sparseItem = _tvItem(3, '凡人修仙传', '2020');

      expect(isTmdbAnimation(animeItem, null), isTrue);
      expect(isTmdbAnimation(liveItem, null), isFalse);
      expect(isTmdbAnimation(sparseItem, null), isNull);
      expect(
        isTmdbAnimation(
          sparseItem,
          _tvDetail(
            totalEpisodes: 145,
            status: 'Returning Series',
            inProduction: true,
            genreIds: const [16],
            seasonCounts: const [145],
          ),
        ),
        isTrue,
      );
      expect(
        isTmdbAnimation(
          sparseItem,
          _tvDetail(
            totalEpisodes: 30,
            status: 'Ended',
            inProduction: false,
            genreIds: const [18],
            seasonCounts: const [30],
          ),
        ),
        isFalse,
      );
      expect(hasAnimationVsLiveActionConflict([animeItem, liveItem]), isTrue);
      expect(
        hasAnimationVsLiveActionConflict([
          liveItem,
          _tvItem(4, '凡人修仙传', '2018', [18]),
        ]),
        isFalse,
      );
    });

    test('详情前同名平局守卫延迟动画/真人冲突、跨类型和双剧集', () {
      final liveTv = _tvItem(1, '凡人修仙传', '2025', [18]);
      final animeTv = _tvItem(2, '凡人修仙传', '2020', [16]);
      const movieA = TmdbItem(
        tmdbId: 3,
        mediaType: TmdbMediaType.movie,
        title: '同名',
        subtitle: '2024',
        genreIds: [18],
      );
      const movieB = TmdbItem(
        tmdbId: 4,
        mediaType: TmdbMediaType.movie,
        title: '同名',
        subtitle: '2020',
        genreIds: [18],
      );
      expect(shouldDeferPreVodExactTie(liveTv, animeTv), isTrue);
      expect(shouldDeferPreVodExactTie(liveTv, movieA), isTrue);
      expect(shouldDeferPreVodExactTie(movieA, movieB), isFalse);
    });
  });

  group('集数证据提取与分层打分', () {
    test('单线路多清晰度重复条目去重与完结识别', () {
      final line = VodPlayLine(
        flag: '主线路',
        episodes: [
          for (var ep = 1; ep <= 12; ep++) ...[
            VodEpisode(name: '第$ep集 1080P', url: 'a$ep'),
            VodEpisode(name: '第$ep集 4K', url: 'b$ep'),
          ],
        ],
      );
      final evidence = extractSourceEpisodeEvidence(
        title: '同名作品',
        remarks: '全12集',
        playLines: [line],
      );
      expect(evidence.observedCount, 12);
      expect(evidence.capacityRequired, 12);
      expect(evidence.completed, isTrue);
      expect(evidence.ongoing, isFalse);
    });

    test('连载中备注与连续分片上限解析', () {
      final line = VodPlayLine(
        flag: '线路1',
        episodes: [
          for (var ep = 101; ep <= 140; ep++)
            VodEpisode(name: '第$ep集', url: 'u$ep'),
        ],
      );
      final evidence = extractSourceEpisodeEvidence(
        title: '凡人修仙传',
        remarks: '更新至第140集',
        playLines: [line],
      );
      expect(evidence.observedCount, 140);
      expect(evidence.capacityRequired, 140);
      expect(evidence.ongoing, isTrue);
      expect(evidence.completed, isFalse);
    });

    test('优先正片线路并去重 B 站前导序号预告与会员重复条目', () {
      final mainLine = VodPlayLine(
        flag: '正片',
        episodes: [
          for (var i = 1; i <= 17; i++)
            VodEpisode(name: '凡人风起天南$i重制版 限免', url: 'm$i'),
          for (var i = 18; i <= 204; i++)
            VodEpisode(name: '$i.星海飞驰${i - 17} 会员', url: 'v$i'),
          for (var i = 77; i <= 197; i++)
            VodEpisode(name: '$i.星海飞驰${i - 76} 预告', url: 'p$i'),
        ],
      );
      final extrasLine = VodPlayLine(
        flag: '修仙之旅',
        episodes: [
          for (var i = 1; i <= 873; i++) VodEpisode(name: '番外$i', url: 'e$i'),
        ],
      );
      final evidence = extractSourceEpisodeEvidence(
        title: '凡人修仙传',
        playLines: [extrasLine, mainLine],
      );
      expect(evidence.observedCount, 204);
      expect(evidence.capacityRequired, 204);
    });

    test('纯预告线路不提供集数信号', () {
      final evidence = extractSourceEpisodeEvidence(
        title: '同名作品',
        playLines: [_numberedLine('预告', 60)],
      );
      expect(evidence.hasSignal, isFalse);
    });

    test('140 集连载强区分 30 集已完结真人剧与 145 集连载动漫', () {
      const source = SourceEpisodeEvidence(
        observedCount: 140,
        maxEpisodeNumber: 140,
        capacityRequired: 140,
        ongoing: true,
      );
      final live = _tvItem(1, '凡人修仙传', '2025', [18]);
      final anime = _tvItem(2, '凡人修仙传', '2020', [16]);
      final liveDetail = _tvDetail(
        totalEpisodes: 30,
        status: 'Ended',
        inProduction: false,
        genreIds: const [18],
        seasonCounts: const [30],
      );
      final animeDetail = _tvDetail(
        totalEpisodes: 145,
        status: 'Returning Series',
        inProduction: true,
        genreIds: const [16],
        seasonCounts: const [21, 55, 48, 21],
      );
      final liveScore = episodeCountScore(source, live, liveDetail);
      final animeScore = episodeCountScore(source, anime, animeDetail);
      expect(liveScore, lessThanOrEqualTo(-90));
      expect(animeScore, greaterThanOrEqualTo(30));
      expect(animeScore - liveScore, greaterThanOrEqualTo(120));
    });

    test('连载初期与相近集数保持中性不强行拉分差', () {
      final live = _tvItem(1, '同名作品', '2025', [18]);
      final anime = _tvItem(2, '同名作品', '2024', [16]);
      final live24 = _tvDetail(
        totalEpisodes: 24,
        status: 'Ended',
        inProduction: false,
        genreIds: const [18],
        seasonCounts: const [24],
      );
      final anime26 = _tvDetail(
        totalEpisodes: 26,
        status: 'Ended',
        inProduction: false,
        genreIds: const [16],
        seasonCounts: const [26],
      );
      const early = SourceEpisodeEvidence(
        observedCount: 6,
        maxEpisodeNumber: 6,
        capacityRequired: 6,
        ongoing: true,
      );
      expect(episodeCountScore(early, live, live24), 0);
      expect(episodeCountScore(early, anime, anime26), 0);

      const close = SourceEpisodeEvidence(
        observedCount: 25,
        maxEpisodeNumber: 25,
        capacityRequired: 25,
      );
      expect(
        episodeCountScore(close, live, live24),
        episodeCountScore(close, anime, anime26),
      );
    });

    test('单季上传命中多季动漫的单季集数，防止被同名真人剧误抢', () {
      const singleSeason = SourceEpisodeEvidence(
        observedCount: 36,
        maxEpisodeNumber: 36,
        capacityRequired: 36,
        completed: true,
      );
      final live = _tvItem(1, '同名作品', '2025', [18]);
      final anime = _tvItem(2, '同名作品', '2020', [16]);
      final live36 = _tvDetail(
        totalEpisodes: 36,
        status: 'Ended',
        inProduction: false,
        genreIds: const [18],
        seasonCounts: const [36],
      );
      final animeMulti = _tvDetail(
        totalEpisodes: 108,
        status: 'Returning Series',
        inProduction: true,
        genreIds: const [16],
        seasonCounts: const [36, 36, 36],
      );
      final gap =
          episodeCountScore(singleSeason, live, live36) -
          episodeCountScore(singleSeason, anime, animeMulti);
      expect(gap, lessThan(25));
    });

    test('显式第二季在单季完结真人剧中不存在时强扣分', () {
      const season2 = SourceEpisodeEvidence(
        observedCount: 24,
        maxEpisodeNumber: 24,
        capacityRequired: 24,
        explicitSeason: 2,
        completed: true,
      );
      final live = _tvItem(1, '同名作品', '2025', [18]);
      final anime = _tvItem(2, '同名作品', '2020', [16]);
      final liveOne = _tvDetail(
        totalEpisodes: 30,
        status: 'Ended',
        inProduction: false,
        genreIds: const [18],
        seasonCounts: const [30],
      );
      final animeThree = _tvDetail(
        totalEpisodes: 72,
        status: 'Returning Series',
        inProduction: true,
        genreIds: const [16],
        seasonCounts: const [24, 24, 24],
      );
      expect(episodeCountScore(season2, live, liveOne), lessThanOrEqualTo(-70));
      expect(
        episodeCountScore(season2, anime, animeThree),
        greaterThanOrEqualTo(45),
      );
    });

    test('缺失元数据与连载小幅延迟不扣分；多集源惩罚电影候选', () {
      final anime = _tvItem(2, '同名作品', '2020', [16]);
      const movie = TmdbItem(
        tmdbId: 3,
        mediaType: TmdbMediaType.movie,
        title: '同名作品',
      );
      const ongoing = SourceEpisodeEvidence(
        observedCount: 15,
        maxEpisodeNumber: 15,
        capacityRequired: 15,
        ongoing: true,
      );
      expect(episodeCountScore(ongoing, anime, const {}), 0);
      final lagging = _tvDetail(
        totalEpisodes: 12,
        status: 'Returning Series',
        inProduction: true,
        genreIds: const [16],
        seasonCounts: const [12],
      );
      expect(
        episodeCountScore(ongoing, anime, lagging),
        greaterThanOrEqualTo(0),
      );
      expect(
        episodeCountScore(ongoing, movie, const {}),
        lessThanOrEqualTo(-60),
      );
    });
  });

  group('不兼容自动缓存守卫与在播年奖励', () {
    test('自动缓存不兼容守卫拦截 204 集动漫与标动漫源命中的 30 集真人剧缓存', () {
      final cachedLive = _tvItem(243224, '凡人修仙传', '2025', [18, 10765]);
      final liveDetail = _tvDetail(
        totalEpisodes: 30,
        status: 'Ended',
        inProduction: false,
        genreIds: const [18, 10765],
        seasonCounts: const [30],
      );
      final cachedAnime = _tvItem(106449, '凡人修仙传', '2020', [16, 10759]);
      final animeDetail = _tvDetail(
        totalEpisodes: 204,
        status: 'Returning Series',
        inProduction: true,
        genreIds: const [16, 10759],
        seasonCounts: const [21, 55, 48, 80],
      );
      final longEvidence = extractSourceEpisodeEvidence(
        title: '凡人修仙传',
        playLines: [_numberedLine('正片', 204)],
      );
      final shortTaggedEvidence = extractSourceEpisodeEvidence(
        title: '凡人修仙传',
        remarks: '更新至第3集',
        playLines: [_numberedLine('正片', 3)],
      );

      expect(
        isAutoMatchIncompatible(
          sourceKind: SourceKind.unknown,
          episodeEvidence: longEvidence,
          item: cachedLive,
          detail: liveDetail,
        ),
        isTrue,
      );
      expect(
        isAutoMatchIncompatible(
          sourceKind: SourceKind.animation,
          episodeEvidence: shortTaggedEvidence,
          item: cachedLive,
          detail: liveDetail,
        ),
        isTrue,
      );
      expect(
        isAutoMatchIncompatible(
          sourceKind: SourceKind.unknown,
          episodeEvidence: longEvidence,
          item: cachedAnime,
          detail: animeDetail,
        ),
        isFalse,
      );
    });

    test('在播年奖励持续连载老番且不奖励已完结老剧', () {
      final anime = _tvItem(106449, '凡人修仙传', '2020', [16]);
      final ongoingDetail = _tvDetail(
        totalEpisodes: 204,
        status: 'Returning Series',
        inProduction: true,
        genreIds: const [16],
        seasonCounts: const [21, 55, 48, 80],
        firstAirDate: '2020-07-25',
        lastAirDate: '2026-12-01',
        seasonAirDates: const [
          '2020-07-25',
          '2021-11-14',
          '2023-07-30',
          '2025-01-18',
        ],
      );
      final endedOld = _tvDetail(
        totalEpisodes: 24,
        status: 'Ended',
        inProduction: false,
        genreIds: const [16],
        seasonCounts: const [24],
        firstAirDate: '2020-07-25',
        lastAirDate: '2020-12-01',
      );
      expect(activeBroadcastYearBonus(2025, anime, ongoingDetail), 120);
      expect(activeBroadcastYearBonus(2026, anime, ongoingDetail), 80);
      expect(activeBroadcastYearBonus(2025, anime, endedOld), 0);
    });

    test('演职人员与显式地区打分辅助同名作品消歧且缺省保持中性', () {
      final cnLive = _tvDetail(
        totalEpisodes: 30,
        status: 'Ended',
        inProduction: false,
        genreIds: const [18],
        seasonCounts: const [30],
        originCountries: const ['CN'],
        castNames: const ['杨洋', '金晨'],
        creatorNames: const ['杨阳'],
      );
      final jpAnime = _tvDetail(
        totalEpisodes: 24,
        status: 'Ended',
        inProduction: false,
        genreIds: const [16],
        seasonCounts: const [24],
        originCountries: const ['JP'],
      );
      expect(
        peopleMatchScore(cnLive, actor: '杨洋,金晨', director: '杨阳'),
        greaterThanOrEqualTo(200),
      );
      expect(peopleMatchScore(jpAnime, actor: '杨洋,金晨', director: '杨阳'), 0);
      expect(explicitCountryMatchScore(cnLive, area: '中国大陆'), greaterThan(0));
      expect(explicitCountryMatchScore(jpAnime, area: '中国大陆'), lessThan(0));
      expect(explicitCountryMatchScore(cnLive), 0);
      expect(explicitCountryMatchScore(jpAnime), 0);
    });
  });
}
