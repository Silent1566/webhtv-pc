import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';

void main() {
  group('TmdbEpisodeCards 只按源集号自动刮削', () {
    test('无号条目即使有对应位置的 TMDB 集也只显示原名', () {
      const names = ['上', '中', '下', '正片'];
      final cards = TmdbEpisodeCards.build(
        sourceNames: names,
        metadataByNumber: {
          for (var i = 1; i <= names.length; i++)
            i: TmdbEpisode(
              number: i,
              title: '剧情$i',
              stillUrl: 'still$i',
              date: '2026-01-02',
              runtime: 42,
            ),
        },
        seasonNumber: 1,
      );
      expect(cards.map((card) => card.title), names);
      for (final card in cards) {
        expect(card.number, lessThanOrEqualTo(0));
        expect(card.subtitle, isEmpty);
        expect(card.stillUrl, isNull);
        expect(card.runtime, 0);
      }
    });
    test('长剧明确的四位集号不能因移除位置回退而丢刮削', () {
      final cards = TmdbEpisodeCards.build(
        sourceNames: const ['EP1000', '1000', '[1GB] 1000.mkv'],
        metadataByNumber: const {
          1000: TmdbEpisode(number: 1000, title: '千集剧情'),
        },
      );
      expect(cards.map((card) => card.number), [1000, 1000, 1000]);
      expect(cards.map((card) => card.title), [
        'E1000 千集剧情',
        'E1000 千集剧情',
        'E1000 千集剧情',
      ]);
    });

    test('带容量与扩展名的数字文件名按实际集号取元数据', () {
      final cards = TmdbEpisodeCards.build(
        sourceNames: const ['[3GB] 02.mkv', '[1GB] 01.mkv', 'E02_1080p.mkv'],
        metadataByNumber: const {
          1: TmdbEpisode(number: 1, title: '第一集剧情'),
          2: TmdbEpisode(number: 2, title: '第二集剧情'),
        },
      );
      expect(cards.map((card) => card.title), [
        'E2 第二集剧情',
        'E1 第一集剧情',
        'E2 第二集剧情',
      ]);
    });

    test('倒序且集名无集号：仍保留原名和未知集号', () {
      final cards = TmdbEpisodeCards.build(
        sourceNames: const ['下', '中', '上'],
        metadataByNumber: const <int, TmdbEpisode>{},
      );
      expect(cards.map((card) => card.number).toList(), [-1, -1, -1]);
      expect(cards.map((card) => card.title).toList(), ['下', '中', '上']);
    });

    test('有号集保留源集号，无号集保留原名', () {
      final cards = TmdbEpisodeCards.build(
        sourceNames: const ['第9集', '下'],
        metadataByNumber: const <int, TmdbEpisode>{},
      );
      expect(cards[0].number, 9, reason: '源集号优先');
      expect(cards[1].number, -1, reason: '线路位置不是分集身份');
    });
  });
}
