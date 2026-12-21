import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/source_key.dart';
import '../core/sync_coordinator.dart';
import '../core/webdav_sync.dart';
import 'storage.dart';
import 'webdav_transport.dart';

String _sourceDigestForKey(String sourceKey) {
  final parsed = parseSourceKey(sourceKey);
  return parsed.isWebDav ? parsed.webDavDigest : webDavSourceDigest(sourceKey);
}

abstract interface class WebDavPreferencesStore {
  Future<WebDavPreferences?> snapshot();
  Future<bool> apply(
    WebDavPreferences incoming,
    WebDavPreferences? before, {
    bool Function()? isCancelled,
  });
}

abstract interface class WebDavSyncStore {
  Future<WebDavSyncSnapshot> snapshot();
  Future<WebDavApplyResult> apply(
    WebDavSyncDocument merged,
    WebDavSyncSnapshot before,
  );
}

abstract interface class WebDavSyncJournalStore {
  Future<WebDavSyncJournal> read();
  Future<void> write(WebDavSyncJournal journal);
}

class FileWebDavSyncJournalStore implements WebDavSyncJournalStore {
  FileWebDavSyncJournalStore(this.file);
  final File file;
  static final Random _random = Random.secure();

  @override
  Future<WebDavSyncJournal> read() async {
    try {
      if (!await file.exists()) {
        try {
          await file.readAsBytes();
        } on FileSystemException catch (error) {
          final code = error.osError?.errorCode;
          if (code == 2 || (Platform.isWindows && code == 3)) {
            return WebDavSyncJournal.empty();
          }
          rethrow;
        }
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) throw const FormatException('JOURNAL_NOT_OBJECT');
      return WebDavSyncJournal.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v as Object?)),
      );
    } on FormatException {
      throw const WebDavSyncException('JOURNAL_INVALID');
    } on FileSystemException {
      throw const WebDavSyncException('JOURNAL_READ_FAILED');
    } catch (_) {
      throw const WebDavSyncException('JOURNAL_READ_FAILED');
    }
  }

  @override
  Future<void> write(WebDavSyncJournal journal) async {
    File? temp;
    try {
      await file.parent.create(recursive: true);
      final suffix =
          '$pid-${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(1 << 32)}';
      temp = File('${file.path}.$suffix.tmp');
      await temp.writeAsString(jsonEncode(journal.toJson()), flush: true);
      await temp.rename(file.path);
    } catch (_) {
      throw const WebDavSyncException('JOURNAL_WRITE_FAILED');
    } finally {
      if (temp != null) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
      }
    }
  }
}

class StorageWebDavSyncStore implements WebDavSyncStore {
  StorageWebDavSyncStore(
    this.storage, {
    this.selection = const WebDavSyncSelection(),
    this.preferencesStore,
    this.isCancelled,
  });
  final AppDatabase storage;
  final WebDavSyncSelection selection;
  final WebDavPreferencesStore? preferencesStore;
  final bool Function()? isCancelled;
  int _skippedSubscriptions = 0;
  void _checkCancelled() {
    if (isCancelled?.call() ?? false) {
      throw const WebDavSyncException('SYNC_CANCELLED');
    }
  }

  Map<String, ConfigRecord> _subscriptionRecords() {
    final records = <String, ConfigRecord>{};
    _skippedSubscriptions = 0;
    for (final row in storage.listConfigs()) {
      final key = row.sourceKey.trim();
      if (row.name.trim().isEmpty ||
          !isSafeWebDavSubscriptionUrl(row.origin.trim()) ||
          row.bridgeDevice.isNotEmpty ||
          row.bridgeInterfaceKey.isNotEmpty ||
          row.bridgeConfigUrl.isNotEmpty ||
          row.bridgeTransport.isNotEmpty ||
          (row.contentType?.startsWith('android-') ?? false) ||
          (key.isNotEmpty && key != LocalSourceKey.of(row.origin))) {
        _skippedSubscriptions++;
        continue;
      }
      final digest = webDavSourceDigest(LocalSourceKey.of(row.origin));
      final old = records[digest];
      if (old == null ||
          row.updatedAt.isAfter(old.updatedAt) ||
          (row.updatedAt == old.updatedAt && row.id < old.id)) {
        records[digest] = row;
      }
    }
    return records;
  }

  WebDavSubscriptionItem _subscriptionItem(ConfigRecord row) =>
      WebDavSubscriptionItem(
        url: row.origin.trim(),
        name: row.name,
        updatedAt: storage.observeWebDavSubscription(row),
      );
  Map<String, String> _sourceKeyByDigest = <String, String>{};
  Map<String, String> _digestBySourceKey = <String, String>{};

  Map<String, String> _sourceMappings() {
    final byDigest = <String, String>{};
    final byKey = <String, String>{};
    for (final config in storage.listConfigs()) {
      var key = config.sourceKey.trim();
      if (key.isEmpty && config.origin.trim().isNotEmpty) {
        key = LocalSourceKey.of(config.origin);
      }
      if (key.isEmpty) continue;
      final parsed = parseSourceKey(key);
      if (!parsed.isKnown) continue;
      final digest = _sourceDigestForKey(key);
      if (!parsed.isWebDav || !byDigest.containsKey(digest)) {
        byDigest[digest] = key;
      }
      byKey[key] = digest;
    }
    for (final key in <String>{
      ...storage.allHistory().map((row) => row.sourceKey),
      ...storage.webDavHistoryDeletions().map(
        (row) => row['source_key'] as String,
      ),
    }) {
      if (key.isEmpty) continue;
      final parsed = parseSourceKey(key);
      if (!parsed.isKnown) continue;
      final digest = _sourceDigestForKey(key);
      if (!parsed.isWebDav || !byDigest.containsKey(digest)) {
        byDigest[digest] = key;
      }
      byKey[key] = digest;
    }
    _sourceKeyByDigest = byDigest;
    _digestBySourceKey = byKey;
    return byKey;
  }

  WebDavHistoryItem _toItem(PlaybackHistory row, String digest) =>
      WebDavHistoryItem(
        sourceDigest: digest,
        siteKey: row.siteKey,
        vodId: row.vodId,
        vodName: row.vodName,
        vodPic: row.vodPic,
        flag: row.flag,
        episodeName: row.episodeName,
        episodeId: webDavEpisodeIdDigest(row.episodeId),
        positionMs: row.positionMs,
        durationMs: row.durationMs,
        updatedAt: row.updatedAt,
        completed: row.completed,
        vodYear: row.vodYear,
        tmdbId: row.tmdbId,
        mediaType: row.mediaType,
      );

  Map<String, List<PlaybackHistory>> _historyGroups() {
    final groups = <String, List<PlaybackHistory>>{};
    for (final row in storage.allHistory()) {
      final digest = _digestBySourceKey[row.sourceKey];
      if (digest == null || row.sourceKey.isEmpty) continue;
      final key = _toItem(row, digest).matchKey;
      (groups[key] ??= <PlaybackHistory>[]).add(row);
    }
    return groups;
  }

  PlaybackHistory _winner(List<PlaybackHistory> rows) => rows.reduce((a, b) {
    if (a.updatedAt != b.updatedAt) return a.updatedAt > b.updatedAt ? a : b;
    final digest = _sourceDigestForKey(a.sourceKey);
    final order = WebDavSyncEngine.historyFingerprint(_toItem(a, digest))
        .compareTo(WebDavSyncEngine.historyFingerprint(_toItem(b, digest)));
    if (order != 0) return order > 0 ? a : b;
    final aIsRaw = a.episodeId != webDavEpisodeIdDigest(a.episodeId);
    final bIsRaw = b.episodeId != webDavEpisodeIdDigest(b.episodeId);
    if (aIsRaw != bIsRaw) return aIsRaw ? a : b;
    final aIsRealSource = !parseSourceKey(a.sourceKey).isWebDav;
    final bIsRealSource = !parseSourceKey(b.sourceKey).isWebDav;
    if (aIsRealSource != bIsRealSource) return aIsRealSource ? a : b;
    return a.id < b.id ? a : b;
  });

  @override
  Future<WebDavSyncSnapshot> snapshot() async {
    _checkCancelled();
    final preferences = selection.preferences
        ? await preferencesStore?.snapshot()
        : null;
    _checkCancelled();
    final mappings = selection.history ? _sourceMappings() : <String, String>{};
    final history = <WebDavHistoryItem>[];
    final ids = <String, int>{};
    final rowFingerprints = <int, String>{};
    for (final rows
        in selection.history
            ? _historyGroups().values
            : const <List<PlaybackHistory>>[]) {
      final row = _winner(rows);
      final digest = mappings[row.sourceKey]!;
      final item = _toItem(row, digest);
      history.add(item);
      ids[item.matchKey] = row.id;
      for (final alias in rows) {
        rowFingerprints[alias.id] = WebDavSyncEngine.historyFingerprint(
          _toItem(alias, digest),
        );
      }
    }
    final favorites =
        (selection.favorites
                ? storage.listFavorites()
                : const <FavoriteEntry>[])
            .map(
              (row) => WebDavFavoriteItem(
                kind: row.kind,
                siteKey: row.siteKey,
                targetId: row.targetId,
                title: row.title,
                subtitle: row.subtitle,
                vodPic: row.vodPic,
                sourceDigest: row.sourceDigest,
                updatedAt: row.updatedAt,
              ),
            )
            .toList(growable: false);
    final subscriptions = <WebDavSubscriptionItem>[];
    final subscriptionIds = <String, int>{};
    if (selection.subscriptions) {
      for (final row in _subscriptionRecords().values) {
        final item = _subscriptionItem(row);
        subscriptions.add(item);
        subscriptionIds[item.matchKey] = row.id;
      }
    }
    final historyDeletions = <String, int>{};
    final safeSourceUrls = <String, String>{};
    final safeClearTimes = <String, int>{};
    final clearTimes = storage.portableHistoryClearTimes();
    for (final config in storage.listConfigs()) {
      final url = config.origin.trim();
      if (!isSafeWebDavSubscriptionUrl(url)) continue;
      final key = config.sourceKey.isEmpty
          ? LocalSourceKey.of(url)
          : config.sourceKey;
      if (!parseSourceKey(key).isLocal ||
          key != LocalSourceKey.of(url) ||
          config.bridgeDevice.isNotEmpty ||
          config.bridgeInterfaceKey.isNotEmpty ||
          config.bridgeConfigUrl.isNotEmpty ||
          config.bridgeTransport.isNotEmpty) {
        continue;
      }
      final digest = webDavSourceDigest(key);
      safeSourceUrls.putIfAbsent(digest, () => url);
      final clearedAt = clearTimes[key];
      if (clearedAt != null && clearedAt > 0) {
        safeClearTimes[digest] = clearedAt;
      }
    }
    if (selection.history) {
      for (final row in storage.webDavHistoryDeletions()) {
        final digest = mappings[row['source_key'] as String];
        if (digest == null) continue;
        final key = buildWebDavHistoryMatchKey(
          sourceDigest: digest,
          siteKey: row['site_key'] as String,
          vodId: row['vod_id'] as String,
          flag: row['flag'] as String,
          episodeId: webDavEpisodeIdDigest(row['episode_id'] as String),
        );
        final deletedAt = row['deleted_at'] as int;
        final previous = historyDeletions[key];
        if (previous == null || deletedAt > previous) {
          historyDeletions[key] = deletedAt;
        }
      }
    }
    return WebDavSyncSnapshot(
      subscriptions: subscriptions,
      subscriptionRowIds: subscriptionIds,
      skippedSubscriptions: selection.subscriptions ? _skippedSubscriptions : 0,
      preferences: preferences,
      history: history,
      favorites: favorites,
      knownHistorySourceDigests: selection.history
          ? {
              for (final entry in _sourceKeyByDigest.entries)
                if (!parseSourceKey(entry.value).isWebDav) entry.key,
            }
          : const {},
      knownHistorySourceUrls: safeSourceUrls,
      knownHistorySourceClearTimes: selection.history
          ? safeClearTimes
          : const {},
      historyRowIds: ids,
      historyRowFingerprints: rowFingerprints,
      historyDeletions: historyDeletions,
    );
  }

  @override
  Future<WebDavApplyResult> apply(
    WebDavSyncDocument merged,
    WebDavSyncSnapshot before,
  ) async {
    _checkCancelled();
    return SyncCoordinator.applying(SyncCoordinator.channelWebDav, () async {
      merged = WebDavSyncEngine.replaceSelected(
        WebDavSyncDocument.empty(),
        merged,
        selection: selection,
      );
      final beforeSubscriptions = {
        for (final item in before.subscriptions) item.matchKey: item,
      };
      final beforeHistory = <String, WebDavHistoryItem>{
        for (final item in before.history) item.matchKey: item,
      };
      final beforeFavorites = <String, WebDavFavoriteItem>{
        for (final item in before.favorites) item.matchKey: item,
      };
      final beforeIds = before.historyRowIds;
      final settled = <String>{};
      _checkCancelled();
      storage.runInTransaction(() {
        if (selection.subscriptions) {
          final currentRecords = _subscriptionRecords();
          for (final entry in merged.subscriptions.entries) {
            final incoming = WebDavSubscriptionItem.fromJson(
              entry.value.toJson(),
            );
            final row = currentRecords[entry.key];
            final previous = beforeSubscriptions[entry.key];
            final current = row == null ? null : _subscriptionItem(row);
            final concurrent = previous == null
                ? row != null
                : current == null ||
                      row!.id != before.subscriptionRowIds[entry.key] ||
                      WebDavSyncEngine.subscriptionFingerprint(current) !=
                          WebDavSyncEngine.subscriptionFingerprint(previous);
            if (concurrent) continue;
            storage.writeWebDavSubscription(
              id: row?.id,
              url: incoming.url,
              name: incoming.name,
              updatedAt: incoming.updatedAt,
              contentType: webDavSubscriptionContentType,
            );
            settled.add('s:${entry.key}');
          }
        }
        if (selection.history) _sourceMappings();
        final groups = selection.history
            ? _historyGroups()
            : <String, List<PlaybackHistory>>{};
        final currentHistory = {
          for (final entry in groups.entries) entry.key: _winner(entry.value),
        };
        bool unchangedAliases(String key) {
          final rows = groups[key] ?? const <PlaybackHistory>[];
          for (final row in rows) {
            if (before.historyRowFingerprints[row.id] !=
                WebDavSyncEngine.historyFingerprint(
                  _toItem(row, _sourceDigestForKey(row.sourceKey)),
                )) {
              return false;
            }
          }
          return true;
        }

        for (final entry in merged.historyTombstones.entries) {
          if (entry.value <= 0) continue;
          final prev = beforeHistory[entry.key];
          final row = currentHistory[entry.key];
          final id = beforeIds[entry.key];
          if (prev == null ||
              row == null ||
              id == null ||
              row.id != id ||
              row.updatedAt > entry.value) {
            continue;
          }
          final current = _toItem(row, _sourceDigestForKey(row.sourceKey));
          if (WebDavSyncEngine.historyFingerprint(current) !=
              WebDavSyncEngine.historyFingerprint(prev)) {
            continue;
          }
          if (!unchangedAliases(entry.key)) continue;
          for (final alias in groups[entry.key]!) {
            storage.deleteHistoryForWebDav(alias.id, deletedAt: entry.value);
          }
          currentHistory.remove(entry.key);
          settled.add('h:${entry.key}');
        }
        for (final entry in merged.history.entries) {
          final item = entry.value;
          var sourceKey = _sourceKeyByDigest[item.sourceDigest];
          if (sourceKey == null) {
            sourceKey = WebDavSourceKey.of(item.sourceDigest);
            if (sourceKey.isEmpty) continue;
            _sourceKeyByDigest[item.sourceDigest] = sourceKey;
            _digestBySourceKey[sourceKey] = item.sourceDigest;
          }
          final localTomb = before.historyDeletions[entry.key];
          if (localTomb != null && item.updatedAt <= localTomb) continue;
          final prev = beforeHistory[entry.key];
          final row = currentHistory[entry.key];
          final current = row == null ? null : _toItem(row, item.sourceDigest);
          if (row != null &&
              beforeIds[entry.key] != null &&
              row.id != beforeIds[entry.key]) {
            continue;
          }
          final concurrent = prev == null
              ? row != null
              : current == null ||
                    WebDavSyncEngine.historyFingerprint(current) !=
                        WebDavSyncEngine.historyFingerprint(prev);
          if (concurrent || !unchangedAliases(entry.key)) continue;
          final migratedSource = row != null && row.sourceKey != sourceKey;
          if (current == null ||
              migratedSource ||
              WebDavSyncEngine.historyFingerprint(current) !=
                  WebDavSyncEngine.historyFingerprint(item)) {
            storage.upsertHistory(
              sourceKey: sourceKey,
              adoptLegacySourceRows: false,
              siteKey: item.siteKey,
              vodId: item.vodId,
              vodName: item.vodName,
              vodPic: (item.vodPic?.isNotEmpty ?? false)
                  ? item.vodPic
                  : row?.vodPic,
              flag: item.flag,
              episodeName: item.episodeName,
              episodeId:
                  row?.episodeId ?? webDavEpisodeIdDigest(item.episodeId),
              positionMs: item.positionMs,
              durationMs: item.durationMs,
              completed: item.isCompleted,
              updatedAt: item.updatedAt,
              vodYear: item.vodYear,
              tmdbId: item.tmdbId,
              mediaType: item.mediaType,
            );
          }
          for (final alias in groups[entry.key] ?? const <PlaybackHistory>[]) {
            final keep = !migratedSource
                ? alias.id == row?.id
                : alias.sourceKey == sourceKey &&
                      alias.episodeId == row.episodeId;
            if (!keep) {
              storage.removeDuplicateHistoryForWebDav(alias.id);
            }
          }
          settled.add('h:${entry.key}');
        }
        final currentFavorites = <String, FavoriteEntry>{
          for (final row
              in selection.favorites
                  ? storage.listFavorites()
                  : const <FavoriteEntry>[])
            buildWebDavFavoriteMatchKey(
              kind: row.kind,
              siteKey: row.siteKey,
              targetId: row.targetId,
            ): row,
        };
        for (final entry in merged.favoriteTombstones.entries) {
          final row = currentFavorites[entry.key];
          final prev = beforeFavorites[entry.key];
          if (row == null || prev == null || row.updatedAt > entry.value) {
            continue;
          }
          final current = WebDavFavoriteItem(
            kind: row.kind,
            siteKey: row.siteKey,
            targetId: row.targetId,
            title: row.title,
            subtitle: row.subtitle,
            vodPic: row.vodPic,
            sourceDigest: row.sourceDigest,
            updatedAt: row.updatedAt,
          );
          if (WebDavSyncEngine.favoriteFingerprint(current) !=
              WebDavSyncEngine.favoriteFingerprint(prev)) {
            continue;
          }
          storage.removeFavorite(
            kind: row.kind,
            siteKey: row.siteKey,
            targetId: row.targetId,
          );
          currentFavorites.remove(entry.key);
          settled.add('f:${entry.key}');
        }
        for (final entry in merged.favorites.entries) {
          final item = entry.value;
          final prev = beforeFavorites[entry.key];
          final row = currentFavorites[entry.key];
          final current = row == null
              ? null
              : WebDavFavoriteItem(
                  kind: row.kind,
                  siteKey: row.siteKey,
                  targetId: row.targetId,
                  title: row.title,
                  subtitle: row.subtitle,
                  vodPic: row.vodPic,
                  sourceDigest: row.sourceDigest,
                  updatedAt: row.updatedAt,
                );
          final concurrent = prev == null
              ? row != null
              : current == null ||
                    WebDavSyncEngine.favoriteFingerprint(current) !=
                        WebDavSyncEngine.favoriteFingerprint(prev);
          if (concurrent) continue;
          if (current == null ||
              WebDavSyncEngine.favoriteFingerprint(current) !=
                  WebDavSyncEngine.favoriteFingerprint(item) ||
              (item.sourceDigest.isNotEmpty &&
                  current.sourceDigest != item.sourceDigest)) {
            storage.upsertFavorite(
              kind: item.kind,
              siteKey: item.siteKey,
              targetId: item.targetId,
              title: item.title,
              subtitle: item.subtitle,
              vodPic: item.vodPic,
              sourceDigest: item.sourceDigest.isEmpty
                  ? row?.sourceDigest ?? ''
                  : item.sourceDigest,
              updatedAt: item.updatedAt,
            );
          }
          settled.add('f:${entry.key}');
        }
      });
      if (selection.preferences &&
          merged.preferences != null &&
          preferencesStore != null) {
        final incoming = WebDavPreferences.fromJson(
          merged.preferences!.toJson(),
        );
        if (await preferencesStore!.apply(
          incoming,
          before.preferences,
          isCancelled: isCancelled,
        )) {
          settled.add('p');
        }
        _checkCancelled();
      }
      return WebDavApplyResult(after: await snapshot(), settledKeys: settled);
    });
  }
}

abstract final class WebDavSyncCoordinator {
  static const int maxConflictRetries = 3;
  static void _checkCancelled(bool Function()? callback) {
    if (callback?.call() ?? false) {
      throw const WebDavSyncException('SYNC_CANCELLED');
    }
  }

  static void _emitPhase(void Function(String)? onPhase, String phase) {
    if (onPhase == null) return;
    try {
      onPhase(phase);
    } catch (_) {
      // 诊断回调异常不得阻断同步或改变数据语义。
    }
  }

  static Future<WebDavApplyResult> sync({
    required WebDavSyncStore store,
    required WebDavSyncJournalStore journalStore,
    required WebDavRemote remote,
    int? nowMs,
    bool Function()? isCancelled,
    WebDavSyncSelection selection = const WebDavSyncSelection(),
    void Function(String)? onPhase,
  }) async {
    final clockNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _checkCancelled(isCancelled);
    _emitPhase(onPhase, 'snapshot');
    final before = await store.snapshot();
    _checkCancelled(isCancelled);
    if (!selection.any) {
      return WebDavApplyResult(after: before, settledKeys: const {});
    }
    _emitPhase(onPhase, 'journal_read');
    final previousJournal = await journalStore.read();
    var journal = WebDavSyncEngine.captureLocalChanges(
      journal: previousJournal,
      snapshot: before,
      nowMs: clockNow,
      selection: selection,
    );
    _emitPhase(onPhase, 'journal_write');
    await journalStore.write(journal);
    late WebDavSyncDocument merged;
    var pushed = false;
    for (var attempt = 0; attempt < maxConflictRetries; attempt++) {
      _checkCancelled(isCancelled);
      _emitPhase(onPhase, 'fetch');
      final fetched = await remote.get();
      _checkCancelled(isCancelled);
      _emitPhase(onPhase, 'merge');
      merged = WebDavSyncEngine.mergeDocuments(
        journal.document,
        fetched.document,
        selection: selection,
      );
      journal = journal.withDocument(
        WebDavSyncEngine.replaceSelected(
          journal.document,
          merged,
          selection: selection,
        ),
      );
      _emitPhase(onPhase, 'journal_write');
      await journalStore.write(journal);
      final needsPush =
          !fetched.exists ||
          !WebDavSyncEngine.documentsEqual(merged, fetched.document);
      if (!needsPush) {
        pushed = true;
        break;
      }
      _checkCancelled(isCancelled);
      _emitPhase(onPhase, 'upload');
      final didPut = await remote.put(merged, fetched);
      _checkCancelled(isCancelled);
      if (didPut) {
        pushed = true;
        break;
      }
    }
    if (!pushed) throw const WebDavSyncException('REMOTE_CHANGED_RETRY');
    _checkCancelled(isCancelled);
    _emitPhase(onPhase, 'apply');
    final applied = await store.apply(
      WebDavSyncEngine.replaceSelected(
        WebDavSyncDocument.empty(),
        merged,
        selection: selection,
      ),
      before,
    );
    _checkCancelled(isCancelled);
    _emitPhase(onPhase, 'settle');
    final settled = WebDavSyncEngine.settleJournal(
      merged: merged,
      previous: journal,
      applied: applied,
      selection: selection,
    );
    await journalStore.write(settled);
    return applied;
  }
}
