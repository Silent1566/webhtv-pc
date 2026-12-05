import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';

void main() {
  test('quality fields round trip independently without reviving legacy control keys', () {
    final settings = NavigationPlaybackSettings.fromJson({
      'maxMatchedSources': 20,
      'preferCompleteSources': false,
      'minEpisodeCompletenessPercent': 100,
      'matchTimeoutSeconds': 1,
    });
    expect(settings.maxMatchedSources, 20);
    expect(settings.preferCompleteSources, isFalse);
    expect(settings.minEpisodeCompletenessPercent, 100);
    final saved = settings.toJson();
    expect(NavigationPlaybackSettings.fromJson(saved), settings);
    expect(saved.containsKey('matchTimeoutSeconds'), isFalse);
    expect(
      settings
          .copyWith(mode: NavigationPlaybackMode.autoPlay)
          .preferCompleteSources,
      isFalse,
    );
    expect(
      settings
          .copyWith(minEpisodeCompletenessPercent: 1)
          .normalized()
          .maxMatchedSources,
      20,
    );
    expect(settings.copyWith(preferCompleteSources: true), isNot(settings));
    expect(
      settings.copyWith(minEpisodeCompletenessPercent: 99),
      isNot(settings),
    );
  });

  test('malformed completeness preferences independently recover validated defaults', () {
    for (final invalid in [null, false, 0, -1, 101, 80.0, '80', {}, []]) {
      final settings = NavigationPlaybackSettings.fromJson({
        'mode': 'autoPlay',
        'maxMatchedSources': 1,
        'preferCompleteSources': 'false',
        'minEpisodeCompletenessPercent': invalid,
      });
      expect(settings.mode, NavigationPlaybackMode.autoPlay);
      expect(settings.maxMatchedSources, 1);
      expect(settings.preferCompleteSources, isTrue);
      expect(settings.minEpisodeCompletenessPercent, 80);
    }
    expect(
      NavigationPlaybackSettings(minEpisodeCompletenessPercent: 0)
          .normalized()
          .minEpisodeCompletenessPercent,
      80,
    );
    expect(
      NavigationPlaybackSettings(minEpisodeCompletenessPercent: 101)
          .normalized()
          .minEpisodeCompletenessPercent,
      80,
    );
  });

  test('legacy timeout migrates to a bounded completeness-prioritized source policy', () {
    final saved = NavigationPlaybackSettings.fromJson({
      'mode': 'autoPlay',
      'matchTimeoutSeconds': 15,
      'waitForHigherPriority': true,
    }).toJson();
    expect(saved['maxMatchedSources'], 3);
    expect(saved['preferCompleteSources'], isTrue);
    expect(saved['minEpisodeCompletenessPercent'], 80);
    expect(saved.containsKey('matchTimeoutSeconds'), isFalse);
    expect(saved.containsKey('waitForHigherPriority'), isFalse);
    expect(saved['mode'], 'autoPlay');
  });

  test('legacy priority wait is ignored and never serialized again', () {
    final settings = NavigationPlaybackSettings.fromJson({
      'mode': 'autoPlay',
      'maxMatchedSources': 15,
      'waitForHigherPriority': true,
      'byConfig': {
        'config:1': {
          'scope': 'custom',
          'selectedSiteKeys': ['b'],
          'prioritySiteKeys': ['b', 'a'],
        },
      },
    });
    final expected =
        NavigationPlaybackSettings(
          mode: NavigationPlaybackMode.autoPlay,
          maxMatchedSources: 15,
        ).withConfig(
          'config:1',
          NavigationSourceSelection(
            allSources: false,
            selectedSiteKeys: {'b'},
            prioritySiteKeys: ['b', 'a'],
          ),
        );

    expect(settings, expected);
    expect(settings.hashCode, expected.hashCode);
    expect(settings.toJson().containsKey('waitForHigherPriority'), isFalse);
    expect(settings.copyWith().normalized(), expected);
    expect(settings.toString(), isNot(contains('waitForHigherPriority')));
  });

  test('defaults select automatic source discovery with all sources', () {
    final settings = NavigationPlaybackSettings();

    expect(settings.mode, NavigationPlaybackMode.autoPlay);
    expect(settings.maxMatchedSources, 3);
    expect(settings.toJson().containsKey('waitForHigherPriority'), isFalse);
    expect(settings.forConfig('config:1').allSources, isTrue);
    expect(settings.forConfig('config:1').includes('new-site'), isTrue);
  });

  test('malformed persisted fields recover safely without changing unrelated settings', () {
    final settings = NavigationPlaybackSettings.fromJson({
      'mode': 'unknown',
      'maxMatchedSources': 61,
      'waitForHigherPriority': 'true',
      'byConfig': {
        'bad scope': {'scope': 'unknown', 'selectedSiteKeys': 'site-a'},
      },
    });

    expect(settings.mode, NavigationPlaybackMode.autoPlay);
    expect(settings.maxMatchedSources, 3);
    expect(settings.toJson().containsKey('waitForHigherPriority'), isFalse);
    expect(settings.forConfig('bad scope').allSources, isTrue);
    expect(settings.forConfig('bad scope').selectedSiteKeys, isEmpty);
  });

  test('missing or malformed settings select automatic source discovery', () {
    for (final raw in [null, false, 1, 'bad', [], <String, Object?>{}]) {
      expect(
        NavigationPlaybackSettings.fromJson(raw).mode,
        NavigationPlaybackMode.autoPlay,
        reason: 'settings: $raw',
      );
    }
  });

  test(
    'invalid modes default independently of source and quality preferences',
    () {
      for (final invalid in [null, false, 0, 1.5, '', 'unknown', {}, []]) {
        final settings = NavigationPlaybackSettings.fromJson({
          'mode': invalid,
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
        });
        expect(
          settings.mode,
          NavigationPlaybackMode.autoPlay,
          reason: '$invalid',
        );
        expect(settings.maxMatchedSources, 7);
        expect(settings.preferCompleteSources, isFalse);
        expect(settings.minEpisodeCompletenessPercent, 95);
        expect(settings.forConfig('config:1').allSources, isFalse);
        expect(settings.forConfig('config:1').selectedSiteKeys, {'b'});
        expect(settings.forConfig('config:1').prioritySiteKeys, ['b', 'a']);
      }
    },
  );

  test('explicit saved mode strings survive older preference payloads', () {
    const modes = {
      'legacy': NavigationPlaybackMode.legacy,
      'sourceAware': NavigationPlaybackMode.sourceAware,
      'autoPlay': NavigationPlaybackMode.autoPlay,
      'search': NavigationPlaybackMode.search,
    };
    for (final version in [null, 1, 2]) {
      for (final entry in modes.entries) {
        final settings = NavigationPlaybackSettings.fromJson({
          'version': ?version,
          'mode': entry.key,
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
        });
        expect(settings.mode, entry.value);
        expect(settings.maxMatchedSources, 7);
        expect(settings.preferCompleteSources, isFalse);
        expect(settings.minEpisodeCompletenessPercent, 95);
        expect(settings.forConfig('config:1').allSources, isFalse);
        expect(settings.forConfig('config:1').selectedSiteKeys, {'b'});
        expect(settings.forConfig('config:1').prioritySiteKeys, ['b', 'a']);
        expect(settings.toJson()['mode'], entry.key);
        expect(settings.toJson()['version'], 2);
        expect(
          NavigationPlaybackSettings.fromJson(settings.toJson()),
          settings,
        );
      }
    }
  });

  test('all four modes and source count bounds survive JSON round trips', () {
    for (final mode in NavigationPlaybackMode.values) {
      for (final count in [1, 3, 20]) {
        final settings = NavigationPlaybackSettings(
          mode: mode,
          maxMatchedSources: count,
        );
        expect(
          NavigationPlaybackSettings.fromJson(settings.toJson()),
          settings,
        );
        expect(settings.toJson().containsKey('waitForHigherPriority'), isFalse);
      }
    }
  });

  test(
    'custom selection stays empty and independent across configuration scopes',
    () {
      final first = NavigationSourceSelection(
        allSources: false,
        selectedSiteKeys: {'  chosen  '},
      );
      final settings = NavigationPlaybackSettings()
          .withConfig(' config:1 ', first)
          .withConfig('config:2', NavigationSourceSelection(allSources: false));

      expect(settings.forConfig('config:1').allSources, isFalse);
      expect(settings.forConfig('config:1').includes('chosen'), isTrue);
      expect(settings.forConfig('config:2').allSources, isFalse);
      expect(settings.forConfig('config:2').selectedSiteKeys, isEmpty);
      expect(settings.forConfig('config:3').allSources, isTrue);
      expect(
        settings.forConfig('config:1'),
        isNot(settings.forConfig('config:2')),
      );
    },
  );

  test(
    'keys are immutable normalized copies and changed site sets append stably',
    () {
      final selected = <String>{'  alpha  ', '', 'beta', 'alpha'};
      final priorities = [' beta ', 'alpha', 'beta', '', 'removed'];
      final source = NavigationSourceSelection(
        allSources: false,
        selectedSiteKeys: selected,
        prioritySiteKeys: priorities,
      );
      final settings = NavigationPlaybackSettings(
        maxMatchedSources: 1,
        byConfig: {' config:9 ': source},
      );
      selected.add('mutated-later');
      priorities.add('mutated-later');

      expect(source.selectedSiteKeys, {'alpha', 'beta'});
      expect(source.prioritySiteKeys, ['beta', 'alpha', 'removed']);
      expect(
        () => source.selectedSiteKeys.add('blocked'),
        throwsUnsupportedError,
      );
      expect(
        () => source.prioritySiteKeys.add('blocked'),
        throwsUnsupportedError,
      );
      expect(() => settings.byConfig.clear(), throwsUnsupportedError);
      expect(
        source.orderKeys([' beta ', 'gamma', 'alpha', 'gamma', 'deleted']),
        ['beta', 'alpha', 'gamma', 'deleted'],
      );
      expect(
        NavigationSourceSelection(
          allSources: false,
          selectedSiteKeys: source.selectedSiteKeys,
        ).orderKeys(['beta', 'gamma', 'alpha', 'renamed']),
        ['beta', 'gamma', 'alpha', 'renamed'],
      );
    },
  );

  test(
    'custom JSON preserves explicit empty range and ignores removed keys',
    () {
      final settings = NavigationPlaybackSettings.fromJson({
        'byConfig': {
          'config:empty': {
            'scope': 'custom',
            'selectedSiteKeys': ['gone', 'gone'],
            'prioritySiteKeys': ['old', 'old'],
          },
          'config:all': {
            'scope': 'all',
            'selectedSiteKeys': ['old-selection'],
            'prioritySiteKeys': ['first'],
          },
        },
      });

      expect(NavigationPlaybackSettings.fromJson(settings.toJson()), settings);
      expect(settings.forConfig('config:all').selectedSiteKeys, {
        'old-selection',
      });
      expect(settings.forConfig('config:empty').allSources, isFalse);
      expect(settings.forConfig('config:empty').includes('new'), isFalse);
      expect(settings.forConfig('config:empty').toJson()['scope'], 'custom');
      expect(settings.forConfig('config:empty').prioritySiteKeys, ['old']);
      expect(
        settings.forConfig('config:all').orderKeys([
          'first',
          'renamed-new-key',
        ]),
        ['first', 'renamed-new-key'],
      );
    },
  );

  test('malformed JSON types use safe independent defaults and strict integer budgets', () {
    for (final raw in [null, false, 1, 'bad', []]) {
      expect(
        NavigationPlaybackSettings.fromJson(raw),
        NavigationPlaybackSettings(),
      );
      expect(
        NavigationSourceSelection.fromJson(raw),
        NavigationSourceSelection(),
      );
    }
    for (final invalid in [null, false, 0, -1, 21, 5.5, 5.0, '5', {}, []]) {
      final settings = NavigationPlaybackSettings.fromJson({
        'mode': 'search',
        'maxMatchedSources': invalid,
        'waitForHigherPriority': true,
        'byConfig': 'bad',
      });
      expect(settings.maxMatchedSources, 3);
      expect(settings.mode, NavigationPlaybackMode.search);
      expect(settings.toJson().containsKey('waitForHigherPriority'), isFalse);
      expect(settings.byConfig, isEmpty);
    }
  });

  test('selection and order reset independently and equality ignores set or map order', () {
    final selection = NavigationSourceSelection(
      allSources: false,
      selectedSiteKeys: {'b', 'a'},
      prioritySiteKeys: ['b', 'a'],
    );
    expect(selection.copyWith(allSources: true).selectedSiteKeys, {'a', 'b'});
    expect(selection.copyWith(allSources: true).prioritySiteKeys, ['b', 'a']);
    expect(selection.copyWith(prioritySiteKeys: []).selectedSiteKeys, {
      'a',
      'b',
    });
    final equal = NavigationSourceSelection.fromJson({
      'scope': 'custom',
      'selectedSiteKeys': [' a ', 'b', 'a', '', 2, null],
      'prioritySiteKeys': [' b ', 'a', 'b', null],
    });
    expect(equal, selection);
    expect(equal.hashCode, selection.hashCode);
    final scopes = {'config:1': selection};
    final snapshot = NavigationPlaybackSettings(byConfig: scopes);
    scopes.clear();
    expect(snapshot.byConfig.keys, ['config:1']);
    expect(snapshot.copyWith().hashCode, snapshot.hashCode);
  });

  test('without a real config record global changes never create a default override', () {
    final settings = NavigationPlaybackSettings()
        .withConfig('', NavigationSourceSelection(allSources: false))
        .withConfig(' default ', NavigationSourceSelection(allSources: false));
    expect(settings.byConfig, isEmpty);
    expect(settings.forConfig('default').allSources, isTrue);
  });

  test('copyWith and normalization enforce source count bounds and preserve empty scope', () {
    final base = NavigationPlaybackSettings(maxMatchedSources: 90).normalized();
    final custom = NavigationSourceSelection(allSources: false)
        .copyWith(prioritySiteKeys: [' b ', 'a', 'b']);

    expect(base.maxMatchedSources, 3);
    expect(
      base.copyWith(maxMatchedSources: 1).normalized().maxMatchedSources,
      1,
    );
    expect(custom.allSources, isFalse);
    expect(custom.prioritySiteKeys, ['b', 'a']);
  });
}
