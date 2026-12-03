import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/navigation_playback_session.dart';
import 'package:webhtv_pc/ui/navigation_playback_candidates.dart';

void main() {
  testWidgets('background candidates only switch on explicit click', (
    tester,
  ) async {
    final source = Site(key: 'a', name: '来源 A', type: 1, api: 'http://test');
    final vod = Vod(vodId: 'film', vodName: '电影');
    final line = VodPlayLine(
      flag: '正片',
      episodes: [VodEpisode(name: '正片', url: 'http://media')],
    );
    final match = NavigationPlaybackMatch(
      site: source,
      vod: vod,
      lines: [line],
      line: line,
      episodeIndex: 0,
      confidence: 'tmdb',
    );
    final session = NavigationPlaybackSession(
      sites: [source],
      target: NavigationPlaybackTarget(vod: vod, isMovie: true),
      settings: NavigationPlaybackSettings(),
      matcher: (s, t, c) async => NavigationSourceMatchResult(match: match),
    );
    var switches = 0;
    await session.start();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NavigationPlaybackCandidates(
            session: session,
            onSelected: (_) => switches++,
          ),
        ),
      ),
    );
    expect(switches, 0);
    expect(find.text('来源 A'), findsOneWidget);
    expect(find.textContaining('播放待验证'), findsOneWidget);
    expect(find.textContaining('TMDB 身份一致'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('navigation-candidate-${match.key}')));
    expect(switches, 1);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NavigationPlaybackCandidates(
            session: session,
            currentSiteKey: source.key,
            onSelected: (_) => switches++,
          ),
        ),
      ),
    );
    expect(find.text('来源 A'), findsNothing);
    expect(find.text('暂未匹配到其他来源'), findsOneWidget);
    expect(switches, 1);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });
}
