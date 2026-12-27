import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_source_payload.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/mdblist_service.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/recommendation_feedback_store.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/tmdb_detail_page.dart';
import 'package:webhtv_pc/ui/tmdb_episode_detail.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/tmdb_widgets.dart';

const _trailer = {
  'id': 'movie-trailer',
  'key': 'movietrailer',
  'site': 'YouTube',
  'name': 'TMDB trailer',
  'type': 'Trailer',
};

Iterable<String> _videoNames(WidgetTester tester) => tester
    .widgetList<TmdbVideoTile>(find.byType(TmdbVideoTile))
    .map((tile) => tile.video.name);

http.Response _json(Map<String, Object?> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

TmdbService _tmdb(
  Future<http.Response> Function(http.Request request) respond,
) {
  final service = TmdbService(
    config: () => const TmdbConfig(apiKey: 'test-key'),
    client: MockClient(respond),
  );
  addTearDown(service.close);
  return service;
}

DetailRecommendationDependencies _recommendations() =>
    DetailRecommendationDependencies(
      feedback: RecommendationFeedbackStore(),
      loaders: {},
    );

final _douban = TmdbVideo.fromDoubanJson({
  'id': '123',
  'title': '豆瓣预告',
}, isTv: false)!;

class _ExternalVideos extends ExternalMetaService {
  _ExternalVideos(this.load, {this.videoRule});

  final Future<List<TmdbVideo>> Function(MetaQuery query) load;
  MetaFieldRule? videoRule;
  bool videoEnabled = true;

  @override
  bool get isEnabled => videoEnabled;

  @override
  MetaPipeline get pipeline => videoRule == null
      ? MetaPipeline.defaults
      : MetaPipeline.defaults.withRule(videoRule!);

  @override
  Future<List<TmdbVideo>> doubanVideos(
    MetaQuery query, {
    MetaIdentity? pinned,
  }) => load(query);
}

MetaFieldRule _rule(
  List<MetaSourceKind> sources, {
  MetaFieldMode mode = MetaFieldMode.aggregate,
}) => MetaFieldRule(field: MetaField.videos, mode: mode, order: sources);

Future<void> _showDetail(
  WidgetTester tester, {
  required TmdbService service,
  ExternalMetaService? external,
  int id = 42,
  TmdbMediaType mediaType = TmdbMediaType.movie,
}) => tester.pumpWidget(
  MaterialApp(
    home: TmdbDetailPage(
      service: service,
      externalMeta: external,
      identity: TmdbIdentity.of(mediaType, id)!,
      recommendationDependencies: _recommendations(),
    ),
  ),
);

TmdbSourcePayload _episodePayload({bool withVideos = true}) =>
    TmdbSourcePayload.fromJson({
      'schema': 1,
      'id': 42,
      'media_type': 'tv',
      'season_number': 1,
      'language': 'zh-CN',
      'complete': ['episode:1:1'],
      'detail': {
        'episodes': [
          {
            'id': 421,
            'season_number': 1,
            'episode_number': 1,
            'name': '来源单集标题',
            if (withVideos)
              'videos': {
                'results': [_trailer],
              },
          },
        ],
      },
    })!;

void main() {
  testWidgets('MDBList 切换来源或停用时撤回旧资料并忽略迟到响应', (tester) async {
    final lateResponse = Completer<http.Response>();
    var key = 'first';
    var enabled = true;
    var preferMdb = true;
    final client = MdblistService(
      client: MockClient((request) async {
        if (request.url.queryParameters['apikey'] == 'first') {
          return _json({'title': '外部标题'});
        }
        return lateResponse.future;
      }),
    );
    addTearDown(client.close);
    final external = ExternalMetaService(
      mdblist: client,
      mdblistApiKey: () => key,
      enabled: () => enabled,
      pipeline: () => MetaPipeline.fromJson({
        'title': {
          'order': preferMdb ? ['mdblist', 'tmdb'] : ['tmdb', 'mdblist'],
        },
        'videos': {'order': []},
      }),
    );
    addTearDown(external.close);
    final service = _tmdb((_) async => _json({'id': 42, 'title': 'TMDB 原值'}));
    Future<void> refresh() async {
      await _showDetail(tester, service: service, external: external);
      await tester.pump();
    }
    String title() => tester.widget<TmdbDetailView>(find.byType(TmdbDetailView)).data.title;
    await refresh();
    expect(title(), '外部标题');
    preferMdb = false;
    await refresh();
    expect(title(), 'TMDB 原值');
    preferMdb = true;
    await refresh();
    expect(title(), '外部标题');
    enabled = false;
    await refresh();
    expect(title(), 'TMDB 原值');
    key = 'second';
    enabled = true;
    await refresh();
    enabled = false;
    await refresh();
    lateResponse.complete(_json({'title': '迟到的标题'}));
    await tester.pumpAndSettle();
    expect(title(), 'TMDB 原值');
  });

  testWidgets('MDBList 作品字段和预告片按规则进入纯 TMDB 页并共享请求', (tester) async {
    final calls = <Uri>[];
    final client = MdblistService(client: MockClient((request) async {
      calls.add(request.url);
      return _json({
        'title': '新标题', 'description': '补缺简介', 'runtime': 126,
        'trailer': 'https://youtu.be/WKuZJjPSLXQ',
      });
    }));
    addTearDown(client.close);
    final external = ExternalMetaService(
      mdblist: client,
      mdblistApiKey: () => 'test',
      pipeline: () => MetaPipeline.fromJson({
        'title': {'order': ['mdblist', 'tmdb']},
        'videos': {'order': ['mdblist']},
      }),
    );
    addTearDown(external.close);
    final service = _tmdb((_) async => _json({'id': 42, 'title': '原有标题'}));
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    final data = tester.widget<TmdbDetailView>(find.byType(TmdbDetailView)).data;
    expect(data.title, '新标题');
    expect(data.overview, '补缺简介');
    expect(data.runtime, 126);
    expect(data.tmdbId, 42);
    expect(_videoNames(tester), ['预告片']);
    expect(calls.single.path, '/tmdb/movie/42');
  });

  for (final mode in MetaFieldMode.values) {
    testWidgets('disabled external metadata skips Douban before TMDB ($mode)', (
      tester,
    ) async {
      var doubanCalls = 0;
      final external = _ExternalVideos(
        (_) async {
          doubanCalls++;
          return [_douban];
        },
        videoRule: _rule([
          MetaSourceKind.douban,
          MetaSourceKind.tmdb,
        ], mode: mode),
      )..videoEnabled = false;
      final service = _tmdb((request) async {
        if (request.url.path.endsWith('/videos')) {
          return _json({
            'results': [_trailer],
          });
        }
        return _json({'id': 42, 'title': '影片'});
      });
      await _showDetail(tester, service: service, external: external);
      await tester.pumpAndSettle();

      expect(_videoNames(tester), ['TMDB trailer']);
      expect(doubanCalls, 0);
    });
  }

  testWidgets('related work navigation retains video source settings', (
    tester,
  ) async {
    var tmdbVideoCalls = 0;
    final queries = <String>[];
    final external = _ExternalVideos((query) async {
      queries.add(query.title);
      return [_douban];
    }, videoRule: _rule([MetaSourceKind.douban]));
    final service = _tmdb((request) async {
      if (request.url.path.endsWith('/videos')) {
        tmdbVideoCalls++;
        return _json({
          'results': [_trailer],
        });
      }
      final id = int.parse(request.url.pathSegments.last);
      return _json({'id': id, 'title': id == 42 ? '当前影片' : '推荐影片'});
    });
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    tester
        .widget<TmdbDetailView>(find.byType(TmdbDetailView))
        .onRecommendationTap!(
      const TmdbItem(tmdbId: 43, mediaType: TmdbMediaType.movie, title: '推荐影片'),
    );
    await tester.pumpAndSettle();

    expect(queries, ['当前影片', '推荐影片']);
    expect(_videoNames(tester), ['豆瓣预告']);
    expect(tmdbVideoCalls, 0);
  });

  testWidgets(
    'disabling external metadata drops Douban but keeps enabled TMDB',
    (tester) async {
      var doubanCalls = 0;
      final external = _ExternalVideos((_) async {
        doubanCalls++;
        return [_douban];
      });
      final service = _tmdb((request) async {
        if (request.url.path.endsWith('/videos')) {
          return _json({
            'results': [_trailer],
          });
        }
        return _json({'id': 42, 'title': '影片'});
      });
      await _showDetail(tester, service: service, external: external);
      await tester.pumpAndSettle();
      expect(_videoNames(tester), ['豆瓣预告', 'TMDB trailer']);
      external.videoEnabled = false;
      await _showDetail(tester, service: service, external: external);
      await tester.pumpAndSettle();

      expect(_videoNames(tester), ['TMDB trailer']);
      expect(doubanCalls, 1);
    },
  );

  testWidgets('identity-only TV uses loaded series metadata to match Douban', (
    tester,
  ) async {
    MetaQuery? actualQuery;
    final external = _ExternalVideos((query) async {
      actualQuery = query;
      return [_douban];
    });
    final service = _tmdb((request) async {
      if (request.url.path.endsWith('/videos')) {
        return _json({
          'results': [_trailer],
        });
      }
      return _json({
        'id': 42,
        'name': '已加载剧名',
        'original_name': 'Original Series',
        'first_air_date': '2021-03-04',
      });
    });
    await _showDetail(
      tester,
      service: service,
      external: external,
      mediaType: TmdbMediaType.tv,
    );
    await tester.pumpAndSettle();

    expect(_videoNames(tester), ['豆瓣预告', 'TMDB trailer']);
    expect(actualQuery?.title, '已加载剧名');
    expect(actualQuery?.aliases, contains('Original Series'));
    expect(actualQuery?.year, 2021);
    expect(actualQuery?.isTv, true);
  });

  for (final scenario in [
    (
      name: 'no injection',
      sources: <MetaSourceKind>[],
      injected: false,
      enabled: true,
    ),
    (
      name: 'default',
      sources: [MetaSourceKind.douban, MetaSourceKind.tmdb],
      injected: true,
      enabled: true,
    ),
    (
      name: 'external disabled',
      sources: [MetaSourceKind.douban, MetaSourceKind.tmdb],
      injected: true,
      enabled: true,
    ),
    (
      name: 'only TMDB',
      sources: [MetaSourceKind.tmdb],
      injected: true,
      enabled: true,
    ),
    (
      name: 'only Douban',
      sources: [MetaSourceKind.douban],
      injected: true,
      enabled: false,
    ),
    (
      name: 'both disabled',
      sources: <MetaSourceKind>[],
      injected: true,
      enabled: false,
    ),
  ]) {
    testWidgets('episode video requests respect ${scenario.name}', (
      tester,
    ) async {
      final requests = <Uri>[];
      var doubanCalls = 0;
      final external = _ExternalVideos(
        (_) async {
          doubanCalls++;
          return [_douban];
        },
        videoRule: _rule(scenario.sources),
      )..videoEnabled = scenario.name != 'external disabled';
      final service = _tmdb((request) async {
        requests.add(request.url);
        if (request.url.path.endsWith('/videos')) {
          return _json({
            'results': [_trailer],
          });
        }
        return _json({
          'id': 421,
          'season_number': 1,
          'episode_number': 1,
          'name': '来源单集标题',
        });
      });
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      );
      showTmdbEpisodeDetails(
        context,
        service: service,
        externalMeta: scenario.injected ? external : null,
        item: const TmdbItem(
          tmdbId: 42,
          mediaType: TmdbMediaType.tv,
          title: '剧名',
        ),
        card: const TmdbEpisodeCard(number: 1, seasonNumber: 1, title: '首集'),
        sourcePayload: _episodePayload(withVideos: false),
      );
      await tester.pumpAndSettle();

      expect(
        _videoNames(tester),
        scenario.enabled ? ['TMDB trailer'] : isEmpty,
      );
      expect(
        requests.where((uri) => uri.path.endsWith('/videos')).length,
        scenario.enabled ? 1 : 0,
      );
      expect(doubanCalls, 0);
    });
  }

  for (final scenario in [
    (
      name: 'only TMDB',
      sources: [MetaSourceKind.tmdb],
      mode: MetaFieldMode.aggregate,
      doubanResult: [_douban],
      names: ['TMDB trailer'],
      calls: ['tmdb'],
    ),
    (
      name: 'only Douban',
      sources: [MetaSourceKind.douban],
      mode: MetaFieldMode.aggregate,
      doubanResult: [_douban],
      names: ['豆瓣预告'],
      calls: ['douban'],
    ),
    (
      name: 'both disabled',
      sources: <MetaSourceKind>[],
      mode: MetaFieldMode.aggregate,
      doubanResult: [_douban],
      names: <String>[],
      calls: <String>[],
    ),
    (
      name: 'reversed aggregate',
      sources: [MetaSourceKind.tmdb, MetaSourceKind.douban],
      mode: MetaFieldMode.aggregate,
      doubanResult: [_douban],
      names: ['TMDB trailer', '豆瓣预告'],
      calls: ['tmdb', 'douban'],
    ),
    (
      name: 'priority stops at Douban',
      sources: [MetaSourceKind.douban, MetaSourceKind.tmdb],
      mode: MetaFieldMode.priority,
      doubanResult: [_douban],
      names: ['豆瓣预告'],
      calls: ['douban'],
    ),
    (
      name: 'priority stops at TMDB',
      sources: [MetaSourceKind.tmdb, MetaSourceKind.douban],
      mode: MetaFieldMode.priority,
      doubanResult: [_douban],
      names: ['TMDB trailer'],
      calls: ['tmdb'],
    ),
    (
      name: 'priority skips empty Douban',
      sources: [MetaSourceKind.douban, MetaSourceKind.tmdb],
      mode: MetaFieldMode.priority,
      doubanResult: <TmdbVideo>[],
      names: ['TMDB trailer'],
      calls: ['douban', 'tmdb'],
    ),
  ]) {
    testWidgets('video requests obey ${scenario.name}', (tester) async {
      final calls = <String>[];
      final external = _ExternalVideos((_) async {
        calls.add('douban');
        return scenario.doubanResult;
      }, videoRule: _rule(scenario.sources, mode: scenario.mode));
      final service = _tmdb((request) async {
        if (request.url.path.endsWith('/videos')) {
          calls.add('tmdb');
          return _json({
            'results': [_trailer],
          });
        }
        return _json({'id': 42, 'title': '影片'});
      });
      await _showDetail(tester, service: service, external: external);
      await tester.pumpAndSettle();

      expect(_videoNames(tester), scenario.names);
      expect(
        calls,
        scenario.mode == MetaFieldMode.aggregate
            ? unorderedEquals(scenario.calls)
            : scenario.calls,
      );
    });
  }

  for (final source in ['douban', 'tmdb']) {
    for (final mode in MetaFieldMode.values) {
      testWidgets(
        'a failing $source does not discard the other source ($mode)',
        (tester) async {
          final external = _ExternalVideos(
            (_) async {
              if (source == 'douban') throw StateError('offline');
              return [_douban];
            },
            videoRule: _rule([
              if (source == 'douban') MetaSourceKind.douban,
              MetaSourceKind.tmdb,
              if (source == 'tmdb') MetaSourceKind.douban,
            ], mode: mode),
          );
          final service = _tmdb((request) async {
            if (request.url.path.endsWith('/videos')) {
              if (source == 'tmdb') return http.Response('offline', 503);
              return _json({
                'results': [_trailer],
              });
            }
            return _json({'id': 42, 'title': '影片'});
          });
          await _showDetail(tester, service: service, external: external);
          await tester.pumpAndSettle();

          expect(
            _videoNames(tester),
            source == 'douban' ? ['TMDB trailer'] : ['豆瓣预告'],
          );
          expect(find.text('影片'), findsWidgets);
        },
      );
    }
  }

  testWidgets('pending Douban does not block TMDB videos or primary detail', (
    tester,
  ) async {
    final pending = Completer<List<TmdbVideo>>();
    final external = _ExternalVideos((_) => pending.future);
    final service = _tmdb((request) async {
      if (request.url.path.endsWith('/videos')) {
        return _json({
          'results': [_trailer],
        });
      }
      return _json({'id': 42, 'title': '主内容已加载'});
    });
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    expect(find.text('主内容已加载'), findsWidgets);
    expect(_videoNames(tester), ['TMDB trailer']);

    pending.complete([_douban]);
    await tester.pumpAndSettle();
    expect(_videoNames(tester), ['豆瓣预告', 'TMDB trailer']);
  });

  testWidgets('changing the video rule ignores the previous pending result', (
    tester,
  ) async {
    final pending = Completer<List<TmdbVideo>>();
    final external = _ExternalVideos(
      (_) => pending.future,
      videoRule: _rule([MetaSourceKind.douban]),
    );
    final service = _tmdb((request) async {
      if (request.url.path.endsWith('/videos')) {
        return _json({
          'results': [_trailer],
        });
      }
      return _json({'id': 42, 'title': '影片'});
    });
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    external.videoRule = _rule([MetaSourceKind.tmdb]);
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    expect(_videoNames(tester), ['TMDB trailer']);

    pending.complete([_douban]);
    await tester.pumpAndSettle();
    expect(_videoNames(tester), ['TMDB trailer']);
  });

  testWidgets('changing work identity ignores previous pending videos', (
    tester,
  ) async {
    final pending = Completer<List<TmdbVideo>>();
    final external = _ExternalVideos(
      (query) =>
          query.title == '旧影片' ? pending.future : Future.value([_douban]),
    );
    final service = _tmdb((request) async {
      if (request.url.path.endsWith('/videos')) {
        return _json({'results': <Object?>[]});
      }
      final id = int.parse(request.url.pathSegments.last);
      return _json({'id': id, 'title': id == 42 ? '旧影片' : '新影片'});
    });
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    await _showDetail(tester, service: service, external: external, id: 43);
    await tester.pumpAndSettle();
    expect(find.text('新影片'), findsWidgets);
    expect(_videoNames(tester), ['豆瓣预告']);

    pending.complete([
      TmdbVideo.fromDoubanJson({'id': '999', 'title': '过期影片预告'}, isTv: false)!,
    ]);
    await tester.pumpAndSettle();
    expect(_videoNames(tester), ['豆瓣预告']);
  });

  testWidgets('disposing the detail ignores late videos', (tester) async {
    final pending = Completer<List<TmdbVideo>>();
    final external = _ExternalVideos((_) => pending.future);
    final service = _tmdb((_) async => _json({'id': 42, 'title': '影片'}));
    await _showDetail(tester, service: service, external: external);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());

    pending.complete([_douban]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'episode source videos obey TMDB option without fetching Douban',
    (tester) async {
      var doubanCalls = 0;
      final external = _ExternalVideos(
        (_) async {
          doubanCalls++;
          return [_douban];
        },
        videoRule: const MetaFieldRule(
          field: MetaField.videos,
          mode: MetaFieldMode.aggregate,
          order: [MetaSourceKind.douban],
        ),
      );
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      );
      showTmdbEpisodeDetails(
        context,
        externalMeta: external,
        item: const TmdbItem(
          tmdbId: 42,
          mediaType: TmdbMediaType.tv,
          title: '剧名',
        ),
        card: const TmdbEpisodeCard(number: 1, seasonNumber: 1, title: '首集'),
        sourcePayload: _episodePayload(),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('来源单集标题'), findsWidgets);
      expect(_videoNames(tester), isEmpty);
      expect(doubanCalls, 0);
    },
  );

  testWidgets(
    'default videos aggregate Douban first using loaded work metadata',
    (tester) async {
      final queries = <MetaQuery>[];
      final external = _ExternalVideos((query) async {
        queries.add(query);
        return [_douban];
      });
      final service = _tmdb((request) async {
        if (request.url.path.endsWith('/videos')) {
          return _json({
            'results': [_trailer],
          });
        }
        return _json({
          'id': 42,
          'title': '已加载片名',
          'original_title': 'Original Movie',
          'release_date': '2024-05-06',
        });
      });
      await tester.pumpWidget(
        MaterialApp(
          home: TmdbDetailPage(
            service: service,
            externalMeta: external,
            identity: TmdbIdentity.of(TmdbMediaType.movie, 42)!,
            recommendationDependencies: _recommendations(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_videoNames(tester), ['豆瓣预告', 'TMDB trailer']);
      expect(queries.single.title, '已加载片名');
      expect(queries.single.aliases, contains('Original Movie'));
      expect(queries.single.year, 2024);
      expect(queries.single.isTv, false);
    },
  );

  testWidgets('an identity-only detail still shows TMDB videos', (
    tester,
  ) async {
    final service = _tmdb((request) async {
      if (request.url.path == '/3/movie/42/videos') {
        return _json({
          'results': [_trailer],
        });
      }
      return _json({'id': 42, 'title': 'Movie 42'});
    });
    await tester.pumpWidget(
      MaterialApp(
        home: TmdbDetailPage(
          service: service,
          identity: TmdbIdentity.of(TmdbMediaType.movie, 42)!,
          recommendationDependencies: _recommendations(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_videoNames(tester), ['TMDB trailer']);
  });
}
