import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/home_hero_ranking.dart';
import 'package:webhtv_pc/core/skip_segments.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/storage.dart';

PlaybackHistory _row(
  int id,
  String episode, {
  String type = 'tv',
  int position = 60000,
}) => PlaybackHistory(
  id: id,
  siteKey: 'fixture',
  vodId: 'v$id',
  vodName: 'work$id',
  flag: 'line',
  episodeName: episode,
  episodeId: episode,
  positionMs: position,
  durationMs: 600000,
  updatedAt: 1000,
  completed: position == 600000,
  mediaType: type,
  tmdbId: id,
);

HomeItem _item(String title) =>
    HomeItem(kind: HomeItemKind.hot, key: title, title: title);

class _EpisodeRow extends PlaybackHistory {
  _EpisodeRow(
    int id,
    String label, {
    String source = 'a',
    String? title,
    String type = 'tv',
    int position = 570000,
    int? rowId,
  }) : super(
         id: rowId ?? id,
         sourceKey: source,
         siteKey: 'site',
         vodId: 'v$id',
         vodName: title ?? 'work$id',
         flag: 'line',
         episodeId: label,
         episodeName: label,
         positionMs: position,
         durationMs: 600000,
         updatedAt: 1000,
         mediaType: type,
         tmdbId: id,
       );

  int nameReads = 0;

  @override
  String get episodeName {
    nameReads++;
    return super.episodeName;
  }
}

void main() {
  test('续播只为实际入轨作品生成卡片，同一时间选最新行且不展开超额行', () {
    final rows = [
      for (var id = 1; id <= 25; id++)
        for (var ep = 1; ep <= 40; ep++)
          _EpisodeRow(id, '第$ep集', position: 60000, rowId: (id - 1) * 40 + ep),
    ];
    final feed = buildHomeFeed(history: rows, followings: const []);
    final rail = feed.rails.singleWhere((r) => r.kind == HomeRailKind.resume);
    expect(rail.items.map((item) => item.history!.id), [
      for (var id = 25; id >= 6; id--) id * 40,
    ]);
    final selected = rail.items.map((e) => e.history).toSet();
    final built = rows.where((row) => row.nameReads > 0).toList();
    debugPrint('resumeMaterialized=${built.length} rows=${rows.length}');
    expect(built, hasLength(20));
    expect(built.every(selected.contains), isTrue);
    expect(rail.items.every((item) => item.episodeLabel.isNotEmpty), isTrue);
  });

  test('candidate labels are shared per projection, not aired decisions', () {
    final rows = [
      _EpisodeRow(1, 'S01E3'),
      _EpisodeRow(1, 'S01E2'),
      _EpisodeRow(2, 'S01E3'),
      _EpisodeRow(3, '第3集', title: '甲 第一季'),
      _EpisodeRow(4, '第3集', title: '乙 第二季'),
      _EpisodeRow(5, '正片', type: ''),
      _EpisodeRow(6, '正片', type: ''),
      _EpisodeRow(7, 'S01E3', type: 'movie'),
    ];
    final aired = <int>[];
    final skips = <int>[];
    final prepared = HomeHeroHistory(
      rows,
      lastAiredEpisodeFor: (id) {
        aired.add(id.tmdbId);
        if (id.tmdbId == 2) return null;
        return (season: id.tmdbId == 1 ? 1 : 2, episode: 3);
      },
      skipSegmentsFor: (row) {
        skips.add(row.id);
        return const SkipSegments();
      },
    );
    expect(aired, [1, 1, 2, 3, 4]);
    expect(skips, [5, 6, 7]);
    expect(rows.where(prepared.isLatestEpisode), [rows[0], rows[4]]);
    expect(rows.where(prepared.isFinishedMovie), [rows[5], rows[6], rows[7]]);
    final hot = [_item('work1'), _item('work2')];
    expect(prepared.excludesPrewarm(hot.first), isTrue);
    expect(
      homeHeroCandidates(HomeFeed.empty, hot: hot, preparedHistory: prepared),
      [hot.last],
    );
    // 首次读取集名查键并解析，重复集名只查键；未识别的集名也应命中。
    expect(rows.map((row) => row.nameReads), [2, 2, 1, 2, 1, 2, 1, 0]);

    final changed = _EpisodeRow(1, 'S01E3', source: 'b');
    final next = HomeHeroHistory([
      changed,
    ], lastAiredEpisodeFor: (_) => (season: 1, episode: 4));
    expect(changed.nameReads, 2);
    expect(next.excludesPrewarm(hot.first), isFalse);
  });

  test('one projection shares aired and outro decisions for all 120 picks', () {
    final rows = [
      _row(1, 'S01E01'),
      _row(4, 'S01E03'),
      _row(2, 'S01E02', position: 600000),
      _row(3, '', type: 'movie', position: 470000),
    ];
    final feed = HomeFeed(
      hero: [_item('work4'), _item('work3'), _item('work1'), _item('work2')],
    );
    final hot = [for (var i = 0; i < 130; i++) _item('hot$i')];
    var latest = 3;
    var airedCalls = 0;
    var skipCalls = 0;
    HomeAiredEpisode aired(TmdbIdentity id) {
      airedCalls++;
      return (season: 1, episode: latest);
    }

    SkipSegments skip(PlaybackHistory row) {
      skipCalls++;
      return const SkipSegments(outroStartMs: 500000);
    }

    // 原独立入口：候选和置顶各自计算一次。
    final baseline = homeHeroCandidates(
      feed,
      hot: hot,
      history: rows,
      lastAiredEpisodeFor: aired,
      skipSegmentsFor: skip,
    );
    expect(baseline.map((item) => item.key), [
      'work1',
      'work2',
      for (var i = 0; i < 118; i++) 'hot$i',
    ]);
    final now = DateTime.utc(2026);
    final profile = HomeUserPreferenceProfile.fromSignals(
      history: rows,
      now: now,
    );
    final expected = rankHomeHeroCandidates(
      candidates: baseline,
      profile: profile,
      history: rows,
      lastAiredEpisodeFor: aired,
      skipSegmentsFor: skip,
    );
    expect((airedCalls, skipCalls), (5, 2));
    expect(expected, hasLength(120));
    expect(expected.first.key, 'work2');

    airedCalls = skipCalls = 0;
    final prepared = HomeHeroHistory(
      rows,
      lastAiredEpisodeFor: aired,
      skipSegmentsFor: skip,
    );
    final candidates = homeHeroCandidates(
      feed,
      hot: hot,
      preparedHistory: prepared,
    );
    expect(candidates, orderedEquals(baseline));
    final shared = HomeUserPreferenceProfile.fromSignals(
      history: rows,
      preparedHistory: prepared,
      now: now,
    );
    expect(shared.tvAffinity, profile.tvAffinity);
    expect(shared.movieAffinity, profile.movieAffinity);
    expect(shared.mediaTypeConfidence, profile.mediaTypeConfidence);
    expect(shared.countryWeights, profile.countryWeights);
    expect(shared.genreWeights, profile.genreWeights);
    expect(shared.originWeights, profile.originWeights);
    final ranked = rankHomeHeroCandidates(
      candidates: candidates,
      profile: shared,
      preparedHistory: prepared,
    );
    expect(ranked, orderedEquals(expected));
    expect(prepared.excludesPrewarm(feed.hero[0]), isTrue);
    expect(prepared.excludesPrewarm(feed.hero[1]), isTrue);
    expect(prepared.excludesPrewarm(feed.hero[3]), isFalse);
    expect((airedCalls, skipCalls), (3, 1));
    expect(rows.map((row) => row.id), [1, 4, 2, 3]);

    latest++;
    final next = HomeHeroHistory(
      rows,
      lastAiredEpisodeFor: aired,
      skipSegmentsFor: skip,
    );
    expect(next.excludesPrewarm(feed.hero[0]), isFalse);
    expect((airedCalls, skipCalls), (6, 2));
  });

  test('untyped completed title blocks cold discovery but not hot', () {
    final history = HomeHeroHistory([_row(7, '', type: '', position: 600000)]);
    final item = _item('work7');
    expect(history.excludesPrewarm(item), isTrue);
    expect(
      homeHeroCandidates(HomeFeed.empty, hot: [item], preparedHistory: history),
      [item],
    );
  });
}
