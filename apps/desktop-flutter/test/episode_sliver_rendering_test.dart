import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/episode_range.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

List<TmdbEpisodeCard> cards(int count) => [
  for (var i = 0; i < count; i++)
    TmdbEpisodeCard(number: i + 1, title: 'Episode ${i + 1}'),
];

void main() {
  testWidgets(
    'sliver episode grid builds only viewport cards and scrolls to original index',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      int? clicked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              key: const ValueKey('episode-viewport'),
              scrollCacheExtent: const ScrollCacheExtent.pixels(0),
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 80)),
                TmdbEpisodeStrip(
                  sliverMode: true,
                  gridMode: true,
                  cards: cards(120),
                  cardWidth: 240,
                  height: 240,
                  keyPrefix: 'lazy-episode',
                  onTap: (index, card) => clicked = index,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mounted = find.byType(TmdbEpisodeCardTile).evaluate().length;
      expect(mounted, greaterThan(0));
      expect(
        mounted,
        lessThan(30),
        reason: 'a sliver must not lay out the whole unpaginated episode group',
      );
      expect(find.byKey(const ValueKey('lazy-episode-119')), findsNothing);
      final scrollable = find
          .descendant(
            of: find.byKey(const ValueKey('episode-viewport')),
            matching: find.byType(Scrollable),
          )
          .first;
      final last = find.byKey(const ValueKey('lazy-episode-119'));
      await tester.scrollUntilVisible(last, 600, scrollable: scrollable);
      await Scrollable.ensureVisible(
        tester.element(last),
        alignment: 0.5,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      await tester.tap(last);
      expect(clicked, 119);
      expect(find.byType(TmdbEpisodeCardTile).evaluate().length, lessThan(30));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('sliver range slice retains original indices and recent mark', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    int? clicked;
    final ranges = EpisodeRangePolicy.build(120, 0, false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            scrollCacheExtent: const ScrollCacheExtent.pixels(0),
            slivers: [
              TmdbEpisodeStrip(
                sliverMode: true,
                gridMode: true,
                cards: cards(120),
                ranges: ranges,
                rangeIndex: 1,
                cardWidth: 240,
                height: 240,
                keyPrefix: 'range-episode',
                recentIndex: 45,
                onTap: (index, card) => clicked = index,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('range-episode-0')), findsNothing);
    expect(find.byKey(const ValueKey('range-episode-40')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('range-episode-recent-45')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('range-episode-40')));
    expect(clicked, 40);
    expect(find.byType(TmdbEpisodeCardTile).evaluate().length, lessThan(30));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('empty sliver and default box callers remain render-compatible', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [TmdbEpisodeStrip(sliverMode: true, cards: [])],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TmdbEpisodeStrip(cards: cards(1))),
      ),
    );
    expect(find.byType(TmdbEpisodeCardTile), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
