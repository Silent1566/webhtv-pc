import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';

void main() {
  test('Android invite is canonical unpadded URL-safe base64 only', () {
    final bytes = List.generate(32, (i) => 255 - i);
    final key = base64Url.encode(bytes).replaceAll('=', '');
    expect(parseMeshInviteKey(key), bytes);
    for (final value in [
      '',
      '$key=',
      '  $key',
      '${key.substring(0, 42)}_',
      '123456',
    ]) {
      expect(() => parseMeshInviteKey(value), throwsA(isA<MeshException>()));
    }
  });
  test('mesh actor and operation IDs remain canonical', () {
    final id = newMeshId();
    expect(isMeshId(id), isTrue);
    expect(id, isNot(newMeshId()));
    final operation = meshOperationId(id, 'k', [42], 7);
    expect(isMeshId(operation), isTrue);
    expect(operation, meshOperationId(id, 'k', [42], 7));
    expect(operation, isNot(meshOperationId(id, 'k', [43], 7)));
  });
}
