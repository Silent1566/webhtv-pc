import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';

RecommendationEntry entry(int id, TmdbMediaType type) => RecommendationEntry(
  item: TmdbItem(
    tmdbId: id,
    mediaType: type,
    title: [type.name, id].join('-'),
    posterUrl: 'https://fixture.example/poster.jpg',
    backdropUrl: 'https://fixture.example/backdrop.jpg',
  ),
  source: RecommendationSource.tmdb,
);
void main() {
  test('account and trending are distinct homepage rows and can mix movies with TV', () {
    final feed = buildHomeFeed(
      history: [],
      followings: [],
      tmdbRecommendations: [
        entry(1, TmdbMediaType.movie),
        entry(1, TmdbMediaType.tv),
      ],
      tmdbTrending: [entry(2, TmdbMediaType.tv), entry(2, TmdbMediaType.movie)],
    );
    expect(feed.rails.map((r) => r.kind), [
      HomeRailKind.recommendTmdb,
      HomeRailKind.trendingTmdb,
    ]);
    expect(feed.rails.map((r) => r.title), ['我的推荐 · TMDB', '热门电影 · TMDB']);
    expect(feed.rails[0].items.length, 2);
    expect(feed.rails[1].items.length, 2);
  });
  test(
    'trending provides homepage candidates without history or an account',
    () {
      final feed = buildHomeFeed(
        history: [],
        followings: [],
        tmdbTrending: [entry(9, TmdbMediaType.movie)],
      );
      expect(feed.rails.single.kind, HomeRailKind.trendingTmdb);
      expect(feed.hero, isNotEmpty);
    },
  );
  test(
    'cross-row dedup keeps account recommendations ahead of overlapping trends',
    () {
      final feed = buildHomeFeed(
        history: [],
        followings: [],
        tmdbRecommendations: [entry(1, TmdbMediaType.movie)],
        tmdbTrending: [
          entry(1, TmdbMediaType.movie),
          entry(2, TmdbMediaType.tv),
        ],
      );
      expect(feed.rails.length, 2);
      expect(feed.rails.last.items.single.entry?.item.identity?.key, 'tv:2');
    },
  );
}
