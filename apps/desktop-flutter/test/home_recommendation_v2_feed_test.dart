import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';

RecommendationEntry candidate(int id, TmdbMediaType type) =>
    RecommendationEntry(
      item: TmdbItem(
        tmdbId: id,
        mediaType: type,
        title: [type.name, id].join('-'),
      ),
      source: RecommendationSource.tmdb,
    );
void main() {
  test('anonymous TMDB row keeps the old personal label while account mode is explicit', () {
    final personal = buildHomeFeed(
      history: [],
      followings: [],
      tmdbAccountMode: false,
      tmdbRecommendations: [candidate(1, TmdbMediaType.movie)],
    );
    expect(personal.rails.single.title, '个性推荐 · TMDB');
    final account = buildHomeFeed(
      history: [],
      followings: [],
      tmdbAccountMode: true,
      tmdbRecommendations: [candidate(1, TmdbMediaType.movie)],
    );
    expect(account.rails.single.title, '我的推荐 · TMDB');
  });
  test('Douban precedes independently typed TV then movie weekly trends', () {
    final feed = buildHomeFeed(
      history: [],
      followings: [],
      doubanRecommendations: [candidate(2, TmdbMediaType.movie)],
      tmdbTrendingTv: [candidate(3, TmdbMediaType.tv)],
      tmdbTrending: [candidate(4, TmdbMediaType.movie)],
    );
    expect(feed.rails.map((r) => r.kind), [
      HomeRailKind.recommendDouban,
      HomeRailKind.trendingTmdbTv,
      HomeRailKind.trendingTmdb,
    ]);
    expect(feed.rails.map((r) => r.title), [
      '个性推荐 · 豆瓣',
      '热门剧集 · TMDB',
      '热门电影 · TMDB',
    ]);
  });
}
