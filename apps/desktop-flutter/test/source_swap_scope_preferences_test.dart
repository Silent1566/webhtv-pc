import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  late Directory temp;
  late String settingsPath;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('webhtv-source-swap-scope-');
    settingsPath = '${temp.path}${Platform.pathSeparator}settings.json';
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, dynamic> readRaw() =>
      jsonDecode(File(settingsPath).readAsStringSync()) as Map<String, dynamic>;

  test(
    'missing selection stays absent until explicitly set, including empty',
    () async {
      settingsPath = '${temp.path}${Platform.pathSeparator}settings.json';
      final store = UiPreferencesStore(path: settingsPath);
      await store.load();
      expect(store.sourceSwapSearchSiteKeys, isNull);

      await store.rememberSite('vod');
      expect(
        (readRaw()['ui'] as Map).containsKey('sourceSwapSearchSiteKeys'),
        isFalse,
      );

      expect(await store.rememberSourceSwapSearchSiteKeys(const []), isTrue);
      expect(store.sourceSwapSearchSiteKeys, isEmpty);
      expect((readRaw()['ui'] as Map)['sourceSwapSearchSiteKeys'], isEmpty);

      final reloaded = UiPreferencesStore(path: settingsPath);
      await reloaded.load();
      expect(reloaded.sourceSwapSearchSiteKeys, isEmpty);
    },
  );

  test('selection survives reload and preserves sibling settings', () async {
    settingsPath = '${temp.path}${Platform.pathSeparator}settings.json';
    File(settingsPath).writeAsStringSync(
      jsonEncode({
        'ui': {'historyAggregation': 'title'},
        'sync': {'enabled': true},
      }),
    );
    final store = UiPreferencesStore(path: settingsPath);
    await store.load();
    final input = [' site-b ', 'site-a', 'site-b', ''];

    expect(await store.rememberSourceSwapSearchSiteKeys(input), isTrue);
    input.add('site-c');
    expect(store.sourceSwapSearchSiteKeys, ['site-b', 'site-a']);

    final reloaded = UiPreferencesStore(path: settingsPath);
    await reloaded.load();
    expect(reloaded.sourceSwapSearchSiteKeys, ['site-b', 'site-a']);
    expect(reloaded.historyAggregation, 'title');
    expect((readRaw()['sync'] as Map)['enabled'], isTrue);
  });

  test(
    'AppState exposes and persists the remembered source-swap selection',
    () async {
      settingsPath = '${temp.path}${Platform.pathSeparator}settings.json';
      final store = UiPreferencesStore(path: settingsPath);
      await store.load();
      final state = AppState()..attachUiPreferences(store);
      addTearDown(state.dispose);

      expect(state.sourceSwapSearchSiteKeys, isNull);
      await state.setSourceSwapSearchSiteKeys(['site-b']);
      expect(state.sourceSwapSearchSiteKeys, ['site-b']);

      final reloaded = UiPreferencesStore(path: settingsPath);
      await reloaded.load();
      expect(reloaded.sourceSwapSearchSiteKeys, ['site-b']);
    },
  );
}
