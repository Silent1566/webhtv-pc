import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/folder_browser_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';

import 'local_source_sites_test.dart' show deleteTempWhenReleased;
import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';

void main() {
  setUpAll(loadFixtureFonts);

  test('withFilters returns a fresh unmodifiable state and leaves parent filters unchanged', () async {
    final dir = await Directory.systemTemp.createTemp('folder-filter-');
    addTearDown(() => deleteTempWhenReleased(dir));
    final state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${dir.path}/config',
          'data': '${dir.path}/data',
          'cache': '${dir.path}/cache',
          'state': '${dir.path}/state',
        },
      ),
      log: LogService(),
      httpClient: MockClient((request) async {
        final rootGroup = {
          'key': 'genre',
          'name': 'Root genre',
          'value': [
            {'n': 'All', 'v': ''},
            {'n': 'Drama', 'v': 'drama'},
          ],
        };
        final otherGroup = {
          'key': 'year',
          'name': 'Other category year',
          'value': [
            {'n': 'All', 'v': ''},
            {'n': '2024', 'v': '2024'},
          ],
        };
        final fallbackGroup = {
          'key': 'actor',
          'name': 'Single-key fallback',
          'value': [
            {'n': 'All', 'v': ''},
            {'n': 'Actor', 'v': 'actor'},
          ],
        };
        final filters = switch (request.url.queryParameters['t']) {
          'root' => {
            'root': [rootGroup],
            'other': [otherGroup],
          },
          'single' => {
            'unrelated': [fallbackGroup],
          },
          _ => {
            'root': [rootGroup],
            'other': [otherGroup],
          },
        };
        return http.Response(jsonEncode({'list': [], 'filters': filters}), 200);
      }),
    );
    await bootstrapWithoutExternalMeta(state);
    await state.importConfig(
      jsonEncode({
        'sites': [
          {'key': 's', 'name': 'S', 'type': 4, 'api': 'https://s.invalid/api'},
        ],
      }),
    );
    final parent = FolderBrowserState(
      service: state.siteService!,
      site: state.selectedSite!,
      folder: Vod(vodId: 'root', vodName: 'Root'),
      filters: {'genre': 'all'},
      filterGroups: const [
        VodFilterGroup(
          key: 'genre',
          name: 'Genre',
          options: [
            VodFilterOption(name: 'All', value: ''),
            VodFilterOption(name: 'Drama', value: 'drama'),
          ],
        ),
      ],
    );
    final child = parent.withFilters({'genre': 'drama', 'year': '2024'});
    expect(parent.filters, {'genre': 'all'});
    expect(child.filters, {'genre': 'drama', 'year': '2024'});
    expect(child.filterGroups.single.key, 'genre');
    expect(identical(parent, child), isFalse);
    expect(() => child.filters['genre'] = 'mutate', throwsUnsupportedError);
    child.dispose();
    parent.dispose();

    final root = FolderBrowserState(
      service: state.siteService!,
      site: state.selectedSite!,
      folder: Vod(vodId: 'root', vodName: 'Root'),
      filterGroups: [
        VodFilterGroup(
          key: 'genre',
          name: 'Inherited genre',
          options: const [],
        ),
      ],
    );
    await root.load();
    expect(root.filterGroups.map((group) => group.key), ['genre']);
    expect(root.filterGroups.single.name, 'Root genre');

    final nested = FolderBrowserState(
      service: state.siteService!,
      site: state.selectedSite!,
      folder: Vod(vodId: 'missing', vodName: 'Nested'),
      filterGroups: root.filterGroups,
    );
    await nested.load();
    expect(nested.filterGroups.map((group) => group.key), ['genre']);
    expect(nested.filterGroups.single.name, 'Root genre');

    final singleKey = FolderBrowserState(
      service: state.siteService!,
      site: state.selectedSite!,
      folder: Vod(vodId: 'single', vodName: 'Single fallback'),
    );
    await singleKey.load();
    expect(singleKey.filterGroups.map((group) => group.key), ['actor']);

    singleKey.dispose();
    nested.dispose();
    root.dispose();
    state.dispose();
  });

  testWidgets('folder filter sheet applies a new immutable category map', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Map<String, String>? applied;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'FixtureCJK'),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: IconButton(
                key: const ValueKey('folder-filter-button'),
                tooltip: '筛选目录',
                onPressed: () async {
                  applied = await showFolderFilterSelector(
                    context,
                    groups: const [
                      VodFilterGroup(
                        key: 'genre',
                        name: '类型',
                        options: [
                          VodFilterOption(name: '全部', value: ''),
                          VodFilterOption(name: '剧情', value: 'drama'),
                        ],
                      ),
                    ],
                    initialFilters: const {},
                  );
                },
                icon: const Icon(Icons.filter_list),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('folder-filter-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('目录筛选'), findsOneWidget);
    expect(find.text('类型'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('category-filter-genre-drama')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('folder-filter-apply')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(applied, {'genre': 'drama'});
  });
}
