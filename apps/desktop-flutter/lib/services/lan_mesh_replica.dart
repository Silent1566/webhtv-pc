import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/lan_mesh.dart';
import '../core/lan_mesh_codec.dart';
import '../core/lan_mesh_records.dart';
import '../core/source_key.dart';
import '../core/webdav_sync.dart' show webDavSourceDigest;
import '../state/app_state.dart';
import 'lan_mesh_adapters.dart';
import 'lan_mesh_frontier.dart';
import 'lan_mesh_replica_store.dart';
import 'lan_mesh_store.dart';

const _extendedModules = <MeshModule>{
  MeshModule.config,
  MeshModule.tracks,
  MeshModule.devices,
  MeshModule.search,
  MeshModule.webHome,
  MeshModule.settings,
  MeshModule.spider,
  MeshModule.loginState,
  MeshModule.wallpaper,
};
const _recordModules = <MeshModule>{MeshModule.history, MeshModule.keep};
const _isolatedModules = <MeshModule>{
  MeshModule.tracks,
  MeshModule.devices,
  MeshModule.webHome,
  MeshModule.loginState,
  MeshModule.wallpaper,
};
const _invalid = MeshException('局域网网格数据无效，未写入');
const _cancelled = MeshException('本次网格同步已取消');

/// Group-scoped causal replication facade. Capture and merge do local work
/// only; networking remains in the caller/transport layer.
final class LanMeshReplica {
  LanMeshReplica({
    required this.state,
    required this.actorId,
    required this.store,
  }) : _adapters = MeshPortableAdapters(
         state: state,
         actorId: actorId,
         groupId: store.groupId,
         secureBackend: store.secureBackend,
       ) {
    if (!isMeshId(actorId)) throw _invalid;
  }

  final AppState state;
  final String actorId;
  final LanMeshReplicaStore store;
  final MeshPortableAdapters _adapters;
  final Expando<_ReplicaCapture> _captures = Expando<_ReplicaCapture>();
  final Map<String, Uint8List> _memoryPayloads = {};

  Future<MeshSnapshot> capture(
    Set<MeshModule> modules, {
    required bool Function() isCurrent,
  }) async {
    _check(isCurrent);
    if (modules.isEmpty ||
        modules.any(
          (module) =>
              !_extendedModules.contains(module) &&
              !_recordModules.contains(module),
        )) {
      throw _invalid;
    }
    final selected = Set<MeshModule>.unmodifiable(modules);
    if (selected.any(_isolatedModules.contains) && store.groupId == null) {
      throw const MeshException('請先加入局域網共享組');
    }
    var journal = await _loadJournal();
    _check(isCurrent);
    final payloads = <String, Uint8List>{
      ..._memoryPayloads,
      for (final row in journal.objects.entries)
        row.key: Uint8List.fromList(base64Decode(row.value)),
    };
    if (selected.contains(MeshModule.loginState) &&
        _hasSensitiveVersions(journal)) {
      payloads.addAll(await store.loadSensitiveObjects(journal));
      _check(isCurrent);
    }
    final frontiers = <String, List<Map<String, Object?>>>{
      for (final row in journal.frontiers.entries)
        row.key: List<Map<String, Object?>>.of(row.value),
    };
    final clocks = Map<String, int>.of(journal.clocks);
    final sourceBindings = Map<String, List<String>>.of(journal.sourceBindings);
    final recordBindings = Map<String, String>.of(journal.recordBindings);
    final localTombstones = Set<String>.of(journal.localTombstones);
    final entries = <String, MeshEntry>{};
    final objects = <String, Uint8List>{};
    final coreModules = selected.intersection(_recordModules);
    _CoreCapture? core;
    String? sourceScope;
    if (coreModules.isNotEmpty) {
      core = _captureCore(coreModules, journal, isCurrent);
      sourceScope = core.sourceScope;
      for (final row in core.snapshot.index.entries.entries) {
        entries[row.key] = row.value;
        final version = row.value.version;
        final bytes = core.snapshot.objects[version.id];
        if (bytes != null) objects[version.id] = Uint8List.fromList(bytes);
        frontiers[meshFrontierScopeKey(
          row.value.module,
          sourceScope,
          row.key,
        )] = [
          meshVersionJournalJson(version),
        ];
        _joinClock(clocks, version.clock);
      }
      for (final row in core.store.durableEntries.entries) {
        frontiers[meshFrontierScopeKey(
          row.value.module,
          sourceScope,
          row.key,
        )] = [
          meshVersionJournalJson(row.value.version),
        ];
        _joinClock(clocks, row.value.version.clock);
      }
      for (final event in core.store.durableHistoryDeletes.values) {
        journal = _withEvent(journal, event);
      }
      if (core.store.durableSourceIds.isNotEmpty) {
        sourceBindings[sourceScope] = core.store.durableSourceIds.toList()
          ..sort();
      }
      for (final row in core.store.durableRecordBindings.entries) {
        final entry = core.store.durableEntries[row.key];
        if (entry != null) {
          recordBindings[meshFrontierScopeKey(
                entry.module,
                sourceScope,
                row.key,
              )] =
              row.value;
        }
      }
      for (final key in core.store.durableLocalTombstones) {
        localTombstones.add(
          meshFrontierScopeKey(MeshModule.keep, sourceScope, key),
        );
      }
    }
    final adapterModules = selected.intersection(_extendedModules);
    MeshSnapshot? adapterSnapshot;
    if (adapterModules.isNotEmpty) {
      adapterSnapshot = await _adapters.capture(
        adapterModules,
        isCurrent: isCurrent,
      );
      _check(isCurrent);
      _validateSnapshot(adapterSnapshot);
      if (adapterSnapshot.index.actorId != actorId ||
          !adapterSnapshot.index.modules.containsAll(adapterModules)) {
        throw _invalid;
      }
      final merged = _captureAdapters(
        adapterSnapshot,
        adapterModules,
        frontiers,
        clocks,
        _extendedScope,
        payloads,
      );
      entries.addAll(merged.entries);
      objects.addAll(merged.objects);
      frontiers.addAll(merged.frontiers);
    }
    final sequence = maxInt(
      journal.sequence + 1,
      maxInt(
        core?.snapshot.index.sequence ?? 0,
        adapterSnapshot?.index.sequence ?? 0,
      ),
    );
    if (sequence > meshMaxCounter) throw _invalid;
    final snapshot = MeshSnapshot(
      MeshIndex(
        actorId: actorId,
        sequence: sequence,
        modules: selected,
        entries: Map.unmodifiable(entries),
        historyDeletes: core?.snapshot.index.historyDeletes ?? const {},
      ),
      Map.unmodifiable(objects),
    );
    _validateSnapshot(snapshot);
    _check(isCurrent);
    payloads.addAll(objects);
    final next = _journalWithPayloads(
      actorId: actorId,
      sequence: sequence,
      clocks: clocks,
      completedModules: {...journal.completedModules, ...selected},
      frontiers: frontiers,
      historyDeletes: journal.historyDeletes,
      payloads: payloads,
      sourceBindings: sourceBindings,
      recordBindings: recordBindings,
      localTombstones: localTombstones,
    );
    await _saveJournal(
      next,
      payloads,
      selected.contains(MeshModule.loginState),
    );
    _retainMemoryPayloads(frontiers, payloads);
    _captures[snapshot] = _ReplicaCapture(
      _snapshotSignature(snapshot),
      selected,
      core,
      adapterSnapshot,
      Map.unmodifiable(frontiers),
      Map.unmodifiable(clocks),
      next,
      sourceScope,
    );
    return snapshot;
  }

  Future<({int received, int skipped, MeshSnapshot outgoing})> merge(
    MeshSnapshot before,
    MeshSnapshot remote, {
    required bool Function() isCurrent,
  }) async {
    final captured = _captures[before];
    if (captured == null || captured.signature != _snapshotSignature(before)) {
      throw _cancelled;
    }
    _check(isCurrent);
    _validateSnapshot(remote);
    if (!isMeshId(remote.index.actorId) ||
        remote.index.sequence < 0 ||
        remote.index.sequence > meshMaxCounter) {
      throw _invalid;
    }
    final common = captured.modules.intersection(remote.index.modules);
    if (captured.journal.sequence >= meshMaxCounter) throw _invalid;
    final currentJournal = await _loadJournal();
    if (jsonEncode(currentJournal.toJson()) !=
        jsonEncode(captured.journal.toJson())) {
      throw _cancelled;
    }
    _validateRemoteExtended(remote);
    _check(isCurrent);
    var received = 0;
    var skipped = 0;
    final frontiers = <String, List<Map<String, Object?>>>{
      for (final row in captured.frontiers.entries)
        row.key: List<Map<String, Object?>>.of(row.value),
    };
    final clocks = Map<String, int>.of(captured.clocks);
    final sourceBindings = Map<String, List<String>>.of(
      captured.journal.sourceBindings,
    );
    final recordBindings = Map<String, String>.of(
      captured.journal.recordBindings,
    );
    final localTombstones = Set<String>.of(captured.journal.localTombstones);
    final payloads = <String, Uint8List>{
      ..._memoryPayloads,
      for (final row in captured.journal.objects.entries)
        row.key: Uint8List.fromList(base64Decode(row.value)),
      ...before.objects.map(
        (id, bytes) => MapEntry(id, Uint8List.fromList(bytes)),
      ),
      ...remote.objects.map(
        (id, bytes) => MapEntry(id, Uint8List.fromList(bytes)),
      ),
    };
    if (common.contains(MeshModule.loginState) &&
        _hasSensitiveVersions(captured.journal)) {
      payloads.addAll(await store.loadSensitiveObjects(captured.journal));
    }
    MeshSnapshot? coreOutgoing;
    if (captured.core != null) {
      final coreModules = common.intersection(_recordModules);
      if (coreModules.isNotEmpty) {
        final coreRemote = MeshSnapshot(
          MeshIndex(
            actorId: remote.index.actorId,
            sequence: remote.index.sequence,
            modules: coreModules,
            entries: {
              for (final row in remote.index.entries.entries)
                if (coreModules.contains(row.value.module)) row.key: row.value,
            },
            historyDeletes: coreModules.contains(MeshModule.history)
                ? remote.index.historyDeletes
                : const {},
          ),
          remote.objects,
        );
        final result = captured.core!.store.merge(
          captured.core!.snapshot,
          coreRemote,
          isCurrent: isCurrent,
        );
        received += result.received;
        skipped += result.skipped;
        coreOutgoing = result.outgoing;
        for (final row in captured.core!.store.durableEntries.entries) {
          final key = meshFrontierScopeKey(
            row.value.module,
            captured.core!.sourceScope,
            row.key,
          );
          frontiers[key] = [meshVersionJournalJson(row.value.version)];
          _joinClock(clocks, row.value.version.clock);
        }
        for (final event in captured.core!.store.durableHistoryDeletes.values) {
          final key = meshHistoryDeleteScopeKey(event.sourceId, event.id);
          captured.journalHistoryDeletes[key] = meshHistoryDeletionJournalJson(
            event,
          );
        }
        if (captured.core!.store.durableSourceIds.isNotEmpty) {
          sourceBindings[captured.core!.sourceScope] =
              captured.core!.store.durableSourceIds.toList()..sort();
        }
        for (final row in captured.core!.store.durableRecordBindings.entries) {
          final entry = captured.core!.store.durableEntries[row.key];
          if (entry != null) {
            recordBindings[meshFrontierScopeKey(
                  entry.module,
                  captured.core!.sourceScope,
                  row.key,
                )] =
                row.value;
          }
        }
        for (final key in captured.core!.store.durableLocalTombstones) {
          localTombstones.add(
            meshFrontierScopeKey(
              MeshModule.keep,
              captured.core!.sourceScope,
              key,
            ),
          );
        }
      }
    }
    final extModules = common.intersection(_extendedModules);
    final resolvedEntries = <String, MeshEntry>{};
    final resolvedObjects = <String, Uint8List>{};
    if (extModules.isNotEmpty) {
      final groupScope = _extendedScope;
      for (final row in remote.index.entries.entries) {
        final module = row.value.module;
        if (!extModules.contains(module)) continue;
        final scopeKey = meshFrontierScopeKey(module, groupScope, row.key);
        final previous = _readVersions(frontiers[scopeKey] ?? const []);
        final incoming = <MeshVersion>[];
        for (final version in row.value.versions) {
          if (version.deleted) {
            incoming.add(_copyVersion(version));
            continue;
          }
          final bytes =
              payloads[version.id] ??
              payloads[meshPortableObjectId(
                row.key,
                module,
                version.id,
                version.hash!,
              )];
          if (bytes == null ||
              bytes.length != version.size ||
              !_constant(sha256.convert(bytes).bytes, version.hash!) ||
              version.inline != null && !_constant(bytes, version.inline!)) {
            throw _invalid;
          }
          payloads[version.id] = Uint8List.fromList(bytes);
          incoming.add(_copyVersion(version));
        }
        final frontier = MeshCausalFrontier.merge(module, [
          ...previous,
          ...incoming,
        ]);
        frontiers[scopeKey] = [
          for (final version in frontier) meshVersionJournalJson(version),
        ];
        for (final version in frontier) {
          _joinClock(clocks, version.clock);
        }
        if (frontier.isEmpty) continue;
        final winner = MeshCausalFrontier.winner(frontier);
        if (winner.deleted) continue;
        final bytes = _payloadFor(winner, payloads, previous, row.key, module);
        if (bytes == null) {
          skipped++;
          continue;
        }
        resolvedEntries[row.key] = MeshEntry(module, _copyVersion(winner));
        resolvedObjects[winner.id] = Uint8List.fromList(bytes);
      }
      _check(isCurrent);
      if (resolvedEntries.isNotEmpty) {
        final resolved = MeshSnapshot(
          MeshIndex(
            actorId: actorId,
            sequence: captured.journal.sequence + 1,
            modules: extModules,
            entries: Map.unmodifiable(resolvedEntries),
          ),
          Map.unmodifiable(resolvedObjects),
        );
        _validateSnapshot(resolved);
        final result = await _adapters.apply(resolved, isCurrent: isCurrent);
        received += result.received;
        skipped += result.skipped;
      }
    }
    _check(isCurrent);
    final outgoingModules = common;
    final outgoingEntries = <String, MeshEntry>{};
    final outgoingObjects = <String, Uint8List>{};
    if (coreOutgoing != null) {
      outgoingEntries.addAll(coreOutgoing.index.entries);
      outgoingObjects.addAll(coreOutgoing.objects);
    }
    if (extModules.isNotEmpty) {
      for (final row in frontiers.entries) {
        final scope = _parseScope(row.key);
        if (scope == null ||
            !extModules.contains(scope.module) ||
            scope.scope != _extendedScope) {
          continue;
        }
        final versions = _readVersions(row.value);
        final peer = remote.index.entries[scope.key];
        final peerVersions = peer?.versions ?? const <MeshVersion>[];
        final missing = versions
            .where(
              (version) =>
                  !peerVersions.any((other) => other.id == version.id) &&
                  !peerVersions.any(
                    (other) => meshClockDominates(other.clock, version.clock),
                  ),
            )
            .toList();
        final available = <MeshVersion>[];
        for (final version in missing) {
          if (version.deleted) {
            available.add(version);
            continue;
          }
          final bytes =
              payloads[version.id] ??
              _payloadFor(version, payloads, const [], scope.key, scope.module);
          if (bytes == null ||
              scope.module != MeshModule.loginState &&
                  !_adapters.safeToCache(scope.module, scope.key, bytes)) {
            skipped++;
            continue;
          }
          outgoingObjects[version.id] = Uint8List.fromList(bytes);
          available.add(version);
        }
        if (available.isNotEmpty) {
          outgoingEntries[scope.key] = MeshEntry.withVersions(
            scope.module,
            available.map(_copyVersion),
          );
        }
      }
    }
    final events =
        captured.core?.store.durableHistoryDeletes ??
        const <String, MeshHistoryDeletion>{};
    final outgoing = MeshSnapshot(
      MeshIndex(
        actorId: actorId,
        sequence: captured.journal.sequence + 1,
        modules: outgoingModules,
        entries: Map.unmodifiable(outgoingEntries),
        historyDeletes: outgoingModules.contains(MeshModule.history)
            ? events
            : const {},
      ),
      Map.unmodifiable(outgoingObjects),
    );
    _validateSnapshot(outgoing);
    final deleteMap = Map<String, Map<String, Object?>>.of(
      captured.journal.historyDeletes,
    )..addAll(captured.journalHistoryDeletes);
    if (common.contains(MeshModule.history)) {
      for (final event in remote.index.historyDeletes.values) {
        final key = meshHistoryDeleteScopeKey(event.sourceId, event.id);
        final previous = deleteMap[key];
        final value = meshHistoryDeletionJournalJson(event);
        if (previous != null && jsonEncode(previous) != jsonEncode(value)) {
          throw _invalid;
        }
        deleteMap[key] = value;
      }
    }
    final next = _journalWithPayloads(
      actorId: actorId,
      sequence: captured.journal.sequence + 1,
      clocks: clocks,
      completedModules: {...captured.journal.completedModules, ...common},
      frontiers: frontiers,
      historyDeletes: deleteMap,
      payloads: payloads,
      sourceBindings: sourceBindings,
      recordBindings: recordBindings,
      localTombstones: localTombstones,
    );
    _check(isCurrent);
    await _saveJournal(next, payloads, common.contains(MeshModule.loginState));
    _retainMemoryPayloads(frontiers, payloads);
    return (received: received, skipped: skipped, outgoing: outgoing);
  }

  _CoreCapture _captureCore(
    Set<MeshModule> modules,
    MeshReplicaJournal journal,
    bool Function() isCurrent,
  ) {
    final database = state.database;
    final config = state.config;
    final record = state.activeRecord;
    final sourceKey = state.activeSourceKey;
    if (database == null ||
        config == null ||
        record == null ||
        sourceKey.isEmpty ||
        !isCurrent()) {
      throw const MeshException('当前配置不可用，或已有同步在进行');
    }
    final parsedKey = parseSourceKey(sourceKey);
    final sourceUrl = parsedKey.isBridge
        ? record.bridgeConfigUrl
        : record.origin;
    final sites = {
      for (final site in config.sites)
        if (!site.hide &&
            !state.isSiteBlocked(site.key) &&
            isSafeMeshIdentifier(site.key))
          site.key,
    };
    if (!isSafeMeshSourceUrl(sourceUrl) || sites.isEmpty) {
      throw const MeshException('当前源不支持安全的局域网互通');
    }
    final sourceScope = webDavSourceDigest(sourceKey);
    final entries = <String, MeshEntry>{};
    final events = <String, MeshHistoryDeletion>{};
    for (final row in journal.frontiers.entries) {
      final scope = _parseScope(row.key);
      if (scope == null ||
          scope.scope != sourceScope ||
          !modules.contains(scope.module)) {
        continue;
      }
      final versions = _readVersions(row.value);
      if (versions.length != 1) throw _invalid;
      entries[scope.key] = MeshEntry.withVersions(scope.module, versions);
    }
    final sourceIds = (journal.sourceBindings[sourceScope] ?? const <String>[])
        .toSet();
    for (final row in journal.historyDeletes.entries) {
      final event = meshHistoryDeletionFromJournal(row.value);
      if (event != null && sourceIds.contains(event.sourceId)) {
        events[event.id] = event;
      }
    }
    final meshStore = MeshStore(
      database: database,
      actorId: actorId,
      sourceKey: sourceKey,
      sourceUrl: sourceUrl,
      siteKeys: sites,
    );
    meshStore.restoreCausalState(
      sequence: journal.sequence,
      entries: entries,
      historyDeletes: events,
      sourceIds: sourceIds,
      recordBindings: {
        for (final row in journal.recordBindings.entries)
          if (_parseScope(row.key) case final scope?
              when scope.scope == sourceScope && modules.contains(scope.module))
            scope.key: row.value,
      },
      localTombstones: {
        for (final key in journal.localTombstones)
          if (_parseScope(key) case final scope?
              when scope.scope == sourceScope && modules.contains(scope.module))
            scope.key,
      },
    );
    final snapshot = meshStore.capture(modules);
    return _CoreCapture(meshStore, snapshot, sourceScope);
  }

  String get _extendedScope => store.groupId == null
      ? 'profile:${webDavSourceDigest(state.paths.configDir)}'
      : 'group:${store.groupId}';

  _AdapterCapture _captureAdapters(
    MeshSnapshot adapterSnapshot,
    Set<MeshModule> modules,
    Map<String, List<Map<String, Object?>>> allFrontiers,
    Map<String, int> clocks,
    String groupId,
    Map<String, Uint8List> payloads,
  ) {
    final frontiers = <String, List<Map<String, Object?>>>{};
    final entries = <String, MeshEntry>{};
    final objects = <String, Uint8List>{};
    final groupScope = groupId;
    for (final row in adapterSnapshot.index.entries.entries) {
      final module = row.value.module;
      if (!modules.contains(module) || row.value.versions.length != 1) {
        throw _invalid;
      }
      final incoming = row.value.version;
      if (incoming.deleted) throw _invalid;
      final bytes = adapterSnapshot.objects[incoming.id];
      if (bytes == null ||
          bytes.length != incoming.size ||
          !_constant(sha256.convert(bytes).bytes, incoming.hash!) ||
          incoming.inline != null && !_constant(bytes, incoming.inline!)) {
        throw _invalid;
      }
      final scopeKey = meshFrontierScopeKey(module, groupScope, row.key);
      final existing = _readVersions(allFrontiers[scopeKey] ?? const []);
      final samePayload = existing
          .where((version) => _samePayload(version, incoming))
          .toList();
      late final List<MeshVersion> frontier;
      if (samePayload.isNotEmpty) {
        frontier = MeshCausalFrontier.merge(module, existing);
      } else {
        for (final version in existing) {
          if (version.id == incoming.id) throw _invalid;
        }
        final clock = <String, int>{};
        for (final version in [...existing, incoming]) {
          _joinClock(clock, version.clock);
        }
        final next = maxInt(clock[actorId] ?? 0, clocks[actorId] ?? 0);
        if (next >= meshMaxCounter) throw _invalid;
        clock[actorId] = next + 1;
        if (clock.length > meshMaxActors) throw _invalid;
        final version = MeshVersion(
          id: meshOperationId(
            actorId,
            '${module.name}:$groupScope:$row.key:${next + 1}',
            incoming.hash!,
            incoming.modifiedAt,
          ),
          clock: Map.unmodifiable(clock),
          modifiedAt: incoming.modifiedAt,
          size: incoming.size,
          hash: Uint8List.fromList(incoming.hash!),
          inline: incoming.inline == null
              ? null
              : Uint8List.fromList(incoming.inline!),
          file: incoming.file,
        );
        clocks[actorId] = next + 1;
        frontier = MeshCausalFrontier.merge(module, [...existing, version]);
      }
      _joinClock(clocks, incoming.clock);
      frontiers[scopeKey] = [
        for (final version in frontier) meshVersionJournalJson(version),
      ];
      for (final version in frontier) {
        if (_samePayload(version, incoming)) {
          payloads[version.id] = Uint8List.fromList(bytes);
        }
      }
    }
    final fullFrontiers = {...allFrontiers, ...frontiers};
    for (final row in fullFrontiers.entries) {
      final scope = _parseScope(row.key);
      if (scope == null ||
          scope.scope != groupScope ||
          !modules.contains(scope.module)) {
        continue;
      }
      final available = <MeshVersion>[];
      for (final version in _readVersions(row.value)) {
        if (version.deleted) {
          available.add(version);
          continue;
        }
        final bytes = _payloadFor(
          version,
          payloads,
          const [],
          scope.key,
          scope.module,
        );
        if (bytes == null ||
            scope.module != MeshModule.loginState &&
                !_adapters.safeToCache(scope.module, scope.key, bytes)) {
          continue;
        }
        available.add(version);
        objects[version.id] = Uint8List.fromList(bytes);
      }
      if (available.isNotEmpty) {
        entries[scope.key] = MeshEntry.withVersions(
          scope.module,
          available.map(_copyVersion),
        );
      }
    }
    return _AdapterCapture(entries, objects, frontiers);
  }

  Future<MeshReplicaJournal> _loadJournal() async {
    final journal = await store.loadJournal();
    if (journal == null) {
      return MeshReplicaJournal(
        actorId: actorId,
        groupId: store.groupId,
        sequence: 0,
        clocks: const {},
        completedModules: const {},
      );
    }
    if (journal.actorId != actorId || journal.groupId != store.groupId) {
      throw _invalid;
    }
    return journal;
  }

  void _validateRemoteExtended(MeshSnapshot snapshot) {
    for (final row in snapshot.index.entries.entries) {
      if (!_extendedModules.contains(row.value.module)) continue;
      for (final version in row.value.versions) {
        if (version.deleted) continue;
        final bytes =
            snapshot.objects[version.id] ??
            snapshot.objects[meshPortableObjectId(
              row.key,
              row.value.module,
              version.id,
              version.hash!,
            )] ??
            version.inline;
        if (bytes == null || version.file != row.key.startsWith('file/')) {
          throw _invalid;
        }
        final projected = _adapters.project(row.value.module, row.key, bytes);
        if (projected == null ||
            !_constant(projected, bytes) ||
            row.value.module != MeshModule.loginState &&
                !_adapters.safeToCache(row.value.module, row.key, bytes)) {
          throw _invalid;
        }
      }
    }
  }

  MeshReplicaJournal _journalWithPayloads({
    required String actorId,
    required int sequence,
    required Map<String, int> clocks,
    required Set<MeshModule> completedModules,
    required Map<String, List<Map<String, Object?>>> frontiers,
    required Map<String, Map<String, Object?>> historyDeletes,
    required Map<String, Uint8List> payloads,
    required Map<String, List<String>> sourceBindings,
    required Map<String, String> recordBindings,
    required Set<String> localTombstones,
  }) {
    final objects = <String, String>{};
    for (final row in frontiers.entries) {
      final scope = _parseScope(row.key);
      if (scope == null) throw _invalid;
      if (store.groupId == null ||
          !_extendedModules.contains(scope.module) ||
          scope.module == MeshModule.loginState) {
        continue;
      }
      for (final version in _readVersions(row.value)) {
        if (version.deleted) continue;
        final bytes = _payloadFor(
          version,
          payloads,
          const [],
          scope.key,
          scope.module,
        );
        if (bytes != null &&
            _adapters.safeToCache(scope.module, scope.key, bytes)) {
          objects[version.id] = base64Encode(bytes);
        }
      }
    }
    return MeshReplicaJournal(
      actorId: actorId,
      groupId: store.groupId,
      sequence: sequence,
      clocks: Map.unmodifiable(clocks),
      completedModules: Set.unmodifiable(completedModules),
      frontiers: _freezeFrontiers(frontiers),
      historyDeletes: Map.unmodifiable(historyDeletes),
      objects: Map.unmodifiable(objects),
      sourceBindings: Map.unmodifiable(sourceBindings),
      recordBindings: Map.unmodifiable(recordBindings),
      localTombstones: Set.unmodifiable(localTombstones),
    );
  }

  Future<void> _saveJournal(
    MeshReplicaJournal journal,
    Map<String, Uint8List> payloads,
    bool sensitiveSelected,
  ) async {
    if (sensitiveSelected && _hasSensitiveVersions(journal)) {
      final sensitive = <String, Uint8List>{};
      for (final row in journal.frontiers.entries) {
        final scope = _parseScope(row.key);
        if (scope?.module != MeshModule.loginState) continue;
        for (final version in _readVersions(row.value)) {
          if (version.deleted) continue;
          final bytes = _payloadFor(
            version,
            payloads,
            const [],
            scope!.key,
            scope.module,
          );
          final safe = bytes == null
              ? null
              : _adapters.project(scope.module, scope.key, bytes);
          if (bytes != null && safe != null && _constant(bytes, safe)) {
            sensitive[version.id] = bytes;
          }
        }
      }
      await store.saveSensitiveObjects(journal, sensitive);
    }
    await store.saveJournal(journal);
  }

  static bool _hasSensitiveVersions(MeshReplicaJournal journal) => journal
      .frontiers
      .keys
      .any((key) => _parseScope(key)?.module == MeshModule.loginState);

  void _retainMemoryPayloads(
    Map<String, List<Map<String, Object?>>> frontiers,
    Map<String, Uint8List> payloads,
  ) {
    final retained = <String, Uint8List>{};
    var total = 0;
    for (final row in frontiers.entries) {
      final scope = _parseScope(row.key);
      if (scope == null) throw _invalid;
      if (!_extendedModules.contains(scope.module)) continue;
      for (final version in _readVersions(row.value)) {
        if (version.deleted) continue;
        final bytes = _payloadFor(
          version,
          payloads,
          const [],
          scope.key,
          scope.module,
        );
        if (bytes == null) continue;
        total += bytes.length;
        if (total > 32 * 1024 * 1024) throw _invalid;
        retained[version.id] = Uint8List.fromList(bytes);
      }
    }
    _memoryPayloads
      ..clear()
      ..addAll(retained);
  }

  void _check(bool Function() isCurrent) {
    if (!isCurrent()) throw _cancelled;
  }

  static void _validateSnapshot(MeshSnapshot snapshot) {
    MeshCodec.encode(snapshot.index);
    for (final row in snapshot.index.entries.entries) {
      for (final version in row.value.versions) {
        if (version.deleted) continue;
        final bytes =
            snapshot.objects[version.id] ??
            snapshot.objects[meshPortableObjectId(
              row.key,
              row.value.module,
              version.id,
              version.hash!,
            )] ??
            version.inline;
        if (bytes == null ||
            bytes.length != version.size ||
            !_constant(sha256.convert(bytes).bytes, version.hash!) ||
            version.inline != null && !_constant(bytes, version.inline!)) {
          throw _invalid;
        }
      }
    }
    for (final row in snapshot.objects.entries) {
      var matched = false;
      for (final entry in snapshot.index.entries.entries) {
        for (final version in entry.value.versions) {
          if (version.deleted || version.hash == null) continue;
          if (row.key != version.id &&
              row.key !=
                  meshPortableObjectId(
                    entry.key,
                    entry.value.module,
                    version.id,
                    version.hash!,
                  )) {
            continue;
          }
          matched = true;
          if (row.value.length != version.size ||
              !_constant(sha256.convert(row.value).bytes, version.hash!) ||
              version.inline != null &&
                  !_constant(row.value, version.inline!)) {
            throw _invalid;
          }
        }
      }
      if (!matched) throw _invalid;
    }
  }

  static List<MeshVersion> _readVersions(List<Map<String, Object?>> values) {
    final versions = <MeshVersion>[];
    for (final value in values) {
      final version = meshVersionFromJournal(value);
      if (version == null) throw _invalid;
      versions.add(version);
    }
    return versions;
  }

  static Map<String, List<Map<String, Object?>>> _freezeFrontiers(
    Map<String, List<Map<String, Object?>>> value,
  ) => Map.unmodifiable({
    for (final row in value.entries)
      row.key: List<Map<String, Object?>>.unmodifiable(
        row.value.map((item) => Map<String, Object?>.unmodifiable(item)),
      ),
  });

  static MeshReplicaJournal _withEvent(
    MeshReplicaJournal journal,
    MeshHistoryDeletion event,
  ) {
    final deletes = Map<String, Map<String, Object?>>.of(journal.historyDeletes)
      ..[meshHistoryDeleteScopeKey(event.sourceId, event.id)] =
          meshHistoryDeletionJournalJson(event);
    return MeshReplicaJournal(
      actorId: journal.actorId,
      groupId: journal.groupId,
      sequence: journal.sequence,
      clocks: journal.clocks,
      completedModules: journal.completedModules,
      frontiers: journal.frontiers,
      historyDeletes: Map.unmodifiable(deletes),
      objects: journal.objects,
      sourceBindings: journal.sourceBindings,
      recordBindings: journal.recordBindings,
      localTombstones: journal.localTombstones,
    );
  }

  static Uint8List? _payloadFor(
    MeshVersion version,
    Map<String, Uint8List> payloads,
    List<MeshVersion> previous,
    String key,
    MeshModule module,
  ) {
    final direct =
        payloads[version.id] ??
        payloads[meshPortableObjectId(
          key,
          module,
          version.id,
          version.hash ?? const [],
        )];
    if (direct != null &&
        direct.length == version.size &&
        _constant(sha256.convert(direct).bytes, version.hash!)) {
      return direct;
    }
    for (final candidate in previous) {
      if (_samePayload(candidate, version)) {
        for (final bytes in payloads.values) {
          if (bytes.length == version.size &&
              _constant(sha256.convert(bytes).bytes, version.hash!)) {
            return bytes;
          }
        }
      }
    }
    return version.inline == null ? null : Uint8List.fromList(version.inline!);
  }

  static bool _samePayload(MeshVersion a, MeshVersion b) =>
      !a.deleted &&
      !b.deleted &&
      a.size == b.size &&
      a.file == b.file &&
      a.hash != null &&
      b.hash != null &&
      _constant(a.hash!, b.hash!);
  static void _joinClock(Map<String, int> target, Map<String, int> source) {
    for (final entry in source.entries) {
      if ((target[entry.key] ?? 0) < entry.value) {
        target[entry.key] = entry.value;
      }
    }
    if (target.length > meshMaxActors) throw _invalid;
  }

  static int maxInt(int a, int b) => a > b ? a : b;
  static bool _constant(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var different = 0;
    for (var i = 0; i < a.length; i++) {
      different |= a[i] ^ b[i];
    }
    return different == 0;
  }

  static MeshVersion _copyVersion(MeshVersion v) => MeshVersion(
    id: v.id,
    clock: Map.unmodifiable(v.clock),
    modifiedAt: v.modifiedAt,
    size: v.size,
    hash: v.hash == null ? null : Uint8List.fromList(v.hash!),
    inline: v.inline == null ? null : Uint8List.fromList(v.inline!),
    file: v.file,
  );

  static String _snapshotSignature(MeshSnapshot snapshot) {
    final entries =
        snapshot.index.entries.entries
            .map(
              (row) => jsonEncode([
                row.key,
                row.value.module.name,
                for (final v in row.value.versions)
                  [
                    v.id,
                    v.clock,
                    v.modifiedAt,
                    v.size,
                    v.hash,
                    v.file,
                    v.inline,
                  ],
              ]),
            )
            .toList()
          ..sort();
    final objects =
        snapshot.objects.entries
            .map((row) => '${row.key}:${sha256.convert(row.value)}')
            .toList()
          ..sort();
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              snapshot.index.actorId,
              snapshot.index.sequence,
              snapshot.index.modules.map((m) => m.name).toList()..sort(),
              entries,
              objects,
            ]),
          ),
        )
        .toString();
  }

  static ({MeshModule module, String scope, String key})? _parseScope(
    String raw,
  ) {
    try {
      final value = jsonDecode(raw);
      if (value is! List ||
          value.length != 3 ||
          value[0] is! String ||
          value[1] is! String ||
          value[2] is! String ||
          jsonEncode(value) != raw) {
        return null;
      }
      MeshModule? module;
      for (final candidate in MeshModule.values) {
        if (candidate.name == value[0]) module = candidate;
      }
      if (module == null) return null;
      return (
        module: module,
        scope: value[1] as String,
        key: value[2] as String,
      );
    } catch (_) {
      return null;
    }
  }
}

final class _CoreCapture {
  const _CoreCapture(this.store, this.snapshot, this.sourceScope);
  final MeshStore store;
  final MeshSnapshot snapshot;
  final String sourceScope;
}

final class _AdapterCapture {
  const _AdapterCapture(this.entries, this.objects, this.frontiers);
  final Map<String, MeshEntry> entries;
  final Map<String, Uint8List> objects;
  final Map<String, List<Map<String, Object?>>> frontiers;
}

final class _ReplicaCapture {
  _ReplicaCapture(
    this.signature,
    this.modules,
    this.core,
    this.adapterBefore,
    this.frontiers,
    this.clocks,
    this.journal,
    this.sourceScope,
  );
  final String signature;
  final Set<MeshModule> modules;
  final _CoreCapture? core;
  final MeshSnapshot? adapterBefore;
  final Map<String, List<Map<String, Object?>>> frontiers;
  final Map<String, int> clocks;
  final MeshReplicaJournal journal;
  final String? sourceScope;
  final Map<String, Map<String, Object?>> journalHistoryDeletes = {};
}
