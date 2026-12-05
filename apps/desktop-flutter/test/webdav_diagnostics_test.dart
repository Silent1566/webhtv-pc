import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';
import 'package:webhtv_pc/ui/webdav_sync_section.dart';

import 'support/webdav_state_fixture.dart';

class _FaultTransport extends HttpWebDavTransport {
  _FaultTransport(this.error)
    : super(
        endpointUrl: 'https://example.invalid/',
        username: '',
        password: '',
      );
  final Object error;
  @override
  Future<WebDavFetchedDocument> get() async => throw error;
}

class _BrokenLog extends LogService {
  @override
  void warning(String message, {String? scope}) =>
      throw StateError('sentinel-log');
}

void main() {
  test('credential save failures reach the same sanitized log sink', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-credential-log-');
    final paths = isolatedWebDavPaths(dir);
    final log = LogService();
    await log.open(paths.logDir);
    final credentials = MemoryCredentials()..fail = true;
    final state = WebDavSyncState(
      settingsPath: paths.settingsPath,
      journalFile: File('${paths.dataDir}/journal'),
      database: () => null,
      credentialStore: credentials,
      log: log,
    );
    addTearDown(() async {
      state.dispose();
      await log.dispose();
      dir.deleteSync(recursive: true);
    });
    expect(
      await state.saveConfiguration(
        endpointUrl: 'https://example.invalid/private',
        username: 'sentinel-user',
        password: 'sentinel-password',
      ),
      false,
    );
    expect(state.lastError, contains('CREDENTIAL_STORE_UNAVAILABLE'));
    expect(state.lastError, contains('phase=credential_write'));
    expect(log.entries.last.message, state.lastError);
    expect(await log.readPersisted(), isNot(contains('sentinel')));
    expect(state.lastError, isNot(contains('private-error-secret')));
  });

  test('native filesystem errors expose errno without path or message', () {
    final text = WebDavSyncState.safeError(
      const FileSystemException(
        'sentinel-secret',
        '/sentinel-private',
        OSError('sentinel-error', 13),
      ),
      phase: 'load',
    );
    expect(text, contains('errno=13'));
    expect(text, contains('UNEXPECTED_ERROR'));
    expect(text, contains('type=FileSystemException'));
    expect(text, isNot(contains('sentinel')));
  });

  test(
    'malformed saved settings logs load failure without exposing contents',
    () async {
      final dir = Directory.systemTemp.createTempSync('webdav-load-');
      final paths = isolatedWebDavPaths(dir);
      final log = LogService();
      final state = WebDavSyncState(
        settingsPath: paths.settingsPath,
        journalFile: File('${paths.dataDir}/journal'),
        database: () => null,
        log: log,
      );
      addTearDown(() async {
        state.dispose();
        await log.dispose();
        dir.deleteSync(recursive: true);
      });
      File(paths.settingsPath).writeAsStringSync('invalid sentinel-secret');
      await state.load();
      expect(state.lastError, contains('SETTINGS_READ_FAILED'));
      expect(log.entries.last.message, state.lastError);
      expect(state.lastError, isNot(contains('sentinel')));
    },
  );

  test('diagnostic sink failures cannot escape a failed save', () async {
    final dir = Directory.systemTemp.createTempSync('webdav-sink-');
    final paths = isolatedWebDavPaths(dir);
    final log = _BrokenLog();
    final state = WebDavSyncState(
      settingsPath: paths.settingsPath,
      journalFile: File('${paths.dataDir}/journal'),
      database: () => null,
      log: log,
    );
    addTearDown(() async {
      state.dispose();
      await log.dispose();
      dir.deleteSync(recursive: true);
    });
    expect(await state.saveConfiguration(endpointUrl: ''), false);
    expect(state.busy, false);
    expect(state.lastError, contains('INVALID_WEBDAV_URL'));
  });

  for (final item in <(Object, String, String)>[
    (
      const WebDavSyncException('DNS_LOOKUP_FAILED', 'sentinel-secret'),
      'DNS_LOOKUP_FAILED',
      'DNS',
    ),
    (
      const WebDavSyncException('CONNECTION_REFUSED', 'sentinel-secret'),
      'CONNECTION_REFUSED',
      '拒绝',
    ),
    (
      const HandshakeException('RECORD_LAYER_FAILURE sentinel-secret'),
      'TLS_HANDSHAKE_FAILED',
      '协议',
    ),
    (
      const WebDavTransportException(
        'TLS_PROTOCOL_MISMATCH',
        method: 'GET',
        stage: 'connect',
      ),
      'TLS_PROTOCOL_MISMATCH',
      '明文 HTTP',
    ),
    (
      const WebDavTransportException(
        'TLS_CERTIFICATE_FAILED',
        method: 'GET',
        stage: 'connect',
      ),
      'TLS_CERTIFICATE_FAILED',
      '证书',
    ),
    (
      const WebDavTransportException(
        'HTTP_405',
        method: 'MOVE',
        stage: 'response',
        statusCode: 405,
      ),
      'HTTP_405',
      '方法',
    ),
    (
      StateError(
        'sentinel-secret https://sentinel-host/private?token=sentinel-secret',
      ),
      'UNEXPECTED_ERROR',
      '未知',
    ),
  ]) {
    test('real log sink and UI diagnostic sanitize ${item.$2}', () async {
      final dir = Directory.systemTemp.createTempSync('webdav-diagnostics-');
      final paths = isolatedWebDavPaths(dir);
      await paths.ensureDirectories();
      final log = LogService();
      await log.open(paths.logDir);
      final db = AppDatabase.inMemory();
      final state = WebDavSyncState(
        settingsPath: paths.settingsPath,
        journalFile: File('${paths.dataDir}/journal'),
        database: () => db,
        credentialStore: MemoryCredentials(),
        log: log,
        transportFactory: (_, _, _) => _FaultTransport(item.$1),
      );
      addTearDown(() async {
        state.dispose();
        db.dispose();
        await log.dispose();
        dir.deleteSync(recursive: true);
      });
      await state.saveConfiguration(
        endpointUrl: 'https://sentinel-host/private-sentinel/',
        username: 'sentinel-user',
        password: 'sentinel-password',
      );
      await state.syncNow();
      expect(state.lastError, contains(item.$2));
      expect(state.lastError, contains(item.$3));
      expect(state.lastError, contains('phase=fetch'));
      if (item.$1 case final WebDavTransportException error) {
        expect(state.lastError, contains('method=${error.method}'));
        expect(state.lastError, contains('stage=${error.stage}'));
        if (error.statusCode != null) {
          expect(state.lastError, contains('status=${error.statusCode}'));
        }
      }
      expect(state.lastError, isNot(contains('sentinel')));
      final lines = log.entries.where((e) => e.scope == 'webdav');
      expect(lines, isNotEmpty);
      expect(lines.last.message, state.lastError);
      final persisted = await log.readPersisted();
      expect(persisted, contains('[webdav]'));
      expect(persisted, contains(item.$2));
      expect(persisted, isNot(contains('sentinel')));
      expect(state.lastSyncedAt, isNull);
    });
  }

  testWidgets('button-adjacent diagnostic includes safe code and phase', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('webdav-error-ui-');
    final paths = isolatedWebDavPaths(dir);
    final log = LogService();
    await tester.runAsync(() => log.open(paths.logDir));
    final state = WebDavSyncState(
      settingsPath: paths.settingsPath,
      journalFile: File('${paths.dataDir}/journal'),
      database: () => null,
      credentialStore: MemoryCredentials(),
      log: log,
    );
    addTearDown(() async {
      state.dispose();
      await log.dispose();
      dir.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(1000, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: WebDavSettingsPage(state)));
    await tester.enterText(
      find.byKey(const ValueKey('webdav-endpoint')),
      'not-a-webdav-url/private-sentinel?token=sentinel-secret',
    );
    await tester.pump();
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const ValueKey('webdav-sync-now'))),
      alignment: .88,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('webdav-sync-now')));
    await tester.pumpAndSettle();
    final text = tester
        .widget<Text>(find.byKey(const ValueKey('webdav-error')))
        .data!;
    expect(text, contains('INVALID_WEBDAV_URL'));
    expect(text, contains('phase=validate'));
    expect(text, isNot(contains('sentinel')));
    expect(log.entries, isNotEmpty);
    expect(log.entries.last.scope, 'webdav');
    expect(log.entries.last.message, text);
    expect(state.lastError, text);
    final persisted = await tester.runAsync(log.readPersisted);
    expect(persisted, contains('[webdav]'));
    expect(persisted, contains(text));
    expect(persisted, isNot(contains('sentinel')));
    expect(
      find.byKey(const ValueKey('webdav-error')).hitTestable(),
      findsOneWidget,
    );
  });
}
