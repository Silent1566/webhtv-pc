import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  late Directory root;
  late AppState state;
  late List<Uri> requests;
  late Future<http.Response> Function(Uri) respond;

  http.Response result(String? id) => http.Response(
    jsonEncode({
      'class': [],
      'list': [
        if (id != null) {'vod_id': id, 'vod_name': 'Recommended title'},
      ],
    }),
    200,
  );

  Future<void> importSites({int? selectedIndex, bool other = true}) async {
    expect(
      await state.importConfig(
        jsonEncode({
          'sites': [
            {
              'key': 'selected',
              'name': 'Selected',
              'type': 1,
              'api': 'https://fixture.test/selected',
              'searchable': 1,
              'indexs': ?selectedIndex,
            },
            if (other)
              {
                'key': 'other',
                'name': 'Other',
                'type': 1,
                'api': 'https://fixture.test/other',
                'searchable': 1,
              },
          ],
        }),
      ),
      isTrue,
    );
    await state.selectSite(state.siteItems.first.site);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ai-search-priority-');
    requests = [];
    respond = (uri) async => result('actual-${uri.path.substring(1)}');
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': root.path,
          'data': root.path,
          'cache': '${root.path}/cache',
          'state': '${root.path}/state',
        },
      ),
      log: LogService(),
      httpClient: MockClient((request) async {
        if (!request.url.queryParameters.containsKey('wd')) return result(null);
        requests.add(request.url);
        return respond(request.url);
      }),
    );
  });

  tearDown(() async {
    state.dispose();
    await root.delete(recursive: true);
  });

  test(
    'ordinary selected-site miss preserves full-search fallback results',
    () async {
      await importSites(selectedIndex: 0);
      respond = (uri) async =>
          result(uri.path == '/other' ? 'actual-other' : null);
      final outcome = await state.searchRecommendation('Recommended title');
      expect(requests.first.path, '/selected');
      expect(requests.first.queryParameters['quick'], 'true');
      expect(requests.skip(1).map((uri) => uri.path), ['/selected', '/other']);
      expect(
        requests
            .skip(1)
            .every((uri) => !uri.queryParameters.containsKey('quick')),
        isTrue,
      );
      expect(outcome!.siteKey, '');
      expect(outcome.siteKeys, isNull);
      expect(outcome.totalItems, 1);
      expect(
        outcome.results
            .singleWhere((entry) => entry.siteKey == 'other')
            .result!
            .list
            .single
            .vodId,
        'actual-other',
      );
      expect(state.activeSearch, same(outcome));
    },
  );

  test(
    'navigation fallback with no matches never retries selected site',
    () async {
      await importSites(selectedIndex: 1);
      respond = (uri) async => result(null);
      final outcome = await state.searchRecommendation('Recommended title');
      expect(requests.map((uri) => uri.path), ['/other']);
      expect(outcome!.totalItems, 0);
      expect(outcome.finished, isTrue);
      expect(outcome.cancelled, isFalse);
    },
  );

  test(
    'navigation-only configuration returns an honest empty search',
    () async {
      await importSites(selectedIndex: 1, other: false);
      final outcome = await state.searchRecommendation('Recommended title');
      expect(requests, isEmpty);
      expect(outcome!.siteKeys, isEmpty);
      expect(outcome.totalSites, 0);
      expect(outcome.totalItems, 0);
      expect(outcome.finished, isTrue);
      expect(state.activeSearch, same(outcome));
    },
  );

  for (final navigation in [false, true]) {
    test(
      'cancelling ${navigation ? "navigation fallback" : "ordinary priority"} does not start another search',
      () async {
        await importSites(selectedIndex: navigation ? 1 : 0);
        final started = Completer<void>();
        final pending = Completer<http.Response>();
        respond = (uri) {
          started.complete();
          return pending.future;
        };
        final searching = state.searchRecommendation('Recommended title');
        await started.future.timeout(const Duration(seconds: 2));
        state.cancelSearch();
        try {
          final outcome = await searching.timeout(const Duration(seconds: 2));
          expect(outcome!.cancelled, isTrue);
          expect(outcome.results, isEmpty);
          expect(state.activeSearch, same(outcome));
          expect(requests.map((uri) => uri.path), [
            navigation ? '/other' : '/selected',
          ]);
        } finally {
          pending.complete(result('late-result'));
          await Future<void>.delayed(Duration.zero);
        }
        expect(state.activeSearch!.results, isEmpty);
        expect(requests, hasLength(1));
      },
    );
  }

  test(
    'superseded selected-site search does not overwrite the new search',
    () async {
      await importSites();
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      respond = (uri) async {
        if (uri.queryParameters['wd'] == 'old') {
          started.complete();
          return pending.future;
        }
        return result('new-result');
      };
      final previous = state.searchRecommendation('old');
      await started.future.timeout(const Duration(seconds: 2));
      try {
        final current = await state.searchAll('new', siteKey: 'other');
        final obsolete = await previous.timeout(const Duration(seconds: 2));
        expect(obsolete, isNot(same(current)));
        expect(state.activeSearch, same(current));
        expect(current.results.single.result!.list.single.vodId, 'new-result');
        expect(requests.map((uri) => uri.queryParameters['wd']), [
          'old',
          'new',
        ]);
      } finally {
        pending.complete(result('late-result'));
        await Future<void>.delayed(Duration.zero);
      }
      expect(state.activeSearch!.keyword, 'new');
    },
  );

  test(
    'selected navigation site is excluded from recommendation fallback',
    () async {
      await importSites(selectedIndex: 1);
      final outcome = await state.searchRecommendation('Recommended title');
      expect(requests.map((uri) => uri.path), ['/other']);
      expect(requests.single.queryParameters['quick'], isNull);
      expect(outcome!.siteKey, '');
      expect(outcome.siteKeys, {'other'});
      expect(outcome.results.single.result!.list.single.vodId, 'actual-other');
      expect(state.activeSearch, same(outcome));
    },
  );

  test(
    'ordinary selected-site hit uses quick search and avoids fallback',
    () async {
      await importSites();
      final outcome = await state.searchRecommendation('Recommended title');
      expect(outcome!.siteKey, 'selected');
      expect(
        outcome.results.single.result!.list.single.vodId,
        'actual-selected',
      );
      expect(requests.map((uri) => uri.path), ['/selected']);
      expect(requests.single.queryParameters['quick'], 'true');
    },
  );
}
