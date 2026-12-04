import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';
import 'package:webhtv_pc/ui/webdav_sync_section.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

import 'support/webdav_state_fixture.dart';

Finder field(String name) => find.byKey(ValueKey('webdav-$name'));

Future<void> mount(WidgetTester tester, WebDavSyncState state) async {
  tester.view.physicalSize = const Size(1000, 980);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: WebDavSettingsPage(state)));
}

Future<({WebDavSyncState state, MemoryCredentials credentials})> localState({
  void Function(String, String, String)? request,
  void Function(VoidCallback)? schedule,
  LogService? log,
}) async {
  final dir = Directory.systemTemp.createTempSync('autosave-');
  final credentials = MemoryCredentials();
  final database = AppDatabase.inMemory();
  final state = WebDavSyncState(
    settingsPath: '${dir.path}/settings.json',
    journalFile: File('${dir.path}/journal'),
    database: () => database,
    scheduler: (_, tick) {
      schedule?.call(tick);
      return () {};
    },
    transportFactory: (endpoint, username, secret) {
      request?.call(endpoint, username, secret);
      throw const WebDavSyncException('HTTP_503');
    },
    credentialStore: credentials,
    log: log,
  );
  await state.load();
  addTearDown(() {
    state.dispose();
    database.dispose();
    dir.deleteSync(recursive: true);
  });
  return (state: state, credentials: credentials);
}

Future<void> enterComplete(WidgetTester tester) async {
  await tester.enterText(field('endpoint'), 'https://cloud.example/dav/');
  await tester.enterText(field('username'), 'alice');
  await tester.enterText(field('password'), 'first-secret');
}

void main() {
  setUpAll(() async {
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });
  testWidgets(
    'no save button; first complete input persists after 600ms without syncing',
    (tester) async {
      final f = await localState();
      await mount(tester, f.state);
      expect(field('save'), findsNothing);
      expect(f.credentials.reads, 0);
      expect(f.credentials.writes, 0);
      await enterComplete(tester);
      expect(f.state.configurationEditing, isTrue);
      await tester.pump(const Duration(milliseconds: 599));
      expect(f.credentials.writes, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(f.credentials.writes, 1);
      expect(f.state.credentialsConfigured, isTrue);
      expect(f.state.configuration.autoEnabled, isFalse);
      expect(f.state.configurationEditing, isFalse);
      expect(f.credentials.reads, 0);
    },
  );

  testWidgets(
    'mount during external save never clears editing or reads keyring',
    (tester) async {
      final f = await localState();
      final gate = Completer<void>();
      f.credentials.writeGate = gate;
      f.state.setConfigurationEditing(true);
      final saving = f.state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'external',
      );
      await mount(tester, f.state);
      expect(f.state.saving, isTrue);
      expect(f.state.configurationEditing, isTrue);
      expect(f.credentials.writes, 1);
      expect(f.credentials.reads, 0);
      gate.complete();
      await tester.pump();
      expect(await saving, isTrue);
      expect(f.state.configurationEditing, isTrue);
      expect(f.credentials.writes, 1);
      expect(f.credentials.reads, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'external configuration revision refreshes clean controllers after an autosave',
    (tester) async {
      final f = await localState();
      await mount(tester, f.state);
      await enterComplete(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      await f.state.saveConfiguration(
        endpointUrl: 'https://other.example/dav/',
        username: 'bob',
        password: 'external',
      );
      await tester.pump();
      expect(
        tester.widget<TextField>(field('username')).controller!.text,
        'bob',
      );
      expect(
        tester.widget<TextField>(field('endpoint')).controller!.text,
        startsWith('https://other.example/'),
      );
    },
  );

  testWidgets(
    'typing coalesces for 600ms and preserves focused password and selection',
    (tester) async {
      final f = await localState();
      await mount(tester, f.state);
      await enterComplete(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(field('password'), 'new-secret');
      final controller = tester
          .widget<TextField>(field('password'))
          .controller!;
      controller.selection = const TextSelection(
        baseOffset: 2,
        extentOffset: 5,
      );
      await tester.pump(const Duration(milliseconds: 599));
      expect(f.credentials.writes, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(f.credentials.writes, 1);
      expect(controller.text, 'new-secret');
      expect(
        controller.selection,
        const TextSelection(baseOffset: 2, extentOffset: 5),
      );
      for (final name in [
        'history',
        'favorites',
        'subscriptions',
        'preferences',
      ]) {
        await tester.ensureVisible(field('scope-$name'));
        if (tester.widget<CheckboxListTile>(field('scope-$name')).value ==
            true) {
          await tester.tap(field('scope-$name'));
        }
        await tester.pump();
      }
      expect(f.state.configuration.selection.any, isFalse);
      expect(f.state.canSync, isFalse);
      expect(f.credentials.writes, 1);
      expect(f.credentials.reads, 0);
    },
  );

  testWidgets(
    'sync flushes without debounce and repeated click waits for latest credentials and scopes',
    (tester) async {
      final requests = <(String, String, String, bool)>[];
      late WebDavSyncState state;
      final f = await localState(
        request: (endpoint, user, secret) {
          requests.add((
            endpoint,
            user,
            secret,
            state.configuration.selection.history,
          ));
        },
      );
      state = f.state;
      final gate = Completer<void>();
      f.credentials.writeGate = gate;
      await mount(tester, state);
      await enterComplete(tester);
      await tester.ensureVisible(field('sync-now'));
      expect(field('sync-now').hitTestable(), findsOneWidget);
      await tester.tap(field('sync-now'));
      await tester.pump();
      expect(f.credentials.writes, 1);
      expect(state.saving, isTrue);
      expect(tester.widget<TextField>(field('password')).enabled, isTrue);
      await tester.enterText(field('password'), 'latest-secret');
      await tester.ensureVisible(field('scope-history'));
      await tester.tap(field('scope-history'));
      await tester.pump();
      await tester.ensureVisible(field('sync-now'));
      await tester.tap(field('sync-now'));
      await tester.pump();
      expect(requests, isEmpty);
      gate.complete();
      await tester.pumpAndSettle();
      expect(f.credentials.writes, 2);
      expect(requests, [
        (
          'https://cloud.example/dav/webhtv-pc-sync-v1.json',
          'alice',
          'latest-secret',
          false,
        ),
      ]);
      expect(state.configurationEditing, isFalse);
    },
  );

  testWidgets(
    'older completion never clears new focused password or new HTTP consent',
    (tester) async {
      final f = await localState();
      final gate = Completer<void>();
      f.credentials.writeGate = gate;
      await mount(tester, f.state);
      await enterComplete(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.enterText(field('password'), 'second-secret');
      await tester.ensureVisible(field('allow-http'));
      await tester.tap(field('allow-http'));
      await tester.pump();
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<TextField>(field('password')).controller!.text,
        'second-secret',
      );
      expect(
        tester.widget<CheckboxListTile>(field('allow-http')).value,
        isTrue,
      );
      expect(f.credentials.value!.password, 'second-secret');
      expect(f.state.configuration.allowInsecureHttp, isTrue);
      expect(f.credentials.writes, 2);
    },
  );

  testWidgets(
    'invalid draft and failed keyring block requests retain input and retry explicitly',
    (tester) async {
      var requests = 0;
      final f = await localState(request: (_, _, _) => requests++);
      await mount(tester, f.state);
      await enterComplete(tester);
      f.credentials.fail = true;
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(f.credentials.writes, 1);
      expect(f.state.configurationEditing, isTrue);
      expect(
        tester.widget<TextField>(field('password')).controller!.text,
        'first-secret',
      );
      await tester.pump(const Duration(minutes: 1));
      expect(f.credentials.writes, 1);
      expect(requests, 0);
      f.credentials.fail = false;
      await tester.ensureVisible(field('sync-now'));
      await tester.tap(field('sync-now'));
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(f.credentials.writes, 2);
      await finishSync(tester, f.state);
      await tester.enterText(field('endpoint'), 'invalid');
      await tester.ensureVisible(field('sync-now'));
      await tester.tap(field('sync-now'));
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(f.credentials.writes, 2);
      expect(f.state.configurationEditing, isTrue);
      expect(
        tester.widget<Text>(field('error')).data,
        contains('INVALID_WEBDAV_URL'),
      );
    },
  );

  testWidgets(
    'identity changes revoke HTTP consent and never borrow old account credentials',
    (tester) async {
      final f = await localState();
      await f.state.saveConfiguration(
        endpointUrl: 'http://old.example/dav/',
        username: 'alice',
        password: 'old-secret',
        allowInsecureHttp: true,
      );
      await mount(tester, f.state);
      await tester.enterText(field('endpoint'), 'http://new.example/dav/');
      await tester.ensureVisible(field('allow-http'));
      await tester.tap(field('allow-http'));
      await tester.enterText(field('username'), 'bob');
      await tester.pump();
      expect(
        tester.widget<CheckboxListTile>(field('allow-http')).value,
        isFalse,
      );
      await tester.enterText(field('password'), 'bob-secret');
      await tester.pump(const Duration(milliseconds: 600));
      expect(f.credentials.writes, 1);
      expect(f.state.configuration.username, 'alice');
      await tester.ensureVisible(field('allow-http'));
      await tester.tap(field('allow-http'));
      await tester.pump();
      expect(f.credentials.writes, 2);
      expect(f.state.configuration.username, 'bob');
      expect(f.state.configuration.allowInsecureHttp, isTrue);
    },
  );

  testWidgets(
    'scope-only autosave preserves cached credentials without keyring reads or writes',
    (tester) async {
      var requests = 0;
      final f = await localState(request: (_, _, _) => requests++);
      await f.state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'cached',
      );
      await mount(tester, f.state);
      f.credentials.fail = true;
      await tester.ensureVisible(field('scope-history'));
      await tester.tap(field('scope-history'));
      await tester.pump();
      await tester.ensureVisible(field('sync-now'));
      await tester.tap(field('sync-now'));
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(f.credentials.writes, 1);
      expect(f.credentials.reads, 0);
    },
  );

  testWidgets(
    'clear cancels debounce and drains inflight write before erasing credentials',
    (tester) async {
      final f = await localState();
      await mount(tester, f.state);
      await enterComplete(tester);
      final gate = Completer<void>();
      f.credentials.writeGate = gate;
      await tester.pump(const Duration(milliseconds: 600));
      await tester.enterText(field('password'), 'must-not-return');
      await tester.ensureVisible(field('clear'));
      await tester.tap(field('clear'));
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(f.credentials.writes, 1);
      expect(f.credentials.clears, 1);
      expect(f.credentials.values, isEmpty);
      expect(f.state.credentialsConfigured, isFalse);
      expect(
        tester.widget<TextField>(field('password')).controller!.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'navigation before debounce flushes complete draft without disposed setState',
    (tester) async {
      final f = await localState();
      await mount(tester, f.state);
      await enterComplete(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(f.credentials.writes, 1);
      expect(f.state.credentialsConfigured, isTrue);
      expect(f.state.configurationEditing, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'replacement flushes old draft only to old state and never clears new editing',
    (tester) async {
      final old = await localState();
      final next = await localState();
      final gate = Completer<void>();
      old.credentials.writeGate = gate;
      await mount(tester, old.state);
      await enterComplete(tester);
      await tester.pumpWidget(
        MaterialApp(home: WebDavSettingsPage(next.state)),
      );
      await tester.pump();
      await tester.enterText(field('endpoint'), 'invalid-new');
      gate.complete();
      await tester.pump();
      expect(old.credentials.writes, 1);
      expect(old.state.credentialsConfigured, isTrue);
      expect(next.credentials.writes, 0);
      expect(next.state.configurationEditing, isTrue);
      expect(
        tester.widget<TextField>(field('endpoint')).controller!.text,
        'invalid-new',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'reopening same state retains invalid draft and explicit retry works',
    (tester) async {
      final f = await localState();
      await mount(tester, f.state);
      await tester.enterText(field('endpoint'), 'invalid-draft');
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(MaterialApp(home: WebDavSettingsPage(f.state)));
      expect(
        tester.widget<TextField>(field('endpoint')).controller!.text,
        'invalid-draft',
      );
      await enterComplete(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(f.state.credentialsConfigured, isTrue);
      expect(f.state.configurationEditing, isFalse);
    },
  );

  testWidgets(
    'reopening same state inherits inflight queue and latest draft wins',
    (tester) async {
      final f = await localState();
      final gate = Completer<void>();
      f.credentials.writeGate = gate;
      await mount(tester, f.state);
      await enterComplete(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(MaterialApp(home: WebDavSettingsPage(f.state)));
      expect(
        tester.widget<TextField>(field('username')).controller!.text,
        'alice',
      );
      await tester.enterText(field('password'), 'reopened-secret');
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(f.credentials.value!.password, 'reopened-secret');
      expect(f.state.configurationEditing, isFalse);
      expect(f.credentials.writes, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'invalid autosave emits the same sanitized validation diagnostic to log and UI',
    (tester) async {
      final log = LogService();
      final f = await localState(log: log);
      addTearDown(log.dispose);
      await mount(tester, f.state);
      await tester.enterText(
        field('endpoint'),
        'https://sentinel:secret@cloud.example/private',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(log.entries.last.message, f.state.lastError);
      expect(f.state.lastError, contains('phase=validate'));
      expect(f.state.lastError, contains('URL_CREDENTIALS_NOT_ALLOWED'));
      expect(f.state.lastError, isNot(contains('sentinel')));
      expect(f.state.lastError, isNot(contains('private')));
      expect(f.credentials.writes, 0);
      expect(f.credentials.reads, 0);
    },
  );

  testWidgets(
    'clear before debounce drops draft and disposed invalid draft never restores auto requests',
    (tester) async {
      var requests = 0;
      final f = await localState(request: (_, _, _) => requests++);
      await f.state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'cached',
      );
      await mount(tester, f.state);
      await tester.enterText(field('password'), 'discarded');
      await tester.ensureVisible(field('clear'));
      await tester.tap(field('clear'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(f.credentials.writes, 1);
      expect(f.credentials.values, isEmpty);
      await tester.enterText(field('endpoint'), 'invalid');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      expect(f.state.configurationEditing, isTrue);
      expect(f.state.canSync, isFalse);
      expect(requests, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dark light and small error captures retain hit-testable primary sync',
    (tester) async {
      const captureKey = ValueKey('autosave-evidence');
      final f = await localState();
      await f.state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'first-secret',
      );
      tester.view.physicalSize = const Size(1000, 980);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> render(Brightness brightness) async {
        final theme = buildAppTheme(brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
            ),
            builder: (_, child) =>
                RepaintBoundary(key: captureKey, child: child!),
            home: WebDavSettingsPage(f.state),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> capture(String name) async {
        expect(field('save'), findsNothing);
        expect(field('sync-now').hitTestable(), findsOneWidget);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(captureKey),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final dir = Directory('../../.local/webdav-autosave-ui/after')
            ..createSync(recursive: true);
          await File('${dir.path}/webdav-$name-after.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      await render(Brightness.dark);
      await tester.tap(field('password'));
      await tester.pump();
      await capture('dark');
      await render(Brightness.light);
      await capture('light');
      tester.view.physicalSize = const Size(720, 620);
      await tester.enterText(field('endpoint'), 'invalid');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('sync-now'));
      await tester.pump();
      expect(field('error').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await capture('small-error');
    },
  );

  for (final failSave in [false, true]) {
    testWidgets(
      'auto disable survives inflight credential save failure=$failSave and navigation',
      (tester) async {
        var requests = 0;
        VoidCallback? tick;
        final f = await localState(
          request: (_, _, _) => requests++,
          schedule: (value) => tick = value,
        );
        await f.state.saveConfiguration(
          endpointUrl: 'https://cloud.example/dav/',
          username: 'alice',
          password: 'cached',
        );
        await f.state.setAutoEnabled(true);
        await mount(tester, f.state);
        f.state.setForeground(true);
        await tester.pumpAndSettle();
        final before = requests;
        final gate = Completer<void>();
        f.credentials.writeGate = gate;
        await tester.enterText(field('password'), 'replacement-secret');
        await tester.pump(const Duration(milliseconds: 600));
        expect(f.state.saving, isTrue);
        await tester.drag(find.byType(ListView), const Offset(0, -1200));
        await tester.pump();
        await tester.ensureVisible(field('auto'));
        expect(field('auto').hitTestable(), findsOneWidget);
        await tester.tap(field('auto'));
        await tester.pump();
        tick?.call();
        expect(requests, before);
        await tester.pumpWidget(const SizedBox());
        f.credentials.fail = failSave;
        gate.complete();
        await tester.pump();
        await tester.pump();
        expect(f.state.configuration.autoEnabled, isFalse);
        expect(f.state.configurationEditing, failSave);
        if (failSave) {
          await tester.pumpWidget(
            MaterialApp(home: WebDavSettingsPage(f.state)),
          );
          expect(
            tester.widget<Text>(field('error')).data,
            contains('CREDENTIAL_STORE_UNAVAILABLE'),
          );
        }
        tick?.call();
        await tester.pump();
        expect(requests, before);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'old timer cannot sync during invalid draft and failed auto enable stays off',
    (tester) async {
      var requests = 0;
      VoidCallback? oldTick;
      final f = await localState(
        request: (_, _, _) => requests++,
        schedule: (tick) => oldTick = tick,
      );
      await f.state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'cached',
      );
      await mount(tester, f.state);
      f.state.setForeground(true);
      await f.state.setAutoEnabled(true);
      await tester.pumpAndSettle();
      await finishSync(tester, f.state);
      final before = requests;
      await tester.enterText(field('username'), 'new-account');
      oldTick!();
      await tester.pump(const Duration(milliseconds: 600));
      expect(requests, before);
      expect(f.state.configurationEditing, isTrue);
      await tester.pump();
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('auto'));
      await tester.tap(field('auto'));
      await tester.pump();
      expect(f.state.configuration.autoEnabled, isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('auto'));
      await tester.tap(field('auto'));
      await tester.pumpAndSettle();
      expect(f.state.configuration.autoEnabled, isFalse);
      expect(requests, before);
    },
  );
}

Future<void> finishSync(WidgetTester tester, WebDavSyncState state) async {
  if (!state.busy) return;
  await tester.runAsync(() async {
    final done = Completer<void>();
    void changed() {
      if (!state.busy && !done.isCompleted) done.complete();
    }

    state.addListener(changed);
    try {
      await done.future.timeout(const Duration(seconds: 5));
    } finally {
      state.removeListener(changed);
    }
  });
  await tester.pump();
}
