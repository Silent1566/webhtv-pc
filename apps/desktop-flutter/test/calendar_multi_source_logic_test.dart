import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/following_calendar.dart';

Following _following({
  String vodId = 'v1',
  String vodName = '测试剧',
  int released = 10,
  int watched = 5,
}) => Following(
  seriesKey: followingSeriesKey('s', vodId),
  season: 0,
  siteKey: 's',
  vodId: vodId,
  vodName: vodName,
  latestReleasedEpisode: released,
  seasonReleasedEpisodes: released,
  watchedEpisode: watched,
  status: FollowingStatus.returning,
);

void main() {
  group('CalendarFeedSource 枚举与解析', () {
    test('fromName 忽略大小写与空白，未知回落到 following', () {
      expect(CalendarFeedSource.fromName(null), CalendarFeedSource.following);
      expect(CalendarFeedSource.fromName(''), CalendarFeedSource.following);
      expect(CalendarFeedSource.fromName('  TMDB '), CalendarFeedSource.tmdb);
      expect(CalendarFeedSource.fromName('Bangumi'), CalendarFeedSource.bangumi);
      expect(CalendarFeedSource.fromName('trakt'), CalendarFeedSource.trakt);
      expect(CalendarFeedSource.fromName('ALL'), CalendarFeedSource.all);
      expect(CalendarFeedSource.fromName('unknown'), CalendarFeedSource.following);
    });

    test('includes* 标记与安卓一致', () {
      expect(CalendarFeedSource.following.includesFollowing, isTrue);
      expect(CalendarFeedSource.following.hasDiscovery, isFalse);
      expect(CalendarFeedSource.tmdb.includesTmdb, isTrue);
      expect(CalendarFeedSource.tmdb.includesFollowing, isFalse);
      expect(CalendarFeedSource.bangumi.includesBangumi, isTrue);
      expect(CalendarFeedSource.trakt.includesTrakt, isTrue);
      expect(CalendarFeedSource.all.includesFollowing, isTrue);
      expect(CalendarFeedSource.all.includesTmdb, isTrue);
      expect(CalendarFeedSource.all.includesBangumi, isTrue);
      expect(CalendarFeedSource.all.includesTrakt, isTrue);
    });
  });

  group('followingCalendarByDay 多源合并与去重', () {
    final now = DateTime(2026, 11, 20, 12).millisecondsSinceEpoch;
    final day = DateTime(2026, 11, 20);

    test('仅发现源（includeFollowing=false）只输出发现条目，且不计个人未看', () {
      final item = _following(vodName: '本地追剧');
      final byDay = followingCalendarByDay(
        items: [item],
        nowMs: now,
        includeFollowing: false,
        discoveryEntries: [
          CalendarDiscoveryEntry(
            identityKey: 'bangumi:subject:101',
            title: '葬送的芙莉莲',
            subtitle: '★ 9.1',
            date: day,
            provider: CalendarDiscoveryProvider.bangumi,
            weekly: true,
          ),
          CalendarDiscoveryEntry(
            identityKey: 'tmdb:tv:66732',
            title: '怪奇物语',
            subtitle: 'The Crawl',
            seasonNumber: 5,
            episodeNumber: 1,
            date: DateTime(2026, 11, 22),
            provider: CalendarDiscoveryProvider.trakt,
            tmdbId: 66732,
          ),
        ],
      );
      expect(byDay.keys.toList(), [day, DateTime(2026, 11, 22)]);
      final bgm = byDay[day]!.single;
      expect(bgm.isDiscovery, isTrue);
      expect(bgm.discoveryProvider, CalendarDiscoveryProvider.bangumi);
      expect(bgm.code, '每周放送');
      expect(bgm.unwatchedCount, 0);
      expect(bgm.aired, isTrue);

      final trakt = byDay[DateTime(2026, 11, 22)]!.single;
      expect(trakt.code, 'S05E01');
      expect(trakt.aired, isFalse);
      expect(trakt.episodePending, isTrue);
      expect(trakt.tmdbId, 66732);
    });

    test('全部源同日去重：本地追更与发现源命中同一 TMDB ID 或同剧名时保留本地追更', () {
      final item = _following(vodId: 'st', vodName: '怪奇物语', released: 8, watched: 5);
      final byDay = followingCalendarByDay(
        items: [item],
        nowMs: now,
        airTimes: [
          FollowingAirTime(
            seriesKey: item.seriesKey,
            season: 0,
            episode: 6,
            airAtMs: DateTime(2026, 11, 20).millisecondsSinceEpoch,
          ),
        ],
        followingTmdbIds: {item.identityKey: 66732},
        discoveryEntries: [
          CalendarDiscoveryEntry(
            identityKey: 'tmdb:tv:66732',
            title: 'Stranger Things',
            seasonNumber: 1,
            episodeNumber: 6,
            date: day,
            provider: CalendarDiscoveryProvider.trakt,
            tmdbId: 66732,
          ),
          CalendarDiscoveryEntry(
            identityKey: 'bangumi:subject:999',
            title: '怪奇物语',
            date: day,
            provider: CalendarDiscoveryProvider.bangumi,
            weekly: true,
          ),
          CalendarDiscoveryEntry(
            identityKey: 'bangumi:subject:202',
            title: '迷宫饭',
            date: day,
            provider: CalendarDiscoveryProvider.bangumi,
            weekly: true,
          ),
        ],
      );
      final entries = byDay[day]!;
      expect(entries.length, 2);
      expect(entries.where((e) => !e.isDiscovery).single.vodName, '怪奇物语');
      expect(entries.where((e) => e.isDiscovery).single.vodName, '迷宫饭');
    });

    test('同日同 TMDB 发现源：带具体集号的 Trakt 优先于无集号的 TMDB 发现占位', () {
      final byDay = followingCalendarByDay(
        items: const [],
        nowMs: now,
        includeFollowing: false,
        discoveryEntries: [
          CalendarDiscoveryEntry(
            identityKey: 'tmdb:tv:100',
            title: 'Silo',
            subtitle: '★ 8.2',
            date: day,
            provider: CalendarDiscoveryProvider.tmdb,
            tmdbId: 100,
          ),
          CalendarDiscoveryEntry(
            identityKey: 'tmdb:tv:100',
            title: 'Silo',
            subtitle: 'The Engineer',
            seasonNumber: 2,
            episodeNumber: 1,
            date: day,
            provider: CalendarDiscoveryProvider.trakt,
            tmdbId: 100,
          ),
        ],
      );
      expect(byDay[day]!.length, 1);
      expect(byDay[day]!.single.code, 'S02E01');
      expect(byDay[day]!.single.discoveryProvider, CalendarDiscoveryProvider.trakt);
    });
  });

  group('followingCalendarNearestScheduledDay', () {
    CalendarEntry dummy(DateTime d) => CalendarEntry(
      seriesKey: 'bangumi:subject:1',
      season: 0,
      vodName: 'A',
      vodPic: null,
      episode: 0,
      totalEpisodes: 0,
      watchedEpisode: 0,
      unwatchedCount: 0,
      ongoing: true,
      source: CalendarSource.real,
      totalSource: CalendarTotalSource.unknown,
      discovery: true,
      discoveryProvider: CalendarDiscoveryProvider.bangumi,
    );

    test('返回最近排期日，等距时优先较晚日期', () {
      final d1 = DateTime(2026, 11, 10);
      final d2 = DateTime(2026, 11, 20);
      final byDay = {d1: [dummy(d1)], d2: [dummy(d2)]};
      expect(followingCalendarNearestScheduledDay(byDay, DateTime(2026, 11, 12)), d1);
      expect(followingCalendarNearestScheduledDay(byDay, DateTime(2026, 11, 18)), d2);
      expect(followingCalendarNearestScheduledDay(byDay, DateTime(2026, 11, 15)), d2);
      expect(followingCalendarNearestScheduledDay(const {}, DateTime(2026, 11, 15)), isNull);
    });
  });
}
