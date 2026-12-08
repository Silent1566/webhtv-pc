import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/anime4k.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/voice_enhancement.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/settings_detail_pages.dart';
import 'package:webhtv_pc/ui/settings_layout.dart';

const _toggleKey = ValueKey('settings-player-audio-normalization');

void main() {
  late Directory temp;
  late String settingsPath;
  late AppState state;
  late UiPreferencesStore store;
  final initial = const PlayerOptions.defaults().copyWith(
    cache: false,
    autoNext: false,
    audioPassthrough: true,
    demuxerMaxBytesMiB: 256,
  );

  setUp(() async {
    temp = Directory.systemTemp.createTempSync(
      'webhtv-normalization-settings-',
    );
    final paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/logs',
      },
    );
    settingsPath = '${temp.path}/settings.json';
    final legacyPlayer = initial.toJson()
      ..remove('audioNormalization')
      ..remove('voiceEnhancement')
      ..remove('anime4k');
    File(settingsPath).writeAsStringSync(
      jsonEncode({
        'ui': {'themeMode': 'light', 'lastSiteKey': 'fixture-site'},
        'player': legacyPlayer,
        'sync': {'fixture': 'preserve-me'},
      }),
    );
    store = UiPreferencesStore(path: settingsPath);
    await store.load();
    state = AppState(paths: paths, log: LogService())
      ..attachUiPreferences(store);
  });

  tearDown(() {
    state.dispose();
    expect(temp.absolute.parent.path, Directory.systemTemp.absolute.path);
    expect(
      temp.path.split(Platform.pathSeparator).last,
      startsWith('webhtv-normalization-settings-'),
    );
    temp.deleteSync(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: PlaybackOptionsPage(state: state)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> expectPersisted(bool enabled) async {
    final reloaded = UiPreferencesStore(path: settingsPath);
    await reloaded.load();
    expect(reloaded.playerOptions.audioNormalization, enabled);
    final unrelated = reloaded.playerOptions.toJson()
      ..remove('audioNormalization');
    expect(unrelated, initial.toJson()..remove('audioNormalization'));
    expect(reloaded.themeMode, 'light');
    expect(reloaded.lastSiteKey, 'fixture-site');

    final raw = jsonDecode(File(settingsPath).readAsStringSync()) as Map;
    expect((raw['player'] as Map)['audioNormalization'], enabled);
    expect((raw['ui'] as Map)['themeMode'], 'light');
    expect((raw['ui'] as Map)['lastSiteKey'], 'fixture-site');
    expect(raw['sync'], {'fixture': 'preserve-me'});
  }

  testWidgets('new presets default off, persist and are retained for MDK', (
    tester,
  ) async {
    await pumpPage(tester);
    final voiceKey = find.byKey(
      const ValueKey('settings-player-voice-enhancement'),
    );
    final animeKey = find.byKey(const ValueKey('settings-player-anime4k'));
    expect(voiceKey, findsOneWidget);
    expect(animeKey, findsOneWidget);
    SettingsDropdown<VoiceEnhancementPreset> voice() => tester.widget(voiceKey);
    SettingsDropdown<Anime4kPreset> anime() => tester.widget(animeKey);
    expect(voice().value, VoiceEnhancementPreset.off);
    expect(anime().value, Anime4kPreset.off);

    await tester.ensureVisible(voiceKey);
    await tester.tap(voiceKey);
    await tester.pumpAndSettle();
    await tester.tap(find.text(VoiceEnhancementPreset.standard.label));
    await tester.pumpAndSettle();
    await tester.ensureVisible(animeKey);
    await tester.tap(animeKey);
    await tester.pumpAndSettle();
    await tester.tap(find.text(Anime4kPreset.balanced.label));
    await tester.pumpAndSettle();

    final enhanced = initial.copyWith(
      voiceEnhancement: VoiceEnhancementPreset.standard,
      anime4k: Anime4kPreset.balanced,
    );
    expect(state.playerOptions, enhanced);
    final reloaded = UiPreferencesStore(path: settingsPath);
    await tester.runAsync(reloaded.load);
    expect(reloaded.playerOptions, enhanced);

    await tester.runAsync(() async {
      expect(
        await state.setPlayerOptions(
          enhanced.copyWith(playbackCore: PlayerCore.mdk),
        ),
        isTrue,
      );
    });
    await tester.pumpAndSettle();
    expect(voice().onChanged, isNull);
    expect(anime().onChanged, isNull);
    expect(voice().value, VoiceEnhancementPreset.standard);
    expect(anime().value, Anime4kPreset.balanced);
    expect(tester.takeException(), isNull);
  });

  testWidgets('normalization is default-off with a public key and scope help', (
    tester,
  ) async {
    await pumpPage(tester);
    final toggle = find.byKey(_toggleKey);
    expect(toggle, findsOneWidget);
    await tester.ensureVisible(toggle);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(state.playerOptions.audioNormalization, isFalse);
    expect(find.text('音量归一'), findsOneWidget);
    expect(find.textContaining('音频直通时不生效'), findsOneWidget);
    final help =
        (tester.widget<SwitchListTile>(toggle).subtitle! as Text).data!;
    for (final term in [
      '全局',
      '实时',
      '已解码音频',
      '默认关闭',
      '动态',
      '延迟',
      '直通',
      '下次播放',
    ]) {
      expect(help, contains(term));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('actual switch saves on and off through AppState and reloads', (
    tester,
  ) async {
    await pumpPage(tester);
    final toggle = find.byKey(_toggleKey);
    expect(toggle, findsOneWidget);
    final control = find.descendant(of: toggle, matching: find.byType(Switch));
    expect(control, findsOneWidget);
    for (final enabled in [true, false]) {
      expect(tester.getRect(control).top, greaterThanOrEqualTo(0));
      await tester.tap(control);
      await tester.pump();
      await tester.runAsync(() async => expectPersisted(enabled));
      await tester.pump();
      expect(state.playerOptions.audioNormalization, enabled);
      expect(tester.widget<SwitchListTile>(toggle).value, enabled);
      expect(state.playerOptions.audioPassthrough, isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  test(
    'legacy settings default off and real store preserves preferences',
    () async {
      expect(store.playerOptions.audioNormalization, isFalse);
      expect(state.playerOptions.audioNormalization, isFalse);
      for (final enabled in [true, false]) {
        expect(
          await state.setPlayerOptions(
            state.playerOptions.copyWith(audioNormalization: enabled),
          ),
          isTrue,
        );
        await expectPersisted(enabled);
        expect(state.playerOptions.audioNormalization, enabled);
      }
    },
  );
}
