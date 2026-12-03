import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  test('cached source context skips complete JSON projection before reuse', () async {
    final temp = await Directory.systemTemp.createTemp('source-context-cache-');
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(temp.path, 'config'),
        'data': p.join(temp.path, 'data'),
        'cache': p.join(temp.path, 'cache'),
        'state': p.join(temp.path, 'state'),
      },
    );
    final log = LogService();
    final state = AppState(
      paths: paths,
      log: log,
      httpClient: MockClient(
        (_) async => http.Response('{"class":[],"list":[]}', 200),
      ),
    );
    Database? raw;
    var viewInstalled = false;
    try {
      await state.bootstrap();
      final config = {
        'sites': [
          for (var i = 0; i < 209; i++)
            {
              'key': 'site-$i',
              'name': 'Site $i',
              'type': 1,
              'api': 'https://fixture.invalid/$i',
            },
        ],
        'unusedPayload': 'x' * 1000000,
      };
      state.database!.saveConfig(
        name: 'Other',
        origin: 'fixture.json',
        sourceKey: 'local|fixture.json',
        makeActive: false,
        json: config,
      );
      final context = state.playbackContextFor('local|fixture.json');
      expect(context, isNotNull);
      expect(context!.config.sites, hasLength(209));
      raw = sqlite3.open(paths.databasePath);
      final columns = raw
          .select('PRAGMA table_info(configs);')
          .map((r) => r['name'] as String)
          .toList();
      raw.execute('ALTER TABLE configs RENAME TO configs_entry_test;');
      final projection = columns
          .map(
            (c) => c == 'json'
                ? r"json_extract('not-json', '$.bad') AS json"
                : '"$c"',
          )
          .join(', ');
      raw.execute(
        'CREATE VIEW configs AS SELECT $projection FROM configs_entry_test;',
      );
      viewInstalled = true;
      expect(
        raw.select('SELECT id, updated_at, content_hash FROM configs'),
        hasLength(1),
      );
      expect(
        () => raw!.select('SELECT json FROM configs'),
        throwsA(isA<SqliteException>()),
        reason: 'sentinel catches a full payload read, not a content mutation',
      );
      final timer = Stopwatch()..start();
      for (var i = 0; i < 3; i++) {
        expect(
          state.playbackContextFor('local|fixture.json'),
          same(context),
          reason: 'warm context must validate lightweight fields without reading JSON',
        );
      }
      // ignore: avoid_print
      print(
        'SOURCE_CONTEXT_CACHE hitCount=3 elapsedUs=${timer.elapsedMicroseconds} payloadBytes=${jsonEncode(config).length}',
      );
    } finally {
      if (viewInstalled) {
        raw!.execute('DROP VIEW configs;');
        raw.execute('ALTER TABLE configs_entry_test RENAME TO configs;');
      }
      raw?.close();
      state.dispose();
      await state.pythonEnvironmentIdle;
      log.dispose();
      await temp.delete(recursive: true);
    }
  });
  test('source cache invalidates content, identity and deletion but keeps check-only updates', () async {
    final temp = await Directory.systemTemp.createTemp(
      'source-context-version-',
    );
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(temp.path, 'config'),
        'data': p.join(temp.path, 'data'),
        'cache': p.join(temp.path, 'cache'),
        'state': p.join(temp.path, 'state'),
      },
    );
    final log = LogService();
    final state = AppState(
      paths: paths,
      log: log,
      httpClient: MockClient(
        (_) async => http.Response('{"class":[],"list":[]}', 200),
      ),
    );
    Database? raw;
    try {
      await state.bootstrap();
      final db = state.database!;
      const key = 'local|fixture.json';
      Map<String, Object?> config(String url) => {
        'sites': [
          {'key': 'site', 'name': 'Fixture', 'type': 1, 'api': url},
        ],
      };
      final id = db.saveConfig(
        name: 'Original',
        origin: 'fixture.json',
        sourceKey: key,
        json: config('https://fixture.invalid/old'),
        makeActive: false,
      );
      final original = state.playbackContextFor(key)!;
      db.markConfigChecked(id, etag: 'changed-check', error: 'temporary');
      expect(state.playbackContextFor(key), same(original));
      raw = sqlite3.open(paths.databasePath);
      final timestamp = original.record.updatedAt.millisecondsSinceEpoch;
      db.refreshConfigContent(
        id,
        json: config('https://fixture.invalid/new'),
        siteCount: 1,
        liveCount: 0,
      );
      raw.execute('UPDATE configs SET updated_at=? WHERE id=?', [
        timestamp,
        id,
      ]);
      final changed = state.playbackContextFor(key)!;
      expect(
        changed,
        isNot(same(original)),
        reason: 'content hash catches same-millisecond update',
      );
      expect(changed.config.sites.single.api, 'https://fixture.invalid/new');
      db.updateConfigIdentity(id, name: 'Renamed');
      final renamed = state.playbackContextFor(key)!;
      expect(renamed.record.name, 'Renamed');
      expect(renamed, isNot(same(changed)));
      raw.execute('UPDATE configs SET bridge_transport=? WHERE id=?', [
        'adb',
        id,
      ]);
      final transportChanged = state.playbackContextFor(key)!;
      expect(transportChanged, isNot(same(renamed)));
      expect(transportChanged.record.bridgeTransport, 'adb');
      db.updateConfigIdentity(
        id,
        name: 'Moved',
        origin: 'new-fixture.json',
        sourceKey: 'local|new-fixture.json',
      );
      expect(state.playbackContextFor(key), isNull);
      final moved = state.playbackContextFor('local|new-fixture.json')!;
      expect(moved.record.origin, 'new-fixture.json');
      db.deleteConfig(id);
      expect(state.playbackContextFor('local|new-fixture.json'), isNull);
      expect(state.playbackContextFor(''), isNull);
      expect(state.playbackContextFor('bridge|missing|interface'), isNull);
    } finally {
      raw?.close();
      state.dispose();
      await state.pythonEnvironmentIdle;
      log.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('legacy local origin fallback retains cache without matching unrelated bridge source', () async {
    final temp = await Directory.systemTemp.createTemp(
      'source-context-legacy-',
    );
    final paths = AppPaths.resolve(
      overrides: {
        'config': p.join(temp.path, 'config'),
        'data': p.join(temp.path, 'data'),
        'cache': p.join(temp.path, 'cache'),
        'state': p.join(temp.path, 'state'),
      },
    );
    final log = LogService();
    final state = AppState(
      paths: paths,
      log: log,
      httpClient: MockClient(
        (_) async => http.Response('{"class":[],"list":[]}', 200),
      ),
    );
    try {
      await state.bootstrap();
      state.database!.saveConfig(
        name: 'Legacy',
        origin: 'legacy.json',
        makeActive: false,
        json: {
          'sites': [
            {
              'key': 'legacy',
              'name': 'Legacy',
              'type': 1,
              'api': 'https://fixture.invalid/legacy',
            },
          ],
        },
      );
      final first = state.playbackContextFor('local|legacy.json')!;
      expect(state.playbackContextFor('local|legacy.json'), same(first));
      expect(state.playbackContextFor('bridge|legacy.json|other'), isNull);
    } finally {
      state.dispose();
      await state.pythonEnvironmentIdle;
      log.dispose();
      await temp.delete(recursive: true);
    }
  });
}
