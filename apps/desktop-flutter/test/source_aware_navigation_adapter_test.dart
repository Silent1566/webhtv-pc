import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/spider_account.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/navigation_playback_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';

import 'support/detail_test_seams.dart';

void main() {
  late Directory temp;
  late AppState state;
  late List<Uri> requests;
  Site origin({required bool navigation, bool changeable = true}) => Site(
    key: 'origin',
    name: 'Origin',
    type: 1,
    api: 'http://fixture.test/origin',
    indexs: navigation ? 1 : 0,
    changeable: changeable,
  );
  NavigationPlaybackTarget target({Vod? vod}) => NavigationPlaybackTarget(
    vod: vod ?? Vod(vodId: 'entry', vodName: 'Series'),
    identity: TmdbIdentity.of(TmdbMediaType.tv, 123),
    seasonNumber: 2,
    episodeNumber: 3,
    resumeSeasonNumber: 2,
    resumeSeed: const ResumeSeed(
      flag: 'Season 2',
      episodeId: 'episode-3',
      episodeName: 'S02E03',
      positionMs: 42000,
      durationMs: 1200000,
    ),
    expectedEpisodeCounts: const {2: 8},
    knownRegularSeasonNumbers: const {1, 2},
  );

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('source-aware-adapter-');
    requests = [];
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
      httpClient: MockClient((request) async {
        requests.add(request.url);
        return http.Response('{"page":1,"pagecount":1,"list":[]}', 200);
      }),
    );
    await bootstrapWithoutExternalMeta(state);
    await state.importConfig(
      jsonEncode({
        'sites': [
          {
            'key': 'nav',
            'name': 'Navigation',
            'type': 1,
            'api': 'http://fixture.test/nav',
            'indexs': 1,
            'searchable': 0,
          },
          {
            'key': 'search',
            'name': 'Search fixture',
            'type': 1,
            'api': 'http://fixture.test/search',
            'searchable': 1,
          },
        ],
      }),
    );
    await state.setNavigationPlaybackSettings(
      state.navigationPlaybackSettings.copyWith(
        mode: NavigationPlaybackMode.sourceAware,
      ),
    );
    requests.clear();
  });
  tearDown(() async {
    state.dispose();
    await state.log.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<Widget> route(
    WidgetTester tester, {
    required NavigationPlaybackTarget intent,
    Site? site,
  }) async {
    late Widget result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            result = NavigationPlaybackPage(
              state: state,
              target: intent,
              originSite: site,
            ).build(context);
            return const SizedBox();
          },
        ),
      ),
    );
    return result;
  }

  for (final navigation in [true, false]) {
    for (final changeable in [true, false]) {
      testWidgets(
        'sourceAware explicit navigation=$navigation changeable=$changeable',
        (tester) async {
          final intent = target();
          final site = origin(navigation: navigation, changeable: changeable);
          final result = await route(tester, intent: intent, site: site);
          if (navigation) {
            expect(result, isA<SearchRoutePage>());
            final search = (result as SearchRoutePage).child;
            expect(search.navigationTarget, same(intent));
            expect(search.identityHint, same(intent.identity));
            expect(search.resumeSeed, same(intent.resumeSeed));
            expect(search.initialKeyword, intent.vod.vodName);
          } else {
            expect(state.selectedSite?.indexs, 1);
            expect(result, isA<DetailPage>());
            expect((result as DetailPage).siteOverride, same(site));
            expect(result.navigationTarget, same(intent));
          }
        },
      );
    }
  }
  testWidgets('real entry without origin uses selected navigation source', (
    tester,
  ) async {
    expect(state.selectedSite?.indexs, 1);
    expect(await route(tester, intent: target()), isA<SearchRoutePage>());
  });
  for (final id in ['', '   ']) {
    testWidgets('synthetic id "$id" never borrows selected navigation source', (
      tester,
    ) async {
      expect(state.selectedSite?.indexs, 1);
      expect(
        await route(
          tester,
          intent: target(
            vod: Vod(vodId: id, vodName: 'Series'),
          ),
        ),
        isA<DetailPage>(),
      );
    });
  }
  final nonFilms = {
    'folder': Vod(vodId: 'folder', vodName: 'Folder', vodTag: 'folder'),
    'category': Vod(
      vodId: 'category',
      vodName: 'Category',
      extra: const {'cate': false},
    ),
    'action': Vod(vodId: 'action', vodName: 'Action', vodTag: 'action'),
    'account': Vod(
      vodId: 'quarkmanual',
      vodName: 'Account',
      extra: const {
        VodAccountActionKey: {
          'version': 1,
          'provider': 'quark',
          'operation': 'edit',
        },
      },
    ),
  };
  for (final entry in nonFilms.entries) {
    testWidgets('sourceAware ${entry.key} stays outside film search', (
      tester,
    ) async {
      expect(
        await route(
          tester,
          intent: target(vod: entry.value),
          site: origin(navigation: true),
        ),
        isA<DetailPage>(),
      );
    });
  }
  for (final mode in [
    NavigationPlaybackMode.autoPlay,
    NavigationPlaybackMode.legacy,
    NavigationPlaybackMode.search,
  ]) {
    testWidgets('${mode.name} retains existing adapter routing', (
      tester,
    ) async {
      await tester.runAsync(
        () => state.setNavigationPlaybackSettings(
          state.navigationPlaybackSettings.copyWith(mode: mode),
        ),
      );
      for (final vod in [
        Vod(vodId: 'entry', vodName: 'Series'),
        ...nonFilms.values,
      ]) {
        final result = await route(
          tester,
          intent: target(vod: vod),
          site: origin(navigation: true),
        );
        expect(
          result,
          mode == NavigationPlaybackMode.search
              ? isA<SearchRoutePage>()
              : isA<DetailPage>(),
        );
      }
    });
  }
  testWidgets(
    'navigation source mounts one search with intact intent and inline back',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final intent = target();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('Adapter caller')),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => NavigationPlaybackPage(
              state: state,
              target: intent,
              originSite: origin(navigation: true, changeable: false),
            ),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(SearchRoutePage), findsOneWidget);
      expect(find.byType(DetailPage), findsNothing);
      final search = tester.widget<SearchPage>(find.byType(SearchPage));
      expect(search.navigationTarget, same(intent));
      expect(search.identityHint, same(intent.identity));
      expect(search.resumeSeed, same(intent.resumeSeed));
      await tester.runAsync(() async {});
      await tester.pumpAndSettle();
      expect(
        requests.where((uri) => uri.queryParameters['wd'] == 'Series'),
        hasLength(1),
      );
      expect(
        requests.where(
          (uri) =>
              uri.queryParameters.containsKey('ids') ||
              uri.queryParameters.containsKey('play'),
        ),
        isEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await tester.pumpAndSettle();
      expect(find.text('Adapter caller'), findsOneWidget);
      expect(find.byType(SearchPage), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
