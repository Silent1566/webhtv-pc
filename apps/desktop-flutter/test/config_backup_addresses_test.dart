/// 配置备用地址（对齐安卓版 urlsJson + 容灾切换）。
///
/// 覆盖纯地址规则、存储迁移/CRUD、导入/编辑/手动刷新/启动后台刷新的回退行为。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:webhtv_pc/core/config_failover.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';

Map<String, Object?> configJsonFor(String baseUrl, String id) => {
  'name': '配置-$id',
  'sites': [
    {
      'key': 'site-$id',
      'name': '站点-$id',
      'type': 1,
      'api': '$baseUrl/api/$id/',
      'searchable': 1,
    },
  ],
};

void main() {
  group('纯规则：config_failover', () {
    test('地址归一化去空、trim、保序去重', () {
      expect(normalizeConfigAddresses([' a ', '', 'b', 'a', '  ', 'c', 'b']), [
        'a',
        'b',
        'c',
      ]);
    });

    test('备用地址多行文本解析与回填往返', () {
      const text =
          ' https://b.test/c.json \r\n\r\nhttps://c.test/c.json\r https://a.test/c.json\nhttps://b.test/c.json';
      final parsed = parseConfigBackupAddresses(
        text,
        primary: 'https://a.test/c.json',
      );
      expect(parsed, ['https://b.test/c.json', 'https://c.test/c.json']);
      expect(
        formatConfigBackupAddresses(parsed),
        'https://b.test/c.json\nhttps://c.test/c.json',
      );
      expect(
        parseConfigBackupAddresses(formatConfigBackupAddresses(parsed)),
        parsed,
      );
    });

    test('候选顺序为主地址在前、备用在后，去重但不截断', () {
      expect(
        configFailoverCandidates(
          primary: 'https://a.test/c.json',
          backups: [
            'https://a.test/c.json',
            'https://b.test/c.json',
            'https://c.test/c.json',
            'https://d.test/c.json',
          ],
        ),
        [
          'https://a.test/c.json',
          'https://b.test/c.json',
          'https://c.test/c.json',
          'https://d.test/c.json',
        ],
      );
      expect(
        configFailoverCandidates(
          primary: '  ',
          backups: ['https://b.test/c.json'],
        ),
        isEmpty,
      );
    });

    test('主地址切换按安卓 replaceUrl：旧主地址移除、命中项排最前', () {
      expect(
        configBackupsAfterAddressSwitch(
          currentPrimary: 'A',
          backups: ['B', 'C'],
          nextPrimary: 'B',
        ),
        ['C'],
      );
      expect(
        configBackupsAfterAddressSwitch(
          currentPrimary: 'A',
          backups: ['B', 'C'],
          nextPrimary: 'C',
        ),
        ['B'],
      );
      expect(
        configBackupsAfterAddressSwitch(
          currentPrimary: 'A',
          backups: ['B', 'C'],
          nextPrimary: 'D',
        ),
        ['B', 'C'],
      );
      expect(
        configBackupsAfterAddressSwitch(
          currentPrimary: 'A',
          backups: ['B', 'C'],
          nextPrimary: 'A',
        ),
        ['B', 'C'],
      );
    });
  });

  group('存储层：backup_urls 与 v15→v16 迁移', () {
    test('saveConfig 保存归一化后的备用地址，读回一致', () {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      db.saveConfig(
        name: '带备用',
        origin: 'https://example.test/a.json',
        json: const {'sites': <Object?>[]},
        sourceKey: LocalSourceKey.of('https://example.test/a.json'),
        backupUrls: [
          ' https://example.test/b.json ',
          '',
          'https://example.test/a.json',
          'https://example.test/b.json',
          'https://example.test/c.json',
        ],
      );
      final record = db.listConfigs().single;
      expect(record.backupUrls, [
        'https://example.test/b.json',
        'https://example.test/c.json',
      ]);

      // 不传 backupUrls 的覆盖写保留既有备用地址。
      db.saveConfig(
        name: '带备用',
        origin: 'https://example.test/a.json',
        json: const {'sites': <Object?>[]},
        sourceKey: LocalSourceKey.of('https://example.test/a.json'),
      );
      expect(db.listConfigs().single.backupUrls, record.backupUrls);
    });

    test('updateConfigIdentity 更新备用地址不碰内容与更新时间，可按新主地址归一化', () {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final id = db.saveConfig(
        name: '旧名',
        origin: 'https://example.test/a.json',
        json: const {
          'sites': [
            {
              'key': 'k',
              'name': 'K',
              'type': 0,
              'api': 'https://example.test/k/',
            },
          ],
        },
        siteCount: 1,
        sourceKey: LocalSourceKey.of('https://example.test/a.json'),
        backupUrls: [
          'https://example.test/b.json',
          'https://example.test/c.json',
        ],
      );
      final before = db.listConfigs().single;

      db.updateConfigIdentity(
        id,
        name: '新名',
        backupUrls: [
          'https://example.test/new.json',
          'https://example.test/a.json',
        ],
      );
      final afterRename = db.listConfigs().single;
      expect(afterRename.name, '新名');
      expect(afterRename.origin, before.origin);
      expect(afterRename.json, before.json);
      expect(afterRename.siteCount, before.siteCount);
      expect(afterRename.updatedAt, before.updatedAt);
      expect(afterRename.backupUrls, ['https://example.test/new.json']);

      // 主地址改成原备用地址：归一化后该地址不再出现在备用列表中。
      db.updateConfigIdentity(
        id,
        name: '新名',
        origin: 'https://example.test/new.json',
        sourceKey: LocalSourceKey.of('https://example.test/new.json'),
      );
      expect(db.listConfigs().single.backupUrls, isEmpty);
    });

    test('refreshConfigContent 传 backupUrls 则更新，不传则保留', () {
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final id = db.saveConfig(
        name: '刷新',
        origin: 'https://example.test/a.json',
        json: const {'sites': <Object?>[]},
        backupUrls: ['https://example.test/b.json'],
      );
      db.refreshConfigContent(
        id,
        json: const {'sites': <Object?>[]},
        siteCount: 0,
        liveCount: 0,
      );
      expect(db.listConfigs().single.backupUrls, [
        'https://example.test/b.json',
      ]);

      db.refreshConfigContent(
        id,
        json: const {'sites': <Object?>[]},
        siteCount: 0,
        liveCount: 0,
        backupUrls: ['https://example.test/c.json'],
      );
      expect(db.listConfigs().single.backupUrls, [
        'https://example.test/c.json',
      ]);
    });

    test('无 backup_urls 的旧库升级后补列默认空列表且原数据不变', () {
      final dir = Directory.systemTemp.createTempSync('webhtv-migrate-backup-');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final path = p.join(dir.path, 'legacy-v15.sqlite3');
      final seeded = AppDatabase.open(path).database!;
      seeded.saveConfig(
        name: '老配置',
        origin: 'https://example.test/a.json',
        json: const {'sites': <Object?>[]},
        sourceKey: LocalSourceKey.of('https://example.test/a.json'),
      );
      seeded.dispose();

      final raw = sqlite3.open(path);
      raw.execute('ALTER TABLE configs DROP COLUMN backup_urls;');
      raw.execute("UPDATE meta SET value='15' WHERE key='schema_version';");
      raw.close();

      final opened = AppDatabase.open(path);
      expect(opened.succeeded, isTrue, reason: opened.error);
      final db = opened.database!;
      addTearDown(db.dispose);
      expect(db.schemaVersionValue, AppDatabase.schemaVersion.toString());
      final record = db.listConfigs().single;
      expect(record.name, '老配置');
      expect(record.origin, 'https://example.test/a.json');
      expect(record.backupUrls, isEmpty);
    });
  });

  group('状态层：导入/编辑/刷新/后台回退', () {
    late HttpServer server;
    late String baseUrl;
    late List<String> requestedPaths;
    late Map<String, List<String?>> seenIfNoneMatch;
    final states = <AppState>[];
    final tempDirs = <Directory>[];

    setUp(() async {
      requestedPaths = [];
      seenIfNoneMatch = {};
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';
      server.listen((request) async {
        try {
          final path = request.uri.path;
          if (!path.startsWith('/api/')) requestedPaths.add(path);
          seenIfNoneMatch
              .putIfAbsent(path, () => [])
              .add(request.headers.value(HttpHeaders.ifNoneMatchHeader));
          if (path.startsWith('/bad') || path.startsWith('/api/')) {
            request.response.statusCode = HttpStatus.notFound;
            return;
          }
          if (path == '/etag.json') {
            final inm = request.headers.value(HttpHeaders.ifNoneMatchHeader);
            request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
            if (inm == '"v1"') {
              request.response.statusCode = HttpStatus.notModified;
            } else {
              request.response.headers.contentType = ContentType.json;
              request.response.write(
                jsonEncode(configJsonFor(baseUrl, 'etag')),
              );
            }
            return;
          }
          final id = path.split('/').last.replaceAll('.json', '');
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode(configJsonFor(baseUrl, id)));
        } finally {
          await request.response.close();
        }
      });
    });

    tearDown(() async {
      for (final state in states) {
        state.dispose();
      }
      states.clear();
      for (final dir in tempDirs) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
      tempDirs.clear();
      await server.close(force: true);
    });

    Future<AppState> newState() async {
      final dir = await Directory.systemTemp.createTemp('webhtv-backup-state-');
      tempDirs.add(dir);
      final state = AppState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${dir.path}/webhtv-pc',
            'data': '${dir.path}/webhtv-pc',
            'cache': '${dir.path}/webhtv-pc/cache',
            'state': '${dir.path}/webhtv-pc/logs',
          },
        ),
        log: LogService(),
      );
      states.add(state);
      await state.bootstrap();
      return state;
    }

    int seedRecord(
      AppState state, {
      required String name,
      required String origin,
      List<String> backupUrls = const [],
      String? sourceKey,
      bool makeActive = false,
      Map<String, Object?>? json,
      int siteCount = 1,
    }) => state.database!.saveConfig(
      name: name,
      origin: origin,
      json: json ?? configJsonFor(baseUrl, 'seed'),
      siteCount: siteCount,
      liveCount: 0,
      backupUrls: backupUrls,
      makeActive: makeActive,
      sourceKey: sourceKey ?? LocalSourceKey.of(origin),
    );

    test('导入：主地址失败时回退到备用地址并落库', () async {
      final state = await newState();
      final ok = await state.importConfig(
        '$baseUrl/bad-primary.json',
        displayName: '主备导入',
        backupAddresses: ['$baseUrl/good-b.json'],
      );
      expect(ok, isTrue, reason: state.lastError?.logLine);
      final record = state.database!.listConfigs().single;
      expect(record.origin, '$baseUrl/good-b.json');
      expect(record.backupUrls, isEmpty);
      expect(
        ((record.json['sites'] as List).first as Map)['key'],
        'site-good-b',
      );
      expect(state.activeRecord?.id, record.id);
      expect(requestedPaths, ['/bad-primary.json', '/good-b.json']);
    });

    test('导入：主地址成功时保存归一化备用地址，不请求备用地址', () async {
      final state = await newState();
      final ok = await state.importConfig(
        '$baseUrl/good-a.json',
        backupAddresses: [
          ' $baseUrl/good-b.json ',
          '',
          '$baseUrl/good-a.json',
          '$baseUrl/good-b.json',
          '$baseUrl/good-c.json',
        ],
      );
      expect(ok, isTrue, reason: state.lastError?.logLine);
      final record = state.database!.listConfigs().single;
      expect(record.origin, '$baseUrl/good-a.json');
      expect(record.backupUrls, [
        '$baseUrl/good-b.json',
        '$baseUrl/good-c.json',
      ]);
      expect(requestedPaths, ['/good-a.json']);
    });

    test('导入：遍历到较后的成功地址，成功后不再请求后续地址', () async {
      final state = await newState();
      final ok = await state.importConfig(
        '$baseUrl/bad-0.json',
        backupAddresses: [
          '$baseUrl/bad-1.json',
          '$baseUrl/bad-2.json',
          '$baseUrl/bad-3.json',
          '$baseUrl/good-late.json',
          '$baseUrl/good-unused.json',
        ],
      );
      expect(ok, isTrue, reason: state.lastError?.logLine);
      expect(requestedPaths, [
        '/bad-0.json',
        '/bad-1.json',
        '/bad-2.json',
        '/bad-3.json',
        '/good-late.json',
      ]);
      expect(
        state.database!.listConfigs().single.origin,
        '$baseUrl/good-late.json',
      );
    });

    test('刷新：所有备用地址均尝试一次，全失败保留缓存并报告最后错误', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '遍历失败',
        origin: '$baseUrl/bad-0.json',
        backupUrls: [
          '$baseUrl/bad-0.json',
          '$baseUrl/bad-1.json',
          '$baseUrl/bad-2.json',
          '$baseUrl/bad-2.json',
          '$baseUrl/bad-3.json',
          '$baseUrl/bad-4.json',
          '$baseUrl/bad-5.json',
        ],
      );
      final before = state.database!.listConfigs().single;
      expect(await state.refreshConfigRecord(id), isFalse);
      expect(requestedPaths, [
        '/bad-0.json',
        '/bad-1.json',
        '/bad-2.json',
        '/bad-3.json',
        '/bad-4.json',
        '/bad-5.json',
      ]);
      expect(state.lastError?.detail, contains('/bad-5.json'));
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, before.origin);
      expect(after.backupUrls, before.backupUrls);
      expect(after.json, before.json);
      expect(after.updatedAt, before.updatedAt);
    });

    test('启动后台刷新：遍历较后的备用地址成功后停止', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '后台遍历',
        origin: '$baseUrl/bad-0.json',
        backupUrls: [
          '$baseUrl/bad-1.json',
          '$baseUrl/bad-2.json',
          '$baseUrl/bad-3.json',
          '$baseUrl/good-late.json',
          '$baseUrl/good-unused.json',
        ],
      );
      await state.refreshConfigsInBackground();
      expect(requestedPaths, [
        '/bad-0.json',
        '/bad-1.json',
        '/bad-2.json',
        '/bad-3.json',
        '/good-late.json',
      ]);
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, '$baseUrl/good-late.json');
      expect(after.lastCheckError, isNull);
    });

    test('导入：主地址协议非法也进入备用地址候选', () async {
      final state = await newState();
      final ok = await state.importConfig(
        'ftp://invalid.example/config.json',
        backupAddresses: ['$baseUrl/good-b.json'],
      );
      expect(ok, isTrue, reason: state.lastError?.logLine);
      expect(
        state.database!.listConfigs().single.origin,
        '$baseUrl/good-b.json',
      );
      expect(requestedPaths, ['/good-b.json']);
    });

    test('编辑：只改备用地址不拉网络、不碰内容与更新时间', () async {
      final state = await newState();
      final seededJson = configJsonFor(baseUrl, 'seed');
      final id = seedRecord(
        state,
        name: '旧名',
        origin: '$baseUrl/bad-origin.json',
        backupUrls: ['$baseUrl/good-old.json'],
        json: seededJson,
      );
      final before = state.database!.listConfigs().single;
      requestedPaths.clear();

      final ok = await state.editConfigRecord(
        id,
        name: '旧名',
        origin: '$baseUrl/bad-origin.json',
        backupUrls: ['$baseUrl/good-new.json'],
      );
      expect(ok, isTrue, reason: state.lastError?.logLine);
      expect(requestedPaths, isEmpty);
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, before.origin);
      expect(after.backupUrls, ['$baseUrl/good-new.json']);
      expect(after.json, before.json);
      expect(after.updatedAt, before.updatedAt);
    });

    test('编辑：不传 backupUrls 时只改名并保留既有备用地址', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '旧名',
        origin: '$baseUrl/bad-origin.json',
        backupUrls: ['$baseUrl/good-b.json', '$baseUrl/good-c.json'],
      );
      final ok = await state.editConfigRecord(
        id,
        name: '新名',
        origin: '$baseUrl/bad-origin.json',
      );
      expect(ok, isTrue);
      final after = state.database!.listConfigs().single;
      expect(after.name, '新名');
      expect(after.backupUrls, [
        '$baseUrl/good-b.json',
        '$baseUrl/good-c.json',
      ]);
    });

    test('编辑：改主地址失败时按备用地址回退并轮转地址列表', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '改址',
        origin: '$baseUrl/good-old.json',
      );
      requestedPaths.clear();
      final ok = await state.editConfigRecord(
        id,
        name: '改址',
        origin: '$baseUrl/bad-new.json',
        backupUrls: ['$baseUrl/bad-mid.json', '$baseUrl/good-c.json'],
      );
      expect(ok, isTrue, reason: state.lastError?.logLine);
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, '$baseUrl/good-c.json');
      expect(after.backupUrls, ['$baseUrl/bad-mid.json']);
      expect(
        ((after.json['sites'] as List).first as Map)['key'],
        'site-good-c',
      );
      expect(requestedPaths, [
        '/bad-new.json',
        '/bad-mid.json',
        '/good-c.json',
      ]);
    });

    test('编辑：新主地址与备用地址全失败时原记录完好', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '别动',
        origin: '$baseUrl/good-old.json',
        backupUrls: ['$baseUrl/good-keep.json'],
      );
      final before = state.database!.listConfigs().single;
      requestedPaths.clear();
      final ok = await state.editConfigRecord(
        id,
        name: '别动',
        origin: '$baseUrl/bad-new.json',
        backupUrls: ['$baseUrl/bad-keep.json'],
      );
      expect(ok, isFalse);
      expect(state.lastError, isNotNull);
      final after = state.database!.listConfigs().single;
      expect(after.origin, before.origin);
      expect(after.backupUrls, before.backupUrls);
      expect(after.json, before.json);
      expect(after.updatedAt, before.updatedAt);
    });

    test('手动刷新：主地址失败回退备用地址，保留稳定 sourceKey 并轮转备用', () async {
      final state = await newState();
      final oldSourceKey = LocalSourceKey.of('$baseUrl/bad-origin.json');
      final id = seedRecord(
        state,
        name: '要刷新',
        origin: '$baseUrl/bad-origin.json',
        backupUrls: ['$baseUrl/good-b.json', '$baseUrl/good-c.json'],
        sourceKey: oldSourceKey,
        makeActive: true,
      );
      final before = state.database!.listConfigs().single;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      requestedPaths.clear();

      final ok = await state.refreshConfigRecord(id);
      expect(ok, isTrue, reason: state.lastError?.logLine);
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, '$baseUrl/good-b.json');
      expect(after.backupUrls, ['$baseUrl/good-c.json']);
      expect(after.sourceKey, oldSourceKey);
      expect(
        ((after.json['sites'] as List).first as Map)['key'],
        'site-good-b',
      );
      expect(after.updatedAt.isAfter(before.updatedAt), isTrue);
      expect(requestedPaths, ['/bad-origin.json', '/good-b.json']);
    });

    for (final background in [false, true]) {
      test('已切到备用地址后再次刷新仍保留来源身份 background=$background', () async {
        final state = await newState();
        final stableKey = LocalSourceKey.of('$baseUrl/old-primary.json');
        final id = seedRecord(
          state,
          name: '已切换的配置',
          origin: '$baseUrl/good-b.json',
          sourceKey: stableKey,
        );
        if (background) {
          await state.refreshConfigsInBackground();
        } else {
          expect(await state.refreshConfigRecord(id), isTrue);
        }
        final after = state.database!.listConfigs().single;
        expect(after.id, id);
        expect(after.origin, '$baseUrl/good-b.json');
        expect(after.sourceKey, stableKey);
      });
    }
    test('手动刷新：全部候选失败时保持原记录并报最后一轮错误', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '坏源',
        origin: '$baseUrl/bad-0.json',
        backupUrls: ['$baseUrl/bad-1.json', '$baseUrl/bad-2.json'],
      );
      final before = state.database!.listConfigs().single;
      requestedPaths.clear();

      final ok = await state.refreshConfigRecord(id);
      expect(ok, isFalse);
      expect(state.lastError, isNotNull);
      expect(requestedPaths, ['/bad-0.json', '/bad-1.json', '/bad-2.json']);
      final after = state.database!.listConfigs().single;
      expect(after.origin, before.origin);
      expect(after.backupUrls, before.backupUrls);
      expect(after.json, before.json);
    });

    test('全部刷新：带备用地址的成功、全失败的回退汇总失败列表', () async {
      final state = await newState();
      final okId = seedRecord(
        state,
        name: '可救',
        origin: '$baseUrl/bad-a.json',
        backupUrls: ['$baseUrl/good-a.json'],
      );
      final badId = seedRecord(
        state,
        name: '没救',
        origin: '$baseUrl/bad-b.json',
        backupUrls: ['$baseUrl/bad-c.json'],
      );
      final failures = await state.refreshAllConfigs();
      expect(failures, hasLength(1));
      expect(failures.single, contains('没救'));
      final byId = {for (final r in state.database!.listConfigs()) r.id: r};
      expect(byId[okId]!.origin, '$baseUrl/good-a.json');
      expect(byId[okId]!.backupUrls, isEmpty);
      expect(byId[badId]!.origin, '$baseUrl/bad-b.json');
      expect(byId[badId]!.backupUrls, ['$baseUrl/bad-c.json']);
    });

    test('启动后台刷新：主地址失败回退备用并更新内容与当前配置', () async {
      final state = await newState();
      final oldSourceKey = LocalSourceKey.of('$baseUrl/bad-0.json');
      final id = seedRecord(
        state,
        name: '后台回退',
        origin: '$baseUrl/bad-0.json',
        backupUrls: ['$baseUrl/good-b.json', '$baseUrl/good-c.json'],
        sourceKey: oldSourceKey,
        makeActive: true,
      );
      expect(await state.activateConfigRecord(id), isTrue);
      final before = state.database!.listConfigs().single;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      requestedPaths.clear();

      await state.refreshConfigsInBackground();
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, '$baseUrl/good-b.json');
      expect(after.backupUrls, ['$baseUrl/good-c.json']);
      expect(after.sourceKey, oldSourceKey);
      expect(after.lastCheckError, isNull);
      expect(after.lastCheckedAt, isNotNull);
      expect(after.updatedAt.isAfter(before.updatedAt), isTrue);
      expect(requestedPaths, ['/bad-0.json', '/good-b.json']);
      expect(state.activeRecord!.origin, '$baseUrl/good-b.json');
      expect(state.config!.sites.single.key, 'site-good-b');
    });

    test('启动后台刷新：主地址 304 时不请求备用地址、不改更新时间', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '条件请求',
        origin: '$baseUrl/etag.json',
        backupUrls: ['$baseUrl/good-b.json'],
        json: configJsonFor(baseUrl, 'etag'),
      );
      state.database!.refreshConfigContent(
        id,
        json: configJsonFor(baseUrl, 'etag'),
        siteCount: 1,
        liveCount: 0,
        origin: '$baseUrl/etag.json',
        sourceKey: LocalSourceKey.of('$baseUrl/etag.json'),
        backupUrls: ['$baseUrl/good-b.json'],
        etag: '"v1"',
      );
      final before = state.database!.listConfigs().single;
      requestedPaths.clear();

      await state.refreshConfigsInBackground();
      expect(requestedPaths, ['/etag.json']);
      expect(seenIfNoneMatch['/etag.json'], ['"v1"']);
      final after = state.database!.listConfigs().single;
      expect(after.origin, '$baseUrl/etag.json');
      expect(after.backupUrls, ['$baseUrl/good-b.json']);
      expect(after.updatedAt, before.updatedAt);
      expect(after.lastCheckedAt, isNotNull);
      expect(after.lastCheckError, isNull);
    });

    test('启动后台刷新：回退备用成功但内容摘要一致时只换地址不推进更新时间', () async {
      final state = await newState();
      final sameJson = configJsonFor(baseUrl, 'same-content');
      final oldSourceKey = LocalSourceKey.of('$baseUrl/bad-0.json');
      final id = seedRecord(
        state,
        name: '同内容回退',
        origin: '$baseUrl/bad-0.json',
        backupUrls: ['$baseUrl/same-content.json'],
        sourceKey: oldSourceKey,
        makeActive: true,
        json: sameJson,
      );
      final before = state.database!.listConfigs().single;
      requestedPaths.clear();

      await state.refreshConfigsInBackground();
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, '$baseUrl/same-content.json');
      expect(after.backupUrls, isEmpty);
      expect(after.sourceKey, oldSourceKey);
      expect(after.contentHash, before.contentHash);
      expect(after.updatedAt, before.updatedAt);
      expect(after.lastCheckedAt, isNotNull);
      expect(after.lastCheckError, isNull);
      expect(requestedPaths, ['/bad-0.json', '/same-content.json']);
      expect(state.activeRecord!.origin, '$baseUrl/same-content.json');
    });

    test('启动后台刷新：全部候选失败时静默记录检查错误', () async {
      final state = await newState();
      final id = seedRecord(
        state,
        name: '静默失败',
        origin: '$baseUrl/bad-0.json',
        backupUrls: ['$baseUrl/bad-1.json'],
        makeActive: true,
      );
      final before = state.database!.listConfigs().single;
      requestedPaths.clear();

      await state.refreshConfigsInBackground();
      expect(state.lastError, isNull, reason: '后台刷新失败不占用全局错误位');
      expect(requestedPaths, ['/bad-0.json', '/bad-1.json']);
      final after = state.database!.listConfigs().single;
      expect(after.id, id);
      expect(after.origin, before.origin);
      expect(after.backupUrls, before.backupUrls);
      expect(after.json, before.json);
      expect(after.updatedAt, before.updatedAt);
      expect(after.lastCheckError, isNotNull);
      expect(after.lastCheckedAt, isNotNull);
    });
  });
}
