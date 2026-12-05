import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/diagnostics_pages.dart';
import 'package:webhtv_pc/ui/navigation_playback_settings_page.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';

import 'navigation_playback_settings_page_test.dart'
    show navigationUiFixture, navigationUiClient;

import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

Future<void> captureNavigationUi(WidgetTester tester, String name) async {
  const errorsOnly = bool.fromEnvironment('NAV_VISUAL_ERRORS_ONLY');
  if (errorsOnly && !name.contains('source-save-error')) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('nav-capture')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory('../../.local/nav-discovery-ux/settings')
      ..createSync(recursive: true);
    await File('${dir.path}/$name.png')
        .writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const phase = String.fromEnvironment(
    'NAV_VISUAL_PHASE',
    defaultValue: 'after',
  );
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });
  const settingsOnly = bool.fromEnvironment('NAV_SETTINGS_ONLY');
  for (final scenario in [
    (
      name: 'wide-dark',
      size: const Size(1280, 900),
      brightness: Brightness.dark,
    ),
    (
      name: 'narrow-light',
      size: const Size(600, 900),
      brightness: Brightness.light,
    ),
  ]) {
    if (!settingsOnly) {
      testWidgets('playback category ${scenario.name} $phase', (tester) async {
        final temp = Directory.systemTemp.createTempSync('nav-visual-');
        final log = LogService();
        final state = AppState(
          paths: AppPaths.resolve(
            overrides: {
              'config': '${temp.path}/config',
              'data': '${temp.path}/data',
              'cache': '${temp.path}/cache',
              'state': '${temp.path}/state',
            },
          ),
          log: log,
          httpClient: navigationUiClient(),
        );
        await tester.runAsync(state.bootstrap);
        addTearDown(() async {
          state.dispose();
          await log.dispose();
          temp.deleteSync(recursive: true);
        });
        tester.view.physicalSize = scenario.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final theme = buildAppTheme(scenario.brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
            ),
            builder: (_, child) => RepaintBoundary(
              key: const ValueKey('nav-capture'),
              child: child!,
            ),
            home: Scaffold(
              backgroundColor: theme.colorScheme.surface,
              body: SettingsPage(
                state: state,
                initialCategory: SettingsCategory.playback,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('settings-navigation-playback-open')),
          findsOneWidget,
        );
        await captureNavigationUi(tester, 'playback-${scenario.name}-$phase');
      });
    }
    if (phase == 'after' || settingsOnly) {
      testWidgets('settings detail ${scenario.name} $phase', (tester) async {
        final temp = Directory.systemTemp.createTempSync('nav-detail-visual-');
        final log = LogService();
        final state = AppState(
          paths: AppPaths.resolve(
            overrides: {
              'config': '${temp.path}/config',
              'data': '${temp.path}/data',
              'cache': '${temp.path}/cache',
              'state': '${temp.path}/state',
            },
          ),
          log: log,
          httpClient: navigationUiClient(),
        );
        await tester.runAsync(() async {
          await state.bootstrap();
          await state.importConfig(navigationUiFixture());
          await state.setNavigationPlaybackSettings(
            state.navigationPlaybackSettings
                .copyWith(mode: NavigationPlaybackMode.sourceAware)
                .withConfig(
                  state.navigationPlaybackScopeKey,
                  NavigationSourceSelection(
                    allSources: false,
                    selectedSiteKeys: {'a', 'b', 'disabled'},
                    prioritySiteKeys: ['b', 'a'],
                  ),
                ),
          );
        });
        addTearDown(() async {
          state.dispose();
          await log.dispose();
          temp.deleteSync(recursive: true);
        });
        tester.view.physicalSize = scenario.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final theme = buildAppTheme(scenario.brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
            ),
            builder: (_, child) => ColoredBox(
              color: theme.colorScheme.surface,
              child: RepaintBoundary(
                key: const ValueKey('nav-capture'),
                child: child!,
              ),
            ),
            home: NavigationPlaybackSettingsPage(state: state),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('navigation-wait')), findsNothing);
        expect(find.byKey(const ValueKey('navigation-timeout')), findsNothing);
        expect(find.text('最多匹配来源'), findsOneWidget);
        expect(find.text('集数完整度优先'), findsOneWidget);
        expect(find.text('最低集数完整度'), findsOneWidget);
        await captureNavigationUi(tester, 'settings-${scenario.name}-$phase');
        if (phase == 'after') {
          expect(find.text('按源设置（兼容）'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('navigation-mode')));
          await tester.pumpAndSettle();
          await captureNavigationUi(
            tester,
            'settings-${scenario.name}-modes-$phase',
          );
          await tester.runAsync(() async {
            await tester.tap(find.text('自动找源（推荐）').last);
            await tester.pumpAndSettle();
          });
          await tester.pumpAndSettle();
          expect(
            state.navigationPlaybackSettings.mode,
            NavigationPlaybackMode.autoPlay,
          );
          await captureNavigationUi(
            tester,
            'settings-${scenario.name}-automatic-$phase',
          );
          await tester.runAsync(
            () => state.setNavigationPlaybackSettings(
              state.navigationPlaybackSettings.copyWith(
                mode: NavigationPlaybackMode.sourceAware,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }
        await Scrollable.ensureVisible(
          tester.element(find.byKey(const ValueKey('navigation-all-sources'))),
          alignment: 0,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('来源不允许自动换源'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await captureNavigationUi(
          tester,
          'settings-${scenario.name}-sources-$phase',
        );
        final path = state.paths.settingsPath;
        expect(path, startsWith(temp.path));
        final settingsFile = File(path);
        if (settingsFile.existsSync()) settingsFile.deleteSync();
        Directory(path).createSync();
        await tester.runAsync(() async {
          await tester.tap(
            find.byKey(const ValueKey('navigation-source-check-b')),
          );
          await tester.pumpAndSettle();
        });
        await tester.pumpAndSettle();
        expect(find.text('保存失败，已恢复上次保存的设置').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await captureNavigationUi(
          tester,
          'settings-${scenario.name}-source-save-error-$phase',
        );
      });
    }
  }
}
