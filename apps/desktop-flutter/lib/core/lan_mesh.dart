import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Android v1 wire order. Unsupported desktop modules remain guarded by adapters.
enum MeshModule {
  config,
  history,
  keep,
  tracks,
  devices,
  search,
  webHome,
  settings,
  spider,
  loginState,
  remoteRelay,
  mpvConfig,
  wallpaper;

  bool get recordLike => this == history || this == keep;
}

class MeshVersion {
  const MeshVersion({
    required this.id,
    required this.clock,
    required this.modifiedAt,
    required this.size,
    required this.hash,
    this.inline,
    this.file = false,
  });
  final String id;
  final Map<String, int> clock;
  final int modifiedAt, size;
  final Uint8List? hash, inline;
  final bool file;
  bool get deleted => hash == null;
}

class MeshEntry {
  MeshEntry(this.module, MeshVersion version)
    : _versions = List.unmodifiable([version]);

  MeshEntry.withVersions(this.module, Iterable<MeshVersion> versions)
    : _versions = List.unmodifiable(versions);

  final MeshModule module;
  final List<MeshVersion> _versions;
  List<MeshVersion> get versions => _versions;
  MeshVersion get version => _versions.first;
}

class MeshHistoryDeletion {
  const MeshHistoryDeletion({
    required this.id,
    required this.sourceId,
    required this.configType,
    required this.scope,
    required this.historyKey,
    required this.siteKey,
    required this.vodId,
    required this.deletedAt,
  });
  final String id, sourceId, scope, historyKey, siteKey, vodId;
  final int configType, deletedAt;
}

class MeshIndex {
  const MeshIndex({
    required this.actorId,
    required this.sequence,
    required this.modules,
    required this.entries,
    this.historyDeletes = const {},
  });
  final String actorId;
  final int sequence;
  final Set<MeshModule> modules;
  final Map<String, MeshEntry> entries;
  final Map<String, MeshHistoryDeletion> historyDeletes;
}

/// A complete, verified snapshot. Data is indexed by *version* id, not item key.
class MeshSnapshot {
  const MeshSnapshot(this.index, this.objects);
  final MeshIndex index;
  final Map<String, Uint8List> objects;
}

class MeshResult {
  const MeshResult({
    required this.received,
    required this.skipped,
    required this.offered,
    required this.fetched,
  });
  final int received, skipped, offered;

  /// Only confirms that a peer fetched our index, never that it applied it.
  final bool fetched;
}

class MeshException implements Exception {
  const MeshException(this.message);

  /// Safe, static user-facing text only. Never insert a URL, key or wire payload.
  final String message;
  @override
  String toString() => message;
}

final _actorPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
bool isMeshId(String value) =>
    value.length == 36 && _actorPattern.hasMatch(value);

String newMeshId() {
  final random = Random.secure();
  final data = List.generate(16, (_) => random.nextInt(256));
  data[6] = (data[6] & 15) | 64;
  data[8] = (data[8] & 63) | 128;
  final s = data.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-'
      '${s.substring(16, 20)}-${s.substring(20)}';
}

/// Never persist or log Android group keys. Invalid input must not appear in errors.
Uint8List parseMeshInviteKey(String value) {
  const error = MeshException('请填写安卓共享组的 43 位邀请密钥');
  if (value.length != 43 || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value)) {
    throw error;
  }
  try {
    final key = base64Url.decode('$value=');
    if (base64Url.encode(key) != '$value=') throw error;
    return key;
  } on FormatException {
    throw error;
  }
}

/// Stable per operation and device; never use persisted local database row IDs.
String meshOperationId(String actorId, String key, List<int> hash, int time) {
  final hex = sha256.convert([
    ...utf8.encode('$actorId:$key:$time:'),
    ...hash,
  ]).toString();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-5${hex.substring(13, 16)}-'
      '8${hex.substring(17, 20)}-${hex.substring(20, 32)}';
}
