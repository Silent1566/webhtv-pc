/// 详情页匹配到的 TMDB 身份必须回写到历史行：首页 hero 与历史页聚合读的都是
/// 历史行，只落在 `tmdb_matches` 的话「详情页有匹配、首页没有背景与简介」。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/playback_request.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_playback.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_cache.dart';
import 'package:webhtv_pc/services/tmdb_enrichment_service.dart';
import 'package:webhtv_pc/services/tmdb_identity_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/services/tmdb_stores.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';
import 'package:webhtv_pc/ui/library_pages.dart';

const String siteKey = 'nodejs_guazi';
const String vodId = '159108/24';
const String vodName = '一马当先';
const TmdbItem matchedItem = TmdbItem(
  tmdbId: 341707,
  mediaType: TmdbMediaType.tv,
  title: vodName,
);

void main() {
  late Directory tempDir;
  late AppState state;
  late List<Uri> calls;
  Completer<http.Response>? pendingSearch;
  Completer<void>? searchStarted;
  List<Map<String, Object?>>? tmdbSearchResults;
  var failTmdbSearch = false;

  setUp(() async {
    calls = <Uri>[];
    pendingSearch = null;
    searchStarted = null;
    tmdbSearchResults = null;
    failTmdbSearch = false;
    tempDir = await Directory.systemTemp.createTemp('webhtv-history-identity');
    // 任何真实 HTTP 都记下来：本文件的断言核心是「零请求」。
    Future<http.Response> respond(http.Request request) async {
      calls.add(request.url);
      if (request.url.path.endsWith('/tv/341707/season/2')) {
        return http.Response(
          jsonEncode({
            'season_number': 2,
            'episodes': [
              {'episode_number': 12, 'name': '恋恋不忘'},
              {'episode_number': 13, 'name': 'Episode 13'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path.endsWith('/tv/341707')) {
        return http.Response(
          jsonEncode({'id': 341707, 'name': '详情片名', 'poster_path': '/detail.jpg'}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (failTmdbSearch && request.url.path.contains('/search/')) {
        throw http.ClientException('offline', request.url);
      }
      if (request.url.path.contains('/search/') && tmdbSearchResults != null) {
        return http.Response(
          jsonEncode({'page': 1, 'results': tmdbSearchResults}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (pendingSearch != null && request.url.path.contains('/search/')) {
        if (!(searchStarted?.isCompleted ?? true)) searchStarted!.complete();
        return pendingSearch!.future;
      }
      return http.Response(
        jsonEncode(<String, Object?>{'page': 1, 'results': <Object?>[]}),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }

    // 身份匹配走 TmdbService，不是 AppState 的站点客户端：两处都必须注入。
    final metadata = TmdbService(
      config: () => state.tmdbConfig,
      cache: TmdbCache(cacheDir: tempDir.path),
      client: MockClient(respond),
    );
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${tempDir.path}/webhtv-pc',
          'data': '${tempDir.path}/webhtv-pc',
          'cache': '${tempDir.path}/webhtv-pc/cache',
          'state': '${tempDir.path}/webhtv-pc/logs',
        },
      ),
      log: LogService(),
      httpClient: MockClient(respond),
      tmdbService: metadata,
    );
    await state.bootstrap();
    final ok = await state.importConfig(
      jsonEncode(<String, Object?>{
        'sites': <Object?>[
          <String, Object?>{
            'key': siteKey,
            'name': '瓜子',
            'type': 3,
            'api': 'c1',
            'searchable': 1,
            'quickSearch': 1,
            'filter': 0,
          },
        ],
      }),
      displayName: '瓜子源',
    );
    expect(ok, isTrue, reason: '前置：配置导入必须成功');
    state.database!.upsertHistory(
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      flag: '瓜子专线',
      episodeName: '第1集',
      episodeId: 'https://cdn/e1.m3u8',
      positionMs: 250806,
      durationMs: 722760,
      updatedAt: 1000,
      sourceKey: state.activeSourceKey,
    );
  });

  tearDown(() async {
    state.dispose();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  PlaybackHistory row(String name) =>
      state.recentHistory(sourceKey: '').firstWhere((r) => r.vodName == name);

  DatabaseTmdbMatchStore matches() => DatabaseTmdbMatchStore(
    database: state.database!,
    configId: state.tmdbConfigId,
  );

  Future<PlaybackHistory> seedResumeMatch({
    String sourceTitle = '重紫',
    String cachedTitle = '九重紫',
    String cachedYear = '2023',
    int cachedId = 900,
    bool manual = false,
  }) async {
    expect(
      await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture')),
      isTrue,
    );
    state.database!.upsertHistory(
      siteKey: siteKey,
      vodId: vodId,
      vodName: sourceTitle,
      vodYear: '2023',
      flag: '瓜子专线',
      episodeName: '第1集',
      episodeId: 'https://cdn/e1.m3u8',
      positionMs: 250806,
      durationMs: 722760,
      updatedAt: 1000,
      sourceKey: state.activeSourceKey,
      tmdbId: cachedId,
      mediaType: 'tv',
    );
    final item = TmdbItem(
      tmdbId: cachedId,
      mediaType: TmdbMediaType.tv,
      title: cachedTitle,
      subtitle: cachedYear,
    );
    if (manual) {
      matches().putManual(
        siteKey: siteKey,
        vodId: vodId,
        sourceTitles: [sourceTitle],
        item: item,
        matchedAt: 1,
      );
    } else {
      matches().putAuto(
        siteKey: siteKey,
        vodId: vodId,
        sourceTitle: sourceTitle,
        item: item,
        matchedAt: 1,
      );
    }
    return row(sourceTitle);
  }

  for (final (title, year) in [('九重紫', '2023'), ('重紫', '2024')]) {
    test('重验旧自动匹配 $title（$year），选择重紫（2023）并回写', () async {
      final before = await seedResumeMatch(
        cachedTitle: title,
        cachedYear: year,
      );
      tmdbSearchResults = [
        {
          'id': 903,
          'media_type': 'tv',
          'name': '九重紫',
          'first_air_date': '2023-01-01',
        },
        {
          'id': 901,
          'media_type': 'tv',
          'name': '重紫',
          'first_air_date': '2024-01-01',
        },
        {
          'id': 902,
          'media_type': 'tv',
          'name': '重紫',
          'first_air_date': '2023-01-01',
        },
      ];
      expect((await state.historyTmdbItem(before))?.tmdbId, 902);
      expect(calls.any((uri) => uri.path.endsWith('/search/multi')), isTrue);
      expect(row('重紫').tmdbId, 902);
      expect(row('重紫').positionMs, before.positionMs);
    });
  }

  testWidgets('历史页保留在屏幕时分季刮削完成会补上集名', (tester) async {
    await tester.runAsync(
      () => state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture')),
    );
    state.database!.upsertHistory(
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      vodPic: 'https://example.invalid/poster.png',
      flag: '瓜子专线',
      episodeName: 'S02E12(3.01 GB)',
      episodeId: 'https://cdn/e1.m3u8',
      positionMs: 250806,
      durationMs: 722760,
      sourceKey: state.activeSourceKey,
      tmdbId: matchedItem.tmdbId,
      mediaType: 'tv',
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: HistoryPage(state: state))),
    );
    expect(find.text('第12集'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.runAsync(() => state.tmdbService.seasonEpisodes(matchedItem, 2));
    await tester.pump();
    expect(find.text('第12集 · 恋恋不忘'), findsOneWidget);
    expect(calls, hasLength(1));
  });

  test('历史按作品和季度读取真实集名，保留电影和未知条目，不追加请求', () async {
    await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture'));
    await state.tmdbService.seasonEpisodes(matchedItem, 2);
    String label(
      String raw, {
      String type = 'tv',
      int tmdbId = 341707,
      String title = vodName,
    }) {
      final history = PlaybackHistory(
        id: 1,
        siteKey: siteKey,
        vodId: vodId,
        vodName: title,
        flag: '线路一',
        episodeName: raw,
        episodeId: 'original-entry',
        positionMs: 60000,
        durationMs: 600000,
        updatedAt: 2000,
        sourceKey: state.activeSourceKey,
        tmdbId: tmdbId,
        mediaType: type,
      );
      return state.historyCardMetadata(history).episodeLabel;
    }

    expect(label('S02E12(3.01 GB)'), '第12集 · 恋恋不忘');
    expect(label('S01E12'), '第12集');
    expect(label('S02E12', tmdbId: 1), '第12集');
    expect(label('EP12'), '第12集');
    expect(label('EP12', title: '剧名 第二季'), '第12集 · 恋恋不忘');
    expect(label('S00E12', title: '剧名 第二季'), '第12集');
    expect(label('2024 1080P'), '2024 1080P');
    expect(label('花絮 S02E12'), '花絮 S02E12');
    expect(label('[6.17G] 1'), '第1集');
    expect(label('我的奇妙男友2.S02E12.1080p.mkv', tmdbId: 1), '第12集');
    expect(label('第12集(3.01 GB)', tmdbId: 1), '第12集');
    expect(label('更新至第二十四集 · 国语中字'), '更新至第二十四集 · 国语中字');
    expect(label('第2集 月下重逢'), '第2集 月下重逢');
    expect(label('第12集（上）'), '第12集（上）');
    expect(label('S02E13'), '第13集');
    expect(label('HD中字'), 'HD中字');
    expect(label('S02E12', type: 'movie'), 'S02E12');
    expect(calls, hasLength(1));
  });

  test('历史匹配记录没有海报时复用已刮削的详情，不再发请求', () async {
    await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture'));
    await state.tmdbService.detail(matchedItem, includeRelated: false);
    expect(calls, hasLength(1));
    state.rememberHistoryIdentity(
      siteKey: siteKey,
      vodId: vodId,
      item: matchedItem,
      sourceKey: state.activeSourceKey,
    );
    final card = state.historyCardMetadata(row(vodName));
    expect(card.title, '详情片名');
    expect(card.poster, endsWith('/detail.jpg'));
    expect(calls, hasLength(1));
  });

  test('详情页匹配过的作品：首页读到身份零请求，并把身份回写历史行', () async {
    final before = row(vodName);
    expect(before.tmdbId, 0, reason: '前置：历史行确实没有身份');
    DatabaseTmdbMatchStore(
      database: state.database!,
      configId: state.tmdbConfigId,
    ).putAuto(
      siteKey: siteKey,
      vodId: vodId,
      item: matchedItem,
      sourceTitle: vodName,
      matchedAt: 1,
    );

    final item = await state.historyTmdbItem(before);

    expect(item?.tmdbId, 341707);
    expect(item?.mediaType, TmdbMediaType.tv);
    expect(calls, isEmpty, reason: '已落盘的匹配结论不得再打网络（也不触发分季探测）');
    final after = row(vodName);
    expect(after.tmdbId, 341707, reason: '身份必须回写到历史行，下次读历史就有时它');
    expect(after.mediaType, 'tv');
  });

  test('没有完全同名候选时，选同年合格近似候选中标题最接近的', () async {
    final before = await seedResumeMatch(sourceTitle: '云海山河故事');
    tmdbSearchResults = [
      {
        'id': 901,
        'media_type': 'tv',
        'name': '云海山河故事外篇传奇',
        'first_air_date': '2023-01-01',
      },
      {
        'id': 902,
        'media_type': 'tv',
        'name': '云海山河故事外篇',
        'first_air_date': '2023-01-01',
      },
    ];
    expect((await state.historyTmdbItem(before))?.tmdbId, 902);
  });

  test('确认没有候选时，不用旧的错误自动身份加载详情', () async {
    final before = await seedResumeMatch();
    tmdbSearchResults = [];
    expect(await state.historyTmdbItem(before), isNull);
    expect(
      matches().find(siteKey: siteKey, vodId: vodId, sourceTitle: '重紫'),
      isNull,
    );
  });

  test('离线不是无候选：保留已有身份和缓存', () async {
    final before = await seedResumeMatch();
    failTmdbSearch = true;
    expect((await state.historyTmdbItem(before))?.tmdbId, before.tmdbId);
    expect(
      matches()
          .find(siteKey: siteKey, vodId: vodId, sourceTitle: '重紫')
          ?.identity
          .tmdbId,
      before.tmdbId,
    );
  });

  test('标题、年份都吻合的自动历史缓存零请求', () async {
    final before = await seedResumeMatch(cachedTitle: '重紫', cachedId: 902);
    expect((await state.historyTmdbItem(before))?.tmdbId, 902);
    expect(calls, isEmpty);
  });

  test('手动匹配即使标题和年份都不符也不重验', () async {
    final before = await seedResumeMatch(manual: true, cachedYear: '2024');
    expect((await state.historyTmdbItem(before))?.tmdbId, before.tmdbId);
    expect(calls, isEmpty);
  });

  test('跨源同site/vod/title的历史只读自身配置匹配，不读取当前配置结论', () async {
    final currentSource = state.activeSourceKey;
    const foreignSource = 'local|https://fixture.example/foreign.json';
    final foreignId = state.database!.saveConfig(
      name: '另一来源', origin: 'https://fixture.example/foreign.json',
      json: {'sites': [{'key': siteKey, 'name': '外源影视', 'type': 3, 'api': 'c1'}]},
      sourceKey: foreignSource, makeActive: false,
    );
    state.database!.upsertHistory(
      siteKey: siteKey, vodId: vodId, vodName: vodName, flag: '原线路',
      episodeName: '第1集', episodeId: 'foreign-entry',
      positionMs: 60000, durationMs: 600000, updatedAt: 2000,
      sourceKey: foreignSource,
    );
    for (final entry in [(state.tmdbConfigId, matchedItem),
      (foreignId, const TmdbItem(
        tmdbId: 999,
        mediaType: TmdbMediaType.tv,
        title: vodName,
        posterUrl: 'https://example.invalid/other.jpg',
      ))]) {
      DatabaseTmdbMatchStore(database: state.database!, configId: entry.$1).putAuto(
        siteKey: siteKey, vodId: vodId, item: entry.$2, sourceTitle: vodName, matchedAt: 1,
      );
    }
    final before = state.database!.findHistory(siteKey: siteKey, vodId: vodId, sourceKey: foreignSource)!;
    expect(state.historyCardMetadata(before).poster, endsWith('/other.jpg'));
    final current = state.database!.findHistory(
      siteKey: siteKey,
      vodId: vodId,
      sourceKey: currentSource,
    )!;
    expect(state.historyCardMetadata(current).poster, isNull);
    final result = await state.historyTmdbItem(before);
    expect(result?.tmdbId, 999);
    expect(state.database!.findHistory(siteKey: siteKey, vodId: vodId, sourceKey: foreignSource)!.tmdbId, 999);
    expect(state.database!.findHistory(siteKey: siteKey, vodId: vodId, sourceKey: currentSource)!.tmdbId, 0);
    expect(state.activeSourceKey, currentSource);
    expect(calls, isEmpty);
  });

  const skipRequest = PlaybackRequest(
    url: 'https://cdn/e12.m3u8',
    title: vodName,
    siteKey: siteKey,
    vodId: vodId,
    vodName: vodName,
    episodeName: 'S02E12',
    flag: '瓜子专线',
    directUrl: true,
  );
  const skipHit = {
    'id': 341707,
    'media_type': 'tv',
    'name': vodName,
    'first_air_date': '2026-01-01',
  };

  test('跳过补查：可信自动匹配只补标定身份，不改播放请求和历史', () async {
    await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture'));
    tmdbSearchResults = [skipHit];
    final identity = await state.resolveSkipIdentity(
      skipRequest,
      isCurrent: () => true,
    );
    expect(identity?.tmdbId, 341707);
    expect(identity?.seasonNumber, 2);
    expect(identity?.episodeNumber, 12);
    expect(skipRequest.tmdb, isNull);
    expect(row(vodName).hasTmdbIdentity, isFalse);
  });

  test('跳过补查：切集后不接受旧请求的搜索结果', () async {
    await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture'));
    pendingSearch = Completer<http.Response>();
    searchStarted = Completer<void>();
    var current = true;
    final pending = state.resolveSkipIdentity(
      skipRequest,
      isCurrent: () => current,
    );
    await searchStarted!.future.timeout(const Duration(seconds: 5));
    current = false;
    pendingSearch!.complete(
      http.Response(
        jsonEncode({
          'results': [skipHit],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    expect(await pending, isNull);
    expect(
      matches().find(siteKey: siteKey, vodId: vodId, sourceTitle: vodName),
      isNull,
    );
  });

  test('跳过补查：已有剧集 id 不被重配，缺季不发送整剧标定', () async {
    await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture'));
    final request = skipRequest.copyWith(
      tmdb: const TmdbPlaybackIdentity(
        tmdbId: 999,
        mediaType: TmdbMediaType.tv,
      ),
    );
    final result = await state.resolveSkipIdentity(
      request,
      isCurrent: () => true,
    );
    expect(result?.tmdbId, 999);
    expect(result?.episodeNumber, 12);
    expect(result?.seasonNumber, 2);
    expect(
      await state.resolveSkipIdentity(
        request.copyWith(episodeName: 'E12', tmdb: request.tmdb),
        isCurrent: () => true,
      ),
      isNull,
    );
    expect(calls, isEmpty);
  });

  test('已失效的首页请求不能回写缓存命中的身份', () async {
    final before = row(vodName);
    DatabaseTmdbMatchStore(database: state.database!, configId: state.tmdbConfigId).putAuto(
      siteKey: siteKey, vodId: vodId, item: matchedItem, sourceTitle: vodName, matchedAt: 1,
    );
    final result = await state.historyTmdbItem(before, isCurrent: () => false);
    expect(result, isNull);
    expect(row(vodName).tmdbId, 0);
    expect(row(vodName).positionMs, before.positionMs);
  });

  test('请求在飞时历史已换成新身份：旧结论不得回写历史或匹配表', () async {
    expect(await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture')), isTrue);
    final before = row(vodName);
    pendingSearch = Completer<http.Response>();
    searchStarted = Completer<void>();
    final pending = state.historyTmdbItem(before, isCurrent: () => true);
    // 等第一条真实搜索发出，再把历史换成更强的结论（模拟详情页/另一轮匹配先落地）。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(calls, isNotEmpty, reason: '前置：旧请求必须真的在飞');
    state.rememberHistoryIdentity(
      siteKey: siteKey, vodId: vodId,
      item: const TmdbItem(tmdbId: 999, mediaType: TmdbMediaType.tv, title: vodName),
      sourceKey: before.sourceKey,
    );
    pendingSearch!.complete(http.Response(
      jsonEncode({'results': [{'id': 341707, 'media_type': 'tv', 'name': vodName,
        'first_air_date': '2026-01-01', 'vote_average': 8.0}]}),
      200, headers: {'content-type': 'application/json; charset=utf-8'},
    ));
    expect(await pending, isNull);
    expect(row(vodName).tmdbId, 999);
    expect(row(vodName).positionMs, before.positionMs);
    expect(row(vodName).updatedAt, before.updatedAt);
  });

  test('回写只改身份两列：同一部作品的多行一起更新，进度与时间不动', () async {
    state.database!.upsertHistory(
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      flag: '备用线路',
      episodeName: '第2集',
      episodeId: 'https://cdn/e2.m3u8',
      positionMs: 60000,
      durationMs: 722760,
      updatedAt: 900,
      sourceKey: state.activeSourceKey,
    );

    state.rememberHistoryIdentity(
      siteKey: siteKey,
      vodId: vodId,
      item: matchedItem,
      sourceKey: state.activeSourceKey,
    );

    final rows = state
        .recentHistory(sourceKey: '')
        .where((r) => r.vodName == vodName)
        .toList();
    expect(rows.length, 2);
    expect(rows.every((r) => r.tmdbId == 341707), isTrue, reason: '身份是作品级的');
    expect(rows.every((r) => r.mediaType == 'tv'), isTrue);
    expect(
      {for (final r in rows) r.flag: r.positionMs},
      {'瓜子专线': 250806, '备用线路': 60000},
      reason: '回写不得碰进度',
    );
    expect(
      {for (final r in rows) r.flag: r.updatedAt},
      {'瓜子专线': 1000, '备用线路': 900},
      reason: '回写不得改更新时间（否则历史顺序会跳）',
    );
  });

  test('没有匹配结论且 TMDB 不可用：返回空、不回写、零请求', () async {
    final before = row(vodName);
    expect(await state.historyTmdbItem(before), isNull);
    expect(calls, isEmpty);
    expect(row(vodName).tmdbId, 0, reason: '匹配不到就不能给历史行编一个身份');
  });

  test('详情页匹配命中时回调数据层（TmdbState.onMatched）', () async {
    final config = const TmdbConfig(apiKey: 'k');
    final service = TmdbService(
      config: () => config,
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(<String, Object?>{'status_code': 404}),
          404,
        ),
      ),
    );
    addTearDown(service.close);
    final store = InMemoryTmdbMatchStore();
    store.putAuto(
      siteKey: siteKey,
      vodId: vodId,
      item: matchedItem,
      sourceTitle: vodName,
      matchedAt: 1,
    );
    final seen = <String>[];
    final tmdb = TmdbState(
      config: () => config,
      service: service,
      identityService: TmdbIdentityService(
        config: () => config,
        service: service,
        store: store,
      ),
      seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
      enrichmentService: TmdbEnrichmentService(
        service: service,
        config: () => config,
      ),
      onMatched: (key, id, item) => seen.add('$key|$id|${item.tmdbId}'),
    );
    addTearDown(tmdb.dispose);
    tmdb.beginLoad(
      siteKey: siteKey,
      vodId: vodId,
      sourceTitle: vodName,
      vod: Vod(vodId: vodId, vodName: vodName),
    );

    await tmdb.loadMatch(generation: tmdb.generation, sourceTitle: vodName);

    expect(seen, ['$siteKey|$vodId|341707']);
  });
}
