import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/ad_block_stats.dart';
import 'package:webhtv_pc/core/imported_ad_rule_candidates.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/backup_service.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late AppPaths paths;
  late AppState state;

  List<ImportedAdRuleCandidate> candidates(List<String> hosts) =>
      analyzeInterfaceAdRules(
        config: {'ads': hosts},
        sourceName: 'Recovery fixture',
        sourceUrl: 'https://config.example.com/list',
      );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('candidate-backup-recovery-');
    paths = AppPaths.resolve(
      overrides: {
        'config': p.join(temp.path, 'config'),
        'data': p.join(temp.path, 'data'),
        'cache': p.join(temp.path, 'cache'),
        'state': p.join(temp.path, 'logs'),
      },
    );
    state = AppState(
      paths: paths,
      log: LogService(),
      httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
    );
    await state.bootstrap();
  });

  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  for (final existed in [true, false]) {
    test(
      'failed restore rolls candidates back to ${existed ? 'original bytes and statuses' : 'absent file and empty memory'}',
      () async {
        final candidateFile = File(
          p.join(paths.dataDir, importedAdRuleCandidatesFileName),
        );
        final backupCandidates = candidates(['ads.backup.example.com']);
        await candidateFile.writeAsString(
          jsonEncode({
            'version': 1,
            'entries': backupCandidates.map((entry) => entry.toJson()).toList(),
          }),
        );
        expect(
          state.adBlockStats.store.record([
            AdBlockLog(
              blockedAt: 1,
              siteKey: 'fixture',
              siteName: 'Fixture',
              pipeline: 'HLS',
              adDomain: 'ads.backup.example.com',
              ruleId: 'ads',
              segmentStartSeconds: 12,
              segmentDurationSeconds: 6,
            ),
          ]),
          isTrue,
        );
        final backup = await state.createBackup(
          outputPath: p.join(temp.path, 'backup.zip'),
        );
        expect(backup.ok, isTrue, reason: backup.message);
        expect(
          backup.manifest!.entries.map((entry) => entry.path),
          containsAll([adRuleCandidatesBackupFile, adBlockStatsBackupFile]),
        );
        await candidateFile.delete();

        if (existed) {
          final localCandidates = candidates([
            'ads.pending.example.com',
            'ads.ignored.example.com',
            'ads.imported.example.com',
          ]);
          expect(
            state.importedAdRuleCandidates.merge(
              localCandidates,
              library: state.adRuleLibrary,
            ),
            isTrue,
          );
          expect(
            state.importedAdRuleCandidates.ignoreCandidates([
              localCandidates[1].id,
            ]),
            1,
          );
          expect(
            state.importedAdRuleCandidates.importCandidates([
              localCandidates[2].id,
            ], library: state.adRuleLibrary),
            1,
          );
        }
        final originalBytes = existed
            ? await candidateFile.readAsBytes()
            : null;
        final originalEntries = state.importedAdRuleCandidates.entries
            .map((entry) => entry.toJson())
            .toList();
        final originalLibrary = state.adRuleLibrary.entries
            .map((entry) => entry.toJson())
            .toList();
        final originalStats = await File(
          p.join(paths.dataDir, adBlockStatsFileName),
        ).readAsBytes();

        // Candidates are written before stats; the directory makes that later write fail.
        await Directory(
          p.join(paths.dataDir, '$adBlockStatsFileName.restore.tmp'),
        ).create();
        final error = await state.restoreBackup(backup.path);

        expect(error, contains('写入恢复文件失败'));
        expect(error, contains('$adBlockStatsFileName.restore.tmp'));
        expect(error, isNot(contains('回滚未完成')));
        expect(await candidateFile.exists(), existed);
        if (existed) {
          expect(await candidateFile.readAsBytes(), originalBytes);
          expect(
            state.importedAdRuleCandidates.entries.map((entry) => entry.status),
            ['pending', 'ignored', 'imported'],
          );
        }
        expect(
          state.importedAdRuleCandidates.entries.map((entry) => entry.toJson()),
          originalEntries,
        );
        expect(
          state.importedAdRuleCandidates.pending,
          hasLength(existed ? 1 : 0),
        );
        expect(
          state.adRuleLibrary.entries.map((entry) => entry.toJson()),
          originalLibrary,
        );
        expect(
          await File(p.join(paths.dataDir, adBlockStatsFileName)).readAsBytes(),
          originalStats,
        );
        expect(
          Directory(paths.cacheDir).listSync().where(
            (entry) => p.basename(entry.path).startsWith('backup-recovery-'),
          ),
          isEmpty,
        );
      },
    );
  }
}
