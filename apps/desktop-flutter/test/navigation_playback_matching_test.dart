import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_swap.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';

void main() {
  Site site() => Site(key: 's', name: 'Site', type: 3, api: 'api');

  Vod vod(
    String name, {
    String year = '',
    Map<String, Object?> extra = const {},
  }) => Vod(vodId: name, vodName: name, vodYear: year, extra: extra);

  VodPlayLine line(String flag, List<VodEpisode> episodes) =>
      VodPlayLine(flag: flag, episodes: episodes);

  VodEpisode episode(String name, {Map<String, Object?> extra = const {}}) =>
      VodEpisode(name: name, url: name, extra: extra);

  NavigationPlaybackMatch? match({
    required NavigationPlaybackTarget target,
    required Vod candidate,
    required List<VodPlayLine> lines,
  }) => matchNavigationPlayback(
    target: target,
    site: site(),
    vod: candidate,
    lines: lines,
  );

  test('work discovery accepts reliable seasonless TV without inventing a playable target', () {
    final target = NavigationPlaybackTarget(
      vod: vod('剧集', year: '2026'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
      episodeNumber: 1,
    );
    final candidate = vod('剧集', year: '2026');
    final lines = [
      line('高清', [episode('第01集'), episode('第02集')]),
    ];
    final collection = collectNavigationSources(
      target: target,
      site: site(),
      vod: candidate,
      lines: lines,
    );
    expect(collection, isNotNull);
    expect(collection!.lines.single.episodes, hasLength(2));
    expect(collection.confidence, 'titleYear');
    expect(match(target: target, candidate: candidate, lines: lines), isNull);
  });

  test('unique TMDB regular season resolves a numbered source with no season label', () {
    final target = NavigationPlaybackTarget(
      vod: vod('剧集', year: '2026'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
      seasonNumber: 1,
      episodeNumber: 1,
      expectedEpisodeCounts: {0: 1, 1: 24},
      knownRegularSeasonNumbers: {1},
    );
    final candidate = vod('剧集', year: '2026');
    final result = match(
      target: target,
      candidate: candidate,
      lines: [
        line('高清', [episode('01'), episode('第2集')]),
      ],
    );
    expect(result, isNotNull);
    expect(result!.episodeIndex, 0);
    expect(result.seasonNumber, 1);
    expect(result.episodeNumber, 1);
  });

  test(
    'inferred target source season never migrates a known-season seed either',
    () {
      final target = NavigationPlaybackTarget(
        vod: vod('剧集', year: '2026'),
        identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
        seasonNumber: 1,
        episodeNumber: 1,
        expectedEpisodeCounts: {1: 24},
        knownRegularSeasonNumbers: {1},
        resumeSeed: const ResumeSeed(
          flag: 'S01',
          episodeId: 'old',
          episodeName: 'S01E01',
          positionMs: 30000,
          durationMs: 100000,
        ),
      );
      final result = match(
        target: target,
        candidate: vod('剧集', year: '2026'),
        lines: [
          line('高清', [episode('第01集'), episode('第02集')]),
        ],
      );
      expect(result, isNotNull);
      expect(navigationResumeSeedForMatch(target, result!), isNull);
    },
  );

  test('unique-season inference never migrates progress when the source seed season is unknown', () {
    final target = NavigationPlaybackTarget(
      vod: vod('剧集', year: '2026'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
      seasonNumber: 1,
      episodeNumber: 1,
      resumeSeed: const ResumeSeed(
        flag: '旧线路',
        episodeId: 'old-1',
        episodeName: '第1集',
        positionMs: 30000,
        durationMs: 100000,
      ),
      expectedEpisodeCounts: {1: 24},
      knownRegularSeasonNumbers: {1},
    );
    final result = match(
      target: target,
      candidate: vod('剧集', year: '2026'),
      lines: [
        line('高清', [episode('01'), episode('第2集')]),
      ],
    );
    expect(result, isNotNull);
    expect(navigationResumeSeedForMatch(target, result!), isNull);
  });

  test('last-aired episode without season inventory does not infer a unique source season', () {
    final target = NavigationPlaybackTarget(
      vod: vod('剧集', year: '2026'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
      seasonNumber: 1,
      episodeNumber: 1,
      expectedEpisodeCounts: {1: 10},
    );
    expect(
      match(
        target: target,
        candidate: vod('剧集', year: '2026'),
        lines: [
          line('高清', [episode('01'), episode('第2集')]),
        ],
      ),
      isNull,
    );
  });

  test(
    'unknown and multiple regular seasons never infer a seasonless source',
    () {
      for (final counts in [
        <int, int>{},
        {1: 24, 2: 12},
      ]) {
        expect(
          match(
            target: NavigationPlaybackTarget(
              vod: vod('剧集', year: '2026'),
              identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
              seasonNumber: 1,
              episodeNumber: 1,
              expectedEpisodeCounts: counts,
              knownRegularSeasonNumbers: counts.keys
                  .where((n) => n > 0)
                  .toSet(),
            ),
            candidate: vod('剧集', year: '2026'),
            lines: [
              line('高清', [episode('01'), episode('第2集')]),
            ],
          ),
          isNull,
        );
      }
    },
  );

  test('a mixed-season line never infers missing episode seasons from a sole-season target', () {
    final target = NavigationPlaybackTarget(
      vod: vod('剧集', year: '2026'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
      seasonNumber: 1,
      episodeNumber: 1,
      expectedEpisodeCounts: {1: 24},
      knownRegularSeasonNumbers: {1},
    );
    expect(
      match(
        target: target,
        candidate: vod('剧集', year: '2026'),
        lines: [
          line('高清', [episode('01'), episode('S02E02')]),
        ],
      ),
      isNull,
    );
  });

  test('explicit source season conflict overrides unique-season metadata', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('剧集', year: '2026'),
        identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
        seasonNumber: 1,
        episodeNumber: 1,
        expectedEpisodeCounts: {1: 24},
        knownRegularSeasonNumbers: {1},
      ),
      candidate: vod('剧集', year: '2026'),
      lines: [
        line('S02', [episode('第01集')]),
      ],
    );
    expect(result, isNull);
  });

  test('work discovery rejects known identity, year and media conflicts', () {
    final target = NavigationPlaybackTarget(
      vod: vod('剧集', year: '2026'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
    );
    for (final candidate in [
      vod('剧集', year: '2025'),
      vod('剧集', year: '2026', extra: {'tmdb_id': 43, 'media_type': 'tv'}),
      vod('剧集', year: '2026', extra: {'media_type': 'movie'}),
      vod('剧集续作', year: '2026'),
    ]) {
      expect(
        collectNavigationSources(
          target: target,
          site: site(),
          vod: candidate,
          lines: [
            line('高清', [episode('第1集')]),
          ],
        ),
        isNull,
      );
    }
  });

  test('accepts an identified movie only on its main feature episode', () {
    final target = NavigationPlaybackTarget(
      vod: vod('Film', year: '2020'),
      identity: TmdbIdentity.of(TmdbMediaType.movie, 9),
      isMovie: true,
    );
    final result = match(
      target: target,
      candidate: vod('Film', year: '2020'),
      lines: [
        line('main', [episode('正片')]),
      ],
    );
    expect(result, isNotNull);
    expect(result!.line.flag, 'main');
    expect(result.episodeIndex, 0);
    expect(result.confidence, 'titleYear');
  });

  test('uses nested TMDB payload for identical candidate identity', () {
    final target = NavigationPlaybackTarget(
      vod: vod('Film', year: '2020'),
      identity: TmdbIdentity.of(TmdbMediaType.movie, 42),
      isMovie: true,
    );
    final candidate = vod(
      'Remote title',
      extra: {
        'tmdb': {
          'schema': 1,
          'id': 42,
          'media_type': 'movie',
          'detail': {'title': 'Remote title'},
        },
      },
    );
    final result = match(
      target: target,
      candidate: candidate,
      lines: [
        line('main', [episode('正片')]),
      ],
    );
    expect(result?.confidence, 'tmdb');
  });

  test('rejects TMDB and explicit year conflicts', () {
    final target = NavigationPlaybackTarget(
      vod: vod('Film', year: '2020'),
      identity: TmdbIdentity.of(TmdbMediaType.movie, 42),
      isMovie: true,
    );
    expect(
      match(
        target: target,
        candidate: vod(
          'Film',
          year: '2020',
          extra: {
            'tmdb': {
              'schema': 1,
              'id': 43,
              'media_type': 'movie',
              'detail': {'title': 'Film'},
            },
          },
        ),
        lines: [
          line('main', [episode('正片')]),
        ],
      ),
      isNull,
    );
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Film', year: '2020'),
          isMovie: true,
        ),
        candidate: vod('Film', year: '2021'),
        lines: [
          line('main', [episode('正片')]),
        ],
      ),
      isNull,
    );
  });

  test('locates S2E3 from episode name and TMDB episode metadata', () {
    final target = NavigationPlaybackTarget(
      vod: vod('Show', year: '2020'),
      identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
      seasonNumber: 2,
      episodeNumber: 3,
    );
    final result = match(
      target: target,
      candidate: vod('Show', year: '2020'),
      lines: [
        line('main', [
          episode('S02E02'),
          episode(
            '第三话',
            extra: const {'tmdb_season_number': 2, 'tmdb_episode_number': 3},
          ),
        ]),
      ],
    );
    expect(result?.episodeIndex, 1);
  });

  test('does not match when the selected episode is missing', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        seasonNumber: 2,
        episodeNumber: 3,
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('main', [episode('S02E02')]),
      ],
    );
    expect(result, isNull);
  });

  test('rejects an ancillary episode even when its numbering matches', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        seasonNumber: 1,
        episodeNumber: 1,
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('extras', [episode('S01E01 预告')]),
      ],
    );
    expect(result, isNull);
  });

  test('uses a numbered first episode rather than a random line entry', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        seasonNumber: 1,
        episodeNumber: 1,
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('S01 main', [episode('不明合集'), episode('第1集')]),
      ],
    );
    expect(result?.episodeIndex, 1);
  });

  test(
    'rejects unknown season when one episode number occurs in multiple seasons',
    () {
      final result = match(
        target: NavigationPlaybackTarget(
          vod: vod('Show', year: '2020'),
          episodeNumber: 3,
        ),
        candidate: vod('Show', year: '2020'),
        lines: [
          line('main', [episode('S01E03'), episode('S02E03')]),
        ],
      );
      expect(result, isNull);
    },
  );

  test('same TMDB identity cannot override an explicit year conflict', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Film', year: '2020'),
        identity: TmdbIdentity.of(TmdbMediaType.movie, 42),
        isMovie: true,
      ),
      candidate: vod(
        'Film',
        year: '2021',
        extra: const {'media_type': 'movie', 'tmdb_id': 42},
      ),
      lines: [
        line('main', [episode('正片')]),
      ],
    );
    expect(result, isNull);
  });

  test('reliable title-year normalization does not accept missing year or containment', () {
    final target = NavigationPlaybackTarget(
      vod: vod('Film', year: '2020'),
      isMovie: true,
    );
    expect(
      match(
        target: target,
        candidate: vod('Film'),
        lines: [
          line('main', [episode('正片')]),
        ],
      ),
      isNull,
    );
    expect(
      match(
        target: target,
        candidate: vod('Film sequel', year: '2020'),
        lines: [
          line('main', [episode('正片')]),
        ],
      ),
      isNull,
    );
    expect(
      match(
        target: target,
        candidate: vod('  Film  ', year: '2020'),
        lines: [
          line('main', [episode('正片')]),
        ],
      )?.confidence,
      'titleYear',
    );
  });

  test(
    'target seed first-season flag cannot be rebound onto target second season',
    () {
      final result = matchNavigationPlayback(
        target: NavigationPlaybackTarget(
          vod: Vod(vodId: 'wanted', vodName: 'Show', vodYear: '2020'),
          seasonNumber: 2,
          resumeSeed: const ResumeSeed(
            flag: '第一季',
            episodeId: 'old',
            episodeName: '第3集',
            positionMs: 90000,
            durationMs: 2400000,
          ),
        ),
        site: Site(key: 'target', name: 'Target', type: 1, api: 'http://test'),
        vod: Vod(vodId: 'found', vodName: 'Show', vodYear: '2020'),
        lines: [
          VodPlayLine(
            flag: '第二季',
            episodes: [VodEpisode(name: 'S02E03', url: 'new')],
          ),
        ],
      );
      expect(result, isNull);
    },
  );
  test('does not guess a movie from an unknown target type', () {
    expect(
      match(
        target: NavigationPlaybackTarget(vod: vod('Film', year: '2020')),
        candidate: vod('Film', year: '2020'),
        lines: [
          line('main', [episode('正片')]),
        ],
      ),
      isNull,
    );
  });

  test('derives S2E3 from the actual resume seed, never the old URL', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        resumeSeed: const ResumeSeed(
          flag: 'old',
          episodeId: 'old-url',
          episodeName: 'S02E03',
          positionMs: 9000,
          durationMs: 100000,
        ),
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('main', [episode('S02E03')]),
      ],
    );
    expect(result?.episode.url, 'S02E03');
  });

  test('source order among unique matching lines wins, not episode count', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        seasonNumber: 2,
        episodeNumber: 3,
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('first', [episode('S02E03')]),
        line('longer', [
          episode('S02E01'),
          episode('S02E02'),
          episode('S02E03'),
        ]),
      ],
    );
    expect(result?.line.flag, 'first');
  });

  test('rejects unnumbered multiple entries even for the first episode', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show', year: '2020'),
          seasonNumber: 1,
          episodeNumber: 1,
        ),
        candidate: vod('Show', year: '2020'),
        lines: [
          line('S01', [episode('a'), episode('b')]),
        ],
      ),
      isNull,
    );
  });

  test('movie trailer is not the main feature and duplicate numbered episodes are ambiguous', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Film', year: '2020'),
          isMovie: true,
        ),
        candidate: vod('Film', year: '2020'),
        lines: [
          line('main', [episode('Trailer')]),
        ],
      ),
      isNull,
    );
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show', year: '2020'),
          seasonNumber: 1,
          episodeNumber: 1,
        ),
        candidate: vod('Show', year: '2020'),
        lines: [
          line('main', [episode('S01E01'), episode('S01E01')]),
        ],
      ),
      isNull,
    );
  });

  test(
    'candidate title season conflicts with otherwise matching episode metadata',
    () {
      expect(
        match(
          target: NavigationPlaybackTarget(
            vod: vod('Show'),
            identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
            seasonNumber: 2,
            episodeNumber: 3,
          ),
          candidate: vod(
            'Show 第1季',
            extra: const {'media_type': 'tv', 'tmdb_id': 9},
          ),
          lines: [
            line('main', [episode('S02E03')]),
          ],
        ),
        isNull,
      );
    },
  );

  test('TV season inferred from actual target title can locate numbered episode one', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show 第2季'),
        identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
      ),
      candidate: vod('Show', extra: const {'media_type': 'tv', 'tmdb_id': 9}),
      lines: [
        line('S02', [episode('第1集')]),
      ],
    );
    expect(result?.episode.name, '第1集');
  });

  test('ancillary line cannot masquerade as a main feature', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Film', year: '2020'),
          isMovie: true,
        ),
        candidate: vod('Film', year: '2020'),
        lines: [
          line('花絮', [episode('正片')]),
        ],
      ),
      isNull,
    );
  });

  test(
    'unknown target season never guesses from an unseasoned episode number',
    () {
      expect(
        match(
          target: NavigationPlaybackTarget(
            vod: vod('Show', year: '2020'),
            episodeNumber: 3,
          ),
          candidate: vod('Show', year: '2020'),
          lines: [
            line('main', [episode('第3集')]),
          ],
        ),
        isNull,
      );
    },
  );

  test('episode name alone reliably locates S2E3 on a multi-season line', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        seasonNumber: 2,
        episodeNumber: 3,
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('main', [episode('S01E03'), episode('S02E03')]),
      ],
    );
    expect(result?.episodeIndex, 1);
  });

  test('contradictory episode metadata cannot silently override explicit source numbering', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show', year: '2020'),
          seasonNumber: 2,
          episodeNumber: 3,
        ),
        candidate: vod('Show', year: '2020'),
        lines: [
          line('main', [
            episode(
              'S01E03',
              extra: const {'tmdb_season_number': 2, 'tmdb_episode_number': 3},
            ),
          ]),
        ],
      ),
      isNull,
    );
  });

  test('an unnumbered episode can be located but progress needs a proven source season', () {
    const seed = ResumeSeed(
      flag: 'old',
      episodeId: 'old-url',
      episodeName: '终章',
      positionMs: 9000,
      durationMs: 100000,
    );
    NavigationPlaybackTarget target([int? sourceSeason]) =>
        NavigationPlaybackTarget(
          vod: vod('Show 第2季'),
          identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
          resumeSeed: seed,
          resumeSeasonNumber: sourceSeason,
        );
    final unproven = target();
    final result = match(
      target: unproven,
      candidate: vod('Show', extra: const {'media_type': 'tv', 'tmdb_id': 9}),
      lines: [
        line('S02', [episode('第1集'), episode('终章')]),
      ],
    );
    expect(result?.episodeIndex, 1);
    expect(navigationResumeSeedForMatch(unproven, result!), isNull);
    expect(
      navigationResumeSeedForMatch(target(2), result)?.positionMs,
      seed.positionMs,
    );
    expect(navigationResumeSeedForMatch(target(1), result), isNull);
  });

  test('a conflicting title season in the target cannot be overridden by explicit season', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show 第1季'),
          identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
          seasonNumber: 2,
          episodeNumber: 3,
        ),
        candidate: vod('Show', extra: const {'media_type': 'tv', 'tmdb_id': 9}),
        lines: [
          line('S02', [episode('S02E03')]),
        ],
      ),
      isNull,
    );
  });

  test('missing real episode URL is never a ready playback target', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Film', year: '2020'),
          isMovie: true,
        ),
        candidate: vod('Film', year: '2020'),
        lines: [
          line('main', [VodEpisode(name: '正片', url: '')]),
        ],
      ),
      isNull,
    );
  });

  test(
    'folder match preserves child playback routes as an immutable snapshot',
    () {
      final routes = <String, SwapLineRoute>{
        'child-line': const SwapLineRoute(
          siteKey: 's',
          siteName: 'Site',
          vodId: 'child-vod',
        ),
      };
      final selected = line('child-line', [episode('正片')]);
      final result = NavigationPlaybackMatch(
        site: site(),
        vod: vod('Folder'),
        lines: [selected],
        line: selected,
        episodeIndex: 0,
        confidence: 'titleYear',
        routes: routes,
      );
      routes.clear();
      expect(result.routes['child-line']!.vodId, 'child-vod');
      expect(() => result.routes.clear(), throwsUnsupportedError);
      expect(
        NavigationPlaybackMatch(
          site: site(),
          vod: vod('Film'),
          lines: [selected],
          line: selected,
          episodeIndex: 0,
          confidence: 'titleYear',
        ).routes,
        isEmpty,
      );
    },
  );

  test(
    'known episode season zero cannot inherit regular season one from its line',
    () {
      expect(
        match(
          target: NavigationPlaybackTarget(
            vod: vod('Show', year: '2020'),
            seasonNumber: 1,
            episodeNumber: 3,
          ),
          candidate: vod('Show', year: '2020'),
          lines: [
            line('S01', [
              episode(
                '第三话',
                extra: const {
                  'tmdb_season_number': 0,
                  'tmdb_episode_number': 3,
                },
              ),
            ]),
          ],
        ),
        isNull,
      );
    },
  );

  test('known target season zero locates the actual specials episode', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        seasonNumber: 0,
        episodeNumber: 3,
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('main', [
          episode(
            '第三话',
            extra: const {'tmdb_season_number': 0, 'tmdb_episode_number': 3},
          ),
        ]),
      ],
    );
    expect(result?.episodeIndex, 0);
  });

  test('conflicting title and nested payload seasons cannot select the title season', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show'),
          identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
          seasonNumber: 1,
          episodeNumber: 3,
        ),
        candidate: vod(
          'Show 第1季',
          extra: const {
            'tmdb': {
              'schema': 1,
              'id': 9,
              'media_type': 'tv',
              'season_number': 2,
              'detail': {'name': 'Show'},
            },
          },
        ),
        lines: [
          line('S01', [episode('S01E03')]),
        ],
      ),
      isNull,
    );
  });

  test('explicit nested payload season zero cannot be hidden by a regular title season', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show'),
          identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
          seasonNumber: 1,
          episodeNumber: 3,
        ),
        candidate: vod(
          'Show 第1季',
          extra: const {
            'tmdb': {
              'schema': 1,
              'id': 9,
              'media_type': 'tv',
              'season_number': 0,
              'detail': {'name': 'Show'},
            },
          },
        ),
        lines: [
          line('S01', [episode('S01E03')]),
        ],
      ),
      isNull,
    );
  });

  test(
    'explicit nested payload season zero supplies a known specials season',
    () {
      final result = match(
        target: NavigationPlaybackTarget(
          vod: vod('Show', year: '2020'),
          seasonNumber: 0,
          episodeNumber: 3,
        ),
        candidate: vod(
          'Show',
          year: '2020',
          extra: const {
            'tmdb': {
              'schema': 1,
              'id': 9,
              'media_type': 'tv',
              'season_number': 0,
              'detail': {'name': 'Show'},
            },
          },
        ),
        lines: [
          line('main', [episode('第3集')]),
        ],
      );
      expect(result?.episodeIndex, 0);
    },
  );

  test('missing nested payload season does not fabricate specials or conflict with a title season', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show'),
        identity: TmdbIdentity.of(TmdbMediaType.tv, 9),
        seasonNumber: 1,
        episodeNumber: 3,
      ),
      candidate: vod(
        'Show 第1季',
        extra: const {
          'tmdb': {
            'schema': 1,
            'id': 9,
            'media_type': 'tv',
            'detail': {'name': 'Show'},
          },
        },
      ),
      lines: [
        line('main', [episode('第3集')]),
      ],
    );
    expect(result?.episodeIndex, 0);
  });

  test(
    'known candidate TV media type without TMDB id rejects a movie target',
    () {
      expect(
        match(
          target: NavigationPlaybackTarget(
            vod: vod('Film', year: '2020'),
            isMovie: true,
          ),
          candidate: vod(
            'Film',
            year: '2020',
            extra: const {'media_type': 'tv'},
          ),
          lines: [
            line('main', [episode('正片')]),
          ],
        ),
        isNull,
      );
    },
  );

  test(
    'known candidate movie media type with invalid TMDB id rejects a TV target',
    () {
      expect(
        match(
          target: NavigationPlaybackTarget(
            vod: vod('Show', year: '2020'),
            seasonNumber: 1,
            episodeNumber: 3,
          ),
          candidate: vod(
            'Show',
            year: '2020',
            extra: const {'media_type': 'movie', 'tmdb_id': 0},
          ),
          lines: [
            line('S01', [episode('第3集')]),
          ],
        ),
        isNull,
      );
    },
  );

  test(
    'known target movie media type without TMDB id supplies film intent',
    () {
      final result = match(
        target: NavigationPlaybackTarget(
          vod: vod('Film', year: '2020', extra: const {'media_type': 'movie'}),
        ),
        candidate: vod('Film', year: '2020'),
        lines: [
          line('main', [episode('正片')]),
        ],
      );
      expect(result?.episodeIndex, 0);
    },
  );

  test('explicit S00 episode name remains specials rather than inheriting line S01', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod('Show', year: '2020'),
          seasonNumber: 1,
          episodeNumber: 3,
        ),
        candidate: vod('Show', year: '2020'),
        lines: [
          line('S01', [episode('S00E03')]),
        ],
      ),
      isNull,
    );
  });

  test('actual S00 resume seed and line preserve known specials season', () {
    final result = match(
      target: NavigationPlaybackTarget(
        vod: vod('Show', year: '2020'),
        resumeSeed: const ResumeSeed(
          flag: 'old',
          episodeId: 'old',
          episodeName: 'S00E03',
          positionMs: 9000,
          durationMs: 100000,
        ),
      ),
      candidate: vod('Show', year: '2020'),
      lines: [
        line('S00', [episode('第3集')]),
      ],
    );
    expect(result?.episodeIndex, 0);
  });

  test('target title and nested payload conflict is rejected too', () {
    expect(
      match(
        target: NavigationPlaybackTarget(
          vod: vod(
            'Show 第1季',
            extra: const {
              'tmdb': {
                'schema': 1,
                'id': 9,
                'media_type': 'tv',
                'season_number': 2,
                'detail': {'name': 'Show'},
              },
            },
          ),
          episodeNumber: 3,
        ),
        candidate: vod('Show', extra: const {'media_type': 'tv', 'tmdb_id': 9}),
        lines: [
          line('S01', [episode('S01E03')]),
        ],
      ),
      isNull,
    );
  });
}
