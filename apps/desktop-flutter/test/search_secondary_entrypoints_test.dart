import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/history_view.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/ui/ai_integration_widgets.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/push_detail_page.dart';
import 'package:webhtv_pc/ui/recommendation_detail_route.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';

import 'detail_shell_navigation_visual_test.dart' show mountFlowRoot;
import 'site_picker_origin_visual_test.dart' show StationFixture;
import 'support/widget_settle.dart';

void main() {
  Future<StationFixture> fixture(WidgetTester tester) async {
    final result = (await tester.runAsync(StationFixture.create))!;
    addTearDown(result.dispose);
    return result;
  }

  testWidgets(
    'openSearchRoute uses SearchRoutePage with shared dock and back',
    (tester) async {
      final data = await fixture(tester);
      await mountFlowRoot(tester, data.state);
      final navigator = Navigator.of(tester.element(find.byType(AppShell)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () =>
                      openSearchRoute(context, data.state, '  三体  '),
                  child: const Text('Push search'),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);

      await tester.tap(find.text('Push search'));
      await settle(tester);

      expect(find.byType(SearchRoutePage), findsOneWidget);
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
      expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
      expect(
        shellDockBottomInsetOf(tester.element(find.byType(SearchPage))),
        kShellDockContentClearance,
      );
      final search = tester.widget<SearchPage>(find.byType(SearchPage));
      expect(search.initialKeyword, '三体');

      await tester.tap(find.byKey(const ValueKey('search-route-back')));
      await settle(tester);
      expect(find.text('Push search'), findsOneWidget);
      expect(find.byType(SearchRoutePage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('openSearchRoute ignores empty keyword', (tester) async {
    final data = await fixture(tester);
    await mountFlowRoot(tester, data.state);
    final navigator = Navigator.of(tester.element(find.byType(AppShell)));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => openSearchRoute(context, data.state, '   '),
                child: const Text('Empty search'),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    await tester.tap(find.text('Empty search'));
    await settle(tester);

    expect(find.byType(SearchRoutePage), findsNothing);
    expect(find.text('Empty search'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('aiSearchRouteHost uses SearchRoutePage and preserves args', (
    tester,
  ) async {
    final data = await fixture(tester);
    await mountFlowRoot(tester, data.state);
    final navigator = Navigator.of(tester.element(find.byType(AppShell)));
    const seed = ResumeSeed(
      flag: 'line1',
      episodeId: 'ep1',
      episodeName: '第1集',
      positionMs: 12000,
      durationMs: 60000,
    );
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('AI caller')),
        ),
      ),
    );
    await settle(tester);
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => aiSearchRouteHost(
            data.state,
            '繁花',
            useExistingResults: false,
            resumeSeed: seed,
          ),
        ),
      ),
    );
    await settle(tester);

    expect(find.byType(SearchRoutePage), findsOneWidget);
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
    expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    expect(
      shellDockBottomInsetOf(tester.element(find.byType(SearchPage))),
      kShellDockContentClearance,
    );
    final search = tester.widget<SearchPage>(find.byType(SearchPage));
    expect(search.initialKeyword, '繁花');
    expect(search.useExistingResults, isFalse);
    expect(search.resumeSeed, same(seed));

    await tester.tap(find.byKey(const ValueKey('search-route-back')));
    await settle(tester);
    expect(find.text('AI caller'), findsOneWidget);
    expect(find.byType(SearchRoutePage), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('openRecommendationDetail fallback uses SearchRoutePage', (
    tester,
  ) async {
    final data = await fixture(tester);
    await mountFlowRoot(tester, data.state);
    final navigator = Navigator.of(tester.element(find.byType(AppShell)));
    const item = TmdbItem(
      tmdbId: 0,
      mediaType: TmdbMediaType.tv,
      title: '漫长的季节',
    );
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => openRecommendationDetail(
                  context,
                  data.state,
                  item,
                  site: null,
                ),
                child: const Text('Open rec'),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    await tester.tap(find.text('Open rec'));
    await settle(tester);

    expect(find.byType(SearchRoutePage), findsOneWidget);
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
    expect(find.byKey(const ValueKey('search-route-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    final search = tester.widget<SearchPage>(find.byType(SearchPage));
    expect(search.initialKeyword, '漫长的季节');

    await tester.tap(find.byKey(const ValueKey('search-route-back')));
    await settle(tester);
    expect(find.text('Open rec'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
