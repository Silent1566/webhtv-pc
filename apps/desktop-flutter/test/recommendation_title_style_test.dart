import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/home_hot.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';

RecommendationEntry candidate(int id, TmdbMediaType type) =>
    RecommendationEntry(
      item: TmdbItem(tmdbId: id, mediaType: type, title: '${type.name}-$id'),
      source: RecommendationSource.tmdb,
    );

SearchSuggestItem hotRow(String title) => SearchSuggestItem(title: title);

void main() {
  test('homepage recommendation rows share one kind-and-source pattern', () {
    final feed = buildHomeFeed(
      history: const [],
      followings: const [],
      tmdbAccountMode: false,
      tmdbRecommendations: [candidate(1, TmdbMediaType.movie)],
      doubanRecommendations: [candidate(2, TmdbMediaType.movie)],
      tmdbTrendingTv: [candidate(3, TmdbMediaType.tv)],
      tmdbTrending: [candidate(4, TmdbMediaType.movie)],
    );
    expect(feed.rails.map((rail) => rail.title), [
      '个性推荐 · 豆瓣',
      '个性推荐 · TMDB',
      '热门剧集 · TMDB',
      '热门电影 · TMDB',
    ]);
  });

  test(
    'account mode keeps the same pattern as every other recommendation row',
    () {
      final feed = buildHomeFeed(
        history: const [],
        followings: const [],
        tmdbAccountMode: true,
        tmdbRecommendations: [candidate(1, TmdbMediaType.movie)],
      );
      expect(feed.rails.single.title, '我的推荐 · TMDB');
    },
  );

  test('AI row names its kind and source instead of a bare product name', () {
    expect(aiRecommendationRailTitle, '个性推荐 · AI');
    expect(accountRecommendationRailTitle, '我的推荐 · TMDB');
  });

  test(
    'hot rows name their real ranking source instead of a bare category',
    () {
      final rails = hotRails({
        HotRankCategory.series: [hotRow('剧')],
        HotRankCategory.movie: [hotRow('影')],
        HotRankCategory.variety: [hotRow('综')],
      });
      expect(rails.map((rail) => rail.title), [
        '热门剧集 · 360影视',
        '热门电影 · 360影视',
        '热门综艺 · 360影视',
      ]);
    },
  );

  test('every recommendation title is a spaced kind-and-source pair', () {
    final feed = buildHomeFeed(
      history: const [],
      followings: const [],
      tmdbRecommendations: [candidate(1, TmdbMediaType.movie)],
      doubanRecommendations: [candidate(2, TmdbMediaType.movie)],
      tmdbTrendingTv: [candidate(3, TmdbMediaType.tv)],
      tmdbTrending: [candidate(4, TmdbMediaType.movie)],
    );
    final titles = [
      ...feed.rails.map((rail) => rail.title),
      aiRecommendationRailTitle,
      ...hotRails({
        HotRankCategory.series: [hotRow('剧')],
      }).map((rail) => rail.title),
    ];
    for (final title in titles) {
      expect(
        title.split(' · ').length,
        2,
        reason: 'kind and source only: $title',
      );
      expect(title.trim(), title);
    }
  });
}
