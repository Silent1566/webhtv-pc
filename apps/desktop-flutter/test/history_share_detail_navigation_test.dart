import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/detail_rating_service.dart';
import 'package:webhtv_pc/services/search_suggest_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/services/tmdb_stores.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/home_page.dart';

import 'support/detail_test_seams.dart';
import 'support/home_hd_art_fixture.dart';

const _title = '重紫';
const _oldShare = 'https://www.alipan.com/s/FixtureOldShare';
const _rightShare = 'https://www.alipan.com/s/Fixture2023Share';
const _rightFolder = 'atvp_detail:76436';
const _oldEpisode = 'fixture2024@2';
const _backdrop = 'https://images.fixture.invalid/source-backdrop.jpg';
const _tmdbConfig = TmdbConfig(
  apiKey: 'fixture',
  apiBase: 'https://tmdb.fixture.invalid/3',
);

enum _Search { unique, noExact, ambiguous, failure, unchanged, wrongChildren }

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _station(Uri uri, _Search search) {
  final query = uri.queryParameters;
  if (query['wd'] == _title) {
    if (search == _Search.failure) {
      return _json({'msg': 'unavailable'}, status: 503);
    }
    return _json({
      'list': [
        {
          'vod_id': 'atvp_detail:26598',
          'vod_name': '九重紫',
          'vod_year': '2024',
          'vod_tag': 'folder',
        },
        if (search != _Search.noExact)
          {'vod_id': _rightFolder, 'vod_name': _title, 'vod_tag': 'folder'},
        if (search == _Search.ambiguous)
          {
            'vod_id': 'atvp_detail:alternate',
            'vod_name': _title,
            'vod_tag': 'folder',
          },
      ],
    });
  }
  const otherShare = 'https://www.alipan.com/s/FixtureAlternate';
  const wrongSibling = 'https://www.alipan.com/s/FixtureWrongSibling';
  if (query['t'] == _rightFolder || query['t'] == 'atvp_detail:alternate') {
    return _json({
      'list': [
        if (query['t'] == _rightFolder)
          {'vod_id': wrongSibling, 'vod_name': '阿里云盘备用', 'vod_tag': 'file'},
        {
          'vod_id': query['t'] == _rightFolder ? _rightShare : otherShare,
          'vod_name': '阿里云盘',
          'vod_tag': 'file',
        },
      ],
    });
  }
  final share = query['ids'];
  if (share == _oldShare ||
      share == _rightShare ||
      share == otherShare ||
      share == wrongSibling) {
    final wrong =
        search == _Search.wrongChildren ||
        (share == _oldShare && search != _Search.unchanged) ||
        share == wrongSibling;
    return _json({
      'list': [
        {
          'vod_id': wrong
              ? r'1$26598$1'
              : (share == _rightShare ? r'1$76436$1' : r'1$88888$1'),
          'vod_name': wrong ? '九重紫' : _title,
          'vod_year': wrong ? '2024' : '2023',
          'vod_play_from': '阿里云盘',
          'vod_play_url': wrong
              ? r'第1集$fixture2024@1#第2集$fixture2024@2'
              : r'第1集$fixture2023@1#第2集$fixture2023@2',
        },
      ],
    });
  }
  return _json({'class': [], 'list': []});
}

class _HistoryState extends AppState with ExternalMetaOff {
  _HistoryState(Directory dir, http.Client client, TmdbService metadata)
    : _recommendations = DetailRecommendationDependencies.fromServices(
        service: metadata,
        doubanClient: client,
      ),
      _ratings = DetailRatingService.fromServices(client: client),
      super(
        paths: AppPaths.resolve(
          overrides: {
            'config': dir.path,
            'data': dir.path,
            'cache': '${dir.path}/cache',
            'state': '${dir.path}/logs',
          },
        ),
        log: MemoryOnlyLogService(),
        httpClient: client,
        tmdbService: metadata,
        searchSuggestService: SearchSuggestService(client: client),
        externalPlayerDetector: () => [],
        warmAutoRoutes: false,
      );

  final DetailRecommendationDependencies _recommendations;
  final DetailRatingService _ratings;
  @override
  DetailRecommendationDependencies get recommendationDependencies =>
      _recommendations;
  @override
  DetailRatingService get detailRatingService => _ratings;

  @override
  void dispose() {
    _recommendations.close();
    _ratings.close();
    super.dispose();
  }
}

Object _savedHistory(PlaybackHistory row) => (
  row.id,
  row.sourceKey,
  row.siteKey,
  row.vodId,
  row.vodName,
  row.vodYear,
  row.tmdbId,
  row.mediaType,
  row.flag,
  row.episodeName,
  row.episodeId,
  row.positionMs,
  row.durationMs,
  row.completed,
  row.updatedAt,
);

void main() {
  for (final (search, foreign) in [
    (_Search.unique, false),
    (_Search.unique, true),
    (_Search.noExact, false),
    (_Search.ambiguous, false),
    (_Search.failure, false),
    (_Search.unchanged, false),
    (_Search.wrongChildren, false),
  ]) {
    testWidgets(
      '查看详情 on a reassigned AliPan share (${search.name}, foreign=$foreign)',
      (tester) async {
        final requests = <Uri>[];
        final client = MockClient((request) async {
          final uri = request.url;
          requests.add(uri);
          if (uri.path == '/owned') return _station(uri, search);
          if (uri.path.endsWith('/tv/210596')) {
            return _json({
              'id': 210596,
              'name': _title,
              'first_air_date': '2023-02-15',
            });
          }
          return _json({
            'class': [],
            'list': [],
            'results': [],
            'episodes': [],
            'data': [],
            'items': [],
            'subjects': [],
          });
        });
        final temp = Directory.systemTemp.createTempSync(
          'history-share-detail',
        );
        final state = _HistoryState(
          temp,
          client,
          TmdbService(config: () => _tmdbConfig, client: client),
        );
        addTearDown(() {
          state.dispose();
          client.close();
          temp.deleteSync(recursive: true);
        });
        Map<String, Object?> config(String path) => {
          'sites': [
            {
              'key': 'bridge',
              'name': '聚合站',
              'type': 4,
              'api': 'https://station.fixture.invalid/$path',
              'searchable': 1,
            },
          ],
        };
        await tester.runAsync(() async {
          await state.bootstrap();
          expect(await state.saveTmdbConfig(_tmdbConfig), isTrue);
          expect(
            await state.importConfig(
              jsonEncode(config(foreign ? 'active' : 'owned')),
            ),
            isTrue,
          );
          const other = 'local|https://fixture.invalid/other.json';
          final configId = foreign
              ? state.database!.saveConfig(
                  name: 'other',
                  origin: 'https://fixture.invalid/other.json',
                  sourceKey: other,
                  json: config('owned'),
                  makeActive: false,
                )
              : state.tmdbConfigId;
          state.database!.upsertHistory(
            siteKey: 'bridge',
            sourceKey: foreign ? other : state.activeSourceKey,
            vodId: _oldShare,
            vodName: _title,
            vodYear: '',
            vodPic: _backdrop,
            flag: '阿里云盘',
            episodeName: '第2集',
            episodeId: _oldEpisode,
            positionMs: 123456,
            durationMs: 1200000,
            updatedAt: 1700000000123,
            tmdbId: 210596,
            mediaType: 'tv',
          );
          DatabaseTmdbMatchStore(
            database: state.database!,
            configId: configId,
          ).putAuto(
            siteKey: 'bridge',
            vodId: _oldShare,
            sourceTitle: _title,
            item: const TmdbItem(
              tmdbId: 210596,
              mediaType: TmdbMediaType.tv,
              title: _title,
              subtitle: '2023',
            ),
            matchedAt: 1700000000000,
          );
        });
        final active = state.activeSourceKey;
        final saved = _savedHistory(state.recentHistory(sourceKey: '').single);
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadHdHeroFixture(
          const NetworkImage(_backdrop),
          ImageConfiguration.empty,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomePage(
                state: state,
                heroImageLoader: loadHdHeroFixture,
                onOpenBrowse: () {},
                onOpenHistory: () {},
                onOpenFollowing: () {},
                onImportConfig: () {},
                onSearch: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        requests.clear();
        await tester.tap(find.text('查看详情'));
        await tester.pumpAndSettle();

        final page = tester.widget<DetailPage>(find.byType(DetailPage));
        final detail = state.selectedVod!;
        final episodes = state
            .playLinesOf(detail)
            .expand((line) => line.episodes.map((ep) => ep.url));
        if (search == _Search.unique) {
          expect(
            episodes,
            ['fixture2023@1', 'fixture2023@2'],
            reason: 'The detail must expose the intended 2023 episodes, not 九重紫 (2024).',
          );
          expect(detail.vodName, _title);
          expect(
            requests.any((uri) => uri.queryParameters['t'] == _rightFolder),
            isTrue,
          );
          expect(
            requests.any((uri) => uri.queryParameters['ids'] == _rightShare),
            isTrue,
          );
        } else if (search == _Search.unchanged) {
          expect(page.vod.vodId, _oldShare);
          expect(episodes, ['fixture2023@1', 'fixture2023@2']);
          expect(
            requests.where((uri) => uri.queryParameters['ids'] == _oldShare),
            hasLength(1),
          );
        } else if (search == _Search.wrongChildren) {
          expect(page.vod.vodId, _rightFolder);
          expect(episodes, isEmpty);
        } else {
          expect(
            page.vod.vodId,
            isEmpty,
            reason: 'A confirmed mismatch without one verified replacement must open metadata only.',
          );
          expect(episodes, isEmpty);
        }
        expect(state.tmdb.identity?.tmdbId, 210596);
        expect(state.tmdb.identity?.mediaType, TmdbMediaType.tv);
        if (search == _Search.unchanged) {
          expect(page.historyFlag, isNotEmpty);
          expect(page.historyEpisodeId, _oldEpisode);
          expect(page.resumeSeed, isNotNull);
        } else {
          expect(page.historyFlag, isEmpty);
          expect(page.historyEpisodeId, isEmpty);
          expect(
            page.resumeSeed,
            isNull,
            reason: 'A share reassignment is not a playback migration.',
          );
        }
        expect(
          requests.any(
            (uri) =>
                uri.path == '/owned' && uri.queryParameters['wd'] == _title,
          ),
          search != _Search.unchanged,
        );
        expect(requests.where((uri) => uri.path == '/active'), isEmpty);
        expect(
          requests.where((uri) => uri.queryParameters.containsKey('play')),
          isEmpty,
        );
        expect(state.activeSourceKey, active);
        expect(_savedHistory(state.recentHistory(sourceKey: '').single), saved);
      },
    );
  }
}
