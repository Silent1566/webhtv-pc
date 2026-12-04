import 'dart:async';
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

const _captureKey = ValueKey('webdav-visual-evidence');
const _autoSaveDelay = Duration(milliseconds: 600);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'HTTP consent is discoverable with plaintext warning and clears on identity edits',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('webdav-http-ui-');
      final credentials = MemoryCredentials();
      final paths = isolatedWebDavPaths(dir);
      final state = WebDavSyncState(
        settingsPath: paths.settingsPath,
        journalFile: File('${paths.dataDir}/journal'),
        database: () => null,
        credentialStore: credentials,
      );
      addTearDown(() {
        state.dispose();
        dir.deleteSync(recursive: true);
      });
      await state.saveConfiguration(
        endpointUrl: 'https://cloud.example/dav/',
        username: 'alice',
        password: 'saved-secret',
      );
      tester.view.physicalSize = const Size(1000, 980);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: WebDavSettingsPage(state)));
      expect(find.byKey(const ValueKey('webdav-save')), findsNothing);
      final option = find.byKey(const ValueKey('webdav-allow-http'));
      expect(option, findsOneWidget);
      expect(tester.widget<CheckboxListTile>(option).value, false);
      expect(find.textContaining('明文'), findsWidgets);
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(option).value, true);
      expect(state.configuration.allowInsecureHttp, true);
      await tester.enterText(
        find.byKey(const ValueKey('webdav-password')),
        'draft-secret',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final writesBeforeIdentityEdit = credentials.writes;
      expect(credentials.value!.password, 'draft-secret');
      await tester.enterText(
        find.byKey(const ValueKey('webdav-endpoint')),
        'http://new.example/dav/',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(option).value, false);
      final password = tester.widget<TextField>(
        find.byKey(const ValueKey('webdav-password')),
      );
      expect(password.controller!.text, isEmpty);
      expect(password.decoration!.hintText, isNot(contains('已安全保存')));
      await tester.tap(option);
      await tester.enterText(
        find.byKey(const ValueKey('webdav-username')),
        'bob',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(option).value, false);
      await tester.pump(_autoSaveDelay);
      await tester.pumpAndSettle();
      expect(
        state.configuration.endpointUrl,
        startsWith('https://cloud.example/'),
      );
      expect(credentials.writes, writesBeforeIdentityEdit);
      expect(credentials.values, hasLength(1));
      expect(state.configurationEditing, isTrue);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('webdav-error'))).data,
        contains('HTTPS_WEBDAV_URL_REQUIRED'),
      );
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.ensureVisible(find.byKey(const ValueKey('webdav-password')));
      await tester.enterText(
        find.byKey(const ValueKey('webdav-password')),
        'new-secret',
      );
      await tester.pump(_autoSaveDelay);
      await tester.pumpAndSettle();
      expect(state.configuration.allowInsecureHttp, true);
      expect(state.configuration.username, 'bob');
      expect(
        state.configuration.endpointUrl,
        startsWith('http://new.example/'),
      );
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(state.canSync, false);
      expect(state.configuration.allowInsecureHttp, false);
    },
  );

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
      await File('${dir.path}/webdav-$name-after.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('系统凭据清除失败后仍可点击重试，无需重新输入密码', (tester) async {
    final dir = Directory.systemTemp.createTempSync('webdav-clear-ui-');
    final credentials = MemoryCredentials();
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
    await state.saveConfiguration(
      endpointUrl: 'https://cloud.example/dav/',
      username: 'alice',
      password: 'secret',
    );
    tester.view.physicalSize = const Size(1000, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: WebDavSettingsPage(state)));
    credentials.fail = true;
    await tester.tap(find.byKey(const ValueKey('webdav-clear')));
    await tester.pumpAndSettle();
    expect(credentials.values, isNotEmpty);
    expect(find.textContaining('清除未完成'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(find.byKey(const ValueKey('webdav-clear')))
          .onPressed,
      isNotNull,
    );
    credentials.fail = false;
    await tester.tap(find.byKey(const ValueKey('webdav-clear')));
    await tester.pumpAndSettle();
    expect(credentials.values, isEmpty);
    expect(state.canSync, isFalse);
    expect(find.textContaining('凭据已清除'), findsOneWidget);
  });

  testWidgets('独立 WebDAV 页面四类范围、密码不回显、默认关闭、草稿与暗亮截图', (tester) async {
    final dir = Directory.systemTemp.createTempSync('webdav-ui-');
    final state = WebDavSyncState(
      settingsPath: '${dir.path}/settings.json',
      journalFile: File('${dir.path}/webdav/journal'),
      database: () => null,
      credentialStore: MemoryCredentials(),
    );
    addTearDown(() {
      state.dispose();
      dir.deleteSync(recursive: true);
    });
    await state.load();
    tester.view.physicalSize = const Size(1000, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dark = buildAppTheme(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        theme: dark.copyWith(
          textTheme: dark.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
        ),
        builder: (_, child) => RepaintBoundary(key: _captureKey, child: child!),
        home: WebDavSettingsPage(state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('默认关闭'), findsWidgets);
    expect(find.text('保存配置'), findsNothing);
    expect(find.textContaining('保存后才能'), findsNothing);
    expect(find.textContaining('勾选后保存'), findsNothing);
    expect(find.textContaining('密码、登录态不参与同步'), findsOneWidget);
    for (final name in [
      'history',
      'favorites',
      'subscriptions',
      'preferences',
    ]) {
      expect(find.byKey(ValueKey('webdav-scope-$name')), findsOneWidget);
    }
    expect(find.textContaining('不上传播放地址，单集ID不可逆摘要'), findsOneWidget);
    expect(find.textContaining('15 分钟'), findsOneWidget);
    if (Platform.isLinux) {
      expect(find.textContaining('点击立即同步解锁后恢复自动'), findsOneWidget);
    }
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
      '  app-secret  ',
    );
    await tester.pump(_autoSaveDelay);
    await tester.pumpAndSettle();
    expect(state.credentialsConfigured, isTrue);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('webdav-password')))
          .controller!
          .text,
      isEmpty,
    );
    await tester.drag(find.byType(ListView), const Offset(0, 1500));
    await tester.pumpAndSettle();
    await capture(tester, 'dark');

    final light = buildAppTheme(Brightness.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: light.copyWith(
          textTheme: light.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
        ),
        builder: (_, child) => RepaintBoundary(key: _captureKey, child: child!),
        home: WebDavSettingsPage(state),
      ),
    );
    await tester.pumpAndSettle();
    await capture(tester, 'light');

    await tester.enterText(
      find.byKey(const ValueKey('webdav-endpoint')),
      'https://unsaved.example/dav/',
    );
    await state.syncNow();
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('webdav-sync-now')));
    await tester.pumpAndSettle();
    expect(state.lastError, contains('CONFIGURATION_EDIT_PENDING'));
    await capture(tester, 'diagnostic');
    await tester.pump(_autoSaveDelay);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('webdav-endpoint')))
          .controller!
          .text,
      'https://unsaved.example/dav/',
    );
  });

  testWidgets('四项范围即时保存，全空禁同步，失败保留草稿，保存时可继续编辑', (tester) async {
    final dir = Directory.systemTemp.createTempSync('webdav-scope-ui-');
    final credentials = MemoryCredentials();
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
    await state.saveConfiguration(
      endpointUrl: 'https://cloud.example/dav/',
      username: 'alice',
      password: 'secret',
    );
    tester.view.physicalSize = const Size(1000, 980);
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
    CheckboxListTile option(String name) => tester.widget<CheckboxListTile>(
      find.byKey(ValueKey('webdav-scope-$name')),
    );
    Future<void> tap(String name) async {
      await tester.ensureVisible(find.byKey(ValueKey(name)));
      await tester.tap(find.byKey(ValueKey(name)));
      await tester.pumpAndSettle();
    }

    expect(option('history').value, isTrue);
    expect(option('favorites').value, isTrue);
    expect(option('subscriptions').value, isFalse);
    expect(option('preferences').value, isFalse);
    for (final name in [
      'history',
      'favorites',
      'subscriptions',
      'preferences',
    ]) {
      await tap('webdav-scope-$name');
    }
    expect(state.configuration.selection.history, isFalse);
    expect(state.configuration.selection.preferences, isTrue);
    expect(
      tester
          .widget<ButtonStyleButton>(find.byKey(const ValueKey('webdav-sync-now')))
          .onPressed,
      isNotNull,
    );
    expect(state.configuration.selection.history, isFalse);
    expect(state.configuration.selection.favorites, isFalse);
    expect(state.configuration.selection.subscriptions, isTrue);
    expect(state.configuration.selection.preferences, isTrue);
    await state.load(force: true);
    await tester.pumpAndSettle();
    expect(option('subscriptions').value, isTrue);
    expect(option('preferences').value, isTrue);
    await tap('webdav-scope-subscriptions');
    await tap('webdav-scope-preferences');
    expect(find.textContaining('至少选择一项'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const ValueKey('webdav-auto')))
          .onChanged,
      isNull,
    );
    expect(find.byKey(const ValueKey('webdav-save')), findsNothing);
    expect(state.hasSelectedData, isFalse);
    expect(
      tester
          .widget<ButtonStyleButton>(find.byKey(const ValueKey('webdav-sync-now')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.byKey(const ValueKey('webdav-clear')))
          .onPressed,
      isNotNull,
    );
    await tester.drag(find.byType(ListView), const Offset(0, 1500));
    await tester.pumpAndSettle();
    await capture(tester, 'all-off');

    final block = Directory('${state.settingsPath}.webdav.tmp')..createSync();
    await tap('webdav-scope-preferences');
    expect(state.hasSelectedData, isFalse);
    expect(option('preferences').value, isTrue);
    expect(find.textContaining('设置保存失败'), findsOneWidget);
    expect(state.configurationEditing, isTrue);
    expect(
      tester
          .widget<ButtonStyleButton>(find.byKey(const ValueKey('webdav-sync-now')))
          .onPressed,
      isNotNull,
    );
    block.deleteSync();
    await tester.ensureVisible(find.byKey(const ValueKey('webdav-password')));
    await tester.enterText(
      find.byKey(const ValueKey('webdav-password')),
      'new-secret',
    );
    credentials.writeGate = Completer<void>();
    await tester.pump(_autoSaveDelay);
    await tester.pump();
    expect(state.busy, isTrue);
    for (final name in [
      'history',
      'favorites',
      'subscriptions',
      'preferences',
    ]) {
      expect(option(name).onChanged, isNotNull);
    }
    await tester.ensureVisible(find.byKey(const ValueKey('webdav-scope-history')));
    await tester.tap(find.byKey(const ValueKey('webdav-scope-history')));
    await tester.pump();
    expect(option('history').value, isTrue);
    expect(state.configurationEditing, isTrue);
    credentials.writeGate!.complete();
    await tester.pumpAndSettle();
    expect(state.configuration.selection.preferences, isTrue);
    expect(state.configuration.selection.history, isTrue);
    expect(state.configurationEditing, isFalse);

    tester.view.physicalSize = const Size(390, 720);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('同步范围'));
    await tester.pumpAndSettle();
    await capture(tester, 'small');
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byKey(const ValueKey('webdav-auto')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
