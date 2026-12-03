import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/episode_manual_match.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/ai_season_mapping_service.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/tmdb_enrichment_service.dart';
import 'package:webhtv_pc/services/tmdb_identity_service.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/tmdb_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/detail_test_seams.dart';

class _ProjectionState extends AppState with ExternalMetaOff {
  _ProjectionState({required super.paths, required super.log})
    : super(
        httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
      );

  var episodes = [
    VodEpisode(name: '第1集', url: 'episode-a'),
    VodEpisode(name: '第2集', url: 'episode-b'),
  ];

  final anchors = <EpisodeMatchAnchor>[];
  AiSeasonBindingsResult? mappings;
  _Metadata? metadata;
  int applications = 0;
  bool aggregate = true;
  bool reparse = false;

  @override
  TmdbState get tmdb => metadata ?? super.tmdb;

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}

  @override
  List<EpisodeMatchAnchor> manualEpisodeAnchorsFor(Vod vod, VodPlayLine line) =>
      anchors;

  @override
  AiSeasonBindingsResult? aiMappingsFor(Vod vod, VodPlayLine line) => mappings;

  @override
  VodPlayLine applyAiMappingsToLine(Vod vod, VodPlayLine line) {
    applications++;
    return super.applyAiMappingsToLine(vod, line);
  }

  @override
  bool get episodeAggregateVersions => aggregate;

  @override
  Future<void> setEpisodeAggregateVersions(bool enabled) async {
    aggregate = enabled;
    refresh();
  }

  @override
  List<VodPlayLine> playLinesOf(Vod vod) => [
    VodPlayLine(
      flag: '线路一',
      episodes: reparse ? [for (final e in episodes) e.copyWith()] : episodes,
    ),
  ];

  void refresh() => notifyListeners();
}

class _Metadata extends TmdbState {
  _Metadata(TmdbService service)
    : super(
        config: () => const TmdbConfig(),
        service: service,
        identityService: TmdbIdentityService(
          config: () => const TmdbConfig(),
          service: service,
          store: InMemoryTmdbMatchStore(),
        ),
        seasonService: TmdbSeasonService(store: InMemoryTmdbSeasonStore()),
        enrichmentService: TmdbEnrichmentService(
          service: service,
          config: () => const TmdbConfig(),
        ),
      );

  int cardMappings = 0;

  @override
  List<TmdbEpisodeCard> episodeCardsForEpisodes(
    List<VodEpisode> episodes, {
    int? seasonNumber,
    bool includeMetadata = true,
  }) {
    cardMappings++;
    return super.episodeCardsForEpisodes(
      episodes,
      seasonNumber: seasonNumber,
      includeMetadata: includeMetadata,
    );
  }

  int season = 1;
  bool owned = true;
  final bySeason = <int, List<TmdbEpisode>>{
    for (var s = 1; s <= 2; s++)
      s: [
        for (var n = 1; n <= 2; n++)
          TmdbEpisode(
            number: n,
            seasonNumber: s,
            title: 'Season $s episode $n',
          ),
      ],
  };

  @override
  bool belongsTo(String vodId, {String? siteKey, String? sourceTitle}) => owned;
  @override
  int get selectedSeason => season;
  @override
  List<int> get availableSeasons => const [1, 2];
  @override
  Map<int, int> get seasonEpisodeCounts => const {1: 2, 2: 2};
  @override
  Map<int, List<TmdbEpisode>> get episodesBySeason => bySeason;
  @override
  List<TmdbEpisode> get episodes => bySeason[season]!;
  @override
  Map<int, TmdbEpisode> get episodeMetadataByNumber => {
    for (final e in episodes) e.number: e,
  };
}

void main() {
  late Directory temp;
  late _ProjectionState state;
  final vod = Vod(vodId: 'fixture', vodName: '剧集');

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('detail-projection-');
    state = _ProjectionState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/state',
        },
      ),
      log: MemoryOnlyLogService(),
    );
    await bootstrapWithoutExternalMeta(state);
    expect(
      await state.importConfig('''
      {"sites":[{"key":"site-a","name":"测试站","type":1,"api":"http://fixture.invalid/vod"}]}
    '''),
      isTrue,
    );
    await state.selectSite(state.siteByKey('site-a')!);
  });
  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(state: state, vod: vod),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('tmdb-episode-card-线路一-0')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
  }

  TmdbEpisodeStrip rendered(WidgetTester tester) =>
      tester.widget(find.byType(TmdbEpisodeStrip));

  testWidgets(
    'unchanged inputs reuse rendered cards across notifications and progress writes',
    (tester) async {
      await mount(tester);
      TmdbEpisodeStrip strip() => rendered(tester);
      final before = strip();
      expect(before.cards.map((c) => c.sourceName), ['第1集', '第2集']);
      expect(before.recentIndex, -1);

      final applications = state.applications;
      state.reparse = true;
      for (var i = 0; i < 2; i++) {
        state.refresh();
        await tester.pump();
        expect(strip(), isNot(same(before)), reason: 'the real page rebuilt');
        expect(
          strip().cards,
          same(before.cards),
          reason: 'unchanged episode projection',
        );
        expect(state.applications, applications);
      }

      state.recordProgress(
        siteKey: 'site-a',
        vod: vod,
        flag: '线路一',
        episodeName: '第2集',
        episodeId: 'episode-b',
        position: const Duration(seconds: 30),
        duration: const Duration(seconds: 100),
        sourceKey: state.activeSourceKey,
      );
      await tester.pumpAndSettle();
      expect(strip().recentIndex, 1);
      expect(strip().cards, same(before.cards));

      state.episodes[0] = VodEpisode(name: '第3集', url: 'episode-c');
      state.refresh();
      await tester.pump();
      expect(strip().cards, isNot(same(before.cards)));
      expect(strip().cards.map((c) => c.sourceName), contains('第3集'));
      expect(strip().cards.map((c) => c.sourceName), isNot(contains('第1集')));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'equivalent episode maps reuse the projection across key order changes',
    (tester) async {
      final metadata = _Metadata(state.tmdbService);
      state.metadata = metadata;
      addTearDown(metadata.dispose);
      state.mappings = const AiSeasonBindingsResult(
        status: AiSeasonApplyStatus.applied,
        bindings: [
          AiEpisodeBinding(sourceIndex: 0, seasonNumber: 1, episodeNumber: 1),
        ],
      );

      VodEpisode episode({
        bool reverseOuter = false,
        bool reverseNested = false,
        num nestedKey = 1,
        num nestedValue = 3,
        List<String> items = const ['first', 'last'],
      }) {
        final nested = <Object, Object?>{
          if (!reverseNested) nestedKey: nestedValue,
          'items': items,
          if (reverseNested) nestedKey: nestedValue,
        };
        return VodEpisode(
          name: '第1集',
          url: 'episode-a',
          extra: {
            if (!reverseOuter) 'tmdb_season_number': 1,
            'tmdb_episode_number': 1,
            'provider': nested,
            if (reverseOuter) 'tmdb_season_number': 1,
          },
        );
      }

      state.episodes = [episode()];
      await mount(tester);
      Future<void> replace(VodEpisode next) async {
        state.episodes = [next];
        state.refresh();
        await tester.pump();
      }

      final originalCards = rendered(tester).cards;
      final originalCalls = (state.applications, metadata.cardMappings);
      expect(originalCalls.$1, greaterThan(0));
      expect(originalCalls.$2, greaterThan(0));
      for (final reverse in [true, false, true, false]) {
        await replace(episode(reverseOuter: reverse));
        expect(rendered(tester).cards, same(originalCards));
        expect((state.applications, metadata.cardMappings), originalCalls);
      }
      for (final reverse in [true, false, true, false]) {
        await replace(episode(reverseNested: reverse));
        expect(rendered(tester).cards, same(originalCards));
        expect((state.applications, metadata.cardMappings), originalCalls);
      }

      for (final change in [
        episode(nestedValue: 4),
        episode(nestedValue: 4.0),
        episode(nestedKey: 1.0, nestedValue: 4.0),
        episode(nestedKey: 1.0, nestedValue: 4.0, items: ['last', 'first']),
      ]) {
        final cards = rendered(tester).cards;
        final mappings = metadata.cardMappings;
        await replace(change);
        expect(rendered(tester).cards, isNot(same(cards)));
        expect(metadata.cardMappings, greaterThan(mappings));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('retiring an equal source list keeps the hero and cards usable', (
    tester,
  ) async {
    state.episodes = [VodEpisode(name: '第1集', url: 'episode-a')];
    await mount(tester);
    final originalCards = rendered(tester).cards;
    final retired = state.episodes;
    state.episodes = [retired.single.copyWith()];
    retired.clear();
    state.refresh();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(rendered(tester).cards, same(originalCards));
    expect(rendered(tester).cards.single.sourceName, '第1集');
    expect(find.byKey(const ValueKey('detail-hero-play')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'confirmed integral episode identity and a double value produce different groups',
    (tester) async {
      VodEpisode episode(String name, String url, num number) => VodEpisode(
        name: name,
        url: url,
        extra: {
          'episode_identity_confirmed': true,
          'tmdb_season_number': 1,
          'tmdb_episode_number': number,
        },
      );
      state.episodes = [episode('文件甲', 'a', 1), episode('文件乙', 'b', 1)];
      await mount(tester);
      expect(rendered(tester).cards.single.variantCount, 2);
      state.episodes[1] = episode('文件乙', 'b', 1.0);
      state.refresh();
      await tester.pump();
      expect(rendered(tester).cards.map((card) => card.variantCount), [1, 1]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'unchanged hero metadata is reused while its progress target follows playback',
    (tester) async {
      final metadata = _Metadata(state.tmdbService);
      state.metadata = metadata;
      addTearDown(metadata.dispose);
      await mount(tester);
      String heroTooltip() => tester
          .widget<Tooltip>(
            find.byKey(const ValueKey('detail-hero-play-tooltip')),
          )
          .message!;
      expect(heroTooltip(), contains('Season 1 episode 1'));
      final calls = metadata.cardMappings;
      expect(calls, greaterThan(0));
      for (var i = 0; i < 2; i++) {
        state.refresh();
        await tester.pump();
        expect(metadata.cardMappings, calls);
      }

      state.recordProgress(
        siteKey: 'site-a',
        vod: vod,
        flag: '线路一',
        episodeName: '第2集',
        episodeId: 'episode-b',
        position: const Duration(seconds: 30),
        duration: const Duration(seconds: 100),
        sourceKey: state.activeSourceKey,
      );
      await tester.pumpAndSettle();
      expect(heroTooltip(), contains('Season 1 episode 2'));
      expect(find.text('继续播放 · 第2集'), findsOneWidget);
      expect(rendered(tester).recentIndex, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('unlabelled source episodes never receive positional TMDB metadata', (tester) async {
    state.episodes[0] = VodEpisode(name: '文件甲', url: 'episode-a');
    state.episodes[1] = VodEpisode(name: '文件乙', url: 'episode-b');
    final metadata = _Metadata(state.tmdbService);
    state.metadata = metadata;
    addTearDown(metadata.dispose);
    await mount(tester);
    expect(rendered(tester).cards.map((card) => card.title), ['文件甲', '文件乙']);
    metadata.bySeason[1]![0] = const TmdbEpisode(
        number: 1, seasonNumber: 1, title: 'Unrelated changed metadata');
    state.refresh();
    await tester.pump();
    expect(rendered(tester).cards.map((card) => card.title), ['文件甲', '文件乙']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'live season, metadata, bindings, and ordering change the projected cards',
    (tester) async {
      state.episodes[0] = VodEpisode(name: '第1集 文件甲', url: 'episode-a');
      state.episodes[1] = VodEpisode(name: '第2集 文件乙', url: 'episode-b');
      final metadata = _Metadata(state.tmdbService);
      state.metadata = metadata;
      addTearDown(metadata.dispose);
      await mount(tester);
      TmdbEpisodeStrip strip() => rendered(tester);
      Future<void> refresh() async {
        state.refresh();
        await tester.pump();
      }

      final initial = strip().cards;
      expect(initial.first.title, contains('Season 1 episode 1'));
      metadata.bySeason[1]![0] = const TmdbEpisode(
        number: 1,
        seasonNumber: 1,
        title: 'Updated title',
      );
      await refresh();
      expect(strip().cards.first.title, contains('Updated title'));
      metadata.owned = false;
      await refresh();
      expect(strip().cards.first.title, isNot(contains('Updated title')));
      metadata.owned = true;
      metadata.season = 2;
      await refresh();
      expect(strip().cards.first.title, contains('Season 2 episode 1'));

      // Explicit source numbers govern automatic metadata; the later fixture
      // deliberately returns to unnumbered files to test confirmed bindings.
      state.episodes[0] = VodEpisode(name: '文件甲', url: 'episode-a');
      state.episodes[1] = VodEpisode(name: '文件乙', url: 'episode-b');
      final bindings = [
        for (var i = 0; i < 2; i++)
          AiEpisodeBinding(sourceIndex: i, seasonNumber: 2, episodeNumber: 1),
      ];
      state.mappings = AiSeasonBindingsResult(
        status: AiSeasonApplyStatus.applied,
        bindings: bindings,
      );
      await refresh();
      expect(strip().cards, hasLength(1));
      expect(strip().cards.single.variantCount, 2);
      final bound = strip().cards;
      final applications = state.applications;
      expect(applications, greaterThan(0));
      await refresh();
      expect(strip().cards, same(bound));
      expect(state.applications, applications);

      Future<void> toggle(String key) async {
        final button = find.byKey(ValueKey(key));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pump();
      }

      await toggle('tmdb-episode-aggregation');
      expect(strip().cards.length, 2);
      await toggle('tmdb-episode-aggregation');
      expect(strip().cards.single.variantCount, 2);

      bindings[1] = const AiEpisodeBinding(
        sourceIndex: 1,
        seasonNumber: 1,
        episodeNumber: 2,
      );
      await refresh();
      expect(strip().cards.map((c) => c.seasonNumber), [2, 1]);
      state.anchors.add(
        const EpisodeMatchAnchor(
          sourceIndex: 0,
          sourceName: '文件甲',
          seasonNumber: 1,
          episodeNumber: 1,
          spread: false,
        ),
      );
      await refresh();
      expect(strip().manualIndexes, {0});
      expect(strip().cards.first.title, contains('Updated title'));
      await toggle('tmdb-episode-reverse');
      expect(strip().cards.map((c) => c.number), [2, 1]);
      expect(strip().manualIndexes, {1});
      state.anchors.clear();
      await refresh();
      expect(strip().manualIndexes, isEmpty);
      expect(strip().cards, hasLength(2));
      expect(strip().cards.map((c) => c.number), [2, 1]);
      expect(strip().cards.first.title, contains('Season 1 episode 2'));
      expect(strip().cards.last.title, contains('Season 2 episode 1'));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
