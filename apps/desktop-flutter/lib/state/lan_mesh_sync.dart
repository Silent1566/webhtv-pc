import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../core/lan_mesh.dart';
import '../core/lan_mesh_codec.dart';
import '../core/lan_mesh_records.dart';
import '../core/source_key.dart';
import '../core/sync_coordinator.dart';
import '../services/lan_mesh_adapters.dart';
import '../services/lan_mesh_replica.dart';
import '../services/lan_mesh_replica_store.dart';
import '../services/lan_mesh_store.dart';
import '../services/lan_mesh_worker.dart';
import '../services/lan_mesh_engine.dart';
import '../services/lan_mesh_discovery.dart';
import '../services/lan_mesh_http_server.dart';
import '../services/lan_mesh_web_manage.dart';
import '../services/lan_mesh_credential_store.dart';
import 'app_state.dart';
import 'lan_mesh_daemon.dart';

/// The existing PC device ID never goes over the wire. Each group sees a
/// stable, distinct UUID without storing the group key or its fingerprint.
String meshActorId(String device, Uint8List secret) {
  if (device.isEmpty || secret.length != 32) {
    throw const MeshException('请检查设备标识和邀请密钥');
  }
  final mac = Hmac(
    sha256,
    secret,
  ).convert(utf8.encode('webhtv-pc/mesh/actor/v1:$device'));
  return meshOperationId('pc', 'actor', mac.bytes, 0);
}

/// Process-lifetime mesh services plus the source-scoped one-shot fallback.
class LanMeshSync {
  LanMeshSync(
    this.state, {
    this.engine,
    this.credentials,
    this.replicaCredentialBackend,
    LanMeshDaemon? suppliedDaemon,
    this.enableDiscovery = true,
  })
    : _allowLoopback = false,
      _bindAddress = null {
    daemon = suppliedDaemon ?? _tryCreateDaemon();
    _ownsDaemon = suppliedDaemon == null;
  }
  @visibleForTesting
  LanMeshSync.forTesting(
    this.state, {
    this.engine,
    this.credentials,
    this.replicaCredentialBackend,
    LanMeshDaemon? suppliedDaemon,
    InternetAddress? bindAddress,
    this.enableDiscovery = false,
  })
    : _allowLoopback = true,
      _bindAddress = bindAddress ?? InternetAddress.loopbackIPv4 {
    daemon = suppliedDaemon ?? _tryCreateDaemon();
    _ownsDaemon = suppliedDaemon == null;
  }
  final AppState state;
  final bool _allowLoopback;
  final InternetAddress? _bindAddress;
  final bool enableDiscovery;
  final LanMeshEngine? engine;
  final LanMeshCredentialStore? credentials;
  final MeshCredentialBackend? replicaCredentialBackend;
  LanMeshDaemon? daemon;
  late final bool _ownsDaemon;
  LanMeshHttpServer? _httpServer;
  LanMeshWebManage? _webManage;
  MeshTransportWorker? _active;
  HttpServer? _managementListener;
  LanMeshDiscovery? _discovery;
  int? _daemonPort;
  bool _daemonStarted = false;
  bool _disposed = false;
  LanMeshReplicaStore? _replicaStore;
  LanMeshReplica? _replica;
  String? _replicaGroupId;
  LanMeshDaemonConfig? _runtimeConfig;

  LanMeshDaemon? get persistentDaemon => daemon;
  @visibleForTesting
  int? get listeningPort => _daemonPort;

  void cancel() {
    final active = _active;
    _active = null;
    active?.close();
  }

  /// Fresh installations restore metadata without opening any sockets.
  Future<void> startDaemon({bool incognito = false}) async {
    if (_disposed) return;
    if (daemon != null) {
      await daemon!.startDaemon(incognito: incognito);
    } else {
      await engine?.start(incognito: incognito);
    }
  }

  Future<void> stopDaemon() =>
      daemon?.stopDaemon() ?? engine?.stop() ?? Future<void>.value();

  void onLocalMutation({bool fromLanMesh = false}) {
    if (daemon != null) {
      daemon!.onLocalMutation(fromLanMesh: fromLanMesh);
    } else {
      engine?.onLocalMutation(fromLanMesh: fromLanMesh);
    }
  }

  Future<void> onAppLifecycleChanged(MeshEngineLifecycle lifecycle) =>
      daemon?.onAppLifecycleChanged(lifecycle) ??
      engine?.onAppLifecycleChanged(lifecycle) ??
      Future<void>.value();

  Future<void> onIncognitoChanged(bool incognito) =>
      daemon?.onIncognitoChanged(incognito) ??
      engine?.onIncognitoChanged(incognito) ??
      Future<void>.value();

  /// Synchronous teardown for AppState disposal; all asynchronous cleanup is
  /// deliberately detached after active operations are invalidated.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancel();
    if (_ownsDaemon) daemon?.dispose();
    unawaited(_stopDaemonServices());
    _replicaStore?.dispose();
    _replicaStore = null;
    _replica = null;
    unawaited(engine?.stop() ?? Future<void>.value());
  }

  /// Attach the HTTP and browser-management seams without coupling AppState to
  /// server implementation details. Existing Wave 1 callers remain unchanged.
  void attachHandlers({LanMeshHttpServer? httpServer, LanMeshWebManage? webManage}) {
    _httpServer = httpServer;
    _webManage = webManage;
  }

  Future<bool> httpHandler(HttpRequest request) async =>
      await _httpServer?.tryHandle(request) ?? false;

  Future<bool> webManageHandler(HttpRequest request) async =>
      await _webManage?.tryHandle(request) ?? false;

  LanMeshDaemon? _tryCreateDaemon() {
    try {
      final dataDir = state.paths.dataDir;
      final device = state.syncState.deviceUuid;
      if (dataDir.isEmpty || device.isEmpty) return null;
      return LanMeshDaemon(
        dataDir: dataDir,
        deviceId: device,
        credentials: credentials ?? LanMeshCredentialStore(),
        syncPeer: _syncDaemonPeer,
        startServices: _startDaemonServices,
        stopServices: _stopDaemonServices,
        fileScan: _scanLocalFiles,
        allowLoopback: _allowLoopback,
        stagingCountsCallback: _stagingCounts,
        clearStagingCallback: _clearStaging,
        clearGroupDataCallback: _clearGroupData,
      );
    } catch (_) {
      // Test doubles and early bootstrap may not expose initialized paths or
      // identity. No storage or network access is attempted in that case.
      return null;
    }
  }

  Future<MeshResult> _syncDaemonPeer(
    LanMeshDaemonConfig config,
    LanMeshPeer peer,
  ) async {
    final store = _replicaFor(config);
    final generation = daemon?.generation;
    final sourceKey = state.activeSourceKey;
    final appConfig = state.config;
    final database = state.database;
    late final MeshTransportWorker connection;
    bool isCurrent() =>
        !_disposed &&
        identical(connection, _active) &&
        daemon?.enabled == true &&
        daemon?.running == true &&
        daemon?.incognito == false &&
        daemon?.generation == generation &&
        !state.incognito &&
        identical(state.database, database) &&
        identical(state.config, appConfig) &&
        state.activeSourceKey == sourceKey &&
        daemon?.groupId == config.groupId;
    connection = MeshTransportWorker(
      host: peer.host,
      port: peer.port,
      actorId: config.actorId,
      secret: Uint8List.fromList(config.secret),
      isCurrent: isCurrent,
    );
    if (_active != null) {
      connection.close();
      throw const MeshException('已有局域网同步正在进行');
    }
    _active = connection;
    try {
      final before = await SyncCoordinator.serialize(() async {
        if (!isCurrent()) throw const MeshException('本次网格同步已取消');
        return store.capture(config.modules, isCurrent: isCurrent);
      });
      if (!isCurrent()) throw const MeshException('本次网格同步已取消');
      final remote = await connection.pull(config.modules);
      if (!isCurrent()) throw const MeshException('本次网格同步已取消');
      final remoteAddress = InternetAddress.tryParse(peer.host);
      if (remoteAddress != null) {
        await daemon?.onAuthenticatedPeer(remote.index.actorId, remoteAddress, peer.port);
      }
      final merged = await SyncCoordinator.serialize(() async {
        if (!isCurrent()) throw const MeshException('本次网格同步已取消');
        return SyncCoordinator.applying(SyncCoordinator.channelLanMesh, () async {
          if (!isCurrent()) throw const MeshException('本次网格同步已取消');
          final result = await store.merge(before, remote, isCurrent: isCurrent);
          if (result.received > 0) state.notifySyncedDataChanged();
          return result;
        });
      });
      if (!isCurrent()) throw const MeshException('本次网格同步已取消');
      var fetched = false;
      final offered = merged.outgoing.index.entries.length;
      try {
        if (offered > 0) fetched = await connection.offer(merged.outgoing);
      } catch (_) {
        fetched = false;
      }
      final local = await SyncCoordinator.serialize(() async {
        if (!isCurrent()) throw const MeshException('本次网格同步已取消');
        return store.capture(config.modules, isCurrent: isCurrent);
      });
      _discovery?.updateSequence(local.index.sequence);
      final port = _daemonPort;
      if (port != null && isCurrent()) {
        try {
          await connection.notify(port, MeshCodec.digest(local.index));
        } catch (_) {
          // Authenticated sync already completed; notification is a hint only.
        }
      }
      return MeshResult(
        received: merged.received,
        skipped: merged.skipped,
        offered: offered,
        fetched: fetched,
      );
    } finally {
      if (identical(connection, _active)) _active = null;
      connection.close();
    }
  }

  LanMeshReplica _replicaFor(LanMeshDaemonConfig config) {
    if (_replicaGroupId == config.groupId && _replica != null) return _replica!;
    _replicaStore?.dispose();
    final store = LanMeshReplicaStore(
      dataDir: p.join(state.paths.dataDir, 'lan-mesh', config.groupId),
      groupSecret: config.secret,
      profileScope: state.paths.configDir,
      secureBackend: replicaCredentialBackend,
    );
    _replicaStore = store;
    _replicaGroupId = config.groupId;
    return _replica = LanMeshReplica(state: state, actorId: config.actorId, store: store);
  }

  Future<void> _startDaemonServices(
    LanMeshDaemonConfig config,
    String? accessCode,
  ) async {
    if (_daemonStarted) await _stopDaemonServices();
    if (_disposed) return;
    _runtimeConfig = config;
    final address = await _selectPrivateAddress();
    if (address == null) throw const MeshException('没有可用的局域网地址');
    final generation = daemon?.generation;
    bool current() =>
        !_disposed &&
        daemon?.running == true &&
        daemon?.generation == generation &&
        daemon?.incognito == false &&
        !state.incognito &&
        daemon?.groupId == config.groupId;
    if (config.enabled) {
      _replicaFor(config);
      final server = LanMeshHttpServer(
        actorId: config.actorId,
        actorName: config.groupName,
        groupSecret: config.secret,
        allowLoopback: _allowLoopback,
        replica: _replicaStore,
        isCurrent: current,
        onIndex: (modules) => _captureActive(config, modules, current),
        onNotify: (actorId, remoteAddress, port, digest) {
          unawaited(daemon?.onPeerNotify(actorId, remoteAddress, port, digest));
        },
      );
      _daemonPort = await server.bind(address);
      if (!current()) {
        await server.close();
        return;
      }
      _httpServer = server;
      attachHandlers(httpServer: server);
      if (enableDiscovery) {
        _discovery = LanMeshDiscovery(
        groupSecret: config.secret,
        actorId: config.actorId,
        httpPort: _daemonPort!,
        advertiseAddress: address,
        onChanged: daemon?.updateCandidates,
        );
      }
      await _discovery?.start();
    }
    if (config.managementEnabled && accessCode != null && accessCode.isNotEmpty) {
      final controller = daemon;
      if (controller == null) throw const MeshException('本机管理控制器不可用');
      final manage = LanMeshWebManage(controller: controller, accessCode: accessCode, allowLoopback: _allowLoopback);
      _webManage = manage;
      final listener = await HttpServer.bind(address, 0, shared: false);
      if (!current()) {
        await listener.close(force: true);
        return;
      }
      _managementListener = listener..idleTimeout = const Duration(seconds: 20);
      listener.listen((request) async {
        try {
          if (!await manage.tryHandle(request)) {
            request.response.statusCode = HttpStatus.notFound;
            request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
            await request.response.close();
          }
        } catch (_) {
          try {
            request.response.statusCode = HttpStatus.badRequest;
            request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
            await request.response.close();
          } catch (_) {}
        }
      }, onError: (Object _) {});
      daemon?.setManagementUrl('http://${address.address}:${listener.port}/manage.html');
      attachHandlers(httpServer: _httpServer, webManage: manage);
    } else {
      _webManage = null;
      attachHandlers(httpServer: _httpServer);
    }
    _daemonStarted = true;
  }

  Future<MeshSnapshot> _captureActive(
    LanMeshDaemonConfig config,
    Set<MeshModule> modules,
    bool Function() isCurrent,
  ) async {
    if (!isCurrent()) throw const MeshException('本次网格同步已取消');
    final selected = modules.intersection(config.modules);
    if (selected.isEmpty) throw const MeshException('未启用所请求的同步模块');
    final store = _replicaFor(config);
    return SyncCoordinator.serialize(() async {
      if (!isCurrent()) throw const MeshException('本次网格同步已取消');
      return store.capture(selected, isCurrent: isCurrent);
    });
  }

  Future<InternetAddress?> _selectPrivateAddress() async {
    if (_bindAddress != null) return _bindAddress;
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (isPrivateMeshAddress(address)) return address;
      }
    }
    return null;
  }

  Future<void> _stopDaemonServices() async {
    cancel();
    final manage = _managementListener;
    _managementListener = null;
    if (manage != null) await manage.close(force: true);
    final discovery = _discovery;
    _discovery = null;
    if (discovery != null) await discovery.close();
    final server = _httpServer;
    _httpServer = null;
    if (server != null) await server.close();
    _webManage = null;
    _daemonPort = null;
    _runtimeConfig = null;
    _daemonStarted = false;
    attachHandlers();
  }

  Future<Map<MeshModule, int>> _stagingCounts() async {
    final groupId = daemon?.groupId;
    if (groupId == null) return const <MeshModule, int>{};
    return MeshPortableAdapters(
      state: state, actorId: newMeshId(), groupId: groupId,
      secureBackend: replicaCredentialBackend,
    ).counts();
  }

  Future<void> _clearStaging() async {
    final groupId = daemon?.groupId;
    if (groupId == null) return;
    await MeshPortableAdapters(
      state: state, actorId: newMeshId(), groupId: groupId,
      secureBackend: replicaCredentialBackend,
    ).clear();
  }

  Future<void> _clearGroupData(String groupId, Uint8List secret) async {
    final current = _replicaStore;
    final store = current != null && _replicaGroupId == groupId
        ? current
        : LanMeshReplicaStore(
            dataDir: p.join(state.paths.dataDir, 'lan-mesh', groupId),
            groupSecret: secret,
            profileScope: state.paths.configDir,
            secureBackend: replicaCredentialBackend,
          );
    await store.clearJournal();
    store.dispose();
    if (identical(store, _replicaStore)) {
      _replicaStore = null;
      _replica = null;
      _replicaGroupId = null;
    }
  }

  Future<void> _scanLocalFiles() async {
    final config = _runtimeConfig;
    if (_disposed || config == null || daemon?.enabled != true || daemon?.incognito != false) return;
    final generation = daemon?.generation;
    bool current() => !_disposed && daemon?.running == true && daemon?.generation == generation && !state.incognito;
    final snapshot = await _captureActive(config, config.modules, current);
    if (current()) _discovery?.updateSequence(snapshot.index.sequence);
  }

  Future<MeshResult> synchronize({
    required String host,
    required int port,
    required Uint8List secret,
    required Set<MeshModule> modules,
    required bool Function() isCurrent,
  }) async {
    final endpoint = InternetAddress.tryParse(host);
    if (endpoint == null ||
        (!_allowLoopback && !_isPrivateLan(endpoint)) ||
        modules.isEmpty) {
      throw const MeshException('请选择局域网对端和同步内容');
    }
    final database = state.database;
    final config = state.config;
    final record = state.activeRecord;
    final sourceKey = state.activeSourceKey;
    if (_active != null ||
        !isCurrent() ||
        state.incognito ||
        state.syncState.busy ||
        state.webDavSyncState.busy ||
        database == null ||
        config == null ||
        record == null ||
        sourceKey.isEmpty) {
      throw const MeshException('当前配置不可用，或已有同步在进行');
    }
    final url = sourceKey.startsWith('$sourceKeyKindBridge|')
        ? record.bridgeConfigUrl
        : record.origin;
    final sites = {
      for (final site in config.sites)
        if (!site.hide &&
            !state.isSiteBlocked(site.key) &&
            isSafeMeshIdentifier(site.key))
          site.key,
    };
    if (!isSafeMeshSourceUrl(url) || sites.isEmpty) {
      throw const MeshException('当前源不支持共享，请选择不含凭据的公开订阅');
    }
    final actor = meshActorId(state.syncState.deviceUuid, secret);
    final selected = Set<MeshModule>.unmodifiable(modules);
    final store = MeshStore(
      database: database,
      actorId: actor,
      sourceKey: sourceKey,
      sourceUrl: url,
      siteKeys: sites,
    );
    late final MeshTransportWorker connection;
    bool current() =>
        identical(connection, _active) &&
        isCurrent() &&
        !state.incognito &&
        identical(state.database, database) &&
        identical(state.config, config) &&
        state.activeSourceKey == sourceKey &&
        state.activeRecord?.id == record.id &&
        !state.syncState.busy &&
        !state.webDavSyncState.busy;
    void changed() {
      if (identical(connection, _active) &&
          (!current() || sites.any(state.isSiteBlocked))) {
        cancel();
      }
    }

    connection = MeshTransportWorker(
      host: host,
      port: port,
      actorId: actor,
      secret: secret,
      isCurrent: current,
    );
    _active = connection;
    state.addListener(changed);
    try {
      final before = await SyncCoordinator.serialize(() async {
        if (!current()) throw const MeshException('本次网格同步已取消');
        return store.capture(selected);
      });
      final remote = await connection.pull(selected);
      if (!current()) throw const MeshException('本次网格同步已取消');
      final result = await SyncCoordinator.serialize(() async {
        if (!current()) throw const MeshException('本次网格同步已取消');
        return SyncCoordinator.applying(SyncCoordinator.channelLanMesh, () async {
          if (!current()) throw const MeshException('本次网格同步已取消');
          final merged = store.merge(before, remote, isCurrent: current);
          if (merged.received > 0) state.notifySyncedDataChanged();
          return merged;
        });
      });
      final offered = result.outgoing.index.entries.length;
      var fetched = false;
      if (offered > 0 && current()) {
        try {
          fetched = await connection.offer(result.outgoing);
        } catch (_) {
          // Local merge is already committed. Never report a rollback or
          // expose a network exception if the callback was unavailable.
          fetched = false;
        }
      }
      final localPort = _daemonPort;
      if (localPort != null && current()) {
        try {
          await connection.notify(localPort, MeshCodec.digest(result.outgoing.index));
        } catch (_) {
          // Notification only signals a possible digest change.
        }
      }
      return MeshResult(
        received: result.received,
        skipped: result.skipped,
        offered: offered,
        fetched: fetched,
      );
    } finally {
      state.removeListener(changed);
      if (identical(connection, _active)) _active = null;
      connection.close();
    }
  }
}

bool _isPrivateLan(InternetAddress address) {
  final raw = address.rawAddress;
  if (raw.length == 4) {
    final a = raw[0], b = raw[1];
    return a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }
  return raw.length == 16 && (raw[0] & 0xfe) == 0xfc;
}
