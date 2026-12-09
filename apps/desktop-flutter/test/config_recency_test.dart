import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/config_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';

void main() {
  late Directory temp;
  late AppPaths paths;
  late AppState state;

  Future<AppState> openState() async {
    final result = AppState(
      paths: paths,
      log: MemoryOnlyLogService(),
      httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
    );
    await result.bootstrap();
    return result;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('webhtv-config-recency-');
    paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/state',
      },
    );
    state = await openState();
  });

  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  int seed(String name) => state.database!.saveConfig(
    name: name,
    origin: 'https://example.test/$name.json',
    json: {
      'sites': [
        {
          'key': name,
          'name': name,
          'type': 0,
          'api': 'https://example.test/$name/',
        },
      ],
    },
    siteCount: 1,
    makeActive: false,
  );

  Future<void> showSwitcher(
    WidgetTester tester, {
    List<ConfigRecord>? records,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: ConfigSwitcherDialog(
          records: records ?? state.savedConfigs,
          activeId: state.activeRecord?.id,
        ),
      ),
    );
  }

  List<int> visibleIds(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map(
        (tile) =>
            int.parse((tile.key! as ValueKey<String>).value.split('-').last),
      )
      .toList();

  testWidgets('导入即使用，记录新的最近使用时间', (tester) async {
    final previous = seed('previous');
    await tester.runAsync(() async {
      expect(await state.activateConfigRecord(previous), isTrue);
      final previousUse = state.activeRecord!.lastUsedAt;
      expect(previousUse, isNotNull);
      final imported = await state.importConfig(
        jsonEncode({
          'sites': [
            {
              'key': 'imported',
              'name': 'imported',
              'type': 0,
              'api': 'https://example.test/imported/',
            },
          ],
        }),
        displayName: 'imported',
      );
      expect(imported, isTrue, reason: state.lastError?.toString());
      expect(state.activeRecord!.lastUsedAt!.isAfter(previousUse!), isTrue);
    });
    final importedId = state.activeRecord!.id;
    await showSwitcher(tester);
    expect(visibleIds(tester), [importedId, previous]);
  });

  testWidgets('切换失败不记为最近使用', (tester) async {
    final invalid = state.database!.saveConfig(
      name: 'invalid',
      origin: 'https://example.test/invalid.json',
      json: const {},
      makeActive: false,
    );
    await tester.runAsync(() async {
      expect(await state.activateConfigRecord(invalid), isFalse);
    });
    expect(
      state.database!
          .listConfigs()
          .singleWhere((r) => r.id == invalid)
          .lastUsedAt,
      isNull,
    );
  });

  testWidgets('同一使用时间稳定排序，未使用项靠后且不修改输入列表', (tester) async {
    final now = DateTime.utc(2026);
    ConfigRecord record(int id, {DateTime? used}) => ConfigRecord(
      id: id,
      name: 'record-$id',
      origin: 'https://example.test/$id.json',
      updatedAt: now,
      lastUsedAt: used,
      siteCount: 1,
      liveCount: 0,
    );
    final records = [
      record(1, used: now),
      record(2),
      record(3, used: now),
      record(4),
    ];
    await showSwitcher(tester, records: records);
    expect(visibleIds(tester), [3, 1, 4, 2]);
    expect(records.map((r) => r.id), [1, 2, 3, 4]);
  });

  testWidgets('时钟回拨也按成功使用先后排序，不改内容更新时间', (tester) async {
    final first = seed('first');
    final second = seed('second');
    final before = state.database!.listConfigs().singleWhere(
      (r) => r.id == second,
    );
    final future = DateTime.utc(2100);
    await tester.runAsync(() async {
      final raw = sqlite3.open(paths.databasePath);
      try {
        raw.execute('UPDATE configs SET last_used_at=? WHERE id=?;', [
          future.millisecondsSinceEpoch,
          first,
        ]);
      } finally {
        raw.close();
      }
      expect(await state.activateConfigRecord(second), isTrue);
    });
    expect(state.activeRecord!.lastUsedAt!.isAfter(future), isTrue);
    expect(state.activeRecord!.updatedAt, before.updatedAt);
    await showSwitcher(tester);
    expect(visibleIds(tester), [second, first]);
  });

  testWidgets('旧库加列不丢配置，重复打开保留使用时间', (tester) async {
    final id = seed('legacy');
    await tester.runAsync(() async {
      state.dispose();
      final legacy = sqlite3.open(paths.databasePath);
      try {
        legacy.execute('ALTER TABLE configs DROP COLUMN last_used_at;');
        legacy.execute(
          "UPDATE meta SET value='14' WHERE key='schema_version';",
        );
      } finally {
        legacy.close();
      }
      state = await openState();
      expect(
        state.database!.schemaVersionValue,
        '${AppDatabase.schemaVersion}',
      );
      final restored = state.database!.listConfigs().single;
      expect(restored.id, id);
      expect(restored.name, 'legacy');
      expect(restored.lastUsedAt, isNull);
      expect(restored.json['sites'], isNotEmpty);
      expect(await state.activateConfigRecord(id), isTrue);
      final used = state.activeRecord!.lastUsedAt;
      expect(used, isNotNull);
      state.dispose();
      state = await openState();
      expect(state.activeRecord!.lastUsedAt, used);
    });
  });

  testWidgets('切换框按成功使用时间倒序，未使用项不抢占前排', (tester) async {
    final first = seed('first');
    final second = seed('second');
    await tester.runAsync(() async {
      expect(
        await state.activateConfigRecord(second),
        isTrue,
        reason: state.lastError?.toString(),
      );
      expect(
        await state.activateConfigRecord(first),
        isTrue,
        reason: state.lastError?.toString(),
      );
    });
    final unused = seed('unused');

    await showSwitcher(tester);

    expect(visibleIds(tester), [first, second, unused]);
  });

  testWidgets('刷新旧配置及重启不改变最近使用顺序', (tester) async {
    final first = seed('first');
    final second = seed('second');
    await tester.runAsync(() async {
      expect(
        await state.activateConfigRecord(first),
        isTrue,
        reason: state.lastError?.toString(),
      );
      expect(
        await state.activateConfigRecord(second),
        isTrue,
        reason: state.lastError?.toString(),
      );
    });
    final unused = seed('unused');
    state.database!.refreshConfigContent(
      first,
      json: {
        ...state.savedConfigs.singleWhere((record) => record.id == first).json,
        'wallpaper': 'changed',
      },
      siteCount: 1,
      liveCount: 0,
    );
    await tester.runAsync(() async {
      state.dispose();
      state = await openState();
    });

    await showSwitcher(tester);

    expect(visibleIds(tester), [second, first, unused]);
  });
}
