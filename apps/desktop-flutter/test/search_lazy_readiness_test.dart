import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';

import 'support/detail_test_seams.dart';

void main() {
  late Directory root;
  late HttpServer server;
  late AppState state;
  late List<String> paths;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('search-lazy-readiness-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    paths = [];
    server.listen((request) async {
      paths.add(request.uri.path);
      await request.drain<void>();
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'class': [],
          'list': request.uri.path.endsWith('/search')
              ? [
                  {'vod_id': 'ready', 'vod_name': 'Cold source result'},
                ]
              : [],
        }),
      );
      await request.response.close();
    });
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': root.path,
          'data': root.path,
          'cache': '${root.path}/cache',
          'state': '${root.path}/logs',
        },
      ),
      log: MemoryOnlyLogService(),
    );
    await bootstrapWithoutExternalMeta(state);
    expect(
      await state.importConfig(
        jsonEncode({
          'sites': [
            {
              'key': 'base',
              'name': 'Base',
              'type': 1,
              'searchable': 0,
              'api': 'http://127.0.0.1:${server.port}/base',
            },
          ],
        }),
      ),
      isTrue,
    );
    expect(
      await state.addInjectedSites(
        jsonEncode([
          {
            'key': 'cold',
            'name': 'Cold',
            'type': 3,
            'searchable': 1,
            'api': 'http://127.0.0.1:${server.port}/spider/',
          },
          {
            'key': 'unrelated',
            'name': 'Unrelated',
            'type': 3,
            'searchable': 1,
            'api': 'spider-local:unrelated-missing',
          },
        ]),
      ),
      2,
    );
    expect(state.siteItems.map((item) => item.site.key), [
      'base',
      'cold',
      'unrelated',
    ]);
    paths.clear();
  });

  tearDown(() async {
    state.dispose();
    await state.pythonEnvironmentIdle;
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  test('cold scoped search prepares only its requested unready site', () async {
    expect(
      state.siteItems
          .where((item) => item.site.type == 3)
          .every((item) => item.availability.preparing),
      isTrue,
    );
    final result = await state.searchAll('cold query', siteKey: 'cold');
    expect(result.finished, isTrue);
    expect(result.succeededCount, 1);
    expect(result.totalSites, 1);
    expect(result.skippedUnsupported, 0);
    expect(
      result.results.single.result!.list.single.vodName,
      'Cold source result',
    );
    expect(paths.where((path) => path.endsWith('/search')), hasLength(1));
    expect(
      state.siteItems.last.availability.preparing,
      isTrue,
      reason: 'search readiness must not scan an unrelated site outside the selected scope',
    );
  });

  test(
    'cancelling during cold-site preparation settles without sending search',
    () async {
      final searching = state.searchAll('cold query', siteKey: 'cold');
      state.cancelSearch();
      final result = await searching.timeout(const Duration(seconds: 2));
      expect(result.cancelled, isTrue);
      expect(result.finished, isTrue);
      expect(result.results, isEmpty);
      expect(paths, isEmpty);
    },
  );

  test(
    'cancellation log excludes a completed unsupported readiness skip',
    () async {
      expect(
        await state.setSiteManualOrder(['unrelated', 'cold', 'base']),
        isTrue,
      );
      void cancelAfterSkip() {
        if (state.activeSearch?.skippedUnsupported == 1) {
          state.cancelSearch();
        }
      }

      state.addListener(cancelAfterSkip);
      try {
        final result = await state.searchAll('cold query', maxConcurrency: 1);
        expect(result.cancelled, isTrue);
        expect(result.skippedUnsupported, 1);
        expect(result.totalSites, 1);
        expect(result.results, isEmpty);
        final message = state.log.entries
            .lastWhere((entry) => entry.scope == 'search')
            .message;
        expect(message, contains('未完成来源=1'));
      } finally {
        state.removeListener(cancelAfterSkip);
      }
    },
  );

  test(
    'unready unsupported site is skipped only after its own preparation',
    () async {
      final result = await state.searchAll('cold query', siteKey: 'unrelated');
      expect(result.finished, isTrue);
      expect(result.totalSites, 0);
      expect(result.skippedUnsupported, 1);
      expect(result.results, isEmpty);
      expect(state.siteItems.last.availability.preparing, isFalse);
      expect(
        state.siteItems
            .singleWhere((item) => item.site.key == 'cold')
            .availability
            .preparing,
        isTrue,
      );
      expect(paths, isEmpty);
    },
  );
}
