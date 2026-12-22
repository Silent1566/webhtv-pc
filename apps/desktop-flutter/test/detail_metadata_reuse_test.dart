import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/external_detail_meta.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_override.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/playback.dart' show parsePlayLines;
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/detail_rating_service.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/recommendation_detail_route.dart';
import 'package:webhtv_pc/ui/detail_metadata_projection.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/detail_test_seams.dart';
import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

const _config = TmdbConfig(
  apiKey: 'fixture-key',
  apiBase: 'https://fixture.invalid/3',
  imageBase: 'https://fixture.invalid/images',
  backdropBase: 'https://fixture.invalid/backdrops',
  disabledSites: [],
);

final _site = Site(
  key: 'metadata-reuse-site',
  name: 'Fixture site',
  type: 1,
  api: 'https://fixture.invalid/vod',
);

Vod _vod({
  String id = 'metadata-reuse-vod',
  String title = 'Source movie',
  String overview = 'Source overview',
  String poster = 'https://fixture.invalid/source-poster.png',
  String year = '2024',
  Map<String, Object?>? extra,
}) => Vod(
  vodId: id,
  vodName: title,
  vodContent: overview,
  vodPic: poster,
  vodYear: year,
  vodArea: 'Source country',
  vodActor: 'Source actor',
  vodDirector: 'Source director',
  vodPlayFrom: 'Fixture line',
  vodPlayUrl: r'Episode 1$https://fixture.invalid/1.mp4#Episode 2$https://fixture.invalid/2.mp4',
  extra: extra ?? {
    'type_name': '电影',
    'original_title': 'Source original',
    'nested': {'number': 1, 'order': ['first', 'second']},
  },
);

Map<String, Object?> _detail({int id = 42, bool tv = false}) => {
  'id': id,
  'media_type': tv ? 'tv' : 'movie',
  if (tv) 'name': 'TMDB movie' else 'title': 'TMDB movie',
  'overview': 'TMDB overview',
  'vote_average': 8.0,
  'runtime': tv ? 0 : 100,
  'release_date': '2024-01-01',
  'genres': [
    {'id': 1, 'name': 'Drama'},
  ],
  'credits': {
    'cast': [
      {'id': 1, 'name': 'Actor A', 'order': 0},
      {'id': 2, 'name': 'Actor B', 'order': 1},
    ],
    'crew': <Object?>[],
  },
  'images': {
    'posters': [
      {'file_path': '/poster.png', 'width': 600, 'height': 900},
    ],
    'backdrops': [
      {'file_path': '/backdrop.png', 'width': 1600, 'height': 900},
    ],
    'stills': [
      for (var i = 0; i < 12; i++)
        {'file_path': '/still-$i.png', 'width': 1600, 'height': 900},
    ],
  },
  if (tv) 'seasons': [
    {'season_number': 1, 'episode_count': 3},
  ],
  'videos': {'results': <Object?>[]},
  'recommendations': {'results': <Object?>[]},
  'similar': {'results': <Object?>[]},
};

Object? _copyValue(Object? value, {bool reverseMaps = false}) {
  if (value is Map) {
    final entries = value.entries.toList();
    return <String, Object?>{
      for (final entry in reverseMaps ? entries.reversed : entries)
        (entry.key as String): _copyValue(entry.value, reverseMaps: reverseMaps),
    };
  }
  if (value is List) {
    return [for (final item in value) _copyValue(item, reverseMaps: reverseMaps)];
  }
  return value;
}

MetaFieldSnapshots _externalFields({String tag = 'external'}) {
  final data = TmdbDetailData(
    mediaType: TmdbMediaType.movie,
    title: 'External movie',
    rating: 8.6,
    ratingSourceLabel: '豆瓣',
    photoUrls: [
      for (var i = 0; i < 24; i++) 'https://fixture.invalid/$tag-$i.png',
    ],
    stillUrls: [
      for (var i = 0; i < 24; i++) 'https://fixture.invalid/$tag-$i.png',
    ],
  );
  return MetaFieldSnapshots(
    providers: {MetaSourceKind.douban: data},
    primary: ExternalDetail(
      identity: MetaIdentity.of(MetaSourceKind.douban, TmdbMediaType.movie, 7)!,
      data: data,
    ),
  );
}

class _ResolveCall {
  _ResolveCall(this.query, this.source, this.pipeline, this.tmdb,
      this.tmdbIdentity, this.pinned);

  final MetaQuery query;
  final Vod source;
  final MetaPipeline pipeline;
  final TmdbDetailData? tmdb;
  final MetaIdentity? tmdbIdentity;
  final MetaIdentity? pinned;
}

class _ResolverSpy extends ExternalMetaService {
  _ResolverSpy() : super(enabled: () => true);

  final calls = <_ResolveCall>[];
  final ratingQueries = <MetaQuery>[];
  final pending = <Completer<MetaFieldSnapshots>>[];
  MetaFieldSnapshots fields = _externalFields();
  Map<MetaSourceKind, double> ratings = {
    MetaSourceKind.douban: 8.6,
    MetaSourceKind.bangumi: 7.5,
  };

  @override
  Future<MetaFieldSnapshots> resolveFields(
    MetaQuery query, {
    required Vod source,
    required MetaPipeline pipeline,
    TmdbDetailData? tmdb,
    MetaIdentity? tmdbIdentity,
    MetaIdentity? pinned,
  }) {
    calls.add(_ResolveCall(query, source, pipeline, tmdb, tmdbIdentity, pinned));
    return pending.isEmpty ? Future.value(fields) : pending.removeAt(0).future;
  }

  @override
  Future<Map<MetaSourceKind, double>> ratingsByTitle(MetaQuery query) async {
    ratingQueries.add(query);
    return ratings;
  }

  @override
  Future<ExternalCommentPage> commentsByTitle(
    MetaQuery query, {
    int offset = 0,
    int limit = 5,
  }) async => const ExternalCommentPage();
}

class _MetadataState extends AppState {
  _MetadataState(Directory directory, _ResolverSpy meta,
      TmdbService service, this.fixtureRecommendations)
      : super(
          paths: AppPaths.resolve(overrides: {
            'config': directory.path,
            'data': directory.path,
            'cache': directory.path,
            'state': directory.path,
          }),
          log: MemoryOnlyLogService(),
          httpClient: MockClient((_) async => http.Response('{}', 404)),
          tmdbService: service,
          externalMetaService: meta,
          externalPlayerDetector: () => [],
          warmAutoRoutes: false,
        );

  final DetailRecommendationDependencies fixtureRecommendations;
  final fixtureRatings = DetailRatingService(
    douban: ({required title, required mediaType, required year}) async => 8.6,
    imdbEnabled: () => false,
  );
  TmdbConfig fixtureTmdbConfig = _config;
  MetaPipeline pipeline = MetaPipeline.fromJson(MetaPipeline.defaults.toJson());
  MetaOverrideStore overrides = MetaOverrideStore();
  Site site = _site;
  bool enabled = true;

  @override
  TmdbConfig get tmdbConfig => fixtureTmdbConfig;
  @override
  MetaPipeline get metaPipeline => pipeline;
  @override
  MetaOverrideStore get metaOverrides => overrides;
  @override
  Site? get selectedSite => site;
  @override
  bool get externalMetaEnabled => enabled;
  @override
  DetailRatingService get detailRatingService => fixtureRatings;
  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      fixtureRecommendations;
  Future<SiteResult?>? siteResult;

  @override
  Future<SiteResult?> search(Site site, {required String keyword, int page = 1, bool quick = false}) async => siteResult;

  @override
  Future<void> loadDetail(Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {
    if (siteResult != null) {
      await super.loadDetail(vod, siteOverride: siteOverride);
    }
  }
}

class _ImageClient implements HttpClient {
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _ImageRequest();
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _ImageRequest implements HttpClientRequest {
  @override
  final HttpHeaders headers = _ImageHeaders();
  @override
  Future<HttpClientResponse> close() async => _ImageResponse();
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _ImageHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _ImageResponse extends Stream<List<int>> implements HttpClientResponse {
  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );
  @override
  int get statusCode => 200;
  @override
  int get contentLength => bytes.length;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

WidgetTesterCallback _withImageClient(WidgetTesterCallback body) => (tester) async {
  final previous = debugNetworkImageHttpClientProvider;
  debugNetworkImageHttpClientProvider = () => _ImageClient();
  try {
    await body(tester);
  } finally {
    debugNetworkImageHttpClientProvider = previous;
  }
};

void main() {
  late Directory directory;
  late _MetadataState state;
  late _ResolverSpy meta;
  late MockClient client;
  late Map<String, Object?> payload;
  Completer<http.Response>? heldDetail;
  Completer<void>? detailStarted;
  var seasonEpisodeCount = 3;
  late DetailRecommendationDependencies recommendations;

  setUpAll(loadFixtureFonts);
  setUp(() async {
    directory = Directory.systemTemp.createTempSync('detail-metadata-reuse-');
    payload = _detail();
    seasonEpisodeCount = 3;
    heldDetail = null;
    detailStarted = null;
    meta = _ResolverSpy();
    recommendations = DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {
        for (final row in RecommendationRow.values)
          row: (_) async => const RecommendationPage(),
      },
    );
    client = MockClient((request) async {
      final held = heldDetail;
      if (held != null) {
        heldDetail = null;
        detailStarted!.complete();
        return held.future;
      }
      final body = request.url.path.contains('/season/')
          ? {
              'id': 421,
              'season_number': 1,
              'episodes': [
                for (var i = 1; i <= seasonEpisodeCount; i++) {
                  'id': 420 + i, 'episode_number': i,
                  'season_number': 1, 'name': 'Episode $i',
                  'runtime': i == 3 ? 50 : 40,
                },
              ],
            }
          : payload;
      return http.Response(jsonEncode(body), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    state = _MetadataState(directory, meta,
        TmdbService(config: () => state.fixtureTmdbConfig, client: client), recommendations);
    await state.bootstrap();
    state.seedDetailForTest(vod: _vod());
  });
  tearDown(() {
    state.fixtureRatings.close();
    state.tmdb.dispose();
    state.dispose();
    recommendations.close();
    recommendations.feedback.dispose();
    client.close();
    deleteTempDirBestEffortSync(directory);
  });

  Future<void> loadTmdb({int id = 42, bool tv = false}) async {
    await state.tmdb.loadForVod(_vod(), siteKey: state.site.key,
        lines: tv ? parsePlayLines(_vod().vodPlayFrom, _vod().vodPlayUrl) : const [],
        navSource: tv, knownIdentity: TmdbIdentity.of(
          tv ? TmdbMediaType.tv : TmdbMediaType.movie, id)!
    );
    expect(state.tmdb.hasMatch, isTrue);
    expect(state.tmdb.detail, isNotNull);
  }

  Future<void> replaceDetail(Map<String, Object?> next) async {
    payload = next;
    await state.tmdb.loadDetail(
      generation: state.tmdb.generation,
      tmdbSeasons: const [],
      seasonCounts: const {},
    );
  }

  Future<void> pumpPageBounded(WidgetTester tester, {Vod? vod}) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: DetailPage(state: state, vod: vod ?? _vod()),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> pumpPage(WidgetTester tester, {Vod? vod}) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: DetailPage(state: state, vod: vod ?? _vod()),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(TmdbDetailHeader), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  TmdbDetailData shown(WidgetTester tester) =>
      tester.widget<TmdbDetailHeader>(find.byType(TmdbDetailHeader)).data;

  Future<void> showPhotoWall(WidgetTester tester) async {
    final photos = find.byKey(const ValueKey('tmdb-section-photos'));
    final scroll = find.byType(CustomScrollView).first;
    final viewport = find.descendant(
      of: scroll,
      matching: find.byType(Viewport),
    ).first;
    for (var i = 0; i < 8; i++) {
      if (photos.evaluate().isNotEmpty &&
          tester.getRect(viewport).overlaps(tester.getRect(photos))) {
        return;
      }
      final scrollable = find.descendant(of: scroll, matching: find.byType(Scrollable)).first;
      await tester.drag(scrollable, const Offset(0, -150));
      await tester.pumpAndSettle();
    }
    fail('The real detail photo wall did not scroll into view');
  }

  void expectPhotoWall(WidgetTester tester, {String externalTag = 'external'}) {
    expect(find.text('剧照（36）'), findsOneWidget);
    expect(find.text('剧照（12）'), findsNothing);
    final data = tester.widget<TmdbDetailSections>(
        find.byType(TmdbDetailSections)).data;
    expect(data.photoUrls, hasLength(36));
    expect(data.photoUrls, contains('https://fixture.invalid/$externalTag-0.png'));
    expect(shown(tester).posterUrl, 'https://fixture.invalid/images/poster.png');
    expect(tester.widget<TmdbDetailBackdrop>(
        find.byType(TmdbDetailBackdrop)).urls,
        ['https://fixture.invalid/backdrops/backdrop.png']);
    expect(find.text('Bangumi 7.5'), findsOneWidget);
    expect(find.text('豆瓣 8.6'), findsWidgets);
    expect(tester.takeException(), isNull);
  }

  test('large fingerprint work retains semantic equality without per-token conversion cost', () {
    final input = <Object?>[
      _detail(tv: true),
      for (var episode = 1; episode <= 120; episode++) [
        episode, 1, 9000 + episode, 'Episode $episode', '2025-01-01',
        'A complete fixture episode overview ' * 6,
        '/still-$episode.png', 45, 8.1,
      ],
      {'nested': <Object?>[1, 2, 'original']},
    ];
    final first = DetailValueFingerprint.capture(input)!;
    final same = _copyValue(input, reverseMaps: true);
    expect(first.matches(DetailValueFingerprint.capture(same)!), isTrue);
    final clock = Stopwatch()..start();
    for (var repeat = 0; repeat < 100; repeat++) {
      expect(first.matches(DetailValueFingerprint.capture(input)!), isTrue);
    }
    clock.stop();
    debugPrint('DETAIL_FINGERPRINT iterations=100 elapsedUs=${clock.elapsedMicroseconds} mode=debug windows');
    (input.last as Map)['nested'] = <Object?>[1.0, 2, 'original'];
    expect(first.matches(DetailValueFingerprint.capture(input)!), isFalse);
    final cycle = <Object?>[];
    cycle.add(cycle);
    expect(DetailValueFingerprint.capture(cycle), isNull);
  });

  for (final overflow in ['source text', 'TMDB text', 'projection nodes', 'digest fallback', 'deep auxiliary']) {
    testWidgets('bounded overflow $overflow keeps same-work metadata stable',
        _withImageClient((tester) async {
      final huge = 'x' * (256 * 1024 + 1);
      Vod pageVod = _vod();
      if (overflow == 'source text') {
        pageVod = _vod(overview: huge);
        await loadTmdb();
        state.seedDetailForTest(vod: pageVod);
      } else if (overflow == 'TMDB text') {
        payload = _detail()..['overview'] = huge;
        await loadTmdb();
      } else if (overflow == 'deep auxiliary') {
        payload = _detail();
        Object nested = 0;
        for (var i = 0; i < 65; i++) {
          nested = {'aux': nested};
        }
        final cast = (payload['credits'] as Map)['cast'] as List;
        (cast.first as Map)['aux'] = nested;
        await loadTmdb();
      } else {
        payload = _detail()
          ..['credits'] = {
            'cast': [
              for (var i = 0; i < (overflow == 'digest fallback' ? 5000 : 1200); i++)
                {'id': i + 1, 'name': 'Actor $i', 'order': i},
            ],
            'crew': <Object?>[],
          };
        await loadTmdb();
      }
      await pumpPageBounded(tester, vod: pageVod);
      expect(meta.calls, hasLength(1),
          reason: 'unchanged over-limit input must not become a fresh policy');
      expect(shown(tester).photoUrls, hasLength(36));
      expect(shown(tester).photoUrls, contains(
          'https://fixture.invalid/external-0.png'));
      final callsBefore = meta.calls.length;
      if (overflow == 'source text') {
        state.seedDetailForTest(vod: _vod(overview: '${huge}changed'));
      } else if (overflow == 'TMDB text') {
        state.tmdb.detail!['overview'] = '${huge}changed';
        state.notifyListeners();
      } else {
        final cast = (state.tmdb.detail!['credits'] as Map)['cast'] as List;
        (cast.first as Map)['name'] = 'Changed overflow actor';
        state.notifyListeners();
      }
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(meta.calls, hasLength(callsBefore + 1));
      expect(shown(tester).photoUrls, hasLength(36));
      final stableCalls = meta.calls.length;
      state.notifyListeners();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(meta.calls, hasLength(
          stableCalls + (overflow == 'deep auxiliary' ? 1 : 0)),
          reason: 'uncapturable raw auxiliary input revalidates once per notification, never per render');
      final beforePolicy = meta.calls.length;
      state.pipeline = state.pipeline.withRule(
        state.pipeline.ruleOf(MetaField.title).copyWith(
          order: const [MetaSourceKind.source, MetaSourceKind.tmdb],
        ),
      );
      state.notifyListeners();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(meta.calls, hasLength(beforePolicy + 1));
      expect(tester.takeException(), isNull);
    }));
  }
  test('TMDB detailData reuses its projection for repeated equivalent reads', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    expect(before.title, 'TMDB movie');
    expect(before.photoUrls, hasLength(12));
    expect(state.tmdb.detailData, same(before));
    expect(state.tmdb.backdropUrls, same(before.backdropUrls));
  });

  test('TMDB item fallback is reused until real detail arrives', () async {
    final pending = Completer<http.Response>();
    heldDetail = pending;
    detailStarted = Completer<void>();
    final loading = loadTmdb();
    addTearDown(() async {
      if (!pending.isCompleted) pending.complete(http.Response(jsonEncode(payload), 200));
      await loading;
    });
    await detailStarted!.future;
    expect(state.tmdb.detail, isNull);
    final before = state.tmdb.detailData!;
    expect(before.title, 'Source movie');
    expect(state.tmdb.detailData, same(before));
    pending.complete(http.Response(jsonEncode(payload), 200));
    await loading;
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.title, 'TMDB movie');
    expect(after.photoUrls, hasLength(12));
  });

  test('TMDB item fallback refreshes for changed item values under the same identity', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    final pending = Completer<http.Response>();
    heldDetail = pending;
    detailStarted = Completer<void>();
    final loading = state.tmdb.loadForVod(_vod(title: 'Changed source item'),
        siteKey: state.site.key, lines: const [],
        knownIdentity: TmdbIdentity.of(TmdbMediaType.movie, 42)!);
    addTearDown(() async {
      if (!pending.isCompleted) pending.complete(http.Response(jsonEncode(payload), 200));
      await loading;
    });
    await detailStarted!.future;
    expect(state.tmdb.detail, isNull);
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.tmdbId, 42);
    expect(after.title, 'Changed source item');
    expect(state.tmdb.detailData, same(after));
    pending.complete(http.Response(jsonEncode(payload), 200));
    await loading;
  });

  test('TMDB detailData treats nested map key order as equivalent', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    await replaceDetail(_copyValue(state.tmdb.detail!, reverseMaps: true)
        as Map<String, Object?>);
    expect(state.tmdb.detailData, same(before));
    expect(state.tmdb.detailData!.cast.map((p) => p.name), ['Actor A', 'Actor B']);
  });

  test('TMDB projection snapshots do not alias mutable nested detail inputs', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    final credits = state.tmdb.detail!['credits'] as Map;
    final cast = credits['cast'] as List;
    (cast.first as Map)['name'] = 'Changed actor';
    (state.tmdb.detail!['genres'] as List).add({'id': 2, 'name': 'Comedy'});
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.cast.first.name, 'Changed actor');
    expect(after.genres, ['Drama', 'Comedy']);
    expect(before.cast.first.name, 'Actor A');
    expect(before.genres, ['Drama']);
  });

  test('TMDB projection distinguishes equal numeric values with different types', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    state.tmdb.detail!['runtime'] = 100.0;
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.runtime, 100);
  });

  test('TMDB projection refreshes when nested list order changes', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    final credits = state.tmdb.detail!['credits'] as Map;
    credits['cast'] = (credits['cast'] as List).reversed.toList();
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.cast.map((p) => p.name), ['Actor B', 'Actor A']);
  });

  test('TMDB projection refreshes for image and backdrop base changes', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    state.fixtureTmdbConfig = state.fixtureTmdbConfig.copyWith(
      imageBase: 'https://fixture.invalid/new-images',
      backdropBase: 'https://fixture.invalid/new-backdrops',
    );
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.posterUrl, 'https://fixture.invalid/new-images/poster.png');
    expect(after.backdropUrls, ['https://fixture.invalid/new-backdrops/backdrop.png']);
    expect(before.posterUrl, 'https://fixture.invalid/images/poster.png');
  });

  test('TMDB projection refreshes for a new matched identity', () async {
    await loadTmdb();
    final before = state.tmdb.detailData!;
    state.tmdb.clear();
    payload = _detail(id: 43)..['title'] = 'Replacement TMDB movie';
    await loadTmdb(id: 43);
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.tmdbId, 43);
    expect(after.title, 'Replacement TMDB movie');
  });

  test('TMDB runtime fallback refreshes for changed episode values', () async {
    payload = _detail(tv: true);
    await loadTmdb(tv: true);
    expect(state.tmdb.selectedSeason, 1);
    expect(state.tmdb.episodes, hasLength(3));
    final before = state.tmdb.detailData!;
    expect(before.runtime, 40);
    final episodes = state.tmdb.episodes;
    episodes[0] = const TmdbEpisode(number: 1, seasonNumber: 1, runtime: 55);
    episodes[1] = const TmdbEpisode(number: 2, seasonNumber: 1, runtime: 55);
    final after = state.tmdb.detailData!;
    expect(after, isNot(same(before)));
    expect(after.runtime, 55);
    expect(before.runtime, 40);
  });

  testWidgets('推荐的外部元数据不等待站源和 TMDB；返回后丢弃迟到的站源结果',
      _withImageClient((tester) async {
    final siteResult = Completer<SiteResult?>();
    state.siteResult = siteResult.future;
    final tmdbResult = heldDetail = Completer<http.Response>();
    detailStarted = Completer<void>();
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: const Scaffold(),
    ));
    final context = tester.element(find.byType(Scaffold));
    unawaited(openRecommendationDetail(context, state, const TmdbItem(
      tmdbId: 42, mediaType: TmdbMediaType.movie,
      title: '推荐电影', overview: '首帧简介', externalIdentityKey: 'douban:movie:7',
    ), site: state.site));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('首帧简介'), findsWidgets);
    expect(detailStarted!.isCompleted, isTrue);
    expect(meta.calls, hasLength(1));
    expect(meta.calls.single.query.identityHint?.key, 'douban:movie:7');
    expect(meta.calls.single.pinned, isNull);
    tmdbResult.complete(http.Response(jsonEncode(payload), 200));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    expect(meta.calls, hasLength(1));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    siteResult.complete(SiteResult(list: [Vod(vodId: 'late', vodName: '推荐电影')]));
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsNothing);
    expect(state.detailRequestVodId, isNot('late'));
    expect(tester.takeException(), isNull);
  }));

  testWidgets('equivalent replacements do not call the external resolver again', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    await showPhotoWall(tester);
    expect(meta.calls, hasLength(1));
    final ratingCount = meta.ratingQueries.length;
    await replaceDetail(_copyValue(state.tmdb.detail!, reverseMaps: true)
        as Map<String, Object?>);
    final replacement = _vod(extra: _copyValue(_vod().extra, reverseMaps: true)
        as Map<String, Object?>);
    final rules = state.pipeline.rules.entries.toList().reversed.toList();
    state.pipeline.rules
      ..clear()
      ..addEntries(rules);
    state.seedDetailForTest(vod: replacement);
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(1), reason: 'same values must not restart field resolution');
    expect(meta.ratingQueries, hasLength(ratingCount));
    expectPhotoWall(tester);
  }));

  testWidgets('equivalent detail replacements never withdraw the 36-photo wall while resolver is pending', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    await showPhotoWall(tester);
    expectPhotoWall(tester);
    final pending = Completer<MetaFieldSnapshots>();
    meta.pending.add(pending);
    addTearDown(() { if (!pending.isCompleted) pending.complete(meta.fields); });
    await replaceDetail(_copyValue(state.tmdb.detail!, reverseMaps: true)
        as Map<String, Object?>);
    await tester.pump();
    expectPhotoWall(tester);
    pending.complete(meta.fields);
    await tester.pumpAndSettle();
    expectPhotoWall(tester);
    expect(meta.calls, hasLength(1));
  }));

  for (final largeKind in ['episodes', 'source']) {
    testWidgets('large $largeKind keep external fields across unrelated notifications', _withImageClient((tester) async {
      if (largeKind == 'episodes') {
        seasonEpisodeCount = 65;
        payload = _detail(tv: true);
        await loadTmdb(tv: true);
        expect(state.tmdb.episodes, hasLength(65));
      } else {
        await loadTmdb();
        final source = _vod(extra: {
          ..._vod().extra,
          'large_fixture': <Object?>[for (var i = 0; i < 2200; i++) i],
        });
        state.seedDetailForTest(vod: source);
      }
      await pumpPage(tester);
      await showPhotoWall(tester);
      expectPhotoWall(tester);
      expect(meta.calls, hasLength(1));
      final held = Completer<MetaFieldSnapshots>();
      meta.pending.add(held);
      addTearDown(() { if (!held.isCompleted) held.complete(meta.fields); });
      state.notifyListeners();
      await tester.pump();
      expect(meta.calls, hasLength(1),
          reason: 'large-input fallback must not restart on unchanged AppState notification');
      expectPhotoWall(tester);
      held.complete(meta.fields);
      await tester.pumpAndSettle();
      expect(meta.calls, hasLength(1));
      expectPhotoWall(tester);
      var expectedCalls = 1;
      Future<void> expectChanged() async {
        state.notifyListeners();
        await tester.pumpAndSettle();
        expect(meta.calls, hasLength(++expectedCalls));
        expectPhotoWall(tester);
        state.notifyListeners();
        await tester.pumpAndSettle();
        expect(meta.calls, hasLength(expectedCalls));
      }
      if (largeKind == 'episodes') {
        state.tmdb.episodes[0] = const TmdbEpisode(
          number: 1, seasonNumber: 1, runtime: 56,
        );
        await expectChanged();
      } else {
        final values = state.detailResult!.list.single.extra['large_fixture'] as List;
        values[0] = 0.0;
        await expectChanged();
        values.setRange(0, 2, [values[1], values[0]]);
        await expectChanged();
      }
      final credits = state.tmdb.detail!['credits'] as Map;
      (credits['cast'] as List).first['name'] = 'Updated large cast';
      await expectChanged();
      state.fixtureTmdbConfig = state.fixtureTmdbConfig.copyWith(
        imageBase: 'https://fixture.invalid/large-images',
      );
      state.notifyListeners();
      await tester.pumpAndSettle();
      expect(meta.calls, hasLength(++expectedCalls));
      expect(shown(tester).posterUrl, 'https://fixture.invalid/large-images/poster.png');
    }));
  }

  testWidgets('meaningful in-place nested detail edits refresh external fields', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    await showPhotoWall(tester);
    meta.fields = _externalFields(tag: 'changed');
    final cast = (state.tmdb.detail!['credits'] as Map)['cast'] as List;
    (cast.first as Map)['name'] = 'Changed actor';
    state.tmdb.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(shown(tester).cast.first.name, 'Changed actor');
    expectPhotoWall(tester, externalTag: 'changed');
    expect(shown(tester).photoUrls, isNot(contains('https://fixture.invalid/external-0.png')));
  }));

  testWidgets('direct runtime stays stable when season episodes arrive while fields are pending',
      _withImageClient((tester) async {
    payload = _detail(tv: true)..['episode_run_time'] = [45];
    await loadTmdb(tv: true);
    expect(state.tmdb.episodes, hasLength(3));
    await pumpPage(tester);
    await showPhotoWall(tester);
    expectPhotoWall(tester);
    final beforeData = state.tmdb.detailData!;
    expect(beforeData.runtime, 45);
    final callsBefore = meta.calls.length;
    final held = Completer<MetaFieldSnapshots>();
    meta.pending.add(held);
    addTearDown(() { if (!held.isCompleted) held.complete(meta.fields); });
    state.tmdb.episodes[0] = const TmdbEpisode(
        number: 1, seasonNumber: 1, runtime: 55);
    state.tmdb.episodes[1] = const TmdbEpisode(
        number: 2, seasonNumber: 1, runtime: 55);
    state.tmdb.notifyListeners();
    await tester.pump();
    expect(state.tmdb.detailData!.runtime, 45);
    expect(meta.calls, hasLength(callsBefore + 1),
        reason: 'changed episode input must still trigger fresh resolution');
    final sections = tester.widget<TmdbDetailSections>(find.byType(TmdbDetailSections));
    expect(sections.data.runtime, 45);
    expect(sections.data.photoUrls, hasLength(36),
        reason: 'the visible wall cannot withdraw while its output runtime is unchanged');
    expectPhotoWall(tester);
    held.complete(_externalFields(tag: 'season-arrival'));
    await tester.pumpAndSettle();
    expectPhotoWall(tester, externalTag: 'season-arrival');
    expect(state.tmdb.detailData, same(beforeData),
        reason: 'unused fallback-runtime changes cannot replace equal presentation identity');
  }));
  testWidgets('episode runtime changes refresh resolver inputs and displayed runtime', _withImageClient((tester) async {
    payload = _detail(tv: true);
    await loadTmdb(tv: true);
    await pumpPage(tester);
    expect(shown(tester).runtime, 40);
    meta.fields = _externalFields(tag: 'changed');
    final episodes = state.tmdb.episodes;
    episodes[0] = const TmdbEpisode(number: 1, seasonNumber: 1, runtime: 55);
    episodes[1] = const TmdbEpisode(number: 2, seasonNumber: 1, runtime: 55);
    state.tmdb.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(meta.calls.last.tmdb!.runtime, 55);
    expect(shown(tester).runtime, 55);
    expect(shown(tester).photoUrls, contains('https://fixture.invalid/changed-0.png'));
    expect(tester.takeException(), isNull);
  }));

  testWidgets('image configuration changes refresh resolver inputs and displayed artwork', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    state.fixtureTmdbConfig = state.fixtureTmdbConfig.copyWith(
      imageBase: 'https://fixture.invalid/new-images',
      backdropBase: 'https://fixture.invalid/new-backdrops',
    );
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(meta.calls.last.tmdb!.posterUrl, 'https://fixture.invalid/new-images/poster.png');
    expect(shown(tester).posterUrl, 'https://fixture.invalid/new-images/poster.png');
    expect(tester.widget<TmdbDetailBackdrop>(find.byType(TmdbDetailBackdrop)).urls,
        ['https://fixture.invalid/new-backdrops/backdrop.png']);
  }));

  final sourceChanges = <String, Vod Function()>{
    'source overview': () => _vod(overview: 'Changed source overview'),
    'source poster': () => _vod(poster: 'https://fixture.invalid/changed-source.png'),
    'query year': () => _vod(year: '2025'),
    'query aliases': () => _vod(extra: {'type_name': '电影', 'original_title': 'Changed original'}),
    'query type hint': () => _vod(extra: {'type_name': '电视剧', 'original_title': 'Source original'}),
    'nested source value': () => _vod(extra: {'type_name': '电影', 'original_title': 'Source original', 'nested': {'number': 2, 'order': ['first', 'second']}}),
    'source numeric type': () => _vod(extra: {'type_name': '电影', 'original_title': 'Source original', 'nested': {'number': 1.0, 'order': ['first', 'second']}}),
    'source list order': () => _vod(extra: {'type_name': '电影', 'original_title': 'Source original', 'nested': {'number': 1, 'order': ['second', 'first']}}),
  };
  for (final entry in sourceChanges.entries) {
    testWidgets('external fields refresh for changed ${entry.key}', _withImageClient((tester) async {
      await loadTmdb();
      await pumpPage(tester);
      meta.fields = _externalFields(tag: 'changed');
      state.seedDetailForTest(vod: entry.value());
      await tester.pumpAndSettle();
      expect(meta.calls, hasLength(2));
      expect(shown(tester).photoUrls, contains('https://fixture.invalid/changed-0.png'));
      expect(shown(tester).photoUrls, isNot(contains('https://fixture.invalid/external-0.png')));
      expect(tester.takeException(), isNull);
    }));
  }

  testWidgets('mutable source snapshots refresh external fields after nested edits', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    meta.fields = _externalFields(tag: 'changed');
    final nested = state.selectedVod!.extra['nested'] as Map;
    nested['number'] = 2;
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(shown(tester).photoUrls, contains('https://fixture.invalid/changed-0.png'));
    expect(tester.takeException(), isNull);
  }));

  testWidgets('numeric detail type changes refresh external fields', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    meta.fields = _externalFields(tag: 'changed');
    state.tmdb.detail!['runtime'] = 100.0;
    state.tmdb.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(shown(tester).runtime, 100);
    expect(shown(tester).photoUrls, contains('https://fixture.invalid/changed-0.png'));
  }));

  testWidgets('nested detail list order changes refresh external fields', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    meta.fields = _externalFields(tag: 'changed');
    final credits = state.tmdb.detail!['credits'] as Map;
    credits['cast'] = (credits['cast'] as List).reversed.toList();
    state.tmdb.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(shown(tester).cast.map((p) => p.name), ['Actor B', 'Actor A']);
    expect(shown(tester).photoUrls, contains('https://fixture.invalid/changed-0.png'));
  }));

  testWidgets('pipeline and override changes refresh the real detail presentation', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    state.pipeline = state.pipeline.withRule(state.pipeline.ruleOf(MetaField.title)
        .copyWith(order: [MetaSourceKind.source, MetaSourceKind.tmdb]));
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(shown(tester).title, 'Source movie');
    final pinned = MetaIdentity.of(MetaSourceKind.bangumi, TmdbMediaType.movie, 99)!;
    const pinnedData = TmdbDetailData(title: 'Pinned movie', rating: 7.8,
        ratingSourceLabel: 'Bangumi', mediaType: TmdbMediaType.movie);
    meta.fields = MetaFieldSnapshots(
      providers: {MetaSourceKind.bangumi: pinnedData},
      primary: ExternalDetail(identity: pinned, data: pinnedData),
      pinnedKind: MetaSourceKind.bangumi,
    );
    state.overrides.pin(_vod().vodId, pinned);
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(3));
    expect(meta.calls.last.pinned!.key, 'bangumi:movie:99');
    expect(shown(tester).title, 'Pinned movie');
  }));

  testWidgets('matched identity changes refresh resolver inputs and real TMDB presentation', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    meta.fields = _externalFields(tag: 'changed');
    state.tmdb.clear();
    payload = _detail(id: 43)..['title'] = 'Replacement TMDB movie';
    await loadTmdb(id: 43);
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(meta.calls.last.tmdbIdentity!.key, 'tmdb:movie:43');
    expect(shown(tester).tmdbId, 43);
    expect(shown(tester).title, 'Replacement TMDB movie');
    expect(shown(tester).photoUrls, contains('https://fixture.invalid/changed-0.png'));
    expect(tester.takeException(), isNull);
  }));

  testWidgets('source ownership changes remove the previous TMDB presentation', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    expect(shown(tester).title, 'TMDB movie');
    meta.fields = const MetaFieldSnapshots();
    payload = _detail(id: 43)..['title'] = 'Unowned TMDB movie';
    await state.tmdb.loadForVod(_vod(id: 'another-vod', title: 'Another source'),
        siteKey: state.site.key, lines: const [],
        knownIdentity: TmdbIdentity.of(TmdbMediaType.movie, 43)!);
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    expect(meta.calls.last.tmdb, isNull);
    expect(shown(tester).title, 'Source movie');
    expect(find.text('TMDB movie'), findsNothing);
  }));

  testWidgets('equivalent source replacement preserves an immutable ratings snapshot', _withImageClient((tester) async {
    await loadTmdb();
    await pumpPage(tester);
    await showPhotoWall(tester);
    expect(find.text('Bangumi 7.5'), findsOneWidget);
    meta.ratings[MetaSourceKind.bangumi] = 1.1;
    state.seedDetailForTest(vod: _vod());
    await tester.pumpAndSettle();
    expect(meta.ratingQueries, hasLength(1));
    expect(find.text('Bangumi 7.5'), findsOneWidget);
    expect(find.text('Bangumi 1.1'), findsNothing);
    expectPhotoWall(tester);
  }));

  testWidgets('missing metadata keeps the real header and empty ratings safe', _withImageClient((tester) async {
    state.fixtureTmdbConfig = state.fixtureTmdbConfig.copyWith(enabled: false, apiKey: '');
    meta.fields = const MetaFieldSnapshots();
    meta.ratings = {};
    await pumpPage(tester);
    expect(shown(tester).title, 'Source movie');
    expect(find.byKey(const ValueKey('detail-pipeline-rating-douban')), findsNothing);
    expect(find.byKey(const ValueKey('detail-external-rating')), findsNothing);
    expect(tester.takeException(), isNull);
  }));

  testWidgets('replaced and popped routes reject late external field results', _withImageClient((tester) async {
    state.fixtureTmdbConfig = state.fixtureTmdbConfig.copyWith(enabled: false, apiKey: '');
    final first = Completer<MetaFieldSnapshots>();
    final second = Completer<MetaFieldSnapshots>();
    meta.pending.addAll([first, second]);
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(home: const Scaffold(body: Text('Launcher'))));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push<void>(MaterialPageRoute<void>(
      builder: (_) => DetailPage(state: state, vod: _vod()),
    )));
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(1));
    final next = _vod(id: 'replacement-vod', title: 'Replacement source');
    state.seedDetailForTest(vod: next);
    unawaited(navigator.pushReplacement<void, void>(MaterialPageRoute<void>(
      builder: (_) => DetailPage(state: state, vod: next),
    )));
    await tester.pumpAndSettle();
    expect(meta.calls, hasLength(2));
    first.complete(_externalFields(tag: 'stale'));
    await tester.pumpAndSettle();
    expect(shown(tester).photoUrls, isNot(contains('https://fixture.invalid/stale-0.png')));
    navigator.pop();
    await tester.pumpAndSettle();
    second.complete(_externalFields(tag: 'disposed'));
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsNothing);
    expect(find.text('Launcher'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }));
}
