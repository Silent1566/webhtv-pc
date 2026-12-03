import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/settings_file.dart';

void main() {
  late Directory directory;
  late File destination;
  late String temporaryPath;
  const original =
      '{\n  "ui": {"lastSiteKey": "old"},\n  "sync": {"revision": 1},\n  "foreign": [1, 2]\n}\n';

  setUp(() {
    directory = Directory.systemTemp.createTempSync('settings-replacement-');
    destination = File('${directory.path}/settings.json');
    destination.writeAsStringSync(original);
    temporaryPath = settingsTempPathFor(
      destination.path,
      SettingsWriter.uiPreferences,
    );
  });

  tearDown(() {
    directory.deleteSync(recursive: true);
  });

  bool updateUi(Map<String, Object?> root) {
    root['ui'] = {'lastSiteKey': 'new'};
    return true;
  }

  test(
    'exhausted post-write rename failures retain original destination bytes',
    () {
      final preparedRoots = <Map<String, dynamic>>[];
      final remainingBytes = <String?>[];
      final errors = <FileSystemException>[];
      final foreignTemporary = File(
        settingsTempPathFor(destination.path, SettingsWriter.sync),
      )..writeAsStringSync('another writer owns this');
      final overrides = _RenameOverrides(temporaryPath, (temporary, path) {
        preparedRoots.add(
          jsonDecode(temporary.readAsStringSync()) as Map<String, dynamic>,
        );
        // Reproduce loss of the prepared source at the rename boundary, using
        // real native renames rather than fabricating a filesystem exception.
        temporary.renameSync('$temporaryPath.displaced');
        try {
          return temporary.renameSync(path);
        } on FileSystemException catch (error) {
          errors.add(error);
          remainingBytes.add(
            destination.existsSync() ? destination.readAsStringSync() : null,
          );
          rethrow;
        }
      });

      final result = IOOverrides.runWithIOOverrides(
        () => writeSettingsSectionSync(
          path: destination.path,
          writer: SettingsWriter.uiPreferences,
          mutate: updateUi,
          attempts: 3,
        ),
        overrides,
      );

      expect(result.ok, isFalse);
      expect(result.error, same(errors.last));
      expect(preparedRoots, hasLength(3));
      expect(preparedRoots.first['ui'], {'lastSiteKey': 'new'});
      expect(
        destination.existsSync(),
        isTrue,
        reason: 'failed replacement must not lose settings.json',
      );
      expect(destination.readAsBytesSync(), utf8.encode(original));
      expect(remainingBytes, [original, original, original]);
      expect(
        preparedRoots.every((root) => (root['sync'] as Map)['revision'] == 1),
        isTrue,
      );
      expect(File(temporaryPath).existsSync(), isFalse);
      expect(foreignTemporary.readAsStringSync(), 'another writer owns this');
    },
  );

  test('successful native replacement preserves other root segments', () {
    final result = writeSettingsSectionSync(
      path: destination.path,
      writer: SettingsWriter.uiPreferences,
      mutate: updateUi,
    );

    expect(result.ok, isTrue);
    expect(result.error, isNull);
    expect(jsonDecode(destination.readAsStringSync()), {
      'ui': {'lastSiteKey': 'new'},
      'sync': {'revision': 1},
      'foreign': [1, 2],
    });
    expect(File(temporaryPath).existsSync(), isFalse);
  });

  test(
    'retry retains destination and rereads the latest other root segment',
    () {
      var renames = 0;
      String? bytesAfterFailure;
      String? bytesBeforeReplacement;
      const peerUpdate =
          '{"ui":{"lastSiteKey":"old"},"sync":{"revision":2},"foreign":[1,2]}';
      final overrides = _RenameOverrides(temporaryPath, (temporary, path) {
        renames++;
        if (renames == 1) {
          temporary.renameSync('$temporaryPath.displaced');
          try {
            return temporary.renameSync(path);
          } on FileSystemException {
            bytesAfterFailure = destination.existsSync()
                ? destination.readAsStringSync()
                : null;
            destination.writeAsStringSync(peerUpdate);
            rethrow;
          }
        }
        bytesBeforeReplacement = destination.existsSync()
            ? destination.readAsStringSync()
            : null;
        return temporary.renameSync(path);
      });

      final result = IOOverrides.runWithIOOverrides(
        () => writeSettingsSectionSync(
          path: destination.path,
          writer: SettingsWriter.uiPreferences,
          mutate: updateUi,
          attempts: 3,
        ),
        overrides,
      );

      expect(result.ok, isTrue);
      expect(renames, 2);
      expect(bytesAfterFailure, original);
      expect(bytesBeforeReplacement, peerUpdate);
      expect(jsonDecode(destination.readAsStringSync()), {
        'ui': {'lastSiteKey': 'new'},
        'sync': {'revision': 2},
        'foreign': [1, 2],
      });
      expect(File(temporaryPath).existsSync(), isFalse);
    },
  );
}

// Only intercept the prepared temp's rename. All reading, writing, cleanup,
// and the successful/failed native rename operations use real dart:io files.
final class _RenameOverrides extends IOOverrides {
  _RenameOverrides(this.temporaryPath, this.onRename);

  final String temporaryPath;
  final File Function(File temporary, String destination) onRename;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == temporaryPath ? _RenameFile(file, onRename) : file;
  }
}

class _RenameFile implements File {
  _RenameFile(this.file, this.onRename);

  final File file;
  final File Function(File temporary, String destination) onRename;

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => file.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  File renameSync(String newPath) => onRename(file, newPath);

  @override
  bool existsSync() => file.existsSync();

  @override
  void deleteSync({bool recursive = false}) =>
      file.deleteSync(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
