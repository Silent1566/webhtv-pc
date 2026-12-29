import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/storage.dart';

Site _site(String key, {String? name}) => Site(
  key: key,
  name: name ?? '站点 $key',
  type: 1,
  api: 'https://example.test/$key',
  header: HeaderMap({'Cookie': 'fixture-cookie', 'X-A': 'fixture-value'}),
);

int _seed(AppDatabase db) {
  final id = db.saveConfig(
    name: '测试配置',
    origin: 'https://example.test/config',
    json: const {'version': 1},
    siteCount: 1,
  );
  db.saveConfigSites(id, [_site('old')]);
  return id;
}

Iterable<Site> _interrupted() sync* {
  yield _site('partial');
  throw StateError('迭代中断');
}

void main() {
  test('saveConfigSites 迭代中断时保留原站点且可再次写入', () {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final id = _seed(db);

    expect(() => db.saveConfigSites(id, _interrupted()), throwsStateError);
    expect(db.configSites(id).single['site_key'], 'old');
    db.saveConfigSites(id, const []);
    expect(db.configSites(id), isEmpty);
  });

  test('saveConfigSites 替换旧站点，重键以后者为准，Header 只保存键名', () {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final id = _seed(db);

    db.saveConfigSites(id, [
      _site('a'),
      _site('b'),
      _site('a', name: '新名称'),
    ]);

    final rows = db.configSites(id);
    expect(rows.map((row) => row['site_key']), ['b', 'a']);
    expect(rows.last['name'], '新名称');
    expect(rows.last['header_key_names'], 'Cookie,X-A');
    expect(rows.last.values.join(), isNot(contains('fixture-')));
  });

  test('refreshConfigContent 站点迭代失败时配置内容和站点一起回滚', () {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final id = _seed(db);

    expect(
      () => db.refreshConfigContent(
        id,
        json: const {'version': 2},
        siteCount: 2,
        liveCount: 3,
        sites: _interrupted(),
      ),
      throwsA(
        isA<AppError>()
            .having((e) => e.kind, 'kind', AppErrorKind.storage)
            .having((e) => e.cause, 'cause', isA<StateError>()),
      ),
    );

    final record = db.activeConfig()!;
    expect(record.json, {'version': 1});
    expect(record.siteCount, 1);
    expect(record.liveCount, 0);
    expect(db.configSites(id).single['site_key'], 'old');
  });

  test('refreshConfigContent 不传 sites 保留原列表，传入时按整批替换', () {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final id = _seed(db);

    db.refreshConfigContent(
      id,
      json: const {'version': 2},
      siteCount: 1,
      liveCount: 0,
    );
    expect(db.activeConfig()!.json, {'version': 2});
    expect(db.configSites(id).single['site_key'], 'old');

    db.refreshConfigContent(
      id,
      json: const {'version': 3},
      siteCount: 2,
      liveCount: 1,
      sites: [_site('x'), _site('y')],
    );
    expect(db.activeConfig()!.json, {'version': 3});
    expect(db.configSites(id).map((row) => row['site_key']), ['x', 'y']);

    db.refreshConfigContent(
      id,
      json: const {'version': 4},
      siteCount: 0,
      liveCount: 1,
      sites: const [],
    );
    expect(db.configSites(id), isEmpty);
  });

  test('文件库替换 237 个站点只对外提交一次', () {
    final dir = Directory.systemTemp.createTempSync('config-sites-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/config.db';
    final db = AppDatabase.open(path).database!;
    addTearDown(db.dispose);
    final id = _seed(db);
    final sites = List.generate(237, (i) => _site('s$i'));

    // 单独计时，不把观测连接的查询开销算入写入耗时。
    final timer = Stopwatch()..start();
    db.saveConfigSites(id, sites);
    timer.stop();

    // 用独立只读连接在 DELETE 和每次 INSERT 后采样，避免漏掉中间提交。
    final reader = sqlite3.open(path, mode: OpenMode.readOnly);
    addTearDown(reader.close);
    int version() =>
        reader.select('PRAGMA data_version;').single.values.first as int;
    final before = version();
    final versions = <int>{};
    Iterable<Site> observed() sync* {
      versions.add(version());
      for (final site in sites) {
        yield site;
        versions.add(version());
      }
    }

    db.saveConfigSites(id, observed());
    final after = version();
    final changes = {before, ...versions, after}.length - 1;
    debugPrint(
      'saveConfigSites: ${sites.length} sites, ${timer.elapsedMicroseconds} us, '
      'visible commits: $changes',
    );
    expect(changes, 1);
    expect(versions, {before});
    expect(db.configSites(id), hasLength(237));
  });
}
