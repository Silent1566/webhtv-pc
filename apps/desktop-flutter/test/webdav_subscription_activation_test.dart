import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/config_pages.dart';

import 'support/detail_test_seams.dart';

Map<String, Object?> configJson(String name) => {
  'name': name,
  'sites': [
    {
      'key': name,
      'name': name,
      'type': 1,
      'api': 'https://fixture.example/api/',
    },
  ],
};

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  late Directory directory;
  late HttpServer server;
  late AppState state;
  late String origin;
  late int active;
  var requests = 0;
  var fail = false;
  Completer<void>? responseGate;
  Completer<void>? arrived;

  setUp(
    () => HttpOverrides.runWithHttpOverrides(() async {
      directory = Directory.systemTemp.createTempSync('webdav-activation-');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin = 'http://127.0.0.1:${server.port}/subscription.json';
      requests = 0;
      fail = false;
      responseGate = null;
      arrived = null;
      server.listen((request) async {
        if (request.uri.path == '/subscription.json') requests++;
        if (arrived != null && !arrived!.isCompleted) arrived!.complete();
        await request.drain<void>();
        if (responseGate != null) await responseGate!.future;
        request.response.statusCode = fail ? 503 : 200;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(configJson('fetched')));
        await request.response.close();
      });
      state = AppState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${directory.path}/config',
            'data': '${directory.path}/data',
            'cache': '${directory.path}/cache',
            'state': '${directory.path}/state',
          },
        ),
        log: MemoryOnlyLogService(),
        httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
      );
      await state.bootstrap();
      active = state.database!.saveConfig(
        name: 'old',
        origin: 'inline://json',
        json: configJson('old'),
      );
      expect(
        await state.activateConfigRecord(active),
        isTrue,
        reason: state.lastError?.logLine,
      );
    }, _RealHttpOverrides()),
  );

  tearDown(() async {
    if (responseGate != null && !responseGate!.isCompleted) {
      responseGate!.complete();
    }
    state.dispose();
    await server.close(force: true);
    directory.deleteSync(recursive: true);
  });

  int placeholder() => state.database!.saveConfig(
    name: 'synced address',
    origin: origin,
    sourceKey: LocalSourceKey.of(origin),
    json: const {},
    contentType: 'webdav-subscription',
    makeActive: false,
  );

  test('click fetches placeholder in place before activating; background stays offline', () async {
    final id = placeholder();
    final beforeConfig = state.config;
    await state.refreshConfigsInBackground();
    expect(requests, 0);
    expect(state.activeRecord?.id, active);
    expect(state.config, same(beforeConfig));
    expect(await state.activateConfigRecord(id), isTrue);
    expect(requests, 1);
    expect(state.activeRecord?.id, id);
    expect(state.database!.activeConfig()?.id, id);
    expect(state.config?.name, 'fetched');
    expect(state.savedConfigs, hasLength(2));
    expect(state.configRecordById(id)?.json, isNotEmpty);
    expect(state.configRecordById(id)?.name, 'synced address');
  });

  test(
    'fetch failure keeps active record, config, site and playback intact',
    () async {
      final id = placeholder();
      final config = state.config;
      final site = state.selectedSite;
      fail = true;
      expect(await state.activateConfigRecord(id), isFalse);
      expect(requests, greaterThan(0));
      expect(state.activeRecord?.id, active);
      expect(state.database!.activeConfig()?.id, active);
      expect(state.config, same(config));
      expect(state.selectedSite, same(site));
      expect(state.configRecordById(id)?.json, isEmpty);
    },
  );

  test('late fetch cannot overwrite a newer user selection', () async {
    final id = placeholder();
    responseGate = Completer<void>();
    arrived = Completer<void>();
    final pending = state.activateConfigRecord(id);
    await arrived!.future.timeout(const Duration(seconds: 5));
    final other = state.database!.saveConfig(
      name: 'other',
      origin: 'https://other.example/config.json',
      json: configJson('other'),
    );
    expect(await state.activateConfigRecord(other), isTrue);
    final selectedConfig = state.config;
    responseGate!.complete();
    expect(await pending, isFalse);
    expect(state.database!.activeConfig()?.id, other);
    expect(state.activeRecord?.id, other);
    expect(state.config, same(selectedConfig));
    expect(state.configRecordById(id)?.json, isEmpty);
  });

  test(
    'late placeholder fetch cannot write after database replacement',
    () async {
      final id = placeholder();
      responseGate = Completer<void>();
      arrived = Completer<void>();
      final pending = state.activateConfigRecord(id);
      await arrived!.future.timeout(const Duration(seconds: 5));
      final originalDatabase = state.database;
      expect(await state.resetAllData(), isNull);
      expect(state.database, isNot(same(originalDatabase)));
      responseGate!.complete();
      expect(await pending, isFalse);
      expect(state.savedConfigs, isEmpty);
      expect(state.activeRecord, isNull);
      expect(state.config, isNull);
    },
  );

  test(
    'late failed request leaves newer selection and its error untouched',
    () async {
      final id = placeholder();
      responseGate = Completer<void>();
      arrived = Completer<void>();
      final pending = state.activateConfigRecord(id);
      await arrived!.future.timeout(const Duration(seconds: 5));
      expect(await state.activateConfigRecord(active), isTrue);
      state.clearError();
      fail = true;
      responseGate!.complete();
      expect(await pending, isFalse);
      expect(state.activeRecord?.id, active);
      expect(state.lastError, isNull);
    },
  );

  testWidgets('placeholder row explicitly says it needs loading', (
    tester,
  ) async {
    final id = placeholder();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConfigSwitcherDialog(
            records: state.savedConfigs,
            activeId: active,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(ValueKey('config-switch-option-$id')),
        matching: find.text('仅同步地址，点击加载'),
      ),
      findsOneWidget,
    );
  });
}
