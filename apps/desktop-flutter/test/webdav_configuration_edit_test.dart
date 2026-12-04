import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';

import 'support/webdav_state_fixture.dart';

void main() {
  test(
    'draft validation uses the same sanitized UI and persisted diagnostic',
    () async {
      final dir = Directory.systemTemp.createTempSync('webdav-edit-log-');
      final paths = isolatedWebDavPaths(dir);
      final log = LogService();
      await log.open(paths.logDir);
      final credentials = MemoryCredentials();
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
      await state.load();
      state.setConfigurationEditing(true);
      state.reportConfigurationError(
        const WebDavSyncException('INVALID_WEBDAV_URL', 'sentinel-secret'),
      );
      expect(state.lastError, contains('INVALID_WEBDAV_URL'));
      expect(state.lastError, contains('phase=validate'));
      expect(log.entries.last.message, state.lastError);
      expect(log.entries.last.scope, 'webdav');
      expect(await log.readPersisted(), isNot(contains('sentinel-secret')));
      expect(credentials.writes, 0);
      expect(state.configurationEditing, isTrue);
      expect(File(state.settingsPath).existsSync(), isFalse);
    },
  );

  test(
    'pending edits pause scheduled sync and prevent manual old-config requests',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      await f.configure();
      f.state.setForeground(true);
      await f.state.setAutoEnabled(true);
      await f.idle();
      final requests = f.requests;
      final obsoleteTick = f.tick!;
      f.state.setConfigurationEditing(true);
      expect(f.state.configurationEditing, isTrue);
      expect(f.state.canSync, isFalse);
      expect(f.tick, isNull);
      f.now = f.now.add(const Duration(minutes: 16));
      obsoleteTick();
      await f.state.syncNow();
      expect(f.requests, requests);
      expect(f.state.lastError, contains('CONFIGURATION_EDIT_PENDING'));
      expect(
        await f.state.saveConfiguration(
          endpointUrl: f.endpoint,
          username: 'alice',
        ),
        isTrue,
      );
      expect(
        f.state.canSync,
        isFalse,
        reason: 'a saved older draft is not permission to sync while newer edits remain',
      );
      f.state.setConfigurationEditing(false);
      expect(f.state.canSync, isTrue);
      expect(f.tick, isNotNull);
      await f.state.syncNow();
      expect(f.requests, greaterThan(requests));
    },
  );

  test(
    'editing cancels in-flight old transport before applying data',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      await f.configure();
      f.responseGate = Completer<void>();
      f.requestArrived = Completer<void>();
      final sync = f.state.syncNow();
      await f.requestArrived!.future;
      f.state.setConfigurationEditing(true);
      f.responseGate!.complete();
      await sync;
      expect(f.state.busy, isFalse);
      expect(f.refreshed, 0);
      expect(f.state.lastSyncedAt, isNull);
      expect(f.state.configurationEditing, isTrue);
    },
  );

  test(
    'new edit flag does not cancel a credential save already in progress',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      final gate = Completer<void>();
      f.credentials.writeGate = gate;
      final save = f.state.saveConfiguration(
        endpointUrl: f.endpoint,
        username: 'alice',
        password: 'secret',
      );
      expect(f.state.saving, isTrue);
      f.state.setConfigurationEditing(true);
      gate.complete();
      expect(await save, isTrue);
      expect(f.state.configurationEditing, isTrue);
      expect(f.state.canSync, isFalse);
      f.state.setConfigurationEditing(false);
      expect(f.state.canSync, isTrue);
    },
  );

  test(
    'invalid edit stays blocked rather than falling back to saved credentials',
    () async {
      final f = WebDavStateFixture();
      await f.open();
      addTearDown(f.close);
      await f.configure();
      f.state.setConfigurationEditing(true);
      expect(
        await f.state.saveConfiguration(endpointUrl: 'not a URL'),
        isFalse,
      );
      expect(f.state.configuration.endpointUrl, f.endpoint);
      expect(f.state.configurationEditing, isTrue);
      await f.state.syncNow();
      expect(f.requests, 0);
      expect(f.state.lastError, contains('CONFIGURATION_EDIT_PENDING'));
    },
  );
}
