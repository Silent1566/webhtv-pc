import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/douban_recommendation_service.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';

const _query = MetaQuery(title: '漫长的季节', year: 2023, isTv: true);
const _subjectPath = '/rexxar/api/v2/tv/35588177';
const _searchPath = '/j/subject_suggest';
const _suggestion = {
  'id': '35588177',
  'title': '漫长的季节',
  'year': '2023',
  'episode': '12',
  'type': 'movie',
  'sub_title': 'The Long Season',
  'img': 'https://img3.doubanio.com/view/photo/s_ratio_poster/public/p1.jpg',
};
const _trailer = {
  'id': '303587',
  'title': '漫长的季节 预告片',
  'type': 'A',
  'type_name': '预告片',
  'create_time': '2023-04-20',
  'cover_url': 'https://img3.doubanio.com/img/trailer/medium/303587.jpg',
  'sharing_url': 'https://www.douban.com/doubanapp/dispatch',
  'video_url': 'https://vt3.doubanio.com/expired/303587.mp4',
};
const _featurette = {
  'id': '303732',
  'title': '漫长的季节 花絮',
  'type': 'C',
  'type_name': '花絮',
};
const _subject = {
  'id': '35588177',
  'title': '漫长的季节',
  'type': 'tv',
  'is_tv': true,
  'trailers': [_trailer],
  'video': null,
};

http.Response _json(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

ExternalMetaService _service(
  Future<http.Response> Function(http.Request request) respond, {
  MetaPipeline Function()? pipeline,
  bool Function()? enabled,
}) {
  final cache = Directory.systemTemp.createTempSync('douban-related-videos-');
  addTearDown(() => cache.deleteSync(recursive: true));
  final service = ExternalMetaService(
    pipeline: pipeline,
    enabled: enabled,
    douban: DoubanRecommendationService(
      cacheDirectory: cache,
      delay: (_) async {},
      client: MockClient(respond),
    ),
  );
  addTearDown(service.close);
  return service;
}

MetaIdentity get _pinned =>
    MetaIdentity.of(MetaSourceKind.douban, TmdbMediaType.tv, 35588177)!;

MetaPipeline get _tmdbOnly =>
    MetaPipeline.defaults.toggleSource(MetaField.videos, MetaSourceKind.douban);

void main() {
  test('pinned Douban identity needs no search or query title', () async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      return _json(_subject);
    });

    final videos = await service.doubanVideos(
      const MetaQuery(title: ''),
      pinned: _pinned,
    );

    expect(paths, [_subjectPath]);
    expect(videos.map((video) => video.name), ['漫长的季节 预告片']);
    expect(videos.single.scope, TmdbVideoScope.tv);
    expect(videos.single.watchUrl, 'https://movie.douban.com/trailer/303587/');
  });

  test('non-Douban pin falls back to a strict title match', () async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      return _json(switch (request.url.path) {
        _searchPath => [
          {..._suggestion, 'id': '88888888', 'year': '2015'},
          _suggestion,
        ],
        _subjectPath => _subject,
        _ => <String, Object?>{},
      });
    });

    final videos = await service.doubanVideos(
      _query,
      pinned: MetaIdentity.of(MetaSourceKind.tmdb, TmdbMediaType.tv, 123)!,
    );

    expect(paths, [_searchPath, _subjectPath]);
    expect(videos.map((video) => video.key), ['303587']);
  });

  test('ambiguous searches do not request any subject', () async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      return _json([
        _suggestion,
        {..._suggestion, 'id': '88888888'},
      ]);
    });

    expect(await service.doubanVideos(_query), isEmpty);
    expect(paths, [_searchPath]);
  });

  test(
    'disabled source and external metadata do not request trailers',
    () async {
      var externalEnabled = true;
      var rules = _tmdbOnly;
      final paths = <String>[];
      final service = _service(
        (request) async {
          paths.add(request.url.path);
          return _json(_subject);
        },
        enabled: () => externalEnabled,
        pipeline: () => rules,
      );

      expect(await service.doubanVideos(_query, pinned: _pinned), isEmpty);
      externalEnabled = false;
      rules = MetaPipeline.defaults;
      expect(await service.doubanVideos(_query, pinned: _pinned), isEmpty);
      expect(paths, isEmpty);
    },
  );

  test('preserving videos keeps and shares the pending request', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final paths = <String>[];
    final service = _service((request) {
      paths.add(request.url.path);
      started.complete();
      return response.future;
    });

    final pending = service.doubanVideos(_query, pinned: _pinned);
    await started.future;
    service.clearCache(preserveVideos: true);
    final joined = service.doubanVideos(_query, pinned: _pinned);
    response.complete(_json(_subject));

    expect(joined, same(pending));
    expect((await pending).single.key, '303587');
    expect((await joined).single.key, '303587');
    expect(paths, [_subjectPath]);
  });

  for (final setting in [
    'Douban source',
    'external metadata',
    'cache',
    'close',
  ]) {
    test('invalidating $setting drops a pending subject result', () async {
      var enabled = true;
      var rules = MetaPipeline.defaults;
      final started = Completer<void>();
      final response = Completer<http.Response>();
      final service = _service(
        (_) {
          started.complete();
          return response.future;
        },
        enabled: () => enabled,
        pipeline: () => rules,
      );

      final result = service.doubanVideos(_query, pinned: _pinned);
      await started.future;
      switch (setting) {
        case 'Douban source':
          rules = _tmdbOnly;
        case 'external metadata':
          enabled = false;
        case 'cache':
          service.clearCache(preserveComments: true);
        case 'close':
          service.clearCache(preserveVideos: true);
          service.close();
      }
      response.complete(_json(_subject));

      expect(await result, isEmpty);
      if (setting == 'cache') {
        expect(
          (await service.doubanVideos(_query, pinned: _pinned)).single.key,
          '303587',
        );
      }
    });
  }

  test('removing Douban during search skips the subject request', () async {
    var rules = MetaPipeline.defaults;
    final paths = <String>[];
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final service = _service((request) async {
      paths.add(request.url.path);
      if (request.url.path != _searchPath) return _json(_subject);
      started.complete();
      return response.future;
    }, pipeline: () => rules);

    final result = service.doubanVideos(_query);
    await started.future;
    rules = _tmdbOnly;
    response.complete(_json([_suggestion]));

    expect(await result, isEmpty);
    expect(paths, [_searchPath]);
  });

  test(
    'ignores bad trailers, keeps first IDs and excludes unrelated fields',
    () async {
      final service = _service(
        (_) async => _json({
          ..._subject,
          'trailers': [
            17,
            null,
            {'id': '303586', 'cover_url': _trailer['cover_url']},
            {'id': 'bad/id', 'title': '无效 ID'},
            _trailer,
            {..._trailer, 'id': 303587, 'title': '重复条目'},
            _featurette,
          ],
          'video': {
            'id': '888888',
            'title': '正片',
            'video_url': 'https://example.test/movie.mp4',
          },
          'pic': {
            'id': '999999',
            'title': '海报',
            'cover_url': _trailer['cover_url'],
          },
        }),
      );

      final videos = await service.doubanVideos(_query, pinned: _pinned);

      expect(videos.map((video) => (video.key, video.name, video.type)), [
        ('303587', '漫长的季节 预告片', 'Trailer'),
        ('303732', '漫长的季节 花絮', 'Featurette'),
      ]);
      expect(videos.first.watchUrl, 'https://movie.douban.com/trailer/303587/');
      expect(videos.first.thumbnailUrl, _trailer['cover_url']);
    },
  );

  test('a non-list trailers field yields no videos', () async {
    final service = _service(
      (_) async => _json({..._subject, 'trailers': _trailer}),
    );

    expect(await service.doubanVideos(_query, pinned: _pinned), isEmpty);
  });

  test(
    'parallel and repeated lookups reuse Douban search and subject cache',
    () async {
      final paths = <String>[];
      final service = _service((request) async {
        paths.add(request.url.path);
        return _json(
          request.url.path == _searchPath ? [_suggestion] : _subject,
        );
      });

      final results = await Future.wait([
        service.doubanVideos(_query),
        service.doubanVideos(_query),
      ]);
      expect(results.map((videos) => videos.single.key), ['303587', '303587']);
      expect(
        (await service.doubanVideos(_query, pinned: _pinned)).single.key,
        '303587',
      );
      expect(paths, [_searchPath, _subjectPath]);
    },
  );

  test(
    'a failed in-flight subject request is shared, then can be retried',
    () async {
      var requests = 0;
      final service = _service((_) async {
        requests++;
        if (requests == 1) throw http.ClientException('temporary failure');
        return _json(_subject);
      });

      final calls = [
        service.doubanVideos(_query, pinned: _pinned),
        service.doubanVideos(_query, pinned: _pinned),
      ];
      expect(await Future.wait(calls), [isEmpty, isEmpty]);
      expect(requests, 1);
      expect(
        (await service.doubanVideos(_query, pinned: _pinned)).single.key,
        '303587',
      );
      expect(requests, 2);
    },
  );
}
