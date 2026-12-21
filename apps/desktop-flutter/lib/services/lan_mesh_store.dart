/// Single foreground LAN Mesh transaction. Never deletes user history/favorites.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/lan_mesh.dart';
import '../core/lan_mesh_records.dart';
import '../core/source_key.dart';
import '../core/webdav_sync.dart'
    show webDavEpisodeIdDigest, webDavSourceDigest;
import 'storage.dart';

const _changed = MeshException('本地来源或记录已变化，请重新发起互通');
const _invalid = MeshException('局域网互通数据无效，未写入');

/// One instance per manual synchronization session. Causal state is session-only.
/// sourceUrl must be the original public subscription, never a bridge gateway.
class MeshStore {
  MeshStore({
    required this.database,
    required this.actorId,
    required this.sourceKey,
    required this.sourceUrl,
    required Set<String> siteKeys,
  }) : siteKeys = Set.unmodifiable(siteKeys);

  final AppDatabase database;
  final String actorId, sourceKey, sourceUrl;
  final Set<String> siteKeys;
  final Expando<_Capture> _captures = Expando<_Capture>();
  final Map<String, _Offer> _localVersions = {};
  Map<String, _Offer> _received = {};
  Map<String, MeshRecord> _knownKeys = {};
  Map<String, MeshVersion> _suppressions = {};
  Map<String, MeshHistoryDeletion> _events = {};
  Set<String> _sourceIds = {};
  Map<String, String> _versionSignatures = {};
  Map<String, MeshEntry> _restoredEntries = {};
  Map<String, MeshEntry> _durableEntries = {};
  Map<String, String> _recordBindings = {};
  Set<String> _localTombstones = {};
  final Map<String, int> _seenKeeps = {}, _removedKeeps = {};
  int _sequence = 0;

  /// Restore validated causal metadata for this source-scoped compatibility
  /// store. Payloads are rebuilt from the current DB snapshot, never loaded
  /// from a plaintext cache.
  void restoreCausalState({
    required int sequence,
    required Map<String, MeshEntry> entries,
    required Map<String, MeshHistoryDeletion> historyDeletes,
    Set<String> sourceIds = const {},
    Map<String, String> recordBindings = const {},
    Set<String> localTombstones = const {},
  }) {
    if (sequence < 0 ||
        sequence > meshMaxCounter ||
        entries.length > meshMaxItems ||
        historyDeletes.length > meshMaxItems) {
      throw _invalid;
    }
    final restored = <String, MeshEntry>{};
    for (final row in entries.entries) {
      if (!_validItemKey(row.key, row.value.module) ||
          !row.value.module.recordLike ||
          row.value.versions.length != 1 ||
          !isValidMeshVersion(row.value.version)) {
        throw _invalid;
      }
      restored[row.key] = _copyEntry(row.value);
    }
    final events = <String, MeshHistoryDeletion>{};
    for (final row in historyDeletes.entries) {
      if (row.key != row.value.id || !isValidMeshHistoryDeletion(row.value)) {
        throw _invalid;
      }
      events[row.key] = row.value;
    }
    if (sourceIds.length > meshMaxActors ||
        !sourceIds.every(isMeshId) ||
        !events.values.every((event) => sourceIds.contains(event.sourceId))) {
      throw _invalid;
    }
    if (recordBindings.length > meshMaxItems) throw _invalid;
    final bindings = <String, String>{};
    for (final row in recordBindings.entries) {
      final entry = restored[row.key];
      if (entry == null || !_validItemKey(row.key, entry.module)) {
        throw _invalid;
      }
      try {
        final logical = jsonDecode(row.value);
        if (logical is! List ||
            logical.length != 3 ||
            logical[0] != entry.module.name ||
            logical[1] is! String ||
            logical[2] is! String ||
            !isSafeMeshIdentifier(logical[1] as String) ||
            !isSafeMeshIdentifier(logical[2] as String) ||
            jsonEncode(logical) != row.value) {
          throw _invalid;
        }
      } catch (_) {
        throw _invalid;
      }
      bindings[row.key] = row.value;
    }
    if (localTombstones.length > meshMaxItems) throw _invalid;
    for (final key in localTombstones) {
      final entry = restored[key];
      if (entry == null ||
          entry.module != MeshModule.keep ||
          !entry.version.deleted ||
          !bindings.containsKey(key) ||
          entry.version.id !=
              meshOperationId(
                actorId,
                'keep-removed:$key',
                Uint8List(32),
                entry.version.modifiedAt,
              )) {
        throw _invalid;
      }
    }
    _sequence = sequence;
    _restoredEntries = restored;
    _durableEntries = Map.of(restored);
    _events = events;
    _sourceIds = Set.of(sourceIds);
    _recordBindings = bindings;
    _localTombstones = Set.of(localTombstones);
    _suppressions = {
      for (final row in restored.entries)
        if (row.value.version.deleted && bindings.containsKey(row.key))
          bindings[row.key]!: row.value.version,
    };
    for (final row in restored.entries) {
      final logical = bindings[row.key];
      if (logical == null || row.value.module != MeshModule.keep) continue;
      if (row.value.version.deleted) {
        _removedKeeps[logical] = row.value.version.modifiedAt;
      } else {
        _seenKeeps[logical] = row.value.version.modifiedAt;
      }
    }
  }

  Map<String, MeshEntry> get durableEntries =>
      Map.unmodifiable(_durableEntries);
  Map<String, MeshHistoryDeletion> get durableHistoryDeletes =>
      Map.unmodifiable(_events);
  Set<String> get durableSourceIds => Set.unmodifiable(_sourceIds);
  Map<String, String> get durableRecordBindings =>
      Map.unmodifiable(_recordBindings);
  Set<String> get durableLocalTombstones => Set.unmodifiable(_localTombstones);

  void _collectLocalClears() {
    final time = database.portableHistoryClearTimes()[sourceKey];
    if (time == null || time <= 0 || _sourceIds.length != 1) return;
    final sourceId = _sourceIds.single;
    final hash = Uint8List.fromList(
      sha256.convert(utf8.encode(jsonEncode([sourceId, time]))).bytes,
    );
    final id = meshOperationId(actorId, 'history-clear:$sourceId', hash, time);
    _events[id] = MeshHistoryDeletion(
      id: id,
      sourceId: sourceId,
      configType: 0,
      scope: 'all',
      historyKey: '',
      siteKey: '',
      vodId: '',
      deletedAt: time,
    );
    if (_events.length > meshMaxItems) throw _invalid;
  }

  String get _sourceDigest => webDavSourceDigest(sourceKey);
  String _configKey(ConfigRecord record) => record.sourceKey.isEmpty
      ? LocalSourceKey.of(record.origin)
      : record.sourceKey;
  String _configAddress(ConfigRecord record) =>
      parseSourceKey(_configKey(record)).isBridge
      ? record.bridgeConfigUrl
      : record.origin;

  ConfigRecord _requireContext() {
    if (!isMeshId(actorId) ||
        !isSafeMeshSourceUrl(sourceUrl) ||
        siteKeys.isEmpty ||
        !siteKeys.every(isSafeMeshIdentifier)) {
      throw _invalid;
    }
    final key = parseSourceKey(sourceKey);
    final config = database.activeConfig();
    if (config == null ||
        _configKey(config) != sourceKey ||
        _configAddress(config) != sourceUrl) {
      throw _changed;
    }
    if (key.isLocal) {
      if (LocalSourceKey.of(sourceUrl) != sourceKey ||
          config.bridgeDevice.isNotEmpty ||
          config.bridgeInterfaceKey.isNotEmpty ||
          config.bridgeConfigUrl.isNotEmpty ||
          config.bridgeTransport.isNotEmpty ||
          (config.contentType?.startsWith('android-') ?? false)) {
        throw _invalid;
      }
    } else if (key.isBridge) {
      if (config.bridgeInterfaceKey != key.interfaceKey ||
          config.bridgeConfigUrl.isEmpty ||
          config.origin == sourceUrl) {
        throw _invalid;
      }
    } else {
      throw _invalid;
    }
    // A public URL that identifies multiple configured sources is not proof.
    if (database
            .listConfigs()
            .where((c) => _configAddress(c) == sourceUrl)
            .length !=
        1) {
      throw _invalid;
    }
    return config;
  }

  void _check(bool Function() isCurrent) {
    if (!isCurrent()) throw _changed;
    _requireContext();
  }

  _State _readState(Set<MeshModule> modules) {
    final config = _requireContext();
    final history = modules.contains(MeshModule.history)
        ? database.allHistory(sourceKey: sourceKey)
        : <PlaybackHistory>[];
    final favorites = modules.contains(MeshModule.keep)
        ? database.listFavorites()
        : <FavoriteEntry>[];
    final deletionSources = {sourceKey, '', WebDavSourceKey.of(_sourceDigest)};
    final tombstones = modules.contains(MeshModule.history)
        ? database
              .webDavHistoryDeletions()
              .where((row) => deletionSources.contains(row['source_key']))
              .map(
                (row) => <String, Object?>{
                  for (final key in row.keys) key: row[key],
                },
              )
              .toList()
        : <Map<String, Object?>>[];
    final fingerprints = <String>[
      jsonEncode([
        'config',
        config.id,
        config.sourceKey,
        config.origin,
        config.bridgeConfigUrl,
        config.bridgeInterfaceKey,
        config.contentHash,
        config.updatedAt.millisecondsSinceEpoch,
        database.configVersionBySourceKey(sourceKey),
      ]),
      for (final row in history)
        jsonEncode([
          'h',
          row.id,
          row.sourceKey,
          row.siteKey,
          row.vodId,
          row.vodName,
          row.vodPic,
          row.flag,
          row.episodeName,
          row.episodeId,
          row.positionMs,
          row.durationMs,
          row.updatedAt,
          row.completed,
          row.vodYear,
          row.tmdbId,
          row.mediaType,
        ]),
      for (final row in favorites)
        jsonEncode([
          'k',
          row.id,
          row.kind,
          row.sourceDigest,
          row.siteKey,
          row.targetId,
          row.title,
          row.subtitle,
          row.vodPic,
          row.updatedAt,
        ]),
      for (final row in tombstones) jsonEncode(['d', row]),
    ]..sort();
    return _State(
      history,
      favorites,
      tombstones,
      sha256.convert(utf8.encode(jsonEncode(fingerprints))).toString(),
    );
  }

  ({Map<String, MeshRecord> records, int skipped}) _nativeRecords(
    _State state,
  ) {
    final result = <String, MeshRecord>{};
    var skipped = 0;
    final latest = <String, PlaybackHistory>{};
    for (final row in state.history) {
      if (!siteKeys.contains(row.siteKey)) {
        skipped++;
        continue;
      }
      final key = jsonEncode([row.siteKey, row.vodId]);
      final old = latest[key];
      if (old == null ||
          row.updatedAt > old.updatedAt ||
          row.updatedAt == old.updatedAt && row.id > old.id) {
        latest[key] = row;
      }
    }
    final source = MeshSource.local(sourceUrl);
    for (final row in latest.values) {
      final record = MeshRecord.history(
        source: source,
        siteKey: row.siteKey,
        vodId: row.vodId,
        vodName: row.vodName,
        flag: row.flag,
        episodeName: row.episodeName,
        episodeId: row.episodeId,
        positionMs: row.positionMs,
        durationMs: row.durationMs,
        updatedAt: row.updatedAt,
      );
      if (record == null) {
        skipped++;
        continue;
      }
      result[record.logicalKey] = record;
    }
    for (final row in state.favorites) {
      if (row.kind != 'vod' ||
          row.sourceDigest != _sourceDigest ||
          !siteKeys.contains(row.siteKey)) {
        skipped++;
        continue;
      }
      final record = MeshRecord.keep(
        source: source,
        siteKey: row.siteKey,
        vodId: row.targetId,
        vodName: row.title,
        updatedAt: row.updatedAt,
      );
      if (record == null) {
        skipped++;
        continue;
      }
      result[record.logicalKey] = record;
    }
    return (records: result, skipped: skipped);
  }

  bool _locallyDeleted(MeshRecord record, _State state) =>
      record.module == MeshModule.history &&
      state.tombstones.any((row) {
        final deletedEpisode = row['episode_id'];
        return row['site_key'] == record.siteKey &&
            row['vod_id'] == record.vodId &&
            row['flag'] == record.flag &&
            deletedEpisode is String &&
            (deletedEpisode == record.episodeId ||
                webDavEpisodeIdDigest(deletedEpisode) == record.episodeId) &&
            row['deleted_at'] is int &&
            (row['deleted_at'] as int) >= record.updatedAt;
      });

  bool _eventDeleted(MeshRecord record, Iterable<MeshHistoryDeletion> events) =>
      events.any((event) {
        if (record.matchesDeletionScope(event)) return true;
        if (record.module != MeshModule.history ||
            record.source.identity.isNotEmpty ||
            !_sourceIds.contains(event.sourceId) ||
            record.updatedAt > event.deletedAt) {
          return false;
        }
        return switch (event.scope) {
          'all' => true,
          'site' => record.siteKey == event.siteKey,
          'item' =>
            record.historyKey == event.historyKey ||
                record.siteKey == event.siteKey && record.vodId == event.vodId,
          _ => false,
        };
      });

  MeshSnapshot capture(Set<MeshModule> modules) {
    final selected = Set<MeshModule>.unmodifiable(modules);
    final state = _readState(selected);
    if (selected.contains(MeshModule.history)) _collectLocalClears();
    final native = _nativeRecords(state);
    for (final record in native.records.values) {
      _knownKeys[record.key] = record;
      _recordBindings[record.key] = record.logicalKey;
      final restored = _restoredEntries[record.key];
      if (restored == null) continue;
      if (restored.version.deleted) {
        _suppressions[record.logicalKey] = restored.version;
        continue;
      }
      final bytes = record.bytes;
      if (restored.version.modifiedAt == record.updatedAt &&
          restored.version.size == bytes.length &&
          _sameBytes(sha256.convert(bytes).bytes, restored.version.hash!)) {
        _localVersions[record.logicalKey] = _Offer(
          record,
          _copyEntry(restored),
          bytes,
        );
      }
    }
    if (native.records.length > meshMaxItems) throw _invalid;
    if (selected.contains(MeshModule.keep)) {
      final current = native.records.values.where(
        (r) => r.module == MeshModule.keep,
      );
      final keys = current.map((r) => r.logicalKey).toSet();
      for (final key
          in _seenKeeps.keys.where((key) => !keys.contains(key)).toList()) {
        _removedKeeps[key] = _seenKeeps.remove(key)!;
        for (final binding in _recordBindings.entries.where(
          (row) => row.value == key,
        )) {
          final previous = _durableEntries[binding.key];
          if (previous == null || previous.version.deleted) continue;
          final clock = Map<String, int>.of(previous.version.clock);
          if ((clock[actorId] ?? 0) >= meshMaxCounter) throw _invalid;
          clock[actorId] = (clock[actorId] ?? 0) + 1;
          final tombstone = MeshVersion(
            id: meshOperationId(
              actorId,
              'keep-removed:${binding.key}',
              Uint8List(32),
              previous.version.modifiedAt,
            ),
            clock: Map.unmodifiable(clock),
            modifiedAt: previous.version.modifiedAt,
            size: 0,
            hash: null,
          );
          _durableEntries[binding.key] = MeshEntry(MeshModule.keep, tombstone);
          _suppressions[key] = tombstone;
          _localTombstones.add(binding.key);
        }
      }
      for (final record in current) {
        _seenKeeps[record.logicalKey] = record.updatedAt;
      }
    }
    final offers = <String, _Offer>{};
    for (final record in native.records.values) {
      if (_locallyDeleted(record, state) ||
          _eventDeleted(record, _events.values)) {
        continue;
      }
      final received = _received[record.logicalKey];
      _Offer offer;
      if (received != null &&
          received.localFingerprint == record.valueFingerprint) {
        if (!received.record.forwardable ||
            received.record.source.url != sourceUrl ||
            received.record.source.aliases.any((url) => url != sourceUrl)) {
          continue;
        }
        offer =
            received; // Exact validated bytes, original author and clock only.
      } else {
        final previous = _localVersions[record.logicalKey];
        if (previous != null &&
            previous.record.valueFingerprint == record.valueFingerprint) {
          offer = previous;
        } else {
          final bytes = record.bytes;
          final hash = Uint8List.fromList(sha256.convert(bytes).bytes);
          final clock = <String, int>{};
          for (final prior in [previous, received].nonNulls) {
            for (final e in prior.entry.version.clock.entries) {
              if ((clock[e.key] ?? 0) < e.value) clock[e.key] = e.value;
            }
          }
          final restored = _restoredEntries[record.key];
          if (restored != null) {
            for (final e in restored.version.clock.entries) {
              if ((clock[e.key] ?? 0) < e.value) clock[e.key] = e.value;
            }
          }
          final deletion = _suppressions[record.logicalKey];
          if (deletion != null) {
            for (final e in deletion.clock.entries) {
              if ((clock[e.key] ?? 0) < e.value) clock[e.key] = e.value;
            }
          }
          if ((clock[actorId] ?? 0) >= meshMaxCounter) throw _invalid;
          clock[actorId] = (clock[actorId] ?? 0) + 1;
          if (clock.length > meshMaxActors) throw _invalid;
          final version = MeshVersion(
            id: meshOperationId(actorId, record.key, hash, record.updatedAt),
            clock: Map.unmodifiable(clock),
            modifiedAt: record.updatedAt,
            size: bytes.length,
            hash: hash,
          );
          offer = _Offer(record, MeshEntry(record.module, version), bytes);
          _localVersions[record.logicalKey] = offer;
        }
      }
      final suppression = _suppressions[record.logicalKey];
      if (suppression != null &&
          meshDeletionSuppresses(suppression, offer.entry.version)) {
        continue;
      }
      offers[offer.record.key] = offer;
      _knownKeys[offer.record.key] = offer.record;
      _recordBindings[offer.record.key] = offer.record.logicalKey;
      _versionSignatures[offer.entry.version.id] = _versionSignature(
        offer.record.key,
        offer.entry,
      );
      _durableEntries[offer.record.key] = _copyEntry(offer.entry);
    }
    if (_sequence >= meshMaxCounter) throw _invalid;
    final tombstones = <String, MeshEntry>{
      for (final row in _durableEntries.entries)
        if (_localTombstones.contains(row.key) &&
            selected.contains(row.value.module) &&
            row.value.version.deleted)
          row.key: _copyEntry(row.value),
    };
    final snapshot = _snapshot(
      actorId,
      selected,
      offers,
      ++_sequence,
      historyDeletes: selected.contains(MeshModule.history)
          ? _events
          : const {},
      extraEntries: tombstones,
    );
    _captures[snapshot] = _Capture(
      state.fingerprint,
      _snapshotSignature(snapshot),
      selected,
      offers,
      native.skipped,
    );
    return snapshot;
  }

  /// All writes and alias cleanup run in one IMMEDIATE transaction, after an
  /// exact SQLite snapshot recheck. Any cancellation rolls the whole batch back.
  ({int received, int skipped, MeshSnapshot outgoing}) merge(
    MeshSnapshot before,
    MeshSnapshot remote, {
    required bool Function() isCurrent,
  }) {
    final captured = _captures[before];
    if (captured == null || captured.signature != _snapshotSignature(before)) {
      throw _changed;
    }
    _check(isCurrent);
    if (!isMeshId(remote.index.actorId) ||
        remote.index.sequence < 0 ||
        remote.index.sequence > meshMaxCounter ||
        remote.index.entries.length > meshMaxItems ||
        remote.index.historyDeletes.length > meshMaxItems) {
      throw _invalid;
    }
    final common = captured.modules.intersection(remote.index.modules);
    var skipped = captured.skipped;
    final versionSignatures = Map<String, String>.of(_versionSignatures);
    final valid = <_Offer>[];
    final tombstones = <MapEntry<String, MeshEntry>>[];
    final owners = <String, int>{};
    for (final entry in remote.index.entries.values) {
      if (!entry.module.recordLike || entry.versions.length != 1) {
        throw _invalid;
      }
      owners.update(entry.version.id, (n) => n + 1, ifAbsent: () => 1);
    }
    for (final row in remote.index.entries.entries) {
      final entry = row.value;
      final version = entry.version;
      if (!common.contains(entry.module) ||
          !isValidMeshVersion(version) ||
          owners[version.id] != 1 ||
          !_validItemKey(row.key, entry.module)) {
        skipped++;
        continue;
      }
      if (version.deleted) {
        tombstones.add(MapEntry(row.key, _copyEntry(entry)));
        continue;
      }
      final bytes = remote.objects[version.id];
      if (bytes == null ||
          bytes.length != version.size ||
          !_sameBytes(sha256.convert(bytes).bytes, version.hash!) ||
          version.inline != null && !_sameBytes(bytes, version.inline!)) {
        skipped++;
        continue;
      }
      final record = MeshRecord.tryDecode(bytes, entry.module);
      if (record == null ||
          record.key != row.key ||
          record.updatedAt != version.modifiedAt ||
          !siteKeys.contains(record.siteKey) ||
          !record.source.matchesAddress(sourceUrl)) {
        skipped++;
        continue;
      }
      valid.add(_Offer(record, _copyEntry(entry), Uint8List.fromList(bytes)));
    }
    final ids = {
      ..._sourceIds,
      for (final item in valid)
        if (item.record.source.identity.isNotEmpty) item.record.source.identity,
    };
    final bindings = {
      for (final item in valid)
        jsonEncode([
          item.record.source.stableIdentity,
          (item.record.source.addresses.toList()..sort()),
        ]),
    };
    final ambiguousSource = ids.length > 1 || bindings.length > 1;
    if (ambiguousSource) {
      skipped += valid.length;
      valid.clear();
    }
    final mappedIds = ambiguousSource ? _sourceIds : ids;
    void recordVersion(String key, MeshEntry entry) {
      final signature = _versionSignature(key, entry);
      final previous = versionSignatures[entry.version.id];
      if (previous != null && previous != signature) throw _invalid;
      versionSignatures[entry.version.id] = signature;
    }

    for (final item in valid) {
      recordVersion(item.record.key, item.entry);
    }
    final events = Map<String, MeshHistoryDeletion>.of(_events);
    if (common.contains(MeshModule.history)) {
      for (final row in remote.index.historyDeletes.entries) {
        final event = row.value;
        if (row.key != event.id ||
            !isValidMeshHistoryDeletion(event) ||
            !mappedIds.contains(event.sourceId)) {
          skipped++;
          continue;
        }
        final previous = events[event.id];
        if (previous != null &&
            _eventSignature(previous) != _eventSignature(event)) {
          throw _invalid;
        }
        events[event.id] = event;
      }
    } else {
      skipped += remote.index.historyDeletes.length;
    }
    final suppressions = Map<String, MeshVersion>.of(_suppressions);
    final known = Map<String, MeshRecord>.of(_knownKeys);
    final durableEntries = Map<String, MeshEntry>.of(_durableEntries);
    final recordBindings = Map<String, String>.of(_recordBindings);
    final localTombstones = Set<String>.of(_localTombstones);
    for (final item in valid) {
      known[item.record.key] = item.record;
      recordBindings[item.record.key] = item.record.logicalKey;
    }
    for (final row in tombstones) {
      final record = known[row.key];
      if (record == null || record.module != row.value.module) {
        skipped++;
        continue;
      }
      recordVersion(row.key, row.value);
      final previous = suppressions[record.logicalKey];
      if (previous == null ||
          meshClockDominates(row.value.version.clock, previous.clock) ||
          !meshClockDominates(previous.clock, row.value.version.clock) &&
              (row.value.version.modifiedAt > previous.modifiedAt ||
                  row.value.version.modifiedAt == previous.modifiedAt &&
                      row.value.version.id.compareTo(previous.id) > 0)) {
        suppressions[record.logicalKey] = row.value.version;
        recordBindings[row.key] = record.logicalKey;
        if (_durableEntries[row.key]?.version.id != row.value.version.id) {
          localTombstones.remove(row.key);
        }
        durableEntries[row.key] = _copyEntry(row.value);
      }
      skipped++; // Recognized remote deletion suppresses only; never local DELETE.
    }
    final counts = <String, int>{};
    for (final item in valid) {
      counts.update(item.record.logicalKey, (n) => n + 1, ifAbsent: () => 1);
    }
    final received = Map<String, _Offer>.of(_received);
    var applied = 0;
    late MeshSnapshot outgoing;
    database.runInTransaction(() {
      _check(isCurrent);
      final state = _readState(captured.modules);
      if (state.fingerprint != captured.fingerprint) throw _changed;
      final changed = <String>{};
      final local = {
        for (final offer in captured.offers.values)
          offer.record.logicalKey: offer,
      };
      final causallyStale = <String>{};
      var expectedFingerprint = state.fingerprint;
      for (final item in valid) {
        _check(isCurrent);
        if (_readState(captured.modules).fingerprint != expectedFingerprint) {
          throw _changed;
        }
        final record = item.record;
        final baseline =
            local[record.logicalKey] ?? _received[record.logicalKey];
        if (baseline != null &&
            meshClockDominates(
              baseline.entry.version.clock,
              item.entry.version.clock,
            )) {
          causallyStale.add(item.entry.version.id);
          skipped++;
          continue;
        }
        final suppression = suppressions[record.logicalKey];
        if (counts[record.logicalKey] != 1 ||
            _locallyDeleted(record, state) ||
            _eventDeleted(record, events.values) ||
            suppression != null &&
                meshDeletionSuppresses(suppression, item.entry.version) ||
            (_removedKeeps[record.logicalKey] ?? -1) >= record.updatedAt) {
          skipped++;
          continue;
        }
        final written = record.module == MeshModule.history
            ? _writeHistory(record, state)
            : _writeKeep(record, state);
        if (!written) {
          skipped++;
          continue;
        }
        applied++;
        changed.add(record.logicalKey);
        final observed = _readState(captured.modules);
        // A name-based alias may deliberately preserve a different local raw
        // episode ID. Bind to the actual DB projection, not the remote digest.
        final projection = _nativeRecords(observed).records[record.logicalKey];
        received[record.logicalKey] = _Offer(
          item.record,
          item.entry,
          item.bytes,
          localFingerprint: projection?.valueFingerprint,
        );
        durableEntries[record.key] = _copyEntry(item.entry);
        localTombstones.remove(record.key);
        expectedFingerprint = observed.fingerprint;
      }
      _check(isCurrent);
      if (_readState(captured.modules).fingerprint != expectedFingerprint) {
        throw _changed;
      }
      final offers = <String, _Offer>{};
      for (final row in captured.offers.entries) {
        final offer = row.value;
        final record = offer.record;
        if (!common.contains(record.module) ||
            changed.contains(record.logicalKey) ||
            _eventDeleted(record, events.values)) {
          continue;
        }
        final suppression = suppressions[record.logicalKey];
        if (suppression != null &&
            meshDeletionSuppresses(suppression, offer.entry.version)) {
          continue;
        }
        // The peer already has an equal/newer record. Never echo it back.
        if (valid.any(
          (r) =>
              !causallyStale.contains(r.entry.version.id) &&
              r.record.logicalKey == record.logicalKey &&
              r.record.updatedAt >= record.updatedAt,
        )) {
          continue;
        }
        offers[row.key] = offer;
      }
      outgoing = _snapshot(
        actorId,
        common,
        offers,
        before.index.sequence,
        historyDeletes: common.contains(MeshModule.history)
            ? {
                for (final event in events.values)
                  if (!remote.index.historyDeletes.containsKey(event.id))
                    event.id: event,
              }
            : const {},
        extraEntries: _missingTombstones(
          durableEntries,
          remote.index.entries,
          common,
          localTombstones,
        ),
      );
      _check(isCurrent);
      if (_readState(captured.modules).fingerprint != expectedFingerprint) {
        throw _changed;
      }
    });
    // Publish session state only after SQLite COMMIT succeeded.
    _received = received;
    _knownKeys = known;
    _durableEntries = durableEntries;
    _recordBindings = recordBindings;
    _localTombstones = localTombstones;
    _suppressions = suppressions;
    _events = events;
    _sourceIds = Set.of(mappedIds);
    _versionSignatures = versionSignatures;
    return (received: applied, skipped: skipped, outgoing: outgoing);
  }

  bool _writeHistory(MeshRecord record, _State state) {
    final sameVod = state.history
        .where(
          (row) => row.siteKey == record.siteKey && row.vodId == record.vodId,
        )
        .toList();
    // Android has one row per title; never import an older episode over newer PC progress.
    if (sameVod.any((row) => row.updatedAt >= record.updatedAt)) return false;
    var aliases = sameVod
        .where(
          (row) =>
              row.flag == record.flag &&
              webDavEpisodeIdDigest(row.episodeId) == record.episodeId,
        )
        .toList();
    if (aliases.isEmpty && record.episodeName.isNotEmpty) {
      final named = sameVod
          .where(
            (row) =>
                row.flag == record.flag &&
                row.episodeName == record.episodeName,
          )
          .toList();
      // A label is not an episode identity: two different URLs can share it.
      // Fallback is safe only for one raw/hash identity, never across episodes.
      if (named
              .map((row) => webDavEpisodeIdDigest(row.episodeId))
              .toSet()
              .length >
          1) {
        return false;
      }
      aliases = named;
    }
    aliases.sort((a, b) {
      final rawA = a.episodeId != webDavEpisodeIdDigest(a.episodeId);
      final rawB = b.episodeId != webDavEpisodeIdDigest(b.episodeId);
      if (rawA != rawB) return rawA ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    final target = aliases.firstOrNull;
    database.upsertHistory(
      sourceKey: sourceKey,
      adoptLegacySourceRows: false,
      siteKey: record.siteKey,
      vodId: record.vodId,
      vodName: record.vodName,
      vodPic: target?.vodPic,
      flag: record.flag,
      episodeName: record.episodeName,
      episodeId: target?.episodeId ?? record.episodeId,
      positionMs: record.positionMs,
      durationMs: record.durationMs,
      updatedAt: record.updatedAt,
    );
    final targetDigest = target == null
        ? null
        : webDavEpisodeIdDigest(target.episodeId);
    for (final alias in aliases) {
      if (alias.id != target?.id &&
          webDavEpisodeIdDigest(alias.episodeId) == targetDigest) {
        database.removeDuplicateHistoryForWebDav(alias.id);
      }
    }
    return true;
  }

  bool _writeKeep(MeshRecord record, _State state) {
    final existing = state.favorites
        .where(
          (row) =>
              row.kind == 'vod' &&
              row.siteKey == record.siteKey &&
              row.targetId == record.vodId,
        )
        .firstOrNull;
    if (existing != null &&
        (existing.sourceDigest != _sourceDigest ||
            existing.updatedAt >= record.updatedAt)) {
      return false;
    }
    database.upsertFavorite(
      kind: 'vod',
      sourceDigest: _sourceDigest,
      siteKey: record.siteKey,
      targetId: record.vodId,
      title: record.vodName,
      subtitle: existing?.subtitle,
      updatedAt: record.updatedAt,
    );
    return true;
  }
}

class _State {
  const _State(this.history, this.favorites, this.tombstones, this.fingerprint);
  final List<PlaybackHistory> history;
  final List<FavoriteEntry> favorites;
  final List<Map<String, Object?>> tombstones;
  final String fingerprint;
}

class _Offer {
  _Offer(this.record, this.entry, this.bytes, {String? localFingerprint})
    : localFingerprint = localFingerprint ?? record.valueFingerprint;
  final MeshRecord record;
  final MeshEntry entry;
  final Uint8List bytes;
  final String localFingerprint;
}

class _Capture {
  const _Capture(
    this.fingerprint,
    this.signature,
    this.modules,
    this.offers,
    this.skipped,
  );
  final String fingerprint, signature;
  final Set<MeshModule> modules;
  final Map<String, _Offer> offers;
  final int skipped;
}

bool _validItemKey(String key, MeshModule module) => RegExp(
  '^db/${module == MeshModule.history ? 'history' : 'keep'}/[0-9a-f]{64}'
  r'$',
).hasMatch(key);
bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _eventSignature(MeshHistoryDeletion event) => jsonEncode([
  event.id,
  event.sourceId,
  event.configType,
  event.scope,
  event.historyKey,
  event.siteKey,
  event.vodId,
  event.deletedAt,
]);

MeshSnapshot _snapshot(
  String actorId,
  Set<MeshModule> modules,
  Map<String, _Offer> offers,
  int sequence, {
  Map<String, MeshHistoryDeletion> historyDeletes = const {},
  Map<String, MeshEntry> extraEntries = const {},
}) => MeshSnapshot(
  MeshIndex(
    actorId: actorId,
    sequence: sequence,
    modules: Set.unmodifiable(modules),
    entries: Map.unmodifiable({
      ...extraEntries,
      for (final row in offers.entries) row.key: _copyEntry(row.value.entry),
    }),
    historyDeletes: Map.unmodifiable(historyDeletes),
  ),
  Map.unmodifiable({
    for (final offer in offers.values)
      offer.entry.version.id: Uint8List.fromList(offer.bytes),
  }),
);

Map<String, MeshEntry> _missingTombstones(
  Map<String, MeshEntry> local,
  Map<String, MeshEntry> remote,
  Set<MeshModule> modules,
  Set<String> localTombstones,
) {
  final result = <String, MeshEntry>{};
  for (final row in local.entries) {
    if (!localTombstones.contains(row.key) ||
        !modules.contains(row.value.module) ||
        !row.value.version.deleted) {
      continue;
    }
    final known = remote[row.key]?.versions ?? const <MeshVersion>[];
    if (known.any(
      (version) =>
          version.id == row.value.version.id ||
          meshClockDominates(version.clock, row.value.version.clock),
    )) {
      continue;
    }
    result[row.key] = _copyEntry(row.value);
  }
  return result;
}

String _snapshotSignature(MeshSnapshot snapshot) {
  final entries = snapshot.index.entries.entries.map((row) {
    final v = row.value.version;
    return jsonEncode([
      row.key,
      row.value.module.name,
      v.id,
      v.clock,
      v.modifiedAt,
      v.size,
      v.hash,
      v.inline,
    ]);
  }).toList()..sort();
  final objects =
      snapshot.objects.entries
          .map((row) => '${row.key}:${sha256.convert(row.value)}')
          .toList()
        ..sort();
  final modules = snapshot.index.modules.map((m) => m.name).toList()..sort();
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            snapshot.index.actorId,
            snapshot.index.sequence,
            modules,
            entries,
            objects,
          ]),
        ),
      )
      .toString();
}

MeshEntry _copyEntry(MeshEntry entry) {
  final v = entry.version;
  return MeshEntry(
    entry.module,
    MeshVersion(
      id: v.id,
      clock: Map.unmodifiable(v.clock),
      modifiedAt: v.modifiedAt,
      size: v.size,
      hash: v.hash == null ? null : Uint8List.fromList(v.hash!),
      inline: v.inline == null ? null : Uint8List.fromList(v.inline!),
    ),
  );
}

String _versionSignature(String key, MeshEntry entry) {
  final v = entry.version;
  final clock = v.clock.entries.map((e) => [e.key, e.value]).toList()
    ..sort((a, b) => (a.first as String).compareTo(b.first as String));
  return jsonEncode([
    key,
    entry.module.name,
    v.id,
    clock,
    v.modifiedAt,
    v.size,
    v.hash,
  ]);
}
