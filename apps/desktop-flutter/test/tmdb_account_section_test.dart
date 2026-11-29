import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/external_url.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/config_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_account_section.dart';

import 'settings_immediate_forms_test.dart' show isolatedState, settleWrites;

const _appToken = 'fake-application-read-token';
const _requestToken = 'fake-request-token';
const _userToken = 'fake-user-access-token';
const _configured = TmdbConfig(accessToken: _appToken);
final _now = DateTime.utc(2026, 11, 28, 12);

ValueKey<String> _key(String action) => ValueKey('tmdb-account-$action');

http.Response _json(Map<String, Object?> body, [int status = 200]) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

http.Response _authorized(http.Request request) {
  if (request.url.path == '/4/auth/request_token') {
    return _json({
      'success': true,
      'request_token': _requestToken,
      'expires_at': '2026-11-28T12:15:00Z',
    });
  }
  if (request.method == 'DELETE') return _json({'success': true});
  return _json({
    'success': true,
    'account_id': 'account-42',
    'access_token': _userToken,
  });
}

class _Harness {
  _Harness({
    TmdbConfig config = _configured,
    Future<http.Response> Function(http.Request)? respond,
  }) : settings = ValueNotifier(config) {
    client = MockClient((request) async {
      requests.add(request);
      return respond == null ? _authorized(request) : await respond(request);
    });
    account = TmdbAccountService(
      config: () => settings.value,
      clock: () => _now,
      client: client,
    );
    addTearDown(() {
      account.dispose();
      settings.dispose();
      client.close();
    });
  }

  final ValueNotifier<TmdbConfig> settings;
  late final MockClient client;
  late final TmdbAccountService account;
  final requests = <http.Request>[];
  final opened = <String>[];
  Future<ExternalUrlOpenResult> Function(String)? browser;

  Future<ExternalUrlOpenResult> open(String url) async {
    opened.add(url);
    return browser == null
        ? const ExternalUrlOpenResult.success()
        : await browser!(url);
  }
}

Future<void> _mount(
  WidgetTester tester,
  _Harness harness, {
  Brightness brightness = Brightness.dark,
  double width = 560,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: TmdbAccountSection(
              account: harness.account,
              credentialChanges: harness.settings,
              openExternalUrl: harness.open,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String action) async {
  final target = find.byKey(_key(action));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
}

ButtonStyleButton _button(WidgetTester tester, String action) =>
    tester.widget<ButtonStyleButton>(find.byKey(_key(action)));

void _expectNoSecrets(WidgetTester tester) {
  final visible = [
    ...tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? ''),
    ...tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((text) => text.data ?? ''),
  ].join(' ');
  for (final secret in [
    _appToken,
    _requestToken,
    _userToken,
    'private-response',
  ]) {
    expect(visible, isNot(contains(secret)));
  }
  expect(visible, isNot(contains('www.themoviedb.org/auth/access')));
}

class _DelayedSettingsState extends AppState {
  _DelayedSettingsState(
    AppPaths paths,
    LogService log,
    TmdbAccountService account,
  ) : super(
        paths: paths,
        log: log,
        tmdbAccount: account,
        warmAutoRoutes: false,
        externalPlayerDetector: () => const [],
      );

  final gate = Completer<void>();
  int saves = 0;

  @override
  Future<bool> saveTmdbConfig(TmdbConfig config) async {
    saves++;
    await gate.future;
    return super.saveTmdbConfig(config);
  }
}

void main() {
  testWidgets(
    'key-only credentials explain trends and disable account connection',
    (tester) async {
      final harness = _Harness(config: const TmdbConfig(apiKey: 'fake-key'));
      await _mount(tester, harness);
      expect(find.textContaining('Read Access Token'), findsWidgets);
      expect(find.textContaining('API Key'), findsWidgets);
      expect(find.textContaining('本周趋势'), findsWidgets);
      expect(_button(tester, 'connect').onPressed, isNull);
      await _tap(tester, 'connect');
      expect(harness.requests, isEmpty);
      expect(harness.opened, isEmpty);
    },
  );

  testWidgets(
    'saved app settings rebuild connection readiness without an account notification',
    (tester) async {
      final harness = _Harness(config: const TmdbConfig());
      await _mount(tester, harness);
      expect(_button(tester, 'connect').onPressed, isNull);
      harness.settings.value = _configured;
      await tester.pump();
      expect(_button(tester, 'connect').onPressed, isNotNull);
      harness.settings.value = _configured.copyWith(enabled: false);
      await tester.pump();
      expect(_button(tester, 'connect').onPressed, isNull);
      expect(find.textContaining('启用 TMDB'), findsWidgets);
      expect(harness.requests, isEmpty);
    },
  );

  testWidgets(
    'Connect opens the official URL and pending actions complete then disconnect',
    (tester) async {
      final harness = _Harness();
      await _mount(tester, harness);
      await _tap(tester, 'connect');
      expect(harness.account.hasPendingAuthorization, isTrue);
      expect(harness.opened, [
        'https://www.themoviedb.org/auth/access?request_token=fake-request-token',
      ]);
      expect(find.byKey(_key('complete')), findsOneWidget);
      expect(find.byKey(_key('cancel')), findsOneWidget);
      _expectNoSecrets(tester);
      await _tap(tester, 'reopen');
      expect(harness.opened.length, 2);
      expect(harness.requests.length, 1);
      await _tap(tester, 'complete');
      expect(harness.account.isConnected, isTrue);
      expect(find.textContaining('已连接'), findsWidgets);
      expect(find.textContaining('account-42'), findsOneWidget);
      expect(find.byKey(_key('complete')), findsNothing);
      _expectNoSecrets(tester);
      await _tap(tester, 'disconnect');
      expect(harness.account.isConnected, isFalse);
      expect(find.byKey(_key('connect')), findsOneWidget);
      expect(harness.requests.last.method, 'DELETE');
    },
  );

  testWidgets(
    'Cancel abandons pending browser approval without exchanging credentials',
    (tester) async {
      final harness = _Harness();
      await _mount(tester, harness);
      await _tap(tester, 'connect');
      await _tap(tester, 'cancel');
      expect(harness.account.hasPendingAuthorization, isFalse);
      expect(harness.account.isConnected, isFalse);
      expect(harness.requests.length, 1);
      expect(find.byKey(_key('connect')), findsOneWidget);
    },
  );

  testWidgets(
    'request-token work disables duplicates but remains cancellable before pending exists',
    (tester) async {
      final response = Completer<http.Response>();
      final harness = _Harness(respond: (_) => response.future);
      await _mount(tester, harness);
      await _tap(tester, 'connect');
      expect(harness.account.busy, isTrue);
      expect(_button(tester, 'connect').onPressed, isNull);
      expect(_button(tester, 'cancel').onPressed, isNotNull);
      await _tap(tester, 'connect');
      expect(harness.requests.length, 1);
      await _tap(tester, 'cancel');
      expect(harness.account.busy, isFalse);
      response.complete(_authorized(harness.requests.single));
      await tester.pump();
      expect(harness.account.hasPendingAuthorization, isFalse);
      expect(harness.opened, isEmpty);
      expect(_button(tester, 'connect').onPressed, isNotNull);
    },
  );

  testWidgets(
    'exchange work disables duplicate actions and cancellation rejects late connection',
    (tester) async {
      final exchange = Completer<http.Response>();
      final harness = _Harness(
        respond: (request) async => request.url.path == '/4/auth/access_token'
            ? await exchange.future
            : _authorized(request),
      );
      await _mount(tester, harness);
      await _tap(tester, 'connect');
      await _tap(tester, 'complete');
      expect(harness.account.busy, isTrue);
      expect(_button(tester, 'complete').onPressed, isNull);
      expect(_button(tester, 'reopen').onPressed, isNull);
      expect(_button(tester, 'cancel').onPressed, isNotNull);
      await _tap(tester, 'complete');
      expect(harness.requests.length, 2);
      await _tap(tester, 'cancel');
      exchange.complete(_authorized(harness.requests.last));
      await tester.pump();
      expect(harness.account.isConnected, isFalse);
      expect(harness.account.hasPendingAuthorization, isFalse);
      expect(find.byKey(_key('connect')), findsOneWidget);
    },
  );

  testWidgets(
    'browser handoff disables actions but cancellation permits a new flow and ignores stale failure',
    (tester) async {
      final launch = Completer<ExternalUrlOpenResult>();
      final harness = _Harness();
      harness.browser = (_) => launch.future;
      await _mount(tester, harness);
      await _tap(tester, 'connect');
      expect(_button(tester, 'complete').onPressed, isNull);
      expect(_button(tester, 'reopen').onPressed, isNull);
      expect(_button(tester, 'cancel').onPressed, isNotNull);
      await _tap(tester, 'cancel');
      harness.browser = (_) async => const ExternalUrlOpenResult.success();
      await _tap(tester, 'connect');
      expect(harness.account.hasPendingAuthorization, isTrue);
      launch.complete(
        const ExternalUrlOpenResult.failure(
          'private-response fake-request-token',
        ),
      );
      await tester.pump();
      expect(harness.account.hasPendingAuthorization, isTrue);
      expect(find.byKey(_key('error')), findsNothing);
      await _tap(tester, 'complete');
      expect(harness.account.isConnected, isTrue);
    },
  );

  for (final throws in [false, true]) {
    testWidgets(
      'browser launch failure cancels flow and never exposes raw error throws=$throws',
      (tester) async {
        final harness = _Harness();
        harness.browser = (_) async {
          if (throws) throw StateError('private-response fake-request-token');
          return const ExternalUrlOpenResult.failure(
            'private-response fake-request-token',
          );
        };
        await _mount(tester, harness);
        await _tap(tester, 'connect');
        expect(harness.account.hasPendingAuthorization, isFalse);
        expect(harness.account.isConnected, isFalse);
        expect(find.textContaining('浏览器'), findsWidgets);
        expect(find.byKey(_key('error')), findsOneWidget);
        expect(_button(tester, 'connect').onPressed, isNotNull);
        _expectNoSecrets(tester);
      },
    );
  }

  testWidgets('network failure stays inline and generic with retry enabled', (
    tester,
  ) async {
    final harness = _Harness(
      respond: (_) async => throw http.ClientException(
        'private-response fake-application-read-token',
      ),
    );
    await _mount(tester, harness);
    await _tap(tester, 'connect');
    expect(harness.account.error, isNotNull);
    expect(find.byKey(_key('error')), findsOneWidget);
    expect(
      tester.widget<Semantics>(find.byKey(_key('error'))).properties.liveRegion,
      isTrue,
    );
    expect(harness.opened, isEmpty);
    expect(_button(tester, 'connect').onPressed, isNotNull);
    _expectNoSecrets(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
  });

  testWidgets(
    'unapproved exchange keeps pending controls and a safe retry error',
    (tester) async {
      final harness = _Harness(
        respond: (request) async => request.url.path == '/4/auth/access_token'
            ? _json({
                'success': false,
                'status_message': 'private-response fake-user-access-token',
              }, 401)
            : _authorized(request),
      );
      await _mount(tester, harness);
      await _tap(tester, 'connect');
      await _tap(tester, 'complete');
      expect(harness.account.isConnected, isFalse);
      expect(harness.account.hasPendingAuthorization, isTrue);
      expect(find.byKey(_key('error')), findsOneWidget);
      expect(_button(tester, 'complete').onPressed, isNotNull);
      expect(_button(tester, 'cancel').onPressed, isNotNull);
      _expectNoSecrets(tester);
    },
  );

  testWidgets(
    'account notifier updates a connected section without rebuilding the parent',
    (tester) async {
      final harness = _Harness();
      await _mount(tester, harness);
      await harness.account.beginAuthorization();
      await harness.account.completeAuthorization();
      await tester.pump();
      expect(find.byKey(_key('disconnect')), findsOneWidget);
      expect(find.textContaining('account-42'), findsOneWidget);
      await harness.account.disconnect();
      await tester.pump();
      expect(find.byKey(_key('connect')), findsOneWidget);
    },
  );

  testWidgets('Connect is reachable and activatable by keyboard', (
    tester,
  ) async {
    final harness = _Harness();
    await _mount(tester, harness);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(harness.account.hasPendingAuthorization, isTrue);
    expect(harness.opened.length, 1);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'pending controls wrap at narrow width with large text brightness=$brightness',
      (tester) async {
        final harness = _Harness();
        await harness.account.beginAuthorization();
        await _mount(
          tester,
          harness,
          brightness: brightness,
          width: 375,
          textScale: 2,
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(_key('complete')), findsOneWidget);
        await _tap(tester, 'cancel');
        expect(tester.takeException(), isNull);
        expect(harness.account.hasPendingAuthorization, isFalse);
      },
    );
  }

  testWidgets(
    'settings embeds the owned account and never connects from an unsaved token draft',
    (tester) async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return _authorized(request);
      });
      addTearDown(client.close);
      late _DelayedSettingsState state;
      final account = TmdbAccountService(
        config: () => state.tmdbConfig,
        clock: () => _now,
        client: client,
      );
      state = (await isolatedState(
        tester,
        create: (paths, log) {
          state = _DelayedSettingsState(paths, log, account);
          return state;
        },
      )) as _DelayedSettingsState;
      tester.view.physicalSize = const Size(560, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: TmdbSettingsPage(state: state),
        ),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('tmdb-access-token')),
        _appToken,
      );
      await tester.pump();
      await tester.scrollUntilVisible(
        find.byKey(_key('connect')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      final section = tester.widget<TmdbAccountSection>(
        find.byType(TmdbAccountSection),
      );
      expect(identical(section.account, state.tmdbAccount), isTrue);
      expect(state.tmdbUserConfig.accessToken, isEmpty);
      expect(_button(tester, 'connect').onPressed, isNull);
      await _tap(tester, 'connect');
      expect(requests, isEmpty);
      expect(state.saves, 1);
      state.gate.complete();
      await settleWrites(tester);
      expect(state.tmdbUserConfig.accessToken, _appToken);
      expect(_button(tester, 'connect').onPressed, isNotNull);
      expect(state.saves, 1);
    },
  );
}
