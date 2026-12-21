import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_identity.dart';

void main() {
  test('MeshModule wire names retain Android enum order', () {
    expect(
      MeshModule.values.map((module) => module.name).toList(),
      [
        'config',
        'history',
        'keep',
        'tracks',
        'devices',
        'search',
        'webHome',
        'settings',
        'spider',
        'loginState',
        'remoteRelay',
        'mpvConfig',
        'wallpaper',
      ],
    );
  });

  test('group secret invite key and join URI round-trip without SPAKE2', () {
    final group = MeshGroup.create('Living room');
    expect(group.secret, hasLength(32));
    expect(group.inviteKey, hasLength(43));
    expect(parseMeshInviteKey(group.inviteKey), group.secret);

    final uri = group.joinUri(host: '192.168.1.20', port: 9978);
    expect(uri.scheme, 'webhtv-mesh');
    expect(uri.host, 'join');
    final parsed = MeshGroup.fromJoinUri(uri.toString());
    expect(parsed.groupName, group.groupName);
    expect(parsed.secret, group.secret);
    expect(parsed.host, '192.168.1.20');
    expect(parsed.port, 9978);
  });

  test('strong passphrase derivation is deterministic and group scoped', () {
    final first = MeshGroup.fromPassphrase('  Living Room ', 'correct horse battery staple');
    final same = MeshGroup.fromPassphrase('living room', 'correct horse battery staple');
    final other = MeshGroup.fromPassphrase('bedroom', 'correct horse battery staple');
    expect(first.secret, hasLength(32));
    expect(first.secret, same.secret);
    expect(first.secret, isNot(other.secret));
    expect(() => MeshGroup.fromPassphrase('room', 'short'), throwsA(isA<MeshException>()));
  });

  test('HKDF domains for discovery and handshake differ', () {
    final secret = Uint8List.fromList(List.generate(32, (i) => i));
    expect(meshGroupId(secret), hasLength(16));
    expect(meshAuthKey(secret), hasLength(32));
    expect(meshBeaconKey(secret), hasLength(32));
    expect(meshAuthKey(secret), isNot(meshBeaconKey(secret)));
  });
}
