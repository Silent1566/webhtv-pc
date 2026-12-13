import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/home_hero_ranking.dart';
import 'package:webhtv_pc/core/home_recommendation_signal.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/viewing_metadata.dart';
import 'package:webhtv_pc/services/home_recommendation_signal_store.dart';
import 'package:webhtv_pc/services/storage.dart';

PlaybackHistory _hist({
  required int id,
  required String title,
  String vodId = '',
  String episodeName = '第1集',
  int positionMs = 120000,
  int durationMs = 2400000,
  int updatedAt = 1000,
  bool completed = false,
  int tmdbId = 0,
  String mediaType = '',
}) => PlaybackHistory(
  id: id,
  siteKey: 'site',
  vodId: vodId.isEmpty ? 'v$id' : vodId,
  vodName: title,
  flag: 'line',
  episodeName: episodeName,
  episodeId: episodeName,
  positionMs: positionMs,
  durationMs: durationMs,
  updatedAt: updatedAt,
  completed: completed,
  tmdbId: tmdbId,
  mediaType: mediaType,
);

HomeItem _recItem({
  required int id,
  required String title,
  required TmdbMediaType mediaType,
  String originCountry = '',
  List<int> genreIds = const [],
  List<String> tags = const [],
  double rating = 7.8,
  RecommendationSource source = RecommendationSource.tmdb,
}) {
  final entry = RecommendationEntry(
    item: TmdbItem(
      tmdbId: id,
      mediaType: mediaType,
      title: title,
      originCountry: originCountry,
      genreIds: genreIds,
      rating: rating,
      tmdbRating: rating,
    ),
    source: source,
    reason: '推荐',
  );
  return HomeItem(
    kind: HomeItemKind.recommend,
    key: entry.key,
    title: title,
    tags: tags,
    entry: entry,
  );
}

void main() {
  final now = DateTime(2026, 5, 1, 20, 0);
  final nowMs = now.millisecondsSinceEpoch;

  group('第一个大推荐位：最近一次观看但未全集看完', () {
    test('最近观看未看完的续播排在追剧更新之前，占据第 1 推荐位', () {
      final recentResume = _hist(
        id: 1,
        title: '最近在追的剧',
        episodeName: '第4集',
        updatedAt: nowMs - 1000,
        tmdbId: 101,
        mediaType: 'tv',
      );
      final following = Following(
        seriesKey: 'f1',
        season: 1,
        siteKey: 'site',
        vodId: 'f1',
        vodName: '较早追剧更新',
        watchedEpisode: 2,
        latestReleasedEpisode: 6,
        updatedAtMs: nowMs - 5000,
      );
      final feed = buildHomeFeed(
        history: [recentResume],
        followings: [following],
      );
      final base = homeHeroCandidates(
        feed,
        history: [recentResume],
        followings: [following],
      );
      final ranked = rankHomeHeroCandidates(
        candidates: base,
        profile: HomeUserPreferenceProfile.empty,
        history: [recentResume],
        followings: [following],
      );
      expect(ranked.first.title, '最近在追的剧');
      expect(ranked[1].title, '较早追剧更新');
    });

    test('刚播完第 5 集但全剧共 24 集未看完，即便单集 completed 仍置顶到第 1 推荐位', () {
      final finishedEp5 = _hist(
        id: 2,
        title: '漫长的季节',
        episodeName: '第5集',
        positionMs: 2400000,
        durationMs: 2400000,
        completed: true,
        updatedAt: nowMs - 500,
        tmdbId: 202,
        mediaType: 'tv',
      );
      final olderResume = _hist(
        id: 1,
        title: '较早看了一半的剧',
        episodeName: '第2集',
        positionMs: 500000,
        durationMs: 2400000,
        updatedAt: nowMs - 10000,
        tmdbId: 203,
        mediaType: 'tv',
      );
      final feed = buildHomeFeed(
        history: [finishedEp5, olderResume],
        followings: const [],
      );
      final base = homeHeroCandidates(
        feed,
        history: [finishedEp5, olderResume],
        lastAiredEpisodeFor: (id) =>
            id.tmdbId == 202 ? (season: 1, episode: 24) : null,
      );
      final ranked = rankHomeHeroCandidates(
        candidates: base,
        profile: HomeUserPreferenceProfile.empty,
        history: [finishedEp5, olderResume],
        lastAiredEpisodeFor: (id) =>
            id.tmdbId == 202 ? (season: 1, episode: 24) : null,
      );
      expect(ranked.first.title, '漫长的季节');
      expect(ranked.first.reason, contains('第5集'));
      expect(ranked[1].title, '较早看了一半的剧');
    });

    test('跳过已看完的电影与已追平最新一集的剧集，把真正未看完的最近作品放第 1 位', () {
      final finishedMovie = _hist(
        id: 3,
        title: '看完的电影',
        episodeName: '',
        positionMs: 7190000,
        durationMs: 7200000,
        completed: true,
        updatedAt: nowMs - 100,
        tmdbId: 301,
        mediaType: 'movie',
      );
      final caughtUpShow = _hist(
        id: 2,
        title: '已追平最新集的剧',
        episodeName: '第24集',
        positionMs: 50000,
        durationMs: 2400000,
        updatedAt: nowMs - 200,
        tmdbId: 302,
        mediaType: 'tv',
      );
      final unfinishedShow = _hist(
        id: 1,
        title: '未看完的剧',
        episodeName: '第3集',
        positionMs: 300000,
        durationMs: 2400000,
        updatedAt: nowMs - 300,
        tmdbId: 303,
        mediaType: 'tv',
      );
      final picked = findMostRecentUnfinishedHistory(
        history: [finishedMovie, caughtUpShow, unfinishedShow],
        lastAiredEpisodeFor: (id) =>
            id.tmdbId == 302 ? (season: 1, episode: 24) : (season: 1, episode: 16),
      );
      expect(picked?.vodName, '未看完的剧');
    });
  });

  group('多维个性化加权算法', () {
    test('用户观看记录偏向电视剧时，推荐位优先推送更多电视剧而非电影', () {
      final history = [
        for (var i = 0; i < 6; i++)
          _hist(
            id: i + 1,
            title: '历史剧$i',
            episodeName: '第${i + 1}集',
            updatedAt: nowMs - i * 3600000,
            tmdbId: 400 + i,
            mediaType: 'tv',
          ),
      ];
      final profile = HomeUserPreferenceProfile.fromSignals(
        history: history,
        now: now,
      );
      expect(profile.tvAffinity, greaterThan(0.9));

      final candidates = [
        _recItem(id: 1, title: '电影A', mediaType: TmdbMediaType.movie, rating: 8.2),
        _recItem(id: 2, title: '电影B', mediaType: TmdbMediaType.movie, rating: 8.0),
        _recItem(id: 3, title: '剧集A', mediaType: TmdbMediaType.tv, rating: 8.0),
        _recItem(id: 4, title: '剧集B', mediaType: TmdbMediaType.tv, rating: 7.9),
      ];
      final ranked = rankHomeHeroCandidates(
        candidates: candidates,
        profile: profile,
      );
      expect(ranked.take(2).map((item) => item.title), ['剧集A', '剧集B']);
    });

    test('剧集所属国家加权：常看韩剧与国产剧时，同类国家候选显著靠前', () {
      final history = [
        _hist(id: 1, title: '黑暗荣耀', updatedAt: nowMs - 1000, tmdbId: 501, mediaType: 'tv'),
        _hist(id: 2, title: '信号', updatedAt: nowMs - 2000, tmdbId: 502, mediaType: 'tv'),
        _hist(id: 3, title: '秘密森林', updatedAt: nowMs - 3000, tmdbId: 503, mediaType: 'tv'),
      ];
      final metadata = {
        1: const ViewingMetadata(areas: ['韩国'], genres: ['悬疑'], mediaType: 'tv'),
        2: const ViewingMetadata(areas: ['South Korea'], genres: ['犯罪'], mediaType: 'tv'),
        3: const ViewingMetadata(areas: ['KR'], genres: ['悬疑'], mediaType: 'tv'),
      };
      final profile = HomeUserPreferenceProfile.fromSignals(
        history: history,
        metadataByHistoryId: metadata,
        now: now,
      );
      expect(profile.countryWeights['KR'], 1.0);

      final candidates = [
        _recItem(id: 10, title: '美剧喜剧', mediaType: TmdbMediaType.tv, originCountry: 'US', genreIds: const [35]),
        _recItem(id: 11, title: '英剧爱情', mediaType: TmdbMediaType.tv, originCountry: 'GB', genreIds: const [10749]),
        _recItem(id: 12, title: '韩剧悬疑', mediaType: TmdbMediaType.tv, originCountry: 'KR', genreIds: const [9648, 80]),
      ];
      final ranked = rankHomeHeroCandidates(
        candidates: candidates,
        profile: profile,
      );
      expect(ranked.first.title, '韩剧悬疑');
    });

    test('点击播放来源加权：用户常从个性推荐·AI点击播放时，AI推荐源权重高于其他源', () {
      final interactions = [
        HomeInteractionSignal(
          origin: HomeRecommendationOrigin.recommendAi,
          action: HomeInteractionAction.play,
          workKey: 'tv:701',
          title: 'AI播放1',
          timestampMs: nowMs - 1000,
          mediaType: 'tv',
        ),
        HomeInteractionSignal(
          origin: HomeRecommendationOrigin.recommendAi,
          action: HomeInteractionAction.play,
          workKey: 'tv:702',
          title: 'AI播放2',
          timestampMs: nowMs - 2000,
          mediaType: 'tv',
        ),
        HomeInteractionSignal(
          origin: HomeRecommendationOrigin.recommendDouban,
          action: HomeInteractionAction.detail,
          workKey: 'tv:703',
          title: '豆瓣仅看详情',
          timestampMs: nowMs - 3000,
          mediaType: 'tv',
        ),
      ];
      final profile = HomeUserPreferenceProfile.fromSignals(
        history: const [],
        interactions: interactions,
        now: now,
      );
      expect(profile.originWeights[HomeRecommendationOrigin.recommendAi], 1.0);
      expect(
        profile.originWeights[HomeRecommendationOrigin.recommendDouban]!,
        lessThan(0.3),
      );

      final tmdbItem = _recItem(id: 21, title: 'TMDB推荐', mediaType: TmdbMediaType.tv);
      final doubanItem = _recItem(id: 22, title: '豆瓣推荐', mediaType: TmdbMediaType.tv, source: RecommendationSource.douban);
      final aiItem = _recItem(id: 23, title: 'AI精选剧', mediaType: TmdbMediaType.tv);
      final origins = {
        tmdbItem.key: HomeRecommendationOrigin.recommendTmdb,
        doubanItem.key: HomeRecommendationOrigin.recommendDouban,
        aiItem.key: HomeRecommendationOrigin.recommendAi,
      };
      final ranked = rankHomeHeroCandidates(
        candidates: [tmdbItem, doubanItem, aiItem],
        profile: profile,
        featuresFor: (item) =>
            defaultFeaturesForHeroItem(item, origin: origins[item.key]),
      );
      expect(ranked.first.title, 'AI精选剧');
    });
  });

  group('HomeRecommendationSignalStore 持久化与跨页播放归因', () {
    test('从个性推荐·AI进详情后再实际起播，自动归因一条高权重 play 信号且不重复写入', () {
      final dir = Directory.systemTemp.createTempSync('home-signal-store-');
      addTearDown(() => dir.deleteSync(recursive: true));
      var clock = DateTime(2026, 5, 1, 10, 0);
      final file = File('${dir.path}/signals.json');
      final store = HomeRecommendationSignalStore(file: file, clock: () => clock);
      addTearDown(store.dispose);

      expect(
        store.recordDetailOpen(
          origin: HomeRecommendationOrigin.recommendAi,
          title: '繁花',
          tmdbId: 999,
          mediaType: 'tv',
          genres: const ['剧情'],
          countries: const ['CN'],
        ),
        isTrue,
      );
      expect(store.signals, hasLength(1));
      expect(store.signals.first.action, HomeInteractionAction.detail);

      clock = clock.add(const Duration(minutes: 2));
      expect(
        store.attributePlaybackStart(
          title: '繁花',
          tmdbId: 999,
          mediaType: 'tv',
        ),
        isTrue,
      );
      expect(store.signals, hasLength(2));
      expect(store.signals.first.action, HomeInteractionAction.play);
      expect(store.signals.first.origin, HomeRecommendationOrigin.recommendAi);
      expect(store.signals.first.countries, ['CN']);

      // 同一集后续定时进度保存不会重复刷入 play 信号。
      expect(
        store.attributePlaybackStart(
          title: '繁花',
          tmdbId: 999,
          mediaType: 'tv',
        ),
        isFalse,
      );

      // 重启新实例后磁盘持久化信号完整恢复。
      final reloaded = HomeRecommendationSignalStore(file: file, clock: () => clock);
      addTearDown(reloaded.dispose);
      expect(reloaded.signals, hasLength(2));
      expect(reloaded.signals.first.action, HomeInteractionAction.play);
      expect(reloaded.signals.first.origin, HomeRecommendationOrigin.recommendAi);
    });
  });
}
