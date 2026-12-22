import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';

import '../core/lan_mesh.dart';
import '../core/lan_mesh_module_policy.dart';
import '../core/sync_coordinator.dart';
import '../services/lan_mesh_credential_store.dart';
import '../services/lan_mesh_discovery.dart';
import '../services/lan_mesh_engine.dart';
import '../services/lan_mesh_http_server.dart';
import '../services/lan_mesh_web_manage.dart';

typedef LanMeshDaemonStart = Future<void> Function(
  LanMeshDaemonConfig config,
  String? accessCode,
);
typedef LanMeshDaemonStop = Future<void> Function();
typedef LanMeshDaemonSync = Future<MeshResult> Function(
  LanMeshDaemonConfig config,
  LanMeshPeer peer,
);
typedef LanMeshStagingCounts = Future<Map<MeshModule, int>> Function();
typedef LanMeshGroupDataClear = Future<void> Function(String groupId, Uint8List secret);

/// Immutable runtime view. [secret] is only given to local service callbacks.
final class LanMeshDaemonConfig {
  const LanMeshDaemonConfig({
    required this.groupId,
    required this.groupName,
    required this.secret,
    required this.actorId,
    required this.enabled,
    required this.managementEnabled,
    required this.modules,
    required this.peers,
  });

  final String groupId, groupName, actorId;
  final Uint8List secret;
  final bool enabled, managementEnabled;
  final Set<MeshModule> modules;
  final List<LanMeshPeer> peers;
}

final class LanMeshPeer {
  const LanMeshPeer({
    required this.host,
    required this.port,
    this.actorId = '',
    this.lastDigest = '',
    this.source = 'manual',
    this.lastSeen = 0,
  });

  final String host, actorId, lastDigest, source;
  final int port, lastSeen;
  String get key => '${host.toLowerCase()}:$port';

  LanMeshPeer copyWith({String? actorId, String? lastDigest, String? source, int? lastSeen}) =>
      LanMeshPeer(
        host: host,
        port: port,
        actorId: actorId ?? this.actorId,
        lastDigest: lastDigest ?? this.lastDigest,
        source: source ?? this.source,
        lastSeen: lastSeen ?? this.lastSeen,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'host': host,
    'port': port,
    if (actorId.isNotEmpty) 'actorId': actorId,
    if (lastDigest.isNotEmpty) 'lastDigest': lastDigest,
    'source': source,
    'lastSeen': lastSeen,
  };
}

final class LanMeshDaemon extends ChangeNotifier
    implements LanMeshManageController {
  LanMeshDaemon({
    required String dataDir,
    required this.deviceId,
    required this.credentials,
    this.allowLoopback = false,
    this.startServices,
    this.stopServices,
    this.fileScan,
    this.syncPeer,
    this.stagingCountsCallback,
    this.clearStagingCallback,
    this.clearGroupDataCallback,
    Duration debounce = const Duration(seconds: 3),
    Duration scanPeriod = const Duration(minutes: 5),
  }) : _profile = File('$dataDir${Platform.pathSeparator}lan-mesh-profile.json') {
    _engine = LanMeshEngine(
      flush: _flush,
      fileScan: _scan,
      startServices: _start,
      stopServices: _stop,
      isIncognito: () => _incognito,
      debounce: debounce,
      scanPeriod: scanPeriod,
    );
  }

  final String deviceId;
  final LanMeshCredentialStore credentials;
  final bool allowLoopback;
  final File _profile;
  final LanMeshDaemonStart? startServices;
  final LanMeshDaemonStop? stopServices, fileScan;
  final LanMeshDaemonSync? syncPeer;
  final LanMeshStagingCounts? stagingCountsCallback;
  final LanMeshDaemonStop? clearStagingCallback;
  final LanMeshGroupDataClear? clearGroupDataCallback;
  late final LanMeshEngine _engine;
  String? _groupId, _groupName, _adminCode, _manageUrl;
  Uint8List? _secret;
  final Set<MeshModule> _modules = {...meshDefaultModules};
  final Map<String, LanMeshPeer> _peers = <String, LanMeshPeer>{};
  final Map<String, String> _receivedDigests = <String, String>{};
  List<MeshPeerCandidate> _candidates = const <MeshPeerCandidate>[];
  bool _enabled = false, _managementEnabled = false;
  bool _incognito = false, _restored = false, _disposed = false;
  bool _syncing = false;
  String? _healthError;
  DateTime? _lastSyncAt;
  int _generation = 0;
  Future<void> _persistTail = Future<void>.value();

  bool get running => _engine.running;
  bool get incognito => _incognito;
  int get generation => _generation;
  bool get enabled => _enabled;
  bool get managementEnabled => _managementEnabled;
  String? get managementCode => _adminCode;
  String? get managementUrl => _manageUrl;
  String? get groupId => _groupId;
  String? get groupName => _groupName;
  Set<MeshModule> get modules => Set<MeshModule>.unmodifiable(_modules);
  List<LanMeshPeer> get peers => List<LanMeshPeer>.unmodifiable(_peers.values);
  List<MeshPeerCandidate> get candidates => List<MeshPeerCandidate>.unmodifiable(_candidates);
  String? get healthError => _healthError;
  DateTime? get lastSyncAt => _lastSyncAt;

  Future<Map<MeshModule, int>> stagingCounts() async =>
      stagingCountsCallback?.call() ?? const <MeshModule, int>{};

  Future<void> clearStaging() => clearStagingCallback?.call() ?? Future<void>.value();

  Future<void> _clearCurrentGroupData(String groupId) async {
    final secret = _secret;
    if (secret == null || clearGroupDataCallback == null) return;
    final copy = Uint8List.fromList(secret);
    try {
      await clearGroupDataCallback!(groupId, copy);
    } finally {
      copy.fillRange(0, copy.length, 0);
    }
  }

  Future<void> restore() async {
    if (_restored || _disposed) return;
    _restored = true;
    try {
      if (!_profile.existsSync()) return;
      final text = await _profile.readAsString();
      if (text.length > 64 * 1024) throw const FormatException('profile too large');
      final raw = jsonDecode(text);
      if (raw is! Map<String, Object?> || raw['version'] != 1) {
        throw const FormatException('invalid profile');
      }
      final id = raw['groupId'];
      if (id is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) {
        final secret = await credentials.loadGroupSecret(id);
        if (secret != null && meshGroupId(secret) == id) {
          _secret = secret;
          _groupId = id;
          _groupName = _normalizeName(raw['groupName']);
        }
      }
      _enabled = raw['enabled'] == true && _secret != null;
      _managementEnabled = raw['managementEnabled'] == true;
      _modules
        ..clear()
        ..addAll(_decodeModules(raw['modules']));
      final peerValues = raw['peers'];
      if (peerValues is List) {
        for (final value in peerValues) {
          final peer = _decodePeer(value);
          if (peer != null) _peers[peer.key] = peer;
        }
      }
      if (_secret == null) {
        _enabled = false;
        _managementEnabled = false;
      }
    } catch (_) {
      _enabled = false;
      _managementEnabled = false;
      _healthError = '网格设置无法读取，网络同步已安全关闭。';
    }
    notifyListeners();
  }

  Future<void> createGroup(String groupName) async {
    _checkAlive();
    final name = _requireName(groupName);
    final secret = Uint8List.fromList(List<int>.generate(32, (_) => Random.secure().nextInt(256)));
    await _replaceGroup(secret, name);
  }

  Future<void> joinGroup(String inviteKey, String groupName) async {
    _checkAlive();
    final name = _requireName(groupName);
    final secret = parseMeshInviteKey(inviteKey);
    if (secret.length != 32) {
      secret.fillRange(0, secret.length, 0);
      throw const MeshException('请填写有效的共享组邀请密钥。');
    }
    await _replaceGroup(secret, name);
  }

  Future<void> _replaceGroup(Uint8List secret, String name) async {
    await restore();
    _generation++;
    final oldId = _groupId;
    final nextId = meshGroupId(secret);
    await _engine.stop();
    if (oldId != null) {
      await clearStaging();
      await _clearCurrentGroupData(oldId);
    }
    _clearRuntimeSecrets();
    try {
      await credentials.saveGroupSecret(nextId, secret);
      _groupId = nextId;
      _groupName = name;
      _secret = Uint8List.fromList(secret);
      _enabled = false;
      _managementEnabled = false;
      _peers.clear();
      _receivedDigests.clear();
      _modules
        ..clear()
        ..addAll(meshDefaultModules);
      await _persist();
      if (oldId != null && oldId != nextId) {
        await credentials.deleteGroupSecret(oldId);
      }
    } finally {
      secret.fillRange(0, secret.length, 0);
    }
    _healthError = null;
    notifyListeners();
  }

  @override
  Future<Map<String, Object?>> invite() async {
    await restore();
    final secret = _secret;
    if (_groupId == null || secret == null) {
      throw const MeshException('请先创建或加入共享组。');
    }
    return <String, Object?>{
      'groupName': _groupName ?? '',
      'groupId': _groupId,
      'inviteKey': base64Url.encode(secret).replaceAll('=', ''),
    };
  }

  Future<void> rotateGroup() async {
    final name = _groupName;
    if (name == null) throw const MeshException('请先创建或加入共享组。');
    await createGroup(name);
  }

  Future<void> leaveGroup() async {
    await restore();
    _generation++;
    final oldId = _groupId;
    await _engine.stop();
    if (oldId != null) {
      await clearStaging();
      await _clearCurrentGroupData(oldId);
    }
    _clearRuntimeSecrets();
    _groupId = null;
    _groupName = null;
    _enabled = false;
    _managementEnabled = false;
    _peers.clear();
    _receivedDigests.clear();
    _modules
      ..clear()
      ..addAll(meshDefaultModules);
    await _persist();
    if (oldId != null) await credentials.deleteGroupSecret(oldId);
    notifyListeners();
  }

  Future<void> save({
    required bool enabled,
    required bool managementEnabled,
    required Iterable<MeshModule> modules,
    bool allowSensitive = false,
  }) async {
    await restore();
    if ((enabled || managementEnabled) && _secret == null) {
      throw const MeshException('请先创建或加入共享组。');
    }
    final selected = <MeshModule>{};
    for (final module in modules) {
      final descriptor = meshModuleDescriptor(module);
      if (descriptor.support == MeshModuleSupport.unsupported ||
          descriptor.support == MeshModuleSupport.pending ||
          descriptor.sensitive && !allowSensitive && !_modules.contains(module)) {
        continue;
      }
      selected.add(module);
    }
    if (enabled && selected.isEmpty) {
      throw const MeshException('至少选择一个当前支持的同步模块。');
    }
    _generation++;
    await _engine.stop();
    _enabled = enabled;
    _managementEnabled = managementEnabled;
    _modules
      ..clear()
      ..addAll(selected);
    await _persist();
    if (_enabled || _managementEnabled) {
      await startDaemon(incognito: _incognito);
    } else {
      await stopDaemon();
    }
    notifyListeners();
  }

  Future<void> startDaemon({bool? incognito}) async {
    await restore();
    if (incognito != null) _incognito = incognito;
    if (_disposed || _incognito || (!_enabled && !_managementEnabled) || _secret == null) {
      await stopDaemon();
      return;
    }
    _adminCode = _managementEnabled ? _adminCode ?? _newAccessCode() : null;
    await _engine.start(incognito: _incognito);
    notifyListeners();
  }

  Future<void> stopDaemon() async {
    _generation++;
    await _engine.stop();
    _adminCode = null;
    _manageUrl = null;
    notifyListeners();
  }

  void onLocalMutation({bool fromLanMesh = false}) =>
      _engine.onLocalMutation(fromLanMesh: fromLanMesh);

  Future<void> onIncognitoChanged(bool incognito) async {
    _incognito = incognito;
    if (incognito) {
      await stopDaemon();
    } else if (_enabled || _managementEnabled) {
      await startDaemon();
    }
  }

  Future<void> onAppLifecycleChanged(MeshEngineLifecycle lifecycle) =>
      lifecycle == MeshEngineLifecycle.detached
      ? stopDaemon()
      : _engine.onAppLifecycleChanged(lifecycle);

  void setManagementUrl(String? url) {
    if (url != null) {
      final uri = Uri.tryParse(url);
      final address = uri == null ? null : InternetAddress.tryParse(uri.host);
      if (uri == null || uri.scheme != 'http' || address == null ||
          !isPrivateMeshAddress(address, allowLoopback: allowLoopback) || uri.path != '/manage.html' ||
          uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
        return;
      }
    }
    _manageUrl = url;
    notifyListeners();
  }

  void updateCandidates(List<MeshPeerCandidate> candidates) {
    _candidates = List<MeshPeerCandidate>.unmodifiable(candidates);
    notifyListeners();
  }

  void addPeer(String host, int port, {String actorId = '', String source = 'manual'}) {
    final address = InternetAddress.tryParse(host);
    if (address == null || !isPrivateMeshAddress(address, allowLoopback: allowLoopback) || port < 1 || port > 65535 ||
        actorId.isNotEmpty && !isMeshId(actorId) || !const {'manual', 'udp', 'mdns'}.contains(source)) {
      throw ArgumentError.value('$host:$port', 'peer', 'Expected a private literal endpoint');
    }
    final peer = LanMeshPeer(host: address.address, port: port, actorId: actorId, source: source, lastSeen: DateTime.now().millisecondsSinceEpoch);
    _peers[peer.key] = peer;
    unawaited(_persist());
    notifyListeners();
  }

  Future<void> removePeer(String host, int port) async {
    _peers.remove('${host.toLowerCase()}:$port');
    await _persist();
    notifyListeners();
  }

  Future<void> syncNow() async {
    await restore();
    if (!_enabled || _secret == null || syncPeer == null) return;
    await _flush();
  }

  Future<void> _flush() async {
    final batch = _generation;
    bool current() =>
        !_disposed && running && _enabled && !_incognito && batch == _generation;
    if (!current() || _secret == null || syncPeer == null || _syncing) return;
    _syncing = true;
    try {
      final config = _runtimeConfig();
      for (final peer in List<LanMeshPeer>.of(_peers.values)) {
        if (!current()) return;
        if (!_peers.containsKey(peer.key)) continue;
        try {
          final result = await syncPeer!(config, peer);
          if (!current()) return;
          _lastSyncAt = DateTime.now();
          _healthError = null;
          if ((result.received > 0 || result.offered > 0) &&
              _peers.containsKey(peer.key)) {
            final now = _lastSyncAt;
            _peers[peer.key] = peer.copyWith(lastSeen: now!.millisecondsSinceEpoch);
          }
        } catch (_) {
          if (!current()) return;
          _healthError = '最近一次局域网同步未完成。';
        }
      }
      await _persist();
    } finally {
      _syncing = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> onAuthenticatedPeer(String actorId, InternetAddress address, int port) async {
    if (!isMeshId(actorId) || !isPrivateMeshAddress(address, allowLoopback: allowLoopback) || port < 1 || port > 65535) {
      return;
    }
    addPeer(address.address, port, actorId: actorId, source: 'udp');
  }

  Future<void> onPeerNotify(String actorId, InternetAddress address, int port, String digest) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) || !isMeshId(actorId) ||
        !isPrivateMeshAddress(address, allowLoopback: allowLoopback) || port < 1 || port > 65535 || !_enabled) {
      return;
    }
    if (_incognito || _disposed) return;
    final peerKey = '${address.address.toLowerCase()}:$port';
    final peer = _peers[peerKey] ?? LanMeshPeer(host: address.address, port: port, actorId: actorId, source: 'udp');
    if (peer.actorId.isNotEmpty && peer.actorId != actorId) return;
    if (peer.lastDigest == digest || _receivedDigests[actorId] == digest) return;
    _receivedDigests[actorId] = digest;
    _peers[peer.key] = peer.copyWith(actorId: actorId, lastDigest: digest, lastSeen: DateTime.now().millisecondsSinceEpoch);
    await _persist();
    await syncNow();
  }

  @override
  Map<String, Object?> snapshot() => <String, Object?>{
    'enabled': _enabled,
    'managementEnabled': _managementEnabled,
    'groupName': _groupName ?? '',
    'groupId': _groupId ?? '',
    'modules': _modules.map((module) => module.name).toList()..sort(),
    'availableModules': [
      for (final descriptor in meshModuleDescriptors.values)
        if (descriptor.support == MeshModuleSupport.mapped || descriptor.support == MeshModuleSupport.optIn)
          descriptor.module.name,
    ],
    'peers': [for (final peer in _peers.values) peer.toJson()],
    'candidates': [
      for (final candidate in _candidates)
        <String, Object?>{'host': candidate.host, 'port': candidate.port, 'actorHash': candidate.actorHash, 'source': candidate.source},
    ],
    'running': running,
    'health': _healthError ?? 'ok',
    if (_lastSyncAt != null) 'lastSyncAt': _lastSyncAt!.toIso8601String(),
    if (_manageUrl != null) 'manageUrl': _manageUrl,
  };

  @override
  Future<Map<String, Object?>> action(String action, Map<String, String> form) async {
    switch (action) {
      case 'create':
        await createGroup(form['groupName'] ?? '');
      case 'join':
        await joinGroup(form['inviteKey'] ?? '', form['groupName'] ?? '');
      case 'rotate':
        await rotateGroup();
      case 'leave':
        await leaveGroup();
      case 'save':
        final requested = (form['modules'] ?? '').split(',').where((value) => value.isNotEmpty).map((name) => MeshModule.values.where((module) => module.name == name).firstOrNull).whereType<MeshModule>();
        await save(
          enabled: form['enabled'] == 'true',
          managementEnabled: form['managementEnabled'] == 'true',
          modules: requested,
          // Web callers may preserve an existing native opt-in but cannot add one.
          allowSensitive: false,
        );
      case 'sync':
        await syncNow();
      case 'peer':
        final port = int.tryParse(form['port'] ?? '');
        if (port == null) throw const FormatException('Invalid peer');
        addPeer(form['host'] ?? '', port);
      default:
        throw const FormatException('Invalid action');
    }
    return snapshot();
  }

  Future<void> _start() async {
    final secret = _secret;
    if (_disposed || _incognito || secret == null || (!_enabled && !_managementEnabled)) return;
    _adminCode = _managementEnabled ? _adminCode ?? _newAccessCode() : null;
    try {
      await startServices?.call(_runtimeConfig(), _adminCode);
    } catch (_) {
      _healthError = '局域网服务无法启动。';
      await stopServices?.call();
      rethrow;
    }
  }

  Future<void> _stop() async {
    _adminCode = null;
    _manageUrl = null;
    await stopServices?.call();
  }

  Future<void> _scan() async {
    if (_enabled && !_incognito) await fileScan?.call();
  }

  LanMeshDaemonConfig _runtimeConfig() {
    final secret = _secret;
    final groupId = _groupId;
    if (secret == null || groupId == null) throw const MeshException('请先创建或加入共享组。');
    return LanMeshDaemonConfig(
      groupId: groupId,
      groupName: _groupName ?? '',
      secret: Uint8List.fromList(secret),
      actorId: meshOperationId(
        'pc',
        'actor',
        Hmac(sha256, secret).convert(utf8.encode('webhtv-pc/mesh/actor/v1:$deviceId')).bytes,
        0,
      ),
      enabled: _enabled,
      managementEnabled: _managementEnabled,
      modules: Set<MeshModule>.unmodifiable(_modules),
      peers: List<LanMeshPeer>.unmodifiable(_peers.values),
    );
  }

  Future<void> _persist() {
    final payload = <String, Object?>{
      'version': 1,
      'enabled': _enabled,
      'managementEnabled': _managementEnabled,
      if (_groupId != null) 'groupId': _groupId,
      if (_groupName != null) 'groupName': _groupName,
      'modules': _modules.map((module) => module.name).toList()..sort(),
      'peers': [for (final peer in _peers.values) peer.toJson()],
    };
    final write = _persistTail.catchError((Object _) {}).then((_) async {
      await _profile.parent.create(recursive: true);
      final tmp = File('${_profile.path}.tmp');
      await tmp.writeAsString(jsonEncode(payload), flush: true);
      SyncCoordinator.replaceFileSync(tmp, _profile);
    });
    _persistTail = write;
    return write;
  }

  List<MeshModule> _decodeModules(Object? value) {
    if (value is! List) return meshDefaultModules.toList();
    final decoded = <MeshModule>[];
    for (final name in value) {
      if (name is! String) continue;
      final module = MeshModule.values.where((item) => item.name == name).firstOrNull;
      if (module == null) continue;
      final descriptor = meshModuleDescriptor(module);
      if (descriptor.support == MeshModuleSupport.mapped || descriptor.support == MeshModuleSupport.optIn) decoded.add(module);
    }
    return decoded.isEmpty ? meshDefaultModules.toList() : decoded;
  }

  LanMeshPeer? _decodePeer(Object? value) {
    if (value is! Map<String, Object?>) return null;
    final host = value['host'], port = value['port'];
    if (host is! String || port is! int) return null;
    final address = InternetAddress.tryParse(host);
    final actor = value['actorId'] is String ? value['actorId'] as String : '';
    final digest = value['lastDigest'] is String ? value['lastDigest'] as String : '';
    final source = value['source'] is String ? value['source'] as String : 'manual';
    if (address == null || !isPrivateMeshAddress(address, allowLoopback: allowLoopback) || port < 1 || port > 65535 ||
        actor.isNotEmpty && !isMeshId(actor) || digest.isNotEmpty && !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        !const {'manual', 'udp', 'mdns'}.contains(source)) {
      return null;
    }
    return LanMeshPeer(host: address.address, port: port, actorId: actor, lastDigest: digest, source: source, lastSeen: value['lastSeen'] is int ? value['lastSeen'] as int : 0);
  }

  String? _normalizeName(Object? value) {
    if (value is! String) return null;
    final name = value.trim();
    if (name.isEmpty || name.length > 64 || name.contains(RegExp(r'[\x00-\x1f]'))) return null;
    return name;
  }

  String _requireName(String value) {
    final name = _normalizeName(value);
    if (name == null) throw const MeshException('请输入 1 到 64 个字符的共享组名称。');
    return name;
  }

  String _newAccessCode() {
    final random = Random.secure();
    return List<int>.generate(8, (_) => random.nextInt(10)).join();
  }

  void _clearRuntimeSecrets() {
    _secret?.fillRange(0, _secret!.length, 0);
    _secret = null;
    _adminCode = null;
    _manageUrl = null;
  }

  void _checkAlive() {
    if (_disposed) throw StateError('LAN Mesh daemon is disposed');
  }

  Future<void> disposeAsync() async {
    if (_disposed) return;
    _disposed = true;
    await _engine.stop();
    _clearRuntimeSecrets();
    super.dispose();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _clearRuntimeSecrets();
    unawaited(_engine.stop());
    super.dispose();
  }
}
