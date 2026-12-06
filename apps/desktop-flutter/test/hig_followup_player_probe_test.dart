import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/navigation_playback_target.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/navigation_playback_session.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/player_context_menu.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/player_page_harness.dart';

class _ProbeState extends AppState {
  final volumeWrites = <double>[];

  @override
  Future<bool> setPlayerVolume(double volume, {double? resumeVolume}) async {
    volumeWrites.add(volume);
    return true;
  }
}

Future<_ProbeState> _mount(
  WidgetTester tester, {
  bool accessibleNavigation = false,
  ValueNotifier<bool>? accessibleFlag,
}) async {
  final app = _ProbeState();
  final session = NavigationPlaybackSession(
    sites: const [],
    target: NavigationPlaybackTarget(
      vod: Vod(vodId: '', vodName: 'Probe'),
    ),
    settings: NavigationPlaybackSettings(),
    matcher: (_, _, _) async => fail('Should never match a source'),
  );
  addTearDown(app.dispose);
  addTearDown(session.dispose);
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  installMediaKitMocks(tester);
  installWindowManagerMocks(tester, trackFullscreen: true);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      builder: (context, child) {
        Widget media(bool enabled) => MediaQuery(
          data: MediaQuery.of(context).copyWith(accessibleNavigation: enabled),
          child: child!,
        );
        return accessibleFlag == null
            ? media(accessibleNavigation)
            : ValueListenableBuilder<bool>(
                valueListenable: accessibleFlag,
                builder: (context, enabled, _) => media(enabled),
              );
      },
      home: PlayerPage(
        state: app,
        // No attempt is owned: PlayerController rejects this before touching media.
        navigationSession: session,
        request: PlaybackRequest(
          url: '',
          title: 'Probe',
          siteKey: '',
          vodId: '',
          vodName: 'Probe',
          episodeName: 'Episode 1',
          flag: 'Line',
          playLines: [
            VodPlayLine(
              flag: 'Line',
              episodes: [VodEpisode(name: 'Episode 1', url: '')],
            ),
          ],
        ),
      ),
    ),
  );
  await settlePlayerPage(tester, times: 2);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  });
  return app;
}

bool _visible(WidgetTester tester) => debugPlayerControlsVisible(
  tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
);

FocusNode _primary() => FocusManager.instance.primaryFocus!;

Future<FocusNode> _tabTo(WidgetTester tester, Finder finder) async {
  final target = tester.element(finder);
  for (var i = 0; i < 50; i++) {
    final focus = _primary();
    var inside = false;
    focus.context?.visitAncestorElements((element) {
      if (element != target) return true;
      inside = true;
      return false;
    });
    if (inside) return focus;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  fail('Tab never reached $finder');
}

void main() {
  testWidgets('Tab reveals hidden controls and holds them past timeout', (
    tester,
  ) async {
    await _mount(tester);
    await tester.pump(const Duration(seconds: 4));
    expect(_visible(tester), isFalse);
    final trigger = await _tabTo(tester, find.byTooltip('字幕轨'));
    await tester.pump(const Duration(seconds: 4));
    expect(trigger.hasPrimaryFocus, isTrue);
    expect(_visible(tester), isTrue);
  });

  testWidgets(
    'accessible navigation keeps transport controls available while idle',
    (tester) async {
      await _mount(tester, accessibleNavigation: true);
      expect(_visible(tester), isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(
        _visible(tester),
        isTrue,
        reason: 'Accessible navigation should keep controls visible without pointer movement or a Tab',
      );
    },
  );

  testWidgets('live accessible navigation cancels and restarts idle timeout', (
    tester,
  ) async {
    final flag = ValueNotifier(false);
    addTearDown(flag.dispose);
    await _mount(tester, accessibleFlag: flag);
    await tester.pump(const Duration(seconds: 2));
    flag.value = true;
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(_visible(tester), isTrue);
    flag.value = false;
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_visible(tester), isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(_visible(tester), isFalse);
    flag.value = true;
    await tester.pump();
    expect(_visible(tester), isTrue);
  });

  testWidgets('F10 transfers focus to the context menu', (tester) async {
    await _mount(tester);
    final before = _primary();
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.pump();
    expect(find.byType(PlayerContextMenu), findsOneWidget);
    expect(
      _primary(),
      isNot(same(before)),
      reason: 'Opening a keyboard menu should transfer focus into it',
    );
  });

  testWidgets('Down inside open context menu does not change playback volume', (
    tester,
  ) async {
    final app = await _mount(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(app.volumeWrites, [95]);
    final before = _primary();
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.pump();
    expect(find.byType(PlayerContextMenu), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final volumes = List<double>.of(app.volumeWrites);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(PlayerContextMenu), findsNothing);
    expect(_primary(), same(before));
    expect(
      volumes,
      [95],
      reason: 'A menu navigation key must not be sent to the underlying player',
    );
  });

  testWidgets(
    'episode modal keeps composing input and restores trigger after Escape',
    (tester) async {
      final app = await _mount(tester);
      final trigger = await _tabTo(
        tester,
        find.ancestor(
          of: find.text('选集（1）'),
          matching: find.byType(OutlinedButton),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settlePlayerPage(tester, times: 2);
      final search = find.byKey(const ValueKey('player-episode-search'));
      await _tabTo(tester, search);
      final editable = tester.widget<EditableText>(
        find.descendant(of: search, matching: find.byType(EditableText)),
      );
      final fullscreenBefore = windowManagerCalls.length;
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'mf[ ]',
          selection: TextSelection.collapsed(offset: 5),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      for (final key in [
        LogicalKeyboardKey.keyM,
        LogicalKeyboardKey.keyF,
        LogicalKeyboardKey.bracketLeft,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.arrowRight,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.pump();
      expect(editable.controller.text, 'mf[ ]');
      expect(editable.focusNode.hasPrimaryFocus, isTrue);
      expect(app.volumeWrites, isEmpty);
      expect(
        windowManagerCalls
            .skip(fullscreenBefore)
            .where((call) => call.method == 'setFullScreen'),
        isEmpty,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settlePlayerPage(tester, times: 2);
      expect(search, findsNothing);
      expect(trigger.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'subtitle and rate keyboard entry dismiss back to their triggers',
    (tester) async {
      await _mount(tester);
      final subtitle = await _tabTo(tester, find.byTooltip('字幕轨'));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settlePlayerPage(tester, times: 2);
      expect(subtitle.hasPrimaryFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settlePlayerPage(tester, times: 2);
      expect(subtitle.hasPrimaryFocus, isTrue);

      final rate = await _tabTo(
        tester,
        find.byType(PlayerGlassDropdown<double>),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settlePlayerPage(tester, times: 2);
      expect(find.byType(MenuItemButton), findsWidgets);
      expect(rate.hasPrimaryFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settlePlayerPage(tester, times: 2);
      expect(find.byType(MenuItemButton), findsNothing);
      expect(rate.hasPrimaryFocus, isTrue);
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await settlePlayerPage(tester, times: 2);
        expect(find.byType(MenuItemButton), findsWidgets);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settlePlayerPage(tester, times: 2);
        expect(rate.hasPrimaryFocus, isTrue);
      }
    },
  );
}
