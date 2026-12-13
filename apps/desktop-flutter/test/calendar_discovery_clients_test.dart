import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/following_calendar.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/bangumi_calendar_client.dart';
import 'package:webhtv_pc/services/calendar_discovery_service.dart';
import 'package:webhtv_pc/services/tmdb_calendar_client.dart';
import 'package:webhtv_pc/services/trakt_calendar_client.dart';

void main() {
  group('BangumiCalendarClient', () {
    test('解析 next.bgm.tv 对象格式：过滤非动画/NSFW/未首播，升级 lain.bgm.tv HTTPS', () {
      final body = jsonEncode({
        '1': [
          {
            'subject': {
              'id': 101,
              'type': 2,
              'name': 'Sousou no Frieren',
              'name_cn': '葬送的芙莉莲',
              'air_date': '2026-10-01',
              'images': {'large': 'http://lain.bgm.tv/pic/cover/l/101.jpg'},
              'rating': {'score': 9.10},
              'short_summary': '魔王被打倒之后的故事',
            },
          },
          {
            'subject': {
              'id': 102,
              'type': 2,
              'nsfw': true,
              'name_cn': '成人过滤测试',
            },
          },
          {
            'subject': {
              'id': 103,
              'type': 6,
              'name_cn': '非动画类型过滤',
            },
          },
          {
            'subject': {
              'id': 104,
              'type': 2,
              'name_cn': '尚未首播作品',
              'air_date': '2026-11-30',
            },
          },
        ],
        '2': [],
        '3': [],
        '4': [],
        '5': [],
        '6': [],
        '7': [],
      });
      // 2026-11-18 是周三，本周一为 2026-11-16
      final list = BangumiCalendarClient.parseWeek(
        body,
        today: DateTime(2026, 11, 18),
      );
      expect(list.length, 1);
      final item = list.single;
      expect(item.identityKey, 'bangumi:subject:101');
      expect(item.title, '葬送的芙莉莲');
      expect(item.originalTitle, 'Sousou no Frieren');
      expect(item.poster, 'https://lain.bgm.tv/pic/cover/l/101.jpg');
      expect(item.subtitle, '★ 9.1');
      expect(item.year, '2026');
      expect(item.overview, '魔王被打倒之后的故事');
      expect(item.weekly, isTrue);
      expect(item.date, DateTime(2026, 11, 16));
    });

    test('解析旧版 api.bgm.tv 数组格式 + 镜像失败后回退官方路由', () async {
      final visited = <Uri>[];
      final legacyBody = jsonEncode([
        {
          'weekday': {'id': 5},
          'items': [
            {
              'id': 202,
              'type': 2,
              'name': 'Dungeon Meshi',
              'name_cn': '迷宫饭',
              'air_date': '2026-01-04',
              'images': {'common': '//lain.bangumi.tv/pic/cover/c/202.jpg'},
              'rating': {'score': 8.5},
            },
          ],
        },
      ]);
      final client = BangumiCalendarClient(
        transport: (uri, headers) async {
          visited.add(uri);
          expect(headers['User-Agent'], isNotEmpty);
          if (visited.length < 3) throw const HttpException('mirror down');
          return legacyBody;
        },
      );
      final list = await client.fetchWeek(today: DateTime(2026, 11, 18));
      expect(visited, BangumiCalendarClient.routes);
      expect(list.single.title, '迷宫饭');
      expect(list.single.date, DateTime(2026, 11, 20));
      expect(list.single.poster, 'https://lain.bangumi.tv/pic/cover/c/202.jpg');
    });
  });

  group('TraktCalendarClient', () {
    test('构造请求 URI（weekStart-1, 8天）与 UTC -> Asia/Shanghai 日期换算', () async {
      Uri? capturedUri;
      Map<String, String>? capturedHeaders;
      final payload = jsonEncode([
        {
          // 2026-11-15T18:00:00Z -> Asia/Shanghai 2026-11-16 02:00（周一，命中窗口）
          'first_aired': '2026-11-15T18:00:00.000Z',
          'episode': {'season': 2, 'number': 4, 'title': 'The Harmonium'},
          'show': {
            'title': 'Silo',
            'original_title': 'Silo',
            'year': 2023,
            'overview': 'Underground silo drama.',
            'ids': {'trakt': 777, 'tmdb': 125988},
            'images': {'poster': ['image.tmdb.org/t/p/w500/silo.jpg']},
          },
        },
        {
          // 2026-11-15T10:00:00Z -> Asia/Shanghai 2026-11-15 18:00（上周日，落在窗口外）
          'first_aired': '2026-11-15T10:00:00.000Z',
          'episode': {'season': 1, 'number': 1, 'title': 'Out of window'},
          'show': {
            'title': 'Too Early',
            'ids': {'trakt': 888},
          },
        },
      ]);
      final client = TraktCalendarClient(
        transport: (uri, headers) async {
          capturedUri = uri;
          capturedHeaders = headers;
          return payload;
        },
      );
      final list = await client.fetchWeek(DateTime(2026, 11, 18), 'secret-id');
      expect(
        capturedUri.toString(),
        'https://api.trakt.tv/calendars/all/shows/2026-11-15/8?extended=full',
      );
      expect(capturedHeaders?['trakt-api-version'], '2');
      expect(capturedHeaders?['trakt-api-key'], 'secret-id');
      expect(list.length, 1);
      final item = list.single;
      expect(item.identityKey, 'tmdb:tv:125988');
      expect(item.tmdbId, 125988);
      expect(item.seasonNumber, 2);
      expect(item.episodeNumber, 4);
      expect(item.date, DateTime(2026, 11, 16));
      expect(item.poster, 'https://image.tmdb.org/t/p/w500/silo.jpg');
      expect(item.subtitle, 'The Harmonium');
    });

    test('空 Client ID 直接抛错且不发请求', () async {
      var called = false;
      final client = TraktCalendarClient(
        transport: (_, _) async {
          called = true;
          return '[]';
        },
      );
      await expectLater(
        client.fetchWeek(DateTime(2026, 11, 18), '   '),
        throwsArgumentError,
      );
      expect(called, isFalse);
    });
  });

  group('TmdbCalendarClient', () {
    test('按周拉取 7 天、部分天失败仍保留成功天、过滤 adult 且单日上限 20 条', () async {
      final requestedDates = <DateTime>[];
      final client = TmdbCalendarClient(
        isConfigured: () => true,
        imageBase: () => 'https://image.tmdb.org/t/p/w500',
        buildImageUrl: (base, path) => '$base$path',
        readDay: (date, refresh) async {
          requestedDates.add(date);
          if (date.day == 17) throw const HttpException('day 2 boom');
          if (date.day == 16) {
            return {
              'results': [
                {
                  'id': 500,
                  'name': '成人群过滤',
                  'adult': true,
                },
                for (var i = 1; i <= 25; i++)
                  {
                    'id': 1000 + i,
                    'name': '剧集 $i',
                    'original_name': 'Show $i',
                    'poster_path': '/p$i.jpg',
                    'vote_average': 8.36,
                    'first_air_date': '2025-05-01',
                    'overview': '简介 $i',
                  },
              ],
            };
          }
          return {'results': const []};
        },
      );
      final list = await client.fetchWeek(DateTime(2026, 11, 18));
      expect(requestedDates.length, 7);
      expect(list.length, 20);
      expect(list.first.identityKey, 'tmdb:tv:1001');
      expect(list.first.tmdbId, 1001);
      expect(list.first.subtitle, '★ 8.4');
      expect(list.first.year, '2025');
      expect(list.first.poster, 'https://image.tmdb.org/t/p/w500/p1.jpg');
    });

    test('429 限流异常立即透传', () async {
      final client = TmdbCalendarClient(
        isConfigured: () => true,
        imageBase: () => 'https://image.tmdb.org/t/p/w500',
        buildImageUrl: (base, path) => '$base$path',
        readDay: (_, _) async => throw AppError(
          AppErrorKind.tmdbHttp,
          'TMDB 请求受限 (HTTP 429)',
        ),
      );
      await expectLater(
        client.fetchWeek(DateTime(2026, 11, 18)),
        throwsA(isA<AppError>()),
      );
    });
  });

  group('CalendarDiscoveryService', () {
    test('following 模式零请求；ALL 模式聚合多源、保留未配置提示、缓存生效且错误信息脱敏', () async {
      var tmdbCalls = 0;
      var bgmCalls = 0;
      var traktCalls = 0;
      var config = const TmdbConfig(apiKey: 'MY_SECRET_TMDB_KEY');
      var traktId = 'MY_SECRET_TRAKT_ID';
      var now = DateTime(2026, 11, 18, 12);
      final logs = <({String message, bool warning})>[];

      final service = CalendarDiscoveryService(
        tmdbConfig: () => config,
        traktClientId: () => traktId,
        clock: () => now,
        log: (message, {bool warning = false}) {
          logs.add((message: message, warning: warning));
        },
        fetchTmdbWeek: (weekStart, refresh) async {
          tmdbCalls++;
          return [
            CalendarDiscoveryEntry(
              identityKey: 'tmdb:tv:1',
              title: 'TMDB 剧',
              date: weekStart,
              provider: CalendarDiscoveryProvider.tmdb,
              tmdbId: 1,
            ),
          ];
        },
        fetchBangumiWeek: (anchor) async {
          bgmCalls++;
          return [
            CalendarDiscoveryEntry(
              identityKey: 'bangumi:subject:2',
              title: 'Bangumi 番',
              date: anchor,
              provider: CalendarDiscoveryProvider.bangumi,
              weekly: true,
            ),
          ];
        },
        fetchTraktWeek: (weekStart, id) async {
          traktCalls++;
          throw Exception('failed with $id and MY_SECRET_TMDB_KEY');
        },
      );

      final empty = await service.load(
        source: CalendarFeedSource.following,
        anchor: now,
      );
      expect(empty.entries, isEmpty);
      expect(tmdbCalls + bgmCalls + traktCalls, 0);

      final all1 = await service.load(source: CalendarFeedSource.all, anchor: now);
      expect(all1.entries.length, 2);
      expect(all1.errors.length, 1);
      expect(all1.errorSummary, isNot(contains('MY_SECRET_TRAKT_ID')));
      expect(all1.errorSummary, isNot(contains('MY_SECRET_TMDB_KEY')));
      expect(all1.errorSummary, contains('<redacted>'));

      // 第二次命中 TMDB & Bangumi 缓存（Trakt 上次失败未缓存会重试）
      await service.load(source: CalendarFeedSource.all, anchor: now);
      expect(tmdbCalls, 1);
      expect(bgmCalls, 1);
      expect(traktCalls, 2);

      // forceRefresh 绕过缓存
      await service.load(
        source: CalendarFeedSource.all,
        anchor: now,
        forceRefresh: true,
      );
      expect(tmdbCalls, 2);
      expect(bgmCalls, 2);

      // 未配置凭据时设置 needsTmdbConfig / needsTraktConfig 且不发请求
      config = const TmdbConfig();
      traktId = '';
      final missing = await service.load(
        source: CalendarFeedSource.all,
        anchor: now,
      );
      expect(missing.needsTmdbConfig, isTrue);
      expect(missing.needsTraktConfig, isTrue);
      expect(tmdbCalls, 2);
      expect(traktCalls, 3);
      expect(logs, isNotEmpty);
      expect(logs.first.warning, isTrue);
      expect(logs.first.message, contains('source=all'));
      expect(logs.first.message, isNot(contains('MY_SECRET_TRAKT_ID')));
      expect(logs.first.message, isNot(contains('MY_SECRET_TMDB_KEY')));
      expect(logs.last.message, contains('missing=tmdb,trakt'));
    });
  });
}
