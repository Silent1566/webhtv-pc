import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_ratings.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';

void main() {
  group('parseMdblistRatings', () {
    test('解析全量主流多平台评分、投票数与直达链接', () {
      final values = parseMdblistRatings(
        {
          'title': 'Jaws',
          'score': 86,
          'ids': {
            'imdb': 'tt0073195',
            'trakt': 457,
            'tmdb': 578,
            'mal': 5114,
            'mdblist': 'om',
          },
          'ratings': [
            {
              'source': 'imdb',
              'value': 8.1,
              'score': 81,
              'votes': 673852,
            },
            {
              'source': 'tomatoes',
              'value': 97,
              'score': 97,
              'votes': 102,
              'url': '/m/jaws',
            },
            {
              'source': 'popcorn',
              'value': 90,
              'score': 90,
              'votes': 250000,
            },
            {
              'source': 'metacritic',
              'value': 87,
              'score': 87,
              'votes': 21,
              'url': '/jaws',
            },
            {
              'source': 'trakt',
              'value': 78,
              'score': 78,
              'votes': 14033,
              'url': null,
            },
            {
              'source': 'letterboxd',
              'value': 4.1,
              'score': 82,
              'votes': 876082,
              'url': '/film/jaws/',
            },
            {
              'source': 'myanimelist',
              'value': 8.75,
              'score': 88,
              'votes': 123456,
            },
            {
              'source': 'rogerebert',
              'value': 3.5,
              'score': null,
              'votes': null,
              'url': 'great-movie-jaws-1975',
            },
          ],
        },
        mediaType: TmdbMediaType.movie,
      );

      expect(values.imdb, '8.1');
      expect(values.imdbVotes, '674K');
      expect(values.rottenTomatoes, '97%');
      expect(values.rottenTomatoesVotes, '102');
      expect(values.rottenTomatoesUrl, 'https://www.rottentomatoes.com/m/jaws');
      expect(values.rottenTomatoesAudience, '90%');
      expect(values.rottenTomatoesAudienceVotes, '250K');
      expect(values.metacritic, '87/100');
      expect(values.metacriticVotes, '21');
      expect(values.metacriticUrl, 'https://www.metacritic.com/movie/jaws/');
      expect(values.trakt, '78%');
      expect(values.traktVotes, '14K');
      expect(values.traktUrl, 'https://trakt.tv/movies/457');
      expect(values.letterboxd, '4.1/5');
      expect(values.letterboxdVotes, '876K');
      expect(values.letterboxdUrl, 'https://letterboxd.com/film/jaws/');
      expect(values.myAnimeList, '8.8');
      expect(values.myAnimeListVotes, '123K');
      expect(values.myAnimeListUrl, 'https://myanimelist.net/anime/5114');
      expect(values.rogerEbert, '3.5/4');
      expect(
        values.rogerEbertUrl,
        'https://www.rogerebert.com/reviews/great-movie-jaws-1975',
      );
      expect(values.mdblist, '8.6');
      expect(values.mdblistUrl, 'https://mdblist.com/movie/tt0073195');
    });

    test('兼容 Letterboxd 10分制样本、MDBList 0~10 新口径、剧集外链与别名', () {
      final values = parseMdblistRatings(
        {
          'score': 8.4,
          'ids': {'trakt': 1390, 'mdblist': 'tv-slug'},
          'ratings': [
            {'source': 'letterboxd', 'value': 8, 'score': 80},
            {'source': 'tomatoesaudience', 'value': 92},
            {'source': 'mal', 'value': 9.1},
            {'source': 'metacritic', 'value': 85, 'url': '/game-of-thrones'},
            {'source': 'rogerebert', 'value': 4},
          ],
        },
        mediaType: TmdbMediaType.tv,
      );

      expect(values.letterboxd, '4.0/5');
      expect(values.rottenTomatoesAudience, '92%');
      expect(values.myAnimeList, '9.1');
      expect(values.rogerEbert, '4/4');
      expect(values.mdblist, '8.4');
      expect(values.metacriticUrl, 'https://www.metacritic.com/tv/game-of-thrones/');
      expect(values.traktUrl, 'https://trakt.tv/shows/1390');
      expect(values.mdblistUrl, 'https://mdblist.com/show/tv-slug');
    });

    test('空值、0、负值、超量程分值与危险 URL 一律丢弃', () {
      final values = parseMdblistRatings(
        {
          'score': 0,
          'ratings': [
            {'source': 'imdb', 'value': 12.5, 'score': 125},
            {'source': 'tomatoes', 'value': -5, 'url': '//evil.example/x'},
            {'source': 'metacritic', 'value': null, 'url': '../etc/passwd'},
            {'source': 'letterboxd', 'value': 0, 'url': 'javascript:alert(1)'},
            {'source': 'rogerebert', 'value': 5},
            {'source': 'mdblist', 'value': 150},
          ],
        },
        mediaType: TmdbMediaType.movie,
      );

      expect(values.isEmpty, isTrue);
      expect(values.hasAnyLinkOverride, isFalse);
    });
  });

  group('DetailRatingValues 过滤、合并与映射', () {
    test('filterByEnabled 只保留启用平台的分数与票数', () {
      const values = DetailRatingValues(
        doubanRating: 8.9,
        imdb: '8.4',
        imdbVotes: '1.2M',
        rottenTomatoes: '95%',
        rottenTomatoesAudience: '91%',
        metacritic: '88/100',
        trakt: '81%',
        letterboxd: '4.3/5',
        myAnimeList: '8.7',
        rogerEbert: '4/4',
        mdblist: '8.6',
      );
      final filtered = values.filterByEnabled({
        RatingSource.douban,
        RatingSource.rottenTomatoes,
        RatingSource.letterboxd,
      });
      expect(filtered.doubanRating, 8.9);
      expect(filtered.rottenTomatoes, '95%');
      expect(filtered.letterboxd, '4.3/5');
      expect(filtered.imdb, isEmpty);
      expect(filtered.imdbVotes, isEmpty);
      expect(filtered.rottenTomatoesAudience, isEmpty);
      expect(filtered.metacritic, isEmpty);
      expect(filtered.trakt, isEmpty);
      expect(filtered.myAnimeList, isEmpty);
      expect(filtered.rogerEbert, isEmpty);
      expect(filtered.mdblist, isEmpty);
    });

    test('RatingSource 与 MetaSourceKind 双向映射一致且每个来源有合理上限', () {
      for (final source in RatingSource.values) {
        expect(RatingSource.fromMetaSource(source.metaSource), source);
        expect(source.maxValidValue, greaterThan(0));
      }
      expect(RatingSource.fromMetaSource(MetaSourceKind.bangumi), isNull);
      expect(RatingSource.fromMetaSource(MetaSourceKind.wikidata), isNull);
      expect(RatingSource.fromMetaSource(MetaSourceKind.source), isNull);
    });
  });
}
