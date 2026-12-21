import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_codec.dart';

const _actor = '11111111-1111-4111-8111-111111111111';
const _other = '22222222-2222-4222-8222-222222222222';
const _first = '33333333-3333-4333-8333-333333333333';
const _second = '44444444-4444-4444-8444-444444444444';

void main() {
  test('extended v1 index round-trips multi-version causal frontiers and files', () {
    final inline = Uint8List.fromList([1, 2, 3]);
    final fileHash = sha256.convert([7, 8, 9]).bytes;
    final index = MeshIndex(
      actorId: _actor,
      sequence: 9,
      modules: {MeshModule.config},
      entries: {
        'db/config/home': MeshEntry.withVersions(
          MeshModule.config,
          [
            MeshVersion(
              id: _first,
              clock: {_actor: 1},
              modifiedAt: 100,
              size: inline.length,
              hash: Uint8List.fromList(sha256.convert(inline).bytes),
              inline: inline,
            ),
            MeshVersion(
              id: _second,
              clock: {_other: 1},
              modifiedAt: 101,
              size: 3,
              hash: Uint8List.fromList(fileHash),
              file: true,
            ),
          ],
        ),
      },
    );

    final encoded = MeshCodec.encode(index);
    final decoded = MeshCodec.decodeFull(encoded);
    final versions = decoded.entries['db/config/home']!.versions;
    expect(versions, hasLength(2));
    expect(versions.map((version) => version.id), [_first, _second]);
    expect(versions.last.file, isTrue);
    expect(versions.last.inline, isNull);
    expect(versions.last.hash, fileHash);
    expect(() => MeshCodec.decode(encoded), throwsA(isA<MeshException>()));
    expect(
      MeshCodec.readFullModules(MeshCodec.modules(MeshModule.values.toSet())),
      MeshModule.values.toSet(),
    );
  });

  test('legacy one-version history/keep wire round-trip remains unchanged', () {
    final bytes = Uint8List.fromList([0]);
    final index = MeshIndex(
      actorId: _actor,
      sequence: 1,
      modules: {MeshModule.history},
      entries: {
        'db/history/entry': MeshEntry(
          MeshModule.history,
          MeshVersion(
            id: _first,
            clock: {_actor: 1},
            modifiedAt: 5,
            size: bytes.length,
            hash: Uint8List.fromList(sha256.convert(bytes).bytes),
            inline: bytes,
          ),
        ),
      },
    );
    expect(
      MeshCodec.decode(MeshCodec.encode(index)).entries['db/history/entry']!.versions,
      hasLength(1),
    );
  });
}
