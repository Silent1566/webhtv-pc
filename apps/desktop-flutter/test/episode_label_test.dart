import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/episode_aggregation.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_match_policy.dart';
import 'package:webhtv_pc/core/tmdb_title.dart';
import 'package:webhtv_pc/ui/player_episode_panel.dart' as panel;

VodEpisode episode(String name) => VodEpisode(name: name, url: 'url:$name');

void main() {
  for (final (name, season, number) in [
    ('火旺 (2026)/Season 01/03.mkv', 1, 3),
    (r'火旺 (2026)\第二季\03.mkv', 2, 3),
    ('03 - [995M] 07.mkv', -1, 7),
    ('Show.1x03 EP03', 1, 3),
    ('Ｓ０１Ｅ０３ 第三话', 1, 3),
    ('第03集 [1.64GB] Show.S01E03.mp4', 1, 3),
    ('Show.S01E03 Episode 3 第三话', 1, 3),
    ('Show.S01E03 [03].mp4', 1, 3),
    ('总第53集', -1, 53),
    ('第一百零二集', -1, 102),
    ('01 (176)', -1, 1),
    ('29 (04)', -1, 29),
    ('Fairy Tail 2 - 52 (227).mkv', -1, 52),
    ('Mob Psycho 100 - 09.mkv', -1, 9),
    ('[ANi] Show - 03v2 [1080p].mkv', -1, 3),
    ('Show - 08', -1, 8),
    ('[12]', -1, 12),
    ('03[1GB].mp4', -1, 3),
    ('[1.6GB] 03.mkv', -1, 3),
    (
      '3 [1.64G] 3 Body Problem.2026.S01E03.2160p.WEB-DL.H.265.DDP2.0.mp4',
      1,
      3,
    ),
    ('Show.S01E03-1080p.mkv', 1, 3),
    ('Show.S01E03_4K.mkv', 1, 3),
    ('合集/Season 01/03.mkv', 1, 3),
    ('03[1.64GB] 3 Body Problem.S01E03.2160p.mkv', 1, 3),
  ]) {
    test('同一坐标用于选集、刮削和换线：$name', () {
      expect(sourceEpisodeNumber(name), number);
      expect(sourceSeasonNumber(name), season);
      expect(metadataEpisodeNumber(name), number);
      expect(panel.episodeNumberFromName(name), number);
      final group = EpisodeAggregation.build([episode(name)]).single;
      expect(group.seasonNumber, season);
      expect(group.episodeNumber, number);
    });
  }

  for (final name in [
    'S01E03 第4集.mp4',
    '01/02',
    '03 - [995M] 86 (2021).mkv',
    'Show.1x03 第4话',
    'Show.1x03-04.mkv',
    'Show.1x03/04',
    '06-07_4K.mp4',
    'S01E03_04.mkv',
    '第3-4集',
    'S01E03 第三集-第三集',
    'S01E03.5.mkv',
    'S01E03 [04].mkv',
    '3 Body Problem (2024).mkv',
    '第3集 上下篇',
    'Show - 01-02.mkv',
    '第03集 [1.6GB] Show.S01E04.mkv',
    'S01E03 S02E03',
    'S01E03E04.mkv',
    'Show.S01E03-E04.mkv',
    'S01E03 第3期',
    '第3集 第3期',
    '第3集-第3集',
    'S02E01 总第53集',
    'S01E03 第3集上下',
    'S01E03 第3集合计 全集',
    '86 (2021).mkv',
    '1917 (2019).mp4',
    '2001 (1968).mkv',
    '86 - NCOP01.mkv',
    'Mob Psycho 100 - NCED01.mkv',
    'Series Special (1920x1080).mkv',
    '[5.37G]',
    '09 [1.3G] Show.mp4',
  ]) {
    test('不从冲突或非集号中回退猜测：$name', () {
      expect(metadataEpisodeNumber(name), -1);
      expect(sourceEpisodeNumber(name), -1);
      expect(panel.episodeNumberFromName(name), isNull);
      expect(extractPolicyEpisodeNumber(name), -1);
      final groups = EpisodeAggregation.build([episode(name), episode(name)]);
      expect(groups.map((g) => g.episodeNumber), [0, 0]);
    });
  }

  test('目录名和站源内部编号不能替代集号', () {
    for (final name in ['未编号文件-3.MP4', 'file-1.2160p', '3 Body Problem']) {
      expect(metadataEpisodeNumber(name), -1, reason: name);
      expect(sourceEpisodeNumber(name), -1, reason: name);
    }
  });

  test('带日期的综艺保留期号，冲突坐标不靠同一天合并', () {
    expect(sourceEpisodeNumber('2026-03-01 第3期'), 3);
    expect(sourceEpisodeNumber('2026-07-18.mp4'), -1);
    expect(
      EpisodeAggregation.build([
        episode('2026-07-18.mp4'),
        episode('20260718.mkv'),
      ]).single.isMultiple,
      isTrue,
    );
    final groups = EpisodeAggregation.build([
      episode('2026-03-01 第3集 第4集'),
      episode('2026-03-01 第3期 第4期'),
    ]);
    expect(groups, hasLength(2));
  });

  test('分段和预告可读集号但不能刮削为正片', () {
    for (final name in [
      'Show.S01E03 第3集上.mp4',
      'Show.S01E03 第3集 预告.mp4',
      '20261226 第3期 上',
    ]) {
      expect(sourceEpisodeNumber(name), 3);
      expect(metadataEpisodeNumber(name), -1);
    }
  });

  test('网盘列表双向选版保留发布组、画质和原始下标', () {
    final files = [
      '2 [1.63G] [ANi] Show.S01E02.2160p.mp4',
      '3 [799M] [ANi] Show.S01E03.1080p.mp4',
      '4 [950MB] [Other] Show.S01E03.2160p.mp4',
      '09[1,64 GB] [ANi] Show.S01E03.2160p',
      '04 - [1.16GiB] [ANi] Show.S01E04.2160p.mp4',
    ].map(episode).toList();
    final groups = EpisodeAggregation.build(files);
    expect(groups.map((g) => g.episodeNumber), [2, 3, 4]);
    for (final (from, to, direction) in [
      (0, 3, 1),
      (3, 0, -1),
      (3, 4, 1),
      (4, 3, -1),
    ]) {
      final next = EpisodeAggregation.adjacentGroup(
        groups,
        currentSourceIndex: from,
        direction: direction,
      )!;
      final choice = EpisodeAggregation.preferredVersion(next, files[from]);
      expect(choice?.sourceIndex, to);
      expect(choice?.episode, same(files[to]));
    }
    expect(EpisodeAggregation.preferredVersion(groups.last, files[1]), isNull);
  });

  test('重复集号前缀不能遮蔽片名、数字片名或非容量标签', () {
    for (final title in [
      'Show',
      '3 Body Problem',
      '86',
      '1923',
      '5G Show',
      '3M Show',
    ]) {
      final current = episode('３【９９５ ＭＢ】$title.S01E02.mkv');
      final group = EpisodeAggregation.build([
        episode('第03集 [1.64GB] Other.S01E03.mp4'),
        episode('03 [ANi] $title.S01E03.mp4'),
        episode('第03集 [1.64GB] $title.S01E03.mp4'),
      ]).single;
      expect(
        EpisodeAggregation.preferredVersion(group, current)?.sourceIndex,
        2,
        reason: title,
      );
    }
    expect(
      EpisodeFileSize.parse('３【９９５ ＭＢ】5G Show.S01E02.mkv')?.label,
      '995 MB',
    );
    expect(EpisodeFileSize.parse('09[1,64 GB] Show')?.label, '1.64 GB');
    expect(EpisodeFileSize.strip('5G Show'), '5G Show');
  });

  test('发布文件名的修订版与发布组都必须保留', () {
    final next = EpisodeAggregation.build([
      episode('[ANi] Show - 03v1 [1080p].mkv'),
      episode('[Other] Show - 03v2 [1080p].mkv'),
      episode('[ANi] Show - 03v2 [1080p].mkv'),
    ]).single;
    final previous = episode('[ANi] Show - 02v2 [1080p].mkv');
    expect(EpisodeAggregation.preferredVersion(next, previous)?.sourceIndex, 2);
  });

  test('导航保留全部季号信号，不把冲突的季号推断为单季', () {
    expect(navigationSeasonSignals(['1x03 2x03']), {1, 2});
    expect(navigationSeasonSignals(['Ｓ０１Ｅ０３ 第２季']), {1, 2});
    expect(navigationSeasonSignals(['0x03']), {0});
  });

  test('多季换线先选同季同集，再考虑无季号的同集', () {
    final target = ['S01E03', 'EP03', 'S02E03.1080p'].map(episode).toList();
    expect(panel.locateEpisodeInLine(episodes: target, currentName: '2x03'), 2);
    expect(panel.locateEpisodeInLine(episodes: target, currentName: '3x03'), 1);
    expect(panel.locateEpisodeInLine(episodes: target, currentName: 'EP03'), 1);
  });

  test('播放器按真正集号定位，不使用片尾编码或文件大小', () {
    expect(
      panel.locateEpisodeInLine(
        episodes: ['第1集', '第3集'].map(episode).toList(),
        currentName: '09 [1.6G] Show.S01E03.2160p.H265.mkv',
      ),
      1,
    );
  });
}
