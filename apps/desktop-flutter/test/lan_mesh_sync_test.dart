import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/lan_mesh_transport.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';
import 'package:webhtv_pc/services/lan_mesh_replica_store.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/lan_mesh_sync.dart';
import 'package:webhtv_pc/state/sync_state.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';

import 'lan_mesh_records_fixtures.dart';

class _Lan implements SyncState {
  _Lan([this._device = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb']);
  final String _device;
  @override
  bool busy = false;
  @override
  String get deviceUuid => _device;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Dav implements WebDavSyncState {
  @override
  bool busy = false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _State extends ChangeNotifier implements AppState {
  _State({String device = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'})
    : syncState = _Lan(device);
  @override
  final AppDatabase database = AppDatabase.inMemory();
  @override
  final _Lan syncState;
  @override
  final _Dav webDavSyncState = _Dav();
  @override
  bool incognito = false;
  @override
  String activeSourceKey = LocalSourceKey.of(meshTestUrl);
  @override
  ConfigRecord? get activeRecord => database.activeConfig();
  @override
  AppConfig config = AppConfig(
    sites: [
      for (final key in ['site', 'blocked', 'hidden'])
        Site(key: key, name: key, api: '', type: 1, hide: key == 'hidden'),
    ],
  );
  @override
  bool isSiteBlocked(String key) => key == 'blocked';
  int refreshes = 0;
  @override
  void notifySyncedDataChanged() {
    refreshes++;
    notifyListeners();
  }

  void changeSource() {
    activeSourceKey = '';
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReadyState extends _State {
  _ReadyState(String root)
    : _paths = AppPaths.resolve(
        overrides: {
          'config': '$root/config',
          'data': '$root/data',
          'cache': '$root/cache',
          'state': '$root/logs',
        },
      );
  final AppPaths _paths;
  @override
  AppPaths get paths => _paths;
}

class _Credentials implements MeshCredentialBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  final secret = Uint8List.fromList(List.generate(32, (i) => i + 1));
  const host = '127.0.0.1';
  late _State state;
  late LanMeshSync service;
  setUp(() {
    state = _State();
    state.database.saveConfig(
      name: 'Current',
      origin: meshTestUrl,
      json: {},
      sourceKey: state.activeSourceKey,
    );
    service = LanMeshSync.forTesting(state);
  });
  tearDown(() {
    service.cancel();
    state.database.dispose();
    state.dispose();
  });
  Future<MeshResult> sync(int port) => service.synchronize(
    host: host,
    port: port,
    secret: secret,
    modules: {MeshModule.keep},
    isCurrent: () => true,
  );
  test('production daemon preserves concrete callbacks and starts with all networking off', () async {
    final root = await Directory.systemTemp.createTemp('mesh-boot-');
    final ready = _ReadyState(root.path);
    final mesh = LanMeshSync(
      ready,
      credentials: LanMeshCredentialStore(backend: _Credentials()),
    );
    try {
      final daemon = mesh.daemon!;
      expect(daemon.startServices, isNotNull);
      expect(daemon.stopServices, isNotNull);
      expect(daemon.syncPeer, isNotNull);
      expect(daemon.fileScan, isNotNull);
      expect(daemon.stagingCountsCallback, isNotNull);
      expect(daemon.clearStagingCallback, isNotNull);
      await mesh.startDaemon();
      expect(daemon.enabled, isFalse);
      expect(daemon.managementEnabled, isFalse);
      expect(daemon.running, isFalse);
      expect(daemon.managementUrl, isNull);
      expect(Directory(ready.paths.dataDir).existsSync(), isFalse);
    } finally {
      await mesh.stopDaemon();
      mesh.dispose();
      ready.database.dispose();
      ready.dispose();
      await root.delete(recursive: true);
    }
  });
  test(
    'loopback daemon exposes authenticated management then closes on incognito',
    () async {
      final root = await Directory.systemTemp.createTemp('mesh-loopback-');
      final ready = _ReadyState(root.path);
      ready.database.saveConfig(
        name: 'Fixture',
        origin: meshTestUrl,
        json: {},
        sourceKey: ready.activeSourceKey,
      );
      final mesh = LanMeshSync.forTesting(
        ready,
        credentials: LanMeshCredentialStore(backend: _Credentials()),
      );
      final client = HttpClient();
      try {
        final daemon = mesh.daemon!;
        await daemon.createGroup('Fixture');
        await daemon.save(
          enabled: true,
          managementEnabled: true,
          modules: {MeshModule.keep},
        );
        expect(mesh.listeningPort, isNotNull);
        final management = Uri.parse(daemon.managementUrl!);
        final denied = await (await client.getUrl(
          management.replace(path: '/manage/lan-mesh'),
        )).close();
        expect(denied.statusCode, HttpStatus.forbidden);
        await denied.drain<void>();
        final request = await client.getUrl(
          management.replace(path: '/manage/lan-mesh'),
        );
        request.headers.set('x-mesh-admin', daemon.managementCode!);
        request.headers.set('sec-fetch-site', 'same-origin');
        final allowed = await request.close();
        expect(allowed.statusCode, HttpStatus.ok);
        await allowed.drain<void>();
        final oldPort = mesh.listeningPort!;
        await mesh.onIncognitoChanged(true);
        expect(mesh.listeningPort, isNull);
        expect(daemon.managementUrl, isNull);
        expect(daemon.managementCode, isNull);
        await expectLater(
          Socket.connect(InternetAddress.loopbackIPv4, oldPort),
          throwsA(isA<SocketException>()),
        );
      } finally {
        client.close(force: true);
        await mesh.stopDaemon();
        mesh.dispose();
        ready.database.dispose();
        ready.dispose();
        await root.delete(recursive: true);
      }
    },
  );
  test(
    'production facade is safe before bootstrap and with an AppState mock',
    () async {
      final unready = _State();
      final mesh = LanMeshSync(unready);
      expect(mesh.daemon, isNull);
      await mesh.startDaemon(incognito: true);
      mesh.dispose();
      unready.dispose();
    },
  );
  test('leave clears encrypted replica journal and secure group namespace', () async {
    final root = await Directory.systemTemp.createTemp('mesh-clear-group-');
    final ready = _ReadyState(root.path);
    final backend = _Credentials();
    final mesh = LanMeshSync(
      ready,
      replicaCredentialBackend: backend,
      credentials: LanMeshCredentialStore(backend: backend),
    );
    final secret = Uint8List.fromList(List.generate(32, (i) => i + 1));
    try {
      final daemon = mesh.daemon!;
      await daemon.joinGroup(
        base64Url.encode(secret).replaceAll('=', ''),
        'Fixture',
      );
      final groupId = daemon.groupId!;
      final dataDir = p.join(ready.paths.dataDir, 'lan-mesh', groupId);
      final store = LanMeshReplicaStore(
        dataDir: dataDir,
        groupSecret: secret,
        secureBackend: backend,
      );
      await store.saveJournal(
        MeshReplicaJournal(
          actorId: meshActorId(daemon.deviceId, secret),
          groupId: groupId,
          sequence: 0,
          clocks: const {},
          completedModules: const {MeshModule.history},
        ),
      );
      final normalized = p.normalize(p.join(dataDir, 'lan_mesh'));
      final namespace =
          'lan_mesh.replica.login.v1.${sha256.convert(utf8.encode(p.normalize(p.absolute(ready.paths.configDir))))}.$groupId';
      backend.values[namespace] = 'sensitive fixture';
      expect(
        File(p.join(normalized, 'lan-mesh-replica.json')).existsSync(),
        isTrue,
      );
      await daemon.leaveGroup();
      expect(
        File(p.join(normalized, 'lan-mesh-replica.json')).existsSync(),
        isFalse,
      );
      expect(backend.values.containsKey(namespace), isFalse);
      expect(daemon.groupId, isNull);
      store.dispose();
    } finally {
      mesh.dispose();
      await mesh.daemon?.disposeAsync();
      ready.database.dispose();
      ready.dispose();
      await root.delete(recursive: true);
    }
  });

  test('different shared groups have independent stable PC actor IDs', () {
    final first = meshActorId(state.syncState.deviceUuid, secret);
    expect(isMeshId(first), isTrue);
    expect(
      meshActorId(state.syncState.deviceUuid, Uint8List.fromList(secret)),
      first,
    );
    expect(
      meshActorId(state.syncState.deviceUuid, Uint8List(32)),
      isNot(first),
    );
  });
  test('production rejects loopback, incognito and concurrent sync reject before I/O', () async {
    final socket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => socket.close(force: true));
    socket.listen((_) => fail('must not connect'));
    final blocked = throwsA(isA<MeshException>());
    service = LanMeshSync(state);
    await expectLater(sync(socket.port), blocked);
    for (final address in ['::ffff:127.0.0.1', '169.254.1.1', '8.8.8.8']) {
      await expectLater(
        service.synchronize(
          host: address,
          port: socket.port,
          secret: secret,
          modules: {MeshModule.keep},
          isCurrent: () => true,
        ),
        blocked,
      );
    }
    service = LanMeshSync.forTesting(state);
    state.incognito = true;
    await expectLater(sync(socket.port), blocked);
    state.incognito = false;
    state.syncState.busy = true;
    await expectLater(sync(socket.port), blocked);
    state.syncState.busy = false;
    state.webDavSyncState.busy = true;
    await expectLater(sync(socket.port), blocked);
  });
  test('changing sources during the pull cancels the transaction', () async {
    final socket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => socket.close(force: true));
    socket.listen((_) => state.changeSource());
    await expectLater(sync(socket.port), throwsA(isA<MeshException>()));
    expect(state.refreshes, 0);
  });
  test('PC imports Android records then offers only eligible, locally originated data', () async {
    final db = state.database;
    for (final site in ['site', 'blocked', 'hidden']) {
      db.upsertFavorite(
        kind: 'vod',
        siteKey: site,
        targetId: 'local',
        title: 'PC',
        updatedAt: 100,
        sourceDigest: webDavSourceDigest(state.activeSourceKey),
      );
    }
    final outgoing = Completer<MeshSnapshot>();
    final android = MeshPublication(
      actorId: meshTestPeer,
      secret: secret,
      peerAddress: InternetAddress.loopbackIPv4,
      expectedId: meshActorId(state.syncState.deviceUuid, secret),
      snapshot: androidMeshSnapshot([
        androidMeshKeep(),
        androidMeshKeep(site: 'blocked'),
        androidMeshHistory(),
      ]),
      isCurrent: () => true,
      onNotify: (port) async {
        final c = MeshTransport(
          host: host,
          port: port,
          actorId: meshTestPeer,
          secret: secret,
          isCurrent: () => true,
        );
        try {
          outgoing.complete(await c.pull(MeshModule.values.toSet()));
        } finally {
          c.close();
        }
      },
    );
    addTearDown(android.close);
    final result = await sync(
      await android.start(InternetAddress.loopbackIPv4),
    );
    expect(result.received, 1);
    expect(result.offered, 1);
    expect(result.fetched, isTrue);
    expect(state.refreshes, 1);
    expect(
      db.listFavorites().where((row) => row.targetId == 'show').single.siteKey,
      'site',
    );
    expect(db.allHistory(), isEmpty);
    final data = await outgoing.future;
    expect(data.index.modules, {MeshModule.keep});
    expect(data.index.entries, hasLength(1));
  });
}
