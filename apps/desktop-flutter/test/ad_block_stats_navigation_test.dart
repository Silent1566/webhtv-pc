import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/ad_block_stats_page.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/wallpaper_backdrop.dart';

import 'ad_block_stats_test.dart' show blockLog;
import 'site_picker_origin_visual_test.dart' show StationFixture;
import 'support/widget_settle.dart';

void main() {
  setUpAll(() async {
    final fontPath = Platform.environment['AD_STATS_NAV_FONT'];
    if (fontPath == null) return;
    for (final family in ['Roboto', 'Noto Sans CJK SC']) {
      await (FontLoader(family)..addFont(
            Future.value(
              ByteData.sublistView(File(fontPath).readAsBytesSync()),
            ),
          ))
          .load();
    }
    await (FontLoader('MaterialIcons')..addFont(
          Future.value(
            ByteData.sublistView(
              File(
                '../../.tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
              ).readAsBytesSync(),
            ),
          ),
        ))
        .load();
  });

  for (final populated in [false, true]) {
    for (final brightness in Brightness.values) {
      for (final size in [const Size(1268, 728), const Size(942, 661)]) {
        testWidgets(
          'ad-block category, child navigation and shared menu ${brightness.name} ${size.width} populated=$populated',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              const MethodChannel('window_manager'),
              (call) async => switch (call.method) {
                'isFullScreen' || 'isMaximized' => false,
                _ => null,
              },
            );
            final fixture = (await tester.runAsync(
              () => StationFixture.create(empty: true),
            ))!;
            addTearDown(fixture.dispose);
            if (populated) {
              fixture.state.adBlockStats.store.record([
                for (var index = 0; index < 8; index++)
                  blockLog(
                    1700000000000 + index,
                    siteKey: 'site-$index',
                    siteName: '站点 $index',
                    ruleId: 'rule-$index',
                  ),
              ]);
            }
            final boundaryKey = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundaryKey,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness),
                  builder: (context, child) => ShellNavigationHost(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [const DefaultGlassBackdrop(), child!],
                    ),
                  ),
                  home: AppShell(
                    state: fixture.state,
                    startup: const StartupArguments(),
                  ),
                ),
              ),
            );
            await settle(tester);
            final shellState = tester.state(find.byType(AppShell));
            expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);

            Future<void> capturePage(String directory, String name) async {
              await tester.runAsync(() async {
                final boundary =
                    boundaryKey.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary;
                final image = await boundary.toImage(pixelRatio: 1);
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final file = File(
                  '../../.local/validation-artifacts/$directory/$name-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}.png',
                );
                file.parent.createSync(recursive: true);
                file.writeAsBytesSync(bytes!.buffer.asUint8List());
                image.dispose();
              });
            }

            final settingsCapture =
                Platform.environment['AD_BLOCK_SETTINGS_CAPTURE'];
            await tester.tap(find.byKey(const ValueKey('shell-dock-item-7')));
            await settle(tester);
            await tester.tap(
              find.byKey(const ValueKey('settings-category-sites')),
            );
            await settle(tester);
            for (final legacyKey in [
              'settings-ad-block',
              'settings-ad-block-open',
            ]) {
              expect(find.byKey(ValueKey(legacyKey)), findsNothing);
            }
            if (!populated && settingsCapture != null) {
              await tester.ensureVisible(
                find.byKey(const ValueKey('settings-pan-check-open')),
              );
              await settle(tester);
              await capturePage('ad-block-settings', '$settingsCapture-sites');
            }

            await tester.tap(
              find.byKey(const ValueKey('settings-category-ad-block')),
            );
            await settle(tester);
            final categoryContent = find.byKey(
              const ValueKey('settings-category-content-ad-block'),
            );
            expect(categoryContent, findsOneWidget);
            expect(
              find.byKey(const ValueKey('ad-block-enabled')),
              findsOneWidget,
            );
            if (!populated && settingsCapture != null) {
              await capturePage('ad-block-settings', '$settingsCapture-module');
            }

            final ruleEntry = find.byKey(
              const ValueKey('ad-block-rule-library-open'),
            );
            await tester.ensureVisible(ruleEntry);
            await settle(tester);
            await tester.tap(ruleEntry);
            await settle(tester);
            expect(
              find.byKey(const ValueKey('ad-rule-library-page')),
              findsOneWidget,
            );
            await tester.tap(find.byType(BackButton));
            await settle(tester);
            expect(
              find.byKey(const ValueKey('ad-rule-library-page')),
              findsNothing,
            );
            expect(categoryContent, findsOneWidget);

            Future<void> openStats() async {
              final entry = find.byKey(const ValueKey('ad-block-stats-open'));
              await Scrollable.ensureVisible(
                tester.element(entry),
                alignment: 0.5,
              );
              await settle(tester);
              await tester.tap(entry);
              await settle(tester);
              expect(find.byType(AdBlockStatsPage), findsOneWidget);
            }

            await openStats();
            final statsCapture = Platform.environment['AD_STATS_NAV_CAPTURE'];
            if (statsCapture != null) {
              await capturePage(
                'ad-stats-navigation',
                '$statsCapture-${populated ? 'populated' : 'empty'}',
              );
            }

            if (populated) {
              final lastRow = find.byKey(
                const ValueKey('ad-block-stats-row-7'),
              );
              await tester.scrollUntilVisible(
                lastRow,
                160,
                scrollable: find
                    .descendant(
                      of: find.byType(AdBlockStatsPage),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              );
              await settle(tester);
              expect(lastRow.hitTestable(), findsOneWidget);
            }
            expect(find.byType(BackButton), findsOneWidget);
            expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
            final dockTop = tester
                .getTopLeft(find.byKey(const ValueKey('shell-dock')))
                .dy;
            for (final key in [
              'ad-block-stats-refresh',
              'ad-block-stats-clear',
            ]) {
              final action = find.byKey(ValueKey(key));
              expect(action.hitTestable(), findsOneWidget);
              expect(
                tester.getBottomRight(action).dy,
                lessThanOrEqualTo(dockTop),
              );
            }
            expect(find.text('去广告统计'), findsOneWidget);
            await tester.tap(
              find.byKey(const ValueKey('ad-block-stats-refresh')),
            );
            await settle(tester);
            await tester.tap(
              find.byKey(const ValueKey('ad-block-stats-clear')),
            );
            await settle(tester);
            expect(find.text('清空去广告统计？'), findsOneWidget);
            await tester.tap(find.text('取消'));
            await settle(tester);
            await tester.tap(find.byType(BackButton));
            await settle(tester);
            expect(find.byType(AdBlockStatsPage), findsNothing);
            expect(categoryContent, findsOneWidget);
            expect(tester.state(find.byType(AppShell)), same(shellState));
            expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);

            await openStats();
            await tester.tap(find.byKey(const ValueKey('shell-dock-item-7')));
            await settle(tester);
            expect(find.byType(AdBlockStatsPage), findsNothing);
            expect(categoryContent, findsOneWidget);
            expect(find.byType(SettingsPage), findsOneWidget);
            expect(tester.state(find.byType(AppShell)), same(shellState));
            expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
            await settle(tester);
          },
        );
      }
    }
  }
}
