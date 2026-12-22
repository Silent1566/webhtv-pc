import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/explicit_episode.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';

VodPlayLine line(String flag, Map<String, String> episodes) => VodPlayLine(
  flag: flag,
  episodes: [
    for (final entry in episodes.entries)
      VodEpisode(name: entry.key, url: entry.value),
  ],
);

class _ExplicitDetailState extends AppState with ExternalMetaOff {
  _ExplicitDetailState({required super.paths, required super.log});

  Vod? responseVod;
  final playedTargets = <String>[];

  @override
  Site get selectedSite => Site(
    key: 'explicit-site',
    name: 'Explicit',
    type: 1,
    api: 'https://example.invalid/api',
  );

  @override
  SiteResult get detailResult => SiteResult(list: [?responseVod]);

  @override
  String get detailRequestVodId => 'explicit-vod';

  @override
  LoadPhase get detailPhase => LoadPhase.ready;

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}

  @override
  Future<PlaybackDecision?> resolvePlayback({
    required String episodeTarget,
    String? flag,
    String? vodId,
    int? qualityIndex,
    bool Function()? isCurrent,
    Site? siteOverride,
    String? preferredParseName,
    SiteService? serviceOverride,
  }) async {
    playedTargets.add(episodeTarget);
    throw AppError(AppErrorKind.siteCancelled, '测试不进入播放器');
  }
}

void main() {
  test('vod_play_id is typed, round trips, and stays out of extra', () {
    final vod = Vod.fromJson({
      'vod_id': '1',
      'vod_name': 'A',
      'vod_play_id': ' part-a ',
    })!;
    expect(vod.vodPlayId, 'part-a');
    expect(vod.extra.containsKey('vod_play_id'), isFalse);
    expect(Vod.fromJson(vod.toJson())!.vodPlayId, 'part-a');
    expect(Vod.fromJson({'vod_id': '1', 'vod_name': 'A'})!.vodPlayId, isNull);
  });

  test(
    'preferred line wins exact URL, then exact URL searches remaining lines',
    () {
      final lines = [
        line('one', {'1': 'u1', '2': 'u2'}),
        line('two', {'1': 'u1', '2': 'u3'}),
      ];
      final preferred = resolveExplicitEpisode(
        lines,
        'u1',
        preferredFlag: 'two',
      );
      expect(preferred?.line.flag, 'two');
      final remaining = resolveExplicitEpisode(
        lines,
        'u3',
        preferredFlag: 'one',
      );
      expect(remaining?.line.flag, 'two');
      expect(remaining?.episodeIndex, 1);
    },
  );

  test('normalized traditional and simplified names use number score and rare fallback', () {
    final lines = [
      line('one', {'第1集': 'u1', '第10集': 'u10'}),
      line('two', {'预告': 'trailer'}),
    ];
    expect(resolveExplicitEpisode(lines, '第10集')?.episode.url, 'u10');
    expect(resolveExplicitEpisode(lines, '預告')?.episode.url, 'trailer');
    expect(resolveExplicitEpisode(lines, '第2集'), isNull);
  });

  test('exact URL on another line beats a preferred-line name match', () {
    final lines = [
      line('preferred', {'Finale': 'other'}),
      line('fallback', {'Pilot': 'start', 'Ending': 'Finale'}),
    ];
    final match = resolveExplicitEpisode(
      lines,
      'Finale',
      preferredFlag: 'preferred',
    );
    expect(match?.line.flag, 'fallback');
    expect(match?.episode.url, 'Finale');
    expect(match?.episodeIndex, 1);
  });

  test('episode-number name lookup prefers the history line', () {
    final lines = [
      line('first', {'第2集': 'first-2', '第3集': 'first-3'}),
      line('history', {'第2集': 'history-2'}),
    ];
    final match = resolveExplicitEpisode(lines, '2', preferredFlag: 'history');
    expect(match?.line.flag, 'history');
    expect(match?.episode.url, 'history-2');
  });

  test('empty play id and empty lines never invent episode zero', () {
    final lines = [
      line('one', {'第1集': 'u1'}),
    ];
    expect(resolveExplicitEpisode(lines, ''), isNull);
    expect(resolveExplicitEpisode(const [], 'u1'), isNull);
  });

  test('history match uses raw URL by id, and normalized name otherwise', () {
    expect(
      matchesExplicitHistoryEpisode(
        historyEpisodeUrl: 'u2',
        historyEpisodeName: '第2集',
        episodeUrl: 'u2',
        episodeName: '第二集',
        matchById: true,
      ),
      isTrue,
    );
    expect(
      matchesExplicitHistoryEpisode(
        historyEpisodeUrl: 'u2',
        historyEpisodeName: '第2集',
        episodeUrl: 'u3',
        episodeName: '第2集',
        matchById: false,
      ),
      isTrue,
    );
    expect(
      matchesExplicitHistoryEpisode(
        historyEpisodeUrl: 'u2',
        historyEpisodeName: '預告',
        episodeUrl: 'u3',
        episodeName: '预告',
        matchById: false,
      ),
      isTrue,
    );
    expect(
      matchesExplicitHistoryEpisode(
        historyEpisodeUrl: 'u2',
        historyEpisodeName: '第2集',
        episodeUrl: 'u3',
        episodeName: '第3集',
        matchById: false,
      ),
      isFalse,
    );
  });

  group('detail explicit selection', () {
    late Directory directory;
    late _ExplicitDetailState state;
    late Vod vod;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('explicit-detail-');
      state = _ExplicitDetailState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${directory.path}/config',
            'data': '${directory.path}/data',
            'cache': '${directory.path}/cache',
            'state': '${directory.path}/state',
          },
        ),
        log: MemoryOnlyLogService(),
      );
      await state.bootstrap();
      vod = Vod(
        vodId: 'explicit-vod',
        vodName: 'Explicit Series',
        vodPlayFrom: r'one$$$two',
        vodPlayUrl: r'第1集$u1#第2集$u2$$$第1集$v1#第2集$v2',
        vodPlayId: 'u2',
      );
      state.responseVod = vod;
    });

    tearDown(() async {
      dismissAllToasts();
      state.dispose();
      await directory.delete(recursive: true);
    });

    Future<void> pumpDetail(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(state: state, vod: vod),
        ),
      );
      for (var index = 0; index < 6; index++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets(
      'hero copy and first playback honor explicit episode over history',
      (tester) async {
        state.recordProgress(
          vod: vod,
          flag: 'one',
          episodeName: '第1集',
          episodeId: 'u1',
          position: const Duration(seconds: 35),
          duration: const Duration(minutes: 5),
          siteKey: 'explicit-site',
          sourceKey: state.activeSourceKey,
        );
        await pumpDetail(tester);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('detail-hero-play')),
            matching: find.textContaining('第2集'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
        await tester.pump();
        expect(state.playedTargets, ['u2']);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'explicit miss is an error without fallback playback or source switch',
      (tester) async {
        state.responseVod = Vod(
          vodId: vod.vodId,
          vodName: vod.vodName,
          vodPlayFrom: vod.vodPlayFrom,
          vodPlayUrl: vod.vodPlayUrl,
          vodPlayId: 'missing',
        );
        vod = state.responseVod!;
        await pumpDetail(tester);
        expect(find.textContaining('指定的剧集不存在'), findsOneWidget);
        expect(find.byKey(const ValueKey('detail-hero-play')), findsNothing);
        expect(state.playedTargets, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('empty explicit detail is an error rather than episode zero', (
      tester,
    ) async {
      state.responseVod = null;
      await pumpDetail(tester);
      expect(find.textContaining('指定的剧集不存在'), findsOneWidget);
      expect(state.playedTargets, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
