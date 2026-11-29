import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/backup_service.dart';
import 'package:webhtv_pc/services/storage.dart';

void main() {
  test('backup excludes the local TMDB user session and private token from every archive entry', () async {
    final dir = Directory.systemTemp.createTempSync('tmdb-account-backup-');
    final paths = AppPaths.resolve(
      overrides: {
        'config': dir.path,
        'data': dir.path,
        'cache': dir.path,
        'state': dir.path,
      },
    );
    final database = AppDatabase.inMemory();
    addTearDown(() {
      database.dispose();
      dir.deleteSync(recursive: true);
    });
    const secret = 'private-user-token-do-not-export';
    File([paths.configDir, 'tmdb_account.json'].join('/')).writeAsStringSync(
      jsonEncode({'account_id': 'account-a', 'access_token': secret}),
    );
    File(paths.settingsPath)
        .writeAsStringSync('{"tmdb":{"apiKey":"application-key"}}');
    final output = [dir.path, 'backup.zip'].join('/');
    final result = await BackupService(
      paths: paths,
    ).createBackup(database: database, outputPath: output, appVersion: 'test');
    expect(result.ok, isTrue, reason: result.message);
    final archive = ZipDecoder().decodeBytes(File(output).readAsBytesSync());
    expect(
      archive.files.map((entry) => entry.name),
      isNot(contains('tmdb_account.json')),
    );
    for (final entry in archive.files.where((entry) => entry.isFile)) {
      expect(
        utf8.decode(entry.content, allowMalformed: true),
        isNot(contains(secret)),
        reason: entry.name,
      );
    }
  });
}
