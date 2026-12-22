import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import '../core/lan_mesh.dart';
import '../core/sync_coordinator.dart';
import 'lan_mesh_credential_store.dart';
import 'lan_mesh_portable_codec.dart';

final class _SecureBackend implements MeshCredentialBackend {
  final _storage = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Durable inert candidates. No registry, executable, active credential, networking or trust APIs.
/// Wire keys are data inside a bounded document; none are interpolated into a filesystem path.
final class MeshPortableInbox {
  MeshPortableInbox({
    required String dataDir,
    required String profile,
    String? groupId,
    MeshCredentialBackend? secureBackend,
  }) : _root = p.normalize(p.absolute(dataDir)),
       _profile = p.normalize(p.absolute(profile)),
       groupId = groupId != null && RegExp(r'^[0-9a-f]{16}$').hasMatch(groupId)
           ? groupId
           : null,
       _secure = secureBackend ?? _SecureBackend();
  final String _root, _profile;
  final String? groupId;
  final MeshCredentialBackend _secure;
  static const maxRecords = 256,
      maxModuleRecords = 64,
      maxStoredBytes = 2 * 1024 * 1024;
  String get _scope => sha256
      .convert(utf8.encode(jsonEncode([_root, _profile, groupId])))
      .toString();
  String get _secureKey => 'lan_mesh.portable.login.v1.$_scope';
  File get _file => File(p.join(_root, 'lan-mesh-portable', '$_scope.json'));

  Future<List<MeshPortableRecord>> records({
    bool includeSensitive = false,
  }) async {
    if (groupId == null || !_safePath(_file.path)) return const [];
    final values = <MeshPortableRecord>[];
    final file = _file;
    if (file.existsSync() && file.lengthSync() <= maxStoredBytes) {
      try {
        values.addAll(_decode(file.readAsStringSync(), sensitive: false));
      } on FileSystemException {
        return const [];
      } on FormatException {
        return const [];
      }
    }
    if (includeSensitive) {
      try {
        final raw = await _secure.read(_secureKey);
        if (raw != null && raw.length <= 128 * 1024) {
          values.addAll(_decode(raw, sensitive: true));
        }
      } catch (_) {
        /* Secure backend unavailable: fail closed, no file fallback. */
      }
    }
    values.sort((a, b) => a.key.compareTo(b.key));
    return List.unmodifiable(values);
  }

  Future<bool> put(
    MeshPortableRecord record, {
    bool Function()? isCurrent,
  }) async {
    bool allowed() => isCurrent?.call() ?? true;
    if (!allowed() || groupId == null || !_safePath(_file.path)) return false;
    final checked = meshPortableProject(
      record.key,
      record.module,
      record.bytes,
    );
    if (checked == null) return false;
    final values = await records(includeSensitive: record.sensitive);
    if (!allowed()) return false;
    final target = <String, MeshPortableRecord>{
      for (final item in values)
        if (item.sensitive == record.sensitive) item.key: item,
      record.key: checked,
    };
    if (target.length > maxRecords ||
        target.values.where((item) => item.module == record.module).length >
            maxModuleRecords) {
      return false;
    }
    final text = _encode(target.values);
    if (utf8.encode(text).length >
        (record.sensitive ? 128 * 1024 : maxStoredBytes)) {
      return false;
    }
    if (record.sensitive) {
      try {
        await _secure.write(_secureKey, text);
        return true;
      } catch (_) {
        return false;
      }
    }
    return _write(text);
  }

  Future<bool> remove(
    String key,
    MeshModule module, {
    bool Function()? isCurrent,
  }) async {
    bool allowed() => isCurrent?.call() ?? true;
    if (!allowed() || groupId == null || !_safePath(_file.path)) return false;
    final sensitive = module == MeshModule.loginState;
    final values = await records(includeSensitive: sensitive);
    if (!allowed()) return false;
    final retained = values
        .where(
          (item) =>
              item.sensitive == sensitive &&
              !(item.key == key && item.module == module),
        )
        .toList();
    if (sensitive) {
      try {
        if (retained.isEmpty) {
          await _secure.delete(_secureKey);
        } else {
          await _secure.write(_secureKey, _encode(retained));
        }
        return true;
      } catch (_) {
        return false;
      }
    }
    return _write(_encode(retained));
  }

  Future<Map<MeshModule, int>> counts() async {
    final result = <MeshModule, int>{};
    for (final record in await records(includeSensitive: true)) {
      result.update(record.module, (n) => n + 1, ifAbsent: () => 1);
    }
    return Map.unmodifiable(result);
  }

  Future<void> clear() async {
    if (groupId == null || !_safePath(_file.path)) return;
    // Do not swallow secure deletion failure: leaving a group must not claim to have cleared secrets.
    await _secure.delete(_secureKey);
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (file.existsSync()) file.deleteSync();
    }
  }

  bool _write(String text) {
    if (!_safePath(_file.path)) return false;
    final file = _file, tmp = File('${_file.path}.tmp');
    if (!_safePath(tmp.path)) return false;
    try {
      file.parent.createSync(recursive: true);
      if (!_safePath(file.path) || !_safePath(tmp.path)) return false;
      tmp.writeAsStringSync(text, flush: true);
      SyncCoordinator.replaceFileSync(tmp, file);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  String _encode(Iterable<MeshPortableRecord> values) {
    final sorted = values.toList()..sort((a, b) => a.key.compareTo(b.key));
    return jsonEncode({
      'schema': 1,
      'records': [
        for (final item in sorted)
          {
            'key': item.key,
            'module': item.module.name,
            'data': base64Encode(item.bytes),
          },
      ],
    });
  }

  List<MeshPortableRecord> _decode(String text, {required bool sensitive}) {
    if (utf8.encode(text).length > maxStoredBytes) return const [];
    final root = jsonDecode(text);
    if (root is! Map<String, dynamic> ||
        root.length != 2 ||
        root['schema'] != 1 ||
        root['records'] is! List) {
      return const [];
    }
    final raw = root['records'] as List;
    if (raw.length > maxRecords) return const [];
    final result = <MeshPortableRecord>[], keys = <String>{};
    for (final value in raw) {
      if (value is! Map<String, dynamic> ||
          value.length != 3 ||
          value['key'] is! String ||
          value['module'] is! String ||
          value['data'] is! String) {
        return const [];
      }
      final module = MeshModule.values
          .where((m) => m.name == value['module'])
          .firstOrNull;
      if (module == null || (module == MeshModule.loginState) != sensitive) {
        return const [];
      }
      final data = value['data'] as String;
      if (data.length > meshPortableMaxObject * 2) return const [];
      final item = meshPortableProject(
        value['key'] as String,
        module,
        base64Decode(data),
      );
      if (item == null || !keys.add(item.key)) return const [];
      result.add(item);
    }
    return result;
  }

  bool _safePath(String path) {
    final normalized = p.normalize(p.absolute(path));
    if (!p.isWithin(_root, normalized)) return false;
    var cursor = normalized;
    while (true) {
      final type = FileSystemEntity.typeSync(cursor, followLinks: false);
      if (type == FileSystemEntityType.link) return false;
      if (cursor == p.dirname(cursor)) break;
      cursor = p.dirname(cursor);
    }
    return true;
  }
}
