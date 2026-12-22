import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';

final class _MemoryCredentialBackend implements MeshCredentialBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  test('group secrets persist only through the secure credential backend', () async {
    final backend = _MemoryCredentialBackend();
    final credentials = LanMeshCredentialStore(backend: backend);
    final secret = Uint8List.fromList(List.generate(32, (i) => i));
    await credentials.saveGroupSecret('0011223344556677', secret);
    expect(backend.values.keys, ['lan_mesh.group.0011223344556677']);
    expect(await credentials.loadGroupSecret('0011223344556677'), secret);
    await credentials.deleteGroupSecret('0011223344556677');
    expect(await credentials.loadGroupSecret('0011223344556677'), isNull);
  });

  test('rejects malformed group IDs and secret lengths without writes', () async {
    final backend = _MemoryCredentialBackend();
    final credentials = LanMeshCredentialStore(backend: backend);
    expect(
      () => credentials.saveGroupSecret('not-a-group', Uint8List(32)),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      () => credentials.saveGroupSecret('0011223344556677', Uint8List(31)),
      throwsA(isA<ArgumentError>()),
    );
    expect(backend.values, isEmpty);
  });
}
