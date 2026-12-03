import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/search_site_scope.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  late Directory temp;
  late AppState state;
  late _SourceClient client;
  setUp(() async {
    temp = Directory.systemTemp.createTempSync('navigation-state-');
    client = _SourceClient();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': temp.path,
          'data': temp.path,
          'cache': temp.path,
          'state': temp.path,
        },
      ),
      log: LogService(),
      httpClient: client,
    );
    await state.bootstrap();
    expect(
      await state.importConfig(
        jsonEncode({
          'sites': [
            {
              'key': 'nav',
              'name': '导航',
              'type': 1,
              'api': 'http://source.test/nav',
              'indexs': 1,
            },
            for (final key in ['a', 'b', 'c'])
              {
                'key': key,
                'name': key,
                'type': 1,
                'api': 'http://source.test/$key',
                'searchable': 1,
                'changeable': key == 'c' ? 0 : 1,
                'quickSearch': key == 'b' ? 0 : 1,
              },
          ],
        }),
      ),
      isTrue,
    );
  });
  tearDown(() {
    state.dispose();
    temp.deleteSync(recursive: true);
  });

  NavigationPlaybackTarget target() => NavigationPlaybackTarget(
    vod: Vod(vodId: 'nav-film', vodName: '测试电影', vodYear: '2026'),
    isMovie: true,
  );

  test(
    'navigation settings reject source overrides without an active config',
    () async {
      final settings = state.navigationPlaybackSettings.copyWith(
        maxMatchedSources: 15,
      );
      expect(await state.setNavigationPlaybackSettings(settings), isTrue);
      expect(state.navigationPlaybackSettings.maxMatchedSources, 15);
      expect(state.navigationPlaybackScopeKey, startsWith('config:'));
    },
  );

  test(
    'cancellation log preserves search hits while detail matching is pending',
    () async {
      final detailGate = Completer<void>();
      final detailStarted = Completer<void>();
      client.detailGate = detailGate;
      client.detailStarted = detailStarted;
      final settings = state.navigationPlaybackSettings.withConfig(
        state.navigationPlaybackScopeKey,
        NavigationSourceSelection(
          allSources: false,
          selectedSiteKeys: {'a'},
          prioritySiteKeys: ['a'],
        ),
      );
      expect(await state.setNavigationPlaybackSettings(settings), isTrue);
      final session = state.createNavigationPlaybackSession(target());
      final started = session.start();
      try {
        await detailStarted.future;
        expect(
          state.navigationPlaybackSearchSnapshot(session)!.results['a']!.list,
          hasLength(1),
        );
        state.cancelNavigationPlayback(session);
        final log = state.log.entries
            .where((e) => e.scope == 'navigation')
            .singleWhere((e) => e.message.contains('status=cancelled'));
        expect(log.message, contains('site=a status=cancelled searchItems=1'));
      } finally {
        if (!detailGate.isCompleted) {
          detailGate.complete();
        }
        await started;
        session.dispose();
      }
    },
  );

  test(
    'cancel log preserves published results instead of calling them discarded',
    () async {
      client.onRequest = (uri) {
        if (uri.path == '/c' && uri.queryParameters.containsKey('wd')) {
          state.cancelSearch();
        }
      };
      final outcome = await state.searchAll(
        '测试电影',
        maxConcurrency: 1,
        scope: SearchSiteScope.only(['a', 'b', 'c']),
      );
      expect(outcome.cancelled, isTrue);
      expect(outcome.results, hasLength(2));
      expect(outcome.totalItems, 2);
      final message = state.log.entries
          .lastWhere((e) => e.scope == 'search')
          .message;
      expect(message, contains('保留已发布来源=2 条目=2'));
      expect(message, contains('未完成来源=1'));
      expect(message, isNot(contains('丢弃 2 个在途结果')));
    },
  );

  test('automatic logs report eligibility and terminal matching counts without endpoints', () async {
    final session = state.createNavigationPlaybackSession(target());
    await session.start();
    final events = state.log.entries
        .where((e) => e.scope == 'navigation')
        .map((e) => e.message)
        .join('\n');
    expect(events, contains('event=matching_start'));
    expect(events, contains('eligible=2'));
    expect(events, contains('excludedChangeable=1'));
    expect(events, contains('timeoutSeconds=15'));
    expect(events, contains('event=matching_complete'));
    expect(events, contains('matched=2'));
    expect(events, contains('timedOut=0'));
    expect(events, isNot(contains('http://')));
    session.dispose();
  });

  test(
    'automatic range and priority are independent from ordinary search state',
    () async {
      final baseline = await state.searchAll('已有搜索');
      client.requests.clear();
      final settings = state.navigationPlaybackSettings.withConfig(
        state.navigationPlaybackScopeKey,
        NavigationSourceSelection(
          allSources: false,
          selectedSiteKeys: {'b'},
          prioritySiteKeys: ['b', 'a'],
        ),
      );
      expect(await state.setNavigationPlaybackSettings(settings), isTrue);
      final session = state.createNavigationPlaybackSession(target());
      await session.start();
      expect(session.matches.single.site.key, 'b');
      expect(
        client.requests
            .where((u) => u.queryParameters['wd'] != null)
            .map((u) => u.path),
        ['/b'],
      );
      expect(
        client.requests.every((u) => u.queryParameters['quick'] == null),
        isTrue,
      );
      expect(state.activeSearch, same(baseline));
      expect(state.activeSearch!.cancelled, isFalse);
      expect(state.selectedSite!.key, 'nav');
      session.dispose();
    },
  );

  test(
    'fallback reuses ordinary first page and completes quick and other sources',
    () async {
      final session = state.createNavigationPlaybackSession(target());
      await session.start();
      final snapshot = state.navigationPlaybackSearchSnapshot(session);
      expect(snapshot, isNotNull);
      expect(snapshot!.results.keys, containsAll(['a', 'b']));
      state.cancelNavigationPlayback();
      client.requests.clear();
      final outcome = await state.searchNavigationFallback(
        snapshot.keyword,
        snapshot,
      );
      final queried = client.requests.where(
        (u) => u.queryParameters.containsKey('wd'),
      );
      expect(queried.map((u) => u.path), containsAll(['/a', '/c']));
      expect(queried.any((u) => u.path == '/b'), isFalse);
      expect(outcome.entryOf('b')?.result?.list.single.vodId, 'film');
      expect(state.navigationPlaybackSearchSnapshot(session), isNull);
      session.dispose();
    },
  );

  test('TV history needs a proven consistent season, not the target season as a guess', () {
    final vod = Vod(
      vodId: 'nav-show',
      vodName: '剧集',
      vodYear: '2026',
      extra: {'media_type': 'tv', 'tmdb_season_number': 2},
    );
    void record(String id, String flag, String episode) => state.recordProgress(
      vod: Vod(vodId: id, vodName: vod.vodName, vodYear: vod.vodYear),
      flag: flag,
      episodeName: episode,
      episodeId: 'episode-$id',
      position: const Duration(minutes: 2),
      duration: const Duration(minutes: 40),
      siteKey: 'a',
      tmdbId: 42,
      mediaType: 'tv',
    );
    record('first', '第一季', '第3集');
    expect(
      state
          .navigationPlaybackTargetFor(vod, origin: state.selectedSite)
          .resumeSeed,
      isNull,
    );
    record('unknown', '高清', '第3集');
    expect(
      state
          .navigationPlaybackTargetFor(vod, origin: state.selectedSite)
          .resumeSeed,
      isNull,
    );
    record('right', '第二季', '第3集');
    final resumed = state.navigationPlaybackTargetFor(
      vod,
      origin: state.selectedSite,
    );
    expect(resumed.resumeSeed?.episodeName, '第3集');
    expect(resumed.seasonNumber, 2);
    record('conflict', '第一季', 'S02E03');
    expect(
      state
          .navigationPlaybackTargetFor(vod, origin: state.selectedSite)
          .resumeSeed
          ?.episodeId,
      'episode-right',
    );
  });

  test('list intent uses reliable same-title local history, not a newer different year', () {
    final film = Vod(vodId: 'nav-film', vodName: '测试电影', vodYear: '2026');
    void record(String id, String year, int seconds) => state.recordProgress(
      vod: Vod(vodId: id, vodName: film.vodName, vodYear: year),
      flag: '电影',
      episodeName: '正片',
      episodeId: 'entry-$id',
      position: Duration(seconds: seconds),
      duration: const Duration(minutes: 80),
      siteKey: 'a',
      tmdbId: 12,
      mediaType: 'movie',
    );
    record('right', '2026', 123);
    record('other-year', '1999', 498);
    final intent = state.navigationPlaybackTargetFor(
      film,
      origin: state.selectedSite,
    );
    expect(intent.isMovie, isTrue);
    expect(intent.resumeSeed?.positionMs, 123000);
  });

  test(
    'blocking a ready source invalidates the match and its active claim',
    () async {
      final session = state.createNavigationPlaybackSession(target());
      await session.start();
      final first = session.claimNext()!;
      final key = first.match.site.key;
      expect(await state.setSiteBlocked(key, true), isTrue);
      session.markPlaying(first.id);
      expect(session.hasStartedPlayback, isFalse);
      expect(session.matches.any((m) => m.site.key == key), isFalse);
      expect(
        await state.resolveNavigationPlaybackMatch(first.match, target()),
        isNull,
      );
      expect(session.claimNext()?.match.site.key, isNot(key));
      session.dispose();
    },
  );

  test(
    'replacing a session never hands its search results to a different title',
    () async {
      final first = state.createNavigationPlaybackSession(target());
      await first.start();
      final next = state.createNavigationPlaybackSession(
        NavigationPlaybackTarget(
          vod: Vod(vodId: 'other', vodName: '另一部电影', vodYear: '2026'),
          isMovie: true,
        ),
      );
      expect(first.cancelled, isTrue);
      final cancellation = state.log.entries.singleWhere(
        (entry) => entry.message.contains('event=cancel_requested'),
      );
      expect(cancellation.message, contains('reason=session_replaced'));
      expect(cancellation.message, contains('pending=0'));
      expect(state.navigationPlaybackSearchSnapshot(first), isNull);
      expect(state.navigationPlaybackSearchSnapshot(next)?.results, isEmpty);
      first.dispose();
      next.dispose();
    },
  );

  test(
    'source disabled reasons prevent automatic calls but remain visible',
    () {
      final options = {
        for (final option in state.navigationPlaybackSources)
          option.site.key: option,
      };
      expect(options['nav']!.enabled, isFalse);
      expect(options['c']!.enabled, isFalse);
      expect(options['c']!.disabledReason, contains('换源'));
      expect(options['a']!.enabled, isTrue);
    },
  );

  test(
    'matched request preserves actual source and playback identity',
    () async {
      final session = state.createNavigationPlaybackSession(target());
      await session.start();
      final match = session.matches.first;
      final request = await state.resolveNavigationPlaybackMatch(
        match,
        target(),
      );
      expect(request, isNotNull);
      expect(request!.siteKey, 'a');
      expect(request.vodId, 'film');
      expect(request.flag, match.line.flag);
      expect(request.playbackFlag, match.line.playbackFlag);
      expect(request.episodeTarget, match.episode.url);
      expect(request.lineRoutes[match.line.flag]!.siteKey, 'a');
      expect(state.selectedSite!.key, 'nav');
      session.dispose();
    },
  );

  test('work discovery collects seasonless lines without claiming an exact episode', () async {
    final session = state.createNavigationPlaybackSession(
      NavigationPlaybackTarget(
        vod: Vod(vodId: 'nav-film', vodName: '测试电影', vodYear: '2026'),
        episodeNumber: 1,
      ),
      collectSources: true,
    );
    await session.start();
    expect(session.collections.map((item) => item.site.key), ['a', 'b']);
    expect(session.matches, isEmpty);
    expect(session.collections.first.lines.single.playbackFlag, '正片');
    expect(
      client.requests.any((uri) => uri.queryParameters.containsKey('play')),
      isFalse,
    );
    session.dispose();
  });

  test(
    'background matching never asks for play or changes selected detail',
    () async {
      final before = state.selectedVod;
      final session = state.createNavigationPlaybackSession(target());
      await session.start();
      expect(session.matches.map((m) => m.site.key), ['a', 'b']);
      expect(
        client.requests.any((u) => u.queryParameters.containsKey('play')),
        isFalse,
      );
      expect(state.selectedVod, same(before));
      expect(
        client.requests
            .where((u) => u.path == '/a' && u.queryParameters['wd'] != null)
            .single
            .queryParameters['quick'],
        'true',
      );
      session.dispose();
    },
  );
}

class _SourceClient extends http.BaseClient {
  final requests = <Uri>[];
  void Function(Uri)? onRequest;
  Completer<void>? detailGate;
  Completer<void>? detailStarted;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    onRequest?.call(request.url);
    final q = request.url.queryParameters;
    if (q.containsKey('ids')) {
      detailStarted?.complete();
      await detailGate?.future;
    }
    final body = <String, Object?>{
      'page': 1,
      'pagecount': 1,
      'list': [
        if (q.containsKey('wd') || q.containsKey('ids'))
          {
            'vod_id': 'film',
            'vod_name': '测试电影',
            'vod_year': '2026',
            if (q.containsKey('ids')) 'vod_play_from': '正片',
            if (q.containsKey('ids'))
              'vod_play_url': r'正片$http://media.test/film.mp4',
          },
      ],
    };
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
    );
  }
}
