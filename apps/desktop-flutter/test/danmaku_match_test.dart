import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku_match.dart';

DanmakuQuery _query({String? episode = '第3集', String title = '灵笼'}) =>
    DanmakuQuery(
      title: title,
      episode: episode,
      siteKey: 'demo',
      vodId: 'vod-1',
      episodeName: episode ?? '',
    );

DanmakuLibraryEntry _entry({
  String title = '灵笼',
  String episode = '第3集',
  int? episodeNumber,
  String id = 'entry',
}) => DanmakuLibraryEntry(
  providerId: 'relay',
  id: id,
  title: title,
  episode: episode,
  episodeNumber: episodeNumber,
  url: 'https://cdn.test/$id.xml',
);

void main() {
  group('extractEpisodeNumber uses the shared episode label parser', () {
    test('reads marked, fullwidth, Chinese and season episode numbers', () {
      expect(extractEpisodeNumber('【bilibili1】 第2话 波澜初起'), 2);
      expect(extractEpisodeNumber('第１２集'), 12);
      expect(extractEpisodeNumber('第一百零二集'), 102);
      expect(extractEpisodeNumber('S01E03'), 3);
      expect(extractEpisodeNumber('Show.1x03'), 3);
    });

    test('does not use an unrelated prefix digit as the episode', () {
      expect(extractEpisodeNumber('【bilibili1】 第2话'), 2);
      expect(extractEpisodeNumber('2026 [995MB] Show.S01E03.mkv'), 3);
      expect(extractEpisodeNumber('Show (2024).mkv'), isNull);
      expect(extractEpisodeNumber('995 MB'), isNull);
    });

    test('保留中转省略「第」的短集名，不取频道后缀', () {
      expect(extractEpisodeNumber('2话'), 2);
      expect(extractEpisodeNumber('【bilibili1】 2话 波澜初起'), 2);
      expect(extractEpisodeNumber('【bilibili1】'), isNull);
      expect(extractEpisodeNumber('【bilibili1】 第2-3话'), isNull);
    });

    test('returns null for ranges and conflicting episode markers', () {
      expect(extractEpisodeNumber('第12-13集'), isNull);
      expect(extractEpisodeNumber('Show.1x03-04'), isNull);
      expect(extractEpisodeNumber('S01E03 第4集'), isNull);
      expect(extractEpisodeNumber('S01E03 S02E03'), isNull);
    });
  });

  group('episode matching', () {
    test('集名独立解析，裸数字和网盘文件不会被剧名吞掉', () {
      final query = _query(title: '灵笼 第二季', episode: '03');
      final entry = _entry(title: '灵笼 第二季', episode: '01 - [995M] 03.mkv');
      expect(entry.danmakuEpisodeNumber, 3);
      expect(danmakuEpisodeMatches(query: query, entry: entry), isTrue);
      expect(_entry(episode: '12').danmakuEpisodeNumber, 12);
      expect(
        _entry(episode: '03-04', episodeNumber: 3).danmakuEpisodeNumber,
        isNull,
      );
    });

    test('没有集号时片名中的数字不代替集号，集号分中性', () {
      final query = _query(title: '3 体', episode: null);
      final entry = _entry(title: '3 体', episode: '幕后花絮');
      expect(entry.danmakuEpisodeNumber, isNull);
      expect(danmakuEpisodeMatches(query: query, entry: _entry()), isNull);
      expect(danmakuEpisodeMatches(query: _query(), entry: entry), isNull);
      expect(
        danmakuEntrySimilarity(query: query, entry: entry),
        closeTo(titleScoreForDanmaku('3 体', '3 体') * 0.7 + 0.15, 1e-9),
      );
    });

    test('同名也不自动选中跨季、异集、范围和矛盾坐标', () {
      final query = _query(episode: 'S02E03');
      final entries = [
        _entry(episode: '1x03'),
        _entry(episode: '第4集'),
        _entry(episode: '第3-4集'),
        _entry(episode: 'S02E03 第4集'),
      ];
      expect(pickDanmakuEntry(entries: entries, query: query), isNull);
      expect(
        rankDanmakuEntries(entries: entries, query: query).map((e) => e.score),
        everyElement(lessThan(kDanmakuAutoPickThreshold)),
      );
    });

    test('查询坐标冲突不触发自动匹配，手动筛选仍保留全部', () {
      final query = _query(episode: 'S02E03 第4集');
      expect(danmakuEpisodeMatches(query: query, entry: _entry()), isNull);
      expect(pickDanmakuEntry(entries: [_entry()], query: query), isNull);
    });

    test('keeps structured episodeNumber ahead of the display string', () {
      final entry = _entry(episode: '第4集', episodeNumber: 3);
      expect(entry.danmakuEpisodeNumber, 3);
      expect(danmakuEpisodeMatches(query: _query(), entry: entry), isTrue);
    });

    test('requires the same season when both coordinates identify one', () {
      final query = _query(episode: 'S02E03');
      expect(
        danmakuEpisodeMatches(
          query: query,
          entry: _entry(episode: 'S01E03', episodeNumber: 3),
        ),
        isFalse,
      );
      expect(
        danmakuEpisodeMatches(
          query: query,
          entry: _entry(episode: 'S02E03', episodeNumber: 3),
        ),
        isTrue,
      );
    });

    test('leaves missing or ambiguous query coordinates neutral', () {
      expect(
        danmakuEpisodeMatches(
          query: _query(episode: null),
          entry: _entry(episode: '第4集'),
        ),
        isNull,
      );
      expect(
        danmakuEpisodeMatches(
          query: _query(episode: '第3-4集'),
          entry: _entry(episode: '第3集'),
        ),
        isNull,
      );
    });

    test(
      'conflicting candidate coordinates are not accepted as this episode',
      () {
        final entry = _entry(episode: 'S01E03 S02E03', episodeNumber: 3);
        expect(entry.danmakuEpisodeNumber, isNull);
        expect(danmakuEpisodeMatches(query: _query(), entry: entry), isFalse);
      },
    );
  });

  test(
    'ranking prefers the actual episode over a misleading source prefix',
    () {
      final ranked = rankDanmakuEntries(
        entries: [
          _entry(episode: '【bilibili1】 第2话', id: 'other'),
          _entry(episode: '【qq2】 第3话', id: 'current'),
        ],
        query: _query(),
      );

      expect(ranked.map((entry) => entry.id), ['current', 'other']);
      expect(pickDanmakuEntry(entries: ranked, query: _query())?.id, 'current');
    },
  );
}
