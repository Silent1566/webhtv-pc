import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/lan_mesh_discovery.dart';
import 'package:webhtv_pc/services/lan_mesh_mdns.dart';

void main() {
  test('WHTM bytes exactly match the Android v1 beacon vector', () {
    final secret = Uint8List.fromList(List.generate(32, (i) => i));
    final packet = encodeMeshBeacon(
      secret,
      actorId: 'actor-1',
      port: 9978,
      sequence: 42,
    );
    expect(
      base64.encode(packet),
      'V0hUTQFOOv5e/Hl93Mqsyodvv5NmJvoAAAAAAAAAKh8Dl+ZTdSvG',
    );
    final decoded = decodeMeshBeacon(
      secret,
      source: InternetAddress('192.168.1.20'),
      packet: packet,
    );
    expect(decoded?.port, 9978);
    expect(decoded?.sequence, 42);
  });

  test('beacon rejects tampering, wrong groups and non-private sources', () {
    final secret = Uint8List.fromList(List.generate(32, (i) => i));
    final packet = encodeMeshBeacon(
      secret,
      actorId: 'actor-1',
      port: 9978,
      sequence: 42,
    );
    final changed = Uint8List.fromList(packet)..[10] ^= 1;
    expect(
      decodeMeshBeacon(secret, source: InternetAddress('192.168.1.20'), packet: changed),
      isNull,
    );
    expect(
      decodeMeshBeacon(Uint8List(32), source: InternetAddress('192.168.1.20'), packet: packet),
      isNull,
    );
    expect(
      decodeMeshBeacon(secret, source: InternetAddress('8.8.8.8'), packet: packet),
      isNull,
    );
  });

  test('derivation matches independent Android Java LanMeshCrypto output', () {
    final secret = Uint8List.fromList(List.generate(32, (i) => i));
    expect(meshGroupId(secret), '4e3afe5efc797ddc');
    expect(
      meshAuthKey(secret).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '62ea4528d55f6292e79a4c8ec97ea9bb8d95b859108d7f4ac8cf1c50f96ac2b9',
    );
    expect(
      meshBeaconKey(secret).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '4fb7a855a09a169ca057ab68cf0a56204e63efc2088927a98ac285818e33532b',
    );
  });

  test('mDNS query and response round-trip the Android TXT contract', () {
    final query = parseMeshMdnsMessage(encodeMeshMdnsQuery())!;
    expect(query.isResponse, isFalse);
    expect(query.questions.single.name, '_webhtv-mesh._tcp.local');
    expect(query.questions.single.type, 12);
    final advert = MeshMdnsAdvert(
      groupId: '4e3afe5efc797ddc',
      actorHash: '0102030405060708',
      port: 9978,
      sequence: 42,
      address: InternetAddress('192.168.1.20'),
    );
    final packet = encodeMeshMdnsResponse(advert);
    final candidate = decodeMeshMdnsCandidate(
      packet,
      groupId: '4e3afe5efc797ddc',
      ownActorHash: 'ffffffffffffffff',
    );
    expect(candidate?.host.address, '192.168.1.20');
    expect(candidate?.port, 9978);
    expect(candidate?.actorHash, '0102030405060708');
    expect(candidate?.sequence, 42);
    expect(
      decodeMeshMdnsCandidate(packet, groupId: '0000000000000000', ownActorHash: 'ffffffffffffffff'),
      isNull,
    );
    expect(
      decodeMeshMdnsCandidate(packet, groupId: '4e3afe5efc797ddc', ownActorHash: '0102030405060708'),
      isNull,
    );
  });

  test('mDNS rejects public addresses and tampered packets', () {
    final advert = MeshMdnsAdvert(
      groupId: '4e3afe5efc797ddc',
      actorHash: '0102030405060708',
      port: 9978,
      sequence: 1,
      address: InternetAddress('8.8.8.8'),
    );
    final packet = encodeMeshMdnsResponse(advert);
    expect(
      decodeMeshMdnsCandidate(packet, groupId: '4e3afe5efc797ddc', ownActorHash: 'ffffffffffffffff'),
      isNull,
    );
    final tampered = Uint8List.fromList(packet)..[packet.length - 1] ^= 1;
    expect(
      decodeMeshMdnsCandidate(tampered, groupId: '4e3afe5efc797ddc', ownActorHash: 'ffffffffffffffff'),
      isNull,
    );
  });
}
