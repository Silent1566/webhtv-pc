import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/lan_mesh_frontier.dart';

const _a = '11111111-1111-4111-8111-111111111111';
const _b = '22222222-2222-4222-8222-222222222222';

MeshVersion _version(String id, Map<String, int> clock, int time, int payload) {
  final bytes = [payload];
  return MeshVersion(
    id: id,
    clock: clock,
    modifiedAt: time,
    size: 1,
    hash: Uint8List.fromList(sha256.convert(bytes).bytes),
  );
}

void main() {
  test(
    'frontier prunes causally dominated history and sorts retained siblings',
    () {
      final old = _version(
        '33333333-3333-4333-8333-333333333333',
        const {_a: 1},
        1,
        1,
      );
      final concurrent = _version(
        '44444444-4444-4444-8444-444444444444',
        const {_b: 1},
        2,
        2,
      );
      final newer = _version(
        '55555555-5555-4555-8555-555555555555',
        const {_a: 2, _b: 1},
        3,
        3,
      );
      expect(
        MeshCausalFrontier.merge(MeshModule.config, [newer, old, concurrent]),
        [newer],
      );
      expect(MeshCausalFrontier.merge(MeshModule.config, [concurrent, old]), [
        old,
        concurrent,
      ]);
    },
  );

  test('concurrent versions are retained and winner is deterministic', () {
    final left = _version(
      '33333333-3333-4333-8333-333333333333',
      const {_a: 1},
      10,
      1,
    );
    final right = _version(
      '44444444-4444-4444-8444-444444444444',
      const {_b: 1},
      10,
      2,
    );
    final frontier = MeshCausalFrontier.merge(MeshModule.config, [right, left]);
    expect(frontier, [left, right]);
    final expected = _compareHash(left.hash!, right.hash!) > 0 ? left : right;
    expect(MeshCausalFrontier.winner(frontier).id, expected.id);
    expect(
      MeshCausalFrontier.winner(frontier.reversed.toList()).id,
      expected.id,
    );
  });

  test('record modules reject extra variants before pruning', () {
    final old = _version(
      '33333333-3333-4333-8333-333333333333',
      const {_a: 1},
      1,
      1,
    );
    final newer = _version(
      '44444444-4444-4444-8444-444444444444',
      const {_a: 2},
      2,
      2,
    );
    expect(
      () => MeshCausalFrontier.merge(MeshModule.history, [old, newer]),
      throwsA(isA<MeshException>()),
    );
  });

  test('a version ID cannot be reused for a different clock or payload', () {
    final original = _version(
      '33333333-3333-4333-8333-333333333333',
      const {_a: 1},
      1,
      1,
    );
    final reused = _version(original.id, const {_a: 2}, 2, 2);
    expect(
      () => MeshCausalFrontier.merge(MeshModule.config, [original, reused]),
      throwsA(isA<MeshException>()),
    );
  });
}

int _compareHash(List<int> a, List<int> b) {
  for (var index = 0; index < a.length; index++) {
    final comparison = a[index].compareTo(b[index]);
    if (comparison != 0) return comparison;
  }
  return 0;
}
