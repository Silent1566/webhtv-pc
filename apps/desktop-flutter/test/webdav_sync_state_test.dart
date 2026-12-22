import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/backup_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';

import 'support/webdav_state_fixture.dart';

void main() {
  test(
    'v3 bare collection path stays in that directory across restart',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      const base = 'https://cloud.example/dav/series';
      expect(
        await f.state.saveConfiguration(
          endpointUrl: base,
          anonymous: true,
          protocolMode: WebDavProtocolMode.v3Plain,
        ),
        isTrue,
      );
      final saved = f.state.configuration;
      final restored = WebDavSyncConfiguration.fromJson(saved.toJson());
      for (final config in [saved, restored]) {
        expect(config.endpointUrl, '$base/');
      }
    },
  );

  test('v3 mode persists separately and encrypted passphrase stays in secure storage', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    final saved = await f.state.saveConfiguration(
      endpointUrl: f.endpoint,
      anonymous: true,
      protocolMode: WebDavProtocolMode.v3Encrypted,
      encryptionPassphrase: 'raw passphrase',
    );
    expect(saved, isTrue);
    expect(f.state.configuration.protocolMode, WebDavProtocolMode.v3Encrypted);
    expect(f.state.currentJournalFile.path, contains('v3Encrypted'));
    final savedCredential = f.credentials.values[f.state.currentScope];
    expect(savedCredential?.encryptionPassphrase, 'raw passphrase');
    expect(savedCredential?.password, isEmpty);
    final settings = File(f.state.settingsPath).readAsStringSync();
    expect(settings, isNot(contains('raw passphrase')));
    expect(settings, isNot(contains('encryptionPassphrase')));
  });

  test('v2 journal path and default configuration remain unchanged', () {
    const configuration = WebDavSyncConfiguration();
    expect(configuration.protocolMode, WebDavProtocolMode.v2Plain);
    expect(
      configuration.toJson()['protocolMode'],
      WebDavProtocolMode.v2Plain.name,
    );
    expect(
      WebDavSyncConfiguration.fromJson({
        'endpointUrl': 'https://example.test/dav/',
      }).protocolMode,
      WebDavProtocolMode.v2Plain,
    );
  });

  test(
    'switching to Android v3 removes the selected PC-only preferences scope',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      expect(
        await f.state.saveConfiguration(
          endpointUrl: f.endpoint,
          anonymous: true,
          selection: const WebDavSyncSelection(
            history: false,
            favorites: false,
            subscriptions: false,
            preferences: true,
          ),
        ),
        isTrue,
      );
      expect(f.state.configuration.selection.preferences, isTrue);
      expect(
        await f.state.saveConfiguration(
          endpointUrl: f.endpoint,
          anonymous: true,
          protocolMode: WebDavProtocolMode.v3Plain,
        ),
        isTrue,
      );
      expect(f.state.configuration.selection.preferences, isFalse);
      expect(f.state.hasSelectedData, isFalse);
    },
  );

  test('revoking HTTP blocks requests even if saving settings fails', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    final endpoint = f.endpoint.replaceFirst('https:', 'http:');
    expect(
      await f.state.saveConfiguration(
        endpointUrl: endpoint,
        anonymous: true,
        allowInsecureHttp: true,
      ),
      true,
    );
    final block = Directory('${f.state.settingsPath}.webdav.tmp')..createSync();
    expect(
      await f.state.saveConfiguration(
        endpointUrl: endpoint,
        anonymous: true,
        allowInsecureHttp: false,
      ),
      false,
    );
    expect(f.state.canSync, false);
    await f.state.syncNow();
    expect(f.requests, 0);
    block.deleteSync();
  });

  test(
    'HTTP consent defaults off and survives restart only for saved identity',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      final endpoint = f.endpoint.replaceFirst('https:', 'http:');
      expect(
        const WebDavSyncConfiguration().toJson()['allowInsecureHttp'],
        false,
      );
      expect(
        await f.state.saveConfiguration(endpointUrl: endpoint, anonymous: true),
        false,
      );
      expect(f.state.lastError, contains('HTTPS_WEBDAV_URL_REQUIRED'));
      final dynamic state = f.state;
      expect(
        await state.saveConfiguration(
          endpointUrl: endpoint,
          anonymous: true,
          allowInsecureHttp: true,
        ),
        true,
      );
      await f.state.load(force: true);
      expect(f.state.configuration.toJson()['allowInsecureHttp'], true);
      expect(f.state.canSync, true);
      expect(
        await f.state.saveConfiguration(
          endpointUrl: endpoint,
          anonymous: true,
          selection: const WebDavSyncSelection(history: false),
        ),
        true,
      );
      expect(f.state.configuration.toJson()['allowInsecureHttp'], true);
      expect(
        await f.state.saveConfiguration(
          endpointUrl: 'https://new.example/dav/',
          anonymous: true,
        ),
        true,
      );
      expect(f.state.configuration.toJson()['allowInsecureHttp'], false);
      expect(
        await f.state.saveConfiguration(endpointUrl: endpoint, anonymous: true),
        false,
      );
    },
  );

  test(
    'HTTP revocation saves disabled endpoint and stops automatic requests',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      final endpoint = f.endpoint.replaceFirst('https:', 'http:');
      final state = WebDavSyncState(
        settingsPath: f.state.settingsPath,
        journalFile: f.state.journalFile,
        database: () => f.database,
        credentialStore: f.credentials,
      );
      addTearDown(state.dispose);
      final dynamic configurable = state;
      expect(
        await configurable.saveConfiguration(
          endpointUrl: endpoint,
          anonymous: true,
          allowInsecureHttp: true,
        ),
        true,
      );
      await state.syncNow();
      expect(state.lastError, null);
      expect(f.requests, 1);
      await state.setAutoEnabled(true);
      expect(
        await configurable.saveConfiguration(
          endpointUrl: endpoint,
          anonymous: true,
          allowInsecureHttp: false,
        ),
        true,
      );
      expect(state.configuration.autoEnabled, false);
      expect(state.canSync, false);
      state.setForeground(true);
      await state.syncNow();
      expect(f.requests, 1);
      expect(state.lastError, contains('HTTPS_WEBDAV_URL_REQUIRED'));
      await state.load(force: true);
      expect(state.canSync, false);
      expect(state.configuration.toJson()['allowInsecureHttp'], false);
    },
  );

  test('legacy HTTP and non-bool consent never silently authorize', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    for (final consent in [null, false, 'true', 1]) {
      File(f.state.settingsPath).writeAsStringSync(
        jsonEncode({
          'webdav': {
            'endpointUrl': f.endpoint.replaceFirst('https:', 'http:'),
            'anonymous': true,
            'autoEnabled': true,
            'allowInsecureHttp': ?consent,
          },
        }),
      );
      await f.state.load(force: true);
      expect(f.state.canSync, false);
      expect(f.state.configuration.autoEnabled, false);
      await f.state.syncNow();
      expect(f.requests, 0);
    }
  });

  test(
    'changing HTTP account requires fresh consent and never borrows password',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      final endpoint = f.endpoint.replaceFirst('https:', 'http:');
      final dynamic state = f.state;
      expect(
        await state.saveConfiguration(
          endpointUrl: endpoint,
          username: 'alice',
          password: 'secret',
          allowInsecureHttp: true,
        ),
        true,
      );
      expect(
        await f.state.saveConfiguration(
          endpointUrl: endpoint,
          username: 'bob',
          password: 'new-secret',
        ),
        false,
      );
      expect(
        await state.saveConfiguration(
          endpointUrl: endpoint,
          username: 'bob',
          allowInsecureHttp: true,
        ),
        false,
      );
      expect(
        await state.saveConfiguration(
          endpointUrl: endpoint,
          username: 'bob',
          password: 'new-secret',
          allowInsecureHttp: true,
        ),
        true,
      );
      expect(
        f.credentials.values[f.state.currentScope]!.password,
        'new-secret',
      );
    },
  );

  test('unknown errors expose safe stable diagnostics not raw text', () {
    final unknown = WebDavSyncState.safeError(
      StateError(
        'sentinel-password https://sentinel-host/private/path?token=sentinel',
      ),
    );
    expect(unknown, contains('UNEXPECTED_ERROR'));
    expect(unknown, contains('StateError'));
    expect(unknown, isNot(contains('sentinel')));
    expect(unknown, isNot(contains('检查网络')));
    expect(
      WebDavSyncState.safeError(const WebDavSyncException('HTTP_405')),
      contains('HTTP_405'),
    );
    expect(
      WebDavSyncState.safeError(
        const HandshakeException('RECORD_LAYER_FAILURE sentinel-secret'),
      ),
      contains('TLS'),
    );
  });

  test('清除失败跨重启保留重试入口，设置写入失败也不得自动复用旧凭据', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    await f.state.setAutoEnabled(true);
    final oldSettings = File(f.state.settingsPath).readAsStringSync();
    final blockedTemporary = Directory('${f.state.settingsPath}.webdav.tmp');
    blockedTemporary.createSync();
    addTearDown(() {
      if (blockedTemporary.existsSync()) blockedTemporary.deleteSync();
    });
    f.credentials.fail = true;
    expect(await f.state.clearCredentials(), isFalse);
    expect(f.credentials.values, isNotEmpty);
    expect(f.state.canSync, isFalse);
    expect(f.state.lastError, contains('清除未完成'));
    expect(File(f.state.settingsPath).readAsStringSync(), oldSettings);
    final restarted = WebDavSyncState(
      settingsPath: f.state.settingsPath,
      journalFile: f.state.journalFile,
      database: () => f.database,
      credentialStore: f.credentials,
    );
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.canSync, isFalse);
    expect(restarted.configuration.autoEnabled, isFalse);
    expect(restarted.lastError, contains('清除未完成'));
    restarted.setForeground(true);
    expect(f.credentials.reads, 0);
    blockedTemporary.deleteSync();
    f.credentials.fail = false;
    expect(await restarted.clearCredentials(), isTrue);
    expect(f.credentials.values, isEmpty);
    expect(restarted.canSync, isFalse);
    expect(restarted.lastNotice, contains('凭据已清除'));
  });

  test('设置已停用但 keyring 删除失败，重启仍可重试且不要求密码', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    f.credentials.fail = true;
    expect(await f.state.clearCredentials(), isFalse);
    expect(f.state.pendingClear, isTrue);
    expect(f.state.canClearCredentials, isTrue);
    final persisted =
        jsonDecode(File(f.state.settingsPath).readAsStringSync()) as Map;
    expect((persisted['webdav'] as Map)['pendingClear'], isTrue);
    await f.state.load(force: true);
    expect(f.state.canSync, isFalse);
    expect(f.state.canClearCredentials, isTrue);
    expect(
      await f.state.saveConfiguration(
        endpointUrl: 'https://other.example/',
        anonymous: true,
      ),
      isFalse,
    );
    expect(f.state.lastError, contains('清除未完成'));
    f.credentials.fail = false;
    expect(await f.state.clearCredentials(), isTrue);
    expect(f.state.pendingClear, isFalse);
    expect(f.state.canClearCredentials, isFalse);
    expect(f.credentials.values, isEmpty);
  });

  test('keyring 已删但设置写失败只报告未完成，修复后可无密码重试收尾', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    final blockedTemporary = Directory('${f.state.settingsPath}.webdav.tmp')
      ..createSync();
    expect(await f.state.clearCredentials(), isFalse);
    expect(f.credentials.values, isEmpty);
    expect(f.state.lastNotice, isNull);
    expect(f.state.lastError, contains('清除未完成'));
    expect(f.state.canClearCredentials, isTrue);
    await f.state.load(force: true);
    expect(f.state.canSync, isFalse);
    blockedTemporary.deleteSync();
    expect(await f.state.clearCredentials(), isTrue);
    expect(f.state.lastNotice, contains('凭据已清除'));
    expect(f.state.canClearCredentials, isFalse);
  });

  test('设置写入失败不更新当前配置，epoch损坏不阻塞启动并停止同步', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    final previous = f.state.configuration.endpointUrl;
    final settings = File(f.state.settingsPath);
    settings.deleteSync();
    Directory(f.state.settingsPath).createSync();
    expect(
      await f.state.saveConfiguration(
        endpointUrl: 'https://other.example/dav/',
        username: 'alice',
        password: 'new-secret',
      ),
      isFalse,
    );
    expect(f.state.configuration.endpointUrl, previous);
    expect(f.state.lastError, contains('设置保存失败'));
    Directory(f.state.settingsPath).deleteSync();
    final epoch = File('${f.state.journalFile.path}.epoch');
    epoch.parent.createSync(recursive: true);
    epoch.writeAsStringSync('not-an-epoch');
    await expectLater(f.state.load(force: true), completes);
    expect(f.state.lastError, contains('同步记录'));
    expect(f.state.canSync, isFalse);
  });

  test('默认加载不解锁系统凭据且自动同步关闭，前台切回也不发起请求', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    f.credentials.reads = 0;
    final reloaded = WebDavSyncState(
      settingsPath: f.state.settingsPath,
      journalFile: f.state.journalFile,
      database: () => f.database,
      credentialStore: f.credentials,
      clock: () => f.now,
      scheduler: (d, t) {
        f.tick = t;
        return () {};
      },
      transportFactory: (e, u, p) => HttpWebDavTransport(
        endpointUrl: e,
        username: u,
        password: p,
        allowLoopbackHttpForTest: true,
        overrideEndpointForTest: Uri.parse(e).replace(scheme: 'http'),
      ),
    );
    await reloaded.load();
    reloaded.setForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(reloaded.configuration.autoEnabled, isFalse);
    expect(f.credentials.reads, 0);
    expect(f.requests, 0);
    expect(f.tick, isNull);
    reloaded.dispose();
  });

  test('保存独立顶层 webdav 且不覆盖 LAN/UI 段、不保留未保存密码、拒绝含凭据或 query URL', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    File(f.state.settingsPath).writeAsStringSync(
      jsonEncode({
        'sync': {'serverEnabled': true},
        'ui': {'themeMode': 'dark'},
      }),
    );
    await f.state.saveConfiguration(
      endpointUrl: 'https://alice:pw@cloud.example/dav/',
      username: 'alice',
      password: 'x',
    );
    expect(f.state.lastError, isNotNull);
    await f.state.saveConfiguration(
      endpointUrl: 'https://cloud.example/dav/?token=leak',
      username: 'alice',
      password: 'x',
    );
    expect(f.state.lastError, isNotNull);
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        password: '  app-secret  ',
      ),
      isTrue,
    );
    final raw = File(f.state.settingsPath).readAsStringSync();
    final root = jsonDecode(raw) as Map<String, Object?>;
    expect(root['webdav'], isA<Map>());
    expect(root['sync'], {'serverEnabled': true});
    expect(root['ui'], {'themeMode': 'dark'});
    expect(raw, isNot(contains('app-secret')));
    expect(f.credentials.value?.password, '  app-secret  ');
  });

  test('周期 15min、启动/回前台 60s 节流、失败不紧循环，后台零请求', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    await f.state.setAutoEnabled(true);
    f.state.setForeground(true);
    await f.idle();
    expect(f.interval, const Duration(minutes: 15));
    expect(f.requests, 1);

    f.state.setForeground(false);
    f.now = f.now.add(const Duration(seconds: 30));
    f.state.setForeground(true);
    await f.idle();
    expect(f.requests, 1);
    expect(f.tick, isNotNull);

    f.state.setForeground(false);
    expect(f.tick, isNull);
    f.now = f.now.add(const Duration(minutes: 20));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(f.requests, 1);

    f.responseStatus = 500;
    f.now = f.now.add(const Duration(minutes: 2));
    f.state.setForeground(true);
    await f.idle();
    expect(f.requests, 2);
    expect(f.state.lastError, isNotNull);
    f.state.setForeground(false);
    f.state.setForeground(true);
    await f.idle();
    expect(f.requests, 2);

    f.responseStatus = 200;
    f.now = f.now.add(const Duration(minutes: 15));
    f.tick!();
    await f.idle();
    expect(f.requests, 3);
    expect(f.refreshed, greaterThanOrEqualTo(2));
  });

  test('手动与定时单飞互斥；busy 时保存/清除拒绝；关开关/dispose/换库取消并丢弃晚到结果', () async {
    final f = WebDavStateFixture();
    await f.open();
    var disposed = false;
    addTearDown(() => f.close(disposed: disposed));
    await f.configure();
    f.responseGate = Completer<void>();
    f.requestArrived = Completer<void>();
    final manual = f.state.syncNow();
    await f.requestArrived!.future;
    expect(f.state.busy, isTrue);
    expect(
      await f.state.saveConfiguration(endpointUrl: f.endpoint, anonymous: true),
      isFalse,
    );
    expect(await f.state.clearCredentials(), isFalse);
    unawaited(f.state.syncNow());
    expect(f.requests, 1);

    await f.state.setAutoEnabled(false);
    expect(f.state.lastSyncedAt, isNull);
    f.responseGate!.complete();
    await manual;
    expect(f.state.lastSyncedAt, isNull);
    expect(f.state.lastError, isNull);

    final journalBefore = f.state.currentJournalFile.path;
    f.responseGate = Completer<void>();
    f.requestArrived = Completer<void>();
    final second = f.state.syncNow();
    await f.requestArrived!.future;
    final nextDb = AppDatabase.inMemory();
    final oldDb = f.database;
    f.database = nextDb;
    oldDb.dispose();
    f.state.prepareForDatabaseChange();
    f.responseGate!.complete();
    await second;
    expect(f.state.lastSyncedAt, isNull);
    expect(f.state.currentJournalFile.path, isNot(journalBefore));

    f.responseGate = Completer<void>();
    f.requestArrived = Completer<void>();
    final third = f.state.syncNow();
    await f.requestArrived!.future;
    f.state.dispose();
    disposed = true;
    f.responseGate!.complete();
    await third;
  });

  test('凭据与 journal 按规范端点/账号/profile 隔离；换 host 或账号不借旧密码；清除后匿名不带旧凭据', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    final scopeA = f.state.currentScope;
    final journalA = f.state.currentJournalFile.path;
    final okEmpty = await f.state.saveConfiguration(
      endpointUrl: 'https://other.example/dav/',
      username: 'alice',
      password: '',
    );
    expect(okEmpty, isFalse);
    expect(f.state.lastError, contains('更换地址或账号'));
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'bob',
        password: '',
      ),
      isFalse,
    );
    expect(f.state.currentScope, scopeA);
    final otherProfile = WebDavSyncState(
      settingsPath: f.state.settingsPath,
      journalFile: f.state.journalFile,
      profileId: '/other/profile',
      database: () => f.database,
      credentialStore: f.credentials,
    );
    await otherProfile.load();
    expect(otherProfile.currentScope, isNot(scopeA));
    otherProfile.dispose();

    expect(await f.state.clearCredentials(), isTrue);
    expect(f.state.credentialsConfigured, isFalse);
    expect(f.state.configuration.autoEnabled, isFalse);
    expect(
      await f.state.saveConfiguration(endpointUrl: f.endpoint, anonymous: true),
      isTrue,
    );
    expect(f.state.currentJournalFile.path, isNot(journalA));
    await f.state.syncNow();
    expect(f.authorizations.last, isNull);
  });

  test('系统密钥环失败不降级明文、不泄露原始异常、普通备份不包含凭据与 journal', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    f.credentials.fail = true;
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        password: 'secret',
      ),
      isFalse,
    );
    expect(f.state.credentialStoreError, contains('不会改存明文'));
    expect(f.state.lastError, isNot(contains('private-error-secret')));
    expect(File(f.state.settingsPath).existsSync(), isFalse);

    f.credentials.fail = false;
    await f.configure();
    await f.state.syncNow();
    expect(f.state.currentJournalFile.existsSync(), isTrue);
    f.credentials.fail = true;
    expect(await f.state.clearCredentials(), isFalse);
    expect(f.state.configuration.autoEnabled, isFalse);

    final paths = AppPaths.resolve(
      overrides: {
        'config': f.dir.path,
        'data': f.dir.path,
        'cache': f.dir.path,
        'state': f.dir.path,
      },
    );
    final zip = '${f.dir.path}/backup.zip';
    final res = await BackupService(
      paths: paths,
    ).createBackup(database: f.database, outputPath: zip, appVersion: 'test');
    expect(res.ok, isTrue, reason: res.message);
    final entries = res.manifest!.entries.map((e) => e.path).toList();
    expect(entries.any((e) => e.contains('webdav')), isFalse);
    expect(
      File(f.state.settingsPath).readAsStringSync(),
      isNot(contains('secret')),
    );
  });

  test('SystemWebDavCredentialStore 预检超时与不可用明确报错，不降级明文', () async {
    final timeoutStore = SystemWebDavCredentialStore(
      preflight: (_) => Completer<void>().future,
      preflightTimeout: const Duration(milliseconds: 20),
    );
    await expectLater(
      () => timeoutStore.write(
        const WebDavCredentials(username: 'a', password: 'b'),
        scope: 's',
      ),
      throwsA(isA<TimeoutException>()),
    );
    final deniedStore = SystemWebDavCredentialStore(
      preflight: (_) async =>
          throw const WebDavSyncException('CREDENTIAL_STORE_UNAVAILABLE'),
    );
    await expectLater(
      () => deniedStore.read(scope: 's'),
      throwsA(
        predicate<WebDavSyncException>(
          (e) => e.code == 'CREDENTIAL_STORE_UNAVAILABLE',
        ),
      ),
    );
    final autoReadAttempts = <bool>[];
    final linuxAutoLocked = SystemWebDavCredentialStore(
      preflight: (_) async => autoReadAttempts.add(true),
    );
    if (Platform.isLinux) {
      await expectLater(
        () => linuxAutoLocked.read(scope: 's', interactive: false),
        throwsA(
          predicate<WebDavSyncException>(
            (e) => e.code == 'CREDENTIAL_STORE_LOCKED',
          ),
        ),
      );
      expect(autoReadAttempts, isEmpty);
    }
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    await f.state.setAutoEnabled(true);
    f.state.setForeground(true);
    await f.idle();
    expect(f.requests, 1);
    expect(f.credentials.reads, 0);
    expect(
      WebDavSyncState.safeError(
        const WebDavSyncException('WEBDAV_TEMP_VERIFICATION_FAILED'),
      ),
      contains('临时文件校验失败'),
    );
  });

  test('同步成功后回调刷新历史/收藏与 progressRevision 语义', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    expect(f.refreshed, 0);
    await f.state.syncNow();
    expect(f.refreshed, 1);
    expect(f.state.lastSummary, contains('观看进度 0 条，收藏 0 条'));
  });
}
