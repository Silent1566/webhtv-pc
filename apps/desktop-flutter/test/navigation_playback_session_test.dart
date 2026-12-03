import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/services/navigation_playback_session.dart';

Site source(String key) => Site(key: key, name: key, type: 3, api: 'api');
Vod film() => Vod(vodId: 'film', vodName: 'Film', vodYear: '2020');
NavigationPlaybackTarget target() =>
    NavigationPlaybackTarget(vod: film(), isMovie: true);

NavigationSourceMatchResult ready(Site site) {
  final line = VodPlayLine(
    flag: 'main',
    episodes: [VodEpisode(name: '正片', url: 'url')],
  );
  return NavigationSourceMatchResult(
    searchResults: [film()],
    match: NavigationPlaybackMatch(
      site: site,
      vod: film(),
      lines: [line],
      line: line,
      episodeIndex: 0,
      confidence: 'titleYear',
    ),
  );
}

NavigationPlaybackTarget seasonTarget() => NavigationPlaybackTarget(
  vod: film(),
  seasonNumber: 1,
  episodeNumber: 1,
  expectedEpisodeCounts: {1: 10},
);

NavigationSourceMatchResult seasonResult(
  String key,
  int count, {
  bool exact = false,
}) {
  final site = source(key);
  final vod = film();
  final line = VodPlayLine(
    flag: '正片',
    episodes: [
      for (var i = 1; i <= count; i++)
        VodEpisode(name: 'S01E$i', url: 'url/$i'),
    ],
  );
  return NavigationSourceMatchResult(
    match: exact
        ? NavigationPlaybackMatch(
            site: site,
            vod: vod,
            lines: [line],
            line: line,
            episodeIndex: 0,
            confidence: 'titleYear',
            seasonNumber: 1,
            episodeNumber: 1,
          )
        : null,
    collection: exact
        ? null
        : NavigationSourceCollection(
            site: site,
            vod: vod,
            lines: [line],
            confidence: 'titleYear',
          ),
  );
}

class ControlledMatcher {
  final calls = <String>[];
  final pending = <String, Completer<NavigationSourceMatchResult>>{};
  final cancellations = <String, RequestCancellation>{};

  Future<NavigationSourceMatchResult> call(
    Site site,
    NavigationPlaybackTarget target,
    RequestCancellation cancellation,
  ) {
    calls.add(site.key);
    cancellations[site.key] = cancellation;
    final result = Completer<NavigationSourceMatchResult>();
    pending[site.key] = result;
    return result.future;
  }

  void complete(String key, {bool matched = true}) => pending[key]!.complete(
    matched
        ? ready(source(key))
        : NavigationSourceMatchResult(
            searchResults: [film()],
            reason: 'no target',
          ),
  );
}

void main() {
  testWidgets('a source exactly at a 29 percent minimum counts immediately', (
    tester,
  ) async {
    final matcher = ControlledMatcher();
    final session = NavigationPlaybackSession(
      sites: [source('A'), source('B')],
      target: NavigationPlaybackTarget(
        vod: film(),
        seasonNumber: 1,
        expectedEpisodeCounts: {1: 100},
      ),
      settings: NavigationPlaybackSettings(
        maxMatchedSources: 1,
        minEpisodeCompletenessPercent: 29,
      ),
      matcher: matcher.call,
    );
    addTearDown(session.dispose);
    session.start();
    matcher.pending['A']!.complete(seasonResult('A', 29));
    await tester.pump();
    expect(session.collections.map((c) => c.site.key), ['A']);
    expect(matcher.cancellations['B']!.isCancelled, isTrue);
  });

  testWidgets(
    'early short collections do not occupy slots needed by three complete sources',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [
          for (final key in ['A', 'B', 'C', 'D', 'E']) source(key),
        ],
        target: seasonTarget(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
      );
      addTearDown(session.dispose);
      final done = session.start();
      matcher.pending['A']!.complete(seasonResult('A', 3));
      await tester.pump();
      expect(session.collections, isEmpty);
      matcher.pending['D']!.complete(seasonResult('D', 8));
      matcher.pending['C']!.complete(seasonResult('C', 9));
      await tester.pump();
      expect(session.collections.map((c) => c.site.key), ['C', 'D']);
      expect(session.matchingComplete, isFalse);
      matcher.pending['B']!.complete(seasonResult('B', 10));
      await tester.pump();
      await done;
      expect(session.collections.map((c) => c.site.key), ['B', 'C', 'D']);
      expect(matcher.cancellations['E']!.isCancelled, isTrue);
    },
  );

  testWidgets(
    'exhaustion fills only remaining source slots in descending backup coverage',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [
          for (final key in ['A', 'B', 'C', 'D', 'E']) source(key),
        ],
        target: seasonTarget(),
        settings: NavigationPlaybackSettings(maxMatchedSources: 3),
        matcher: matcher.call,
      );
      addTearDown(session.dispose);
      final done = session.start();
      for (final (key, count) in [('C', 5), ('A', 3), ('E', 8), ('D', 7)]) {
        matcher.pending[key]!.complete(seasonResult(key, count));
      }
      await tester.pump();
      expect(session.collections.map((c) => c.site.key), ['E']);
      matcher.pending['B']!.complete(seasonResult('B', 5));
      await tester.pump();
      await done;
      expect(session.collections.map((c) => c.site.key), ['E', 'D', 'B']);
    },
  );

  testWidgets(
    'exact playback holds short matches until completion then ranks backups',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B'), source('C')],
        target: seasonTarget(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
      );
      addTearDown(session.dispose);
      final done = session.start();
      matcher.pending['A']!.complete(seasonResult('A', 3, exact: true));
      await tester.pump();
      expect(session.claimNext(), isNull);
      matcher.pending['C']!.complete(seasonResult('C', 8, exact: true));
      await tester.pump();
      final first = session.claimNext()!;
      expect(first.match.site.key, 'C');
      session.markFailed(first.id, StateError('cannot resolve video'));
      expect(session.claimNext(), isNull);
      matcher.pending['B']!.complete(seasonResult('B', 6, exact: true));
      await tester.pump();
      await done;
      expect(session.claimNext()?.match.site.key, 'B');
    },
  );

  testWidgets(
    'disabling completeness accepts an early short source immediately',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B')],
        target: seasonTarget(),
        settings: NavigationPlaybackSettings(
          maxMatchedSources: 1,
          preferCompleteSources: false,
        ),
        matcher: matcher.call,
      );
      addTearDown(session.dispose);
      final done = session.start();
      matcher.pending['A']!.complete(seasonResult('A', 3, exact: true));
      await tester.pump();
      await done;
      expect(session.claimNext()?.match.site.key, 'A');
      expect(matcher.cancellations['B']!.isCancelled, isTrue);
    },
  );

  testWidgets('three valid sources stop in-flight and queued matching', (
    tester,
  ) async {
    final matcher = ControlledMatcher();
    final session = NavigationPlaybackSession(
      sites: [
        for (final key in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H']) source(key),
      ],
      target: target(),
      settings: NavigationPlaybackSettings(),
      matcher: matcher.call,
      maxConcurrency: 3,
    );
    addTearDown(session.dispose);
    final done = session.start();
    matcher.complete('A', matched: false);
    await tester.pump();
    matcher.complete('D');
    await tester.pump();
    matcher.complete('C');
    await tester.pump();
    expect(session.matchingComplete, isFalse);
    matcher.complete('E');
    await tester.pump();
    expect(session.matchingComplete, isTrue);
    await done;
    expect(session.cancelled, isFalse);
    expect(session.matches.map((match) => match.site.key), ['C', 'D', 'E']);
    expect(matcher.calls, ['A', 'B', 'C', 'D', 'E', 'F']);
    expect(matcher.cancellations['B']!.isCancelled, isTrue);
    expect(matcher.cancellations['F']!.isCancelled, isTrue);
    matcher.complete('B');
    matcher.pending['F']!.completeError(StateError('late failure'));
    await tester.pump();
    expect(session.matches.map((match) => match.site.key), ['C', 'D', 'E']);
    expect(session.claimNext()?.match.site.key, 'D');
  });

  testWidgets('duplicate configured source keys are only dispatched once', (
    tester,
  ) async {
    final matcher = ControlledMatcher();
    final session = NavigationPlaybackSession(
      sites: [source('A'), source('A'), source('B')],
      target: target(),
      settings: NavigationPlaybackSettings(maxMatchedSources: 2),
      matcher: matcher.call,
    );
    addTearDown(session.dispose);
    session.start();
    expect(matcher.calls, ['A', 'B']);
    matcher.complete('A');
    matcher.complete('B');
    await tester.pump();
    expect(session.matches.map((match) => match.site.key), ['A', 'B']);
  });

  testWidgets(
    'A and B match simultaneously and default immediately claims ready B',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
        maxConcurrency: 2,
      );
      final done = session.start();
      expect(matcher.calls, ['A', 'B']);
      matcher.complete('B');
      await tester.pump();
      expect(session.sources.first.stage, NavigationSourceStage.matching);
      final attempt = session.claimNext();
      expect(attempt?.match.site.key, 'B');
      expect(session.claimNext(), isNull);
      session.markPlaying(attempt!.id);
      matcher.complete('A');
      await tester.pump();
      await done;
      expect(session.matches.map((m) => m.site.key), ['A', 'B']);
      expect(session.claimNext(), isNull);
      session.dispose();
    },
  );

  testWidgets(
    'lower priority ready source never waits for a higher unfinished source',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
      );
      final done = session.start();
      matcher.complete('B');
      await tester.pump();
      expect(session.claimNext()?.match.site.key, 'B');
      matcher.complete('A', matched: false);
      await tester.pump();
      await done;
      expect(session.matches.map((match) => match.site.key), ['B']);
      session.dispose();
    },
  );

  testWidgets('queued C receives its full budget only after dispatch', (
    tester,
  ) async {
    final matcher = ControlledMatcher();
    final session = NavigationPlaybackSession(
      sites: [source('A'), source('B'), source('C')],
      target: target(),
      settings: NavigationPlaybackSettings(),
      matcher: matcher.call,
      maxConcurrency: 2,
      matchTimeout: const Duration(seconds: 5),
    );
    final done = session.start();
    expect(matcher.calls, ['A', 'B']);
    await tester.pump(const Duration(seconds: 4));
    matcher.complete('B', matched: false);
    await tester.pump();
    expect(matcher.calls, ['A', 'B', 'C']);
    await tester.pump(const Duration(seconds: 4));
    expect(session.sources[2].stage, NavigationSourceStage.matching);
    await tester.pump(const Duration(seconds: 1));
    await done;
    expect(session.sources[2].stage, NavigationSourceStage.timedOut);
    expect(matcher.cancellations['C']!.isCancelled, isTrue);
    expect(session.completedCount, 3);
    session.dispose();
  });

  testWidgets(
    'failed attempts are never reoffered and stale receipts cannot overlap opens',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
      );
      final done = session.start();
      matcher.complete('B');
      await tester.pump();
      final first = session.claimNext()!;
      matcher.complete('A');
      await tester.pump();
      await done;
      expect(session.matchingComplete, isTrue);
      expect(session.exhausted, isFalse);
      expect(session.claimNext(), isNull);
      session.markFailed(first.id, StateError('open failed'));
      final second = session.claimNext()!;
      expect(second.match.site.key, 'A');
      expect(second.id, isNot(first.id));
      session.markPlaying(first.id);
      session.markFailed(first.id, StateError('late fail'));
      expect(session.hasStartedPlayback, isFalse);
      expect(session.claimNext(), isNull);
      expect(session.exhausted, isFalse);
      session.markFailed(second.id, StateError('failed too'));
      expect(session.exhausted, isTrue);
      expect(session.claimNext(), isNull);
      expect(session.matches.map((m) => m.site.key), ['A', 'B']);
      expect(session.sources[0].result!.searchResults.single.vodId, 'film');
      session.dispose();
    },
  );

  testWidgets(
    'first playing locks claims but C continues matching in background',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B'), source('C')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
        maxConcurrency: 2,
      );
      final done = session.start();
      matcher.complete('B');
      await tester.pump();
      final attempt = session.claimNext()!;
      expect(matcher.calls, ['A', 'B', 'C']);
      session.markPlaying(attempt.id);
      expect(session.hasStartedPlayback, isTrue);
      expect(session.matchingComplete, isFalse);
      matcher.complete('A');
      matcher.complete('C');
      await tester.pump();
      await done;
      expect(session.matches.map((m) => m.site.key), ['A', 'B', 'C']);
      expect(session.hasStartedPlayback, isTrue);
      expect(session.exhausted, isFalse);
      expect(session.claimNext(), isNull);
      session.dispose();
    },
  );

  testWidgets(
    'cancellation ignores late resolve and reject and cancels only local requests',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B'), source('C')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
        maxConcurrency: 2,
      );
      final done = session.start();
      var notifications = 0;
      session.addListener(() => notifications++);
      session.cancel();
      await done;
      await tester.pump();
      final atCancel = notifications;
      expect(session.cancelled, isTrue);
      expect(matcher.cancellations.values.every((r) => r.isCancelled), isTrue);
      expect(matcher.calls, ['A', 'B']);
      matcher.complete('A');
      matcher.pending['B']!.completeError(StateError('late rejected'));
      await tester.pump();
      expect(
        session.sources.map((s) => s.stage),
        everyElement(NavigationSourceStage.cancelled),
      );
      expect(session.matches, isEmpty);
      expect(session.claimNext(), isNull);
      expect(session.exhausted, isFalse);
      expect(notifications, atCancel);
      session.dispose();
    },
  );

  testWidgets(
    'all more than twelve selected sources are attempted with bounded concurrency',
    (tester) async {
      final matcher = ControlledMatcher();
      final input = List.generate(15, (i) => source('s$i'));
      final session = NavigationPlaybackSession(
        sites: input,
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
        maxConcurrency: 2,
      );
      final done = session.start();
      for (var i = 0; i < 15; i++) {
        expect(
          matcher.calls.length - session.completedCount,
          lessThanOrEqualTo(2),
        );
        matcher.complete('s$i', matched: false);
        await tester.pump();
      }
      await done;
      expect(matcher.calls, input.map((s) => s.key));
      expect(session.completedCount, 15);
      expect(session.exhausted, isTrue);
      expect(
        session.sources.every((s) => s.result!.searchResults.isNotEmpty),
        isTrue,
      );
      session.dispose();
    },
  );

  testWidgets(
    'single source details share the search deadline rather than restarting it',
    (tester) async {
      final search = Completer<void>();
      final detail = Completer<NavigationSourceMatchResult>();
      RequestCancellation? local;
      final session = NavigationPlaybackSession(
        sites: [source('A')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matchTimeout: const Duration(seconds: 5),
        matcher: (site, target, cancellation) async {
          local = cancellation;
          await cancellation.bind(search.future);
          return cancellation.bind(detail.future);
        },
      );
      final done = session.start();
      await tester.pump(const Duration(seconds: 4));
      search.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await done;
      expect(session.sources.single.stage, NavigationSourceStage.timedOut);
      expect(local!.isCancelled, isTrue);
      detail.completeError(StateError('late detail error'));
      await tester.pump();
      expect(session.matches, isEmpty);
      session.dispose();
    },
  );

  testWidgets('empty selected scope completes and no matcher is called', (
    tester,
  ) async {
    final matcher = ControlledMatcher();
    final session = NavigationPlaybackSession(
      sites: [],
      target: target(),
      settings: NavigationPlaybackSettings(),
      matcher: matcher.call,
    );
    expect(session.exhausted, isFalse);
    await session.start();
    expect(matcher.calls, isEmpty);
    expect(session.matchingComplete, isTrue);
    expect(session.exhausted, isTrue);
    session.dispose();
  });

  testWidgets(
    'matcher errors retain evidence without blocking another ready source',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
      );
      final done = session.start();
      matcher.complete('B');
      matcher.pending['A']!.completeError(StateError('source failed'));
      await tester.pump();
      await done;
      expect(session.sources.first.stage, NavigationSourceStage.failed);
      expect(session.sources.first.error, isA<StateError>());
      expect(session.claimNext()?.match.site.key, 'B');
      session.dispose();
    },
  );

  testWidgets(
    'disposing a session immediately cancels deadlines and ignores old attempt receipts',
    (tester) async {
      final matcher = ControlledMatcher();
      final session = NavigationPlaybackSession(
        sites: [source('A'), source('B')],
        target: target(),
        settings: NavigationPlaybackSettings(),
        matcher: matcher.call,
      );
      final done = session.start();
      matcher.complete('B');
      await tester.pump();
      final attempt = session.claimNext()!;
      session.dispose();
      session.markPlaying(attempt.id);
      session.markFailed(attempt.id, StateError('late failed'));
      matcher.pending['A']!.completeError(StateError('late resolve failure'));
      await tester.pump();
      await done;
      expect(session.cancelled, isTrue);
      expect(session.hasStartedPlayback, isFalse);
      expect(session.claimNext(), isNull);
    },
  );

  testWidgets('matching never modifies source scope or input priority', (
    tester,
  ) async {
    final matcher = ControlledMatcher();
    final input = [source('B'), source('C')];
    final session = NavigationPlaybackSession(
      sites: input,
      target: target(),
      settings: NavigationPlaybackSettings(),
      matcher: matcher.call,
      maxConcurrency: 1,
    );
    input.add(source('A'));
    final done = session.start();
    matcher.complete('B', matched: false);
    await tester.pump();
    matcher.complete('C', matched: false);
    await tester.pump();
    await done;
    expect(matcher.calls, ['B', 'C']);
    expect(session.sources.map((s) => s.site.key), ['B', 'C']);
    session.dispose();
  });
}
