import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/settings_file.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';

void main() {
  late Directory temp;
  late String path;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('navigation-preferences-');
    path = '${temp.path}/settings.json';
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, Object?> readRoot() =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

  test(
    'new preference files use automatic source discovery without writing',
    () async {
      final store = UiPreferencesStore(path: path);
      expect(store.navigationPlayback.mode, NavigationPlaybackMode.autoPlay);
      await store.load();
      expect(store.navigationPlayback.mode, NavigationPlaybackMode.autoPlay);
      expect(File(path).existsSync(), isFalse);
    },
  );

  test(
    'absent or malformed saved modes use automatic source discovery',
    () async {
      for (final root in [
        <String, Object?>{},
        {'ui': <String, Object?>{}},
        {
          'ui': {'navigationPlayback': 'invalid'},
        },
        {
          'ui': {'navigationPlayback': <String, Object?>{}},
        },
        {
          'ui': {
            'navigationPlayback': {'mode': null},
          },
        },
        {
          'ui': {
            'navigationPlayback': {'mode': false},
          },
        },
        {
          'ui': {
            'navigationPlayback': {'mode': 'unknown'},
          },
        },
      ]) {
        final bytes = jsonEncode(root);
        File(path).writeAsStringSync(bytes);
        final store = UiPreferencesStore(path: path);
        await store.load();
        expect(store.navigationPlayback.mode, NavigationPlaybackMode.autoPlay);
        expect(File(path).readAsStringSync(), bytes);
      }
    },
  );

  test(
    'explicit source-aware settings survive old disk payloads and UI writes',
    () async {
      for (final version in [null, 1, 2]) {
        final saved = {
          'version': ?version,
          'mode': 'sourceAware',
          'maxMatchedSources': 7,
          'preferCompleteSources': false,
          'minEpisodeCompletenessPercent': 95,
          'byConfig': {
            'config:1': {
              'scope': 'custom',
              'selectedSiteKeys': ['b'],
              'prioritySiteKeys': ['b', 'a'],
            },
          },
        };
        final bytes = jsonEncode({
          'ui': {'navigationPlayback': saved},
        });
        File(path).writeAsStringSync(bytes);
        final store = UiPreferencesStore(path: path);
        await store.load();
        final accepted = store.navigationPlayback;
        expect(accepted.mode, NavigationPlaybackMode.sourceAware);
        expect(accepted.maxMatchedSources, 7);
        expect(accepted.preferCompleteSources, isFalse);
        expect(accepted.minEpisodeCompletenessPercent, 95);
        expect(accepted.forConfig('config:1').allSources, isFalse);
        expect(accepted.forConfig('config:1').selectedSiteKeys, {'b'});
        expect(accepted.forConfig('config:1').prioritySiteKeys, ['b', 'a']);
        expect(File(path).readAsStringSync(), bytes);
        expect(await store.rememberThemeMode('light'), isTrue);
        expect((readRoot()['ui'] as Map)['navigationPlayback'], saved);
        expect(await store.rememberNavigationPlayback(accepted), isTrue);
        final reloaded = UiPreferencesStore(path: path);
        await reloaded.load();
        expect(reloaded.navigationPlayback, accepted);
      }
    },
  );

  test('legacy timeout and wait load new defaults and disappear on navigation save retry', () async {
    File(path).writeAsStringSync(
      jsonEncode({
        'ui': {
          'navigationPlayback': {
            'mode': 'autoPlay',
            'matchTimeoutSeconds': 15,
            'waitForHigherPriority': true,
          },
        },
      }),
    );
    final store = UiPreferencesStore(path: path);
    await store.load();
    final accepted = NavigationPlaybackSettings(
      mode: NavigationPlaybackMode.autoPlay,
    );
    expect(store.navigationPlayback, accepted);
    expect(accepted.maxMatchedSources, 3);
    expect(accepted.preferCompleteSources, isTrue);
    expect(accepted.minEpisodeCompletenessPercent, 80);
    final pending = accepted.copyWith(
      maxMatchedSources: 10,
      preferCompleteSources: false,
      minEpisodeCompletenessPercent: 90,
    );
    final oldBytes = File(path).readAsStringSync();
    final temporary = Directory(
      settingsTempPathFor(path, SettingsWriter.uiPreferences),
    )..createSync();
    expect(await store.rememberNavigationPlayback(pending), isFalse);
    expect(store.navigationPlayback, accepted);
    expect(File(path).readAsStringSync(), oldBytes);
    temporary.deleteSync();
    expect(await store.rememberNavigationPlayback(pending), isTrue);
    expect((readRoot()['ui'] as Map)['navigationPlayback'], pending.toJson());
    final reloaded = UiPreferencesStore(path: path);
    await reloaded.load();
    expect(reloaded.navigationPlayback, pending);
    expect(await reloaded.rememberNavigationPlayback(pending), isTrue);
    expect(
      ((readRoot()['ui'] as Map)['navigationPlayback'] as Map).containsKey(
        'waitForHigherPriority',
      ),
      isFalse,
    );
  });

  test(
    'saving navigation settings preserves other known UI and foreign roots',
    () async {
      final player = const PlayerOptions().copyWith(autoNext: false).toJson();
      File(path).writeAsStringSync(
        jsonEncode({
          'foreign': {'keep': 'sentinel'},
          'tmdb': {'apiKey': 'tmdb-key'},
          'sync': {'revision': 3},
          'player': player,
          'ui': {
            'lastSiteKey': 'old-site',
            'themeMode': 'light',
            'playerVolume': 37,
            'playerResumeVolume': 78,
            'searchKeywords': ['prior-title'],
            'searchSimilarity': 54,
            'searchThread': 3,
            'historyClickAction': 'play',
            'historyScope': 'global',
            'episodeViewMode': 'list',
            'spiderDebugLog': false,
            'futureUi': {'keep': 42},
          },
        }),
      );
      final store = UiPreferencesStore(path: path);
      await store.load();
      final settings = NavigationPlaybackSettings(
        mode: NavigationPlaybackMode.autoPlay,
        maxMatchedSources: 15,
        preferCompleteSources: false,
        minEpisodeCompletenessPercent: 65,
      ).withConfig('config:1', NavigationSourceSelection(allSources: false));

      expect(await store.rememberNavigationPlayback(settings), isTrue);
      final root = readRoot();
      final ui = root['ui'] as Map;
      expect(root['foreign'], {'keep': 'sentinel'});
      expect(root['tmdb'], {'apiKey': 'tmdb-key'});
      expect(root['sync'], {'revision': 3});
      expect(root['player'], player);
      expect(root.containsKey('navigationPlayback'), isFalse);
      expect(ui['lastSiteKey'], 'old-site');
      expect(ui['themeMode'], 'light');
      expect(ui['playerVolume'], 37);
      expect(ui['playerResumeVolume'], 78);
      expect(ui['searchKeywords'], ['prior-title']);
      expect(ui['searchSimilarity'], 54);
      expect(ui['searchThread'], 3);
      expect(ui['historyClickAction'], 'play');
      expect(ui['historyScope'], 'global');
      expect(ui['episodeViewMode'], 'list');
      expect(ui['spiderDebugLog'], isFalse);
      expect(ui['futureUi'], {'keep': 42});
      expect(ui['navigationPlayback'], settings.toJson());

      final reloaded = UiPreferencesStore(path: path);
      await reloaded.load();
      expect(reloaded.navigationPlayback, settings);
      expect(
        reloaded.navigationPlayback.forConfig('config:1').allSources,
        isFalse,
      );
      final fewerSources = settings.copyWith(maxMatchedSources: 3);
      expect(await reloaded.rememberNavigationPlayback(fewerSources), isTrue);
      final afterCount = UiPreferencesStore(path: path);
      await afterCount.load();
      expect(afterCount.navigationPlayback.maxMatchedSources, 3);
      expect(afterCount.navigationPlayback.preferCompleteSources, isFalse);
      expect(afterCount.navigationPlayback.minEpisodeCompletenessPercent, 65);
      expect(afterCount.navigationPlayback, fewerSources);
    },
  );

  test('failed atomic writes retain accepted settings and a same-value retry really saves', () async {
    final store = UiPreferencesStore(path: path);
    await store.load();
    final accepted = NavigationPlaybackSettings(
      mode: NavigationPlaybackMode.legacy,
    );
    expect(await store.rememberNavigationPlayback(accepted), isTrue);
    final oldBytes = File(path).readAsStringSync();
    final temporary = Directory(
      settingsTempPathFor(path, SettingsWriter.uiPreferences),
    );
    temporary.createSync();
    final pending = accepted.copyWith(mode: NavigationPlaybackMode.autoPlay);
    expect(pending, isNot(accepted));

    expect(await store.rememberNavigationPlayback(pending), isFalse);
    expect(store.navigationPlayback, accepted);
    expect(File(path).readAsStringSync(), oldBytes);
    expect(await store.rememberNavigationPlayback(pending), isFalse);
    expect(store.navigationPlayback, accepted);
    temporary.deleteSync();
    expect(await store.rememberNavigationPlayback(pending), isTrue);
    expect(store.navigationPlayback, pending);
    final reloaded = UiPreferencesStore(path: path);
    await reloaded.load();
    expect(reloaded.navigationPlayback, pending);
  });

  test(
    'ordinary UI writes remove only legacy timeout and priority wait keys',
    () async {
      File(path).writeAsStringSync(
        jsonEncode({
          'ui': {
            'navigationPlayback': {
              'version': 1,
              'mode': 'autoPlay',
              'matchTimeoutSeconds': 15,
              'waitForHigherPriority': true,
              'byConfig': {},
            },
          },
        }),
      );
      final store = UiPreferencesStore(path: path);
      await store.load();
      expect(await store.rememberThemeMode('light'), isTrue);
      expect((readRoot()['ui'] as Map)['navigationPlayback'], {
        'version': 1,
        'mode': 'autoPlay',
        'byConfig': {},
      });
    },
  );

  test('ordinary migration preserves disk bytes on failed atomic write and retries', () async {
    final legacy = {
      'version': 1,
      'mode': 'autoPlay',
      'maxMatchedSources': 8,
      'preferCompleteSources': false,
      'minEpisodeCompletenessPercent': 92,
      'waitForHigherPriority': false,
      'matchTimeoutSeconds': 10,
      'futurePolicy': {'keep': true},
      'byConfig': {
        'peer': {'futureScope': 4},
      },
    };
    File(path).writeAsStringSync(
      jsonEncode({
        'ui': {'navigationPlayback': legacy},
      }),
    );
    final store = UiPreferencesStore(path: path);
    await store.load();
    final oldBytes = File(path).readAsStringSync();
    final temporary = Directory(
      settingsTempPathFor(path, SettingsWriter.uiPreferences),
    )..createSync();
    expect(await store.rememberPlayerVolume(31), isFalse);
    expect(File(path).readAsStringSync(), oldBytes);
    temporary.deleteSync();
    expect(await store.rememberPlayerVolume(31), isTrue);
    expect((readRoot()['ui'] as Map)['navigationPlayback'], {
      for (final entry in legacy.entries)
        if (entry.key != 'waitForHigherPriority' &&
            entry.key != 'matchTimeoutSeconds')
          entry.key: entry.value,
    });
    final reloaded = UiPreferencesStore(path: path);
    await reloaded.load();
    expect(reloaded.navigationPlayback.maxMatchedSources, 8);
    expect(reloaded.navigationPlayback.preferCompleteSources, isFalse);
    expect(reloaded.navigationPlayback.minEpisodeCompletenessPercent, 92);
  });

  test('ordinary UI writes retain foreign UI and peer-updated navigation preferences', () async {
    File(path).writeAsStringSync(
      jsonEncode({
        'ui': {
          'futureUi': {'sentinel': 42},
        },
      }),
    );
    final primary = UiPreferencesStore(path: path);
    final stalePeer = UiPreferencesStore(path: path);
    await primary.load();
    final first = NavigationPlaybackSettings(
      mode: NavigationPlaybackMode.legacy,
    );
    expect(await primary.rememberNavigationPlayback(first), isTrue);
    await stalePeer.load();
    final newest = first.copyWith(
      mode: NavigationPlaybackMode.search,
      maxMatchedSources: 7,
      preferCompleteSources: false,
      minEpisodeCompletenessPercent: 95,
    );
    expect(await primary.rememberNavigationPlayback(newest), isTrue);
    final peerObject = {
      ...newest.toJson(),
      'futurePolicy': {'keep': 73},
      'byConfig': {
        'config:peer': {
          'allSources': false,
          'selectedSiteKeys': ['b'],
          'prioritySiteKeys': ['b', 'a'],
          'futureScope': ['untouched'],
        },
      },
    };
    final peerRoot = readRoot();
    (peerRoot['ui'] as Map)['navigationPlayback'] = {
      ...peerObject,
      'waitForHigherPriority': true,
      'matchTimeoutSeconds': 15,
    };
    File(path).writeAsStringSync(jsonEncode(peerRoot));
    expect(await stalePeer.rememberThemeMode('light'), isTrue);
    final root = readRoot();
    expect((root['ui'] as Map)['navigationPlayback'], peerObject);
    expect((root['ui'] as Map)['futureUi'], {'sentinel': 42});
  });

  test('queued navigation and ordinary preference updates do not overwrite each other', () async {
    final store = UiPreferencesStore(path: path);
    await store.load();
    final first = NavigationPlaybackSettings(
      mode: NavigationPlaybackMode.legacy,
    );
    expect(first, isNot(store.navigationPlayback));
    final second = NavigationPlaybackSettings(
      mode: NavigationPlaybackMode.search,
    );
    final savingFirst = store.rememberNavigationPlayback(first);
    final savingTheme = store.rememberThemeMode('light');
    final savingSecond = store.rememberNavigationPlayback(second);
    final savingVolume = store.rememberPlayerVolume(31);
    writeSettingsSectionSync(
      path: path,
      writer: SettingsWriter.sync,
      mutate: (root) {
        root['sync'] = {'revision': 7};
        return true;
      },
    );

    expect(
      await Future.wait([savingFirst, savingTheme, savingSecond, savingVolume]),
      everyElement(isTrue),
    );
    final root = readRoot();
    expect((root['ui'] as Map)['navigationPlayback'], second.toJson());
    expect((root['ui'] as Map)['themeMode'], 'light');
    expect((root['ui'] as Map)['playerVolume'], 31);
    expect(root['sync'], {'revision': 7});
    expect(store.navigationPlayback, second);
  });
}
