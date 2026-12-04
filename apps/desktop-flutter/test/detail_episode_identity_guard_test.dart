import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/episode_aggregation.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_title.dart';
import 'package:webhtv_pc/services/ai_integration.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';

const _sourceName = '0-4K玩偶哥哥.MP4';
const _sourceUrl = 'https://fixture.test/media/ambiguous.mp4';
const _title = '集身份回归剧';
const _flag = '换源站[盘] · ext';
const _falseTitle = 'E1 尹峥抓包李薇偷吃';
const _configJson = '''
{"name":"集身份测试","sites":[
  {"key":"ui-main","name":"主站[盘]","type":1,"api":"https://fixture.test/site","searchable":0},
  {"key":"ui-swap","name":"换源站[盘]","type":1,"api":"https://fixture.test/site","searchable":1}
]}
''';

Vod _seedVod() => Vod(
  vodId: '',
  vodName: _title,
  extra: const {'tmdb_id': 4242, 'media_type': 'tv'},
);

VodPlayLine _line(List<String> names) => VodPlayLine(
  flag: _flag,
  sourceFlag: 'ext',
  episodes: [
    for (var i = 0; i < names.length; i++)
      VodEpisode(
        name: names[i],
        url: i == 0 ? _sourceUrl : 'https://fixture.test/media/file-$i.mp4',
      ),
  ],
);

Map<String, Object?> _cardMetadata(TmdbEpisodeCard card) => {
  'title': card.title,
  'date': card.date,
  'runtime': card.runtime,
};

void main() {
  late Directory temp;
  late AppState state;
  late _IdentityClient client;
  late GlobalKey captureKey;

  setUp(() async {
    dismissAllToasts();
    captureKey = GlobalKey();
    temp = await Directory.systemTemp.createTemp('detail-episode-identity-');
    client = _IdentityClient();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/state',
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
    client.close();
    await temp.delete(recursive: true);
  });

  Future<void> loadLine(VodPlayLine line) async {
    await state.tmdb.loadForVod(_seedVod(), siteKey: 'ui-main', lines: [line]);
    expect(state.tmdb.selectedSeason, 1);
    expect(state.tmdb.episodeMetadataByNumber[1]?.displayTitle, _falseTitle);
    expect(state.tmdb.episodeMetadataByNumber[13]?.number, 13);
  }

  Future<void> pumpFrames(WidgetTester tester, {int times = 12}) async {
    for (var i = 0; i < times; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> swapIntoDetail(WidgetTester tester) async {
    await tester.runAsync(() async {
      expect(await state.importConfig(_configJson), isTrue);
    });
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
        builder: (context, child) => Stack(
          fit: StackFit.expand,
          children: [child ?? const SizedBox.shrink(), const ToastHost()],
        ),
        home: DetailPage(state: state, vod: _seedVod()),
        ),
      ),
    );
    await pumpFrames(tester);
    expect(state.tmdb.item?.tmdbId, 4242);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
    await pumpFrames(tester, times: 4);
    final firstCard = find.byType(TmdbEpisodeCardTile).first;
    await tester.ensureVisible(firstCard);
    await tester.tap(firstCard);
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('nav-source-swap-confirm')));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('source-swap-search')));
    await pumpFrames(tester);
    await tester.tap(
      find.byKey(const ValueKey('source-swap-check-ui-swap-swap-1')),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('source-swap-commit')));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('source-swap-commit')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('source-swap-sheet')), findsNothing);
    // Confirm the season, not an episode: the filename remains ambiguous.
    final seasonButton = find.byKey(const ValueKey('tmdb-select-season'));
    await tester.ensureVisible(seasonButton);
    await tester.tap(seasonButton);
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('tmdb-season-option-1')));
    await pumpFrames(tester);
    await tester.ensureVisible(find.byType(TmdbEpisodeCardTile).first);
    await pumpFrames(tester, times: 4);
    expect(state.tmdb.selectedSeason, 1);
    expect(state.tmdb.sourceLine?.episodeCount, 1);
    expect(find.byType(TmdbEpisodeCardTile), findsOneWidget);
  }

  test(
    'ambiguous filename and size annotation carry no source episode identity',
    () {
      for (final name in [_sourceName, '$_sourceName (4.42 MB)']) {
        expect(sourceEpisodeNumber(name), -1);
        final group = EpisodeAggregation.build(_line([name]).episodes).single;
        expect(group.episodeNumber, 0);
        expect(group.seasonNumber, -1);
        expect(group.versions.single.episode.name, name);
        expect(group.versions.single.episode.url, _sourceUrl);
      }
      expect(EpisodeFileSize.parse('$_sourceName (4.42 MB)')?.label, '4.42 MB');
    },
  );

  test(
    'automatic enrichment must not invent S1E1 for one ambiguous external file',
    () async {
      final raw = _line([_sourceName]);
      await loadLine(raw);
      final result = state.tmdb.applyEpisodesToLine(raw);
      final episode = result.line.episodes.single;
      expect(episode.name, _sourceName);
      expect(episode.url, _sourceUrl);
      expect(
        episode.extra,
        isEmpty,
        reason: 'No parsed or confirmed episode identity: no automatic display_name or TMDB episode binding.',
      );
      expect(result.changed, isFalse);
      expect(result.appliedCount, 0);
    },
  );

  test(
    'unenriched ambiguous card must not independently attach E1 metadata',
    () async {
      final raw = _line([_sourceName]);
      await loadLine(raw);
      final card = state.tmdb
          .episodeCardsForEpisodes(raw.episodes)
          .single;
      expect(raw.episodes.single.extra, isEmpty);
      expect(card.sourceName, _sourceName);
      expect(_cardMetadata(card), {
        'title': _sourceName,
        'date': '',
        'runtime': 0,
      });
      expect(
        card.number,
        lessThanOrEqualTo(0),
        reason: 'Line position is not an episode identity.',
      );
    },
  );

  test('a complete count match cannot turn unnumbered files into episodes', () async {
    final raw = _line([for (var i = 0; i < 13; i++) '未编号文件-$i.MP4']);
    await loadLine(raw);
    final result = state.tmdb.applyEpisodesToLine(raw);
    expect(result.changed, isFalse);
    expect(result.line.episodes.every((episode) => episode.extra.isEmpty), isTrue);
    final cards = state.tmdb.episodeCardsForEpisodes(raw.episodes);
    expect(cards.every((card) => card.number <= 0), isTrue);
    expect(cards.map((card) => card.title), raw.episodes.map((episode) => episode.name));
  });

  test('parsed but unavailable episode keeps source name and no episode metadata', () async {
    final raw = _line(['第99集.MP4']);
    await loadLine(raw);
    final enriched = state.tmdb.applyEpisodesToLine(raw);
    expect(enriched.changed, isFalse);
    expect(enriched.line.episodes.single.extra, isEmpty);
    final card = state.tmdb.episodeCardsForEpisodes(raw.episodes).single;
    expect(card.title, '第99集.MP4');
    expect(card.number, 99);
    expect(card.date, isEmpty);
    expect(card.stillUrl, isNull);
    expect(card.runtime, 0);
    expect(enriched.line.episodes.single.url, _sourceUrl);
  });

  for (final explicit in ['第13集.MP4', 'S01E13']) {
    test(
      'explicit $explicit retains E13 despite missing neighbor and list position',
      () async {
        final raw = _line([_sourceName, explicit]);
        await loadLine(raw);
        final enriched = state.tmdb.applyEpisodesToLine(raw).line.episodes[1];
        expect(enriched.name, explicit);
        expect(enriched.url, raw.episodes[1].url);
        expect(enriched.extra['tmdb_episode_number'], 13);
        expect(enriched.extra['display_name'], 'E13 第十三集剧情');
        final card = state.tmdb
            .episodeCardsForEpisodes(
              [raw.episodes[1]],
            )
            .single;
        expect(card.number, 13);
        expect(card.title, 'E13 第十三集剧情');
        expect(card.seasonNumber, 1);
      },
    );
  }

  test('confirmed AI binding remains E13 and preserves ambiguous source name and URL', () {
    final raw = _line([_sourceName]);
    final bound = applyAiEpisodeBindings(raw, const {
      0: (season: 1, episode: 13),
    });
    final episode = bound.episodes.single;
    expect(episode.extra['episode_identity_confirmed'], isTrue);
    expect(episode.extra['tmdb_episode_number'], 13);
    expect(episode.name, _sourceName);
    expect(episode.url, _sourceUrl);
    final group = EpisodeAggregation.build(bound.episodes).single;
    expect(group.seasonNumber, 1);
    expect(group.episodeNumber, 13);
    expect(raw.episodes.single.extra, isEmpty);
  });

  testWidgets(
    'external source swap must not render false S1E1 title date and runtime',
    (tester) async {
      await swapIntoDetail(tester);
      final phase = Platform.environment['EPISODE_IDENTITY_CAPTURE'] ?? '';
      if (phase.isNotEmpty) {
        await tester.pump();
        await tester.runAsync(() async {
          final boundary = captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            final directory = Directory('../../.local/episode-identity');
            await directory.create(recursive: true);
            await File('${directory.path}/$phase.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      final tile = tester.widget<TmdbEpisodeCardTile>(
        find.byType(TmdbEpisodeCardTile),
      );
      expect(tile.card.sourceName, _sourceName);
      expect(
        _cardMetadata(tile.card),
        {'title': _sourceName, 'date': '', 'runtime': 0},
        reason:
            'Rendered card texts: ${tester.widgetList<Text>(find.descendant(of: find.byType(TmdbEpisodeCardTile), matching: find.byType(Text))).map((text) => text.data).toList()}',
      );
      expect(find.text(_sourceName), findsWidgets);
      expect(find.text('S1E1'), findsNothing);
      expect(find.text(_falseTitle), findsNothing);
      expect(find.textContaining('2022-11-10'), findsNothing);
      expect(find.textContaining('46 分钟'), findsNothing);
    },
  );

  testWidgets(
    'manual confirmation keeps ambiguous external file mapped to E13',
    (tester) async {
      await swapIntoDetail(tester);
      final raw = _line([_sourceName]);
      await tester.runAsync(
        () => state.matchEpisodeManually(
          vod: _seedVod(),
          line: raw,
          sourceIndex: 0,
          sourceName: _sourceName,
          seasonNumber: 1,
          episodeNumber: 13,
          spread: false,
        ),
      );
      await pumpFrames(tester);
      final bound = state
          .applyEpisodeBindingsToLine(_seedVod(), raw)
          .episodes
          .single;
      expect(bound.extra['episode_identity_confirmed'], isTrue);
      expect(bound.extra['tmdb_episode_number'], 13);
      expect(bound.name, _sourceName);
      expect(bound.url, _sourceUrl);
      final card = tester
          .widget<TmdbEpisodeCardTile>(find.byType(TmdbEpisodeCardTile))
          .card;
      expect(card.number, 13);
      expect(card.title, 'E13 第十三集剧情');
      expect(find.text('S1E13'), findsOneWidget);
      expect(find.text('S1E1'), findsNothing);
    },
  );
}

class _IdentityClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url;
    final query = uri.queryParameters;
    Map<String, Object?> payload;
    if (uri.host == 'fixture.test' && uri.path == '/site') {
      payload = query.containsKey('wd')
          ? {
              'page': 1,
              'pagecount': 1,
              'total': 1,
              'list': [
                {'vod_id': 'swap-1', 'vod_name': _title},
              ],
            }
          : query['ac'] == 'detail'
          ? {
              'list': [
                {
                  'vod_id': 'swap-1',
                  'vod_name': _title,
                  'vod_play_from': 'ext',
                  'vod_play_url': '$_sourceName\$$_sourceUrl',
                },
              ],
            }
          : {'list': []};
    } else if (uri.path.endsWith('/tv/4242/season/1')) {
      payload = {
        'id': 424201,
        'season_number': 1,
        'episodes': [
          for (var i = 1; i <= 13; i++)
            {
              'id': 42420100 + i,
              'season_number': 1,
              'episode_number': i,
              'name': i == 1
                  ? '尹峥抓包李薇偷吃'
                  : i == 13
                  ? '第十三集剧情'
                  : '第$i集剧情',
              'air_date': i == 1 ? '2022-11-10' : '2022-11-15',
              'runtime': i == 1 ? 46 : 44,
            },
        ],
      };
    } else if (uri.path.endsWith('/tv/4242')) {
      payload = {
        'id': 4242,
        'name': _title,
        'original_name': _title,
        'first_air_date': '2022-11-10',
        'number_of_seasons': 1,
        'number_of_episodes': 13,
        'seasons': [
          {'season_number': 1, 'episode_count': 13, 'name': '第1季'},
        ],
        'credits': {'cast': [], 'crew': []},
        'images': {'posters': [], 'backdrops': []},
        'recommendations': {'results': []},
        'similar': {'results': []},
        'videos': {'results': []},
        'external_ids': {},
      };
    } else if (uri.path.endsWith('/search/multi')) {
      payload = {
        'results': [
          {
            'id': 4242,
            'media_type': 'tv',
            'name': _title,
            'first_air_date': '2022-11-10',
          },
        ],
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
