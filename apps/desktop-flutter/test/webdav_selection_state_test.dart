import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';

import 'support/webdav_state_fixture.dart';

class _RecordingPreferencesStore implements WebDavPreferencesStore {
  _RecordingPreferencesStore([this.current, this.applyResult = true]);

  WebDavPreferences? current;
  bool applyResult;
  int snapshotCalls = 0;
  int applyCalls = 0;
  WebDavPreferences? lastApplied;

  @override
  Future<WebDavPreferences?> snapshot() async {
    snapshotCalls++;
    return current;
  }

  @override
  Future<bool> apply(
    WebDavPreferences incoming,
    WebDavPreferences? before, {
    bool Function()? isCancelled,
  }) async {
    applyCalls++;
    lastApplied = incoming;
    if (!applyResult) return false;
    current = incoming;
    return true;
  }
}

void main() {
  test('旧 settings 无 selection 字段按默认加载，保存新 selection 重启保留', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);

    File(f.state.settingsPath).writeAsStringSync(
      jsonEncode({
        'webdav': {
          'endpointUrl': f.endpoint,
          'username': 'alice',
          'anonymous': false,
          'autoEnabled': false,
          'credentialsSaved': true,
          'pendingClear': false,
        },
      }),
    );

    await f.state.load(force: true);
    expect(f.state.configuration.selection.history, isTrue);
    expect(f.state.configuration.selection.favorites, isTrue);
    expect(f.state.configuration.selection.subscriptions, isFalse);
    expect(f.state.configuration.selection.preferences, isFalse);
    expect(f.state.hasSelectedData, isTrue);
    expect(f.state.canSync, isTrue);

    const nextSelection = WebDavSyncSelection(
      history: false,
      favorites: true,
      subscriptions: true,
      preferences: true,
    );
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        password: 'secret',
        selection: nextSelection,
      ),
      isTrue,
    );

    final restarted = WebDavSyncState(
      settingsPath: f.state.settingsPath,
      journalFile: f.state.journalFile,
      database: () => f.database,
      credentialStore: f.credentials,
    );
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.configuration.selection.history, isFalse);
    expect(restarted.configuration.selection.favorites, isTrue);
    expect(restarted.configuration.selection.subscriptions, isTrue);
    expect(restarted.configuration.selection.preferences, isTrue);
  });

  test('全不选零 keyring 零网络、停用自动 timer、仍可保存与清除凭据', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);

    await f.configure();
    await f.state.setAutoEnabled(true);
    f.state.setForeground(true);
    await f.idle();
    expect(f.requests, 1);
    expect(f.tick, isNotNull);

    f.credentials.reads = 0;
    const allOff = WebDavSyncSelection(
      history: false,
      favorites: false,
      subscriptions: false,
      preferences: false,
    );
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        selection: allOff,
      ),
      isTrue,
    );

    expect(f.state.hasSelectedData, isFalse);
    expect(f.state.canSync, isFalse);
    expect(f.state.canClearCredentials, isTrue);
    expect(f.tick, isNull);
    expect(f.state.configuration.autoEnabled, isFalse);
    final journalBefore = f.state.currentJournalFile.readAsStringSync();
    final writesBefore = f.credentials.writes;
    final transportsBefore = f.transportCreations;

    await f.state.syncNow();
    expect(f.credentials.reads, 0);
    expect(f.requests, 1);
    expect(f.state.lastError, contains('至少选择一项'));
    expect(f.state.currentJournalFile.readAsStringSync(), journalBefore);
    expect(f.credentials.writes, writesBefore);
    expect(f.transportCreations, transportsBefore);

    expect(await f.state.setAutoEnabled(true), isFalse);
    expect(f.state.lastError, contains('至少选择一项'));
    expect(f.tick, isNull);

    expect(await f.state.clearCredentials(), isTrue);
    expect(f.credentials.values, isEmpty);
  });

  test(
    '保存失败保留旧 selection；credential/profile scope key 不因 selection 改变',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);

      await f.configure();
      final scopeBefore = f.state.currentScope;
      final journalBefore = f.state.currentJournalFile.path;

      const custom = WebDavSyncSelection(
        history: true,
        favorites: false,
        subscriptions: true,
        preferences: false,
      );
      expect(
        await f.state.saveConfiguration(
          endpointUrl: f.endpoint,
          username: 'alice',
          selection: custom,
        ),
        isTrue,
      );
      expect(f.state.currentScope, scopeBefore);
      expect(f.state.currentJournalFile.path, journalBefore);

      final settings = File(f.state.settingsPath);
      settings.deleteSync();
      Directory(f.state.settingsPath).createSync();
      addTearDown(() {
        if (Directory(f.state.settingsPath).existsSync()) {
          Directory(f.state.settingsPath).deleteSync();
        }
      });

      expect(
        await f.state.saveConfiguration(
          endpointUrl: f.endpoint,
          username: 'alice',
          selection: const WebDavSyncSelection(
            history: false,
            favorites: false,
            subscriptions: false,
            preferences: true,
          ),
        ),
        isFalse,
      );
      expect(f.state.configuration.selection.history, isTrue);
      expect(f.state.configuration.selection.favorites, isFalse);
      expect(f.state.configuration.selection.subscriptions, isTrue);
      expect(f.state.configuration.selection.preferences, isFalse);
    },
  );

  test(
    '手动与自动同步共用同一已保存 selection，且运行时读取最新 preferencesStore 并按选中项输出摘要',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      await f.configure();
      f.database.saveConfig(
        name: 'Source',
        origin: 'https://source.example/config.json',
        sourceKey: 'local|https://source.example/config.json',
        json: {},
      );
      f.database.upsertHistory(
        sourceKey: 'local|https://source.example/config.json',
        siteKey: 'site',
        vodId: 'show',
        vodName: 'Show',
        vodPic: '',
        flag: 'line',
        episodeName: 'E1',
        episodeId: 'episode',
        positionMs: 100,
        durationMs: 1000,
        updatedAt: 1000,
      );
      f.database.upsertFavorite(
        kind: 'vod',
        siteKey: 'site',
        targetId: 'show',
        title: 'Show',
        updatedAt: 1000,
      );
      final unusedStore = _RecordingPreferencesStore();
      f.preferencesStore = unusedStore;
      const selection = WebDavSyncSelection(
        history: false,
        favorites: true,
        subscriptions: true,
        preferences: true,
      );
      expect(
        await f.state.saveConfiguration(
          endpointUrl: f.endpoint,
          username: 'alice',
          selection: selection,
        ),
        isTrue,
      );
      final prefStore = _RecordingPreferencesStore(
        const WebDavPreferences(
          enabled: true,
          textScale: 1.2,
          opacity: 0.85,
          updatedAt: 1000,
        ),
      );
      f.preferencesStore = prefStore;
      await f.state.syncNow();
      expect(f.state.lastError, isNull);
      expect(f.uploads, hasLength(1));
      expect(unusedStore.snapshotCalls, 0);
      expect(prefStore.snapshotCalls, greaterThan(0));
      final manual = WebDavSyncDocument.decode(jsonEncode(f.uploads.single));
      expect(manual.history, isEmpty);
      expect(manual.favorites, hasLength(1));
      expect(manual.subscriptions, hasLength(1));
      expect(manual.preferences?.textScale, 1.2);
      expect(f.state.lastSummary, isNot(contains('观看进度')));
      expect(f.state.lastSummary, contains('收藏 1 条'));
      expect(f.state.lastSummary, contains('订阅 1 条'));
      expect(f.state.lastSummary, contains('安全偏好'));

      f.now = f.now.add(const Duration(minutes: 16));
      f.database.upsertFavorite(
        kind: 'vod',
        siteKey: 'site',
        targetId: 'second',
        title: 'Second',
        updatedAt: 2000,
      );
      prefStore.current = const WebDavPreferences(
        enabled: false,
        textScale: 1.4,
        opacity: 0.7,
        updatedAt: 2000,
      );
      await f.state.setAutoEnabled(true);
      f.state.setForeground(true);
      await f.idle();
      expect(f.state.lastError, isNull);
      expect(f.uploads, hasLength(2));
      final automatic = WebDavSyncDocument.decode(jsonEncode(f.uploads.last));
      expect(automatic.history, isEmpty);
      expect(automatic.favorites, hasLength(2));
      expect(automatic.subscriptions, hasLength(1));
      expect(automatic.preferences?.textScale, 1.4);
    },
  );

  test('仅改同步范围保留本会话已解锁凭据，自动同步不重新读 keyring', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        selection: const WebDavSyncSelection(history: false),
      ),
      isTrue,
    );
    f.credentials.fail = true;
    await f.state.setAutoEnabled(true);
    f.state.setForeground(true);
    await f.idle();
    expect(f.credentials.reads, 0);
    expect(f.state.lastError, isNull);
    expect(f.requests, 1);
  });

  test('订阅仅上传安全地址，摘要报告过滤数量且不泄露原地址或token', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    const safeUrl = 'https://public.example/config.json';
    const privateUrls = [
      'https://alice:auth-secret@private.example/config.json',
      'https://private.example/config.json?token=query-secret',
      'http://127.0.0.1:8000/private-config.json',
    ];
    for (final url in [safeUrl, ...privateUrls]) {
      f.database.saveConfig(name: 'Source', origin: url, json: {});
    }
    await f.state.saveConfiguration(
      endpointUrl: f.endpoint,
      anonymous: true,
      selection: const WebDavSyncSelection(
        history: false,
        favorites: false,
        subscriptions: true,
      ),
    );
    await f.state.syncNow();
    expect(f.state.lastError, isNull);
    expect(f.uploads, hasLength(1));
    final body = jsonEncode(f.uploads.single);
    final uploaded = WebDavSyncDocument.decode(body);
    expect(uploaded.subscriptions, hasLength(1));
    expect(uploaded.subscriptions.values.single.url, safeUrl);
    expect(f.state.lastSummary, contains('订阅 1 条'));
    expect(f.state.lastNotice, contains('3 条不支持安全同步已跳过，请在本机添加'));
    expect(f.state.lastSummary, isNot(contains('观看进度')));
    for (final secret in [
      ...privateUrls,
      'auth-secret',
      'query-secret',
      'private.example',
      '127.0.0.1',
    ]) {
      expect(body, isNot(contains(secret)));
      expect(f.state.lastNotice, isNot(contains(secret)));
    }
    await f.state.saveConfiguration(
      endpointUrl: f.endpoint,
      anonymous: true,
      selection: const WebDavSyncSelection(history: false),
    );
    await f.state.syncNow();
    expect(f.state.lastError, isNull);
    expect(f.state.lastNotice, contains('收藏 0 条'));
    expect(f.state.lastNotice, isNot(contains('跳过')));
    expect(f.state.lastNotice, isNot(contains('订阅')));
  });

  test('订阅过滤遇到取消或失败不显示同步成功或跳过完成提示', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    f.database.saveConfig(
      name: 'Private',
      origin: 'https://private.example/?token=secret',
      json: {},
    );
    await f.state.saveConfiguration(
      endpointUrl: f.endpoint,
      anonymous: true,
      selection: const WebDavSyncSelection(
        history: false,
        favorites: false,
        subscriptions: true,
      ),
    );
    f.responseGate = Completer<void>();
    f.requestArrived = Completer<void>();
    final syncing = f.state.syncNow();
    await f.requestArrived!.future;
    f.state.cancel();
    f.responseGate!.complete();
    await syncing;
    expect(f.state.lastSummary, isNull);
    expect(f.state.lastNotice, isNull);
    expect(f.state.lastSyncedAt, isNull);
    f.responseStatus = 500;
    await f.state.syncNow();
    expect(f.state.lastError, isNotNull);
    expect(f.state.lastNotice, isNull);
    expect(f.state.lastSummary, isNull);
    expect(f.state.lastSyncedAt, isNull);
    final block = Directory('${f.state.settingsPath}.webdav.tmp')..createSync();
    expect(
      await f.state.saveConfiguration(endpointUrl: f.endpoint, anonymous: true),
      isFalse,
    );
    expect(f.state.lastNotice, isNull);
    block.deleteSync();
  });

  test('安全偏好 CAS 冲突未结算时不伪报已同步，提示保留本地修改待下轮', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);

    // 远端有较新偏好（updatedAt: 5000）
    f.remoteDocument = WebDavSyncDocument(
      preferences: const WebDavPreferences(
        enabled: false,
        textScale: 1.8,
        opacity: 0.6,
        updatedAt: 5000,
      ),
    );
    // 本地初始偏好（updatedAt: 1000），但 apply 模拟网络期间本地改动导致 CAS 失败返回 false
    final prefStore = _RecordingPreferencesStore(
      const WebDavPreferences(
        enabled: true,
        textScale: 1.0,
        opacity: 1.0,
        updatedAt: 1000,
      ),
      false,
    );
    f.preferencesStore = prefStore;

    await f.state.saveConfiguration(
      endpointUrl: f.endpoint,
      anonymous: true,
      selection: const WebDavSyncSelection(
        history: false,
        favorites: false,
        subscriptions: false,
        preferences: true,
      ),
    );

    await f.state.syncNow();
    expect(f.state.lastError, isNull);
    expect(prefStore.applyCalls, 1);
    expect(f.state.lastSummary, isNot(contains('安全偏好已同步')));
    expect(f.state.lastSummary, contains('保留本地修改'));
  });

  test('全空启动不创建 journal、不读取 keyring 或建立 transport', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    await f.configure();
    final root =
        jsonDecode(File(f.state.settingsPath).readAsStringSync()) as Map;
    root['webdav']['selection'] = const WebDavSyncSelection(
      history: false,
      favorites: false,
    ).toJson();
    root['webdav']['autoEnabled'] = true;
    File(f.state.settingsPath).writeAsStringSync(jsonEncode(root));
    await f.state.load(force: true);
    f.state.setForeground(true);
    await f.state.syncNow();
    await f.state.syncNow(automatic: true);
    expect(f.state.lastError, contains('至少选择一项'));
    expect(f.credentials.reads, 0);
    expect(f.transportCreations, 0);
    expect(f.requests, 0);
    expect(f.tick, isNull);
    expect(f.state.currentJournalFile.existsSync(), isFalse);
  });

  test('busy拒绝改范围，pendingClear与重新配置保留已保存范围', () async {
    final f = WebDavStateFixture();
    await f.open();
    addTearDown(f.close);
    const selection = WebDavSyncSelection(
      history: false,
      favorites: false,
      subscriptions: true,
    );
    await f.state.saveConfiguration(
      endpointUrl: f.endpoint,
      username: 'alice',
      password: 'secret',
      selection: selection,
    );
    f.responseGate = Completer<void>();
    f.requestArrived = Completer<void>();
    final syncing = f.state.syncNow();
    await f.requestArrived!.future;
    expect(
      await f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        selection: const WebDavSyncSelection(),
      ),
      isFalse,
    );
    expect(f.state.configuration.selection.toJson(), selection.toJson());
    f.responseGate!.complete();
    await syncing;
    f.credentials.fail = true;
    expect(await f.state.clearCredentials(), isFalse);
    expect(f.state.configuration.selection.toJson(), selection.toJson());
    await f.state.load(force: true);
    expect(f.state.pendingClear, isTrue);
    expect(f.state.configuration.selection.toJson(), selection.toJson());
    f.credentials.fail = false;
    expect(await f.state.clearCredentials(), isTrue);
    expect(f.state.configuration.selection.toJson(), selection.toJson());
    expect(
      await f.state.saveConfiguration(
        endpointUrl: 'https://other.example/',
        anonymous: true,
      ),
      isTrue,
    );
    expect(f.state.configuration.selection.toJson(), selection.toJson());
  });
}
