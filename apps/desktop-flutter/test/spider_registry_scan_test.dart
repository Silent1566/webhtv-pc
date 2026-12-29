import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/ipc_protocol.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/spider_registry.dart';

final class _GatedManifest extends Fake implements File {
  _GatedManifest(this.file, this.read);

  final File file;
  final Future<String> Function() read;

  @override
  String get path => file.path;

  @override
  Future<bool> exists() => file.exists();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) => read();
}

void main() {
  late Directory temp;
  late LogService log;
  late SpiderManifestRegistry registry;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('spider-registry-scan-');
    log = LogService();
    registry = SpiderManifestRegistry(root: temp.path, log: log);
  });
  tearDown(() {
    log.dispose();
    temp.deleteSync(recursive: true);
  });

  String manifest(String relative, String key) {
    final dir = Directory(p.join(temp.path, relative))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'spider.py')).writeAsStringSync('pass');
    final file = File(p.join(dir.path, 'manifest.json'));
    file.writeAsStringSync(
      jsonEncode(
        SpiderManifest(
          key: key,
          name: key,
          runtime: 'python',
          entry: 'spider.py',
          capabilities: const ['home', 'category', 'detail', 'search', 'play'],
        ).toJson(),
      ),
    );
    return file.path;
  }

  test('rescan preserves generated direct manifests', () async {
    final direct = manifest(
      p.join('direct', '1234567890abcdef'),
      'direct-source',
    );
    expect(await registry.register(direct), isNotNull);
    expect(registry.byKey('direct-source'), isNotNull);
    final first = await registry.scan();
    expect(first.map((spider) => spider.key), contains('direct-source'));
    expect(registry.byKey('direct-source')?.manifestPath, direct);
    expect((await registry.scan()).map((spider) => spider.key), [
      'direct-source',
    ]);
  });

  test('direct reads overlap but first discovery wins out of order', () async {
    const count = 17;
    for (var i = 0; i < count; i++) {
      manifest(p.join('direct', 'site-$i'), 'duplicate');
    }

    final discovered = <String>[];
    final finished = <int>[];
    final firstBatch = Completer<void>();
    final secondFinished = Completer<void>();
    var active = 0;
    var peak = 0;
    final zone = Zone.current;
    await IOOverrides.runZoned(
      registry.scan,
      createFile: (path) {
        final file = zone.run(() => File(path));
        if (p.basename(path) != 'manifest.json' ||
            p.basename(p.dirname(p.dirname(path))) != 'direct') {
          return file;
        }
        // 以本次扫描实际枚举顺序为准，不能假定文件系统按名称排序。
        final index = discovered.length;
        discovered.add(path);
        return _GatedManifest(file, () async {
          active++;
          if (active > peak) peak = active;
          if (active == 8 && !firstBatch.isCompleted) firstBatch.complete();
          try {
            // 超时只负责解除串行实现的阻塞，不用耗时判断并发。
            if (index < 8) {
              await firstBatch.future.timeout(
                const Duration(seconds: 2),
                onTimeout: () => firstBatch.complete(),
              );
            }
            if (index == 2) throw FileSystemException('read denied', path);
            final text = await file.readAsString();
            if (index == 0 && peak > 1) await secondFinished.future;
            if (index == 1) secondFinished.complete();
            finished.add(index);
            return text;
          } finally {
            active--;
          }
        });
      },
    );

    expect(peak, 8);
    expect(discovered, hasLength(count));
    expect(finished, hasLength(count - 1));
    expect(finished.indexOf(1), lessThan(finished.indexOf(0)));
    expect(registry.byKey('duplicate')?.manifestPath, discovered.first);
    expect(
      log.entries.where((entry) => entry.level == LogLevel.error).single.message,
      contains('读取 manifest 失败'),
    );
  });

  test('scan skips linked containers and manifest files', () async {
    final linkedManifest = manifest('linked', 'via-file');
    manifest(p.join('direct', 'nested'), 'via-direct');
    manifest('regular', 'regular');
    final zone = Zone.current;
    final spiders = await IOOverrides.runZoned(
      registry.scan,
      fseGetType: (path, followLinks) async {
        if (!followLinks &&
            (path == linkedManifest || path == p.join(temp.path, 'direct'))) {
          return FileSystemEntityType.link;
        }
        return zone.run(
          () => FileSystemEntity.type(path, followLinks: followLinks),
        );
      },
    );
    expect(spiders.map((spider) => spider.key), ['regular']);
  });

  test('accounts storage is not interpreted as a Spider manifest', () async {
    File(p.join(temp.path, 'accounts.json'))
        .writeAsStringSync('{"accounts":{}}');
    manifest('demo', 'demo');
    expect((await registry.scan()).map((spider) => spider.key), ['demo']);
    expect(
      log.entries.where((entry) => entry.level == LogLevel.error),
      isEmpty,
    );
  });

  test(
    'local and root manifests keep priority over generated direct files',
    () async {
      final rootFile = manifest('root-source', 'same-root');
      final localFile = manifest(p.join('local', 'custom'), 'same-local');
      manifest(p.join('direct', 'aaaaaaaaaaaaaaaa'), 'same-root');
      manifest(p.join('direct', 'bbbbbbbbbbbbbbbb'), 'same-local');
      await registry.scan();
      expect(registry.byKey('same-root')?.manifestPath, rootFile);
      expect(registry.byKey('same-local')?.manifestPath, localFile);
    },
  );

  test(
    'scanner never traverses resources below a direct site directory',
    () async {
      manifest(p.join('direct', '1234567890abcdef'), 'direct-source');
      manifest(
        p.join('direct', '1234567890abcdef', 'resources', 'nested'),
        'not-imported',
      );
      await registry.scan();
      expect(registry.byKey('direct-source'), isNotNull);
      expect(registry.byKey('not-imported'), isNull);
    },
  );

  /// 直连生成壳：运行时可被包装、目录里带 `loader.json`，因此要过口径准入。
  ///
  /// `generation` 为空表示口径字段缺失——这正是升级现场那 178 个目录的形状。
  String directShell(String dir, String key, {int? generation}) {
    final path = Directory(p.join(temp.path, 'direct', dir))
      ..createSync(recursive: true);
    File(p.join(path.path, 'loader.py')).writeAsStringSync('pass');
    File(p.join(path.path, 'loader.json')).writeAsStringSync('{}');
    File(p.join(path.path, 'spider.py')).writeAsStringSync('pass');
    final json = SpiderManifest(
      key: key,
      name: key,
      runtime: 'python-catvod',
      entry: 'spider.py',
      capabilities: const ['home', 'category', 'detail', 'search', 'play'],
    ).toJson();
    if (generation != null) json['shellGenerationVersion'] = generation;
    File(p.join(path.path, 'manifest.json')).writeAsStringSync(jsonEncode(json));
    return path.path;
  }

  test('legacy direct shells collapse into one summary line', () async {
    for (var i = 0; i < 3; i++) {
      directShell('abcd00000000000$i', 'legacy-$i');
    }

    await registry.scan();

    // 准入本身不变：三个旧口径壳都不许登记。
    expect(registry.spiders, isEmpty);
    // 每目录一行 WARNING 会把真正的错误埋掉，这台机器上是 178 行。
    expect(
      log.entries.where((entry) => entry.level == LogLevel.warning),
      isEmpty,
    );
    // 任何级别都只许有一行：落盘不按级别过滤，逐目录一行会原样进日志文件。
    final summary = log.entries
        .where((entry) => entry.message.contains('跳过'))
        .toList();
    expect(summary, hasLength(1));
    expect(summary.single.level, LogLevel.info);
    expect(summary.single.message, contains('3'));
  });

  test('a direct shell at the current generation registers without a summary',
      () async {
    directShell(
      'abcd00000000000a',
      'current-shell',
      generation: LocalSpider.directShellGenerationVersion,
    );

    await registry.scan();

    expect(registry.byKey('current-shell'), isNotNull);
    expect(
      log.entries.where((entry) => entry.message.contains('跳过')),
      isEmpty,
    );
  });
}
