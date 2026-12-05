import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/ad_rule_library.dart';
import 'package:webhtv_pc/core/ad_rules.dart';
import 'package:webhtv_pc/core/imported_ad_rule_candidates.dart';

Map<String, Object?> rule({
  Object? hosts = const ['media.example.com'],
  Object? protection = const ['/main/'],
  Object? ads = const ['/ads/'],
  Object? script,
}) => {
  'name': '广告',
  'hosts': hosts,
  'regex': protection,
  'exclude': ads,
  'script': ?script,
};
List<ImportedAdRuleCandidate> analyze(
  Map<String, Object?> config, {
  String source = '订阅',
  String url = 'https://user:secret@config.example/list?token=secret#x',
}) =>
    analyzeInterfaceAdRules(config: config, sourceName: source, sourceUrl: url);
List<ImportedAdRuleCandidate> hostCandidates([
  String host = 'ads.example.com',
]) => analyze({
  'ads': [host],
});
void main() {
  late Directory dir;
  late String path;
  late AdRuleLibraryStore library;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('candidate-test-');
    path = '${dir.path}/candidates.json';
    library = AdRuleLibraryStore(path: '${dir.path}/library.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));
  test('normalizes ads, hashes private source URL and dedupes content', () {
    final found = analyze({
      'ads': ['HTTPS://Ads.Example.com:443/a', 'ads.example.com.', '*', 42],
    });
    expect(found, hasLength(1));
    expect(found.single.hosts, ['ads.example.com']);
    expect(found.single.sourceType, 'ads');
    expect(
      found.single.sourceConfigUrlHash,
      matches(RegExp(r'^[a-f0-9]{64}$')),
    );
    expect(
      found.single.sourceConfigUrlHash,
      analyze({
        'ads': ['ads.example.com'],
      }, url: 'https://config.example/list?other=1').single.sourceConfigUrlHash,
    );
  });
  test('reverses Android exclude and regex while keeping playlist scope', () {
    final c = analyze({
      'rules': [rule()],
    }).single;
    expect(c.hosts, ['media.example.com']);
    expect(c.regex, ['/ads/']);
    expect(c.exclude, ['/main/']);
    expect(c.sourceType, 'rules');
  });
  for (final e in <String, Map<String, Object?>>{
    'missing scope': rule(hosts: null),
    'mixed bad scope': rule(hosts: ['media.example.com', '*']),
    'invalid protection': rule(protection: ['[']),
    'mixed bad protection': rule(protection: ['/main/', '[']),
    'malformed protection': rule(protection: 'main'),
    'script': rule(script: ['js']),
    'nested repetition': rule(ads: [r'(ad+)+']),
    'whole playlist': rule(ads: [r'#EXTINF:.*\n.*\.ts']),
    'catch all': rule(ads: ['.*']),
    'no ad signal': {
      ...rule(ads: ['/content/']),
      'name': 'content',
    },
  }.entries) {
    test('rejects unsafe candidate ${e.key}', () {
      expect(
        analyze({
          'rules': [e.value],
        }),
        isEmpty,
      );
    });
  }
  test('ignoring survives duplicate refresh and reload', () {
    final s = ImportedAdRuleCandidateStore(path: path);
    final c = hostCandidates();
    expect(s.merge(c, library: library), isTrue);
    expect(s.ignoreCandidates([c.single.id]), 1);
    expect(
      s.merge(
        analyze({
          'ads': ['ads.example.com'],
        }, source: 'other'),
        library: library,
      ),
      isTrue,
    );
    final r = ImportedAdRuleCandidateStore(path: path);
    expect(r.entries.single.status, 'ignored');
    expect(r.entries.single.seenCount, 2);
  });
  test('converts to safe HLS mapping, default disabled and protects main', () {
    final s = ImportedAdRuleCandidateStore(path: path);
    final c = analyze({
      'rules': [rule()],
    });
    s.merge(c, library: library);
    expect(s.importCandidates([c.single.id], library: library), 1);
    expect(library.entries.single.enabled, isFalse);
    expect(library.entries.single.hlsRules.single['playlistHostSuffixes'], [
      'media.example.com',
    ]);
    expect(
      library.entries.single.hlsRules.single['hostSuffixes'] ?? const [],
      isEmpty,
    );
    expect(
      s.importCandidates([c.single.id], library: library, enabled: true),
      0,
    );
  });
  test('unreadable version remains intact and read-only', () {
    const raw = '{"version":999,"entries":[]}';
    File(path).writeAsStringSync(raw);
    final s = ImportedAdRuleCandidateStore(path: path);
    expect(s.writable, isFalse);
    expect(s.merge(hostCandidates(), library: library), isFalse);
    expect(File(path).readAsStringSync(), raw);
    expect(s.backupAndStartOver(), isNotNull);
  });
  test('write failure preserves pending state and reports zero success', () {
    final s = ImportedAdRuleCandidateStore(path: path);
    final c = hostCandidates();
    s.merge(c, library: library);
    final before = File(path).readAsStringSync();
    Directory('$path.tmp').createSync();
    expect(s.ignoreCandidates([c.single.id]), 0);
    expect(s.entries.single.status, 'pending');
    expect(File(path).readAsStringSync(), before);
    expect(s.importCandidates([c.single.id], library: library), 0);
  });
  test('content dedupe retains existing user edits and toggle', () {
    library.add(
      AdRuleEntry(
        id: 'mine',
        name: 'my edit',
        enabled: false,
        ads: ['ads.example.com'],
      ),
    );
    final s = ImportedAdRuleCandidateStore(path: path);
    final c = hostCandidates();
    s.merge(c, library: library);
    expect(
      s.importCandidates([c.single.id], library: library, enabled: true),
      1,
    );
    expect(library.entries, hasLength(1));
    expect(library.entries.single.name, 'my edit');
    expect(library.entries.single.enabled, isFalse);
  });
  test(
    'effective rules scope playlist and do not classify it as blocked host',
    () {
      final s = ImportedAdRuleCandidateStore(path: path);
      final c = analyze({
        'rules': [rule()],
      });
      s.merge(c, library: library);
      s.importCandidates([c.single.id], library: library, enabled: true);
      final effective = resolveEffectiveRules(
        config: null,
        library: library.entries,
        adBlockEnabled: true,
      );
      expect(effective.adHosts, isEmpty);
      expect(effective.hlsRules.single.playlistHostSuffixes, [
        'media.example.com',
      ]);
      expect(effective.hlsRules.single.hostSuffixes, isEmpty);
    },
  );

  test('real HLS cleaner drops ad but preserves protected content and scope', () {
    final store = ImportedAdRuleCandidateStore(path: path);
    final input = analyze({
      'rules': [
        rule(ads: [r'/ad/.*\.ts'], protection: [r'/content/.*\.ts']),
      ],
    });
    expect(input, hasLength(1));
    store.merge(input, library: library);
    expect(
      store.importCandidates(
        [input.single.id],
        library: library,
        enabled: true,
      ),
      1,
    );
    final effective = resolveEffectiveRules(
      config: null,
      library: library.entries,
      adBlockEnabled: true,
    );
    expect(effective.adHosts, isEmpty);
    const playlist =
        '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\n/ad/spot.ts\n#EXTINF:10,\n/content/main.ts\n#EXTINF:10,\n/other.ts\n#EXT-X-ENDLIST\n';
    final clean = cleanHlsPlaylist(
      text: playlist,
      playlistUri: Uri.parse('https://media.example.com/list.m3u8'),
      rules: effective,
    );
    expect(clean.removedSegments, 1);
    expect(clean.text, contains('/content/main.ts'));
    expect(clean.text, contains('/other.ts'));
    expect(clean.text, isNot(contains('/ad/spot.ts')));
    expect(
      cleanHlsPlaylist(
        text: playlist,
        playlistUri: Uri.parse('https://other.example.com/list.m3u8'),
        rules: effective,
      ).text,
      playlist,
    );
    library.remove(library.entries.single.id);
    store.merge(input, library: library);
    expect(store.pending, hasLength(1));
  });

  test(
    'batch imports distinct ads with distinct IDs and refresh dedupes them',
    () {
      final store = ImportedAdRuleCandidateStore(path: path);
      final candidates = [
        ...hostCandidates('ads.one.test'),
        ...hostCandidates('ads.two.test'),
      ];
      expect(store.merge(candidates, library: library), isTrue);
      expect(
        store.importCandidates(candidates.map((c) => c.id), library: library),
        2,
      );
      expect(library.entries, hasLength(2));
      expect(library.entries.map((e) => e.id).toSet(), hasLength(2));
      expect(store.merge(candidates, library: library), isTrue);
      expect(
        store.importCandidates(candidates.map((c) => c.id), library: library),
        0,
      );
      expect(library.entries, hasLength(2));
    },
  );

  test('dedupe distinguishes every runtime guard and mixed ads with HLS', () {
    final c = analyze({
      'rules': [rule()],
    }).single;
    final variants = <Map<String, Object?>>[
      {
        'playlistHostRegex': [r'media\.example\.com'],
      },
      {'playlistPath': '/live/'},
      {'minDuration': 1, 'maxDuration': 15},
      {'requireDiscontinuity': true},
      {'requireCrossDomain': true},
      {
        'hostSuffixes': ['ads.example.com'],
        'minimumSignals': 2,
      },
    ];
    for (var i = 0; i < variants.length; i++) {
      library.add(
        AdRuleEntry(
          id: 'guard-$i',
          name: 'custom',
          enabled: true,
          hlsRules: [
            {
              'id': 'hls-$i',
              'playlistHostSuffixes': c.hosts,
              'segmentUrlRegex': c.regex,
              'excludeUrlRegex': c.exclude,
              ...variants[i],
            },
          ],
          source: kAdRuleSourceImported,
        ),
      );
    }
    final store = ImportedAdRuleCandidateStore(path: path);
    store.merge([c], library: library);
    expect(store.importCandidates([c.id], library: library), 1);
    expect(library.entries, hasLength(variants.length + 1));
    final ad = hostCandidates().single;
    library.add(
      AdRuleEntry(
        id: 'mixed',
        name: 'mixed',
        enabled: true,
        ads: ad.hosts,
        hlsRules: library.entries.last.hlsRules,
        source: kAdRuleSourceImported,
      ),
    );
    store.merge([ad], library: library);
    expect(store.importCandidates([ad.id], library: library), 1);
    expect(library.entries, hasLength(variants.length + 3));
  });
  test('fingerprint retains typed list boundaries', () {
    final a = analyze({
      'rules': [
        rule(ads: ['/ad/', '/advert/'], protection: ['/main/']),
      ],
    }).single;
    final b = analyze({
      'rules': [
        rule(ads: ['/ad/'], protection: ['/advert/', '/main/']),
      ],
    }).single;
    expect(a.fingerprint, isNot(b.fingerprint));
  });
  test(
    'hand-built and persisted candidates cannot bypass scope protection',
    () {
      final valid = analyze({
        'rules': [rule()],
      }).single;
      final raw = valid.toJson();
      raw['hosts'] = <String>[];
      final forged = ImportedAdRuleCandidate.fromJson(raw)!;
      final store = ImportedAdRuleCandidateStore(path: path);
      store.merge([forged], library: library);
      expect(store.importCandidates([forged.id], library: library), 0);
      expect(library.entries, isEmpty);
      File(path).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'entries': [raw],
        }),
      );
      final loaded = ImportedAdRuleCandidateStore(path: path);
      expect(loaded.importCandidates([forged.id], library: library), 0);
      expect(library.entries, isEmpty);
    },
  );
  test('ads candidates have a readable source reason', () {
    expect(hostCandidates().single.reasons, isNotEmpty);
  });

  test('retry after candidate save failure preserves edited owned entry', () {
    final store = ImportedAdRuleCandidateStore(path: path);
    final candidate = hostCandidates().single;
    expect(store.merge([candidate], library: library), isTrue);
    final blocker = Directory('$path.tmp')..createSync();
    expect(store.importCandidates([candidate.id], library: library), 0);
    expect(library.entries, hasLength(1));
    final edited = library.entries.single.copyWith(
      name: 'my title',
      ads: ['my.new.example.com'],
      enabled: true,
      source: kAdRuleSourceUser,
    );
    expect(library.update(edited), isTrue);
    final before = jsonEncode(library.entries.single.toJson());
    expect(blocker.path, '$path.tmp');
    blocker.deleteSync();
    expect(store.importCandidates([candidate.id], library: library), 1);
    expect(library.entries, hasLength(1));
    expect(jsonEncode(library.entries.single.toJson()), before);
    expect(store.entries.single.libraryRuleId, edited.id);
    File(path).writeAsStringSync('broken candidate store');
    final recovered = ImportedAdRuleCandidateStore(path: path);
    expect(recovered.backupAndStartOver(), isNotNull);
    recovered.merge([candidate], library: library);
    expect(recovered.importCandidates([candidate.id], library: library), 1);
    expect(jsonEncode(library.entries.single.toJson()), before);
  });
  test('pending candidate linked ID retains edited library entry', () {
    final c = hostCandidates().single.copyWith(libraryRuleId: 'linked-user');
    library.add(
      AdRuleEntry(
        id: 'linked-user',
        name: 'mine',
        ads: ['changed.example.com'],
        enabled: false,
      ),
    );
    final before = jsonEncode(library.entries.single.toJson());
    final store = ImportedAdRuleCandidateStore(path: path);
    store.merge([c], library: library);
    expect(store.importCandidates([c.id], library: library, enabled: true), 1);
    expect(library.entries, hasLength(1));
    expect(jsonEncode(library.entries.single.toJson()), before);
  });
  for (final ads in <List<String>>[
    ['https://AD.example.com/x'],
    ['https://AD.example.com:8443/x', 'ad.example.com:443'],
    [' AD.Example.com:443 ', '', ' ', '/missing-host', '...'],
  ]) {
    test('runtime-equivalent disabled host entry stays disabled: $ads', () {
      library.add(
        AdRuleEntry(id: 'existing', name: 'disabled', ads: ads, enabled: false),
      );
      final before = jsonEncode(library.entries.single.toJson());
      final c = hostCandidates('ad.example.com').single;
      final store = ImportedAdRuleCandidateStore(path: path);
      store.merge([c], library: library);
      expect(
        store.importCandidates([c.id], library: library, enabled: true),
        1,
      );
      expect(library.entries, hasLength(1));
      expect(jsonEncode(library.entries.single.toJson()), before);
    });
  }
  test('invalid ad inputs do not alias a valid host candidate', () {
    library.add(
      AdRuleEntry(
        id: 'invalid',
        ads: ['', ' ', '/missing-host', '...'],
        enabled: false,
      ),
    );
    final c = hostCandidates('ad.example.com').single;
    final store = ImportedAdRuleCandidateStore(path: path);
    store.merge([c], library: library);
    expect(store.importCandidates([c.id], library: library), 1);
    expect(library.entries, hasLength(2));
    expect(
      analyze({
        'ads': ['', ' ', '/missing-host', '...', 'http://[bad'],
      }),
      isEmpty,
    );
  });
}
