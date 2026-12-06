import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/navigation_playback_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';

import 'detail_shell_navigation_visual_test.dart' show mountFlowRoot;
import 'support/detail_test_seams.dart';
import 'support/widget_settle.dart';

Future<void> _wakeDock(WidgetTester tester) async {
  final dock = find.byKey(const ValueKey('shell-dock'));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  final viewport = tester.view.physicalSize / tester.view.devicePixelRatio;
  await mouse.addPointer(location: const Offset(10, 300));
  await mouse.moveTo(
    Offset(tester.getRect(dock).center.dx, viewport.height - 1),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await mouse.removePointer();
}

class _EntryClient extends http.BaseClient {
  final calls = <Uri>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls.add(request.url);
    final q = request.url.queryParameters;
    final isNav = request.url.path == '/nav';
    final body = {
      'page': 1,
      'pagecount': 1,
      'list': [
        if (isNav || q.containsKey('wd') || q.containsKey('ids'))
          {
            'vod_id': isNav ? 'nav-film' : 'film',
            'vod_name': '测试电影',
            'vod_year': '2026',
            if (!isNav && q.containsKey('ids')) 'vod_play_from': '正片',
            if (!isNav && q.containsKey('ids'))
              'vod_play_url': '正片\$http://media.test${request.url.path}/1.mp4',
          },
      ],
    };
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
    );
  }
}

void main() {
  late Directory temp;
  late AppState state;
  late _EntryClient client;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('search-entrypoints-');
    client = _EntryClient();
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': temp.path,
          'data': temp.path,
          'cache': temp.path,
          'state': temp.path,
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: client,
    );
    await state.bootstrap();
    await File('${temp.path}/usage-boundary-accepted')
        .writeAsString('search entrypoint fixture');
    await state.setExternalMetaEnabled(false);
    await state.importConfig(
      jsonEncode({
        'sites': [
          {
            'key': 'nav',
            'name': '导航',
            'type': 1,
            'api': 'http://test/nav',
            'indexs': 1,
            'changeable': 0,
          },
          {'key': 'a', 'name': '来源A', 'type': 1, 'api': 'http://test/a'},
        ],
      }),
    );
    await state.setNavigationPlaybackSettings(
      state.navigationPlaybackSettings.copyWith(
        mode: NavigationPlaybackMode.search,
      ),
    );
  });

  tearDown(() {
    state.dispose();
    temp.deleteSync(recursive: true);
  });

  for (final mode in [
    NavigationPlaybackMode.search,
    NavigationPlaybackMode.sourceAware,
  ]) {
    for (final changeable in [0, 1]) {
      testWidgets(
        'browse search mode=$mode changeable=$changeable retains shell and target',
        (tester) async {
          await tester.runAsync(() async {
            await state.importConfig(
              jsonEncode({
                'sites': [
                  {
                    'key': 'nav',
                    'name': '导航',
                    'type': 1,
                    'api': 'http://test/nav',
                    'indexs': 1,
                    'changeable': changeable,
                  },
                  {
                    'key': 'a',
                    'name': '来源A',
                    'type': 1,
                    'api': 'http://test/a',
                  },
                ],
              }),
            );
            await state.setNavigationPlaybackSettings(
              state.navigationPlaybackSettings.copyWith(mode: mode),
            );
          });
          await mountFlowRoot(tester, state);
          await _wakeDock(tester);
          await tester.tap(find.byKey(const ValueKey('shell-dock-item-1')));
          await settle(tester);
          expect(find.byType(BrowsePage), findsOneWidget);
          final root = tester.state(find.byType(AppShell));
          client.calls.clear();
          await tester.tap(find.text('测试电影').first);
          await settle(tester);

          expect(find.byType(SearchRoutePage), findsOneWidget);
          expect(find.byType(SearchPage), findsOneWidget);
          expect(
            find.byKey(const ValueKey('search-route-back')),
            findsOneWidget,
          );
          expect(find.byType(AppBar), findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('search-input-row')),
              matching: find.byKey(const ValueKey('search-route-back')),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widget<Row>(
                  find
                      .ancestor(
                        of: find.byKey(const ValueKey('search-input')),
                        matching: find.byType(Row),
                      )
                      .first,
                )
                .children
                .first,
            isA<BackButton>(),
          );
          expect(find.text('返回推荐'), findsNothing);
          expect(find.byKey(const ValueKey('search-cancel')), findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('search-input')),
              matching: find.byTooltip('清空搜索'),
            ),
            findsOneWidget,
          );
          expect(find.byType(AppShell, skipOffstage: false), findsOneWidget);
          expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
          expect(
            shellDockBottomInsetOf(tester.element(find.byType(SearchPage))),
            kShellDockContentClearance,
          );
          final searchPage = tester.widget<SearchPage>(find.byType(SearchPage));
          expect(searchPage.navigationTarget?.vod.vodId, 'nav-film');
          expect(
            client.calls
                .where((uri) => uri.queryParameters.containsKey('wd'))
                .map((uri) => uri.path),
            unorderedEquals(['/nav', '/a']),
          );

          await tester.tap(find.byKey(const ValueKey('search-route-back')));
          await settle(tester);
          expect(find.byType(SearchPage), findsNothing);
          expect(find.byType(BrowsePage), findsOneWidget);
          expect(tester.state(find.byType(AppShell)), same(root));

          await tester.tap(find.text('测试电影').first);
          await settle(tester);
          expect(find.byType(SearchRoutePage), findsOneWidget);
          await _wakeDock(tester);
          await tester.tap(find.byKey(const ValueKey('shell-dock-item-7')));
          await settle(tester);
          expect(find.byType(SettingsPage), findsOneWidget);
          expect(find.byType(SearchPage), findsNothing);
          expect(tester.state(find.byType(AppShell)), same(root));
          await tester.pumpWidget(const SizedBox());
        },
      );

      testWidgets(
        'detail search mode=$mode changeable=$changeable retains route without discovery',
        (tester) async {
          await tester.runAsync(() async {
            await state.importConfig(
              jsonEncode({
                'sites': [
                  {
                    'key': 'nav',
                    'name': '导航',
                    'type': 1,
                    'api': 'http://test/nav',
                    'indexs': 1,
                    'changeable': changeable,
                  },
                  {
                    'key': 'a',
                    'name': '来源A',
                    'type': 1,
                    'api': 'http://test/a',
                  },
                ],
              }),
            );
            await state.setNavigationPlaybackSettings(
              state.navigationPlaybackSettings.copyWith(mode: mode),
            );
          });
          await mountFlowRoot(tester, state);
          final root = tester.state(find.byType(AppShell));
          final navigator = Navigator.of(tester.element(find.byType(AppShell)));
          unawaited(
            navigator.push(
              MaterialPageRoute<void>(
                builder: (_) => DetailPage(
                  state: state,
                  vod: Vod(vodId: 'nav-film', vodName: '测试电影', vodYear: '2026'),
                ),
              ),
            ),
          );
          await settle(tester);
          expect(find.byType(DetailPage), findsOneWidget);
          expect(find.text('搜索站源'), findsOneWidget);
          expect(
            client.calls.where((uri) => uri.queryParameters.containsKey('wd')),
            isEmpty,
          );
          expect(
            find.byKey(const ValueKey('navigation-discovery-status')),
            findsNothing,
          );
          final detail = tester.state(find.byType(DetailPage));
          final detailRoute = ModalRoute.of(
            tester.element(find.byType(DetailPage)),
          );

          client.calls.clear();
          await tester.tap(
            find.byKey(const ValueKey('detail-navigation-play')),
          );
          await settle(tester);

          expect(find.byType(SearchRoutePage), findsOneWidget);
          expect(find.byType(SearchPage), findsOneWidget);
          expect(
            find.byKey(const ValueKey('search-route-back')),
            findsOneWidget,
          );
          expect(find.byType(AppBar), findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('search-input-row')),
              matching: find.byKey(const ValueKey('search-route-back')),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widget<Row>(
                  find
                      .ancestor(
                        of: find.byKey(const ValueKey('search-input')),
                        matching: find.byType(Row),
                      )
                      .first,
                )
                .children
                .first,
            isA<BackButton>(),
          );
          expect(find.text('返回推荐'), findsNothing);
          expect(find.byKey(const ValueKey('search-cancel')), findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('search-input')),
              matching: find.byTooltip('清空搜索'),
            ),
            findsOneWidget,
          );
          expect(find.byType(AppShell, skipOffstage: false), findsOneWidget);
          expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
          final searchPage = tester.widget<SearchPage>(find.byType(SearchPage));
          expect(searchPage.navigationTarget?.vod.vodId, 'nav-film');
          expect(
            client.calls
                .where((uri) => uri.queryParameters.containsKey('wd'))
                .map((uri) => uri.path),
            unorderedEquals(['/nav', '/a']),
          );

          await tester.tap(find.byKey(const ValueKey('search-route-back')));
          await settle(tester);
          expect(find.byType(SearchPage), findsNothing);
          expect(tester.state(find.byType(DetailPage)), same(detail));
          expect(
            ModalRoute.of(tester.element(find.byType(DetailPage))),
            same(detailRoute),
          );
          expect(
            tester.state(find.byType(AppShell, skipOffstage: false)),
            same(root),
          );
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets(
    'NavigationPlaybackPage compatibility branch under ShellNavigationHost has back and dock',
    (tester) async {
      await mountFlowRoot(tester, state);
      final root = tester.state(find.byType(AppShell));
      final target = NavigationPlaybackTarget(
        vod: Vod(vodId: 'nav-film', vodName: '测试电影', vodYear: '2026'),
        identity: TmdbIdentity.of(TmdbMediaType.tv, 42),
        seasonNumber: 2,
        episodeNumber: 3,
        resumeSeasonNumber: 2,
        resumeSeed: const ResumeSeed(
          flag: '第二季',
          episodeId: 'episode-3',
          episodeName: '第3集',
          positionMs: 120000,
          durationMs: 1800000,
        ),
      );
      client.calls.clear();
      final navigator = Navigator.of(tester.element(find.byType(AppShell)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => NavigationPlaybackPage(
              state: state,
              target: target,
              originSite: state.selectedSite,
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.byType(SearchRoutePage), findsOneWidget);
      expect(find.byType(SearchPage), findsOneWidget);
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('search-input-row')),
          matching: find.byKey(const ValueKey('search-route-back')),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Row>(
              find
                  .ancestor(
                    of: find.byKey(const ValueKey('search-input')),
                    matching: find.byType(Row),
                  )
                  .first,
            )
            .children
            .first,
        isA<BackButton>(),
      );
      expect(find.text('返回推荐'), findsNothing);
      expect(find.byKey(const ValueKey('search-cancel')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('search-input')),
          matching: find.byTooltip('清空搜索'),
        ),
        findsOneWidget,
      );
      expect(find.byType(AppShell, skipOffstage: false), findsOneWidget);
      expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
      final searchPage = tester.widget<SearchPage>(find.byType(SearchPage));
      expect(searchPage.initialKeyword, '测试电影');
      expect(searchPage.navigationTarget, same(target));
      expect(searchPage.identityHint, same(target.identity));
      expect(searchPage.resumeSeed, same(target.resumeSeed));
      expect(searchPage.navigationTarget?.seasonNumber, 2);
      expect(searchPage.navigationTarget?.episodeNumber, 3);
      expect(searchPage.navigationTarget?.resumeSeasonNumber, 2);
      expect(
        client.calls
            .where((uri) => uri.queryParameters.containsKey('wd'))
            .map((uri) => uri.path),
        unorderedEquals(['/nav', '/a']),
      );

      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await settle(tester);
      expect(find.byType(SearchPage), findsNothing);
      expect(tester.state(find.byType(AppShell)), same(root));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
