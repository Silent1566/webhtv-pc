import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_season.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/tmdb_widgets.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';

const _title = '换源季度回归剧';
const _externalFlag = '换源站[盘] · ext';
const _configJson = '''
{"name":"换源季度测试","sites":[
  {"key":"ui-main","name":"主站[盘]","type":1,"api":"https://fixture.test/site","searchable":0},
  {"key":"ui-swap","name":"换源站[盘]","type":1,"api":"https://fixture.test/site","searchable":1}
]}
''';

void main() {
  late Directory tempDir;
  late AppState state;
  late _SeasonSwapClient client;

  setUp(() async {
    dismissAllToasts();
    tempDir = await Directory.systemTemp.createTemp('detail-swap-season-');
    client = _SeasonSwapClient();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${tempDir.path}/config',
          'data': '${tempDir.path}/data',
          'cache': '${tempDir.path}/cache',
          'state': '${tempDir.path}/state',
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: client,
      tmdbService: TmdbService(config: () => state.tmdbConfig, client: client),
      warmAutoRoutes: false,
    );
    await bootstrapWithoutExternalMeta(state);
    await state.setNavigationPlaybackSettings(
      state.navigationPlaybackSettings.copyWith(mode: NavigationPlaybackMode.legacy),
    );
    expect(
      await state.saveTmdbConfig(const TmdbConfig(apiKey: 'fixture')),
      isTrue,
    );
  });

  tearDown(() async {
    dismissAllToasts();
    state.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<void> pumpFrames(WidgetTester tester, {int times = 12}) async {
    for (var i = 0; i < times; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> swapIntoSyntheticDetail(
    WidgetTester tester, {
    bool navSource = false,
    bool withoutSite = false,
  }) async {
    if (!withoutSite) {
      await tester.runAsync(() async {
        final config = navSource
            ? _configJson.replaceFirst(
                '"searchable":0',
                '"searchable":0,"indexs":1',
              )
            : _configJson;
        expect(await state.importConfig(config), isTrue);
      });
    }
    expect(state.selectedSite?.indexs, navSource ? 1 : isNull);
    if (withoutSite) expect(state.selectedSite, isNull);
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => Stack(
          fit: StackFit.expand,
          children: [child ?? const SizedBox.shrink(), const ToastHost()],
        ),
        home: DetailPage(
          state: state,
          vod: Vod(
            vodId: navSource ? 'nav-1' : '',
            vodName: _title,
            extra: const {'tmdb_id': 4242, 'media_type': 'tv'},
          ),
        ),
      ),
    );
    await pumpFrames(tester);
    expect(state.tmdb.item?.tmdbId, 4242);
    expect(state.tmdb.seasonEpisodeCounts, {1: 40});
    if (withoutSite) return;
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
    await pumpFrames(tester, times: 4);
    final card = find.byType(TmdbEpisodeCardTile).first;
    await tester.ensureVisible(card);
    await tester.tap(card);
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('nav-source-swap-confirm')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('source-swap-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('source-swap-search')));
    await pumpFrames(tester);
    await tester.tap(
      find.byKey(const ValueKey('source-swap-check-ui-swap-swap-1')),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('source-swap-commit')));
    await pumpFrames(tester);
    expect(find.textContaining('40 集'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('source-swap-commit')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('source-swap-sheet')), findsNothing);
    expect(client.detailIds, contains('swap-1'));
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await pumpFrames(tester, times: 4);
    expect(
      find.byKey(const ValueKey('tmdb-line-external-$_externalFlag')),
      findsOneWidget,
    );
    final selector = tester.widget<TmdbLineSelector>(
      find.byType(TmdbLineSelector),
    );
    expect(selector.selectedFlag, _externalFlag);
    final line = selector.lines.singleWhere(
      (line) => line.flag == _externalFlag,
    );
    expect(line.episodes, hasLength(40));
    expect(line.episodes.first.name, '换源第1集');
    expect(line.episodes.first.url, 'https://fixture.test/media/e1.mp4');
    expect(line.episodes.last.name, '换源第40集');
    expect(line.episodes.last.url, 'https://fixture.test/media/e40.mp4');
    expect(selector.externalOrigins[_externalFlag], '换源站[盘]');
  }

  Future<void> openSeasonDialog(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('tmdb-select-season'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('tmdb-season-dialog')), findsOneWidget);
  }

  testWidgets(
    'synthetic detail season dialog counts the selected 40-episode external line',
    (tester) async {
      await swapIntoSyntheticDetail(tester);
      await openSeasonDialog(tester);
      final dialog = tester.widget<TmdbSeasonDialog>(
        find.byType(TmdbSeasonDialog),
      );
      expect(
        find.text('当前线路：40 集'),
        findsOneWidget,
        reason:
            'The actual source swap selected 40 external episodes, but the dialog reports ${dialog.sourceEpisodeCount}.',
      );
    },
  );

  testWidgets(
    'source swap automatically selects TMDB season 1 for the external line',
    (tester) async {
      await swapIntoSyntheticDetail(tester);
      expect(state.tmdb.selectedSeason, 1);
      await openSeasonDialog(tester);
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('tmdb-season-option-1')),
            )
            .selected,
        isTrue,
      );
    },
  );

  testWidgets(
    'external episode cards gain TMDB metadata without replacing source names or URLs',
    (tester) async {
      await swapIntoSyntheticDetail(tester);
      final strip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(const ValueKey('tmdb-episode-strip-$_externalFlag')),
      );
      expect(strip.cards, hasLength(40));
      final first = strip.cards.first;
      expect(first.sourceName, '换源第1集');
      expect(first.title, 'E1 TMDB 剧情标题 1');
      expect(first.overview, '第1集剧情简介');
      expect(first.seasonNumber, 1);
      expect(first.number, 1);
      final last = strip.cards.last;
      expect(last.sourceName, '换源第40集');
      expect(last.title, 'E40 TMDB 剧情标题 40');
      expect(last.overview, '第40集剧情简介');
      expect(last.seasonNumber, 1);
      expect(last.number, 40);
    },
  );

  testWidgets(
    'clicking season 1 binds the external line and persists through TMDB reload',
    (tester) async {
      await swapIntoSyntheticDetail(tester);
      await openSeasonDialog(tester);
      await tester.tap(find.byKey(const ValueKey('tmdb-season-option-1')));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('tmdb-season-dialog')), findsNothing);
      expect(
        state.tmdb.resolution?.source,
        ResolutionSource.manual,
        reason: 'Clicking a season must create a manual binding, not silently leave the automatic/empty state.',
      );
      expect(state.tmdb.selectedSeason, 1);
      await state.reloadTmdb();
      await pumpFrames(tester);
      expect(state.tmdb.resolution?.source, ResolutionSource.manual);
      expect(state.tmdb.sourceLine?.episodeCount, 40);
      expect(state.tmdb.selectedSeason, 1);
      await openSeasonDialog(tester);
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('tmdb-season-option-1')),
            )
            .selected,
        isTrue,
      );
      expect(find.text('当前线路：40 集'), findsOneWidget);
    },
  );

  testWidgets(
    'synthetic detail without a selected site loads metadata and shows zero source episodes',
    (tester) async {
      await swapIntoSyntheticDetail(tester, withoutSite: true);
      expect(state.selectedSite, isNull);
      expect(state.tmdb.sourceLine, isNull);
      expect(state.tmdb.episodesBySeason[1], hasLength(40));
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
      await pumpFrames(tester, times: 4);
      expect(find.byType(TmdbEpisodeCardTile), findsWidgets);
      await openSeasonDialog(tester);
      expect(find.text('当前线路：0 集'), findsOneWidget);
    },
  );

  testWidgets('navigation indexs=1 detail maps its external line to season 1', (
    tester,
  ) async {
    await swapIntoSyntheticDetail(tester, navSource: true);
    expect(state.tmdb.selectedSeason, 1);
    expect(state.tmdb.sourceLine?.episodeCount, 40);
    await openSeasonDialog(tester);
    expect(find.text('当前线路：40 集'), findsOneWidget);
  });

  testWidgets(
    'keep original survives reload and auto clears the manual binding',
    (tester) async {
      await swapIntoSyntheticDetail(tester);
      await openSeasonDialog(tester);
      await tester.tap(find.byKey(const ValueKey('tmdb-season-keep-original')));
      await pumpFrames(tester);
      expect(state.tmdb.resolution?.source, ResolutionSource.manualFlat);
      await state.reloadTmdb();
      await pumpFrames(tester);
      expect(state.tmdb.resolution?.source, ResolutionSource.manualFlat);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
      await pumpFrames(tester, times: 4);
      final rawStrip = tester.widget<TmdbEpisodeStrip>(
        find.byKey(const ValueKey('tmdb-episode-strip-$_externalFlag')),
      );
      expect(rawStrip.cards, hasLength(40));
      expect(rawStrip.cards.first.sourceName, '换源第1集');
      expect(rawStrip.cards.first.title, 'E1 TMDB 剧情标题 1');
      await openSeasonDialog(tester);
      await tester.tap(find.byKey(const ValueKey('tmdb-season-auto')));
      await pumpFrames(tester);
      expect(state.tmdb.resolution?.source, isNot(ResolutionSource.manualFlat));
      expect(state.tmdb.selectedSeason, 1);
      await state.reloadTmdb();
      await pumpFrames(tester);
      expect(state.tmdb.resolution?.source, isNot(ResolutionSource.manualFlat));
      expect(state.tmdb.sourceLine?.episodeCount, 40);
    },
  );

  testWidgets(
    'clearing external lines returns to zero source episodes and metadata-only cards',
    (tester) async {
      await swapIntoSyntheticDetail(tester);
      final clear = find.byKey(const ValueKey('detail-clear-external'));
      await tester.ensureVisible(clear);
      await tester.tap(clear);
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('detail-clear-external')), findsNothing);
      expect(
        find.byKey(const ValueKey('tmdb-line-external-$_externalFlag')),
        findsNothing,
      );
      expect(find.byType(TmdbLineSelector), findsNothing);
      expect(state.tmdb.sourceLine, isNull);
      expect(state.tmdb.item?.tmdbId, 4242);
      await openSeasonDialog(tester);
      expect(find.text('当前线路：0 集'), findsOneWidget);
    },
  );
}

class _SeasonSwapClient extends http.BaseClient {
  final detailIds = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url;
    final query = uri.queryParameters;
    Map<String, Object?> payload;
    if (uri.host == 'fixture.test' && uri.path == '/site') {
      if (query.containsKey('wd')) {
        payload = {
          'page': 1,
          'pagecount': 1,
          'total': 1,
          'list': [
            {'vod_id': 'swap-1', 'vod_name': _title},
          ],
        };
      } else if (query['ac'] == 'detail') {
        final id = query['ids'] ?? '';
        detailIds.add(id);
        if (id == 'nav-1') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'list': [
                    {
                      'vod_id': 'nav-1',
                      'vod_name': _title,
                      'tmdb_id': 4242,
                      'media_type': 'tv',
                    },
                  ],
                }),
              ),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        payload = {
          'list': [
            {
              'vod_id': 'swap-1',
              'vod_name': _title,
              'vod_play_from': 'ext',
              'vod_play_url': List.generate(
                40,
                (i) => '换源第${i + 1}集\$https://fixture.test/media/e${i + 1}.mp4',
              ).join('#'),
            },
          ],
        };
      } else {
        payload = {'list': []};
      }
    } else if (uri.path.endsWith('/tv/4242/season/1')) {
      payload = {
        'id': 424201,
        'season_number': 1,
        'episodes': List.generate(
          40,
          (i) => {
            'id': 42420100 + i,
            'season_number': 1,
            'episode_number': i + 1,
            'name': 'TMDB 剧情标题 ${i + 1}',
            'overview': '第${i + 1}集剧情简介',
            'air_date': '2020-01-01',
            'vote_average': 8.0,
          },
        ),
      };
    } else if (uri.path.endsWith('/tv/4242')) {
      payload = {
        'id': 4242,
        'name': _title,
        'original_name': _title,
        'first_air_date': '2020-01-01',
        'overview': '季度换源测试剧情',
        'number_of_seasons': 1,
        'number_of_episodes': 40,
        'seasons': [
          {'season_number': 1, 'episode_count': 40, 'name': '第1季'},
        ],
        'credits': {'cast': [], 'crew': []},
        'images': {'backdrops': [], 'posters': []},
        'recommendations': {'results': []},
        'similar': {'results': []},
        'videos': {'results': []},
        'external_ids': {},
      };
    } else {
      payload = {'results': []};
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(payload))),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}
