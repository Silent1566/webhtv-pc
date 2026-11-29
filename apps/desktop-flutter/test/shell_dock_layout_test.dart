import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/app_motion.dart';
import 'package:webhtv_pc/ui/tokens.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';

import 'support/libmpv_guard.dart';
import 'support/player_page_harness.dart';

import 'site_picker_origin_visual_test.dart'
    show StationFixture, loadStationFonts;
import 'shell_redesign_visual_test.dart' show mountShellRoot, captureShellRoot;
import 'support/widget_settle.dart';

Finder dockItem(int index) => find.byKey(ValueKey('shell-dock-item-$index'));

Future<void> _tapDock(WidgetTester tester, Finder target) async {
  final shell = tester.getRect(find.byType(AppShell));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: shell.center);
  try {
    await mouse.moveTo(Offset(shell.center.dx, shell.bottom - 1));
    await tester.pump();
    await tester.pump(AppMotion.fast);
    await tester.ensureVisible(target);
    await mouse.moveTo(tester.getCenter(target));
    await tester.pump();
    await tester.pump(AppMotion.fast);
    await tester.tap(target);
  } finally {
    await mouse.removePointer();
    await tester.pump();
  }
}

void main() {
  setUpAll(loadStationFonts);

  for (final size in [const Size(1280, 800), const Size(1024, 640)]) {
    testWidgets('content uses full width with reachable footer at $size', (
      tester,
    ) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      await mountShellRoot(tester, fixture, size: size);
      expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      final shell = tester.getRect(find.byType(AppShell));
      final content = tester.getRect(find.byType(AppShellTransition));
      expect(content.left, shell.left);
      expect(content.right, shell.right);
      expect(content.bottom, shell.bottom);
      final dock = tester.getRect(find.byKey(const ValueKey('shell-dock')));
      expect(dock.center.dx, shell.center.dx);
      expect(dock.bottom, shell.bottom - 16);
      expect(content.overlaps(dock), isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'all eight real shell entries retain page routing and clearance',
    (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      final boundary = await mountShellRoot(
        tester,
        fixture,
        size: const Size(1024, 640),
      );
      const pages = [
        'HomePage',
        'BrowsePage',
        'LivePage',
        'SearchPage',
        'HistoryPage',
        'FavoritesPage',
        'FollowingPage',
        'SettingsPage',
      ];
      for (var index = 0; index < pages.length; index++) {
        expect(dockItem(index), findsOneWidget);
        await _tapDock(tester, dockItem(index));
        await settle(tester);
        expect(
          find.byWidgetPredicate(
            (widget) => widget.runtimeType.toString() == pages[index],
          ),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
        final content = tester.getRect(find.byType(AppShellTransition));
        expect(content.left, 0);
        expect(content.bottom, 640);
        expect(tester.takeException(), isNull);
        if (index == 7 &&
            Platform.environment['ATRIUM_SHELL_CONTENT_CAPTURE'] == '1') {
          await captureShellRoot(
            tester,
            boundary,
            'after-dark-settings-1024x640',
          );
        }
      }
    },
  );

  testWidgets(
    'site picker originates on actual moved button and root dialog preserves dock',
    (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      await mountShellRoot(tester, fixture);
      expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
      final station = find.widgetWithText(TextButton, '站点：甲[影视]');
      final origin = tester.getRect(station);
      await tester.tap(station);
      await settle(tester);
      expect(find.byType(SitePickerDialog), findsOneWidget);
      expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
      expect(origin.top, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'last history card scrolls clear of dock and remains actionable',
    (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      for (var index = 0; index < 24; index++) {
        fixture.state.database!.upsertHistory(
          sourceKey: fixture.state.activeSourceKey,
          siteKey: 'alpha',
          vodId: 'fixture-$index',
          vodName: '本地记录 $index',
          flag: 'local',
          episodeName: '第 1 集',
          episodeId: 'fixture-$index',
          positionMs: 30000,
          durationMs: 120000,
          updatedAt: 100000 + index,
        );
      }
      final boundary = await mountShellRoot(
        tester,
        fixture,
        size: const Size(1024, 640),
      );
      await _tapDock(tester, dockItem(4));
      await settle(tester);
      final grid = find.byKey(const ValueKey('history-grid'));
      final scrollable = find
          .descendant(of: grid, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(position.maxScrollExtent);
      await settle(tester);
      final lastTitle = find.text('本地记录 0');
      expect(lastTitle, findsOneWidget);
      final lastCard = find
          .ancestor(of: lastTitle, matching: find.byType(InkWell))
          .first;
      final rect = tester.getRect(lastCard);
      expect(
        rect.bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byKey(const ValueKey('shell-dock'))).top,
        ),
      );
      expect(
        rect.center.dy,
        lessThan(tester.getRect(find.byKey(const ValueKey('shell-dock'))).top),
      );
      if (Platform.environment['ATRIUM_SHELL_CONTENT_CAPTURE'] == '1') {
        await captureShellRoot(
          tester,
          boundary,
          'after-dark-history-last-row-1024x640',
        );
      }
      await tester.longPress(lastCard);
      await settle(tester);
      expect(find.text('删除模式：点击卡片即删除该条记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('pushed actual PlayerPage never acquires shell dock', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(StationFixture.create))!;
    addTearDown(fixture.dispose);
    await mountShellRoot(tester, fixture);
    installMediaKitMocks(tester);
    final nav = Navigator.of(tester.element(find.byType(AppShell)));
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          state: fixture.state,
          request: PlaybackRequest.localFile(
            path: '${fixture.temp.path}/fixture-video.mp4',
          ),
        ),
      ),
    );
    await settlePlayerPage(tester, times: 4);
    expect(find.byType(PlayerPage), findsOneWidget);
    expect(shellDockBottomInsetOf(tester.element(find.byType(PlayerPage))), 0);
    expect(find.byKey(const ValueKey('shell-dock')), findsNothing);
    nav.pop();
    await settlePlayerPage(tester, times: 4);
    expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await settlePlayerPage(tester, times: 4);
  }, skip: libmpvUnavailableReason != null);
}
