import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/viewing_report.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/viewing_report_loader.dart';
import 'package:webhtv_pc/services/viewing_report_metadata.dart';

import 'viewing_report_v2_fixture.dart';

void main() {
  test(
    'background snapshot and every range preserve the report statistics',
    () async {
      final snapshot = await viewingReportSnapshotFromRecords(
        records: viewingReportFixtureRecords,
        metadata: viewingReportFixtureMetadata,
        now: viewingReportFixtureNow,
      );
      for (final range in ViewingReportRange.values) {
        final actual = range == ViewingReportRange.all
            ? snapshot.initialReport
            : await snapshot.reportFor(range);
        final expected = generateViewingReport(
          records: viewingReportFixtureRecords,
          metadata: viewingReportFixtureMetadata,
          now: viewingReportFixtureNow,
          range: range,
        );
        expect(actual.recordCount, expected.recordCount);
        expect(actual.totalWatchMs, expected.totalWatchMs);
        expect(actual.generatedAt, expected.generatedAt);
        expect(actual.metadataCoverage, expected.metadataCoverage);
        expect(actual.weekdayHourCounts, expected.weekdayHourCounts);
        expect(
          actual.topGenres.map((item) => (item.name, item.count)),
          expected.topGenres.map((item) => (item.name, item.count)),
        );
        expect(
          actual.comparison?.recordCount,
          expected.comparison?.recordCount,
        );
      }
    },
  );

  test('background loader reads current WAL history and preserves the source scope', () async {
    final dir = await Directory.systemTemp.createTemp('report-loader-');
    addTearDown(() => dir.delete(recursive: true));
    final databasePath = '${dir.path}/history.db';
    final database = AppDatabase.open(databasePath).database!;
    addTearDown(database.dispose);
    final provider = ViewingReportMetadata(database: database);
    for (final source in ['local|A', 'local|B']) {
      database.upsertHistory(
        sourceKey: source,
        siteKey: 'site',
        vodId: 'vod',
        vodName: 'Title',
        flag: 'main',
        episodeName: 'Episode 1',
        episodeId: '1',
        positionMs: 60000,
        durationMs: 120000,
        updatedAt: viewingReportFixtureNow.millisecondsSinceEpoch,
      );
      provider.capture(
        sourceKey: source,
        siteKey: 'site',
        vod: Vod(
          vodId: 'vod',
          vodName: 'Title',
          vodActor: source == 'local|A' ? 'Actor A' : 'Actor B',
        ),
      );
    }
    final snapshot = await loadViewingReportSnapshot(
      databasePath: databasePath,
      cacheDir: dir.path,
      sourceKey: 'local|A',
      now: viewingReportFixtureNow,
    );
    expect(snapshot.records, hasLength(1));
    expect(snapshot.records.single.sourceKey, 'local|A');
    expect(snapshot.initialReport.topActors.single.name, 'Actor A');
    expect(database.recentHistory(limit: 100).length, 2);
    final all = await loadViewingReportSnapshot(
      databasePath: databasePath,
      cacheDir: dir.path,
      sourceKey: '',
      now: viewingReportFixtureNow,
    );
    expect(all.initialReport.recordCount, 2);
  });

  test(
    'unavailable store stays empty and missing file is an error, not a new DB',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'report-loader-missing-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final empty = await loadViewingReportSnapshot(
        databasePath: null,
        cacheDir: dir.path,
        sourceKey: '',
      );
      expect(empty.initialReport.isEmpty, isTrue);
      final missing = '${dir.path}/missing.db';
      await expectLater(
        loadViewingReportSnapshot(
          databasePath: missing,
          cacheDir: dir.path,
          sourceKey: '',
        ),
        throwsA(anything),
      );
      expect(File(missing).existsSync(), isFalse);
    },
  );

  test(
    'large report aggregation leaves the caller event loop running',
    () async {
      var ticks = 0;
      final ticker = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => ticks++,
      );
      addTearDown(ticker.cancel);
      final records = [
        for (var i = 0; i < 12000; i++) ...viewingReportFixtureRecords,
      ];
      final snapshot = await viewingReportSnapshotFromRecords(
        records: records,
        metadata: viewingReportFixtureMetadata,
        now: viewingReportFixtureNow,
      );
      expect(snapshot.initialReport.recordCount, records.length);
      expect(ticks, greaterThan(1));
    },
  );
}
