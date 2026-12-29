import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/core/imported_ad_rule_candidates.dart';
import 'package:webhtv_pc/services/last_config_store.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

import 'support/temp_dirs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late AppPaths paths;
  AppState? state;

  Map<String, dynamic> configJson(String adHost) => {
    'sites': [
      {
        'key': 'fixture',
        'name': 'Fixture',
        'type': 1,
        'api': 'https://fixture.invalid/api',
      },
    ],
    'ads': [adHost],
    'hlsRules': [
      {
        'name': 'inline',
        'hosts': ['media.example.com'],
        'regex': ['/inline-ad/'],
      },
    ],
    'rules': [
      {
        'name': 'playlist ads',
        'hosts': ['media.example.com'],
        'exclude': ['/advert/'],
        'regex': ['/main/'],
      },
    ],
  };

  Future<File> source(String name, Map<String, dynamic> json) async {
    final file = File('${temp.path}/$name.json');
    await file.writeAsString(jsonEncode(json));
    return file;
  }

  Future<AppState> start() async {
    final app = AppState(
      paths: paths,
      log: LogService(),
      httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
    );
    state = app;
    await app.bootstrap();
    return app;
  }

  int seed(
    AppDatabase database, {
    required String name,
    required File file,
    required String adHost,
    bool active = false,
  }) => database.saveConfig(
    name: name,
    origin: file.path,
    json: parseConfigRecord(configJson(adHost)).toJson(),
    contentType: 'application/json',
    siteCount: 1,
    liveCount: 0,
    makeActive: active,
  );

  List<String> candidateNames(AppState app) => app
      .importedAdRuleCandidates
      .entries
      .map((candidate) => candidate.sourceConfigName)
      .toList();

  void expectPendingOnly(AppState app) {
    expect(app.importedAdRuleCandidates.entries, isNotEmpty);
    expect(
      app.importedAdRuleCandidates.entries.every(
        (entry) => entry.status == 'pending',
      ),
      isTrue,
    );
    expect(app.adRuleLibrary.entries, isEmpty);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('candidate-state-');
    paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/state',
      },
    );
  });

  tearDown(() async {
    state?.dispose();
    state = null;
    await deleteTempDirBestEffort(temp);
  });

  test(
    'import collects candidates without changing runtime rules or switch',
    () async {
      final app = await start();
      expect(await app.setAdBlockEnabled(false), isTrue);
      final json = configJson('ads.import.example');
      expect(
        await app.importConfig(jsonEncode(json), displayName: 'Imported'),
        isTrue,
      );
      expectPendingOnly(app);
      expect(candidateNames(app), contains('Imported'));
      expect(app.adBlockEnabled, isFalse);
      expect(app.config!.ads, ['ads.import.example']);
      expect(app.config!.hlsRules, isNotEmpty);
      expect(app.config!.rules, json['rules']);
      final count = app.importedAdRuleCandidates.entries.length;
      expect(
        await app.importConfig(jsonEncode(json), displayName: 'Imported again'),
        isTrue,
      );
      expect(app.importedAdRuleCandidates.entries, hasLength(count));
      expect(app.adRuleLibrary.entries, isEmpty);
    },
  );

  test('rejected local repository entry adds no candidates', () async {
    final app = await start();
    final selected = await source(
      'selected',
      configJson('ads.selected.example'),
    );
    final repository = await source('repository', {
      'urls': [
        {'name': 'Selected', 'url': selected.path},
      ],
    });
    expect(await app.importConfig(repository.path), isFalse);
    expect(app.importedAdRuleCandidates.entries, isEmpty);
  });

  test('failed import does not collect embedded ads', () async {
    final app = await start();
    expect(
      await app.importConfig(
        jsonEncode({...configJson('ads.failed.example'), 'msg': 'rejected'}),
      ),
      isFalse,
    );
    expect(app.importedAdRuleCandidates.entries, isEmpty);
  });

  test('后台刷新没有规则候选时不创建空候选文件', () async {
    final app = await start();
    final json = configJson('')..remove('rules');
    final file = await source('empty-ads', json);
    seed(app.database!, name: 'Plain', file: file, adHost: 'ads.old.example');
    final candidates = File(
      '${paths.dataDir}/$importedAdRuleCandidatesFileName',
    );
    expect(candidates.existsSync(), isFalse);
    await app.refreshConfigsInBackground();
    expect(app.importedAdRuleCandidates.entries, isEmpty);
    expect(candidates.existsSync(), isFalse);
  });

  test('activation collects saved configuration candidates', () async {
    final app = await start();
    final file = await source(
      'activation',
      configJson('ads.activation.example'),
    );
    final id = seed(
      app.database!,
      name: 'Activated',
      file: file,
      adHost: 'ads.activation.example',
    );
    expect(app.importedAdRuleCandidates.entries, isEmpty);
    expect(await app.activateConfigRecord(id), isTrue);
    expect(candidateNames(app), contains('Activated'));
    expectPendingOnly(app);
  });

  for (final remembered in [false, true]) {
    test(
      'startup restores ${remembered ? 'remembered' : 'active'} configuration candidates',
      () async {
        await paths.ensureDirectories();
        final database = AppDatabase.open(paths.databasePath).database!;
        final file = await source('startup', configJson('ads.startup.example'));
        final id = seed(
          database,
          name: 'Restored',
          file: file,
          adHost: 'ads.startup.example',
          active: !remembered,
        );
        database.dispose();
        if (remembered) {
          final last = LastConfigStore(
            dataDir: paths.dataDir,
            log: LogService(),
          );
          last.remember(sourceKey: 'local|${file.path}', recordId: id);
        }
        final app = await start();
        expect(candidateNames(app), contains('Restored'));
        expectPendingOnly(app);
      },
    );
  }

  for (final active in [false, true]) {
    test(
      'manual refresh collects ${active ? 'active' : 'inactive'} configuration',
      () async {
        final app = await start();
        final file = await source(
          'refresh',
          configJson('ads.refreshed.example'),
        );
        final id = seed(
          app.database!,
          name: 'Refreshed',
          file: file,
          adHost: 'ads.old.example',
          active: active,
        );
        if (active) expect(await app.activateConfigRecord(id), isTrue);
        expect(await app.refreshConfigRecord(id), isTrue);
        expect(candidateNames(app), contains('Refreshed'));
        expectPendingOnly(app);
        expect(
          app.importedAdRuleCandidates.entries.any(
            (entry) => entry.hosts.contains('ads.refreshed.example'),
          ),
          isTrue,
        );
      },
    );

    for (final unchanged in [false, true]) {
      test(
        'background refresh collects ${active ? 'active' : 'inactive'} ${unchanged ? 'unchanged' : 'changed'} configuration',
        () async {
          final app = await start();
          final file = await source(
            'background',
            configJson('ads.background.example'),
          );
          final id = seed(
            app.database!,
            name: 'Background',
            file: file,
            adHost: unchanged ? 'ads.background.example' : 'ads.old.example',
            active: active,
          );
          if (active) expect(await app.activateConfigRecord(id), isTrue);
          await app.refreshConfigsInBackground();
          expect(
            app.importedAdRuleCandidates.entries.any(
              (candidate) => candidate.hosts.contains('ads.background.example'),
            ),
            isTrue,
          );
          expect(candidateNames(app), contains('Background'));
          expectPendingOnly(app);
        },
      );
    }

    test(
      'failed ${active ? 'active' : 'inactive'} refresh adds no candidates',
      () async {
        final app = await start();
        final file = await source('invalid', {
          ...configJson('ads.failed.example'),
          'msg': 'rejected',
        });
        final id = seed(
          app.database!,
          name: 'Failed',
          file: file,
          adHost: 'ads.old.example',
          active: active,
        );
        if (active) expect(await app.activateConfigRecord(id), isTrue);
        final before = app.importedAdRuleCandidates.entries
            .map((candidate) => candidate.id)
            .toList();
        expect(await app.refreshConfigRecord(id), isFalse);
        await app.refreshConfigsInBackground();
        expect(
          app.importedAdRuleCandidates.entries
              .map((candidate) => candidate.id)
              .toList(),
          before,
        );
      },
    );
  }

  test(
    'editing an origin collects the accepted replacement configuration',
    () async {
      final app = await start();
      final oldFile = await source('old', configJson('ads.old.example'));
      final newFile = await source('new', configJson('ads.edited.example'));
      final id = seed(
        app.database!,
        name: 'Old',
        file: oldFile,
        adHost: 'ads.old.example',
      );
      expect(
        await app.editConfigRecord(id, name: 'Edited', origin: newFile.path),
        isTrue,
      );
      expect(candidateNames(app), contains('Edited'));
      expectPendingOnly(app);
    },
  );

  test('bridge save collects without activating or importing', () async {
    final app = await start();
    final id = await app.saveBridgeConfig(
      name: 'Bridge',
      origin: 'https://bridge.example/api?token=private',
      config: parseConfigRecord(configJson('ads.bridge.example')),
      diagnostics: const [],
      deviceUuid: 'device',
      interfaceKey: 'interface',
    );
    expect(id, isNotNull);
    expect(app.config, isNull);
    expect(candidateNames(app), contains('Bridge'));
    expectPendingOnly(app);
    expect(
      File('${paths.dataDir}/$importedAdRuleCandidatesFileName')
          .readAsStringSync(),
      isNot(contains('private')),
    );
  });

  test('deleting active configuration preserves candidates without selecting another', () async {
    final app = await start();
    final old = await source('delete', configJson('ads.delete.example'));
    final fallback = await source(
      'fallback',
      configJson('ads.fallback.example'),
    );
    final id = seed(
      app.database!,
      name: 'Delete',
      file: old,
      adHost: 'ads.delete.example',
      active: true,
    );
    seed(
      app.database!,
      name: 'Fallback',
      file: fallback,
      adHost: 'ads.fallback.example',
    );
    expect(await app.activateConfigRecord(id), isTrue);
    await app.deleteConfigRecord(id);
    expect(app.config, isNull);
    expect(candidateNames(app), contains('Delete'));
    expect(candidateNames(app), isNot(contains('Fallback')));
    expectPendingOnly(app);
  });

  test(
    'malformed candidate store does not block configuration restore',
    () async {
      await paths.ensureDirectories();
      await File('${paths.dataDir}/$importedAdRuleCandidatesFileName')
          .writeAsString('{broken');
      final file = await source(
        'malformed',
        configJson('ads.restored.example'),
      );
      final database = AppDatabase.open(paths.databasePath).database!;
      seed(
        database,
        name: 'Survived',
        file: file,
        adHost: 'ads.restored.example',
        active: true,
      );
      database.dispose();
      final app = await start();
      expect(app.config, isNotNull);
      expect(app.config!.ads, ['ads.restored.example']);
      expect(app.importedAdRuleCandidates.loadError, isNotNull);
      expect(app.adRuleLibrary.entries, isEmpty);
      expect(
        File('${paths.dataDir}/$importedAdRuleCandidatesFileName')
            .readAsStringSync(),
        '{broken',
      );
    },
  );

  test(
    'candidate status persists across restart and repeated collection',
    () async {
      final app = await start();
      expect(
        await app.importConfig(jsonEncode(configJson('ads.persist.example'))),
        isTrue,
      );
      final ids = app.importedAdRuleCandidates.entries
          .map((candidate) => candidate.id)
          .toList();
      expect(app.importedAdRuleCandidates.ignoreCandidates(ids), ids.length);
      app.dispose();
      state = null;
      final reopened = await start();
      expect(reopened.importedAdRuleCandidates.entries, hasLength(ids.length));
      expect(reopened.importedAdRuleCandidates.pending, isEmpty);
      expect(
        reopened.importedAdRuleCandidates.entries.every(
          (candidate) => candidate.status == 'ignored',
        ),
        isTrue,
      );
      expect(reopened.adRuleLibrary.entries, isEmpty);
    },
  );

  test(
    'backup restore replaces candidate disk state and reloads the store',
    () async {
      final app = await start();
      expect(
        await app.importConfig(jsonEncode(configJson('ads.backup.example'))),
        isTrue,
      );
      final originalStore = app.importedAdRuleCandidates;
      final backup = await app.createBackup(
        outputPath: '${temp.path}/backup.zip',
      );
      expect(backup.ok, isTrue);
      final diskStore = ImportedAdRuleCandidateStore(
        path: '${paths.dataDir}/$importedAdRuleCandidatesFileName',
      );
      final ids = diskStore.entries.map((candidate) => candidate.id).toList();
      expect(diskStore.ignoreCandidates(ids), ids.length);
      expect(originalStore.pending, isNotEmpty);
      expect(await app.restoreBackup(backup.path), isNull);
      expect(identical(originalStore, app.importedAdRuleCandidates), isFalse);
      expect(app.importedAdRuleCandidates.entries, hasLength(ids.length));
      expect(app.importedAdRuleCandidates.pending, hasLength(ids.length));
      expect(app.adRuleLibrary.entries, isEmpty);
    },
  );

  test('backup restores imported candidate and its matching library entry together', () async {
    final app = await start();
    expect(
      await app.importConfig(jsonEncode(configJson('ads.association.example'))),
      isTrue,
    );
    final candidate = app.importedAdRuleCandidates.entries.first;
    expect(
      app.importedAdRuleCandidates.importCandidates([
        candidate.id,
      ], library: app.adRuleLibrary),
      1,
    );
    final entryId = app.adRuleLibrary.entries.single.id;
    final backup = await app.createBackup(
      outputPath: '${temp.path}/association.zip',
    );
    expect(backup.ok, isTrue);
    expect(app.adRuleLibrary.remove(entryId), isTrue);
    expect(await app.restoreBackup(backup.path), isNull);
    expect(app.adRuleLibrary.entries.single.id, entryId);
    final restored = app.importedAdRuleCandidates.entries.firstWhere(
      (item) => item.id == candidate.id,
    );
    expect(restored.status, 'imported');
    expect(restored.libraryRuleId, entryId);
  });

  test(
    'candidate persistence failure does not block a successful import',
    () async {
      final app = await start();
      await Directory('${paths.dataDir}/$importedAdRuleCandidatesFileName')
          .create();
      expect(
        await app.importConfig(
          jsonEncode(configJson('ads.storage-failure.example')),
        ),
        isTrue,
      );
      expect(app.config!.ads, ['ads.storage-failure.example']);
      expect(app.adRuleLibrary.entries, isEmpty);
    },
  );

  test(
    'refresh does not overwrite imported user edits or enable rules',
    () async {
      final app = await start();
      final file = await source('user-edits', configJson('ads.user.example'));
      expect(await app.importConfig(file.path), isTrue);
      final candidate = app.importedAdRuleCandidates.entries.first;
      final report = app.importedAdRuleCandidates.importCandidates([
        candidate.id,
      ], library: app.adRuleLibrary);
      expect(report, 1);
      final entry = app.adRuleLibrary.entries.single;
      expect(entry.enabled, isFalse);
      expect(
        app.adRuleLibrary.update(
          entry.copyWith(name: 'User edit', enabled: false),
        ),
        isTrue,
      );
      final id = app.configs.single.id;
      expect(await app.refreshConfigRecord(id), isTrue);
      await app.refreshConfigsInBackground();
      expect(app.adRuleLibrary.entries.single.name, 'User edit');
      expect(app.adRuleLibrary.entries.single.enabled, isFalse);
      expect(
        app.importedAdRuleCandidates.entries
            .firstWhere((item) => item.id == candidate.id)
            .status,
        'imported',
      );
    },
  );

  test('restoring older backup without candidates preserves local candidate states', () async {
    final app = await start();
    final backup = await app.createBackup(
      outputPath: '${temp.path}/old-backup.zip',
    );
    expect(backup.ok, isTrue);
    expect(
      await app.importConfig(jsonEncode(configJson('ads.local.example'))),
      isTrue,
    );
    final ids = app.importedAdRuleCandidates.entries
        .map((candidate) => candidate.id)
        .toList();
    expect(app.importedAdRuleCandidates.ignoreCandidates(ids), ids.length);
    expect(await app.restoreBackup(backup.path), isNull);
    expect(app.importedAdRuleCandidates.entries, hasLength(ids.length));
    expect(app.importedAdRuleCandidates.pending, isEmpty);
  });

  for (final response in ['304', 'unchanged', 'repository', 'invalid']) {
    for (final swap in ['reset', 'restore']) {
      test('stale $response after $swap has no side effects', () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          final received = Completer<HttpRequest>();
          var requests = 0;
          final origin = 'http://127.0.0.1:${server.port}/config.json';
          final config = configJson('ads.stale.example');
          server.listen((request) async {
            requests++;
            if (received.isCompleted) {
              request.response.write(jsonEncode(config));
              await request.response.close();
              return;
            }
            if (response == 'repository' &&
                request.uri.path == '/config.json') {
              request.response.write(
                jsonEncode({
                  'urls': [
                    {
                      'name': 'Child',
                      'url': 'http://127.0.0.1:${server.port}/child.json',
                    },
                  ],
                }),
              );
              await request.response.close();
            } else {
              received.complete(request);
            }
          });
          final app = await start();
          final backup = swap == 'restore'
              ? await app.createBackup(outputPath: '${temp.path}/empty.zip')
              : null;
          final staleId = app.database!.saveConfig(
            name: 'Stale',
            origin: origin,
            json: parseConfigRecord(config).toJson(),
            siteCount: 1,
            liveCount: 0,
            makeActive: false,
          );
          app.database!.markConfigChecked(staleId, etag: '"stale"');
          app.database!.saveConfig(
            name: 'Queued',
            origin: '$origin?queued',
            json: parseConfigRecord(config).toJson(),
            siteCount: 1,
            liveCount: 0,
            makeActive: false,
          );
          final refresh = app.refreshConfigsInBackground();
          final request = await received.future.timeout(
            const Duration(seconds: 5),
          );
          if (swap == 'reset') {
            expect(await app.resetAllData(), isNull);
          } else {
            expect(backup!.ok, isTrue);
            expect(await app.restoreBackup(backup.path), isNull);
          }
          final logsBefore = app.log.entries.length;
          final requestsBefore = requests;
          var notifications = 0;
          app.addListener(() => notifications++);
          if (response == '304') {
            request.response.statusCode = HttpStatus.notModified;
          } else if (response == 'invalid') {
            request.response.write('{broken');
          } else {
            request.response.write(jsonEncode(config));
          }
          await request.response.close();
          await refresh.timeout(const Duration(seconds: 5));
          expect(app.importedAdRuleCandidates.entries, isEmpty);
          expect(
            File('${paths.dataDir}/$importedAdRuleCandidatesFileName')
                .existsSync(),
            isFalse,
          );
          expect(app.database!.listConfigs(), isEmpty);
          expect(app.savedConfigs, isEmpty);
          expect(app.log.entries.skip(logsBefore), isEmpty);
          expect(notifications, 0);
          expect(requests, requestsBefore);
        }, _LoopbackHttpOverrides());
      });
    }
  }

  test('reset clears candidate memory and file', () async {
    final app = await start();
    expect(
      await app.importConfig(jsonEncode(configJson('ads.reset.example'))),
      isTrue,
    );
    expectPendingOnly(app);
    expect(await app.resetAllData(), isNull);
    expect(app.importedAdRuleCandidates.entries, isEmpty);
    expect(
      File('${paths.dataDir}/$importedAdRuleCandidatesFileName').existsSync(),
      isFalse,
    );
  });
}

class _LoopbackHttpOverrides extends HttpOverrides {}
