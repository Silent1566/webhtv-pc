import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/app_paths.dart';

import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';

AppPaths isolatedWebDavPaths(Directory dir) => AppPaths.resolve(
  overrides: {
    'config': dir.absolute.path,
    'data': dir.absolute.path,
    'cache': dir.absolute.path,
    'state': dir.absolute.path,
  },
);

class MemoryCredentials implements WebDavCredentialStore {
  final values = <String, WebDavCredentials>{};
  WebDavCredentials? get value => values.values.firstOrNull;
  int reads = 0;
  int writes = 0;
  int clears = 0;
  bool fail = false;
  Completer<void>? writeGate;
  @override
  Future<WebDavCredentials?> read({
    required String scope,
    bool interactive = true,
  }) async {
    reads++;
    if (fail) throw StateError('private-error-secret');
    return values[scope];
  }

  @override
  Future<void> write(
    WebDavCredentials credentials, {
    required String scope,
  }) async {
    writes++;
    if (writeGate != null) await writeGate!.future;
    if (fail) throw StateError('private-error-secret');
    values[scope] = credentials;
  }

  @override
  Future<void> clear({required String scope}) async {
    clears++;
    if (fail) throw StateError('private-error-secret');
    values.remove(scope);
  }
}

class WebDavStateFixture {
  final dir = Directory.systemTemp.createTempSync('webdav-state-');
  AppDatabase database = AppDatabase.inMemory();
  final credentials = MemoryCredentials();
  DateTime now = DateTime(2026, 12, 4);
  VoidCallback? tick;
  Duration? interval;
  int requests = 0;
  int refreshed = 0;
  int responseStatus = 200;
  final authorizations = <String?>[];
  final uploads = <Map<String, dynamic>>[];
  WebDavSyncDocument remoteDocument = WebDavSyncDocument.empty();
  WebDavPreferencesStore? preferencesStore;
  int transportCreations = 0;
  Completer<void>? responseGate;
  Completer<void>? requestArrived;
  late HttpServer server;
  late WebDavSyncState state;
  String get endpoint =>
      'https://127.0.0.1:${server.port}/webhtv-pc-sync-v1.json';
  Future<void> open() async {
    await isolatedWebDavPaths(dir).ensureDirectories();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      authorizations.add(request.headers.value('authorization'));
      if (requestArrived != null && !requestArrived!.isCompleted) {
        requestArrived!.complete();
      }
      final body = await utf8.decoder.bind(request).join();
      if (request.method == 'PUT' && responseStatus == 200) {
        uploads.add(jsonDecode(body) as Map<String, dynamic>);
        remoteDocument = WebDavSyncDocument.decode(body);
      }
      if (responseGate != null) await responseGate!.future;
      try {
        request.response.statusCode = responseStatus;
        request.response.headers.set('ETag', '"fixture-v1"');
        request.response.write(remoteDocument.encode());
        await request.response.close();
      } catch (_) {}
    });
    state = WebDavSyncState(
      settingsPath: '${dir.path}/settings.json',
      journalFile: File('${dir.path}/webdav/journal'),
      database: () => database,
      credentialStore: credentials,
      preferencesStore: () => preferencesStore,
      clock: () => now,
      scheduler: (duration, callback) {
        interval = duration;
        tick = callback;
        return () {
          tick = null;
        };
      },
      onSynced: () {
        refreshed++;
      },
      transportFactory: (endpoint, username, password) {
        transportCreations++;
        return HttpWebDavTransport(
          endpointUrl: endpoint,
          username: username,
          password: password,
          allowLoopbackHttpForTest: true,
          overrideEndpointForTest: Uri.parse(endpoint).replace(scheme: 'http'),
        );
      },
    );
    await state.load();
  }

  Future<void> configure() async {
    await state.saveConfiguration(
      endpointUrl: endpoint,
      username: 'alice',
      password: '  secret  ',
    );
  }

  Future<void> idle() async {
    if (!state.busy) return;
    final complete = Completer<void>();
    void changed() {
      if (!state.busy && !complete.isCompleted) complete.complete();
    }

    state.addListener(changed);
    try {
      await complete.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          state.cancel();
          throw TimeoutException('WebDAV fixture did not become idle');
        },
      );
    } finally {
      state.removeListener(changed);
    }
  }

  Future<void> close({bool disposed = false}) async {
    if (responseGate != null && !responseGate!.isCompleted) {
      responseGate!.complete();
    }
    if (!disposed) state.dispose();
    await server.close(force: true);
    database.dispose();
    dir.deleteSync(recursive: true);
  }
}
