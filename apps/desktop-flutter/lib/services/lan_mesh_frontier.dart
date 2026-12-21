import 'dart:convert';

import '../core/lan_mesh.dart';
import '../core/lan_mesh_records.dart';

/// Pure validation, causal pruning, and deterministic winner selection for a
/// group- and source-scoped set of mesh versions.
abstract final class MeshCausalFrontier {
  static List<MeshVersion> merge(
    MeshModule module,
    Iterable<MeshVersion> values,
  ) {
    final input = values.toList(growable: false);
    if (module.recordLike && input.length > 1) {
      throw const MeshException(
        'Android history and keep entries must have one version',
      );
    }
    if (input.length > 32) {
      throw const MeshException('LAN Mesh version frontier exceeds limits');
    }
    final byId = <String, MeshVersion>{};
    for (final version in input) {
      if (!_validVersion(version, module)) {
        throw const MeshException('LAN Mesh version is invalid');
      }
      final prior = byId[version.id];
      if (prior != null && !_sameVersion(prior, version)) {
        throw const MeshException('LAN Mesh version ID was reused');
      }
      byId[version.id] = version;
    }
    final deduplicatedState = byId.values.toList();
    final frontier =
        deduplicatedState
            .where(
              (version) => !deduplicatedState.any(
                (other) =>
                    other.id != version.id &&
                    meshClockDominates(other.clock, version.clock),
              ),
            )
            .toList()
          ..sort((a, b) => a.id.compareTo(b.id));
    if (module.recordLike && frontier.length > 1) {
      frontier.sort(_compareWinner);
      return List.unmodifiable([frontier.last]);
    }
    if (frontier.length > 16) {
      throw const MeshException('LAN Mesh version frontier exceeds limits');
    }
    return List.unmodifiable(frontier);
  }

  static MeshVersion winner(Iterable<MeshVersion> versions) {
    final candidates = versions.toList(growable: false);
    if (candidates.isEmpty) {
      throw const MeshException('LAN Mesh version frontier is empty');
    }
    return candidates.reduce((a, b) => _compareWinner(a, b) >= 0 ? a : b);
  }

  static bool _validVersion(MeshVersion version, MeshModule module) {
    if (module.recordLike) return isValidMeshVersion(version);
    if (!isMeshId(version.id) ||
        version.clock.isEmpty ||
        version.clock.length > meshMaxActors ||
        !version.clock.entries.every(
          (entry) =>
              isMeshId(entry.key) &&
              entry.value > 0 &&
              entry.value <= meshMaxCounter,
        ) ||
        version.modifiedAt < 0 ||
        version.modifiedAt > meshMaxCounter ||
        version.size < 0) {
      return false;
    }
    if (version.deleted) {
      return !version.file && version.size == 0 && version.inline == null;
    }
    return version.hash?.length == 32 &&
        version.size <= (version.file ? 1024 * 1024 * 1024 : 8 * 1024 * 1024) &&
        (!version.file || !module.recordLike);
  }

  static bool _sameState(MeshVersion a, MeshVersion b) =>
      a.modifiedAt == b.modifiedAt &&
      a.size == b.size &&
      a.file == b.file &&
      a.deleted == b.deleted &&
      _sameClock(a.clock, b.clock) &&
      _sameBytes(a.hash, b.hash);

  static bool _sameVersion(MeshVersion a, MeshVersion b) =>
      a.id == b.id && _sameState(a, b) && _sameBytes(a.inline, b.inline);

  static bool _sameClock(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  static bool _sameBytes(List<int>? a, List<int>? b) {
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static int _compareWinner(MeshVersion a, MeshVersion b) {
    if (a.deleted != b.deleted) return a.deleted ? 1 : -1;
    final time = a.modifiedAt.compareTo(b.modifiedAt);
    if (time != 0) return time;
    if (!a.deleted) {
      for (var i = 0; i < 32; i++) {
        final hash = a.hash![i].compareTo(b.hash![i]);
        if (hash != 0) return hash;
      }
      if (a.file != b.file) return a.file ? 1 : -1;
      final size = a.size.compareTo(b.size);
      if (size != 0) return size;
    }
    return a.id.compareTo(b.id);
  }
}

/// Stable serialized key for a module, trusted source/group scope, and item.
String meshCausalScopeKey(MeshModule module, String scope, String key) =>
    jsonEncode([module.name, scope, key]);
