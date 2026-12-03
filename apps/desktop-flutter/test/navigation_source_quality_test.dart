import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';

void main() {
  final vod = Vod(vodId: 'show', vodName: '剧集', vodYear: '2026');
  final target = NavigationPlaybackTarget(
    vod: vod,
    seasonNumber: 1,
    expectedEpisodeCounts: {1: 10},
    knownRegularSeasonNumbers: {1},
  );
  VodPlayLine line(String flag, List<String> names) => VodPlayLine(
    flag: flag,
    episodes: [for (final name in names) VodEpisode(name: name, url: name)],
  );

  test(
    'coverage counts unique same-season episodes on the best single line',
    () {
      final a = line('A', [
        'S01E01',
        'S01E02',
        'S01E03',
        'S01E03',
        'S01E04 预告',
        'S02E04',
      ]);
      final b = line('B', ['S01E05', 'S01E06']);
      expect(navigationSourceCompleteness(target, vod, [a, b]), .3);
      final c = line('C', [for (var i = 1; i <= 8; i++) 'S01E0$i']);
      expect(navigationSourceCompleteness(target, vod, [c, a, b]), .8);
    },
  );

  test('season inventory includes announced regular seasons even when count is zero', () {
    expect(
      navigationKnownRegularSeasons([
        {'season_number': 0, 'episode_count': 2},
        {'season_number': 1, 'episode_count': 24},
        {'season_number': 2, 'episode_count': 0},
        {'season_number': 2, 'episode_count': 0},
        {'season_number': -1, 'episode_count': 1},
      ]),
      {1, 2},
    );
    expect(
      navigationSourceCompleteness(
        NavigationPlaybackTarget(
          vod: vod,
          seasonNumber: 1,
          expectedEpisodeCounts: {1: 24},
          knownRegularSeasonNumbers: navigationKnownRegularSeasons([
            {'season_number': 1, 'episode_count': 24},
            {'season_number': 2, 'episode_count': 0},
          ]),
        ),
        vod,
        [
          line('高清', ['第01集']),
        ],
      ),
      isNull,
    );
    expect(navigationKnownRegularSeasons(null), isEmpty);
  });

  test(
    'last aired episode count is not evidence of complete season inventory',
    () {
      final counts = navigationExpectedEpisodeCounts(
        seasonCounts: const {},
        lastAiredEpisode: {
          'season_number': 1,
          'episode_number': 10,
          'air_date': '2026-12-02',
        },
        now: DateTime.utc(2026, 12, 3),
      );
      expect(counts, {1: 10});
      final target = NavigationPlaybackTarget(
        vod: vod,
        seasonNumber: 1,
        expectedEpisodeCounts: counts,
      );
      expect(
        navigationSourceCompleteness(target, vod, [
          line('高清', ['01', '第02集']),
        ]),
        isNull,
      );
    },
  );

  test('unknown seasons bypass quality without guessing; known other season covers zero', () {
    expect(
      navigationSourceCompleteness(
        NavigationPlaybackTarget(vod: vod, seasonNumber: 1),
        vod,
        [
          line('A', ['第1集']),
        ],
      ),
      isNull,
    );
    expect(
      navigationSourceCompleteness(
        NavigationPlaybackTarget(
          vod: vod,
          seasonNumber: 1,
          expectedEpisodeCounts: {1: 10, 2: 8},
          knownRegularSeasonNumbers: {1, 2},
        ),
        vod,
        [
          line('A', ['第1集', '第2集']),
        ],
      ),
      isNull,
    );
    expect(
      navigationSourceCompleteness(target, vod, [
        line('A', ['01', '第02集']),
      ]),
      .2,
    );
    expect(
      navigationSourceCompleteness(target, vod, [
        line('A', ['S02E01']),
      ]),
      0,
    );
    expect(
      navigationSourceCompleteness(
        NavigationPlaybackTarget(
          vod: vod,
          isMovie: true,
          expectedEpisodeCounts: {1: 10},
        ),
        vod,
        [
          line('A', ['S01E01']),
        ],
      ),
      isNull,
    );
  });

  test(
    'exact match selects the more complete line that has the requested episode',
    () {
      final site = Site(key: 'a', name: 'A', type: 1, api: 'api');
      final short = line('short', ['S01E01']);
      final missingTarget = line('missing', [
        for (var i = 2; i <= 10; i++) 'S01E$i',
      ]);
      final better = line('ready', ['S01E01', 'S01E02', 'S01E03']);
      expect(
        matchNavigationPlayback(
          target: target,
          site: site,
          vod: vod,
          lines: [short, missingTarget, better],
          preferCompleteSources: true,
        )?.line.flag,
        'ready',
      );
      expect(
        matchNavigationPlayback(
          target: target,
          site: site,
          vod: vod,
          lines: [short, better],
        )?.line.flag,
        'short',
      );
    },
  );

  test('explicit aired episode qualifies an ongoing season against aired, not announced count', () {
    expect(
      navigationExpectedEpisodeCounts(
        seasonCounts: {1: 8, 2: 40},
        lastAiredEpisode: {
          'season_number': 2,
          'episode_number': 10,
          'air_date': '2026-12-02',
        },
        now: DateTime.utc(2026, 12, 3),
      ),
      {1: 8, 2: 10},
    );
  });

  test('complete dated episodes reveal aired count while incomplete dates retain seasonal totals', () {
    expect(
      navigationExpectedEpisodeCounts(
        seasonCounts: {1: 3, 2: 2},
        episodesBySeason: {
          1: [
            const TmdbEpisode(number: 1, seasonNumber: 1, date: '2026-12-01'),
            const TmdbEpisode(number: 2, seasonNumber: 1, date: '2026-12-03'),
            const TmdbEpisode(number: 3, seasonNumber: 1, date: '2026-12-10'),
          ],
          2: [
            const TmdbEpisode(number: 1, seasonNumber: 2, date: '2026-12-01'),
          ],
        },
        lastAiredEpisode: {
          'season_number': 2,
          'episode_number': 1,
          'air_date': '2026-12-04',
        },
        now: DateTime.utc(2026, 12, 3),
      ),
      {1: 2, 2: 2},
    );
  });
}
