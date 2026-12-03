import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/external_detail_meta.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/detail_rating_service.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/detail_test_seams.dart';
import 'support/temp_dirs.dart';
import 'support/test_fonts.dart';

const _rapidConfig = TmdbConfig(
  apiKey: 'fixture-key',
  apiBase: 'https://rapid-tmdb.fixture.invalid/3',
  imageBase: 'https://rapid-images.fixture.invalid/images',
  backdropBase: 'https://rapid-images.fixture.invalid/backdrops',
  disabledSites: [],
);

Vod rapidVod(String id, {String remarks = 'Original source remarks',
    Object nested = 1}) => Vod(
  vodId: id,
  vodName: 'Source $id',
  vodContent: 'Source overview $id',
  vodYear: '2024',
  vodRemarks: remarks,
  extra: {
    'type_name': '电影',
    'media_type': 'movie',
    'tmdb_id': id == 'a' ? 42 : 84,
    'source_nested': {'value': nested, 'ordered': ['first', 'second']},
  },
);

Map<String, Object?> _rapidDetail(int id, int castCount) => {
  'id': id,
  'media_type': 'movie',
  'title': 'TMDB $id',
  'overview': 'TMDB overview $id',
  'vote_average': 8.0,
  'runtime': 100,
  'release_date': '2024-01-01',
  'genres': [{'id': 1, 'name': 'Drama'}],
  'credits': {
    'cast': [
      for (var i = 0; i < castCount; i++)
        {'id': id * 1000 + i, 'name': 'Actor $id-$i', 'order': i},
    ],
    'crew': <Object?>[],
  },
  'images': {
    'posters': [
      {'file_path': '/poster-$id.png', 'width': 600, 'height': 900},
    ],
    'backdrops': [
      {'file_path': '/backdrop-$id.png', 'width': 1600, 'height': 900},
    ],
    'stills': [
      for (var i = 0; i < 12; i++)
        {'file_path': '/still-$id-$i.png', 'width': 1600, 'height': 900},
    ],
  },
  'videos': {'results': <Object?>[]},
  'recommendations': {'results': <Object?>[]},
  'similar': {'results': <Object?>[]},
};

MetaFieldSnapshots rapidFields(String id, {String tag = 'base'}) {
  final photos = [
    for (var i = 0; i < 24; i++)
      'https://rapid-images.fixture.invalid/external-$id-$tag-$i.png',
  ];
  final data = TmdbDetailData(
    mediaType: TmdbMediaType.movie,
    title: 'External $id',
    rating: 8.6,
    ratingSourceLabel: '豆瓣',
    photoUrls: photos,
    stillUrls: photos,
  );
  return MetaFieldSnapshots(
    providers: {MetaSourceKind.douban: data},
    primary: ExternalDetail(
      identity: MetaIdentity.of(MetaSourceKind.douban,
          TmdbMediaType.movie, id == 'a' ? 701 : 702)!,
      data: data,
    ),
  );
}

class RapidResolveCall {
  RapidResolveCall(this.query, this.source, this.tmdb, this.identity,
      this.pipeline, this.pinned);
  final MetaQuery query;
  final Vod source;
  final TmdbDetailData? tmdb;
  final MetaIdentity? identity;
  final MetaPipeline pipeline;
  final MetaIdentity? pinned;
  final result = Completer<MetaFieldSnapshots>();
}

class RapidMetadataProbe extends ExternalMetaService {
  RapidMetadataProbe() : super(enabled: () => true);
  final calls = <RapidResolveCall>[];
  final heldIds = <String>{};
  final responses = <String, MetaFieldSnapshots>{};

  void hold(String id) => heldIds.add(id);
  List<RapidResolveCall> pending(String id) => [
    for (final call in calls)
      if (call.source.vodId == id && !call.result.isCompleted) call,
  ];
  void completeCalls(Iterable<RapidResolveCall> calls,
      MetaFieldSnapshots fields) {
    for (final call in calls) {
      if (!call.result.isCompleted) call.result.complete(fields);
    }
  }
  void release(String id, MetaFieldSnapshots fields) {
    heldIds.remove(id);
    responses[id] = fields;
    completeCalls(pending(id), fields);
  }

  @override
  Future<MetaFieldSnapshots> resolveFields(MetaQuery query, {
    required Vod source,
    required MetaPipeline pipeline,
    TmdbDetailData? tmdb,
    MetaIdentity? tmdbIdentity,
    MetaIdentity? pinned,
  }) {
    final call = RapidResolveCall(query, source, tmdb, tmdbIdentity,
        pipeline, pinned);
    calls.add(call);
    if (!heldIds.contains(source.vodId)) {
      call.result.complete(responses[source.vodId] ?? rapidFields(source.vodId));
    }
    return call.result.future;
  }

  @override
  Future<Map<MetaSourceKind, double>> ratingsByTitle(MetaQuery query) async => {
    MetaSourceKind.douban: 8.6,
    MetaSourceKind.bangumi: 7.5,
  };
  @override
  Future<ExternalCommentPage> commentsByTitle(MetaQuery query, {
    int offset = 0, int limit = 5,
  }) async => const ExternalCommentPage();
}

class _HttpGate {
  _HttpGate(this.key);
  final String key;
  final result = Completer<http.Response>();
  bool claimed = false;
}

class RapidDetailWorkProbe {
  int projectionPasses = 0;
  int castRowVisits = 0;
  final sourceCountsAtBuild = <int>[];
  void reset() {
    projectionPasses = 0;
    castRowVisits = 0;
    sourceCountsAtBuild.clear();
  }
}

class _CountedRows extends ListBase<Object?> {
  _CountedRows(this.rows, this.probe);
  final List<Object?> rows;
  final RapidDetailWorkProbe probe;
  @override
  int get length => rows.length;
  @override
  set length(int value) => rows.length = value;
  @override
  Object? operator [](int index) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      probe.castRowVisits++;
    }
    return rows[index];
  }
  @override
  void operator []=(int index, Object? value) => rows[index] = value;
}

class _CountedDetail extends MapBase<String, Object?> {
  _CountedDetail(Map<String, Object?> value, this.probe)
      : valuesMap = Map<String, Object?>.of(value) {
    final credits = value['credits'];
    if (credits is Map && credits['cast'] is List) {
      valuesMap['credits'] = <String, Object?>{
        ...credits.cast<String, Object?>(),
        'cast': _CountedRows((credits['cast'] as List).cast<Object?>(), probe),
      };
    }
  }
  final Map<String, Object?> valuesMap;
  final RapidDetailWorkProbe probe;
  @override
  Object? operator [](Object? key) {
    if (key == 'aggregate_credits' &&
        SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      probe.projectionPasses++;
    }
    return valuesMap[key];
  }
  @override
  void operator []=(String key, Object? value) => valuesMap[key] = value;
  @override
  Iterable<String> get keys => valuesMap.keys;
  @override
  Iterable<MapEntry<String, Object?>> get entries => valuesMap.entries;
  @override
  void clear() => valuesMap.clear();
  @override
  Object? remove(Object? key) => valuesMap.remove(key);
}

class _ObservedTmdbService extends TmdbService {
  _ObservedTmdbService({required super.config, required super.client,
      required this.probe});
  final RapidDetailWorkProbe probe;
  @override
  Future<Map<String, Object?>> detail(TmdbItem item, {
    bool includeRelated = true, bool refresh = false,
    TmdbCancellationToken? cancel,
  }) async => _CountedDetail(await super.detail(item,
      includeRelated: includeRelated, refresh: refresh, cancel: cancel), probe);
}

class RapidDetailState extends AppState {
  RapidDetailState(Directory directory, {
    required http.Client sourceClient,
    required TmdbService tmdbService,
    required RapidMetadataProbe meta,
    required this.recommendations,
    required this.probe,
    required this.sourceCount,
  }) : super(
    paths: AppPaths.resolve(overrides: {
      'config': '${directory.path}/config',
      'data': '${directory.path}/data',
      'cache': '${directory.path}/cache',
      'state': '${directory.path}/state',
    }),
    log: MemoryOnlyLogService(),
    httpClient: sourceClient,
    tmdbService: tmdbService,
    externalMetaService: meta,
    externalPlayerDetector: () => [],
    warmAutoRoutes: false,
  );
  final DetailRecommendationDependencies recommendations;
  final RapidDetailWorkProbe probe;
  final int Function() sourceCount;
  final loads = <Future<void>>[];
  TmdbConfig fixtureTmdbConfig = _rapidConfig;
  @override
  TmdbConfig get tmdbConfig => fixtureTmdbConfig;
  final fixtureRatings = DetailRatingService(
    douban: ({required title, required mediaType, required year}) async => 8.6,
    imdbEnabled: () => false,
  );
  @override
  DetailRecommendationDependencies get recommendationDependencies => recommendations;
  @override
  DetailRatingService get detailRatingService => fixtureRatings;
  @override
  List<VodPlayLine> playLinesOf(Vod vod) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      probe.sourceCountsAtBuild.add(sourceCount());
    }
    return super.playLinesOf(vod);
  }
  @override
  Future<void> loadDetail(Vod vod, {
    SiteService? serviceOverride, Site? siteOverride,
  }) {
    final pending = super.loadDetail(vod,
        serviceOverride: serviceOverride, siteOverride: siteOverride);
    loads.add(pending);
    return pending;
  }
}

class RapidImageProbe {
  final requests = <Uri>[];
  Completer<List<int>>? heldBytes;
  int completions = 0;
  static final pixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );
  void hold() => heldBytes = Completer<List<int>>();
  void release() {
    final held = heldBytes;
    if (held != null && !held.isCompleted) held.complete(pixel);
  }
  Future<List<int>> bytes() async {
    final result = await (heldBytes?.future ?? Future.value(pixel));
    completions++;
    return result;
  }
}

class _ImageClient implements HttpClient {
  _ImageClient(this.probe);
  final RapidImageProbe probe;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    probe.requests.add(url);
    return _ImageRequest(probe);
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
class _ImageRequest implements HttpClientRequest {
  _ImageRequest(this.probe);
  final RapidImageProbe probe;
  @override
  final HttpHeaders headers = _ImageHeaders();
  @override
  Future<HttpClientResponse> close() async => _ImageResponse(probe);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
class _ImageHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
class _ImageResponse extends Stream<List<int>> implements HttpClientResponse {
  _ImageResponse(this.probe);
  final RapidImageProbe probe;
  @override
  int get statusCode => 200;
  @override
  int get contentLength => RapidImageProbe.pixel.length;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData, {
    Function? onError, void Function()? onDone, bool? cancelOnError,
  }) => Stream<List<int>>.fromFuture(probe.bytes()).listen(onData,
      onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class RapidDetailFixture {
  RapidDetailFixture(this.directory, {int castCount = 2}) {
    sourceClient = MockClient((request) async {
      final id = request.url.queryParameters['ids'];
      if (id == null) return _response({'class': [], 'list': []});
      sourceRequests.add(id);
      final gate = _claim(_sourceGates, id);
      if (gate != null) return gate.result.future;
      return sourceResponse(sourceValues[id] ?? rapidVod(id));
    });
    tmdbClient = MockClient((request) async {
      if (request.url.path.endsWith('/videos')) return _response({'results': []});
      final id = int.tryParse(request.url.pathSegments.last);
      if (id == null) return _response({'results': []});
      tmdbRequests.add(id);
      final gate = _claim(_tmdbGates, '$id');
      if (gate != null) return gate.result.future;
      return _response(_rapidDetail(id, castCount));
    });
    recommendations = DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {
        for (final row in RecommendationRow.values)
          row: (_) async => const RecommendationPage(),
      },
    );
    late RapidDetailState currentState;
    service = _ObservedTmdbService(config: () => currentState.tmdbConfig,
        client: tmdbClient, probe: work);
    state = RapidDetailState(directory, sourceClient: sourceClient,
        tmdbService: service, meta: meta, recommendations: recommendations,
        probe: work, sourceCount: () => sourceRequests.length);
    currentState = state;
  }
  final Directory directory;
  late final MockClient sourceClient;
  late final MockClient tmdbClient;
  late final TmdbService service;
  late final RapidDetailState state;
  late final DetailRecommendationDependencies recommendations;
  final meta = RapidMetadataProbe();
  final work = RapidDetailWorkProbe();
  final images = RapidImageProbe();
  final navigator = GlobalKey<NavigatorState>();
  final sourceRequests = <String>[];
  final tmdbRequests = <int>[];
  final sourceValues = <String, Vod>{};
  final _sourceGates = <_HttpGate>[];
  final _tmdbGates = <_HttpGate>[];

  static _HttpGate? _claim(List<_HttpGate> gates, String key) {
    for (final gate in gates) {
      if (gate.key == key && !gate.claimed && !gate.result.isCompleted) {
        gate.claimed = true;
        return gate;
      }
    }
    return null;
  }
  static http.Response _response(Object body) => http.Response(
    jsonEncode(body), 200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  static http.Response sourceResponse(Vod vod) => _response({'list': [vod.toJson()]});
  void holdSource(String id) => _sourceGates.add(_HttpGate(id));
  void completeSource(String id, Vod value) {
    sourceValues[id] = value;
    for (final gate in _sourceGates.where((gate) => gate.key == id)) {
      if (!gate.result.isCompleted) gate.result.complete(sourceResponse(value));
    }
  }
  void holdTmdb(int id) => _tmdbGates.add(_HttpGate('$id'));
  void completeTmdb(int id) {
    for (final gate in _tmdbGates.where((gate) => gate.key == '$id')) {
      if (!gate.result.isCompleted) gate.result.complete(_response(_rapidDetail(id, 2)));
    }
  }
  Future<void> bootstrap() async {
    await state.bootstrap();
    expect(state.database, isNotNull,
        reason: 'real AppState.loadDetail requires its isolated TMDB identity database');
    expect(await state.importConfig('''
      {"sites":[{"key":"rapid-source","name":"Fixture source","type":1,"api":"https://rapid-source.fixture.invalid/vod"}]}
    '''), isTrue);
    expect(state.externalMetaEnabled, isTrue);
    expect(state.selectedSite?.key, 'rapid-source');
    expect(state.siteService, isNotNull);
  }
  Future<void> mount(WidgetTester tester) => tester.pumpWidget(MaterialApp(
    navigatorKey: navigator,
    theme: buildAppTheme(Brightness.dark),
    home: const Scaffold(body: Text('Rapid fixture home')),
  ));
  Future<void> push(WidgetTester tester, Vod vod, {bool replace = false}) async {
    final route = MaterialPageRoute<void>(builder: (_) => DetailPage(state: state, vod: vod));
    if (replace) {
      unawaited(navigator.currentState!.pushReplacement<void, void>(route));
    } else {
      unawaited(navigator.currentState!.push<void>(route));
    }
    await tester.pump();
  }
  Future<void> finishLoads(WidgetTester tester) async {
    await tester.runAsync(() => Future.wait(state.loads));
    await tester.pump();
  }
  Future<void> settle(WidgetTester tester) async {
    await finishLoads(tester);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
  TmdbDetailData header(WidgetTester tester) =>
      tester.widget<TmdbDetailHeader>(find.byType(TmdbDetailHeader)).data;
  Future<void> showPhotos(WidgetTester tester) async {
    final photos = find.byKey(const ValueKey('tmdb-section-photos'));
    final scroll = find.byType(CustomScrollView).first;
    final viewport = find.descendant(of: scroll, matching: find.byType(Viewport)).first;
    for (var i = 0; i < 8; i++) {
      if (photos.evaluate().isNotEmpty &&
          tester.getRect(viewport).overlaps(tester.getRect(photos))) {
        return;
      }
      await tester.drag(find.descendant(of: scroll,
          matching: find.byType(Scrollable)).first, const Offset(0, -150));
      await tester.pumpAndSettle();
    }
    fail('The actual detail photo wall did not scroll into view');
  }
  void releaseAll() {
    for (final gate in _sourceGates) {
      if (!gate.result.isCompleted) {
        gate.result.complete(sourceResponse(sourceValues[gate.key] ?? rapidVod(gate.key)));
      }
    }
    for (final gate in _tmdbGates) {
      if (!gate.result.isCompleted) {
        gate.result.complete(_response(_rapidDetail(int.parse(gate.key), 2)));
      }
    }
    for (final call in meta.calls) {
      if (!call.result.isCompleted) call.result.complete(rapidFields(call.source.vodId));
    }
    images.release();
  }
  void dispose() {
    state.fixtureRatings.close();
    state.tmdb.dispose();
    state.dispose();
    recommendations.close();
    recommendations.feedback.dispose();
    sourceClient.close();
    tmdbClient.close();
    deleteTempDirBestEffortSync(directory);
  }
}

WidgetTesterCallback rapidDetailTest(
  Future<void> Function(WidgetTester, RapidDetailFixture) body, {
  int castCount = 2,
}) => (tester) async {
  final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('rapid-detail-production-path-'));
  final fixture = RapidDetailFixture(directory!, castCount: castCount);
  final previous = debugNetworkImageHttpClientProvider;
  debugNetworkImageHttpClientProvider = () => _ImageClient(fixture.images);
  tester.view.physicalSize = const Size(1400, 2000);
  tester.view.devicePixelRatio = 1;
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
  try {
    await tester.runAsync(fixture.bootstrap);
    await body(tester, fixture);
  } finally {
    fixture.releaseAll();
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.finishLoads(tester);
      fixture.dispose();
    } finally {
      debugNetworkImageHttpClientProvider = previous;
      tester.view.reset();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
  }
};

class _ReplaceBeforeDetailPostFrame extends StatefulWidget {
  const _ReplaceBeforeDetailPostFrame({required this.fixture, this.replace = true});
  final RapidDetailFixture fixture;
  final bool replace;
  @override
  State<_ReplaceBeforeDetailPostFrame> createState() => _ReplaceBeforeDetailPostFrameState();
}
class _ReplaceBeforeDetailPostFrameState extends State<_ReplaceBeforeDetailPostFrame> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = MaterialPageRoute<void>(builder: (_) => Scaffold(
        body: Text(widget.replace ? 'Replacement shell' : 'Covering shell')));
      if (widget.replace) {
        unawaited(widget.fixture.navigator.currentState!.pushReplacement<void, void>(route));
      } else {
        unawaited(widget.fixture.navigator.currentState!.push<void>(route));
      }
    });
  }
  @override
  Widget build(BuildContext context) => DetailPage(state: widget.fixture.state, vod: rapidVod('a'));
}

void main() {
  setUpAll(loadFixtureFonts);

  testWidgets('large retained detail does not replay conversion in its first shell before source dispatch',
      rapidDetailTest((tester, fixture) async {
    final vod = rapidVod('a');
    await tester.runAsync(() => fixture.state.loadDetail(vod));
    final warm = fixture.state.tmdb.detailData!;
    expect(warm.cast, hasLength(512));
    expect(warm.photoUrls, hasLength(12));
    fixture.state.clearDetail();
    fixture.work.reset();
    final sourceCount = fixture.sourceRequests.length;
    await fixture.mount(tester);
    late final ({int sourceCount, int projections, int castRows,
        List<int> buildSourceCounts, int pageElements}) firstBuild;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      firstBuild = (
        sourceCount: fixture.sourceRequests.length,
        projections: fixture.work.projectionPasses,
        castRows: fixture.work.castRowVisits,
        buildSourceCounts: List<int>.of(fixture.work.sourceCountsAtBuild),
        pageElements: find.byType(DetailPage, skipOffstage: false).evaluate().length,
      );
    });
    await fixture.push(tester, vod);
    expect(firstBuild.pageElements, 1);
    expect(firstBuild.sourceCount, sourceCount,
        reason: 'the sample runs after the actual first build, before the page load callback');
    expect(firstBuild.buildSourceCounts, isNotEmpty);
    expect(firstBuild.buildSourceCounts.every((count) => count == sourceCount), isTrue,
        reason: 'only persistentCallbacks work from the first shell is sampled');
    expect(firstBuild.castRows, lessThanOrEqualTo(4 * warm.cast.length),
        reason: 'semantic checks have a bounded actual-row budget, not just zero conversions');
    expect(firstBuild.projections, 0,
        reason: 'a warm unchanged rich detail must not replay the real fromDetail cast conversion');
    fixture.state.log.info(
      'rapid-detail-work projections=${firstBuild.projections} '
      'castRows=${firstBuild.castRows} beforeSource=$sourceCount',
      scope: 'test',
    );
    await fixture.settle(tester);
    expect(fixture.header(tester).title, 'TMDB 42');
    expect(fixture.header(tester).photoUrls, contains(
        'https://rapid-images.fixture.invalid/images/still-42-0.png'));
    fixture.work.reset();
    await tester.pump();
    await tester.pump();
    expect(fixture.work.castRowVisits, 0,
        reason: 'quiet draws must not replay unchanged rich detail work');
    fixture.work.reset();
    fixture.state.notifyListeners();
    await tester.pump();
    expect(fixture.work.sourceCountsAtBuild, isNotEmpty,
        reason: 'the budget is checked on a real dirty rebuild');
    expect(fixture.work.projectionPasses, 0);
    expect(fixture.work.castRowVisits, lessThanOrEqualTo(4 * warm.cast.length),
        reason: 'equal rich data stays bounded even on a real notification');
  }, castCount: 512));

  testWidgets('large retained detail still refreshes genuine in-place cast changes',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.settle(tester);
    expect(fixture.header(tester).cast, hasLength(512));
    final credits = fixture.state.tmdb.detail!['credits'] as Map;
    final cast = credits['cast'] as List;
    (cast.first as Map)['name'] = 'Changed actual cast row';
    fixture.work.reset();
    fixture.state.notifyListeners();
    await tester.pump();
    expect(fixture.header(tester).cast.first.name, 'Changed actual cast row');
    expect(fixture.work.projectionPasses, greaterThan(0),
        reason: 'genuine mutable input changes must still rebuild the actual projection');
    expect(fixture.work.castRowVisits, greaterThanOrEqualTo(512),
        reason: 'the counter records actual rows visited, not just a getter call');
    await fixture.settle(tester);
    expect(fixture.header(tester).cast.first.name, 'Changed actual cast row');
  }, castCount: 512));

  testWidgets('detail replaced before its first postframe does not dispatch abandoned source work',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    final before = fixture.sourceRequests.length;
    unawaited(fixture.navigator.currentState!.push<void>(MaterialPageRoute<void>(
      builder: (_) => _ReplaceBeforeDetailPostFrame(fixture: fixture),
    )));
    await tester.pump();
    await fixture.finishLoads(tester);
    await tester.pumpAndSettle();
    expect(find.text('Replacement shell'), findsOneWidget);
    expect(fixture.sourceRequests.skip(before), isEmpty,
        reason: 'the real route was replaced before DetailPage dispatched its postframe load');
    expect(tester.takeException(), isNull);
  }));

  testWidgets('detail covered before its first postframe loads once when current again',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    final before = fixture.sourceRequests.length;
    unawaited(fixture.navigator.currentState!.push<void>(MaterialPageRoute<void>(
      builder: (_) => _ReplaceBeforeDetailPostFrame(fixture: fixture, replace: false),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Covering shell'), findsOneWidget);
    expect(fixture.sourceRequests.skip(before), isEmpty);
    expect(find.byType(DetailPage, skipOffstage: false), findsOneWidget);
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await fixture.finishLoads(tester);
    await tester.pumpAndSettle();
    expect(fixture.sourceRequests.skip(before), ['a'],
        reason: 'a still-mounted page must dispatch exactly once after becoming current');
    expect(fixture.header(tester).title, 'TMDB 42');
    expect(tester.takeException(), isNull);
  }));

  testWidgets('late source and TMDB completion after pop alone cannot recreate detail UI',
      rapidDetailTest((tester, fixture) async {
    fixture.holdSource('a');
    fixture.holdTmdb(42);
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await tester.pump();
    expect(fixture.sourceRequests, contains('a'));
    expect(fixture.tmdbRequests, contains(42));
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsNothing);
    final pageOwnedMetadataCalls = fixture.meta.calls.length;
    final buildReads = fixture.work.sourceCountsAtBuild.length;
    fixture.completeSource('a', rapidVod('a', remarks: 'Late popped source'));
    fixture.completeTmdb(42);
    await fixture.settle(tester);
    expect(find.byType(DetailPage), findsNothing);
    expect(find.text('Rapid fixture home'), findsOneWidget);
    expect(fixture.meta.calls, hasLength(pageOwnedMetadataCalls),
        reason: 'late shared results must not reattach the popped page resolver');
    expect(fixture.work.sourceCountsAtBuild, hasLength(buildReads),
        reason: 'detached page listeners cannot cause any new detail build');
    expect(tester.takeException(), isNull);
  }));

  for (final leave in ['pop', 'replacement']) {
    testWidgets('late source and TMDB completion after rapid $leave cannot resurrect the old detail',
        rapidDetailTest((tester, fixture) async {
      fixture.holdSource('a');
      fixture.holdTmdb(42);
      await fixture.mount(tester);
      await fixture.push(tester, rapidVod('a'));
      await tester.pump();
      expect(fixture.sourceRequests, contains('a'));
      expect(fixture.tmdbRequests, contains(42));
      if (leave == 'pop') {
        fixture.navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.text('Rapid fixture home'), findsOneWidget);
      }
      await fixture.push(tester, rapidVod('b'), replace: leave == 'replacement');
      // Only B is allowed to settle while A's transport responses remain held.
      await tester.runAsync(() => fixture.state.loads.last);
      await tester.pumpAndSettle();
      expect(fixture.header(tester).title, 'TMDB 84');
      fixture.completeSource('a', rapidVod('a', remarks: 'Late old source'));
      fixture.completeTmdb(42);
      await fixture.settle(tester);
      expect(fixture.state.detailRequestVodId, 'b');
      expect(fixture.state.detailResult!.list.single.vodId, 'b');
      expect(fixture.state.tmdb.identity, TmdbIdentity.of(TmdbMediaType.movie, 84));
      expect(fixture.header(tester).title, 'TMDB 84');
      expect(find.text('TMDB 42'), findsNothing);
      expect(tester.takeException(), isNull);
    }));
  }
}
