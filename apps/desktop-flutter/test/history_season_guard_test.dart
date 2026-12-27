import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/protocol.dart';

void main() {
  VodPlayLine lineOf(String flag, List<(String, String)> episodes) =>
      VodPlayLine(
        flag: flag,
        episodes: [
          for (final (name, url) in episodes) VodEpisode(name: name, url: url),
        ],
      );

  test('同号但明确季度冲突时拒绝 seed 命中和进度迁移', () {
    final source = lineOf('旧线路', [
      ('S02E05', 'https://old/e5'),
      ('S02E06', 'https://old/e6'),
    ]);
    final target = lineOf('新线路', [
      ('S01E05', 'https://new/e5'),
      ('S01E06', 'https://new/e6'),
    ]);
    const seed = ResumeSeed(
      flag: '旧线路',
      episodeId: 'https://old/e5',
      episodeName: 'S02E05',
      positionMs: 600000,
      durationMs: 2400000,
    );

    expect(
      resumeEpisodeMatches(
        lines: [source, target],
        seed: seed,
        targetLine: target,
        targetEpisodeIndex: 0,
        targetEpisodeName: 'S01E05',
      ),
      isFalse,
    );
    expect(
      seedOverridesExactHistory(
        lines: [source, target],
        seed: seed,
        targetLine: target,
        targetEpisodeIndex: 0,
        targetEpisodeName: 'S01E05',
      ),
      isFalse,
    );
    expect(candidateHasResumeEpisode(lines: [target], seed: seed), isFalse);
    expect(
      resolveResumeStart(
        lines: [source, target],
        seed: seed,
        targetLine: target,
        targetEpisodeIndex: 0,
        targetEpisodeName: 'S01E05',
        targetDurationMs: 2400000,
      ),
      isNull,
    );
  });

  test('同季同号仍命中，未知季在单季线路保留兼容', () {
    final source = lineOf('旧线路', [
      ('S02E05', 'https://old/e5'),
      ('S02E06', 'https://old/e6'),
    ]);
    final target = lineOf('新线路', [
      ('S02E05', 'https://new/e5'),
      ('S02E06', 'https://new/e6'),
    ]);
    const knownSeed = ResumeSeed(
      flag: '旧线路',
      episodeId: 'https://old/e5',
      episodeName: 'S02E05',
      positionMs: 600000,
      durationMs: 2400000,
    );
    expect(candidateHasResumeEpisode(lines: [target], seed: knownSeed), isTrue);
    expect(
      resolveResumeStart(
        lines: [source, target],
        seed: knownSeed,
        targetLine: target,
        targetEpisodeIndex: 0,
        targetEpisodeName: 'S02E05',
        targetDurationMs: 2400000,
      ),
      const Duration(minutes: 10),
    );

    final oneSeason = lineOf('线路一', [('S02E05', 'https://one/e5')]);
    const unknownSeed = ResumeSeed(
      flag: '其他线路',
      episodeId: '',
      episodeName: '第5集',
      positionMs: 600000,
      durationMs: 2400000,
    );
    expect(
      candidateHasResumeEpisode(lines: [oneSeason], seed: unknownSeed),
      isTrue,
    );
  });

  test('未知季不得在多季线路按同号猜测', () {
    final line = lineOf('线路一', [
      ('S01E01', 'https://a/s1e1'),
      ('S02E02', 'https://a/s2e2'),
      ('EP05', 'https://a/e5'),
    ]);
    const seed = ResumeSeed(
      flag: '其他线路',
      episodeId: '',
      episodeName: '第5集',
      positionMs: 600000,
      durationMs: 2400000,
    );

    expect(candidateHasResumeEpisode(lines: [line], seed: seed), isFalse);
  });

  test('季号 0 是明确季度，多季冲突标签不能经单集兜底', () {
    final specialSeason = lineOf('特别季', [
      ('S00E05', 'https://special/e5'),
      ('S00E06', 'https://special/e6'),
    ]);
    final regularSeason = lineOf('正片', [
      ('S01E05', 'https://regular/e5'),
      ('S01E06', 'https://regular/e6'),
    ]);
    const specialSeed = ResumeSeed(
      flag: '特别季',
      episodeId: 'https://special/e5',
      episodeName: 'S00E05',
      positionMs: 600000,
      durationMs: 2400000,
    );
    expect(
      candidateHasResumeEpisode(lines: [regularSeason], seed: specialSeed),
      isFalse,
    );
    expect(
      resolveResumeStart(
        lines: [specialSeason, regularSeason],
        seed: specialSeed,
        targetLine: regularSeason,
        targetEpisodeIndex: 0,
        targetEpisodeName: 'S01E05',
        targetDurationMs: 2400000,
      ),
      isNull,
    );

    final ambiguousSource = lineOf('冲突源', [
      ('S01E05 S02E05', 'https://ambiguous/e5'),
    ]);
    final plainTarget = lineOf('目标', [('第5集', 'https://target/e5')]);
    const ambiguousSeed = ResumeSeed(
      flag: '冲突源',
      episodeId: 'https://ambiguous/e5',
      episodeName: 'S01E05 S02E05',
      positionMs: 600000,
      durationMs: 2400000,
    );
    expect(
      resumeEpisodeMatches(
        lines: [ambiguousSource, plainTarget],
        seed: ambiguousSeed,
        targetLine: plainTarget,
        targetEpisodeIndex: 0,
        targetEpisodeName: '第5集',
      ),
      isFalse,
    );
  });

  for (final (name, episodeId, expected) in [
    ('S01E05 S02E05', 'https://old/e5', false),
    ('第5集', '', false),
    ('S01E05 S02E05', 'https://a/e5', true),
  ]) {
    final rule = expected ? '精确 URL 优先' : '仅凭名称定位不能绕过季度守卫';
    test('同线路同名 $name：$rule', () {
      final line = lineOf('线路一', [
        (name, 'https://a/e5'),
        ('S01E01', 'https://a/s1e1'),
        ('S02E02', 'https://a/s2e2'),
      ]);
      final seed = ResumeSeed(
        flag: line.flag,
        episodeId: episodeId,
        episodeName: name,
        positionMs: 600000,
        durationMs: 2400000,
      );
      expect(
        seedOverridesExactHistory(
          lines: [line],
          seed: seed,
          targetLine: line,
          targetEpisodeIndex: 0,
          targetEpisodeName: name,
        ),
        expected,
      );
      expect(candidateHasResumeEpisode(lines: [line], seed: seed), expected);
    });
  }

  test('精确集入口与电影单集语义仍优先', () {
    final target = lineOf('新线路', [('S01E05', 'https://shared/e5')]);
    const seed = ResumeSeed(
      flag: '旧线路',
      episodeId: 'https://shared/e5',
      episodeName: 'S02E05',
      positionMs: 600000,
      durationMs: 2400000,
    );
    expect(
      resumeEpisodeMatches(
        lines: [target],
        seed: seed,
        targetLine: target,
        targetEpisodeIndex: 0,
        targetEpisodeName: 'S01E05',
      ),
      isTrue,
    );

    final movieSource = lineOf('旧电影源', [('HD中字', 'https://old/movie')]);
    final movieTarget = lineOf('新电影源', [('正片', 'https://new/movie')]);
    const movieSeed = ResumeSeed(
      flag: '旧电影源',
      episodeId: 'https://old/movie',
      episodeName: 'HD中字',
      positionMs: 600000,
      durationMs: 2400000,
    );
    expect(
      resumeEpisodeMatches(
        lines: [movieSource, movieTarget],
        seed: movieSeed,
        targetLine: movieTarget,
        targetEpisodeIndex: 0,
        targetEpisodeName: '正片',
      ),
      isTrue,
    );
  });
}
