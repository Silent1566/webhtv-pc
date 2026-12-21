import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart' as pc;

import '../core/lan_mesh.dart';
import '../core/lan_mesh_codec.dart';
import '../core/lan_mesh_identity.dart' show meshGroupId;
import '../core/lan_mesh_records.dart';
import '../core/sync_coordinator.dart';
import 'lan_mesh_credential_store.dart';
import 'lan_mesh_portable_codec.dart';

const meshMaxPeers = 64;
const meshObjectCacheCap = 512 * 1024 * 1024;
const meshMaxFileObject = 1024 * 1024 * 1024;
const _journalSchema = 1;
const _invalidJournal = MeshException('LAN Mesh replica journal is invalid');
const _invalidIndex = MeshException('LAN Mesh file grant is invalid');

final class MeshStoredPeer {
  const MeshStoredPeer({
    required this.actorId,
    required this.host,
    required this.port,
    required this.groupId,
    required this.trusted,
    required this.lastSeen,
    this.name = '',
  });
  final String actorId, host, groupId, name;
  final int port, lastSeen;
  final bool trusted;
  Map<String, Object?> toJson() => {
    'actorId': actorId,
    'host': host,
    'port': port,
    'groupId': groupId,
    'trusted': trusted,
    'lastSeen': lastSeen,
    'name': name,
  };
  static MeshStoredPeer? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    if (!_exactKeys(value, const {
      'actorId',
      'host',
      'port',
      'groupId',
      'trusted',
      'lastSeen',
      'name',
    })) {
      return null;
    }
    final actor = value['actorId'],
        host = value['host'],
        group = value['groupId'],
        name = value['name'] ?? '';
    final port = value['port'],
        seen = value['lastSeen'],
        trusted = value['trusted'];
    final ip = host is String ? InternetAddress.tryParse(host) : null;
    if (actor is! String ||
        !isMeshId(actor) ||
        ip == null ||
        !_private(ip) ||
        group is! String ||
        !RegExp(r'^[0-9a-f]{16}$').hasMatch(group) ||
        port is! int ||
        port < 1 ||
        port > 65535 ||
        seen is! int ||
        seen < 0 ||
        trusted is! bool ||
        name is! String ||
        name.length > 128) {
      return null;
    }
    return MeshStoredPeer(
      actorId: actor,
      host: host,
      port: port,
      groupId: group,
      trusted: trusted,
      lastSeen: seen,
      name: name,
    );
  }
}

final class MeshReplicaJournal {
  const MeshReplicaJournal({
    required this.actorId,
    required this.sequence,
    required this.clocks,
    required this.completedModules,
    this.groupId,
    this.frontiers = const {},
    this.historyDeletes = const {},
    this.objects = const {},
    this.sourceBindings = const {},
    this.recordBindings = const {},
    this.localTombstones = const {},
  });
  final String actorId;
  final String? groupId;
  final int sequence;
  final Map<String, int> clocks;
  final Map<String, List<Map<String, Object?>>> frontiers;
  final Map<String, Map<String, Object?>> historyDeletes;

  /// Sanitized, nonsensitive portable bytes only. Login payloads are stored
  /// exclusively through the system secure backend, never in this document.
  final Map<String, String> objects;
  final Map<String, List<String>> sourceBindings;
  final Map<String, String> recordBindings;
  final Set<String> localTombstones;
  final Set<MeshModule> completedModules;
  Map<String, Object?> toJson() => {
    'schema': _journalSchema,
    'groupId': groupId,
    'actorId': actorId,
    'sequence': sequence,
    'clocks': clocks,
    'completedModules': completedModules.map((m) => m.name).toList()..sort(),
    'frontiers': frontiers,
    'historyDeletes': historyDeletes,
    'objects': objects,
    'sourceBindings': sourceBindings,
    'recordBindings': recordBindings,
    'localTombstones': localTombstones.toList()..sort(),
  };
  static MeshReplicaJournal? fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        !_exactKeys(value, const {
          'schema',
          'groupId',
          'actorId',
          'sequence',
          'clocks',
          'completedModules',
          'frontiers',
          'historyDeletes',
          'objects',
          'sourceBindings',
          'recordBindings',
          'localTombstones',
        })) {
      return null;
    }
    if (value['schema'] != _journalSchema) return null;
    final group = value['groupId'];
    if (group != null &&
        (group is! String || !RegExp(r'^[0-9a-f]{16}$').hasMatch(group))) {
      return null;
    }
    final actor = value['actorId'],
        sequence = value['sequence'],
        clocks = value['clocks'];
    if (actor is! String ||
        !isMeshId(actor) ||
        sequence is! int ||
        sequence < 0 ||
        sequence > meshMaxCounter ||
        clocks is! Map<String, dynamic> ||
        clocks.length > 32) {
      return null;
    }
    final clockMap = <String, int>{};
    for (final entry in clocks.entries) {
      if (!isMeshId(entry.key) ||
          entry.value is! int ||
          (entry.value as int) <= 0 ||
          (entry.value as int) > meshMaxCounter) {
        return null;
      }
      clockMap[entry.key] = entry.value as int;
    }
    final modules = <MeshModule>{};
    final names = value['completedModules'];
    if (names is! List || names.length > MeshModule.values.length) return null;
    for (final name in names) {
      if (name is! String) return null;
      final module = _moduleByName(name);
      if (module == null || !modules.add(module)) return null;
    }
    final frontiers = <String, List<Map<String, Object?>>>{};
    final rawFrontiers = value['frontiers'];
    final versionIds = <String>{};
    if (rawFrontiers is! Map<String, dynamic> || rawFrontiers.length > 24000) {
      return null;
    }
    for (final entry in rawFrontiers.entries) {
      final scope = _parseFrontierScope(entry.key);
      if (scope == null ||
          entry.value is! List ||
          (entry.value as List).isEmpty ||
          (entry.value as List).length > 16 ||
          scope.module.recordLike && (entry.value as List).length != 1) {
        return null;
      }
      final versions = <Map<String, Object?>>[];
      String? previousId;
      for (final item in entry.value as List) {
        final version = meshVersionFromJournal(item);
        if (version == null ||
            !versionIds.add(version.id) ||
            previousId != null && previousId.compareTo(version.id) >= 0) {
          return null;
        }
        previousId = version.id;
        versions.add(meshVersionJournalJson(version));
      }
      frontiers[entry.key] = List.unmodifiable(versions);
    }
    final deletes = <String, Map<String, Object?>>{};
    final rawDeletes = value['historyDeletes'];
    if (rawDeletes is! Map<String, dynamic> || rawDeletes.length > 24000) {
      return null;
    }
    for (final entry in rawDeletes.entries) {
      final event = _historyDeletionFromJournal(entry.value);
      if (event == null ||
          entry.key != meshHistoryDeleteScopeKey(event.sourceId, event.id)) {
        return null;
      }
      deletes[entry.key] = meshHistoryDeletionJournalJson(event);
    }
    final objects = <String, String>{};
    final rawObjects = value['objects'];
    if (rawObjects is! Map<String, dynamic> ||
        rawObjects.length > 24000 ||
        group == null && rawObjects.isNotEmpty) {
      return null;
    }
    var payloadTotal = 0;
    for (final row in rawObjects.entries) {
      if (!isMeshId(row.key) ||
          row.value is! String ||
          (row.value as String).length > meshPortableMaxObject * 2) {
        return null;
      }
      Uint8List bytes;
      try {
        bytes = Uint8List.fromList(base64Decode(row.value as String));
      } on FormatException {
        return null;
      }
      payloadTotal += bytes.length;
      if (payloadTotal > 8 * 1024 * 1024 || base64Encode(bytes) != row.value) {
        return null;
      }
      final grant = _findJournalVersion(frontiers, row.key);
      if (grant == null ||
          grant.module == MeshModule.loginState ||
          grant.version.deleted ||
          bytes.length != grant.version.size ||
          !_constant(sha256.convert(bytes).bytes, grant.version.hash!)) {
        return null;
      }
      final projected = meshPortableProject(grant.key, grant.module, bytes);
      if (projected == null || !_constant(projected.bytes, bytes)) return null;
      objects[row.key] = row.value as String;
    }
    final rawSourceBindings = value['sourceBindings'],
        rawRecordBindings = value['recordBindings'];
    if (rawSourceBindings is! Map<String, dynamic> ||
        rawSourceBindings.length > 24000 ||
        rawRecordBindings is! Map<String, dynamic> ||
        rawRecordBindings.length > 24000) {
      return null;
    }
    final sourceBindings = <String, List<String>>{};
    for (final row in rawSourceBindings.entries) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(row.key) ||
          row.value is! List ||
          (row.value as List).isEmpty ||
          (row.value as List).length > meshMaxItems ||
          (row.value as List).any((id) => id is! String || !isMeshId(id)) ||
          (row.value as List).toSet().length != (row.value as List).length) {
        return null;
      }
      sourceBindings[row.key] = List<String>.unmodifiable(
        (row.value as List).cast<String>()..sort(),
      );
    }
    final recordBindings = <String, String>{};
    for (final row in rawRecordBindings.entries) {
      final scope = _parseFrontierScope(row.key);
      if (scope == null ||
          !scope.module.recordLike ||
          !frontiers.containsKey(row.key) ||
          row.value is! String) {
        return null;
      }
      try {
        final logical = jsonDecode(row.value as String);
        if (logical is! List ||
            logical.length != 3 ||
            logical[0] != scope.module.name ||
            logical[1] is! String ||
            logical[2] is! String ||
            !isSafeMeshIdentifier(logical[1] as String) ||
            !isSafeMeshIdentifier(logical[2] as String) ||
            jsonEncode(logical) != row.value) {
          return null;
        }
      } catch (_) {
        return null;
      }
      recordBindings[row.key] = row.value as String;
    }
    final rawLocalTombstones = value['localTombstones'];
    if (rawLocalTombstones is! List ||
        rawLocalTombstones.length > meshMaxItems) {
      return null;
    }
    final localTombstones = <String>{};
    String? previousTombstone;
    for (final key in rawLocalTombstones) {
      if (key is! String ||
          previousTombstone != null && previousTombstone.compareTo(key) >= 0) {
        return null;
      }
      final scope = _parseFrontierScope(key);
      final versions = frontiers[key];
      if (scope == null ||
          scope.module != MeshModule.keep ||
          !recordBindings.containsKey(key) ||
          versions == null ||
          versions.length != 1) {
        return null;
      }
      final version = meshVersionFromJournal(versions.single);
      if (version == null ||
          !version.deleted ||
          version.id !=
              meshOperationId(
                actor,
                'keep-removed:$key',
                Uint8List(32),
                version.modifiedAt,
              )) {
        return null;
      }
      previousTombstone = key;
      localTombstones.add(key);
    }
    return MeshReplicaJournal(
      actorId: actor,
      groupId: group as String?,
      sequence: sequence,
      clocks: Map.unmodifiable(clockMap),
      completedModules: Set.unmodifiable(modules),
      frontiers: Map.unmodifiable(frontiers),
      historyDeletes: Map.unmodifiable(deletes),
      objects: Map.unmodifiable(objects),
      sourceBindings: Map.unmodifiable(sourceBindings),
      recordBindings: Map.unmodifiable(recordBindings),
      localTombstones: Set.unmodifiable(localTombstones),
    );
  }
}

Map<String, Object?> meshVersionJournalJson(MeshVersion version) => {
  'id': version.id,
  'clock': version.clock,
  'modifiedAt': version.modifiedAt,
  'size': version.size,
  'hash': version.hash == null ? null : base64Url.encode(version.hash!),
  'file': version.file,
};

MeshVersion? meshVersionFromJournal(Object? value) {
  if (value is! Map<String, dynamic> ||
      !_exactKeys(value, const {
        'id',
        'clock',
        'modifiedAt',
        'size',
        'hash',
        'file',
      })) {
    return null;
  }
  final id = value['id'],
      clock = value['clock'],
      modifiedAt = value['modifiedAt'],
      size = value['size'],
      rawHash = value['hash'],
      file = value['file'];
  if (id is! String ||
      !isMeshId(id) ||
      clock is! Map<String, dynamic> ||
      clock.length > 32 ||
      modifiedAt is! int ||
      size is! int ||
      file is! bool) {
    return null;
  }
  final clocks = <String, int>{};
  for (final entry in clock.entries) {
    if (!isMeshId(entry.key) || entry.value is! int) return null;
    clocks[entry.key] = entry.value as int;
  }
  Uint8List? hash;
  if (rawHash != null) {
    if (rawHash is! String) return null;
    try {
      hash = Uint8List.fromList(base64Url.decode(rawHash));
    } on FormatException {
      return null;
    }
    if (hash.length != 32 || base64Url.encode(hash) != rawHash) return null;
  }
  final version = MeshVersion(
    id: id,
    clock: Map.unmodifiable(clocks),
    modifiedAt: modifiedAt,
    size: size,
    hash: hash,
    file: file,
  );
  if (version.clock.isEmpty ||
      !version.clock.values.every(
        (counter) => counter > 0 && counter <= meshMaxCounter,
      ) ||
      version.modifiedAt < 0 ||
      version.modifiedAt > meshMaxCounter ||
      version.size < 0) {
    return null;
  }
  if (version.deleted) {
    return !version.file && version.size == 0 ? version : null;
  }
  return hash?.length == 32 &&
          version.size <= (version.file ? meshMaxFileObject : 8 * 1024 * 1024)
      ? version
      : null;
}

String meshFrontierScopeKey(
  MeshModule module,
  String sourceScope,
  String key,
) => jsonEncode([module.name, sourceScope, key]);
String meshHistoryDeleteScopeKey(String sourceId, String eventId) =>
    jsonEncode([sourceId, eventId]);

Map<String, Object?> meshHistoryDeletionJournalJson(
  MeshHistoryDeletion event,
) => {
  'id': event.id,
  'sourceId': event.sourceId,
  'configType': event.configType,
  'scope': event.scope,
  'historyKey': event.historyKey,
  'siteKey': event.siteKey,
  'vodId': event.vodId,
  'deletedAt': event.deletedAt,
};

MeshHistoryDeletion? _historyDeletionFromJournal(Object? value) {
  if (value is! Map<String, dynamic> ||
      !_exactKeys(value, const {
        'id',
        'sourceId',
        'configType',
        'scope',
        'historyKey',
        'siteKey',
        'vodId',
        'deletedAt',
      })) {
    return null;
  }
  final id = value['id'],
      sourceId = value['sourceId'],
      configType = value['configType'],
      scope = value['scope'],
      historyKey = value['historyKey'],
      siteKey = value['siteKey'],
      vodId = value['vodId'],
      deletedAt = value['deletedAt'];
  if (id is! String ||
      sourceId is! String ||
      configType is! int ||
      scope is! String ||
      historyKey is! String ||
      siteKey is! String ||
      vodId is! String ||
      deletedAt is! int) {
    return null;
  }
  final event = MeshHistoryDeletion(
    id: id,
    sourceId: sourceId,
    configType: configType,
    scope: scope,
    historyKey: historyKey,
    siteKey: siteKey,
    vodId: vodId,
    deletedAt: deletedAt,
  );
  return isValidMeshHistoryDeletion(event) ? event : null;
}

MeshHistoryDeletion? meshHistoryDeletionFromJournal(Object? value) =>
    _historyDeletionFromJournal(value);

({MeshModule module, String source, String key})? _parseFrontierScope(
  String raw,
) {
  try {
    final value = jsonDecode(raw);
    if (value is! List ||
        value.length != 3 ||
        value[0] is! String ||
        value[1] is! String ||
        value[2] is! String ||
        value[1].isEmpty ||
        value[1].length > 128 ||
        value[2].isEmpty ||
        value[2].length > 8192 ||
        jsonEncode(value) != raw) {
      return null;
    }
    final module = _moduleByName(value[0] as String);
    if (module == null) return null;
    return (
      module: module,
      source: value[1] as String,
      key: value[2] as String,
    );
  } catch (_) {
    return null;
  }
}

MeshModule? _moduleByName(String name) {
  for (final module in MeshModule.values) {
    if (module.name == name) return module;
  }
  return null;
}

bool _exactKeys(Map<dynamic, dynamic> value, Set<String> keys) =>
    value.keys.every((key) => key is String && keys.contains(key)) &&
    value.length == keys.length;

({MeshModule module, String key, MeshVersion version})? _findJournalVersion(
  Map<String, List<Map<String, Object?>>> frontiers,
  String versionId,
) {
  for (final row in frontiers.entries) {
    final scope = _parseFrontierScope(row.key);
    if (scope == null) return null;
    for (final raw in row.value) {
      final version = meshVersionFromJournal(raw);
      if (version != null && version.id == versionId) {
        return (module: scope.module, key: scope.key, version: version);
      }
    }
  }
  return null;
}

final class _SecureReplicaBackend implements MeshCredentialBackend {
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Durable metadata and verified content cache; no caller-selected path reaches disk.
final class LanMeshReplicaStore {
  LanMeshReplicaStore({
    required String dataDir,
    String? profileScope,
    List<int>? groupSecret,
    int cacheCap = meshObjectCacheCap,
    MeshCredentialBackend? secureBackend,
  }) : _root = Directory(p.join(dataDir, 'lan_mesh')),
       _profileScope = p.normalize(p.absolute(profileScope ?? dataDir)),
       _secret = groupSecret == null ? null : Uint8List.fromList(groupSecret),
       _cacheCap = cacheCap,
       secureBackend = secureBackend ?? _SecureReplicaBackend() {
    if (_secret != null && _secret.length != 32) {
      throw ArgumentError.value(
        _secret.length,
        'groupSecret',
        'Expected 256-bit key',
      );
    }
    if (_cacheCap < 1 || _cacheCap > meshMaxFileObject) {
      throw ArgumentError.value(
        cacheCap,
        'cacheCap',
        'Expected a positive bounded cache size',
      );
    }
  }
  final Directory _root;
  final String _profileScope;
  final Uint8List? _secret;
  final MeshCredentialBackend secureBackend;
  final int _cacheCap;
  final Map<String, int> _pins = {};
  Future<void> _cacheTail = Future<void>.value();
  String? get groupId => _secret == null ? null : meshGroupId(_secret);
  File get _peerFile => File(p.join(_root.path, 'lan-mesh-peers.json'));
  File get _journalFile => File(p.join(_root.path, 'lan-mesh-replica.json'));
  Directory get objectDirectory => Directory(p.join(_root.path, 'objects'));
  void dispose() {
    _pins.clear();
    _secret?.fillRange(0, _secret.length, 0);
  }

  Future<void> _ensure() async {
    if (!_root.existsSync()) await _root.create(recursive: true);
    if (!objectDirectory.existsSync()) {
      await objectDirectory.create(recursive: true);
    }
  }

  Future<void> savePeers(List<MeshStoredPeer> peers) async {
    if (peers.length > meshMaxPeers) {
      throw const MeshException('LAN Mesh peer store is full');
    }
    final ids = <String>{};
    for (final peer in peers) {
      if (!ids.add('${peer.groupId}:${peer.actorId}')) {
        throw const MeshException('Duplicate LAN Mesh peer');
      }
    }
    await _atomicWrite(
      _peerFile,
      utf8.encode(jsonEncode(peers.map((peer) => peer.toJson()).toList())),
    );
  }

  Future<List<MeshStoredPeer>> loadPeers() async {
    if (!_peerFile.existsSync()) return const [];
    try {
      final bytes = await _peerFile.readAsBytes();
      if (bytes.length > 1024 * 1024) throw _invalidJournal;
      final parsed = jsonDecode(utf8.decode(bytes));
      if (parsed is! List || parsed.length > meshMaxPeers) {
        throw _invalidJournal;
      }
      final result = <MeshStoredPeer>[];
      for (final row in parsed) {
        final peer = MeshStoredPeer.fromJson(row);
        if (peer == null) throw _invalidJournal;
        result.add(peer);
      }
      final ids = result
          .map((peer) => '${peer.groupId}:${peer.actorId}')
          .toSet();
      if (ids.length != result.length) throw _invalidJournal;
      return List.unmodifiable(result);
    } catch (_) {
      throw _invalidJournal;
    }
  }

  Future<void> saveJournal(MeshReplicaJournal journal) async {
    if (journal.groupId != groupId ||
        MeshReplicaJournal.fromJson(journal.toJson()) == null) {
      throw _invalidJournal;
    }
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(journal.toJson())));
    if (bytes.length > 16 * 1024 * 1024) throw _invalidJournal;
    final stored = _secret == null
        ? Uint8List.fromList([0, ...bytes])
        : _encrypt(bytes, _secret);
    await _atomicWrite(_journalFile, stored);
  }

  Future<MeshReplicaJournal?> loadJournal() async {
    if (!_journalFile.existsSync()) return null;
    try {
      final bytes = await _journalFile.readAsBytes();
      if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024 + 64) {
        throw _invalidJournal;
      }
      final Uint8List plain;
      if (bytes[0] == 0) {
        if (_secret != null) throw _invalidJournal;
        plain = Uint8List.sublistView(bytes, 1);
      } else {
        if (_secret == null || bytes[0] != 1) throw _invalidJournal;
        plain = _decrypt(bytes, _secret);
      }
      if (plain.length > 16 * 1024 * 1024) throw _invalidJournal;
      final journal = MeshReplicaJournal.fromJson(
        jsonDecode(utf8.decode(plain)),
      );
      if (journal == null || journal.groupId != groupId) throw _invalidJournal;
      return journal;
    } catch (_) {
      throw _invalidJournal;
    }
  }

  String get _sensitiveKey =>
      'lan_mesh.replica.login.v1.${sha256.convert(utf8.encode(_profileScope))}.$groupId';

  Future<Map<String, Uint8List>> loadSensitiveObjects(
    MeshReplicaJournal journal,
  ) async {
    if (groupId == null) return const {};
    final raw = await secureBackend.read(_sensitiveKey);
    if (raw == null) return const {};
    try {
      if (raw.length > 128 * 1024) throw _invalidJournal;
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic> || parsed.length > 64) {
        throw _invalidJournal;
      }
      final result = <String, Uint8List>{};
      for (final row in parsed.entries) {
        if (row.value is! String ||
            (row.value as String).length > meshPortableMaxObject * 2) {
          throw _invalidJournal;
        }
        final grant = _findJournalVersion(journal.frontiers, row.key);
        if (grant == null) continue; // An uncommitted secure write is inert.
        final bytes = Uint8List.fromList(base64Decode(row.value as String));
        if (grant.module != MeshModule.loginState ||
            grant.version.deleted ||
            bytes.length != grant.version.size ||
            !_constant(sha256.convert(bytes).bytes, grant.version.hash!)) {
          throw _invalidJournal;
        }
        final projected = meshPortableProject(grant.key, grant.module, bytes);
        if (projected == null || !_constant(projected.bytes, bytes)) {
          throw _invalidJournal;
        }
        result[row.key] = bytes;
      }
      return result;
    } catch (_) {
      throw _invalidJournal;
    }
  }

  Future<void> saveSensitiveObjects(
    MeshReplicaJournal journal,
    Map<String, Uint8List> objects,
  ) async {
    if (groupId == null) {
      if (objects.isNotEmpty) throw _invalidJournal;
      return;
    }
    final values = <String, String>{};
    for (final row in objects.entries) {
      final grant = _findJournalVersion(journal.frontiers, row.key);
      if (grant == null ||
          grant.module != MeshModule.loginState ||
          grant.version.deleted ||
          row.value.length != grant.version.size ||
          !_constant(sha256.convert(row.value).bytes, grant.version.hash!)) {
        throw _invalidJournal;
      }
      final projected = meshPortableProject(grant.key, grant.module, row.value);
      if (projected == null || !_constant(projected.bytes, row.value)) {
        throw _invalidJournal;
      }
      values[row.key] = base64Encode(row.value);
    }
    final text = jsonEncode(values);
    if (values.length > 64 || text.length > 128 * 1024) throw _invalidJournal;
    if (values.isEmpty) {
      await secureBackend.delete(_sensitiveKey);
    } else {
      await secureBackend.write(_sensitiveKey, text);
    }
  }

  Future<void> clearJournal() async {
    if (groupId != null) await secureBackend.delete(_sensitiveKey);
    if (_journalFile.existsSync()) await _journalFile.delete();
  }

  Future<void> putObject(
    Stream<List<int>> source, {
    required List<int> expectedHash,
    required int maxSize,
  }) => _cacheSerialize(() async {
    if (expectedHash.length != 32 ||
        maxSize < 0 ||
        maxSize > meshMaxFileObject) {
      throw const MeshException('LAN Mesh object limit exceeded');
    }
    await _ensure();
    final hex = _hex(expectedHash);
    final target = File(p.join(objectDirectory.path, '$hex.obj'));
    final temp = File(
      p.join(
        objectDirectory.path,
        '.$hex.${DateTime.now().microsecondsSinceEpoch}.part',
      ),
    );
    final sink = temp.openWrite();
    final accumulator = _DigestSink();
    final hashSink = sha256.startChunkedConversion(accumulator);
    var size = 0;
    try {
      await for (final chunk in source) {
        size += chunk.length;
        if (size > maxSize) {
          throw const MeshException('LAN Mesh object is too large');
        }
        sink.add(chunk);
        hashSink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      hashSink.close();
      if (size > maxSize ||
          !_constant(accumulator.value!.bytes, expectedHash)) {
        throw const MeshException('LAN Mesh object hash does not match index');
      }
      if (size > _cacheCap) {
        throw const MeshException(
          'LAN Mesh object exceeds available cache capacity',
        );
      }
      if (target.existsSync()) {
        final currentSize = target.lengthSync();
        if (currentSize == size && await _fileMatches(target, expectedHash)) {
          await temp.delete();
          return;
        }
        if (_pins.containsKey(hex)) {
          throw const MeshException(
            'Pinned LAN Mesh object cannot be replaced',
          );
        }
      }
      final current = objectDirectory
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.obj'))
          .toList();
      var retained =
          current.fold<int>(0, (sum, file) => sum + file.lengthSync()) -
          (target.existsSync() ? target.lengthSync() : 0);
      final evict = <File>[];
      final candidates =
          current
              .where(
                (file) =>
                    file.path != target.path &&
                    !_pins.containsKey(p.basenameWithoutExtension(file.path)),
              )
              .toList()
            ..sort(
              (a, b) => a.statSync().modified.compareTo(b.statSync().modified),
            );
      for (final file in candidates) {
        if (retained + size <= _cacheCap) break;
        retained -= file.lengthSync();
        evict.add(file);
      }
      if (retained + size > _cacheCap) {
        throw const MeshException(
          'LAN Mesh object exceeds available cache capacity',
        );
      }
      for (final file in evict) {
        await file.delete();
      }
      SyncCoordinator.replaceFileSync(temp, target);
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      if (temp.existsSync()) await temp.delete();
      rethrow;
    }
  });

  Future<T> _cacheSerialize<T>(Future<T> Function() operation) {
    final completer = Completer<T>();
    final next = _cacheTail.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    _cacheTail = next.catchError((Object _) {});
    return completer.future;
  }

  Future<void> putBytes(
    List<int> bytes, {
    required List<int> expectedHash,
    required int maxSize,
  }) => putObject(
    Stream.value(bytes),
    expectedHash: expectedHash,
    maxSize: maxSize,
  );

  Future<Uint8List> readObjectRange({
    required MeshIndex index,
    required String objectId,
    required int offset,
    required int length,
  }) async {
    if (offset < 0 || length < 0 || length > 1024 * 1024) {
      throw const MeshException('LAN Mesh object range is invalid');
    }
    for (final row in index.entries.entries) {
      final entry = row.value;
      for (final version in entry.versions) {
        if (version.deleted ||
            !version.file ||
            version.hash == null ||
            meshPortableObjectId(
                  row.key,
                  entry.module,
                  version.id,
                  version.hash!,
                ) !=
                objectId) {
          continue;
        }
        if (offset > version.size || length > version.size - offset) {
          throw const MeshException('LAN Mesh object range is invalid');
        }
        final file = File(
          p.join(objectDirectory.path, '${_hex(version.hash!)}.obj'),
        );
        if (!file.existsSync() || await file.length() != version.size) {
          throw const MeshException('LAN Mesh object is unavailable');
        }
        final accumulator = _DigestSink();
        final digestSink = sha256.startChunkedConversion(accumulator);
        await for (final chunk in file.openRead()) {
          digestSink.add(chunk);
        }
        digestSink.close();
        if (!_constant(accumulator.value!.bytes, version.hash!)) {
          throw const MeshException('LAN Mesh object cache is corrupt');
        }
        final handle = await file.open();
        try {
          await handle.setPosition(offset);
          final bytes = await handle.read(length);
          if (bytes.length != length) {
            throw const MeshException('LAN Mesh object range is invalid');
          }
          return Uint8List.fromList(bytes);
        } finally {
          await handle.close();
        }
      }
    }
    throw const MeshException('LAN Mesh object is not granted by this index');
  }

  MeshObjectPin pinObject({
    required MeshIndex index,
    required String objectId,
  }) {
    for (final row in index.entries.entries) {
      for (final version in row.value.versions) {
        if (version.deleted ||
            !version.file ||
            version.hash == null ||
            meshPortableObjectId(
                  row.key,
                  row.value.module,
                  version.id,
                  version.hash!,
                ) !=
                objectId) {
          continue;
        }
        final hex = _hex(version.hash!);
        final file = File(p.join(objectDirectory.path, '$hex.obj'));
        if (!file.existsSync() || file.lengthSync() != version.size) {
          throw const MeshException('LAN Mesh file grant is unavailable');
        }
        _pins.update(hex, (count) => count + 1, ifAbsent: () => 1);
        return MeshObjectPin._(() {
          final remaining = (_pins[hex] ?? 1) - 1;
          if (remaining <= 0) {
            _pins.remove(hex);
          } else {
            _pins[hex] = remaining;
          }
        });
      }
    }
    throw _invalidIndex;
  }

  Future<void> garbageCollect({int? cap}) => _cacheSerialize(() async {
    await _ensure();
    final effectiveCap = min(cap ?? _cacheCap, _cacheCap);
    final files = objectDirectory
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.obj'))
        .toList();
    files.sort(
      (a, b) => a.statSync().modified.compareTo(b.statSync().modified),
    );
    var total = files.fold<int>(0, (sum, file) => sum + file.lengthSync());
    for (final file in files) {
      if (total <= effectiveCap) break;
      final hash = p.basenameWithoutExtension(file.path);
      if (_pins.containsKey(hash)) continue;
      final size = file.lengthSync();
      await file.delete();
      total -= size;
    }
    for (final file in objectDirectory.listSync().whereType<File>().where(
      (file) => file.path.endsWith('.part'),
    )) {
      if (DateTime.now().difference(file.statSync().modified) >
          const Duration(hours: 1)) {
        await file.delete();
      }
    }
  });

  Future<void> _atomicWrite(File target, List<int> bytes) async {
    await _ensure();
    await _cacheSerialize(() async {
      final temp = File(
        '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      await temp.writeAsBytes(bytes, flush: true);
      SyncCoordinator.replaceFileSync(temp, target);
    });
  }
}

final class MeshObjectPin {
  MeshObjectPin._(this._onRelease);
  final void Function() _onRelease;
  bool _released = false;
  void release() {
    if (_released) return;
    _released = true;
    _onRelease();
  }
}

Uint8List _encrypt(Uint8List bytes, Uint8List secret) {
  final random = Random.secure();
  final nonce = Uint8List.fromList(
    List.generate(12, (_) => random.nextInt(256)),
  );
  final cipher = pc.GCMBlockCipher(pc.AESEngine())
    ..init(
      true,
      pc.AEADParameters(
        pc.KeyParameter(secret),
        128,
        nonce,
        Uint8List.fromList(utf8.encode('webhtv-lan-mesh-replica-v1')),
      ),
    );
  return Uint8List.fromList([1, ...nonce, ...cipher.process(bytes)]);
}

Uint8List _decrypt(Uint8List bytes, Uint8List secret) {
  if (bytes.length < 29 || bytes[0] != 1) {
    throw const MeshException('Encrypted LAN Mesh journal is invalid');
  }
  final nonce = Uint8List.sublistView(bytes, 1, 13);
  final cipher = pc.GCMBlockCipher(pc.AESEngine())
    ..init(
      false,
      pc.AEADParameters(
        pc.KeyParameter(secret),
        128,
        nonce,
        Uint8List.fromList(utf8.encode('webhtv-lan-mesh-replica-v1')),
      ),
    );
  return cipher.process(Uint8List.sublistView(bytes, 13));
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

bool _private(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    return bytes[0] == 10 ||
        bytes[0] == 127 ||
        bytes[0] == 169 && bytes[1] == 254 ||
        bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
        bytes[0] == 192 && bytes[1] == 168;
  }
  return bytes.length == 16 &&
      ((bytes[0] & 0xfe) == 0xfc ||
          bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 ||
          bytes.take(15).every((b) => b == 0) &&
              (bytes[15] == 0 || bytes[15] == 1));
}

String _hex(Iterable<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
bool _constant(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var different = 0;
  for (var i = 0; i < a.length; i++) {
    different |= a[i] ^ b[i];
  }
  return different == 0;
}

Future<bool> _fileMatches(File file, List<int> expectedHash) async {
  final accumulator = _DigestSink();
  final sink = sha256.startChunkedConversion(accumulator);
  await for (final chunk in file.openRead()) {
    sink.add(chunk);
  }
  sink.close();
  return _constant(accumulator.value!.bytes, expectedHash);
}
