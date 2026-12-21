import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/sync_coordinator.dart';
import '../core/webdav_crypto.dart';
import '../core/webdav_sync.dart';
import '../core/webdav_v3_master.dart';
import '../core/webdav_v3_projection.dart';
import 'webdav_sync_service.dart';

class WebDavV3SyncResult {
  const WebDavV3SyncResult(
    this.applied, {
    required this.skippedHistory,
    required this.skippedFavorites,
    required this.skippedSubscriptions,
    required this.skippedRemote,
  });
  final WebDavApplyResult applied;
  final int skippedHistory,
      skippedFavorites,
      skippedSubscriptions,
      skippedRemote;
}

/// The caller owns the shared SyncCoordinator serial lane. No nested serialize.
abstract final class WebDavV3SyncCoordinator {
  static const _maxJournal = 32 * 1024 * 1024;
  static const _maxWireMaster =
      36 +
      webDavV3MaxManifestBytes +
      ((webDavV3MaxManifestBytes + 65535) ~/ 65536 + 1) * 20;
  static Future<WebDavV3SyncResult> sync({
    required WebDavSyncStore store,
    required File journalFile,
    required WebDavV3Remote remote,
    required bool encrypted,
    String? passphrase,
    WebDavSyncSelection selection = const WebDavSyncSelection(),
    bool Function()? isCancelled,
    void Function(String)? onPhase,
  }) async {
    void check() {
      if (isCancelled?.call() ?? false) {
        throw const WebDavSyncException('SYNC_CANCELLED');
      }
    }

    void phase(String value) {
      check();
      onPhase?.call(value);
    }

    check();
    final namespace = encrypted
        ? 'dottyback-encrypted-v3'
        : 'dottyback-plain-v3';
    final effective = WebDavSyncSelection(
      history: selection.history,
      favorites: selection.favorites,
      subscriptions: selection.subscriptions,
      preferences: false,
    );
    phase('snapshot');
    final before = await store.snapshot();
    check();
    if (!effective.any) {
      return WebDavV3SyncResult(
        WebDavApplyResult(after: before, settledKeys: const {}),
        skippedHistory: 0,
        skippedFavorites: 0,
        skippedSubscriptions: 0,
        skippedRemote: 0,
      );
    }
    WebDavCrypto? crypto;
    try {
      phase('journal_read');
      Uint8List? saved;
      if (await journalFile.exists()) {
        if (await journalFile.length() > _maxJournal) {
          throw const WebDavSyncException('JOURNAL_INVALID');
        }
        saved = await journalFile.readAsBytes();
      }
      if (encrypted) {
        if (passphrase == null || passphrase.trim().isEmpty) {
          throw const WebDavSyncException('WEBDAV_PASSPHRASE_REQUIRED');
        }
        phase('fetch');
        final initial = await remote.fetchMaster(
          namespace,
          maxBytes: _maxWireMaster,
        );
        final remoteSalt = initial.exists ? _salt(initial.bytes) : null;
        final savedSalt = saved == null ? null : _salt(saved);
        if (remoteSalt != null &&
            savedSalt != null &&
            !_equal(remoteSalt, savedSalt)) {
          throw const WebDavSyncException('WEBDAV_ENCRYPTION_VAULT_CHANGED');
        }
        crypto = await WebDavCrypto.derive(
          passphrase,
          salt: remoteSalt ?? savedSalt,
        );
        check();
      }
      final journal = saved == null
          ? _Journal.fresh(namespace)
          : _Journal.decode(
              encrypted
                  ? await crypto!.openBytes(
                      saved,
                      context: 'journal-v3',
                      maxPlainBytes: _maxJournal,
                    )
                  : saved,
              namespace,
            );
      final engine = WebDavV3Engine(
        remote: remote,
        namespace: namespace,
        actorId: journal.actor,
        crypto: crypto,
        isCancelled: isCancelled,
        onPhase: onPhase,
      );
      final currentFps = _fingerprints(before);
      final changes = WebDavSyncDocument(
        history: {
          if (effective.history)
            for (final item in before.history)
              if (journal.fingerprints['h:${item.matchKey}'] !=
                  currentFps['h:${item.matchKey}'])
                item.matchKey: item,
        },
        favorites: {
          if (effective.favorites)
            for (final item in before.favorites)
              if (journal.fingerprints['f:${item.matchKey}'] !=
                  currentFps['f:${item.matchKey}'])
                item.matchKey: item,
        },
        subscriptions: {
          if (effective.subscriptions)
            for (final item in before.subscriptions)
              if (journal.fingerprints['s:${item.matchKey}'] !=
                  currentFps['s:${item.matchKey}'])
                item.matchKey: item,
        },
      );
      // Reserve the causal counter durably before any publication. No passphrase,
      // raw URL, payload or endpoint is stored in the local journal.
      journal.counter++;
      phase('journal_write');
      await _write(journalFile, journal, crypto);
      check();
      phase('fetch');
      final base = await engine.fetch();
      check();
      if (base.generation < journal.generation) {
        throw const WebDavSyncException('WEBDAV_REMOTE_ROLLBACK');
      }
      final modules = <WebDavV3Module>{
        WebDavV3Module.config,
        if (effective.history) WebDavV3Module.history,
        if (effective.favorites) WebDavV3Module.keep,
      };
      phase('verify');
      final payloads = await engine.payloads(base, modules);
      check();
      final outgoing = WebDavV3Projection.project(
        document: changes,
        base: base,
        actorId: journal.actor,
        counter: journal.counter,
        selection: effective,
        knownSourceUrls: before.knownHistorySourceUrls,
        payloads: payloads,
        observedClocks: journal.clocks,
        clearTimes: before.knownHistorySourceClearTimes,
      );
      final confirmed = await engine.publish(
        outgoing.master,
        packageMembers: outgoing.packageMembers,
      );
      check();
      final acceptedPayloads = await engine.payloads(confirmed, modules);
      check();
      final view = WebDavV3Projection.read(
        confirmed,
        acceptedPayloads,
        local: before,
      );
      // Do not synthesize removals for absent/unmappable records. Explicit remote
      // history events are already source-bound and timestamp-checked by read().
      final local = WebDavSyncDocument(
        history: {
          if (effective.history)
            for (final item in before.history) item.matchKey: item,
        },
        favorites: {
          if (effective.favorites)
            for (final item in before.favorites) item.matchKey: item,
        },
        subscriptions: {
          if (effective.subscriptions)
            for (final item in before.subscriptions) item.matchKey: item,
        },
        historyTombstones: effective.history
            ? before.historyDeletions
            : const {},
      );
      final merged = WebDavSyncEngine.mergeDocuments(
        local,
        view.document,
        selection: effective,
      );
      phase('apply');
      final applied = await SyncCoordinator.applying(
        SyncCoordinator.channelWebDav,
        () => store.apply(
          WebDavSyncEngine.replaceSelected(
            WebDavSyncDocument.empty(),
            merged,
            selection: effective,
          ),
          before,
        ),
      );
      check();
      final afterFps = _fingerprints(applied.after);
      // A local apply can settle a row that Android could not yet represent.
      // Only acknowledge rows also present in the verified remote projection.
      final confirmedFps = _fingerprints(
        WebDavSyncSnapshot(
          history: view.document.history.values.toList(),
          favorites: view.document.favorites.values.toList(),
          subscriptions: view.document.subscriptions.values.toList(),
        ),
      );
      final nextFps = Map<String, String>.from(journal.fingerprints);
      for (final row in afterFps.entries) {
        if (confirmedFps[row.key] != row.value) {
          nextFps.remove(row.key);
        } else if (currentFps[row.key] == row.value ||
            applied.settledKeys.contains(row.key)) {
          nextFps[row.key] = row.value;
        }
      }
      for (final key in currentFps.keys) {
        if (!afterFps.containsKey(key)) nextFps.remove(key);
      }
      journal.fingerprints = nextFps;
      journal.generation = confirmed.generation;
      final clocks = Map<String, Map<String, int>>.from(journal.clocks);
      for (final record in view.records.values) {
        final key = record.history != null
            ? 'h:${record.history!.matchKey}'
            : record.favorite != null
            ? 'f:${record.favorite!.matchKey}'
            : 's:${record.subscription!.matchKey}';
        if (applied.settledKeys.contains(key)) {
          clocks[record.key] = Map<String, int>.from(record.version.clock);
        }
      }
      journal.clocks = clocks;
      phase('settle');
      await _write(journalFile, journal, crypto);
      check();
      final all = WebDavV3Projection.project(
        document: local,
        base: confirmed,
        actorId: journal.actor,
        counter: journal.counter,
        selection: effective,
        knownSourceUrls: before.knownHistorySourceUrls,
        payloads: acceptedPayloads,
      );
      return WebDavV3SyncResult(
        applied,
        skippedHistory: all.skippedHistory,
        skippedFavorites: all.skippedFavorites,
        skippedSubscriptions: all.skippedSubscriptions,
        skippedRemote: view.skippedRecords,
      );
    } on WebDavV3Exception catch (error) {
      throw WebDavSyncException(error.code);
    } on FormatException {
      throw const WebDavSyncException('WEBDAV_V3_INVALID_DATA_OR_PASSPHRASE');
    } on FileSystemException {
      throw const WebDavSyncException('JOURNAL_READ_FAILED');
    } finally {
      crypto?.close();
    }
  }

  static Map<String, String> _fingerprints(WebDavSyncSnapshot snapshot) => {
    for (final item in snapshot.history)
      'h:${item.matchKey}': _hash(WebDavSyncEngine.historyFingerprint(item)),
    for (final item in snapshot.favorites)
      'f:${item.matchKey}': _hash(
        '${WebDavSyncEngine.favoriteFingerprint(item)}:${item.sourceDigest}',
      ),
    for (final item in snapshot.subscriptions)
      's:${item.matchKey}': _hash(
        WebDavSyncEngine.subscriptionFingerprint(item),
      ),
  };
  static String _hash(String value) =>
      sha256.convert(utf8.encode(value)).toString();
  static Uint8List _salt(Uint8List? bytes) {
    if (bytes == null ||
        bytes.length < 36 ||
        bytes[0] != 0x57 ||
        bytes[1] != 0x44 ||
        bytes[2] != 0x45 ||
        bytes[3] != 1) {
      throw const FormatException('Invalid encrypted WebDAV header');
    }
    return Uint8List.sublistView(bytes, 4, 20);
  }

  static bool _equal(List<int> a, List<int> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);
  static Future<void> _write(
    File file,
    _Journal journal,
    WebDavCrypto? crypto,
  ) async {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(journal.toJson())));
    if (plain.length > _maxJournal) {
      throw const WebDavSyncException('JOURNAL_WRITE_FAILED');
    }
    final wire = crypto == null
        ? plain
        : await crypto.sealBytes(
            plain,
            context: 'journal-v3',
            maxPlainBytes: _maxJournal,
          );
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.${_uuid()}.tmp');
    try {
      await temp.writeAsBytes(wire, flush: true);
      SyncCoordinator.replaceFileSync(temp, file);
    } catch (_) {
      throw const WebDavSyncException('JOURNAL_WRITE_FAILED');
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}

class _Journal {
  _Journal(
    this.namespace,
    this.actor,
    this.counter,
    this.generation,
    this.fingerprints,
    this.clocks,
  );
  factory _Journal.fresh(String namespace) =>
      _Journal(namespace, _uuid(), 0, 0, {}, {});
  final String namespace, actor;
  int counter, generation;
  Map<String, String> fingerprints;
  Map<String, Map<String, int>> clocks;
  Map<String, Object?> toJson() => {
    'format': 'webhtv-webdav-v3-journal',
    'version': 1,
    'namespace': namespace,
    'actor': actor,
    'counter': counter,
    'generation': generation,
    'fingerprints': fingerprints,
    'clocks': clocks,
  };
  static _Journal decode(Uint8List bytes, String namespace) {
    final raw = jsonDecode(utf8.decode(bytes));
    if (raw is! Map ||
        raw.keys.length != 8 ||
        !const {
          'format',
          'version',
          'namespace',
          'actor',
          'counter',
          'generation',
          'fingerprints',
          'clocks',
        }.every(raw.containsKey) ||
        raw['format'] != 'webhtv-webdav-v3-journal' ||
        raw['version'] != 1 ||
        raw['namespace'] != namespace ||
        raw['actor'] is! String ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(raw['actor'] as String) ||
        raw['counter'] is! int ||
        raw['counter'] < 0 ||
        raw['counter'] >= 0x7ffffffffffffffe ||
        raw['generation'] is! int ||
        raw['generation'] < 0 ||
        raw['fingerprints'] is! Map ||
        raw['clocks'] is! Map) {
      throw const FormatException('Invalid v3 journal');
    }
    final fingerprintRows = raw['fingerprints'] as Map;
    final clockRows = raw['clocks'] as Map;
    if (fingerprintRows.length > webDavV3MaxItems * 3 ||
        clockRows.length > webDavV3MaxItems) {
      throw const FormatException('Invalid v3 journal limits');
    }
    final fps = <String, String>{};
    for (final row in fingerprintRows.entries) {
      if (row.key is! String ||
          row.value is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(row.value as String)) {
        throw const FormatException('Invalid v3 fingerprint');
      }
      fps[row.key as String] = row.value as String;
    }
    final clocks = <String, Map<String, int>>{};
    for (final row in clockRows.entries) {
      if (row.key is! String || row.value is! Map) {
        throw const FormatException('Invalid v3 clock');
      }
      final vectorRows = row.value as Map;
      if (vectorRows.length > webDavV3MaxActors) {
        throw const FormatException('Invalid v3 clock');
      }
      final vector = <String, int>{};
      for (final part in vectorRows.entries) {
        if (part.key is! String ||
            !RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
            ).hasMatch(part.key as String) ||
            part.value is! int ||
            part.value <= 0 ||
            part.value >= 0x7fffffffffffffff) {
          throw const FormatException('Invalid v3 clock');
        }
        vector[part.key as String] = part.value as int;
      }
      clocks[row.key as String] = vector;
    }
    return _Journal(
      namespace,
      raw['actor'] as String,
      raw['counter'] as int,
      raw['generation'] as int,
      fps,
      clocks,
    );
  }
}

String _uuid() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
