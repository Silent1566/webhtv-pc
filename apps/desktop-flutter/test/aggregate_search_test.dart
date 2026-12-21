import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/search_result_aggregator.dart';
import 'package:webhtv_pc/core/search_result_filter.dart';
import 'package:webhtv_pc/core/search_site_scope.dart';
import 'package:webhtv_pc/services/search_preferences_store.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';

AggregateSearchSource source(
  String site,
  String id,
  String title, {
  String? year,
  String? pic,
  String? remarks,
  bool folder = false,
}) => AggregateSearchSource(
  siteKey: site,
  siteName: site,
  vod: Vod(
    vodId: id,
    vodName: title,
    vodYear: year,
    vodPic: pic,
    vodRemarks: remarks,
    vodTag: folder ? 'folder' : null,
  ),
);

void main() {
  test('traditional source titles survive the existing similarity filter', () {
    expect(searchResultMatches('三体', '三體', 30), isTrue);
    expect(searchResultMatches('庆余年', '慶餘年', 100), isTrue);
  });

  test(
    'action cards are never merged even when their visible titles match',
    () {
      final groups = aggregateSearchResults([
        for (final key in ['a', 'b'])
          AggregateSearchSource(
            siteKey: key,
            siteName: key,
            vod: Vod(
              vodId: 'action-$key',
              vodName: '三体',
              extra: {'action': '{type: input}'},
            ),
          ),
      ]);
      expect(groups, hasLength(2));
    },
  );

  test(
    'normalizes traditional fullwidth aliases quality and equivalent seasons',
    () {
      for (final title in [
        '慶餘年 第二季 [4K]',
        '庆余年 第２季（粤语）',
        '庆余年 S02 国语版 1080P',
        '慶餘年 season 02 高清',
      ]) {
        expect(normalizeAggregateSearchTitle(title), '庆余年s2', reason: title);
      }
      expect(normalizeAggregateSearchTitle('ＡＢＣ（别名） 1080P'), 'abc');
      expect(normalizeAggregateSearchTitle('2012'), '2012');
      expect(normalizeAggregateSearchTitle('三體（導演剪輯版）'), '三体导演剪辑版');
      expect(normalizeAggregateSearchTitle('三體（電視版）'), '三体电视版');
      expect(normalizeAggregateSearchTitle('三体（特别版）'), '三体特别版');
    },
  );

  test('preserves original items deduplicates same id but retains quality variants', () {
    final a = source('a', '1', '庆余年', year: '2019');
    final b = source('b', '2', '慶餘年', pic: 'local-cover', remarks: '4K 粤语');
    final variant = source('b', '3', '庆余年 高清', remarks: '国语');
    final single = source('c', '4', '三体');
    final groups = aggregateSearchResults([a, single, b, a, variant]);
    expect(groups, hasLength(2));
    expect(groups.first.sources, [a, b, variant]);
    expect(groups.first.sourceCount, 2);
    expect(groups.first.representative, same(b));
    expect(groups.first.imageUrl, 'local-cover');
    expect(groups.first.remarks, '4K 粤语');
    expect(groups.first.year, '2019');
    expect(groups.last.sources.single, same(single));
  });

  test('separates remakes seasons editions and ambiguous missing years in every order', () {
    final unknown = source('u', '0', '狮子王');
    final old = source('a', '1', '獅子王', year: '1994');
    final newer = source('b', '2', '狮子王 2019 4K');
    for (final items in [
      [unknown, old, newer],
      [old, unknown, newer],
      [newer, old, unknown],
    ]) {
      final groups = aggregateSearchResults(items);
      expect(groups, hasLength(3));
      expect(groups.every((g) => g.sources.length == 1), isTrue);
    }
    expect(aggregateSearchResults([unknown, old]), hasLength(1));
    final editions = aggregateSearchResults([
      source('a', '1', '三体 第一季'),
      source('b', '2', '三体 第二季'),
      source('c', '3', '三体（特别篇）'),
      source('d', '4', '三体（剧场版）'),
      source('e', '5', '三体'),
    ]);
    expect(editions, hasLength(5));
  });

  test('keeps folders separate and stable group keys as sources arrive', () {
    final a = source('a', '1', '三体', year: '2023');
    final b = source('b', '2', '三體', year: '2023');
    final c = source('c', '3', '三体', remarks: '高清');
    expect(
      aggregateSearchResults([a, b]).single.key,
      aggregateSearchResults([a, b, c]).single.key,
    );
    final groups = aggregateSearchResults([
      source('a', 'folder', '三体', folder: true),
      source('b', 'folder', '三体', folder: true),
      a,
      b,
    ]);
    expect(groups, hasLength(3));
    expect(groups[0].sources.single.vod.isFolder, isTrue);
    expect(groups[1].sources.single.vod.isFolder, isTrue);
  });

  test('explicit search scope wins and unsearchable current site falls back to all', () {
    final current = Site.fromJson({
      'key': 'home',
      'name': '首页',
      'type': 1,
      'api': 'local',
    });
    expect(
      defaultSearchSiteKey(
        explicitSiteKey: ' target ',
        aggregate: true,
        homeSite: current,
      ),
      'target',
    );
    expect(defaultSearchSiteKey(aggregate: true, homeSite: current), '');
    expect(defaultSearchSiteKey(aggregate: false, homeSite: current), 'home');
    final hidden = Site.fromJson({'key': 'hidden', 'name': '隐藏', 'hide': 1});
    expect(defaultSearchSiteKey(aggregate: false, homeSite: hidden), '');
    expect(defaultSearchSiteKey(aggregate: false), '');
  });

  test(
    'persists aggregate preferences without changing legacy UI settings',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aggregate-search-prefs-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final legacy = UiPreferencesStore(
        path: '${directory.path}/settings.json',
      );
      await legacy.load();
      await legacy.rememberSearchSimilarity(60);
      final path = '${directory.path}/aggregate-search.json';
      final store = SearchPreferencesStore(path: path);
      expect(store.aggregate, isTrue);
      expect(store.merge, isFalse);
      expect(store.siteKeys, isNull);
      expect(
        await store.save(
          aggregate: false,
          merge: true,
          siteKeys: [' b ', 'a', 'b', ''],
        ),
        isTrue,
      );
      await legacy.rememberSearchThread(4);
      final reopened = SearchPreferencesStore(path: path);
      expect(reopened.aggregate, isFalse);
      expect(reopened.merge, isTrue);
      expect(reopened.siteKeys, ['b', 'a']);
      expect(legacy.searchSimilarity, 60);
      expect(
        (jsonDecode(File(legacy.path).readAsStringSync())
            as Map)['ui']['searchSimilarity'],
        60,
      );
      expect(await reopened.save(siteKeys: []), isTrue);
      expect(SearchPreferencesStore(path: path).siteKeys, isEmpty);
      expect(await reopened.save(resetSiteKeys: true), isTrue);
      expect(SearchPreferencesStore(path: path).siteKeys, isNull);
      File(path).writeAsStringSync('{broken');
      expect(SearchPreferencesStore(path: path).aggregate, isTrue);
    },
  );
}
