/// 启动迁移：把存量 csp/*/manifest.json 里 jvm 站源的授权补齐（ADR-0003）。
///
/// 这一层必须真读真写临时目录：纯函数测过之后，仍要证明「目录扫描 + 落盘」这条
/// 链路能把文件改对——上一版把它挂在后台探测里，探测没跑就等于没迁移（实测）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/services/jar_intake.dart';
import 'package:webhtv_pc/services/log_service.dart';

void main() {
  late Directory temp;
  late String root;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('jar-proxy-migrate');
    root = p.join(temp.path, 'spiders');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  String writeManifest(String site, Map<String, Object?> manifest) {
    final dir = Directory(p.join(root, 'csp', site))..createSync(recursive: true);
    final file = File(p.join(dir.path, 'manifest.json'));
    file.writeAsStringSync(jsonEncode(manifest));
    return file.path;
  }

  Map<String, Object?> manifest(String runtime, bool localProxy) => {
    'key': 'k',
    'runtime': runtime,
    'capabilities': ['home', 'play'],
    'permissions': {'network': true, 'localProxy': localProxy},
  };

  test('jvm 站源的 manifest 被就地补上授权，非 jvm 原样不动', () {
    final jvm = writeManifest('a', manifest('jvm', false));
    final py = writeManifest('b', manifest('python-catvod', false));
    final before = File(py).readAsStringSync();

    expect(JarIntake.ensureJvmLocalProxy(root: root), 1);

    final migrated = jsonDecode(File(jvm).readAsStringSync()) as Map;
    expect((migrated['permissions'] as Map)['localProxy'], isTrue);
    expect(migrated['capabilities'], contains('proxy'));
    expect(File(py).readAsStringSync(), before, reason: '非 jvm 站源一个字都不许改');
  });

  test('再跑一次不重复改写（幂等）', () {
    writeManifest('a', manifest('jvm', false));
    expect(JarIntake.ensureJvmLocalProxy(root: root), 1);
    expect(JarIntake.ensureJvmLocalProxy(root: root), 0);
  });

  test('坏 manifest 不阻断其它站点迁移', () {
    final broken = Directory(p.join(root, 'csp', 'broken'))..createSync(recursive: true);
    File(p.join(broken.path, 'manifest.json')).writeAsStringSync('{not json');
    final jvm = writeManifest('a', manifest('jvm', false));
    expect(JarIntake.ensureJvmLocalProxy(root: root), 1);
    expect(
      ((jsonDecode(File(jvm).readAsStringSync()) as Map)['permissions'] as Map)['localProxy'],
      isTrue,
    );
  });

  test('启动迁移不在调用 isolate 遍历数百个站点', () async {
    final current = manifest('jvm', true)..['capabilities'] = ['proxy'];
    for (var i = 0; i < 200; i++) {
      writeManifest('site-$i', current);
    }
    writeManifest('legacy', manifest('jvm', false));

    // 只计调用方的目录和文件构造，仍使用真实磁盘，不依赖耗时阈值。
    final parent = Zone.current;
    var dirs = 0;
    var files = 0;
    final pending = IOOverrides.runZoned(
      () => JarIntake.ensureJvmLocalProxyAsync(root: root),
      createDirectory: (path) {
        if (p.basename(path) == 'csp') dirs++;
        return parent.run(() => Directory(path));
      },
      createFile: (path) {
        if (p.basename(path) == 'manifest.json') files++;
        return parent.run(() => File(path));
      },
    );
    final atReturn = (dirs, files);
    expect(await pending, 1);
    expect(atReturn, (0, 0), reason: '返回 Future 前不得同步读取站点清单');
    expect((dirs, files), (0, 0), reason: '也不能把同步遍历推迟到下一帧');
  });

  test('异步迁移隔离坏文件，按实际变更通知、记日志并重新检查旧目录', () async {
    final log = LogService();
    addTearDown(log.dispose);
    final revision = JarIntake.siteFilesRevision;
    final broken = File(writeManifest('broken', {}))..writeAsStringSync('{');
    final py = File(writeManifest('py', manifest('python-catvod', false)));
    final before = py.readAsStringSync();
    final jvm = File(writeManifest('a', manifest('jvm', false)));
    writeManifest('b', manifest('jvm', true));

    expect(await JarIntake.ensureJvmLocalProxyAsync(root: root, log: log), 2);
    expect(JarIntake.siteFilesRevision, revision + 1);
    expect(log.entries.map((e) => (e.scope, e.level)), [
      ('spider', LogLevel.warning),
      ('spider', LogLevel.info),
    ]);
    expect(log.entries.first.message, contains('broken'));
    expect(log.entries.last.message, contains('2 个 jvm 站源'));
    expect(broken.readAsStringSync(), '{');
    expect(py.readAsStringSync(), before);
    final upgraded = jsonDecode(jvm.readAsStringSync()) as Map;
    expect(upgraded['permissions'], {'network': true, 'localProxy': true});
    expect(upgraded['capabilities'], ['home', 'play', 'proxy']);

    broken.deleteSync();
    expect(await JarIntake.ensureJvmLocalProxyAsync(root: root, log: log), 0);
    expect(JarIntake.siteFilesRevision, revision + 1);
    expect(log.entries, hasLength(2));

    writeManifest('a', manifest('jvm', false));
    expect(await JarIntake.ensureJvmLocalProxyAsync(root: root), 1);
    expect(JarIntake.siteFilesRevision, revision + 2);
  });
}
