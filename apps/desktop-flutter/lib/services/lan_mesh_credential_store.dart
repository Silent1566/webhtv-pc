import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class MeshCredentialBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

final class _PlatformCredentialBackend implements MeshCredentialBackend {
  _PlatformCredentialBackend() : _storage = const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Mesh secrets are isolated from user preferences and settings.json.
final class LanMeshCredentialStore {
  LanMeshCredentialStore({MeshCredentialBackend? backend}) : _backend = backend ?? _PlatformCredentialBackend();
  static const _prefix = 'lan_mesh.group.';
  static final _groupPattern = RegExp(r'^[0-9a-f]{16}$');
  final MeshCredentialBackend _backend;

  Future<void> saveGroupSecret(String groupId, List<int> secret) async {
    _validateId(groupId);
    if (secret.length != 32) throw ArgumentError.value(secret.length, 'secret', 'Group secrets must be 256 bits');
    await _backend.write('$_prefix$groupId', base64Url.encode(secret));
  }

  Future<Uint8List?> loadGroupSecret(String groupId) async {
    _validateId(groupId);
    final value = await _backend.read('$_prefix$groupId');
    if (value == null) return null;
    try {
      if (value.length != 44 || !value.endsWith('=')) return null;
      final bytes = base64Url.decode(value);
      if (bytes.length != 32 || base64Url.encode(bytes) != value) return null;
      return Uint8List.fromList(bytes);
    } on FormatException {
      return null;
    }
  }

  Future<void> deleteGroupSecret(String groupId) async {
    _validateId(groupId);
    await _backend.delete('$_prefix$groupId');
  }

  void _validateId(String id) {
    if (!_groupPattern.hasMatch(id)) throw ArgumentError.value(id, 'groupId', 'Group ID must be 16 lower-case hex characters');
  }
}
