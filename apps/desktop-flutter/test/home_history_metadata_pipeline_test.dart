import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/douban_recommendation_service.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/home_art_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_cache.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';

const imageBase = 'https://images.tmdb.org/t/p/w500';
const backdropBase = 'https://images.tmdb.org/t/p/w1280';
// 取自本轮真实缓存的公开图像字段：没有横图，只有一张1696×2528海报。
const posterOnly = <String, Object?>{
  'id': 336223,
  'name': '女友的妹妹：充满诱惑的三角关系',
  'backdrop_path': null,
  'poster_path': '/hhZx0mcYpKsWaz3r3FWT6octsXt.jpg',
  'images': {
    'backdrops': [],
    'posters': [
      {
        'file_path': '/hhZx0mcYpKsWaz3r3FWT6octsXt.jpg',
        'width': 1696,
        'height': 2528,
      },
    ],
  },
  'overview': 'TMDB简介',
  'first_air_date': '2026-01-01',
  'genres': [
    {'id': 35, 'name': '喜剧'},
  ],
};

PlaybackHistory row({String mediaType = 'tv', String episodeName = '第1集'}) =>
    PlaybackHistory(
      id: 1,
      sourceKey: 'original-source',
      siteKey: 'original-site',
      vodId: 'atvp_detail:132095',
      vodName: '女友的妹妹：充满诱惑的三角关系',
      vodPic: 'https://resource.example/poster.jpg',
      vodYear: '2024',
      flag: 'quark',
      episodeName: episodeName,
      episodeId: 'original-entry',
      positionMs: 60000,
      durationMs: 780000,
      updatedAt: 123,
      tmdbId: 336223,
      mediaType: mediaType,
    );

MetaPipeline only(List<MetaSourceKind> order) {
  var result = MetaPipeline.defaults;
  for (final field in MetaField.values) {
    result = result.withRule(result.ruleOf(field).copyWith(order: order));
  }
  return result;
}

TmdbService metadata({bool enabled = true}) {
  final service = TmdbService(
    config: () => TmdbConfig(
      enabled: enabled,
      apiKey: enabled ? 'fixture' : '',
      imageBase: imageBase,
      backdropBase: backdropBase,
    ),
  );
  addTearDown(service.close);
  return service;
}

void main() {
  test('历史已有TMDB身份时仍通过匹配回调重验', () async {
    final history = row();
    var matchCalls = 0;
    var loadedTmdbId = 0;
    final corrected = TmdbItem(
      tmdbId: 341707,
      mediaType: TmdbMediaType.tv,
      title: history.vodName,
    );
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (identity, {includeRelated = true}) async {
        loadedTmdbId = identity.tmdbId;
        return posterOnly;
      },
    );
    await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      revalidateKnownIdentity: true,
      match: (_) async {
        matchCalls++;
        return corrected;
      },
    );
    expect(matchCalls, 1);
    expect(loadedTmdbId, 341707);
  });

  test('已知历史身份重验无候选时不再使用旧身份加载元数据', () async {
    final history = row();
    var loadCalls = 0;
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (identity, {includeRelated = true}) async {
        loadCalls++;
        return posterOnly;
      },
    );
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      revalidateKnownIdentity: true,
      match: (_) async => null,
    );
    expect(loadCalls, 0);
    expect(resolved, hasLength(1));
    expect(resolved.values.single.backdrop, isNull);
  });

  test('真实poster-only字段：首页和详情使用相同背景，不再排除海报兜底', () async {
    final history = row();
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (_) async => posterOnly,
    );
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      match: (_) async =>
          throw StateError('known identity must not search again'),
    );
    const expected = '$imageBase/hhZx0mcYpKsWaz3r3FWT6octsXt.jpg';
    expect(resolved[homeHistoryKey(history)]!.backdrop, expected);
    final detail = TmdbDetailData.fromDetail(
      posterOnly,
      imageBase: imageBase,
      backdropBase: backdropBase,
    );
    expect(detail.backdropUrls.first, expected);
    expect(resolved[homeHistoryKey(history)]!.year, '2026');
    expect(history.sourceKey, 'original-source');
    expect(history.flag, 'quark');
    expect(history.positionMs, 60000);
    expect(history.updatedAt, 123);
  });

  test('资源源排在TMDB前时背景、海报、标题及年份都来自资源源', () async {
    final history = row();
    var sourceCalls = 0;
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (_) async => posterOnly,
    );
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.source, MetaSourceKind.tmdb]),
      match: (_) async =>
          throw StateError('known identity must not search again'),
      source: (entry) async {
        expect(entry.sourceKey, 'original-source');
        sourceCalls++;
        return Vod(
          vodId: entry.vodId,
          vodName: '资源源标题',
          vodPic: 'https://resource.example/fresh.jpg',
          vodContent: '资源源简介',
          vodYear: '2025',
          extra: {'type_name': '家庭'},
        );
      },
    );
    final art = resolved[homeHistoryKey(history)]!;
    expect(sourceCalls, 1);
    expect(art.title, '资源源标题');
    expect(art.poster, 'https://resource.example/fresh.jpg');
    expect(art.backdrop, 'https://resource.example/fresh.jpg');
    expect(art.overview, '资源源简介');
    expect(art.year, '2025');
  });

  test('首页续播在TMDB匹配后显示规范集号和刮削集标题', () async {
    final dir = await Directory.systemTemp.createTemp('home-season-cache');
    addTearDown(() => dir.delete(recursive: true));
    final history = row(episodeName: 'S01E01.2024.2160p.IQ.WEB-DL.H265');
    final item = TmdbItem(
      tmdbId: 336223,
      mediaType: TmdbMediaType.tv,
      title: history.vodName,
    );
    final requests = <String>[];
    final tmdb = TmdbService(
      cache: TmdbCache(cacheDir: dir.path),
      config: () => const TmdbConfig(apiKey: 'fixture'),
      client: MockClient((request) async {
        requests.add(request.url.path);
        if (request.url.path.endsWith('/tv/336223/season/1')) {
          return http.Response(
            jsonEncode({
              'id': 456,
              'season_number': 1,
              'episodes': [
                {'id': 99001, 'episode_number': 1, 'name': '归来的声音'},
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path.endsWith('/tv/336223')) {
          return http.Response(
            jsonEncode(posterOnly),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(tmdb.close);
    final service = HomeMetaService(tmdb: tmdb);
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      revalidateKnownIdentity: true,
      match: (_) async => item,
      scrapedEpisodeHistoryKeys: {homeHistoryKey(history)},
    );
    expect(
      requests.where((path) => path.endsWith('/tv/336223/season/1')),
      hasLength(1),
    );
    expect(resolved[homeHistoryKey(history)]!.episodeLabel, '第1集 · 归来的声音');

    final requestCount = requests.length;
    final rail = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      match: (_) async => item,
    );
    expect(rail[homeHistoryKey(history)]!.episodeLabel, '第1集 · 归来的声音');
    expect(requests, hasLength(requestCount), reason: '普通轨道只读已有分季缓存');
  });

  test('匹配失败或季度不明确时不加载刮削集名', () async {
    var seasonRequests = 0;
    final unmatched = row(episodeName: 'S01E01 source-original-label');
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (_) async => posterOnly,
      episodeLoader: (_, _) async {
        seasonRequests++;
        return const [TmdbEpisode(number: 1, title: '不应出现')];
      },
    );
    final noMatch = await service.resolveHistory(
      [unmatched],
      pipeline: only([MetaSourceKind.tmdb]),
      revalidateKnownIdentity: true,
      match: (_) async => null,
      scrapedEpisodeHistoryKeys: {homeHistoryKey(unmatched)},
    );
    expect(noMatch[homeHistoryKey(unmatched)]!.episodeLabel, isEmpty);
    final unknownSeason = row(episodeName: '第1集 source-original-label');
    final unknown = await service.resolveHistory(
      [unknownSeason],
      pipeline: only([MetaSourceKind.tmdb]),
      revalidateKnownIdentity: true,
      match: (_) async => TmdbItem(
        tmdbId: 336223,
        mediaType: TmdbMediaType.tv,
        title: unknownSeason.vodName,
      ),
      scrapedEpisodeHistoryKeys: {homeHistoryKey(unknownSeason)},
    );
    expect(unknown[homeHistoryKey(unknownSeason)]!.episodeLabel, isEmpty);
    expect(seasonRequests, 0);
  });

  test('TMDB未提供可读集标题时不生成误导标签', () async {
    final history = row(episodeName: 'S01E01 source-label');
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (_) async => posterOnly,
      episodeLoader: (_, _) async => const [
        TmdbEpisode(number: 1, title: 'Episode 1'),
      ],
    );
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      revalidateKnownIdentity: true,
      match: (_) async => TmdbItem(
        tmdbId: 336223,
        mediaType: TmdbMediaType.tv,
        title: history.vodName,
      ),
      scrapedEpisodeHistoryKeys: {homeHistoryKey(history)},
    );
    expect(resolved[homeHistoryKey(history)]!.episodeLabel, isEmpty);
  });
  test('分季查询失败仍返回已刮削作品字段并保留来源集名', () async {
    final history = row(episodeName: 'S01E01.2024.2160p.IQ.WEB-DL.H265');
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (_) async => posterOnly,
      episodeLoader: (_, _) async => throw StateError('season unavailable'),
    );
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      scrapedEpisodeHistoryKeys: {homeHistoryKey(history)},
      match: (_) async => null,
    );
    final meta = resolved[homeHistoryKey(history)]!;
    expect(meta.episodeLabel, isEmpty);
    expect(meta.overview, 'TMDB简介');
    expect(meta.backdrop, '$imageBase/hhZx0mcYpKsWaz3r3FWT6octsXt.jpg');
    expect(history.episodeName, 'S01E01.2024.2160p.IQ.WEB-DL.H265');
  });

  test('未进入首屏刮削集名预算的历史不追加分季请求', () async {
    final history = row(episodeName: 'S01E01.2024.2160p.IQ.WEB-DL.H265');
    var seasonRequests = 0;
    final service = HomeMetaService(
      tmdb: metadata(),
      loader: (_) async => posterOnly,
      episodeLoader: (_, _) async {
        seasonRequests++;
        return const [TmdbEpisode(number: 1, title: '归来的声音')];
      },
    );
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.tmdb]),
      match: (_) async => null,
    );
    expect(seasonRequests, 0);
    expect(resolved[homeHistoryKey(history)]!.episodeLabel, isEmpty);
    expect(resolved[homeHistoryKey(history)]!.overview, 'TMDB简介');
  });
  test('TMDB关闭仍按豆瓣字段链补背景，不抓照片评论', () async {
    final dir = Directory.systemTemp.createTempSync('home-history-fields');
    addTearDown(() => dir.deleteSync(recursive: true));
    final paths = <String>[];
    final external = ExternalMetaService(
      douban: DoubanRecommendationService(
        cacheDirectory: dir,
        delay: (_) async {},
        client: MockClient((request) async {
          paths.add(request.url.path);
          final Object body = request.url.path.endsWith('/credits')
              ? {'items': []}
              : {
                  'id': '38645936',
                  'title': '豆瓣标题',
                  'is_tv': true,
                  'type': 'tv',
                  'year': '2026',
                  'intro': '豆瓣简介',
                  'genres': ['家庭'],
                  'cover': {'url': 'https://douban.example/cover.jpg'},
                  'pubdate': ['2026-01-01(日本)'],
                };
          return http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      ),
    );
    addTearDown(external.close);
    final history = row();
    final service = HomeMetaService(tmdb: metadata(enabled: false));
    final resolved = await service.resolveHistory(
      [history],
      pipeline: only([MetaSourceKind.douban, MetaSourceKind.source]),
      external: external,
      pinned: (_) =>
          MetaIdentity.of(MetaSourceKind.douban, TmdbMediaType.tv, 38645936),
      match: (_) async => throw StateError('TMDB disabled must not match'),
    );
    final art = resolved[homeHistoryKey(history)]!;
    expect(art.title, '豆瓣标题');
    expect(art.overview, '豆瓣简介');
    expect(art.backdrop, 'https://douban.example/cover.jpg');
    expect(art.poster, 'https://douban.example/cover.jpg');
    expect(
      paths.where((p) => p.endsWith('/photos') || p.contains('comments')),
      isEmpty,
    );
  });
}
