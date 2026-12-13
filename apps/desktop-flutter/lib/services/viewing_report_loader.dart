import 'package:flutter/foundation.dart';

import '../core/tmdb_config.dart';
import '../core/viewing_metadata.dart';
import '../core/viewing_report.dart';
import 'storage.dart';
import 'tmdb_cache.dart';
import 'tmdb_service.dart';
import 'viewing_report_metadata.dart';

class ViewingReportSnapshot {
  ViewingReportSnapshot({
    required this.records,
    required this.metadata,
    required this.now,
  }) : initialReport = generateViewingReport(
         records: records,
         metadata: metadata,
         now: now,
       );

  final List<PlaybackHistory> records;
  final Map<int, ViewingMetadata> metadata;
  final DateTime now;
  final ViewingReport initialReport;

  Future<ViewingReport> reportFor(ViewingReportRange range) => compute(
    _generateRange,
    (snapshot: this, range: range),
    debugLabel: 'viewing-report-range',
  );
}

Future<ViewingReportSnapshot> viewingReportSnapshotFromRecords({
  required List<PlaybackHistory> records,
  required Map<int, ViewingMetadata> metadata,
  DateTime? now,
}) => compute(_snapshotFromRecords, (
  records: records,
  metadata: metadata,
  now: now ?? DateTime.now(),
), debugLabel: 'viewing-report-snapshot');

ViewingReportSnapshot _snapshotFromRecords(
  ({
    List<PlaybackHistory> records,
    Map<int, ViewingMetadata> metadata,
    DateTime now,
  })
  request,
) => ViewingReportSnapshot(
  records: request.records,
  metadata: request.metadata,
  now: request.now,
);

ViewingReport _generateRange(
  ({ViewingReportSnapshot snapshot, ViewingReportRange range}) request,
) => generateViewingReport(
  records: request.snapshot.records,
  metadata: request.snapshot.metadata,
  now: request.snapshot.now,
  range: request.range,
);

Future<ViewingReportSnapshot> loadViewingReportSnapshot({
  required String? databasePath,
  required String cacheDir,
  required String sourceKey,
  bool? includeWebDav,
  DateTime? now,
}) => compute(_readSnapshot, (
  databasePath: databasePath,
  cacheDir: cacheDir,
  sourceKey: sourceKey,
  includeWebDav: includeWebDav ?? sourceKey.isEmpty,
  now: now ?? DateTime.now(),
), debugLabel: 'viewing-report-load');

ViewingReportSnapshot _readSnapshot(
  ({
    String? databasePath,
    String cacheDir,
    String sourceKey,
    bool includeWebDav,
    DateTime now,
  })
  request,
) {
  final path = request.databasePath;
  if (path == null) {
    return ViewingReportSnapshot(
      records: const [],
      metadata: const {},
      now: request.now,
    );
  }
  final database = AppDatabase.openReadOnly(path);
  final tmdb = TmdbService(
    config: () => const TmdbConfig(),
    cache: TmdbCache(cacheDir: request.cacheDir),
  );
  try {
    final records = database.recentHistory(
      limit: 100000,
      sourceKey: request.sourceKey,
      includeWebDav: request.includeWebDav,
    );
    final metadata = ViewingReportMetadata(
      database: database,
      tmdbService: tmdb,
    ).forRecords(records);
    return ViewingReportSnapshot(
      records: records,
      metadata: metadata,
      now: request.now,
    );
  } finally {
    tmdb.close();
    database.dispose();
  }
}
