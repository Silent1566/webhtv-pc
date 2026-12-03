import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/android_bridge.dart';
import 'package:webhtv_pc/services/web_home_store.dart';
import 'package:webhtv_pc/state/local_site_sources.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/config_parser.dart';

Site _site(Map<String, Object?> capabilities) => Site.fromJson({
  'key': 'source-a',
  'name': 'Source A',
  'type': 3,
  'api': 'https://example.test/api',
  ...capabilities,
})!;

void main() {
  test(
    'invalid capability emits safe config diagnostics without its raw value',
    () {
      final doc = parseConfigDocument(
        jsonEncode({
          'sites': [
            {
              'key': 'bad',
              'name': 'Bad',
              'type': 1,
              'api': 'http://test',
              'searchable': 'https://secret.test/token',
              'changeable': 2,
              'quickSearch': false,
            },
          ],
        }),
      );
      expect(doc.config!.sites.single.searchable, isFalse);
      expect(doc.diagnostics, contains('站点 bad 的 searchable 非法，已按禁用处理'));
      expect(doc.diagnostics.join(' '), isNot(contains('secret.test')));
      expect(doc.diagnostics.any((d) => d.contains('changeable')), isFalse);
    },
  );
  test(
    'ordinary TVBox sources default missing and null capabilities to enabled',
    () {
      for (final source in [
        _site({}),
        _site({'searchable': null, 'changeable': null, 'quickSearch': null}),
      ]) {
        expect(source.searchable, isTrue);
        expect(source.changeable, isTrue);
        expect(source.quickSearch, isTrue);
      }
    },
  );

  test('capabilities accept only explicit TVBox one and true flags', () {
    for (final value in [1, true, '1', 'true', ' TRUE ']) {
      final source = _site({
        'searchable': value,
        'changeable': value,
        'quickSearch': value,
      });
      expect(source.searchable, isTrue, reason: '$value enables search');
      expect(source.changeable, isTrue, reason: '$value enables change');
      expect(source.quickSearch, isTrue, reason: '$value enables quick search');
    }
  });

  test(
    'explicit zero, two, false and invalid capability flags stay disabled',
    () {
      for (final value in [
        0,
        2,
        false,
        '0',
        '2',
        'false',
        'bogus',
        3.5,
        {},
        [],
      ]) {
        final source = _site({
          'searchable': value,
          'changeable': value,
          'quickSearch': value,
        });
        expect(source.searchable, isFalse, reason: '$value disables search');
        expect(source.changeable, isFalse, reason: '$value disables change');
        expect(
          source.quickSearch,
          isFalse,
          reason: '$value disables quick search',
        );
      }
    },
  );

  test(
    'capability serialization keeps the established zero-one representation',
    () {
      final site = Site.fromJson({
        'key': 'source-a',
        'name': 'Source A',
        'type': 3,
        'api': 'https://example.test/api',
        'searchable': 1,
        'changeable': 0,
        'quickSearch': true,
      })!;

      expect(site.toJson()['searchable'], 1);
      expect(site.toJson()['changeable'], 0);
      expect(site.toJson()['quickSearch'], 1);
    },
  );

  test('direct Site construction and explicit WebHome adaptation keep false defaults', () {
    final direct = Site(key: 'plain', name: 'Plain', type: 3, api: 'plain');
    final webHome = buildLocalSourceSites(
      spiders: [],
      webHomeSources: [
        const WebHomeSource(
          key: 'html',
          name: 'HTML',
          entry: 'index.html',
          importedAt: '',
          entrySha256: '',
        ),
      ],
    ).single;
    for (final site in [direct, webHome]) {
      expect(site.searchable, isFalse);
      expect(site.changeable, isFalse);
      expect(site.quickSearch, isFalse);
    }
  });

  test('gateway JSON and host rewrite preserve normalized capabilities', () {
    for (final flags in [
      <String, Object?>{},
      {'searchable': 2, 'changeable': 'true', 'quickSearch': false},
    ]) {
      final conversion = convertGatewayConfig(
        reachableBase: 'http://192.0.2.1:9978',
        jsonText: jsonEncode({
          'sites': [
            {
              'key': 'bridge',
              'name': 'Bridge',
              'type': 4,
              'api': 'http://127.0.0.1:9978/vod/api',
              ...flags,
            },
          ],
        }),
      );
      final site = conversion.config.sites.single;
      expect(site.api, 'http://192.0.2.1:9978/vod/api');
      expect(site.searchable, flags.isEmpty);
      expect(site.changeable, isTrue);
      expect(site.quickSearch, flags.isEmpty);
      expect(site.toJson()['searchable'], flags.isEmpty ? 1 : 0);
    }
  });

  test('generic asFlag retains its established nonzero contract', () {
    expect(asFlag(2), isTrue);
    expect(asFlag('2'), isTrue);
    expect(asFlag(null), isFalse);
  });
}
