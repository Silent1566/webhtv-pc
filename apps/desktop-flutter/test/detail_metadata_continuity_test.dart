import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/external_meta.dart' show MetaIdentity;
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/state/app_state.dart' show LoadPhase;
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/common.dart' show LoadingBlock;
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'detail_initial_work_test.dart' show
    RapidDetailFixture, rapidDetailTest, rapidFields, rapidVod;
import 'support/test_fonts.dart';

Future<void> _expectWall(
    WidgetTester tester, RapidDetailFixture fixture, String tag, {
    String expectedTitle = 'TMDB 42',
}) async {
  await fixture.showPhotos(tester);
  final sections = tester.widget<TmdbDetailSections>(find.byType(TmdbDetailSections));
  expect(sections.data.title, expectedTitle);
  expect(sections.data.photoUrls, hasLength(36));
  expect(sections.data.photoUrls, contains(
      'https://rapid-images.fixture.invalid/external-a-$tag-0.png'));
  expect(find.text('剧照（36）'), findsOneWidget);
  expect(find.text('剧照（12）'), findsNothing);
  final scroll = find.descendant(
      of: find.byType(CustomScrollView).first, matching: find.byType(Scrollable)).first;
  tester.state<ScrollableState>(scroll).position.jumpTo(0);
  await tester.pump();
  expect(fixture.header(tester).title, expectedTitle);
  expect(fixture.header(tester).photoUrls, hasLength(36));
  expect(fixture.header(tester).photoUrls, contains(
      'https://rapid-images.fixture.invalid/external-a-$tag-0.png'));
  expect(find.text('豆瓣 8.6'), findsWidgets);
  expect(find.text('Bangumi 7.5'), findsOneWidget);
  await fixture.showPhotos(tester);
  expect(tester.takeException(), isNull);
}

Finder _page(String id) => find.byWidgetPredicate(
    (widget) => widget is DetailPage && widget.vod.vodId == id);

void _expectLoadingShell(WidgetTester tester) {
  final page = _page('a');
  expect(page, findsOneWidget);
  final appBar = tester.widget<AppBar>(
      find.descendant(of: page, matching: find.byType(AppBar)));
  expect((appBar.title! as Text).data, 'TMDB 42');
  expect(find.descendant(of: page, matching: find.byType(LoadingBlock)), findsOneWidget);
  expect(find.descendant(of: page, matching: find.byType(TmdbDetailSections)), findsNothing);
  final backdrop = tester.widget<TmdbDetailBackdrop>(
      find.descendant(of: page, matching: find.byType(TmdbDetailBackdrop)));
  expect(backdrop.urls, ['https://rapid-images.fixture.invalid/backdrops/backdrop-42.png']);
  expect(tester.takeException(), isNull);
}

void _expectIncomingShell(WidgetTester tester) {
  final page = _page('b');
  expect(page, findsOneWidget);
  expect(ModalRoute.isCurrentOf(tester.element(page)), isTrue);
  final appBar = tester.widget<AppBar>(
      find.descendant(of: page, matching: find.byType(AppBar)));
  expect((appBar.title! as Text).data, anyOf('Source b', 'TMDB 84'));
  final backdrop = tester.widget<TmdbDetailBackdrop>(
      find.descendant(of: page, matching: find.byType(TmdbDetailBackdrop)));
  expect(backdrop.urls, isNot(contains(
      'https://rapid-images.fixture.invalid/backdrops/backdrop-42.png')));
  expect(backdrop.urls.every((url) => url.contains('backdrop-84.png')), isTrue);
  final sections = find.descendant(of: page, matching: find.byType(TmdbDetailSections));
  for (final element in sections.evaluate()) {
    expect((element.widget as TmdbDetailSections).data.photoUrls,
        isNot(contains('https://rapid-images.fixture.invalid/external-a-base-0.png')));
  }
  expect(tester.takeException(), isNull);
}

void main() {
  setUpAll(loadFixtureFonts);

  testWidgets('real ready source-value refresh revalidates without withdrawing same-work photos',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.settle(tester);
    await fixture.showPhotos(tester);
    await _expectWall(tester, fixture, 'base');
    var shownTag = 'base';
    for (var wave = 1; wave <= 3; wave++) {
      final beforeCalls = fixture.meta.calls.length;
      fixture.meta.hold('a');
      fixture.holdSource('a');
      final pending = fixture.state.loadDetail(rapidVod('a'));
      await tester.pump();
      expect(fixture.state.detailPhase, LoadPhase.loading);
      _expectLoadingShell(tester);
      final source = rapidVod('a', remarks: 'Authoritative source wave $wave',
          nested: wave == 1 ? 1.0 : wave);
      fixture.completeSource('a', source);
      await tester.runAsync(() => pending);
      await tester.pump();
      expect(fixture.state.detailPhase, LoadPhase.ready);
      expect(fixture.state.detailResult!.list.single.vodRemarks,
          'Authoritative source wave $wave');
      expect(fixture.meta.calls.length, greaterThan(beforeCalls),
          reason: 'genuine source values must reach the real page resolver; do not suppress invalidation');
      expect(fixture.meta.calls.last.source.vodRemarks, 'Authoritative source wave $wave');
      expect(fixture.meta.calls.last.source.extra['source_nested'],
          equals(source.extra['source_nested']));
      expect(fixture.meta.pending('a'), isNotEmpty);
      await _expectWall(tester, fixture, shownTag);
      expect(fixture.meta.pending('a'), isNotEmpty);
      shownTag = 'wave-$wave';
      fixture.meta.release('a', rapidFields('a', tag: shownTag));
      await fixture.settle(tester);
      await _expectWall(tester, fixture, shownTag);
      expect(tester.widget<TmdbDetailSections>(
          find.byType(TmdbDetailSections)).data.photoUrls,
          isNot(contains('https://rapid-images.fixture.invalid/external-a-base-0.png')));
    }
  }));

  testWidgets('unchanged real source refreshes reuse external fields after ready',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.settle(tester);
    await fixture.showPhotos(tester);
    await _expectWall(tester, fixture, 'base');
    final beforeCalls = fixture.meta.calls.length;
    fixture.meta.hold('a');
    for (var wave = 0; wave < 3; wave++) {
      fixture.holdSource('a');
      final pending = fixture.state.loadDetail(rapidVod('a'));
      await tester.pump();
      expect(fixture.state.detailPhase, LoadPhase.loading);
      _expectLoadingShell(tester);
      fixture.completeSource('a', rapidVod('a'));
      await tester.runAsync(() => pending);
      await tester.pump();
      expect(fixture.state.detailPhase, LoadPhase.ready);
      await _expectWall(tester, fixture, 'base');
      expect(fixture.meta.calls, hasLength(beforeCalls),
          reason: 'ready-to-ready identical source responses do not change work fields');
    }
  }));

  testWidgets('disabling metadata clears the old wall and rejects its pending refresh',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.settle(tester);
    expect(fixture.header(tester).photoUrls, hasLength(36));
    fixture.meta.hold('a');
    fixture.sourceValues['a'] = rapidVod('a', remarks: 'Pending before disable');
    await tester.runAsync(() => fixture.state.loadDetail(rapidVod('a')));
    await tester.pump();
    final pending = fixture.meta.pending('a');
    expect(pending, isNotEmpty);
    expect(await tester.runAsync(() => fixture.state.setExternalMetaEnabled(false)), isTrue);
    await tester.pump();
    expect(fixture.header(tester).photoUrls, hasLength(12));
    fixture.meta.completeCalls(pending, rapidFields('a', tag: 'after-disable'));
    await fixture.settle(tester);
    expect(fixture.header(tester).photoUrls, hasLength(12));
    expect(fixture.header(tester).photoUrls,
        isNot(contains('https://rapid-images.fixture.invalid/external-a-after-disable-0.png')));
    expect(tester.takeException(), isNull);
  }));

  for (final policy in ['pipeline', 'pinned identity', 'TMDB configuration']) {
    testWidgets('a $policy change clears prior photos and drops its late result',
        rapidDetailTest((tester, fixture) async {
      await fixture.mount(tester);
      await fixture.push(tester, rapidVod('a'));
      await fixture.settle(tester);
      await fixture.showPhotos(tester);
      await _expectWall(tester, fixture, 'base');
      fixture.meta.hold('a');
      fixture.sourceValues['a'] = rapidVod('a', remarks: 'Source changed before policy');
      await tester.runAsync(() => fixture.state.loadDetail(rapidVod('a')));
      await tester.pump();
      final oldGeneration = fixture.meta.pending('a');
      expect(oldGeneration, isNotEmpty);
      final previousCount = fixture.meta.calls.length;

      if (policy == 'pipeline') {
        final next = fixture.state.metaPipeline.withRule(
          fixture.state.metaPipeline.ruleOf(MetaField.title).copyWith(
            order: const [MetaSourceKind.source, MetaSourceKind.tmdb],
          ),
        );
        expect(await tester.runAsync(() => fixture.state.setMetaPipeline(next)), isTrue);
      } else if (policy == 'pinned identity') {
        final pinned = MetaIdentity.of(
            MetaSourceKind.bangumi, TmdbMediaType.movie, 793)!;
        expect(await tester.runAsync(() => fixture.state.pinMetaOverride('a', pinned)), isTrue);
      } else {
        final next = fixture.state.tmdbConfig.copyWith(
          imageBase: 'https://rapid-images.fixture.invalid/policy-images',
          backdropBase: 'https://rapid-images.fixture.invalid/policy-backdrops',
        );
        fixture.state.fixtureTmdbConfig = next;
        final beforeRevision = fixture.state.tmdbConfigRevision;
        expect(await tester.runAsync(() => fixture.state.saveTmdbConfig(next)), isTrue);
        expect(fixture.state.tmdbConfigRevision, beforeRevision + 1);
      }
      await tester.pump();
      expect(fixture.meta.calls.length, greaterThan(previousCount),
          reason: 'the real resolver must receive the changed effective metadata policy');
      final currentGeneration = fixture.meta.pending('a')
          .where((call) => !oldGeneration.contains(call)).toList();
      expect(currentGeneration, isNotEmpty);
      if (policy == 'pipeline') {
        expect(identical(fixture.meta.calls.last.pipeline,
            fixture.state.metaPipeline), isTrue);
      } else if (policy == 'pinned identity') {
        expect(fixture.meta.calls.last.pinned?.key, 'bangumi:movie:793');
      } else {
        expect(fixture.meta.calls.last.tmdb?.posterUrl,
            'https://rapid-images.fixture.invalid/policy-images/poster-42.png');
      }
      expect(fixture.header(tester).photoUrls, hasLength(12),
          reason: 'old provider fields must withdraw immediately under new metadata policy');
      fixture.meta.completeCalls(oldGeneration,
          rapidFields('a', tag: 'stale-policy'));
      await tester.pump();
      expect(fixture.header(tester).photoUrls, hasLength(12),
          reason: 'the old metadata generation cannot resurrect a withdrawn wall');
      final tag = 'current-${policy.toLowerCase().replaceAll(' ', '-')}';
      fixture.meta.completeCalls(currentGeneration, rapidFields('a', tag: tag));
      await fixture.settle(tester);
      await _expectWall(tester, fixture, tag,
          expectedTitle: policy == 'pipeline' ? 'Source a' : 'TMDB 42');
      expect(fixture.meta.calls.last.query.key, isNotEmpty);
      expect(fixture.meta.calls.last.tmdb?.tmdbId, 42);
      expect(fixture.meta.calls.last.identity?.key, 'tmdb:movie:42');
      expect(fixture.meta.calls.last.pinned?.key,
          policy == 'pinned identity' ? 'bangumi:movie:793' : isNull);
    }));
  }

  testWidgets('a replacement work never borrows the previous external photo wall',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.settle(tester);
    expect(fixture.header(tester).photoUrls, hasLength(36));
    fixture.holdSource('b');
    fixture.meta.hold('b');
    await fixture.push(tester, rapidVod('b'), replace: true);
    await tester.pump();
    _expectIncomingShell(tester);
    await tester.pump(const Duration(milliseconds: 400));
    _expectIncomingShell(tester);
    fixture.completeSource('b', rapidVod('b'));
    await tester.runAsync(() => fixture.state.loads.last);
    await tester.pump();
    expect(fixture.meta.pending('b'), isNotEmpty);
    await fixture.showPhotos(tester);
    final pendingSections = tester.widget<TmdbDetailSections>(
        find.descendant(of: _page('b'), matching: find.byType(TmdbDetailSections)));
    expect(pendingSections.data.title, 'TMDB 84');
    expect(pendingSections.data.photoUrls, hasLength(12));
    expect(pendingSections.data.photoUrls,
        isNot(contains('https://rapid-images.fixture.invalid/external-a-base-0.png')));
    expect(fixture.meta.pending('b'), isNotEmpty);
    fixture.meta.release('b', rapidFields('b', tag: 'fresh'));
    await fixture.settle(tester);
    await fixture.showPhotos(tester);
    final readySections = tester.widget<TmdbDetailSections>(
        find.descendant(of: _page('b'), matching: find.byType(TmdbDetailSections)));
    expect(readySections.data.title, 'TMDB 84');
    expect(readySections.data.photoUrls, hasLength(36));
    expect(readySections.data.photoUrls, contains(
        'https://rapid-images.fixture.invalid/external-b-fresh-0.png'));
  }));

  testWidgets('replacement drops late old-page source and metadata results',
      rapidDetailTest((tester, fixture) async {
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.settle(tester);
    fixture.meta.hold('a');
    fixture.sourceValues['a'] = rapidVod('a', remarks: 'Start old metadata refresh');
    await tester.runAsync(() => fixture.state.loadDetail(rapidVod('a')));
    await tester.pump();
    final oldMetadata = fixture.meta.pending('a');
    expect(oldMetadata, isNotEmpty);
    fixture.holdSource('a');
    final oldSource = fixture.state.loadDetail(rapidVod('a'));
    await tester.pump();
    await fixture.push(tester, rapidVod('b'), replace: true);
    await tester.runAsync(() => fixture.state.loads.last);
    await tester.pumpAndSettle();
    expect(fixture.header(tester).title, 'TMDB 84');
    fixture.completeSource('a', rapidVod('a', remarks: 'Late replaced source'));
    fixture.meta.completeCalls(oldMetadata, rapidFields('a', tag: 'late-replaced'));
    await tester.runAsync(() => oldSource);
    await fixture.settle(tester);
    expect(fixture.state.detailRequestVodId, 'b');
    expect(fixture.state.detailResult!.list.single.vodId, 'b');
    expect(fixture.header(tester).photoUrls, contains(
        'https://rapid-images.fixture.invalid/external-b-base-0.png'));
    expect(fixture.header(tester).photoUrls,
        isNot(contains('https://rapid-images.fixture.invalid/external-a-late-replaced-0.png')));
    expect(find.text('TMDB 42'), findsNothing);
    expect(tester.takeException(), isNull);
  }));

  testWidgets('pop detaches pending metadata and image completion without UI resurrection',
      rapidDetailTest((tester, fixture) async {
    fixture.meta.hold('a');
    fixture.images.hold();
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.finishLoads(tester);
    await tester.pump(const Duration(milliseconds: 400));
    final oldMetadata = fixture.meta.pending('a');
    expect(oldMetadata, isNotEmpty);
    expect(fixture.images.requests, isNotEmpty);
    expect(fixture.images.heldBytes!.isCompleted, isFalse);
    expect(fixture.images.completions, 0);
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsNothing);
    expect(find.text('Rapid fixture home'), findsOneWidget);
    fixture.meta.completeCalls(oldMetadata, rapidFields('a', tag: 'late-popped'));
    fixture.images.release();
    await tester.runAsync(() async {
      await fixture.images.heldBytes!.future;
    });
    await tester.pumpAndSettle();
    expect(fixture.images.completions, greaterThan(0));
    expect(find.byType(DetailPage), findsNothing);
    expect(find.text('Rapid fixture home'), findsOneWidget);
    expect(find.text('剧照（36）'), findsNothing);
    expect(tester.takeException(), isNull);
  }));

  testWidgets('same-work re-entry ignores the popped page late metadata generation',
      rapidDetailTest((tester, fixture) async {
    fixture.meta.hold('a');
    await fixture.mount(tester);
    await fixture.push(tester, rapidVod('a'));
    await fixture.finishLoads(tester);
    await tester.pump(const Duration(milliseconds: 400));
    final poppedCalls = fixture.meta.pending('a');
    expect(poppedCalls, isNotEmpty);
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await fixture.push(tester, rapidVod('a'));
    await fixture.finishLoads(tester);
    await tester.pump(const Duration(milliseconds: 400));
    final currentCalls = fixture.meta.pending('a')
        .where((call) => !poppedCalls.contains(call)).toList();
    expect(currentCalls, isNotEmpty);
    fixture.meta.completeCalls(poppedCalls, rapidFields('a', tag: 'stale-entry'));
    await tester.pump();
    expect(fixture.header(tester).photoUrls,
        isNot(contains('https://rapid-images.fixture.invalid/external-a-stale-entry-0.png')));
    fixture.meta.release('a', rapidFields('a', tag: 'current-entry'));
    await fixture.settle(tester);
    expect(fixture.header(tester).photoUrls, hasLength(36));
    expect(fixture.header(tester).photoUrls, contains(
        'https://rapid-images.fixture.invalid/external-a-current-entry-0.png'));
    expect(fixture.header(tester).photoUrls,
        isNot(contains('https://rapid-images.fixture.invalid/external-a-stale-entry-0.png')));
    expect(tester.takeException(), isNull);
  }));
}
