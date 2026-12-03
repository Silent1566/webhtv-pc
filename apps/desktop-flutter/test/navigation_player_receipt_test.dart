// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/navigation_playback_session.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'live_playback_session_test.dart' show fixture;
import 'player_live_controls_test.dart'
    show MediaJournal, mount, flush, unmount;
import 'support/libmpv_guard.dart';

NavigationPlaybackSession singleSourceSession() {
  final site = Site(key: 'a', name: 'A', type: 1, api: 'http://a');
  final vod = Vod(vodId: 'film', vodName: '电影');
  final line = VodPlayLine(
    flag: '正片',
    episodes: [VodEpisode(name: '正片', url: 'http://media')],
  );
  return NavigationPlaybackSession(
    sites: [site],
    target: NavigationPlaybackTarget(vod: vod, isMovie: true),
    settings: NavigationPlaybackSettings(),
    matcher: (s, t, c) async => NavigationSourceMatchResult(
      match: NavigationPlaybackMatch(
        site: s,
        vod: vod,
        lines: [line],
        line: line,
        episodeIndex: 0,
        confidence: 'tmdb',
      ),
    ),
  );
}

void main() {
  testWidgets(
    'cancelling a pending native navigation open stops it and ignores a late success',
    (tester) async {
      final f = fixture();
      final session = singleSourceSession();
      await session.start();
      final attempt = session.claimNext()!;
      final gate = Completer<void>();
      final journal = MediaJournal()..gates[f.session.request.url] = gate;
      var failures = 0;
      await mount(
        tester,
        PlayerPage(
          state: f.state,
          request: f.session.request,
          navigationSession: session,
          navigationAttemptId: attempt.id,
          onNavigationInitialFailure: () => failures++,
        ),
        journalOverride: journal,
      );
      session.cancel();
      await flush(tester);
      expect(journal.stops, greaterThan(0));
      gate.complete();
      await flush(tester);
      expect(session.hasStartedPlayback, isFalse);
      expect(failures, 0);
      await unmount(tester);
      session.dispose();
    },
    skip: libmpvUnavailableReason != null,
  );

  testWidgets(
    'duration-only navigation open eventually reports failure, not playing',
    (tester) async {
      final f = fixture();
      final session = singleSourceSession();
      await session.start();
      final attempt = session.claimNext()!;
      final journal = MediaJournal()..durationOnly.add(f.session.request.url);
      var failures = 0;
      await mount(
        tester,
        PlayerPage(
          state: f.state,
          request: f.session.request,
          navigationSession: session,
          navigationAttemptId: attempt.id,
          onNavigationInitialFailure: () => failures++,
        ),
        journalOverride: journal,
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 182));
        await flush(tester);
      }
      expect(session.hasStartedPlayback, isFalse);
      expect(failures, 1);
      await unmount(tester);
      session.dispose();
    },
    skip: libmpvUnavailableReason != null,
  );
  testWidgets(
    'player confirms true playing once and background results never reopen media',
    (tester) async {
      final f = fixture();
      final a = Site(key: 'a', name: 'A', type: 1, api: 'http://a');
      final b = Site(key: 'b', name: 'B', type: 1, api: 'http://b');
      final vod = Vod(vodId: 'film', vodName: '电影');
      final line = VodPlayLine(
        flag: '正片',
        episodes: [VodEpisode(name: '正片', url: 'http://media')],
      );
      NavigationPlaybackMatch match(Site s) => NavigationPlaybackMatch(
        site: s,
        vod: vod,
        lines: [line],
        line: line,
        episodeIndex: 0,
        confidence: 'tmdb',
      );
      final later = Completer<NavigationSourceMatchResult>();
      final session = NavigationPlaybackSession(
        sites: [a, b],
        target: NavigationPlaybackTarget(vod: vod, isMovie: true),
        settings: NavigationPlaybackSettings(),
        matcher: (s, t, c) async => s.key == 'a'
            ? NavigationSourceMatchResult(match: match(a))
            : later.future,
      );
      unawaited(session.start());
      await tester.pump();
      final attempt = session.claimNext()!;
      var failures = 0;
      final media = await mount(
        tester,
        PlayerPage(
          state: f.state,
          request: f.session.request,
          navigationSession: session,
          navigationAttemptId: attempt.id,
          onNavigationInitialFailure: () => failures++,
        ),
      );
      expect(session.hasStartedPlayback, isTrue);
      final opened = media.opened.length;
      later.complete(NavigationSourceMatchResult(match: match(b)));
      await flush(tester);
      expect(session.matches, hasLength(2));
      expect(media.opened.length, opened);
      expect(failures, 0);
      expect(session.claimNext(), isNull);
      await unmount(tester);
      session.dispose();
    },
  );
  testWidgets(
    'initial native open failure reports once without claiming success',
    (tester) async {
      final f = fixture();
      final source = Site(key: 'a', name: 'A', type: 1, api: 'http://a');
      final vod = Vod(vodId: 'film', vodName: '电影');
      final line = VodPlayLine(
        flag: '正片',
        episodes: [VodEpisode(name: '正片', url: 'http://media')],
      );
      final session = NavigationPlaybackSession(
        sites: [source],
        target: NavigationPlaybackTarget(vod: vod, isMovie: true),
        settings: NavigationPlaybackSettings(),
        matcher: (s, t, c) async => NavigationSourceMatchResult(
          match: NavigationPlaybackMatch(
            site: s,
            vod: vod,
            lines: [line],
            line: line,
            episodeIndex: 0,
            confidence: 'tmdb',
          ),
        ),
      );
      unawaited(session.start());
      await tester.pump();
      final attempt = session.claimNext()!;
      var failures = 0;
      await mount(
        tester,
        PlayerPage(
          state: f.state,
          request: f.session.request,
          navigationSession: session,
          navigationAttemptId: attempt.id,
          onNavigationInitialFailure: () => failures++,
        ),
        failed: {f.session.request.url},
      );
      await flush(tester);
      expect(failures, 1);
      expect(session.hasStartedPlayback, isFalse);
      await unmount(tester);
      session.dispose();
    },
    skip: libmpvUnavailableReason != null,
  );
}
