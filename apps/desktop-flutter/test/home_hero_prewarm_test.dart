import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/ai_content/recommendation.dart' as ai_rec;
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/home_hero_art.dart';
import 'package:webhtv_pc/core/home_recommendation_signal.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/watched_recommendation.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/home_hero_prewarm_store.dart';
import 'package:webhtv_pc/services/home_hero_startup_cache.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/state/home_hero_session.dart';
import 'package:webhtv_pc/ui/home_hero.dart';
import 'package:webhtv_pc/ui/home_page.dart';
import 'package:webhtv_pc/ui/app.dart' show AppShell;
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/tmdb_home_fixture.dart';
import 'support/detail_test_seams.dart';

class _PrewarmLog extends MemoryOnlyLogService {
  void Function(String)? onInfo;
  @override
  void info(String message, {String? scope}) {
    super.info(message, scope: scope);
    onInfo?.call(message);
  }
}

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xff1e4b8f), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

/// 在 testWidgets 的 FakeAsync 环境中等待后台 Isolate 缓存队列排空。
///
/// 若前置 `save()` / `readAsync()` 是在 FakeAsync 区域内发起的，其 `Isolate.run`
/// 完成后的续体会排进 FakeAsync 微任务队列；若此时在 `tester.runAsync` 内直接
/// `await readAsync(...)` 而不冲刷 FakeAsync 微任务，会形成互相等待的死锁。
Future<T> _awaitCacheWithPump<T>(
  WidgetTester tester,
  Future<T> Function() action, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  var done = false;
  T? value;
  Object? error;
  StackTrace? stack;
  await tester.runAsync(() async {
    unawaited(
      action().then(
        (result) {
          value = result;
          done = true;
        },
        onError: (Object e, StackTrace s) {
          error = e;
          stack = s;
          done = true;
        },
      ),
    );
  });
  final deadline = Stopwatch()..start();
  while (!done && deadline.elapsed < timeout) {
    await tester.pump();
    if (done) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  await tester.pump();
  if (!done) {
    throw TimeoutException('等待后台缓存异步屏障超时', timeout);
  }
  if (error != null) Error.throwWithStackTrace(error!, stack!);
  return value as T;
}

Future<void> _drainHeroCacheBarriers(WidgetTester tester, Directory dir) async {
  await _awaitCacheWithPump<void>(
    tester,
    () => Future.wait<void>([
      HomeHeroStartupCache(directory: dir).readAsync('barrier'),
      HomeHeroStartupCache.session(directory: dir).readAsync('barrier'),
      HomeHeroPrewarmStore(directory: dir).readAsync('barrier'),
    ]),
  );
}

class _PrewarmTestState extends AppState {
  _PrewarmTestState(
    Directory dir,
    this.metadata,
    this.dependencies, {
    _PrewarmLog? log,
  }) : super(
         log: log,
         paths: AppPaths.resolve(
           overrides: {
             'config': dir.path,
             'data': dir.path,
             'cache': dir.path,
             'state': dir.path,
           },
         ),
         tmdbAccount: fixtureTmdbAccount(dir),
         tmdbHomeRecommendations: FixtureTmdbHomeProvider(dependencies),
       );

  final TmdbService metadata;
  final DetailRecommendationDependencies dependencies;
  List<PlaybackHistory> rows = const [];
  int historyReads = 0;

  @override
  String get activeSourceKey => 'prewarm-src';
  @override
  TmdbService get tmdbService => metadata;
  @override
  TmdbConfig get tmdbConfig => metadata.config;
  @override
  TmdbConfig get tmdbUserConfig => metadata.config;
  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      dependencies;
  @override
  bool get externalMetaEnabled => false;
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) {
    historyReads++;
    return rows;
  }

  @override
  Future<TmdbItem?> historyTmdbItem(
    PlaybackHistory row, {
    bool Function()? isCurrent,
  }) async => null;
  @override
  Future<Vod?> historyVod(PlaybackHistory row) async => null;
}

String _expectedScope(AppState state) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          state.activeSourceKey,
          state.metaPipeline.toJson(),
          state.externalMetaEnabled,
          state.metaOverrides.toJson(),
          state.liveSiteKeywords,
          state.tmdbConfig.enabled,
          state.tmdbConfig.imageBase,
          state.tmdbConfig.backdropBase,
          state.tmdbConfig.enabledSites,
          state.tmdbConfig.disabledSites,
          state.tmdbConfig.allowedSites,
        ]),
      ),
    )
    .toString();

String _bindingKey(String itemKey, {int? tmdbId, String? mediaType}) => sha256
    .convert(utf8.encode(jsonEncode([itemKey, tmdbId, mediaType])))
    .toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List hdBackdrop;
  late Uint8List posterPng;

  setUpAll(() async {
    hdBackdrop = await _png(1280, 720);
    posterPng = await _png(200, 300);
  });

  group('HomeHeroPrewarmStore 磁盘预热包', () {
    test('完整保存与跨实例异步恢复 12 条预热推荐及其海报、简介、标签与来源身份', () async {
      final dir = Directory.systemTemp.createTempSync('hero-prewarm-store-');
      addTearDown(() => dir.deleteSync(recursive: true));
      var now = DateTime(2026, 5, 1, 12, 0);
      final store = HomeHeroPrewarmStore(directory: dir, clock: () => now);

      final entries = [
        for (var i = 0; i < 12; i++)
          PrewarmedHomeHeroEntry(
            key: 'tv:${100 + i}',
            bindingKey: 'bind-$i',
            kind: HomeItemKind.recommend,
            origin: i.isEven
                ? HomeRecommendationOrigin.recommendAi
                : HomeRecommendationOrigin.recommendTmdb,
            title: '预热剧集$i',
            subtitle: '2026 · 8.${i % 9}',
            overview: '这是预热好的剧情简介 $i',
            tags: const ['悬疑', '剧情'],
            reason: i.isEven ? '个性推荐 · AI' : '我的推荐 · TMDB',
            backdropUrl: 'https://public.invalid/backdrop-$i.png',
            posterUrl: 'https://public.invalid/poster-$i.png',
            tmdbId: 100 + i,
            mediaType: 'tv',
            rating: 8.5,
            originCountry: 'CN',
            genreIds: const [9648, 18],
            recommendationSource: 'tmdb',
          ),
      ];
      await store.save(
        'scope-1',
        entries,
        postersByUrl: {'https://public.invalid/poster-0.png': posterPng},
      );

      final reloaded = HomeHeroPrewarmStore(directory: dir, clock: () => now);
      final restored = await reloaded.readAsync('scope-1');
      expect(restored, hasLength(12));
      expect(restored.first.title, '预热剧集0');
      expect(restored.first.overview, '这是预热好的剧情简介 0');
      expect(restored.first.tags, ['悬疑', '剧情']);
      expect(restored.first.origin, HomeRecommendationOrigin.recommendAi);
      expect(restored.first.posterFile, isNotNull);
      expect(
        File(reloaded.posterPathFor(restored.first.posterFile!)).existsSync(),
        isTrue,
      );
      final coldItem = restored.first.toColdStartItem(
        localBackdropUri: 'file:///tmp/b0.png',
        localPosterUri: Uri.file(
          reloaded.posterPathFor(restored.first.posterFile!),
        ).toString(),
      );
      expect(coldItem.entry?.item.tmdbId, 100);
      expect(coldItem.entry?.item.originCountry, 'CN');
      expect(coldItem.poster, startsWith('file://'));

      // 不同 scope 或过期后不会误恢复。
      expect(await reloaded.readAsync('scope-other'), isEmpty);
      final expired = HomeHeroPrewarmStore(
        directory: dir,
        clock: () => now.add(const Duration(days: 8)),
      );
      expect(await expired.readAsync('scope-1'), isEmpty);
    });

    test('发布下次启动缓存时保留活动图片，释放保留后清理旧图片', () async {
      final dir = Directory.systemTemp.createTempSync('hero-retention-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cache = HomeHeroStartupCache.session(directory: dir);
      final store = HomeHeroPrewarmStore(directory: dir);
      HomeHeroStartupCandidate image(String key) => HomeHeroStartupCandidate(
        key: key,
        sourceUrl: 'https://public.invalid/$key.png',
        title: key,
        bytes: hdBackdrop,
      );
      PrewarmedHomeHeroEntry entry(String key, {String? posterUrl}) =>
          PrewarmedHomeHeroEntry(
            key: key,
            bindingKey: key,
            kind: HomeItemKind.recommend,
            title: key,
            backdropUrl: 'https://public.invalid/$key.png',
            posterUrl: posterUrl,
          );
      await cache.save('scope', [image('active')]);
      final activeImage = File(
        (await cache.readAsync('scope')).single.filePath,
      );
      await store.save(
        'scope',
        [
          entry(
            'active',
            posterUrl: 'https://public.invalid/active-poster.png',
          ),
        ],
        postersByUrl: {'https://public.invalid/active-poster.png': posterPng},
      );
      final activePosterName = (await store.readAsync('scope'))
          .single
          .posterFile!;
      final activePoster = File(store.posterPathFor(activePosterName));
      await cache.save(
        'scope',
        [image('next')],
        retainedImagePaths: [activeImage.path],
      );
      await store.save(
        'scope',
        [entry('next')],
        retainedPosterFiles: [activePosterName],
      );
      expect((await cache.readAsync('scope')).map((image) => image.key), [
        'next',
      ]);
      expect((await store.readAsync('scope')).map((item) => item.key), [
        'next',
      ]);
      expect(activeImage.existsSync(), isTrue);
      expect(activePoster.existsSync(), isTrue);
      await cache.save('scope', [image('next')]);
      await store.save('scope', [entry('next')]);
      expect(activeImage.existsSync(), isFalse);
      expect(activePoster.existsSync(), isFalse);
    });

    test('拒绝包含敏感鉴权参数的 URL，更新时自动清理孤儿海报文件', () async {
      final dir = Directory.systemTemp.createTempSync('hero-prewarm-clean-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = HomeHeroPrewarmStore(directory: dir);
      await store.save(
        'scope-1',
        const [
          PrewarmedHomeHeroEntry(
            key: 'secret',
            bindingKey: 'b-secret',
            kind: HomeItemKind.recommend,
            title: '含令牌',
            backdropUrl: 'https://public.invalid/bg.png?token=abc',
          ),
          PrewarmedHomeHeroEntry(
            key: 'ok',
            bindingKey: 'b-ok',
            kind: HomeItemKind.recommend,
            title: '安全项',
            backdropUrl: 'https://public.invalid/bg.png',
            posterUrl: 'https://public.invalid/p1.png',
          ),
        ],
        postersByUrl: {'https://public.invalid/p1.png': posterPng},
      );
      final first = await store.readAsync('scope-1');
      expect(first.map((e) => e.key), ['ok']);
      final oldPoster = File(store.posterPathFor(first.single.posterFile!));
      expect(oldPoster.existsSync(), isTrue);

      // 覆盖为不带海报的新预热包后，旧海报文件被自动清理。
      await store.save('scope-1', const [
        PrewarmedHomeHeroEntry(
          key: 'ok2',
          bindingKey: 'b-ok2',
          kind: HomeItemKind.recommend,
          title: '新安全项',
          backdropUrl: 'https://public.invalid/bg2.png',
        ),
      ]);
      expect(oldPoster.existsSync(), isFalse);
    });
  });

  group('HomeHeroSession 冷启动全量预热恢复与 AI 来源加权', () {
    testWidgets('冷启动无需等待网络推荐即可立即恢复预热好的全部推荐位（含 >3 条）并过滤屏蔽/已看项', (tester) async {
      final dir = Directory.systemTemp.createTempSync('hero-cold-prewarm-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final metadata = TmdbService(
        config: () => const TmdbConfig(enabled: false),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(metadata.close);
      final deps = DetailRecommendationDependencies(
        feedback: RecommendationFeedbackStore(),
        loaders: const {},
      );
      final state = _PrewarmTestState(dir, metadata, deps);
      addTearDown(state.dispose);

      // 预写入上一次运行在后台预热好的 8 条大推荐（1 条续播 + 7 条异步推荐）与本地高清宽图。
      const liveResume = PlaybackHistory(
        id: 1,
        sourceKey: 'prewarm-src',
        siteKey: 'site',
        vodId: 'v-resume',
        vodName: '在追剧集',
        flag: 'line',
        episodeName: '第6集',
        episodeId: 'ep6',
        positionMs: 360000,
        durationMs: 2400000,
        updatedAt: 5000,
        tmdbId: 500,
        mediaType: 'tv',
      );
      state.rows = const [liveResume];
      final scope = _expectedScope(state);
      final resumeKey = homeHistoryKey(liveResume);
      final resumeBinding = _bindingKey(
        resumeKey,
        tmdbId: 500,
        mediaType: 'tv',
      );

      final sessionCache = HomeHeroStartupCache.session(directory: dir);
      final prewarmStore = HomeHeroPrewarmStore(directory: dir);
      final startupCandidates = <HomeHeroStartupCandidate>[
        HomeHeroStartupCandidate(
          key: resumeBinding,
          sourceUrl: 'https://public.invalid/resume.png',
          title: '在追剧集',
          subtitle: '2026 · 8.9',
          overview: '预热好的续播简介',
          tags: const ['悬疑'],
          bytes: hdBackdrop,
        ),
        for (var i = 1; i <= 7; i++)
          HomeHeroStartupCandidate(
            key: _bindingKey('tv:${800 + i}'),
            sourceUrl: 'https://public.invalid/rec-$i.png',
            title: '冷启动推荐$i',
            subtitle: '2026 · 8.$i',
            overview: '冷启动简介$i',
            tags: const ['剧情', '悬疑'],
            bytes: hdBackdrop,
          ),
      ];
      final prewarmEntries = <PrewarmedHomeHeroEntry>[
        PrewarmedHomeHeroEntry(
          key: resumeKey,
          bindingKey: resumeBinding,
          kind: HomeItemKind.resume,
          origin: HomeRecommendationOrigin.resume,
          title: '在追剧集',
          subtitle: '2026 · 8.9',
          overview: '预热好的续播简介',
          tags: const ['悬疑'],
          backdropUrl: 'https://public.invalid/resume.png',
          tmdbId: 500,
          mediaType: 'tv',
        ),
        for (var i = 1; i <= 7; i++)
          PrewarmedHomeHeroEntry(
            key: 'tv:${800 + i}',
            bindingKey: _bindingKey('tv:${800 + i}'),
            kind: HomeItemKind.recommend,
            origin: HomeRecommendationOrigin.recommendAi,
            title: '冷启动推荐$i',
            subtitle: '2026 · 8.$i',
            overview: '冷启动简介$i',
            tags: const ['剧情', '悬疑'],
            reason: '个性推荐 · AI',
            backdropUrl: 'https://public.invalid/rec-$i.png',
            posterUrl: 'https://public.invalid/poster-$i.png',
            tmdbId: 800 + i,
            mediaType: 'tv',
            rating: 8.5,
            recommendationSource: 'tmdb',
          ),
      ];
      await tester.runAsync(() async {
        await sessionCache.save(scope, startupCandidates);
        await prewarmStore.save(
          scope,
          prewarmEntries,
          postersByUrl: {'https://public.invalid/poster-1.png': posterPng},
        );
      });

      // 屏蔽第 2 条，标记第 3 条为已看：冷启动恢复必须立即过滤它们。
      deps.feedback.block('冷启动推荐2');
      deps.watched.setWatched(
        const RecommendationWork(
          title: '冷启动推荐3',
          mediaType: TmdbMediaType.tv,
          tmdbId: 803,
        ),
        true,
      );

      final session = HomeHeroSession(state);
      addTearDown(session.dispose);
      session.attachImageLoader(
        (_, _) => Completer<HomeHeroArtEvidence?>().future,
      );
      session.attach();

      final sizes = <int>[];
      final leads = <String>[];
      final hints = <String>[];
      void observe() {
        final hint = session.startupDecodeHint;
        if (hint != null) {
          expect(session.startupDecodeBytes, isNotEmpty);
        } else {
          expect(session.startupDecodeBytes, isNull);
        }
        if (hint != null) hints.add(hint);
        final items = session.project(headerRules: const []).heroItems;
        if (items.isEmpty || sizes.lastOrNull == items.length) return;
        sizes.add(items.length);
        leads.add(items.first.key);
      }

      session.addListener(observe);
      await tester.runAsync(() async {
        session.project(headerRules: const []);
        await sessionCache.readAsync('barrier');
        await prewarmStore.readAsync('barrier');
        await HomeHeroStartupCache(directory: dir).readAsync('barrier');
      });
      session.removeListener(observe);
      expect(sizes, [1, 6], reason: '首个已校验的在追条目不等整批完成');
      expect(leads, [resumeKey, resumeKey]);
      final restored = session.project(headerRules: const []);
      // 1 条续播 + 5 条未被屏蔽/未看的 AI 推荐 = 6 条直接本地秒开（突破旧版 3 条上限）！
      expect(restored.heroItems, hasLength(6));
      expect(restored.heroItems.first.title, '在追剧集');
      expect(restored.heroItems.first.history?.positionMs, 360000);
      expect(restored.heroItems.first.backdrop, startsWith('file://'));
      expect(hints, [
        restored.heroItems.first.backdrop,
      ], reason: '只在首条校验通知内允许提前解码匹配的在追图');
      expect(session.startupDecodeHint, isNull);
      expect(session.startupDecodeBytes, isNull);
      expect(restored.heroItems[1].title, '冷启动推荐1');
      expect(restored.heroItems[1].overview, '冷启动简介1');
      expect(restored.heroItems[1].tags, ['剧情', '悬疑']);
      expect(restored.heroItems[1].backdrop, startsWith('file://'));
      expect(restored.heroItems[1].poster, startsWith('file://'));
      expect(restored.heroItems[1].entry?.item.tmdbId, 801);
      expect(
        session.heroOriginFor(restored.heroItems[1].key),
        HomeRecommendationOrigin.recommendAi,
      );
      expect(
        restored.heroItems.map((i) => i.title),
        isNot(anyElement(anyOf('冷启动推荐2', '冷启动推荐3'))),
      );
      state.rows = const [
        PlaybackHistory(
          id: 1,
          sourceKey: 'prewarm-src',
          siteKey: 'site',
          vodId: 'v-resume',
          vodName: '在追剧集',
          flag: 'line',
          episodeName: '第6集',
          episodeId: 'ep6',
          positionMs: 360000,
          durationMs: 2400000,
          updatedAt: 5000,
          tmdbId: 501,
          mediaType: 'tv',
        ),
      ];
      final rebound = session.project(headerRules: const []);
      expect(
        rebound.heroItems.where((item) => item.history?.vodId == 'v-resume'),
        isEmpty,
        reason: '真实身份改绑时不能继续使用上一作品的预热宽图',
      );
      session.detach();
    });

    testWidgets('已解码背景切换只更新背景层，不重建首页与历史投影', (tester) async {
      final dir = Directory.systemTemp.createTempSync('hero-shell-rebuild-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final metadata = TmdbService(
        config: () => const TmdbConfig(enabled: false),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(metadata.close);
      final deps = DetailRecommendationDependencies(
        feedback: RecommendationFeedbackStore(),
        loaders: const {},
      );
      final state = _PrewarmTestState(dir, metadata, deps);
      addTearDown(state.dispose);
      await tester.runAsync(
        () => File('${dir.path}/usage-boundary-accepted').writeAsString('test'),
      );
      tester.view.physicalSize = const Size(1332, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: AppShell(state: state, startup: const StartupArguments()),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await _drainHeroCacheBarriers(tester, dir);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final first = tester.widget<HomePage>(find.byType(HomePage));
      first.onHeroBackdropChanged!(
        const ColoredBox(key: ValueKey('decoded-hero-1'), color: Colors.blue),
      );
      await tester.pump();
      final withArt = tester.widget<HomePage>(find.byType(HomePage));
      final readsBefore = state.historyReads;
      withArt.onHeroBackdropChanged!(
        const ColoredBox(key: ValueKey('decoded-hero-2'), color: Colors.red),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('decoded-hero-2')), findsOneWidget);
      expect(
        tester.widget<HomePage>(find.byType(HomePage)),
        same(withArt),
        reason: '仅轮播背景变化不能重建整壳与首页',
      );
      expect(state.historyReads, readsBefore, reason: '单纯背景切换不应重新查询历史');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('AI 推荐进入大推荐候选池，且用户从 AI 推荐播放后获得更高排序加权', (tester) async {
      final dir = Directory.systemTemp.createTempSync('hero-ai-weight-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final metadata = TmdbService(
        config: () => const TmdbConfig(apiKey: 'fixture'),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(metadata.close);
      final deps = DetailRecommendationDependencies(
        feedback: RecommendationFeedbackStore(),
        loaders: {
          RecommendationRow.tmdb: (_) async => const RecommendationPage(
            items: [
              RecommendationEntry(
                item: TmdbItem(
                  tmdbId: 901,
                  mediaType: TmdbMediaType.tv,
                  title: 'TMDB普通剧',
                  backdropUrl: 'https://public.invalid/tmdb901.png',
                ),
                source: RecommendationSource.tmdb,
                reason: '个性推荐 · TMDB',
              ),
            ],
          ),
        },
      );
      final state = _PrewarmTestState(dir, metadata, deps);
      addTearDown(state.dispose);
      // 模拟用户从个性推荐 · AI 点击进详情并播放了 2 部剧。
      state.recordHomeRecommendationPlay(
        origin: HomeRecommendationOrigin.recommendAi,
        title: 'AI播放历史1',
        tmdbId: 991,
        mediaType: 'tv',
      );
      state.recordHomeRecommendationPlay(
        origin: HomeRecommendationOrigin.recommendAi,
        title: 'AI播放历史2',
        tmdbId: 992,
        mediaType: 'tv',
      );

      final session = HomeHeroSession(state);
      addTearDown(session.dispose);
      session.attachImageLoader(
        (_, _) async => const HomeHeroArtEvidence(width: 1920, height: 1080),
      );
      session.attach();
      session.updateAiRecommendations(const [
        ai_rec.RecommendationCard(
          title: 'AI精选悬疑剧',
          year: 2026,
          mediaType: ai_rec.RecommendationMediaType.tv,
          reason: '符合你常看的悬疑口味',
          tmdbId: 902,
          posterUrl: 'https://public.invalid/ai902.png',
          rating: 8.4,
          enriched: true,
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: session,
            builder: (_, _) {
              final p = session.project(headerRules: const []);
              return Text(p.candidates.map((e) => e.title).join('|'));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final projection = session.project(headerRules: const []);
      expect(projection.candidates.first.title, 'AI精选悬疑剧');
      expect(
        session.heroOriginFor(projection.candidates.first.key),
        HomeRecommendationOrigin.recommendAi,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      session.detach();
    });

    testWidgets('预热发布不替换正在轮播的作品，也不删除本轮仍需解码的图片', (tester) async {
      final dir = Directory.systemTemp.createTempSync('hero-prewarm-stable-');
      Future<void> finishImagePreloads() async {
        final deadline = Stopwatch()..start();
        while (PaintingBinding.instance.imageCache.pendingImageCount > 0 &&
            deadline.elapsed < const Duration(seconds: 10)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          tester.binding.scheduleFrame();
          await tester.pump();
        }
        expect(
          PaintingBinding.instance.imageCache.pendingImageCount,
          0,
          reason: '必须先完成 FileImage 解码，不能清空仍在读取文件的 preload',
        );
        tester.binding.scheduleFrame();
        await tester.pump();
      }

      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        try {
          if (dir.existsSync()) {
            dir.deleteSync(recursive: true);
          }
        } on FileSystemException catch (error) {
          // Windows 下 Flutter/Skia 文件解码器可能暂时持有句柄（ERROR_SHARING_VIOLATION=32），
          // 同 home_hero_startup_layout_test.dart:100，临时目录留待系统清理。
          final locked = Platform.isWindows && error.osError?.errorCode == 32;
          if (!locked) rethrow;
        }
      });
      final metadata = TmdbService(
        config: () => const TmdbConfig(apiKey: 'fixture'),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(metadata.close);
      final events = (await tester.runAsync(
        () async => (
          restored: Completer<void>(),
          published: Completer<void>(),
          recommendations: Completer<RecommendationPage>(),
        ),
      ))!;
      final log = _PrewarmLog()
        ..onInfo = (message) {
          if (message.startsWith('event=cache_restore ') &&
              !events.restored.isCompleted) {
            events.restored.complete();
          }
          if (message.startsWith('event=prewarm_bundle_save ') &&
              !events.published.isCompleted) {
            events.published.complete();
          }
        };
      final deps = DetailRecommendationDependencies(
        feedback: RecommendationFeedbackStore(),
        loaders: {RecommendationRow.tmdb: (_) => events.recommendations.future},
      );
      final state = _PrewarmTestState(dir, metadata, deps, log: log);
      addTearDown(state.dispose);
      final scope = _expectedScope(state);
      final keys = [for (var i = 1; i <= 12; i++) 'tv:${1000 + i}'];
      await tester.runAsync(() async {
        await HomeHeroStartupCache.session(directory: dir).save(scope, [
          for (var i = 1; i <= 12; i++)
            HomeHeroStartupCandidate(
              key: _bindingKey('tv:${1000 + i}'),
              sourceUrl: 'https://public.invalid/prewarm-$i.png',
              title: '本轮预热剧$i',
              bytes: hdBackdrop,
            ),
        ]);
        await HomeHeroPrewarmStore(directory: dir).save(
          scope,
          [
            for (var i = 1; i <= 12; i++)
              PrewarmedHomeHeroEntry(
                key: 'tv:${1000 + i}',
                bindingKey: _bindingKey('tv:${1000 + i}'),
                kind: HomeItemKind.recommend,
                origin: HomeRecommendationOrigin.recommendTmdb,
                title: '本轮预热剧$i',
                overview: '本轮简介$i',
                tags: const ['悬疑'],
                backdropUrl: 'https://public.invalid/prewarm-$i.png',
                posterUrl: 'https://public.invalid/poster-$i.png',
                tmdbId: 1000 + i,
                mediaType: 'tv',
                recommendationSource: 'tmdb',
              ),
          ],
          postersByUrl: {'https://public.invalid/poster-1.png': posterPng},
        );
      });
      final session = HomeHeroSession(state);
      addTearDown(session.dispose);
      session.attachImageLoader(
        (_, _) async => const HomeHeroArtEvidence(width: 1280, height: 720),
      );
      session.attach();
      final coldSizes = <int>[];
      void recordColdSize() {
        expect(session.startupDecodeHint, isNull, reason: '未通过显示过滤的推荐不抢先解码');
        final items = session.project(headerRules: const []).heroItems;
        if (items.isNotEmpty && coldSizes.lastOrNull != items.length) {
          coldSizes.add(items.length);
        }
      }

      session.addListener(recordColdSize);
      await tester.runAsync(() async {
        session.project(headerRules: const []);
        await events.restored.future.timeout(const Duration(seconds: 5));
      });
      session.removeListener(recordColdSize);
      expect(coldSizes, [1, 12], reason: '没有续播时也要先给首张，再交付完整轮播');
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Widget home() => MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: session,
            builder: (_, _) {
              final p = session.project(headerRules: const []);
              if (p.heroItems.isEmpty) return const SizedBox.shrink();
              return HomeHero(
                items: p.heroItems,
                height: 600,
                paintImage: false,
                initialIndex: session.heroIndex.value,
                onIndexChanged: (index) => session.heroIndex.value = index,
                onPrimary: (_) {},
                onSecondary: (_) {},
              );
            },
          ),
        ),
      );
      await tester.pumpWidget(home());
      final activeBefore = tester.widget<HomeHero>(find.byType(HomeHero)).items;
      expect(activeBefore.map((item) => item.key), keys);
      await tester.pump(homeHeroInterval);
      await tester.pump(const Duration(milliseconds: 650));
      await tester.pump(homeHeroInterval);
      await tester.pump(const Duration(milliseconds: 650));
      expect(session.heroIndex.value, 2);
      expect(find.text('本轮预热剧3'), findsOneWidget);

      final handles = <ImageStreamCompleterHandle>[];
      addTearDown(() {
        for (final handle in handles) {
          handle.dispose();
        }
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
      });
      await tester.runAsync(() async {
        for (var i = 1; i <= 12; i++) {
          final codec = await ui.instantiateImageCodec(hdBackdrop);
          final image = (await codec.getNextFrame()).image;
          codec.dispose();
          final stream = OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image)),
          );
          handles.add(stream.keepAlive());
          PaintingBinding.instance.imageCache.putIfAbsent(
            NetworkImage('https://public.invalid/next-$i.png'),
            () => stream,
          );
        }
        events.recommendations.complete(
          RecommendationPage(
            items: [
              for (var i = 1; i <= 12; i++)
                RecommendationEntry(
                  item: TmdbItem(
                    tmdbId: 2000 + i,
                    mediaType: TmdbMediaType.tv,
                    title: '下次启动新推荐$i',
                    backdropUrl: 'https://public.invalid/next-$i.png',
                  ),
                  source: RecommendationSource.tmdb,
                ),
            ],
          ),
        );
      });
      // 分离真实 IO/图片编码与 FakeAsync 帧调度，避免在 runAsync 内调用 pump 导致 CI 死锁。
      final publishDeadline = Stopwatch()..start();
      while (!events.published.isCompleted &&
          publishDeadline.elapsed < const Duration(seconds: 15)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        tester.binding.scheduleFrame();
        await tester.pump();
      }
      expect(events.published.isCompleted, isTrue, reason: '真实预热写入完成事件必须到达');
      await tester.pumpWidget(home());
      final activeAfter = tester.widget<HomeHero>(find.byType(HomeHero)).items;
      expect(activeAfter.map((item) => item.key), keys);
      expect(session.heroIndex.value, 2);
      expect(find.text('本轮预热剧3'), findsOneWidget);
      expect(
        activeAfter.map((item) => item.backdrop),
        activeBefore.map((item) => item.backdrop),
      );
      final nextBundle = await _awaitCacheWithPump(
        tester,
        () => HomeHeroPrewarmStore(directory: dir).readAsync(scope),
      );
      expect(nextBundle, hasLength(12));
      expect(nextBundle.first.title, '下次启动新推荐1');
      for (final item in activeAfter) {
        final file = File.fromUri(Uri.parse(item.backdrop!));
        expect(
          file.existsSync(),
          isTrue,
          reason: '${item.title} 必须保留可用本地图，不能退回网络',
        );
      }
      final poster = File.fromUri(Uri.parse(activeBefore.first.poster!));
      expect(poster.existsSync(), isTrue, reason: '本轮海报也不能被下次预热清理');
      await finishImagePreloads();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.runAsync(() async {
        final file = File.fromUri(Uri.parse(activeAfter[2].backdrop!));
        final codec = await ui.instantiateImageCodec(await file.readAsBytes());
        final image = (await codec.getNextFrame()).image;
        expect(image.width, 1280);
        image.dispose();
        codec.dispose();
      });
      await tester.pump(homeHeroInterval);
      await tester.pump(const Duration(milliseconds: 650));
      expect(session.heroIndex.value, 3);
      expect(find.text('本轮预热剧4'), findsOneWidget);
      session.invalidateMetadata();
      await tester.pump();
      expect(
        tester
            .widget<HomeHero>(find.byType(HomeHero))
            .items
            .map((item) => item.key),
        keys,
      );
      expect(session.heroIndex.value, 3);
      deps.feedback.block('本轮预热剧4');
      await tester.pump();
      expect(
        session
            .project(headerRules: const [])
            .heroItems
            .map((item) => item.key),
        isNot(contains('tv:1004')),
      );
      await finishImagePreloads();
      await tester.pumpWidget(const SizedBox.shrink());
      session.detach();
      expect(
        PaintingBinding.instance.imageCache.pendingImageCount,
        0,
        reason: '清缓存前必须先完成 FileImage 预加载，避免 Windows 文件句柄遗留',
      );
      // Windows Flutter 的 ImageCache/FileImage 可能仍保有解码图对应的文件句柄。
      // 在删除临时缓存根之前显式清空先前预热与原始压缩字节验证所用的真实 cache。
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await _drainHeroCacheBarriers(tester, dir);
      await tester.runAsync(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
      });
    });

    testWidgets('FakeAsync 内发起的缓存写入不会令后台屏障等待死锁', (tester) async {
      final dir = Directory.systemTemp.createTempSync('hero-prewarm-barrier-');
      addTearDown(() {
        try {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        } on FileSystemException catch (error) {
          final locked = Platform.isWindows && error.osError?.errorCode == 32;
          if (!locked) rethrow;
        }
      });
      final cache = HomeHeroStartupCache(directory: dir);
      unawaited(
        cache.save('fake-async-scope', [
          HomeHeroStartupCandidate(
            key: _bindingKey('tv:9901'),
            sourceUrl: 'https://public.invalid/barrier-test.png',
            title: '屏障回归测试',
            bytes: hdBackdrop,
          ),
        ]),
      );
      await _drainHeroCacheBarriers(tester, dir);
      final saved = await _awaitCacheWithPump(
        tester,
        () => cache.readAsync('fake-async-scope'),
      );
      expect(saved, hasLength(1));
    });
  });
}
