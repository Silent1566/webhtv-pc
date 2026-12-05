import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';

class _ReadFile implements File {
  _ReadFile({
    required this.existsResult,
    this.bytesError,
    this.textError,
    this.text = '',
  });

  final bool existsResult;
  final FileSystemException? bytesError;
  final FileSystemException? textError;
  final String text;

  @override
  Future<bool> exists() async => existsResult;

  @override
  Future<Uint8List> readAsBytes() async {
    if (bytesError != null) throw bytesError!;
    return Uint8List.fromList(utf8.encode(text));
  }

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    if (textError != null) throw textError!;
    return text;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FileSystemException _ioError(int code, {bool typedMissing = false}) {
  const path = 'private-journal-path';
  final osError = OSError('private-os-message', code);
  return typedMissing
      ? PathNotFoundException(path, osError, 'private-io-message')
      : FileSystemException('private-io-message', path, osError);
}

Future<void> _withWindows(bool windows, Future<void> Function() action) async {
  final before = Platform.isWindows;
  Platform.isWindows = windows;
  try {
    await action();
  } finally {
    Platform.isWindows = before;
  }
}

Matcher _safeFailure(String code) => isA<WebDavSyncException>()
    .having((error) => error.code, 'code', code)
    .having((error) => error.message, 'message', isNull)
    .having(
      (error) => error.toString(),
      'safe diagnostic',
      'WebDavSyncException($code)',
    );

void main() {
  group('journal missing-path portability', () {
    for (final windows in [false, true]) {
      for (final code in windows ? [2, 3] : [2]) {
        test(
          'missing errno $code on ${windows ? 'Windows' : 'POSIX'} is empty',
          () async {
            await _withWindows(windows, () async {
              final journal = await FileWebDavSyncJournalStore(
                _ReadFile(existsResult: false, bytesError: _ioError(code)),
              ).read();
              expect(journal.toJson(), WebDavSyncJournal.empty().toJson());
            });
          },
        );
      }
    }

    for (final windows in [false, true]) {
      final codes = windows
          ? [5, 13, 32, 33, 123, 161, 206]
          : [3, 5, 13, 20, 22];
      for (final code in codes) {
        test(
          'errno $code on ${windows ? 'Windows' : 'POSIX'} fails closed',
          () async {
            await _withWindows(windows, () async {
              await expectLater(
                FileWebDavSyncJournalStore(
                  _ReadFile(existsResult: false, bytesError: _ioError(code)),
                ).read(),
                throwsA(_safeFailure('JOURNAL_READ_FAILED')),
              );
            });
          },
        );
      }
    }

    for (final code in [15, 53, 67, 123, 161, 206]) {
      test(
        'Windows typed PathNotFound errno $code is not an absent journal',
        () async {
          await _withWindows(true, () async {
            await expectLater(
              FileWebDavSyncJournalStore(
                _ReadFile(
                  existsResult: false,
                  bytesError: _ioError(code, typedMissing: true),
                ),
              ).read(),
              throwsA(_safeFailure('JOURNAL_READ_FAILED')),
            );
          });
        },
      );
    }

    test('unclassified I/O error after false exists fails closed', () async {
      await expectLater(
        FileWebDavSyncJournalStore(
          _ReadFile(
            existsResult: false,
            bytesError: const FileSystemException('private-io-message'),
          ),
        ).read(),
        throwsA(_safeFailure('JOURNAL_READ_FAILED')),
      );
    });

    for (final exists in [false, true]) {
      for (final code in [2, 3, 5, 13, 32]) {
        test(
          'I/O errno $code after ${exists ? 'true exists' : 'successful probe'} remains a failure',
          () async {
            await _withWindows(true, () async {
              await expectLater(
                FileWebDavSyncJournalStore(
                  _ReadFile(existsResult: exists, textError: _ioError(code)),
                ).read(),
                throwsA(_safeFailure('JOURNAL_READ_FAILED')),
              );
            });
          },
        );
      }
    }

    for (final exists in [false, true]) {
      test(
        'valid journal after ${exists ? 'true exists' : 'successful probe'} is read',
        () async {
          final journal = WebDavSyncJournal(
            document: WebDavSyncDocument.empty(),
            historyFingerprints: const {'history': 'fingerprint'},
          );
          final restored = await FileWebDavSyncJournalStore(
            _ReadFile(existsResult: exists, text: jsonEncode(journal.toJson())),
          ).read();
          expect(restored.toJson(), journal.toJson());
        },
      );

      for (final text in ['{broken', '[]', '{}', '{"document":null}']) {
        test(
          'corrupt journal $text after exists=$exists remains invalid',
          () async {
            await expectLater(
              FileWebDavSyncJournalStore(
                _ReadFile(existsResult: exists, text: text),
              ).read(),
              throwsA(_safeFailure('JOURNAL_INVALID')),
            );
          },
        );
      }
    }

    test(
      'valid journal header with corrupt document remains invalid',
      () async {
        final raw = WebDavSyncJournal.empty().toJson();
        raw['document'] = {'history': <String, Object?>{}};
        await expectLater(
          FileWebDavSyncJournalStore(
            _ReadFile(existsResult: true, text: jsonEncode(raw)),
          ).read(),
          throwsA(_safeFailure('JOURNAL_INVALID')),
        );
      },
    );

    test(
      'real missing parent is empty then atomic write round trips',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'journal-portability-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final file = File.fromUri(
          directory.uri.resolve('missing/parent/journal.json'),
        );
        final store = FileWebDavSyncJournalStore(file);
        expect(await file.parent.exists(), isFalse);
        expect(
          (await store.read()).toJson(),
          WebDavSyncJournal.empty().toJson(),
        );
        expect(await file.parent.exists(), isFalse);
        final journal = WebDavSyncJournal(
          document: WebDavSyncDocument.empty(),
          historyFingerprints: const {'history': 'fingerprint'},
        );
        await store.write(journal);
        expect((await store.read()).toJson(), journal.toJson());
        await store.write(WebDavSyncJournal.empty());
        expect(
          (await store.read()).toJson(),
          WebDavSyncJournal.empty().toJson(),
        );
        expect(await file.parent.list().map((entity) => entity.path).toList(), [
          file.path,
        ]);
      },
    );
  });
}
