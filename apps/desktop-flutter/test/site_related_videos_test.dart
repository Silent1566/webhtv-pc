import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_override.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/douban_recommendation_service.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/detail_test_seams.dart';
import 'tmdb_source_state_test.dart'
    show SourceClient, sourceState, sourceVod, sourceDetail;

const _douban = TmdbVideo(
  id: 'douban',
  key: '111',
  site: 'Douban',
  name: '豆瓣预告',
  type: 'Trailer',
);
const _tmdbJson = {
  'id': 'tmdb',
  'key': 'abcdefghijk',
  'site': 'YouTube',
  'name': 'TMDB 预告',
  'type': 'Trailer',
};

class _Meta extends ExternalMetaService {
  _Meta() : super(enabled: () => false);
  final queries = <MetaQuery>[];
  final pins = <MetaIdentity?>[];
  final pending = <Completer<List<TmdbVideo>>>[];
  final mdbRequests = <String>[];

  @override
  Future<List<TmdbVideo>> mdblistVideos({
    TmdbIdentity? identity,
    Vod? source,
    String imdbId = '',
    bool? isTv,
  }) async {
    mdbRequests.add(identity?.key ?? source?.vodId ?? '');
    return const [TmdbVideo(
      id: 'mdb', key: 'WKuZJjPSLXQ', site: 'YouTube', name: 'MDBList 预告', type: 'Trailer',
    )];
  }

  @override
  Future<List<TmdbVideo>> doubanVideos(
    MetaQuery query, {
    MetaIdentity? pinned,
  }) {
    queries.add(query);
    pins.add(pinned);
    final request = Completer<List<TmdbVideo>>();
    pending.add(request);
    return request.future;
  }
}

class _State extends AppState {
  _State(AppPaths paths, this.videoState, this.meta)
    : super(paths: paths, log: MemoryOnlyLogService());
  TmdbState videoState;
  final _Meta meta;
  bool enabled = true;
  MetaPipeline pipeline = MetaPipeline.defaults;
  final overrides = MetaOverrideStore();
  Site site = Site(key: 'site', name: '测试站', type: 1, api: 'https://site.test');
  final siteSearches = <(Site, String, bool)>[];

  @override
  Future<SiteResult?> search(
    Site site, {
    required String keyword,
    int page = 1,
    bool quick = false,
  }) async {
    siteSearches.add((site, keyword, quick));
    return SiteResult(list: const []);
  }

  @override
  TmdbState get tmdb => videoState;
  @override
  ExternalMetaService get externalMetaService => meta;
  @override
  bool get externalMetaEnabled => enabled;
  @override
  MetaPipeline get metaPipeline => pipeline;
  @override
  MetaOverrideStore get metaOverrides => overrides;
  @override
  Site? get selectedSite => site;
  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}

  void change({
    List<MetaSourceKind>? order,
    MetaFieldMode? mode,
    bool? enabled,
  }) {
    if (enabled != null) this.enabled = enabled;
    if (order != null || mode != null) {
      pipeline = pipeline.withRule(
        pipeline.ruleOf(MetaField.videos).copyWith(order: order, mode: mode),
      );
    }
    notifyListeners();
  }
}

void main() {
  late Directory directory;
  late _State state;
  late _Meta meta;
  late TmdbState tmdb;
  final vod = Vod(vodId: 'source-vod', vodName: '本站作品', vodYear: '2024');

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('site-related-videos-');
    final paths = AppPaths.resolve(
      overrides: {
        'config': directory.path,
        'data': directory.path,
        'cache': '${directory.path}/cache',
        'state': '${directory.path}/logs',
      },
    );
    meta = _Meta();
    tmdb = sourceState(SourceClient());
    state = _State(paths, tmdb, meta);
  });
  tearDown(() async {
    state.dispose();
    tmdb.dispose();
    meta.close();
    await directory.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, {Vod? current}) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(state: state, vod: current ?? vod),
      ),
    );
    await tester.pump();
  }

  Future<List<String>> names(WidgetTester tester) async {
    final sections = find.byType(TmdbDetailSections);
    for (var i = 0; i < 16 && sections.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
      await tester.pump();
    }
    return tester
        .widget<TmdbDetailSections>(sections)
        .videos
        .map((v) => v.name)
        .toList();
  }

  testWidgets('MDBList 视频优先时命中不再请求豆瓣，停用后清除', (tester) async {
    state.change(
      order: [MetaSourceKind.mdblist, MetaSourceKind.douban],
      mode: MetaFieldMode.priority,
    );
    await pump(tester);
    await tester.pump();
    expect(await names(tester), ['MDBList 预告']);
    expect(meta.mdbRequests, [vod.vodId]);
    expect(meta.queries, isEmpty);
    state.change(enabled: false);
    await tester.pump();
    expect(await names(tester), isEmpty);
  });

  SourceClient priorityClient({required bool tmdbFirst}) {
    state.change(
      order: tmdbFirst
          ? [MetaSourceKind.tmdb, MetaSourceKind.douban]
          : [MetaSourceKind.douban, MetaSourceKind.tmdb],
      mode: MetaFieldMode.priority,
    );
    final client = SourceClient();
    tmdb.dispose();
    tmdb = sourceState(
      client,
      config: () => const TmdbConfig(apiKey: 'key'),
      deferVideoRequests: () {
        final rule = state.pipeline.ruleOf(MetaField.videos);
        return state.enabled &&
            rule.mode == MetaFieldMode.priority &&
            rule.order.firstOrNull == MetaSourceKind.douban;
      },
    );
    state.videoState = tmdb;
    return client;
  }

  Future<void> loadMissingVideos() => tmdb.loadForVod(
    sourceVod(
      complete: [
        'core',
        'credits',
        'images',
        'external_ids',
        'recommendations',
        'similar',
      ],
    ),
    siteKey: 'site',
  );

  Future<void> loadTmdb() => tmdb.loadForVod(
    sourceVod(
      detail: {
        ...sourceDetail(),
        'videos': {
          'results': [_tmdbJson],
        },
      },
    ),
    siteKey: 'site',
  );

  testWidgets(
    'unmatched site detail independently loads videos with manual Douban identity',
    (tester) async {
      final pin = MetaIdentity.of(
        MetaSourceKind.douban,
        TmdbMediaType.movie,
        123,
      )!;
      state.overrides.pin(vod.vodId, pin);
      await pump(tester);
      expect(meta.queries, hasLength(1));
      expect(meta.queries.single.title, '本站作品');
      expect(meta.queries.single.year, 2024);
      expect(meta.pins.single, pin);
      meta.pending.single.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['豆瓣预告']);
    },
  );

  testWidgets(
    'TMDB videos remain visible while Douban loads and final order follows settings',
    (tester) async {
      await loadTmdb();
      await pump(tester);
      expect(await names(tester), ['TMDB 预告']);
      expect(meta.pending, hasLength(1));
      meta.pending.single.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['豆瓣预告', 'TMDB 预告']);
      state.change(order: [MetaSourceKind.tmdb, MetaSourceKind.douban]);
      await tester.pump();
      if (meta.pending.length > 1) {
        meta.pending.last.complete([_douban]);
        await tester.pump();
      }
      expect(await names(tester), ['TMDB 预告', '豆瓣预告']);
    },
  );

  testWidgets(
    'TMDB-first priority skips Douban when a usable TMDB video already exists',
    (tester) async {
      await loadTmdb();
      state.change(
        order: [MetaSourceKind.tmdb, MetaSourceKind.douban],
        mode: MetaFieldMode.priority,
      );
      await pump(tester);
      expect(await names(tester), ['TMDB 预告']);
      expect(meta.queries, isEmpty);
    },
  );

  testWidgets(
    'all sources off and master switch suppress videos and reject late results',
    (tester) async {
      await loadTmdb();
      await pump(tester);
      expect(meta.pending, hasLength(1));
      state.change(order: []);
      await tester.pump();
      meta.pending.first.complete([_douban]);
      await tester.pump();
      expect(await names(tester), isEmpty);
      state.change(
        order: [MetaSourceKind.douban, MetaSourceKind.tmdb],
        enabled: false,
      );
      await tester.pump();
      expect(await names(tester), ['TMDB 预告']);
      expect(meta.pending, hasLength(1));
    },
  );

  testWidgets(
    'a late TMDB result reorders priority without retaining the fallback',
    (tester) async {
      state.change(
        order: [MetaSourceKind.tmdb, MetaSourceKind.douban],
        mode: MetaFieldMode.priority,
      );
      await pump(tester);
      expect(meta.pending, hasLength(1));
      meta.pending.single.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['豆瓣预告']);
      await loadTmdb();
      await tester.pump();
      expect(await names(tester), ['TMDB 预告']);
    },
  );

  testWidgets(
    'changing source discards the prior source request and disposal rejects completion',
    (tester) async {
      await pump(tester);
      expect(meta.pending, hasLength(1));
      state.site = Site(
        key: 'other-site',
        name: '另一站',
        type: 1,
        api: 'https://other.test',
      );
      state.change();
      await tester.pump();
      expect(meta.pending, hasLength(2));
      meta.pending.first.complete([_douban]);
      await tester.pump();
      expect(await names(tester), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      meta.pending.last.complete([_douban]);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'changing work or its manual identity rejects the previous lookup',
    (tester) async {
      await pump(tester);
      final other = Vod(vodId: 'other-work', vodName: '新作品', vodYear: '2025');
      await pump(tester, current: other);
      expect(meta.pending, hasLength(2));
      expect(meta.queries.last.title, '新作品');
      meta.pending.first.complete([_douban]);
      await tester.pump();
      expect(await names(tester), isEmpty);
      final pin = MetaIdentity.of(
        MetaSourceKind.douban,
        TmdbMediaType.movie,
        456,
      )!;
      state.overrides.pin(other.vodId, pin);
      state.change();
      await tester.pump();
      expect(meta.pins.last, pin);
      expect(meta.pending, hasLength(3));
      meta.pending[1].complete([_douban]);
      await tester.pump();
      expect(await names(tester), isEmpty);
      meta.pending.last.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['豆瓣预告']);
    },
  );

  testWidgets(
    'refresh and master disable invalidate pending videos before a replacement load',
    (tester) async {
      await pump(tester);
      await tester.tap(find.byTooltip('刷新详情'));
      state.change();
      await tester.pump();
      expect(meta.pending, hasLength(2));
      meta.pending.first.complete([_douban]);
      await tester.pump();
      expect(await names(tester), isEmpty);
      state.change(enabled: false);
      await tester.pump();
      meta.pending[1].complete([_douban]);
      await tester.pump();
      expect(await names(tester), isEmpty);
      state.change(enabled: true);
      await tester.pump();
      expect(meta.pending, hasLength(3));
      meta.pending.last.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['豆瓣预告']);
    },
  );

  testWidgets('single source selection excludes unselected videos and lookup', (
    tester,
  ) async {
    await loadTmdb();
    state.change(order: [MetaSourceKind.tmdb]);
    await pump(tester);
    expect(await names(tester), ['TMDB 预告']);
    expect(meta.pending, isEmpty);
    state.change(order: [MetaSourceKind.douban]);
    await tester.pump();
    expect(await names(tester), isEmpty);
    meta.pending.single.complete([_douban]);
    await tester.pump();
    expect(await names(tester), ['豆瓣预告']);
  });

  testWidgets(
    'site related-work navigation injects the same external metadata service',
    (tester) async {
      await pump(tester);
      await names(tester);
      final currentSite = Site(
        key: 'current',
        name: '当前站',
        type: 1,
        api: 'https://current.test',
        indexs: 0,
      );
      state.site = currentSite;
      tester
          .widget<TmdbDetailSections>(find.byType(TmdbDetailSections))
          .onRecommendationTap!(
        const TmdbItem(
          tmdbId: 42,
          mediaType: TmdbMediaType.movie,
          title: '推荐作品',
        ),
      );
      await tester.pumpAndSettle();
      expect(state.siteSearches, [(currentSite, '推荐作品', true)]);
      final detail = tester.widget<DetailPage>(find.byType(DetailPage));
      expect(detail.siteOverride, same(currentSite));
      expect(detail.vod.vodId, isEmpty);
      expect(detail.vod.extra['tmdb_id'], 42);
      expect(detail.state.externalMetaService, same(meta));
      expect(meta.queries.map((query) => query.title), ['本站作品', '推荐作品']);
      meta.pending.last.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['豆瓣预告']);
    },
  );

  test('real AppState selection gates videos while the external switch preserves TMDB', () async {
    final real = AppState(
      paths: state.paths,
      log: MemoryOnlyLogService(),
      externalPlayerDetector: () => const [],
    );
    try {
      await real.bootstrap();
      await real.tmdb.loadForVod(
        sourceVod(
          detail: {
            ...sourceDetail(),
            'videos': {
              'results': [_tmdbJson],
            },
          },
        ),
        siteKey: 'site',
      );
      expect(real.tmdb.videos.single.name, 'TMDB 预告');
      await real.setMetaPipeline(
        real.metaPipeline.withRule(
          real.metaPipeline
              .ruleOf(MetaField.videos)
              .copyWith(order: [MetaSourceKind.douban]),
        ),
      );
      expect(real.tmdb.videos, isEmpty);
      expect(real.tmdb.detail?['title'], '来源内嵌电影');
      await real.setMetaPipeline(MetaPipeline.defaults);
      expect(real.tmdb.videos.single.name, 'TMDB 预告');
      await real.setExternalMetaEnabled(false);
      expect(real.tmdb.videos.single.name, 'TMDB 预告');
      await real.setExternalMetaEnabled(true);
      expect(real.tmdb.videos.single.name, 'TMDB 预告');
    } finally {
      real.dispose();
    }
  });

  testWidgets(
    'master switch keeps selected TMDB visible and rejects late Douban results',
    (tester) async {
      await loadTmdb();
      await pump(tester);
      expect(meta.pending, hasLength(1));
      state.change(enabled: false);
      await tester.pump();
      expect(await names(tester), ['TMDB 预告']);
      meta.pending.single.complete([_douban]);
      await tester.pump();
      expect(await names(tester), ['TMDB 预告']);
      expect(meta.pending, hasLength(1));
    },
  );
  for (final hasVideos in [true, false]) {
    testWidgets(
      'TMDB-first priority waits for final videos before Douban; hasVideos=$hasVideos',
      (tester) async {
        final gate = Completer<void>();
        final client = priorityClient(tmdbFirst: true)
          ..beforeResponse = (uri) async {
            if (uri.path.endsWith('/videos')) await gate.future;
          }
          ..response = (uri) => uri.path.endsWith('/videos')
              ? {
                  'results': [if (hasVideos) _tmdbJson],
                }
              : {'id': 42};
        final loading = loadMissingVideos();
        await pump(tester);
        expect(
          client.requests.where((u) => u.path.endsWith('/videos')),
          hasLength(1),
        );
        expect(meta.pending, isEmpty);
        gate.complete();
        await tester.pumpAndSettle();
        await loading;
        expect(meta.pending, hasLength(hasVideos ? 0 : 1));
        if (hasVideos) {
          expect(await names(tester), ['TMDB 预告']);
        } else {
          meta.pending.single.complete([_douban]);
          await tester.pump();
          expect(await names(tester), ['豆瓣预告']);
        }
      },
    );

    testWidgets(
      'Douban-first priority releases TMDB only after empty result; hasVideos=$hasVideos',
      (tester) async {
        final client = priorityClient(tmdbFirst: false)
          ..body = {
            'results': [_tmdbJson],
          };
        await loadMissingVideos();
        await pump(tester);
        expect(tmdb.detail?['title'], '来源内嵌电影');
        expect(meta.pending, hasLength(1));
        expect(client.requests, isEmpty);
        meta.pending.single.complete(hasVideos ? [_douban] : []);
        await tester.pumpAndSettle();
        expect(
          client.requests.where((u) => u.path.endsWith('/videos')),
          hasLength(hasVideos ? 0 : 1),
        );
        expect(await names(tester), [hasVideos ? '豆瓣预告' : 'TMDB 预告']);
      },
    );
  }

  testWidgets(
    'Douban priority failure releases TMDB without blocking primary detail',
    (tester) async {
      final client = priorityClient(tmdbFirst: false)
        ..body = {
          'results': [_tmdbJson],
        };
      await loadMissingVideos();
      await pump(tester);
      expect(client.requests, isEmpty);
      meta.pending.single.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(
        client.requests.where((u) => u.path.endsWith('/videos')),
        hasLength(1),
      );
      expect(await names(tester), ['TMDB 预告']);
    },
  );

  testWidgets('TMDB priority failure settles before requesting Douban', (
    tester,
  ) async {
    final gate = Completer<void>();
    priorityClient(tmdbFirst: true)
      ..beforeResponse = (uri) async {
        if (uri.path.endsWith('/videos')) {
          await gate.future;
          throw StateError('offline');
        }
      }
      ..body = {'id': 42};
    final loading = loadMissingVideos();
    await pump(tester);
    expect(tmdb.videosPending, isTrue);
    expect(meta.pending, isEmpty);
    gate.complete();
    await tester.pumpAndSettle();
    await loading;
    expect(tmdb.videosPending, isFalse);
    expect(meta.pending, hasLength(1));
  });

  testWidgets('TMDB priority with no match settles before querying Douban', (
    tester,
  ) async {
    final gate = Completer<void>();
    final client = priorityClient(tmdbFirst: true)
      ..beforeResponse = ((_) => gate.future)
      ..body = {'results': []};
    final loading = tmdb.loadForVod(vod, siteKey: 'site');
    await pump(tester);
    expect(meta.pending, isEmpty);
    expect(tmdb.videosPending, isTrue);
    gate.complete();
    await tester.pumpAndSettle();
    await loading;
    expect(tmdb.hasMatch, isFalse);
    expect(tmdb.videosPending, isFalse);
    expect(meta.pending, hasLength(1));
    expect(client.requests.where((u) => u.path.endsWith('/videos')), isEmpty);
  });

  testWidgets('TMDB priority without credentials does not wait forever', (
    tester,
  ) async {
    state.change(
      order: [MetaSourceKind.tmdb, MetaSourceKind.douban],
      mode: MetaFieldMode.priority,
    );
    await tmdb.loadForVod(vod, siteKey: 'site');
    await pump(tester);
    expect(tmdb.videosPending, isFalse);
    expect(meta.pending, hasLength(1));
  });

  testWidgets('aggregate requests both sources while either is still pending', (
    tester,
  ) async {
    final gate = Completer<void>();
    final client = priorityClient(tmdbFirst: true)
      ..beforeResponse = (uri) async {
        if (uri.path.endsWith('/videos')) await gate.future;
      }
      ..response = (uri) => uri.path.endsWith('/videos')
          ? {
              'results': [_tmdbJson],
            }
          : {'id': 42};
    state.change(mode: MetaFieldMode.aggregate);
    final loading = loadMissingVideos();
    await pump(tester);
    expect(meta.pending, hasLength(1));
    expect(
      client.requests.where((u) => u.path.endsWith('/videos')),
      hasLength(1),
    );
    gate.complete();
    await tester.pumpAndSettle();
    await loading;
    expect(await names(tester), ['TMDB 预告']);
    meta.pending.single.complete([_douban]);
    await tester.pump();
    expect(await names(tester), ['TMDB 预告', '豆瓣预告']);
  });

  testWidgets('refresh revokes an earlier Douban-empty fallback release', (
    tester,
  ) async {
    final gate = Completer<void>();
    final client = priorityClient(tmdbFirst: false)
      ..beforeResponse = ((_) => gate.future)
      ..body = {
        'results': [_tmdbJson],
      };
    await loadMissingVideos();
    await pump(tester);
    meta.pending.single.complete([]);
    await tester.pump();
    expect(client.requests, hasLength(1));
    await tester.tap(find.byTooltip('刷新详情'));
    state.change();
    await tester.pump();
    expect(meta.pending, hasLength(2));
    gate.complete();
    await tester.pumpAndSettle();
    expect(await names(tester), isEmpty);
    meta.pending.last.complete([_douban]);
    await tester.pump();
    expect(await names(tester), ['豆瓣预告']);
    expect(client.requests, hasLength(1));
  });

  test('real AppState priority policy releases on master disable and revokes on re-enable', () async {
    final gate = Completer<void>();
    final client = SourceClient()
      ..beforeResponse = ((_) => gate.future)
      ..body = {
        'results': [_tmdbJson],
      };
    final real = AppState(
      paths: state.paths,
      log: MemoryOnlyLogService(),
      externalPlayerDetector: () => const [],
      tmdbService: TmdbService(
        client: client,
        config: () => const TmdbConfig(apiKey: 'key'),
      ),
    );
    try {
      await real.bootstrap();
      await real.saveTmdbConfig(const TmdbConfig(apiKey: 'key'));
      await real.setMetaPipeline(
        real.metaPipeline.withRule(
          real.metaPipeline
              .ruleOf(MetaField.videos)
              .copyWith(mode: MetaFieldMode.priority),
        ),
      );
      await real.tmdb.loadForVod(
        sourceVod(
          complete: [
            'core',
            'credits',
            'images',
            'external_ids',
            'recommendations',
            'similar',
          ],
        ),
        siteKey: 'site',
      );
      expect(real.tmdb.videoRequestsDeferred, isTrue);
      expect(client.requests, isEmpty);
      await real.setExternalMetaEnabled(false);
      expect(real.tmdb.videoRequestsDeferred, isFalse);
      expect(client.requests, hasLength(1));
      await real.setExternalMetaEnabled(true);
      expect(real.tmdb.videoRequestsDeferred, isTrue);
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(real.tmdb.videos, isEmpty);
      await real.setExternalMetaEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(real.tmdb.videos.single.name, 'TMDB 预告');
      expect(client.requests, hasLength(2));
    } finally {
      real.dispose();
    }
  });

  testWidgets(
    'early Douban fallback does not duplicate TMDB videos when detail finishes',
    (tester) async {
      final detailGate = Completer<void>();
      final client = priorityClient(tmdbFirst: false)
        ..beforeResponse = (uri) async {
          if (!uri.path.endsWith('/videos')) await detailGate.future;
        }
        ..response = ((uri) => uri.path.endsWith('/videos')
            ? {
                'results': [_tmdbJson],
              }
            : {
                'id': 42,
                'images': {'posters': [], 'backdrops': []},
              });
      final detail = sourceDetail()
        ..remove('images')
        ..remove('poster_path')
        ..remove('backdrop_path');
      final loading = tmdb.loadForVod(
        sourceVod(
          detail: detail,
          complete: [
            'core',
            'credits',
            'external_ids',
            'recommendations',
            'similar',
          ],
        ),
        siteKey: 'site',
      );
      await pump(tester);
      expect(
        client.requests.where((u) => !u.path.endsWith('/videos')),
        hasLength(1),
      );
      expect(meta.pending, hasLength(1));
      meta.pending.single.complete([]);
      await tester.pumpAndSettle();
      detailGate.complete();
      await tester.pumpAndSettle();
      await loading;
      expect(
        client.requests.where((u) => u.path.endsWith('/videos')),
        hasLength(1),
      );
      expect(await names(tester), ['TMDB 预告']);
    },
  );
  test(
    'real AppState rule changes revoke pending TMDB priority responses',
    () async {
      final gate = Completer<void>();
      final client = SourceClient()
        ..beforeResponse = ((_) => gate.future)
        ..body = {
          'results': [_tmdbJson],
        };
      final real = AppState(
        paths: state.paths,
        log: MemoryOnlyLogService(),
        externalPlayerDetector: () => const [],
        tmdbService: TmdbService(
          client: client,
          config: () => const TmdbConfig(apiKey: 'key'),
        ),
      );
      try {
        await real.bootstrap();
        await real.saveTmdbConfig(const TmdbConfig(apiKey: 'key'));
        await real.setMetaPipeline(
          real.metaPipeline.withRule(
            real.metaPipeline
                .ruleOf(MetaField.videos)
                .copyWith(mode: MetaFieldMode.priority),
          ),
        );
        await real.tmdb.loadForVod(
          sourceVod(
            complete: [
              'core',
              'credits',
              'images',
              'external_ids',
              'recommendations',
              'similar',
            ],
          ),
          siteKey: 'site',
        );
        expect(client.requests, isEmpty);
        await real.setMetaPipeline(
          real.metaPipeline.withRule(
            real.metaPipeline
                .ruleOf(MetaField.videos)
                .copyWith(order: [MetaSourceKind.tmdb, MetaSourceKind.douban]),
          ),
        );
        expect(real.tmdb.videosPending, isTrue);
        expect(client.requests, hasLength(1));
        await real.setMetaPipeline(
          real.metaPipeline.withRule(
            real.metaPipeline
                .ruleOf(MetaField.videos)
                .copyWith(order: [MetaSourceKind.douban, MetaSourceKind.tmdb]),
          ),
        );
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        expect(real.tmdb.videos, isEmpty);
        expect(real.tmdb.videoRequestsDeferred, isTrue);
        await real.setMetaPipeline(
          real.metaPipeline.withRule(
            real.metaPipeline.ruleOf(MetaField.videos).copyWith(order: []),
          ),
        );
        expect(real.tmdb.videosPending, isFalse);
        expect(client.requests, hasLength(1));
        await real.setMetaPipeline(
          real.metaPipeline.withRule(
            real.metaPipeline
                .ruleOf(MetaField.videos)
                .copyWith(order: [MetaSourceKind.tmdb]),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(real.tmdb.videos.single.name, 'TMDB 预告');
        expect(client.requests, hasLength(2));
      } finally {
        real.dispose();
      }
    },
  );
  testWidgets(
    'failed primary metadata does not settle still-pending TMDB videos',
    (tester) async {
      final gate = Completer<void>();
      final client = priorityClient(tmdbFirst: true)
        ..beforeResponse = (uri) async {
          if (!uri.path.endsWith('/videos')) {
            throw StateError('metadata offline');
          }
          await gate.future;
        }
        ..body = {
          'results': [_tmdbJson],
        };
      final detail = sourceDetail()
        ..remove('images')
        ..remove('poster_path')
        ..remove('backdrop_path');
      final loading = tmdb.loadForVod(
        sourceVod(
          detail: detail,
          complete: [
            'core',
            'credits',
            'external_ids',
            'recommendations',
            'similar',
          ],
        ),
        siteKey: 'site',
      );
      await pump(tester);
      expect(
        client.requests.where((u) => u.path.endsWith('/videos')),
        hasLength(1),
      );
      expect(tmdb.videosPending, isTrue);
      expect(meta.pending, isEmpty);
      gate.complete();
      await tester.pumpAndSettle();
      await loading;
      expect(tmdb.videosPending, isFalse);
      expect(meta.pending, isEmpty);
      expect(await names(tester), ['TMDB 预告']);
    },
  );

  for (final (change, keepVideos) in [
    ('unrelated comments rule', true),
    ('related videos rule', false),
    ('other work pin', true),
    ('other work unpin', true),
    ('external metadata toggle', false),
  ]) {
    test('real AppState controls in-flight Douban videos: $change', () async {
      final started = Completer<void>();
      final respond = Completer<http.Response>();
      final pinned = MetaIdentity.of(
        MetaSourceKind.douban,
        TmdbMediaType.movie,
        42,
      )!;
      final other = MetaIdentity.of(
        MetaSourceKind.douban,
        TmdbMediaType.movie,
        99,
      )!;
      late final AppState real;
      final service = ExternalMetaService(
        douban: DoubanRecommendationService(
          cacheDirectory: Directory(state.paths.cacheDir),
          client: MockClient((request) {
            expect(request.url.path, '/rexxar/api/v2/movie/42');
            started.complete();
            return respond.future;
          }),
        ),
        pipeline: () => real.metaPipeline,
        enabled: () => real.externalMetaEnabled,
      );
      real = AppState(
        paths: state.paths,
        log: MemoryOnlyLogService(),
        externalPlayerDetector: () => const [],
        externalMetaService: service,
      );
      addTearDown(real.dispose);
      await real.bootstrap();
      if (change == 'other work unpin') {
        expect(await real.pinMetaOverride('other-vod', other), isTrue);
      }
      final pending = service.doubanVideos(
        const MetaQuery(title: '当前电影'),
        pinned: pinned,
      );
      await started.future;
      switch (change) {
        case 'unrelated comments rule':
        case 'related videos rule':
          final field = keepVideos ? MetaField.comments : MetaField.videos;
          final rule = real.metaPipeline.ruleOf(field);
          final mode = rule.mode == MetaFieldMode.aggregate
              ? MetaFieldMode.priority
              : MetaFieldMode.aggregate;
          expect(
            await real.setMetaPipeline(
              real.metaPipeline.withRule(rule.copyWith(mode: mode)),
            ),
            isTrue,
          );
          expect(real.metaPipeline.ruleOf(field).mode, mode);
        case 'other work pin':
          expect(await real.pinMetaOverride('other-vod', other), isTrue);
        case 'other work unpin':
          expect(await real.unpinMetaOverride('other-vod'), isTrue);
        case 'external metadata toggle':
          expect(await real.setExternalMetaEnabled(false), isTrue);
          expect(await real.setExternalMetaEnabled(true), isTrue);
      }
      respond.complete(
        http.Response(
          jsonEncode({
            'trailers': [
              {'id': '7', 'title': '豆瓣预告'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      expect(
        (await pending).map((video) => video.name),
        keepVideos ? ['豆瓣预告'] : isEmpty,
      );
    });
  }
}
