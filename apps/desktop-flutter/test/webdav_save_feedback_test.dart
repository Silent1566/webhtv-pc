import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/webdav_sync_section.dart';

import 'support/test_fonts.dart';
import 'support/webdav_state_fixture.dart';

const _captureKey = ValueKey('webdav-save-evidence');
const _autoSaveDelay = Duration(milliseconds: 600);

void main() {
  setUpAll(() async {
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });

  Future<void> capture(WidgetTester tester, String name) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_captureKey),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('../../.local/webdav-autosave-regression');
      await dir.create(recursive: true);
      await File('${dir.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<WebDavSyncState> mount(
    WidgetTester tester,
    MemoryCredentials credentials,
  ) async {
    final dir = Directory.systemTemp.createTempSync('webdav-save-');
    final state = WebDavSyncState(
      settingsPath: '${dir.path}/settings.json',
      journalFile: File('${dir.path}/journal'),
      database: () => null,
      credentialStore: credentials,
    );
    addTearDown(() {
      state.dispose();
      dir.deleteSync(recursive: true);
    });
    await state.load();
    tester.view.physicalSize = const Size(1000, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(Brightness.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
        ),
        builder: (_, child) => RepaintBoundary(key: _captureKey, child: child!),
        home: WebDavSettingsPage(state),
      ),
    );
    await tester.pumpAndSettle();
    return state;
  }

  Future<void> positionSync(WidgetTester tester) async {
    await tester.pump();
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const ValueKey('webdav-sync-now'))),
      alignment: 0.88,
    );
    await tester.pump();
  }

  testWidgets('autosave validation error is visible without another scroll', (
    tester,
  ) async {
    final state = await mount(tester, MemoryCredentials());
    await tester.enterText(
      find.byKey(const ValueKey('webdav-endpoint')),
      'not-a-webdav-url',
    );
    await positionSync(tester);
    await tester.pump(_autoSaveDelay);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('webdav-error'))).data,
      contains('INVALID_WEBDAV_URL'),
    );
    expect(state.configurationEditing, isTrue);
    expect(File(state.settingsPath).existsSync(), isFalse);
    await capture(tester, 'validation-after');
    expect(
      find.byKey(const ValueKey('webdav-error')).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets(
    'credential write timeout releases saving and never commits late result',
    (tester) async {
      final gate = Completer<void>();
      final credentials = MemoryCredentials()..writeGate = gate;
      final state = await mount(tester, credentials);
      await tester.enterText(
        find.byKey(const ValueKey('webdav-endpoint')),
        'https://cloud.example/dav/',
      );
      await tester.enterText(
        find.byKey(const ValueKey('webdav-username')),
        'alice',
      );
      await tester.enterText(
        find.byKey(const ValueKey('webdav-password')),
        'example-app-password',
      );
      await positionSync(tester);
      await tester.pump(_autoSaveDelay);
      await tester.pump();
      expect(state.saving, isTrue);
      await capture(tester, 'saving-after');
      await tester.pump(const Duration(seconds: 31));
      final remainedBusy = state.busy;
      final reportedError = state.lastError;
      final configBeforeLateCompletion = state.configuration.endpointUrl;
      gate.complete();
      await tester.pumpAndSettle();
      expect(
        remainedBusy,
        isFalse,
        reason: 'keyring operation cannot hold autosave busy forever',
      );
      expect(reportedError, contains('超时'));
      expect(configBeforeLateCompletion, isEmpty);
      expect(
        state.configuration.endpointUrl,
        isEmpty,
        reason: 'late keyring reply must not apply timed-out configuration',
      );
      expect(state.lastNotice, isNull);
      expect(File(state.settingsPath).existsSync(), isFalse);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('webdav-password')))
            .controller!
            .text,
        'example-app-password',
      );
    },
  );
  testWidgets(
    'successful autosave persists settings and gives visible confirmation',
    (tester) async {
      final credentials = MemoryCredentials();
      final state = await mount(tester, credentials);
      await tester.enterText(
        find.byKey(const ValueKey('webdav-endpoint')),
        'https://cloud.example/dav/',
      );
      await tester.enterText(
        find.byKey(const ValueKey('webdav-username')),
        'alice',
      );
      await tester.enterText(
        find.byKey(const ValueKey('webdav-password')),
        '  example-app-password  ',
      );
      await positionSync(tester);
      await tester.pump(const Duration(milliseconds: 599));
      expect(credentials.writes, 0);
      expect(state.configurationEditing, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(state.saving, isFalse);
      expect(state.lastError, isNull);
      expect(
        find.byKey(const ValueKey('webdav-notice')).hitTestable(),
        findsOneWidget,
      );
      final raw = File(state.settingsPath).readAsStringSync();
      final root = jsonDecode(raw) as Map<String, dynamic>;
      expect(
        (root['webdav'] as Map)['endpointUrl'],
        'https://cloud.example/dav/webhtv-pc-sync-v1.json',
      );
      expect(raw, isNot(contains('example-app-password')));
      expect(credentials.value!.password, '  example-app-password  ');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('webdav-password')))
            .controller!
            .text,
        isEmpty,
      );
      await capture(tester, 'success-after');
    },
  );

  testWidgets(
    'secure store error stays visible and preserves password draft for retry',
    (tester) async {
      final credentials = MemoryCredentials()..fail = true;
      final state = await mount(tester, credentials);
      await tester.enterText(
        find.byKey(const ValueKey('webdav-endpoint')),
        'https://cloud.example/dav/',
      );
      await tester.enterText(
        find.byKey(const ValueKey('webdav-username')),
        'alice',
      );
      await tester.enterText(
        find.byKey(const ValueKey('webdav-password')),
        'example-app-password',
      );
      await positionSync(tester);
      await tester.pump(_autoSaveDelay);
      await tester.pumpAndSettle();
      expect(state.lastError, contains('系统凭据存储不可用'));
      expect(
        find.byKey(const ValueKey('webdav-error')).hitTestable(),
        findsOneWidget,
      );
      expect(state.lastError, isNot(contains('private-error-secret')));
      expect(File(state.settingsPath).existsSync(), isFalse);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('webdav-password')))
            .controller!
            .text,
        'example-app-password',
      );
      credentials.fail = false;
      await positionSync(tester);
      expect(
        tester
            .widget<ButtonStyleButton>(find.byKey(const ValueKey('webdav-sync-now')))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.byKey(const ValueKey('webdav-sync-now')));
      await tester.pumpAndSettle();
      expect(state.lastError, contains('DATABASE_UNAVAILABLE'));
      expect(state.credentialsConfigured, isTrue);
      expect(state.configurationEditing, isFalse);
      expect(credentials.writes, 2);
    },
  );

  testWidgets(
    'late credential write cannot race with a retry or alter saved settings',
    (tester) async {
      final credentials = MemoryCredentials();
      final state = await mount(tester, credentials);
      expect(
        await state.saveConfiguration(
          endpointUrl: 'https://cloud.example/dav/',
          username: 'alice',
          password: 'first-password',
        ),
        isTrue,
      );
      final before = File(state.settingsPath).readAsStringSync();
      final gate = Completer<void>();
      credentials.writeGate = gate;
      final timedOut = state.saveConfiguration(
        endpointUrl: 'https://other.example/dav/',
        username: 'bob',
        password: 'delayed-password',
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 31));
      expect(await timedOut, isFalse);
      final writes = credentials.writes;
      expect(
        await state.saveConfiguration(
          endpointUrl: 'https://other.example/dav/',
          username: 'bob',
          password: 'retry-password',
        ),
        isFalse,
      );
      expect(
        credentials.writes,
        writes,
        reason: 'native call is still pending, so a newer write must not run ahead of it',
      );
      expect(state.lastError, contains('上次请求'));
      expect(File(state.settingsPath).readAsStringSync(), before);
      gate.complete();
      await tester.pumpAndSettle();
      expect(state.configuration.username, 'alice');
      expect(File(state.settingsPath).readAsStringSync(), before);
      credentials.writeGate = null;
      expect(
        await state.saveConfiguration(
          endpointUrl: 'https://other.example/dav/',
          username: 'bob',
          password: 'retry-password',
        ),
        isTrue,
      );
      expect(
        credentials.values[state.currentScope]!.password,
        'retry-password',
      );
      expect(state.configuration.username, 'bob');
    },
  );
  testWidgets('pending keyring write blocks scope-only save until it settles', (
    tester,
  ) async {
    final credentials = MemoryCredentials();
    final state = await mount(tester, credentials);
    expect(
      await state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'first-password',
      ),
      isTrue,
    );
    final before = File(state.settingsPath).readAsStringSync();
    final gate = Completer<void>();
    credentials.writeGate = gate;
    final pending = state.saveConfiguration(
      endpointUrl: 'https://cloud.example/dav/',
      username: 'alice',
      password: 'updated-password',
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    expect(await pending, isFalse);
    final saved = await state.saveConfiguration(
      endpointUrl: 'https://cloud.example/dav/',
      username: 'alice',
      selection: state.configuration.selection.copyWith(favorites: false),
    );
    gate.complete();
    await tester.pumpAndSettle();
    expect(
      saved,
      isFalse,
      reason:
          'range-only save cannot bypass an outstanding credential mutation',
    );
    expect(File(state.settingsPath).readAsStringSync(), before);
    expect(state.lastError, contains('上次请求'));
  });
  testWidgets(
    'system unlock taking window focus does not silently cancel configuration save',
    (tester) async {
      final gate = Completer<void>();
      final credentials = MemoryCredentials()..writeGate = gate;
      final state = await mount(tester, credentials);
      state.setForeground(true);
      final saving = state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'example-app-password',
      );
      await tester.pump();
      expect(state.saving, isTrue);
      state.setForeground(false);
      gate.complete();
      await tester.pumpAndSettle();
      final saved = await saving;
      state.setForeground(true);
      await tester.pump();
      expect(
        saved,
        isTrue,
        reason: 'system unlock dialog changing focus is not a request to discard local configuration',
      );
      expect(state.lastError, isNull);
      expect(state.lastNotice, contains('配置已保存'));
      expect(File(state.settingsPath).existsSync(), isTrue);
    },
  );

  testWidgets(
    'explicit cancellation still prevents a pending save from changing settings',
    (tester) async {
      final gate = Completer<void>();
      final credentials = MemoryCredentials()..writeGate = gate;
      final state = await mount(tester, credentials);
      final saving = state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'example-app-password',
      );
      await tester.pump();
      state.cancel();
      gate.complete();
      await tester.pumpAndSettle();
      expect(await saving, isFalse);
      expect(state.configuration.endpointUrl, isEmpty);
      expect(File(state.settingsPath).existsSync(), isFalse);
    },
  );
}
