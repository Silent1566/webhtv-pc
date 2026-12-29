import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/home_hero_art.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/core/startup_probe.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_route.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/home_hero_startup_cache.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_cache.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/state/home_hero_session.dart';

import 'support/detail_test_seams.dart';

class _SessionLog extends MemoryOnlyLogService {
  void Function(String)? onInfo;
  @override
  void info(String message, {String? scope}) {
    super.info(message, scope: scope);
    onInfo?.call(message);
  }
}

class _CountingCache extends TmdbCache {
  _CountingCache(String path, DateTime Function() now)
    : super(cacheDir: path, clock: now);
  int lookups = 0;

  @override
  TmdbCacheHit? readFirstFresh(
    String type,
    List<String> keys,
    Duration Function(Map<String, Object?> payload)? ttlOf,
    Duration fallbackTtl,
  ) {
    if (type == TmdbCacheType.detail) lookups++;
    return super.readFirstFresh(type, keys, ttlOf, fallbackTtl);
  }
}

class _State extends AppState {
  _State(Directory dir, this.metadata)
    : super(
        paths: AppPaths.resolve(
          overrides: {
            'config': dir.path,
            'data': dir.path,
            'cache': dir.path,
            'state': dir.path,
          },
        ),
        log: _SessionLog(),
      );
  final TmdbService metadata;
  void Function(StartupTask, bool)? onMeasure;
  @override
  T measureStartup<T>(StartupTask task, T Function() action) {
    onMeasure?.call(task, true);
    try {
      return super.measureStartup(task, action);
    } finally {
      onMeasure?.call(task, false);
    }
  }

  AppDatabase? db;
  @override
  AppDatabase? get database => db;
  Future<List<SearchSuggestItem>> Function(HotRankCategory)? loadHot;
  @override
  Future<List<SearchSuggestItem>> homeHotRank(HotRankCategory category) =>
      loadHot?.call(category) ?? super.homeHotRank(category);
  bool maximal = false;
  bool richRecommendations = false;
  TmdbConfig? effectiveImageConfig;
  TmdbConfig? storedImageConfig;
  int historyVodReads = 0;
  int followingVodReads = 0;
  Future<TmdbItem?> Function(PlaybackHistory, bool Function()?)? historyMatcher;
  List<Following> trackedShows = const [];
  @override
  List<Following> get followings => trackedShows;
  late final dependencies = DetailRecommendationDependencies(
    loaders: {
      RecommendationRow.tmdb: (_) async => RecommendationPage(
        items: [
          if (maximal)
            for (var n = 20; n < 40; n++)
              RecommendationEntry(
                item: TmdbItem(
                  tmdbId: richRecommendations ? n + 1 : 0,
                  mediaType: TmdbMediaType.movie,
                  title: 'work$n',
                  backdropUrl: 'https://fixture.invalid/backdrop$n.png',
                ),
                source: RecommendationSource.tmdb,
              ),
        ],
      ),
    },
    feedback: RecommendationFeedbackStore(),
  );
  @override
  Future<List<SearchSuggestItem>> searchHotRank(
    HotRankCategory category,
  ) async => [
    if (maximal && !richRecommendations)
      for (var i = 0; i < 30; i++)
        SearchSuggestItem(
          title: 'hot${category.index}-$i',
          cover:
              'https://fixture.invalid/backdrop${40 + category.index * 30 + i}.png',
        ),
  ];
  String source = 'a';
  List<PlaybackHistory> rows = [row(0), row(1)];
  @override
  String get activeSourceKey => source;
  @override
  TmdbService get tmdbService => metadata;

  /// 首页 TMDB 推荐现在由账户/个人推荐状态供数。
  /// 这里给出与旧 loader 同一批候选，保持候选规模不变。
  late final TmdbHomeRecommendationProvider homeRecommendations =
      _HomeRecommendations(maximal ? 20 : 0, richRecommendations);
  @override
  TmdbHomeRecommendationProvider get tmdbHomeRecommendations =>
      homeRecommendations;

  @override
  TmdbConfig get tmdbConfig =>
      effectiveImageConfig ??
      (maximal
          ? const TmdbConfig(apiKey: 'fixture-home-key')
          : metadata.config);
  @override
  TmdbConfig get tmdbUserConfig => storedImageConfig ?? tmdbConfig;
  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      dependencies;
  @override
  bool get externalMetaEnabled => false;
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) =>
      rows;
  @override
  Future<TmdbItem?> historyTmdbItem(
    PlaybackHistory row, {
    bool Function()? isCurrent,
  }) async => historyMatcher?.call(row, isCurrent);
  @override
  Future<Vod?> historyVod(PlaybackHistory row) async {
    historyVodReads++;
    return null;
  }

  @override
  Future<Vod?> followingVod(Following item) async {
    followingVodReads++;
    return null;
  }
}

PlaybackHistory row(int n, {String? picture}) => PlaybackHistory(
  id: n + 1,
  sourceKey: 'a',
  siteKey: 'site',
  vodId: 'v$n',
  vodName: 'work$n',
  vodPic: picture ?? 'https://fixture.invalid/backdrop$n.png',
  flag: 'line',
  episodeName: 'one',
  episodeId: 'one',
  positionMs: 60000,
  durationMs: 600000,
  updatedAt: 1000 - n,
);

class _RetryImage extends Fake implements ui.Image {
  _RetryImage(this.image, this.fail);
  final ui.Image image;
  final bool Function() fail;
  @override
  int get width => image.width;
  @override
  int get height => image.height;
  @override
  bool get debugDisposed => image.debugDisposed;
  @override
  List<StackTrace>? debugGetOpenHandleStackTraces() =>
      image.debugGetOpenHandleStackTraces();
  @override
  ui.Image clone() => _RetryImage(image.clone(), fail);
  @override
  bool isCloneOf(ui.Image other) =>
      image.isCloneOf(other is _RetryImage ? other.image : other);
  @override
  Future<ByteData?> toByteData({
    ui.ImageByteFormat format = ui.ImageByteFormat.rawRgba,
  }) {
    debugPrint('HOME_PARTIAL native_export failing=${fail()}');
    if (fail()) throw StateError('controlled partial Home export failure');
    return image.toByteData(format: format);
  }
  @override
  void dispose() => image.dispose();
}

class _ReadFile implements File {
  _ReadFile(this.file, this.opened);
  final File file;
  final void Function() opened;
  @override
  String get path => file.path;
  @override
  bool existsSync() => file.existsSync();
  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    final body = file.readAsStringSync(encoding: encoding);
    opened();
    return body;
  }

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    opened();
    return file.openSync(mode: mode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RankRow extends PlaybackHistory {
  _RankRow(int n, this.onRead)
    : super(
        id: n,
        sourceKey: 'a',
        siteKey: 'site',
        vodId: 'v$n',
        vodName: 'work$n',
        flag: 'line',
        episodeName: 'S01E01',
        episodeId: 'one',
        positionMs: 60000,
        durationMs: 600000,
        updatedAt: 1000,
        mediaType: 'tv',
        tmdbId: n,
      );

  final VoidCallback onRead;

  @override
  int get updatedAt {
    onRead();
    return super.updatedAt;
  }
}

class _CountHistoryFilters extends ListBase<PlaybackHistory> {
  _CountHistoryFilters(this.source);
  final List<PlaybackHistory> source;
  int passes = 0;
  @override
  int get length => source.length;
  @override
  set length(int value) => throw UnsupportedError('fixed');
  @override
  PlaybackHistory operator [](int index) => source[index];
  @override
  void operator []=(int index, PlaybackHistory value) =>
      throw UnsupportedError('fixed');
  @override
  Iterable<PlaybackHistory> where(bool Function(PlaybackHistory) test) {
    passes++;
    return source.where(test);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _State state;
  late TmdbService metadata;
  late HomeHeroSession session;
  final checks = <String>[];
  final pending = <String, Completer<HomeHeroArtEvidence?>>{};
  const hd = HomeHeroArtEvidence(width: 1920, height: 1080);
  setUp(() {
    dir = Directory.systemTemp.createTempSync('hero-performance-');
    metadata = TmdbService(
      config: () => TmdbConfig(
        enabled: state.richRecommendations,
        apiKey: 'fixture',
        imageBase: 'https://fixture.invalid',
        backdropBase: 'https://fixture.invalid',
      ),
      client: MockClient((request) async {
        final id = int.tryParse(request.url.pathSegments.last) ?? 0;
        return http.Response(
          jsonEncode({
            'id': id,
            'title': 'scraped${id - 1}',
            'backdrop_path': '/backdrop${id - 1}.png',
            'overview': 'resolved overview',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    state = _State(dir, metadata);
    session = HomeHeroSession(state);
    checks.clear();
    pending.clear();
    session.attachImageLoader((provider, _) {
      final url = (provider as NetworkImage).url;
      checks.add(url);
      return pending[url]?.future ?? Future.value(null);
    });
    session.attach();
  });
  tearDown(() async {
    session.dispose();
    state.dispose();
    metadata.close();
    await dir.delete(recursive: true);
  });

  int events(String name) => state.log.entries
      .where((entry) => entry.message.contains('event=$name '))
      .length;
  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: session,
        builder: (_, _) {
          final projection = session.project(headerRules: const []);
          return Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              projection.heroItems.map((item) => item.title).join('|'),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  test('homeRank measures all three phases on rebuild and cache hit', () {
    final events = <String>[];
    state.onMeasure = (task, entering) {
      if (task.name.startsWith('homeRank')) {
        events.add(entering ? task.name : '/${task.name}');
      }
    };
    const phases = [
      'homeRank',
      'homeRankCandidates',
      '/homeRankCandidates',
      'homeRankProfile',
      '/homeRankProfile',
      'homeRankSelect',
      '/homeRankSelect',
      '/homeRank',
    ];
    final first = session.project(headerRules: const []);
    final profile = session.currentPreferenceProfile;
    final hit = session.project(headerRules: const []);
    expect(session.currentPreferenceProfile, same(profile));
    final next = HomeHeroSession(state);
    addTearDown(next.dispose);
    final rebuilt = next.project(headerRules: const []);
    expect(next.currentPreferenceProfile, isNot(same(profile)));
    for (final result in [first, hit, rebuilt]) {
      expect(result.candidates.map((item) => item.key), [
        'a|site|v0',
        'a|site|v1',
      ]);
      expect(result.heroItems, isEmpty);
    }
    expect(events, [...phases, ...phases, ...phases]);
  });

  test('homeRank shares one history sort per projection, never across hits', () {
    var reads = 0;
    state.rows = [for (var n = 1; n <= 16; n++) _RankRow(n, () => reads++)];
    final rankReads = <int>[];
    final micros = <int>[];
    final clock = Stopwatch();
    state.onMeasure = (task, entering) {
      if (task != StartupTask.homeRank) return;
      if (entering) {
        reads = 0;
        clock
          ..reset()
          ..start();
      } else {
        micros.add(clock.elapsedMicroseconds);
        rankReads.add(reads);
      }
    };
    final next = HomeHeroSession(state);
    addTearDown(next.dispose);
    for (final home in [session, session, next]) {
      final result = home.project(headerRules: const []);
      expect(result.candidates.first.history?.id, 16);
    }
    debugPrint('HOME_RANK cold/hit/rebuild us=$micros timeReads=$rankReads');
    // 命中仍要排序；重建只多读每个作品的时间权重，不能重新排序。
    final hit = rankReads[1];
    expect(hit, greaterThan(state.rows.length));
    expect(rankReads, [hit + 16, hit, hit + 16]);
  });

  if (const bool.fromEnvironment('WEBHTV_OFFLINE_BENCH')) {
    test('offline homeRank cold and paired rebuilds', () async {
      const repeats = 5;
      const shows = 20;
      final now = DateTime.utc(2026, 12, 28);
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final page = await _HomeRecommendations(20, true).load(
        kind: TmdbHomeRecommendationKind.personal,
      );
      final works = [
        for (var id = 1; id <= shows; id++)
          TmdbItem(tmdbId: id, mediaType: TmdbMediaType.tv, title: 'TV$id'),
        for (final entry in page.items) entry.item,
      ];

      PlaybackHistory episode(int i, [int revision = 0]) {
        final id = i ~/ 50 + 1;
        final number = 50 - i % 50;
        return PlaybackHistory(
          id: i + 1,
          sourceKey: 'a',
          siteKey: 'site',
          vodId: 'v$id',
          vodName: 'TV$id',
          flag: 'line',
          episodeId: '$number',
          episodeName: 'S01E$number',
          positionMs: 60000,
          durationMs: 600000,
          updatedAt: now.millisecondsSinceEpoch - (i + 1) * 60000 + revision,
          mediaType: 'tv',
          tmdbId: id,
        );
      }

      // 冷指新会话、新内存缓存；同一批临时详情文件只在计时前写一次。
      for (var run = 1; run <= repeats; run++) {
        final cache = _CountingCache(dir.path, () => now);
        final service = TmdbService(
          config: () => const TmdbConfig(apiKey: 'fixture'),
          cache: cache,
          client: MockClient((request) async {
            final id = int.parse(request.url.pathSegments.last);
            final preferred = id <= shows || id.isEven;
            return http.Response(
              jsonEncode({
                'id': id,
                'origin_country': [preferred ? 'JP' : 'US'],
                'genre_ids': [preferred ? 16 : 28],
                if (id <= shows)
                  'last_episode_to_air': {
                    'season_number': 1,
                    'episode_number': id == 1 ? 50 : 51,
                  },
                'overview': 'x' * 37800,
              }),
              200,
            );
          }),
        );
        addTearDown(service.close);
        if (run == 1) {
          for (final item in works) {
            await service.detail(item);
          }
          expect(service.requestCount, works.length);
        }
        final local = _State(dir, service)
          ..db = db
          ..rows = [for (var i = 0; i < 1000; i++) episode(i)];
        addTearDown(local.dispose);
        // 暂停后台加载与图片探测，保留真实 project、画像和发现池重排。
        final home = HomeHeroSession(local, clock: () => now)
          ..setPageVisible(false);
        addTearDown(home.dispose);
        home.tmdbHome.row(TmdbHomeRecommendationKind.personal).items =
            page.items;

        void measure(String mode, int sample) {
          final before = home.currentPreferenceProfile;
          final requests = service.requestCount;
          final queries = cache.lookups;
          final phases = <String>[];
          final watches = {
            for (final task in const [
              StartupTask.homeProject,
              StartupTask.homeRank,
              StartupTask.homeRankCandidates,
              StartupTask.homeRankProfile,
              StartupTask.homeRankSelect,
            ])
              task: Stopwatch(),
          };
          local.onMeasure = (task, entering) {
            final watch = watches[task];
            if (watch == null) return;
            if (entering) {
              phases.add(task.name);
              watch.start();
            } else {
              watch.stop();
              phases.add('/${task.name}');
            }
          };
          // detailFileReadCount 只计目录扫描；另计按键成功读出的文件。
          final parent = Zone.current;
          final prefix =
              '${cache.directory}${Platform.pathSeparator}detail_';
          var files = 0;
          final result = IOOverrides.runZoned(
            () => home.project(headerRules: const []),
            createFile: (path) {
              final file = parent.run(() => File(path));
              return path.startsWith(prefix)
                  ? _ReadFile(file, () => files++)
                  : file;
            },
          );
          local.onMeasure = null;
          expect(phases, [
            'homeProject',
            'homeRank',
            'homeRankCandidates',
            '/homeRankCandidates',
            'homeRankProfile',
            '/homeRankProfile',
            'homeRankSelect',
            '/homeRankSelect',
            '/homeRank',
            '/homeProject',
          ]);
          final profile = home.currentPreferenceProfile;
          expect(identical(before, profile), mode == 'hit');
          expect(profile.countryWeights['JP'], 1);
          expect(profile.genreWeights['animation'], 1);
          expect(profile.tvAffinity, 1);
          // TV1 已追平；续看领位，匹配偏好的奇数 work 优先于偶数。
          expect(result.candidates.map((item) => item.title), [
            for (var i = 2; i <= 6; i++) 'TV$i',
            for (var i = 21; i <= 33; i += 2) 'work$i',
            for (var i = 7; i <= shows; i++) 'TV$i',
            for (var i = 35; i <= 39; i += 2) 'work$i',
            for (var i = 20; i <= 38; i += 2) 'work$i',
          ]);
          final lookups = cache.lookups - queries;
          final expected = mode == 'cold' ? works.length : 0;
          expect(lookups, expected);
          expect(files, expected);
          expect(cache.detailScanCount, 0);
          expect(service.requestCount, requests);
          final times = watches.entries.map(
            (e) => '${e.key.name}Us=${e.value.elapsedMicroseconds}',
          );
          debugPrint(
            'OFFLINE_HOME_RANK mode=$mode session=$run sample=$sample '
            'clock=wall businessClock=fixed rows=${local.rows.length} '
            'works=${works.length} candidates=${result.candidates.length} '
            'files=$files lookups=$lookups scans=${cache.detailScanCount} '
            '${times.join(' ')}',
          );
        }

        measure('cold', run);
        if (run != repeats) continue;
        // 仅改变最新进度的时间戳，使画像失效，再用完全相同的输入命中。
        for (var pair = 1; pair <= repeats; pair++) {
          local.rows.first = episode(0, pair);
          measure('rebuild', pair);
          measure('hit', pair);
        }
      }
    });
  }

  test('首页按作品读详情，画像与追平过滤不扫描无关文件', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    var time = DateTime(2026, 12, 28);
    var latest = 3;
    var config = const TmdbConfig(apiKey: 'fixture');
    final cache = _CountingCache(dir.path, () => time);
    final service = TmdbService(
      config: () => config,
      cache: cache,
      client: MockClient((request) async {
        final id = int.parse(request.url.pathSegments.last);
        return http.Response(
          jsonEncode({
            'id': id,
            'name': 'TV$id',
            'origin_country': ['JP'],
            'last_episode_to_air': {
              'season_number': 1,
              'episode_number': latest,
            },
            'next_episode_to_air': {
              'season_number': 1,
              'episode_number': latest + 1,
            },
            'overview': 'x' * 37800,
          }),
          200,
        );
      }),
    );
    addTearDown(service.close);
    const size = int.fromEnvironment('HOME_PERF_FILES', defaultValue: 4);
    final works = size > 29 ? 29 : 2;
    for (var id = 1; id <= size; id++) {
      await service.detail(
        TmdbItem(tmdbId: id, mediaType: TmdbMediaType.tv, title: 'TV$id'),
      );
    }
    final local = _State(dir, service)
      ..db = db
      ..rows = [
        for (var i = 0; i < (size > 29 ? 100 : 4); i++)
          PlaybackHistory(
            id: i + 1,
            sourceKey: 'a',
            siteKey: 'site',
            vodId: 'v${i % works}',
            vodName: 'TV${i % works + 1}',
            flag: 'line',
            episodeId: '$i',
            episodeName: i % works == 0 ? 'S01E03' : 'S01E02',
            positionMs: 60000,
            durationMs: 600000,
            updatedAt: 1000 - i,
            mediaType: 'tv',
            tmdbId: i % works + 1,
          ),
      ];
    addTearDown(local.dispose);
    final home = HomeHeroSession(local);
    addTearDown(home.dispose);
    cache.lookups = 0;
    final watch = Stopwatch()..start();
    final result = home.project(headerRules: const []);
    final first = watch.elapsedMicroseconds;
    final firstLookups = cache.lookups;
    home.project(headerRules: const []);
    debugPrint(
      'HOME_PROFILE firstUs=$first nextUs=${watch.elapsedMicroseconds - first} '
      'scans=${cache.detailScanCount} files=${cache.detailFileReadCount} lookups=$firstLookups',
    );
    expect(cache.detailScanCount, 0);
    expect(cache.detailFileReadCount, 0);
    expect(firstLookups, works);
    expect(home.currentPreferenceProfile.countryWeights['JP'], 1);
    expect(result.candidates.map((i) => i.title), isNot(contains('TV1')));
    expect(result.candidates.first.title, 'TV2');
    expect(service.requestCount, size);
    expect(cache.lookups, firstLookups, reason: '连续重建不重读同一批详情');
    config = config.copyWith(language: 'en-US');
    expect(home.project(headerRules: const []).candidates.first.title, 'TV1');
    expect(home.currentPreferenceProfile.countryWeights, isEmpty);
    config = const TmdbConfig(apiKey: 'fixture');
    time = time.add(const Duration(days: 1));
    expect(home.project(headerRules: const []).candidates.first.title, 'TV2');
    expect(home.currentPreferenceProfile.countryWeights['JP'], 1);
    time = time.add(const Duration(milliseconds: 1));
    expect(home.project(headerRules: const []).candidates.first.title, 'TV1');
    expect(home.currentPreferenceProfile.countryWeights, isEmpty);
    final afterExpiry = cache.lookups;
    home.project(headerRules: const []);
    expect(cache.lookups, afterExpiry, reason: '过期和未命中也不应逐帧重复探测');
    const show = TmdbItem(tmdbId: 1, mediaType: TmdbMediaType.tv, title: 'TV1');
    await service.detail(show, includeRelated: false, refresh: true);
    expect(home.project(headerRules: const []).candidates.first.title, 'TV2');
    latest++;
    await service.detail(show, refresh: true);
    expect(home.project(headerRules: const []).candidates.first.title, 'TV1');
    latest--;
    await service.detail(show, refresh: true);
    expect(home.project(headerRules: const []).candidates.first.title, 'TV2');
    expect(cache.clear(), isTrue);
    expect(home.project(headerRules: const []).candidates.first.title, 'TV1');
    expect(home.currentPreferenceProfile.countryWeights, isEmpty);
  });

  testWidgets('热门三榜并行请求，慢榜不阻塞其他榜发起', (tester) async {
    final gate = Completer<List<SearchSuggestItem>>();
    final started = <HotRankCategory>[];
    state.loadHot = (category) {
      started.add(category);
      return gate.future;
    };
    await mount(tester);
    expect(started, unorderedEquals(HotRankCategory.values));
    gate.complete(const []);
    await tester.pumpAndSettle();
  });

  Future<void> readBarrier(WidgetTester tester) async {
    await tester.runAsync(() async {
      await HomeHeroStartupCache(directory: dir).readAsync('barrier');
      await HomeHeroStartupCache.session(directory: dir).readAsync('barrier');
    });
    await tester.pump();
  }

  String scope({bool automatic = false}) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            state.activeSourceKey,
            state.metaPipeline.toJson(),
            state.externalMetaEnabled,
            state.metaOverrides.toJson(),
            state.liveSiteKeywords,
            state.tmdbConfig.enabled,
            automatic ? tmdbAutoRoute : state.tmdbConfig.imageBase,
            automatic ? tmdbAutoRoute : state.tmdbConfig.backdropBase,
            state.tmdbConfig.enabledSites,
            state.tmdbConfig.disabledSites,
            state.tmdbConfig.allowedSites,
          ]),
        ),
      )
      .toString();
  Future<void> seed(WidgetTester tester, {bool automatic = false}) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(const ui.Color(0xff123456), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(1280, 720);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final entry = HomeHeroStartupCandidate(
        key: sha256
            .convert(utf8.encode(jsonEncode(['a|site|v0', 0, ''])))
            .toString(),
        sourceUrl: 'https://fixture.invalid/backdrop0.png',
        title: 'offline',
        bytes: Uint8List.sublistView(bytes!),
      );
      await HomeHeroStartupCache(directory: dir)
          .save(scope(automatic: automatic), [entry]);
      await HomeHeroStartupCache.session(directory: dir)
          .save(scope(automatic: automatic), [entry]);
      image.dispose();
      picture.dispose();
    });
  }

  testWidgets('partial session image save retries missing pick on next projection', (
    tester,
  ) async {
    var failFirst = true;
    final imageCache = PaintingBinding.instance.imageCache;
    final handles = <ImageStreamCompleterHandle>[];
    Future<void> prime(int n) async {
      const png = 'iVBORw0KGgoAAAANSUhEUgAABQAAAALQAQMAAAD1s08VAAAAA1BMVEUkaKt0Hkgp'
          'AAAAh0lEQVR42u3BMQEAAADCoPVPbQlPoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
          'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
          'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB4GsTfAAGc'
          '95RKAAAAAElFTkSuQmCC';
      final codec = await ui.instantiateImageCodec(base64Decode(png));
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      final key = NetworkImage('https://fixture.invalid/backdrop$n.png');
      final stream = OneFrameImageStreamCompleter(Future.value(ImageInfo(
        image: _RetryImage(image, () => n == 0 && failFirst),
      )));
      handles.add(stream.keepAlive());
      imageCache.putIfAbsent(key, () => stream);
    }

    debugPrint('HOME_PARTIAL stage=prime_start');
    await tester.runAsync(() async { await prime(0); await prime(1); });
    final saves = (await tester.runAsync(() async =>
        <Completer<void>>[Completer<void>(), Completer<void>()]))!;
    // 会话图发布后仍会写预热包，启动图也单独保存；两路都完成才能删临时目录。
    final writes = (await tester.runAsync(
      () async => (startup: Completer<void>(), bundle: Completer<void>()),
    ))!;
    var saveCount = 0;
    final log = state.log as _SessionLog;
    log.onInfo = (message) {
      if (message.startsWith('event=session_cache_save ')) {
        if (saveCount < saves.length) saves[saveCount].complete();
        saveCount++;
      } else if (message.startsWith('event=cache_save ') &&
          !writes.startup.isCompleted) {
        writes.startup.complete();
      } else if (message.startsWith('event=prewarm_bundle_save ') &&
          !writes.bundle.isCompleted) {
        writes.bundle.complete();
      }
    };
    Future<bool> saved(int index) async {
      try {
        await saves[index].future.timeout(const Duration(seconds: 5));
        return true;
      } on TimeoutException {
        return false;
      }
    }
    addTearDown(() async {
      log.onInfo = null;
      imageCache.clear();
      imageCache.clearLiveImages();
      for (final handle in handles) { handle.dispose(); }
    });
    for (var n = 0; n < 2; n++) {
      pending['https://fixture.invalid/backdrop$n.png'] =
          Completer<HomeHeroArtEvidence?>()..complete(hd);
    }
    debugPrint('HOME_PARTIAL stage=primed');
    await tester.runAsync(() => mount(tester));
    debugPrint('HOME_PARTIAL stage=mounted');
    await tester.runAsync(() => tester.pumpAndSettle());
    expect(session.project(headerRules: const []).heroItems, hasLength(2));
    debugPrint('HOME_PARTIAL stage=qualified');
    await tester.runAsync(() => tester.pump());
    debugPrint('HOME_PARTIAL stage=save_wait_start');
    final firstSaved = await tester.runAsync(() => saved(0));
    await tester.pump();
    debugPrint('HOME_PARTIAL firstSaved=$firstSaved events=$saveCount');
    expect(firstSaved, isTrue,
        reason: 'fixture must observe the initial real partial publication');
    debugPrint('HOME_PARTIAL stage=save_wait_done');
    var stored = await tester.runAsync(() =>
        HomeHeroStartupCache.session(directory: dir).readAsync(scope()));
    debugPrint('HOME_PARTIAL stage=read_done events=$saveCount');
    expect(stored!.map((item) => item.title), ['work1']);

    debugPrint('HOME_PARTIAL stage=first_save_complete');
    failFirst = false;
    session.project(headerRules: const []);
    tester.binding.scheduleFrame();
    await tester.runAsync(() => tester.pump());
    expect(await tester.runAsync(() => saved(1)), isTrue,
        reason: 'same picks must retry after partial image export failure');
    stored = await tester.runAsync(() =>
        HomeHeroStartupCache.session(directory: dir).readAsync(scope()));
    expect(stored!.map((item) => item.title).toSet(), {'work0', 'work1'});
    await tester.runAsync(() async {
      await Future.wait([
        writes.startup.future,
        writes.bundle.future,
      ]).timeout(const Duration(seconds: 5));
    });
    expect(saveCount, 2);
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'project never opens cache on caller; same scope restores once offline',
    (tester) async {
      await seed(tester);
      final files = {
        for (final file in dir.listSync(recursive: true).whereType<File>())
          file.path: file,
      };
      var opens = 0;
      final first = await tester.runAsync(
        () async => IOOverrides.runZoned(() {
          final value = session.project(headerRules: const []);
          session.project(headerRules: const []);
          return value;
        }, createFile: (path) => _ReadFile(files[path]!, () => opens++)),
      );
      expect(
        opens,
        0,
        reason: 'cache index/image read and SHA must leave project/build',
      );
      expect(
        first!.heroItems,
        isEmpty,
        reason: 'first frame now reserves a same-height placeholder',
      );
      await readBarrier(tester);
      expect(
        session.project(headerRules: const []).heroItems.single.title,
        'offline',
      );
      session.project(headerRules: const []);
      await readBarrier(tester);
      expect(events('cache_restore'), 1);
      debugPrint(
        'PERF callerCacheOpens=$opens restoreCompletions=1 offlineHeroes=1',
      );
      session.detach();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  Future<void> restoreCache(WidgetTester tester) async {
    final before = events('cache_restore');
    await tester.runAsync(() async => session.project(headerRules: const []));
    final deadline = Stopwatch()..start();
    while (events('cache_restore') == before &&
        deadline.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(() => Future<void>(() {}));
      await tester.pump();
    }
    expect(events('cache_restore'), before + 1);
    await tester.pumpAndSettle();
  }

  for (final legacyCache in [true, false]) {
    testWidgets(
      'automatic image route changes keep restored heroes and avoid reloads (legacy=$legacyCache)',
      (tester) async {
        state.storedImageConfig = state.tmdbConfig.copyWith(
          imageBase: tmdbAutoRoute,
          backdropBase: tmdbAutoRoute,
        );
        void useRoute(String route) {
          state.effectiveImageConfig = state.tmdbConfig.copyWith(
            imageBase: tmdbImageBaseOf(route, 'w342'),
            backdropBase: tmdbImageBaseOf(route, tmdbDefaultBackdropSize),
          );
        }

        useRoute(tmdbImageAutoCandidates.first);
        await seed(tester, automatic: !legacyCache);
        useRoute(tmdbImageAutoCandidates.last);
        await restoreCache(tester);
        final displayed = session
            .project(headerRules: const [])
            .heroItems
            .single;
        expect(displayed.title, 'offline');
        var scans = events('scan_start');
        var checksBefore = checks.length;
        for (final route in tmdbImageAutoCandidates) {
          useRoute(route);
          final projection = session.project(headerRules: const []);
          expect(
            projection.heroItems,
            hasLength(1),
            reason:
                'automatic transport changes must not clear displayed heroes',
          );
          expect(projection.heroItems.single.backdrop, displayed.backdrop);
          await readBarrier(tester);
          expect(
            events('cache_restore'),
            1,
            reason: 'a CDN switch must not restart disk restoration',
          );
          await tester.pumpAndSettle();
          expect(
            events('scan_start'),
            greaterThan(scans),
            reason:
                'unavailable network artwork must retry after a route change',
          );
          expect(checks.length, greaterThan(checksBefore));
          checksBefore = checks.length;
          scans = events('scan_start');
        }
        state.source = 'b';
        final changedSource = await tester.runAsync(
          () async => session.project(headerRules: const []),
        );
        expect(
          changedSource!.heroItems,
          isEmpty,
          reason: 'a real source change must still reject the old scope',
        );
        await readBarrier(tester);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('manual image configuration still invalidates restored heroes', (
    tester,
  ) async {
    await seed(tester);
    await restoreCache(tester);
    expect(session.project(headerRules: const []).heroItems, hasLength(1));
    state.effectiveImageConfig = state.tmdbConfig.copyWith(
      imageBase: 'https://manual.example/w342',
      backdropBase: 'https://manual.example/w1280',
    );
    state.storedImageConfig = state.effectiveImageConfig;
    final projection = await tester.runAsync(
      () async => session.project(headerRules: const []),
    );
    expect(projection!.heroItems, isEmpty);
    await readBarrier(tester);
    expect(events('cache_restore'), 2);
  });

  testWidgets('a covered Home hero stops its in-flight candidate scan', (
    tester,
  ) async {
    state.rows.add(row(2));
    for (var n = 0; n < 3; n++) {
      pending['https://fixture.invalid/backdrop$n.png'] = Completer();
    }
    await mount(tester);
    expect(checks, hasLength(2));
    expect(session.scanRunning, isTrue);

    session.setPageVisible(false);
    pending.values.take(2).forEach((check) => check.complete(hd));
    await tester.pumpAndSettle();

    expect(session.scanRunning, isFalse);
    expect(checks, hasLength(2));
    expect(session.project(headerRules: const []).heroItems, isEmpty);
    await tester.pumpAndSettle();
    expect(
      session.scanRunning,
      isFalse,
      reason: 'covered rebuild cannot restart the scan',
    );
    expect(checks, hasLength(2));
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('new Home attachment resets a previously covered session', (
    tester,
  ) async {
    state.maximal = true;
    session.setPageVisible(false);
    session.detach();
    session.attach();
    await mount(tester);
    expect(
      session.tmdbHome.row(TmdbHomeRecommendationKind.personal).hasLoaded,
      isTrue,
    );
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a visible Home resumes candidate scanning after a detail route pops',
    (tester) async {
      state.rows.add(row(2));
      for (var n = 0; n < 3; n++) {
        pending['https://fixture.invalid/backdrop$n.png'] = Completer();
      }
      await mount(tester);
      session.setPageVisible(false);
      for (final check in pending.values.take(2)) {
        check.complete(hd);
      }

      session.setPageVisible(true);
      await tester.pumpAndSettle();

      expect(session.scanRunning, isTrue);
      expect(checks, hasLength(5));
      pending.values.last.complete(hd);
      await tester.pumpAndSettle();
      expect(session.scanRunning, isFalse);
      session.detach();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('returning Home retries metadata cancelled while covered', (
    tester,
  ) async {
    state.richRecommendations = true;
    state.rows = [row(0)];
    final firstMatch = Completer<TmdbItem?>();
    var matches = 0;
    const item = TmdbItem(
      tmdbId: 1,
      mediaType: TmdbMediaType.movie,
      title: 'work0',
    );
    state.historyMatcher = (_, current) async {
      matches++;
      if (matches == 1) {
        final value = await firstMatch.future;
        return current?.call() == false ? null : value;
      }
      return item;
    };
    await mount(tester);
    expect(matches, 1);
    session.setPageVisible(false);
    firstMatch.complete(item);
    await tester.pumpAndSettle();
    session.setPageVisible(true);
    await tester.pumpAndSettle();
    final projection = session.project(headerRules: const []);
    expect(
      projection.rails
          .expand((rail) => rail.items)
          .map((item) => item.overview),
      contains('resolved overview'),
      reason: 'cancelled match futures must not poison return-to-Home metadata',
    );
    expect(matches, greaterThan(1));
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home hero metadata does not fetch historical site details', (
    tester,
  ) async {
    state.trackedShows = [
      Following(
        seriesKey: 'history-show',
        season: 1,
        siteKey: 'site',
        vodId: 'history-show',
        vodName: 'History show',
        watchedEpisode: 2,
        latestReleasedEpisode: 4,
      ),
    ];
    await mount(tester);
    await tester.runAsync(() async {
      final clock = Stopwatch()..start();
      while (session.scanRunning &&
          clock.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(session.scanRunning, isFalse);
    expect(
      state.historyVodReads,
      0,
      reason: 'Home can use stored history and public metadata without opening its past sites',
    );
    expect(
      state.followingVodReads,
      0,
      reason: 'Home recommendations never read historical site details',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'late scope A cannot publish into B; disposed restore cannot notify',
    (tester) async {
      await seed(tester);
      var notices = 0;
      session.addListener(() => notices++);
      await tester.runAsync(() async {
        session.project(headerRules: const []);
        state.source = 'b';
        session.project(headerRules: const []);
      });
      await readBarrier(tester);
      expect(
        events('cache_restore'),
        1,
        reason: 'late scope A completion is rejected',
      );
      expect(session.project(headerRules: const []).heroItems, isEmpty);
      session.dispose();
      final before = notices;
      await readBarrier(tester);
      expect(notices, before);
      debugPrint('PERF lateScopeAccepted=0 finalScopeHeroes=0');
    },
  );

  testWidgets(
    'held pair plus append preserves one scan and at most two image checks',
    (tester) async {
      for (var n = 0; n < 3; n++) {
        pending['https://fixture.invalid/backdrop$n.png'] = Completer();
      }
      await mount(tester);
      expect(checks, hasLength(2));
      state.rows.add(row(2));
      session.project(headerRules: const []);
      await tester.pump();
      expect(
        events('scan_start'),
        1,
        reason: 'unchanged pending pair must not be rescheduled',
      );
      expect(checks, hasLength(2));
      pending.values.elementAt(1).complete(hd);
      await tester.pump();
      expect(
        session.project(headerRules: const []).heroItems,
        isEmpty,
        reason: 'pair publishes in candidate order',
      );
      pending.values.first.complete(hd);
      await tester.pumpAndSettle();
      expect(checks, hasLength(3));
      expect(
        session
            .project(headerRules: const [])
            .heroItems
            .map((item) => item.title),
        ['work0', 'work1'],
      );
      pending.values.last.complete(hd);
      await tester.pumpAndSettle();
      expect(
        session
            .project(headerRules: const [])
            .heroItems
            .map((item) => item.title),
        ['work0', 'work1', 'work2'],
      );
      expect(checks.toSet(), hasLength(3));
      debugPrint(
        'PERF heldAppendChecks=${checks.length} scanStarts=${events('scan_start')}',
      );
      session.detach();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'all 120 rejected candidates finish without per-pair visible notifications',
    (tester) async {
      state.maximal = true;
      state.rows = [for (var n = 0; n < 20; n++) row(n)];
      for (var n = 0; n < 130; n++) {
        pending['https://fixture.invalid/backdrop$n.png'] = Completer();
      }
      await mount(tester);
      var notices = 0;
      session.addListener(() => notices++);
      for (final held in pending.values) {
        held.complete(null);
      }
      await tester.pumpAndSettle();
      debugPrint(
        'PERF rejectedChecks=${checks.length} pureScanNotices=$notices',
      );
      expect(checks, hasLength(120));
      expect(session.scanRunning, isFalse);
      expect(
        notices,
        lessThanOrEqualTo(2),
        reason: 'failed pairs only update internal progress',
      );
      final counted = _CountHistoryFilters(state.rows);
      state.rows = counted;
      final projection = session.project(headerRules: const []);
      expect(projection.heroItems, isEmpty);
      expect(counted.passes, 2, reason: '推荐到达后只过滤一次 feed 和一次点播历史');
      session.detach();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'rejected image batch still publishes newly resolved rail metadata',
    (tester) async {
      state.maximal = true;
      state.richRecommendations = true;
      state.rows = [row(0)];
      for (final n in [0, 24, 25]) {
        pending['https://fixture.invalid/backdrop$n.png'] = Completer();
      }
      var titlesAtNotification = <String>[];
      session.addListener(() {
        titlesAtNotification = [
          for (final rail in session.project(headerRules: const []).rails)
            for (final item in rail.items) item.title,
        ];
      });
      await mount(tester);
      expect(titlesAtNotification, isNot(contains('scraped23')));
      pending.values.elementAt(0).complete(null);
      await tester.pumpAndSettle();
      expect(session.scanRunning, isTrue, reason: 'later pair remains held');
      expect(
        titlesAtNotification,
        contains('scraped23'),
        reason: 'new rail metadata must notify even though its image failed',
      );
      session.detach();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pending restore detach retries without notification; dispose ignores completion',
    (tester) async {
      await seed(tester);
      state.rows = [];
      var notices = 0;
      session.addListener(() => notices++);
      await tester.runAsync(() async {
        session.project(headerRules: const []);
        session.detach();
      });
      await readBarrier(tester);
      expect(events('cache_restore'), 0);
      expect(notices, 0);
      state.rows = [row(0), row(1)];
      session.attach();
      await tester.runAsync(() async => session.project(headerRules: const []));
      await readBarrier(tester);
      expect(
        session.project(headerRules: const []).heroItems.single.title,
        'offline',
      );
      expect(events('cache_restore'), 1);
      await tester.runAsync(() async {
        state.source = 'b';
        session.project(headerRules: const []);
        session.dispose();
      });
      final before = notices;
      await readBarrier(tester);
      expect(notices, before);
      expect(events('cache_restore'), 1);
    },
  );

  testWidgets('prepend while pair is pending keeps current candidate order', (
    tester,
  ) async {
    for (var n = 0; n < 3; n++) {
      pending['https://fixture.invalid/backdrop$n.png'] = Completer();
    }
    await mount(tester);
    state.rows = [row(2), row(0), row(1)];
    // Newest row becomes the first candidate.
    final first = row(2);
    state.rows[0] = PlaybackHistory(
      id: first.id,
      sourceKey: first.sourceKey,
      siteKey: first.siteKey,
      vodId: first.vodId,
      vodName: first.vodName,
      vodPic: first.vodPic,
      flag: first.flag,
      episodeName: first.episodeName,
      episodeId: first.episodeId,
      positionMs: first.positionMs,
      durationMs: first.durationMs,
      updatedAt: 2000,
    );
    session.project(headerRules: const []);
    tester.binding.scheduleFrame();
    await tester.pump();
    pending.values.elementAt(0).complete(hd);
    pending.values.elementAt(1).complete(hd);
    await tester.pumpAndSettle();
    expect(
      session.project(headerRules: const []).heroItems,
      isEmpty,
      reason:
          'a newly earlier candidate must settle before accepting the old pair',
    );
    pending.values.elementAt(2).complete(hd);
    await tester.pumpAndSettle();
    expect(
      session
          .project(headerRules: const [])
          .heroItems
          .map((item) => item.title),
      ['work2', 'work0', 'work1'],
    );
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('changed first candidate keeps unchanged second behind replacement', (
    tester,
  ) async {
    final oldFirst = Completer<HomeHeroArtEvidence?>();
    final second = Completer<HomeHeroArtEvidence?>();
    final replacement = Completer<HomeHeroArtEvidence?>();
    pending['https://fixture.invalid/backdrop0.png'] = oldFirst;
    pending['https://fixture.invalid/backdrop1.png'] = second;
    pending['https://fixture.invalid/replaced.png'] = replacement;
    await mount(tester);
    expect(checks, hasLength(2));
    state.rows = [
      row(0, picture: 'https://fixture.invalid/replaced.png'),
      row(1),
    ];
    session.project(headerRules: const []);
    tester.binding.scheduleFrame();
    await tester.pump();
    second.complete(hd);
    oldFirst.complete(hd);
    await tester.pumpAndSettle();
    final interim = session.project(headerRules: const []).heroItems;
    debugPrint(
      'PERF changedFirstInterim=${interim.map((item) => item.title).toList()} checks=${checks.length} scanStarts=${events('scan_start')}',
    );
    expect(
      interim,
      isEmpty,
      reason:
          'unchanged second must not publish ahead of changed first candidate',
    );
    expect(checks.where((url) => url.endsWith('replaced.png')), hasLength(1));
    expect(
      checks.where((url) => url.endsWith('backdrop1.png')),
      hasLength(1),
      reason: 'reconsidering the pair reuses unchanged second probe evidence',
    );
    expect(events('scan_start'), 1);
    replacement.complete(hd);
    await tester.pumpAndSettle();
    final titles = session
        .project(headerRules: const [])
        .heroItems
        .map((item) => item.title)
        .toList();
    expect(titles, ['work0', 'work1']);
    expect(checks, hasLength(3));
    debugPrint(
      'PERF changedFirstFinal=$titles checks=${checks.length} scanStarts=${events('scan_start')}',
    );
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('changed or removed pending candidate cannot accept stale art', (
    tester,
  ) async {
    final old = Completer<HomeHeroArtEvidence?>();
    pending['https://fixture.invalid/backdrop0.png'] = old;
    final second = Completer<HomeHeroArtEvidence?>();
    pending['https://fixture.invalid/backdrop1.png'] = second;
    await mount(tester);
    state.rows = [row(0, picture: 'https://fixture.invalid/replaced.png')];
    session.project(headerRules: const []);
    tester.binding.scheduleFrame();
    await tester.pump();
    second.complete(hd);
    old.complete(hd);
    await tester.pumpAndSettle();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(session.project(headerRules: const []).heroItems, isEmpty);
    expect(checks.where((url) => url.endsWith('replaced.png')), hasLength(1));
    session.detach();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _HomeRecommendations implements TmdbHomeRecommendationProvider {
  _HomeRecommendations(this.count, this.rich);
  final int count;
  final bool rich;
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) async => RecommendationPage(
    items: [
      if (kind == TmdbHomeRecommendationKind.personal)
        for (var n = 20; n < 20 + count; n++)
          RecommendationEntry(
            item: TmdbItem(
              tmdbId: rich ? n + 1 : 0,
              mediaType: TmdbMediaType.movie,
              title: 'work$n',
              backdropUrl: 'https://fixture.invalid/backdrop$n.png',
            ),
            source: RecommendationSource.tmdb,
          ),
    ],
  );
  @override
  void close() {}
}
