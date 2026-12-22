import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/lan_mesh_section.dart';
import 'package:webhtv_pc/ui/theme.dart';

// No AppState constructor, disk, socket, device, or real user data is used.
class MeshUiTestState extends ChangeNotifier implements AppState {
  bool _private = false;
  @override
  bool get incognito => _private;
  void setPrivate(bool value) {
    _private = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

typedef MeshUiSynchronize = Future<MeshResult> Function({
  required String host,
  required int port,
  required Uint8List secret,
  required Set<MeshModule> modules,
  required bool Function() isCurrent,
});

const meshUiTestKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const meshUiResult = MeshResult(
  received: 2,
  skipped: 1,
  offered: 3,
  fetched: true,
);
const _open = ValueKey('lan-mesh-open');
const _address = ValueKey('lan-mesh-address');
const _key = ValueKey('lan-mesh-key');
const _history = ValueKey('lan-mesh-history');
const _keep = ValueKey('lan-mesh-keep');
const _sync = ValueKey('lan-mesh-sync');
const _cancel = ValueKey('lan-mesh-cancel');
const _close = ValueKey('lan-mesh-close');

Widget meshUiHarness({
  required MeshUiTestState state,
  required MeshUiSynchronize synchronize,
  required VoidCallback cancel,
  Widget? section,
  Brightness brightness = Brightness.dark,
  double textScale = 1,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildAppTheme(brightness),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: Scaffold(
    backgroundColor: buildAppTheme(brightness).colorScheme.surface,
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child:
          section ??
          LanMeshSection(
            state: state,
            synchronize: synchronize,
            cancel: cancel,
          ),
    ),
  ),
);

Future<void> openMeshUi(WidgetTester tester) async {
  await tester.tap(find.byKey(_open));
  await tester.pumpAndSettle();
}

Future<void> fillMeshUi(
  WidgetTester tester, {
  String address = '192.168.1.20:9978',
  String secret = meshUiTestKey,
}) async {
  await tester.ensureVisible(find.byKey(_address));
  await tester.enterText(find.byKey(_address), address);
  await tester.ensureVisible(find.byKey(_key));
  await tester.enterText(find.byKey(_key), secret);
  await tester.ensureVisible(find.byKey(_history));
  await tester.tap(find.byKey(_history));
  await tester.pump();
}

Future<void> tapMeshUi(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.tap(find.byKey(key));
  await tester.pump();
}

void main() {
  late MeshUiTestState state;
  setUp(() => state = MeshUiTestState());
  tearDown(() => state.dispose());

  testWidgets(
    'more module picker stays inline and does not revoke the mesh route',
    (tester) async {
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize: ({
            required host,
            required port,
            required secret,
            required modules,
            required isCurrent,
          }) async => meshUiResult,
          cancel: () {},
        ),
      );
      await openMeshUi(tester);
      await tapMeshUi(tester, const ValueKey('lan-mesh-more-modules'));
      expect(find.byKey(const ValueKey('lan-mesh-module-config')), findsOneWidget);
      expect(find.byKey(_close), findsOneWidget);
      await tapMeshUi(tester, const ValueKey('lan-mesh-more-modules'));
      expect(find.byKey(const ValueKey('lan-mesh-module-config')), findsNothing);
      expect(find.byKey(_close), findsOneWidget);
    },
  );

  testWidgets(
    'entry never sends automatically, selections are opt-in and key is obscured',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) async {
                calls++;
                return meshUiResult;
              },
          cancel: () {},
        ),
      );
      expect(find.byKey(const ValueKey('lan-mesh-dialog')), findsNothing);
      expect(calls, 0);
      await openMeshUi(tester);
      expect(calls, 0);
      expect(
        tester.widget<CheckboxListTile>(find.byKey(_history)).value,
        isFalse,
      );
      expect(tester.widget<CheckboxListTile>(find.byKey(_keep)).value, isFalse);
      expect(tester.widget<FilledButton>(find.byKey(_sync)).onPressed, isNull);
      final input = tester.widget<TextField>(find.byKey(_key));
      expect(input.obscureText, isTrue);
      expect(input.autocorrect, isFalse);
      expect(input.enableSuggestions, isFalse);
      expect(find.textContaining('旧收藏可能'), findsOneWidget);
    },
  );

  testWidgets(
    'only private literal IP and valid port with canonical invite can send',
    (tester) async {
      final sent = <String>[];
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) async {
                sent.add('$host:$port');
                return meshUiResult;
              },
          cancel: () {},
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      for (final endpoint in [
        'https://192.168.1.20:9978',
        'example.invalid:9978',
        '127.0.0.1:9978',
        '8.8.8.8:9978',
        '169.254.169.254:80',
        '192.168.1.20:0',
        '192.168.1.20:65536',
        '192.168.1.20:9978/path',
        '[::1]:9978',
        '[::ffff:192.168.1.20]:9978',
      ]) {
        await tester.ensureVisible(find.byKey(_address));
        await tester.enterText(find.byKey(_address), endpoint);
        await tapMeshUi(tester, _sync);
        expect(
          sent,
          isEmpty,
          reason: 'invalid endpoint must never reach the transport',
        );
      }
      await tester.enterText(find.byKey(_address), '192.168.1.20:9978');
      for (final secret in [
        'short',
        '${meshUiTestKey.substring(0, 42)}B',
        'webhtv-mesh://join?v=1&g=$meshUiTestKey&n=fixture',
      ]) {
        await tester.ensureVisible(find.byKey(_key));
        await tester.enterText(find.byKey(_key), secret);
        await tapMeshUi(tester, _sync);
        expect(
          sent,
          isEmpty,
          reason: 'malformed key must never reach the transport',
        );
      }
      await tester.enterText(find.byKey(_key), meshUiTestKey);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(sent, ['192.168.1.20:9978']);
    },
  );

  testWidgets(
    'only selected module and decoded key are sent once; fetched is not applied',
    (tester) async {
      final response = Completer<MeshResult>();
      var calls = 0;
      bool Function()? current;
      Uint8List? sentSecret;
      Set<MeshModule>? chosen;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) {
                calls++;
                current = isCurrent;
                sentSecret = Uint8List.fromList(secret);
                chosen = modules;
                expect(host, '192.168.1.20');
                expect(port, 9978);
                expect(isCurrent(), isTrue);
                return response.future;
              },
          cancel: () {},
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      await tapMeshUi(tester, _sync);
      expect(calls, 1);
      expect(chosen, {MeshModule.history});
      expect(sentSecret, Uint8List(32));
      expect(current!(), isTrue);
      expect(
        tester.widget<TextField>(find.byKey(_key)).controller!.text,
        isEmpty,
      );
      expect(
        tester.widget<CheckboxListTile>(find.byKey(_keep)).onChanged,
        isNull,
      );
      response.complete(meshUiResult);
      await tester.pumpAndSettle();
      expect(current!(), isFalse);
      expect(find.textContaining('对端已读取索引，不代表已导入'), findsOneWidget);
      expect(find.textContaining('本机接收：2'), findsOneWidget);
      expect(find.textContaining('对端同步成功'), findsNothing);
    },
  );

  testWidgets(
    'VOD keep is independent from history and private IPv6 literals are accepted',
    (tester) async {
      Set<MeshModule>? chosen;
      String? sentHost;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) async {
                chosen = modules;
                sentHost = host;
                return meshUiResult;
              },
          cancel: () {},
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester, address: '[fd12::20]:9978');
      await tapMeshUi(tester, _history);
      await tapMeshUi(tester, _keep);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(chosen, {MeshModule.keep});
      expect(sentHost, 'fd12::20');
    },
  );

  testWidgets(
    'cancel invalidates the operation before callback and drops late results',
    (tester) async {
      final response = Completer<MeshResult>();
      var cancels = 0;
      bool Function()? current;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) {
                current = isCurrent;
                return response.future;
              },
          cancel: () {
            cancels++;
            expect(current!(), isFalse);
          },
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      await tapMeshUi(tester, _cancel);
      expect(cancels, 1);
      expect(current!(), isFalse);
      response.complete(meshUiResult);
      await tester.pumpAndSettle();
      expect(find.textContaining('对端已读取索引'), findsNothing);
      expect(find.textContaining('已停止本次同步'), findsOneWidget);
      await tapMeshUi(tester, _close);
      await tester.pumpAndSettle();
      expect(cancels, 1);
      await openMeshUi(tester);
      expect(
        tester.widget<TextField>(find.byKey(_key)).controller!.text,
        isEmpty,
      );
      expect(
        tester.widget<CheckboxListTile>(find.byKey(_history)).value,
        isFalse,
      );
    },
  );

  for (final dismiss in ['close', 'escape', 'barrier', 'leave']) {
    testWidgets(
      '$dismiss while busy revokes immediately and late failures stay private',
      (tester) async {
        final response = Completer<MeshResult>();
        var cancels = 0;
        bool Function()? current;
        final visible = ValueNotifier(true);
        addTearDown(visible.dispose);
        await tester.pumpWidget(
          meshUiHarness(
            state: state,
            synchronize: ({
              required host,
              required port,
              required secret,
              required modules,
              required isCurrent,
            }) async => meshUiResult,
            cancel: () {},
            section: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, show, _) => show
                  ? LanMeshSection(
                      state: state,
                      synchronize:
                          ({
                            required host,
                            required port,
                            required secret,
                            required modules,
                            required isCurrent,
                          }) {
                            current = isCurrent;
                            return response.future;
                          },
                      cancel: () {
                        cancels++;
                        expect(current!(), isFalse);
                      },
                    )
                  : const Text('已离开设置'),
            ),
          ),
        );
        await openMeshUi(tester);
        await fillMeshUi(tester);
        await tapMeshUi(tester, _sync);
        switch (dismiss) {
          case 'close':
            await tapMeshUi(tester, _close);
          case 'escape':
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          case 'barrier':
            await tester.tapAt(const Offset(5, 5));
          case 'leave':
            visible.value = false;
            await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(cancels, 1);
        expect(current!(), isFalse);
        expect(find.byKey(const ValueKey('lan-mesh-dialog')), findsNothing);
        response.completeError(StateError('private-payload $meshUiTestKey'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('private-payload'), findsNothing);
      },
    );
  }

  testWidgets(
    'incognito blocks entry and turning it on revokes an in-flight operation',
    (tester) async {
      state.setPrivate(true);
      final response = Completer<MeshResult>();
      var calls = 0;
      var cancels = 0;
      bool Function()? current;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) {
                calls++;
                current = isCurrent;
                return response.future;
              },
          cancel: () {
            cancels++;
          },
        ),
      );
      expect(
        tester.widget<OutlinedButton>(find.byKey(_open)).onPressed,
        isNull,
      );
      expect(calls, 0);
      state.setPrivate(false);
      await tester.pumpAndSettle();
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      state.setPrivate(true);
      await tester.pump();
      expect(current!(), isFalse);
      expect(cancels, 1);
      expect(tester.widget<FilledButton>(find.byKey(_sync)).onPressed, isNull);
      response.complete(meshUiResult);
      await tester.pumpAndSettle();
      expect(find.textContaining('对端已读取索引'), findsNothing);
    },
  );

  testWidgets(
    'internal exception is not rendered and retry requires a new secret',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) async {
                calls++;
                throw StateError(
                  'secret:$meshUiTestKey https://private.invalid/?token=fixture',
                );
              },
          cancel: () {},
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byKey(const ValueKey('lan-mesh-error')), findsOneWidget);
      expect(find.textContaining(meshUiTestKey), findsNothing);
      expect(find.textContaining('private.invalid'), findsNothing);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.ensureVisible(find.byKey(_key));
      await tester.enterText(find.byKey(_key), meshUiTestKey);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'stopping permits a new run before the revoked future completes',
    (tester) async {
      final first = Completer<MeshResult>();
      final second = Completer<MeshResult>();
      final tokens = <bool Function()>[];
      var cancels = 0;
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) {
                tokens.add(isCurrent);
                return tokens.length == 1 ? first.future : second.future;
              },
          cancel: () {
            cancels++;
          },
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      await tapMeshUi(tester, _cancel);
      expect(tokens.single(), isFalse);
      expect(cancels, 1);
      await tester.enterText(find.byKey(_key), meshUiTestKey);
      await tapMeshUi(tester, _sync);
      expect(tokens.length, 2);
      expect(tokens.last(), isTrue);
      first.complete(meshUiResult);
      await tester.pump();
      expect(find.textContaining('对端已读取索引'), findsNothing);
      expect(tokens.last(), isTrue);
      second.complete(meshUiResult);
      await tester.pumpAndSettle();
      expect(find.textContaining('对端已读取索引'), findsOneWidget);
      expect(cancels, 1);
    },
  );

  testWidgets('returning from incognito cannot leave the panel busy forever', (
    tester,
  ) async {
    final first = Completer<MeshResult>();
    var calls = 0;
    await tester.pumpWidget(
      meshUiHarness(
        state: state,
        synchronize:
            ({
              required host,
              required port,
              required secret,
              required modules,
              required isCurrent,
            }) {
              calls++;
              return calls == 1 ? first.future : Future.value(meshUiResult);
            },
        cancel: () {},
      ),
    );
    await openMeshUi(tester);
    await fillMeshUi(tester);
    await tapMeshUi(tester, _sync);
    state.setPrivate(true);
    await tester.pump();
    state.setPrivate(false);
    await tester.pump();
    await tester.enterText(find.byKey(_key), meshUiTestKey);
    await tapMeshUi(tester, _sync);
    await tester.pumpAndSettle();
    expect(calls, 2);
    first.complete(meshUiResult);
    await tester.pumpAndSettle();
    expect(find.textContaining('对端已读取索引'), findsOneWidget);
  });

  testWidgets('leaving removes only the mesh route, never a newer overlay', (
    tester,
  ) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (_, show, _) => show
                ? LanMeshSection(
                    state: state,
                    synchronize: ({
                      required host,
                      required port,
                      required secret,
                      required modules,
                      required isCurrent,
                    }) async => meshUiResult,
                    cancel: () {},
                  )
                : const Text('设置已离开'),
          ),
        ),
      ),
    );
    await openMeshUi(tester);
    final overlay = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('保留此新页面')),
    );
    unawaited(navigator.currentState!.push(overlay));
    await tester.pumpAndSettle();
    visible.value = false;
    await tester.pumpAndSettle();
    expect(overlay.isCurrent, isTrue);
    expect(find.text('保留此新页面'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan-mesh-dialog')), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'pushing another page while settings stays mounted revokes the sync',
    (tester) async {
      final response = Completer<MeshResult>();
      final navigator = GlobalKey<NavigatorState>();
      bool Function()? current;
      var cancels = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(
            body: SingleChildScrollView(
              child: LanMeshSection(
                state: state,
                synchronize:
                    ({
                      required host,
                      required port,
                      required secret,
                      required modules,
                      required isCurrent,
                    }) {
                      current = isCurrent;
                      return response.future;
                    },
                cancel: () {
                  cancels++;
                  expect(current!(), isFalse);
                },
              ),
            ),
          ),
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      final nextPage = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('新页面')),
      );
      unawaited(navigator.currentState!.push(nextPage));
      expect(current!(), isFalse);
      await tester.pumpAndSettle();
      expect(cancels, 1);
      expect(nextPage.isCurrent, isTrue);
      response.complete(meshUiResult);
      await tester.pumpAndSettle();
      expect(find.textContaining('对端已读取索引'), findsNothing);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('lan-mesh-dialog')), findsNothing);
      expect(find.byKey(_open), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'successful run can start another without turning index fetch into peer apply',
    (tester) async {
      var calls = 0;
      final tokens = <bool Function()>[];
      await tester.pumpWidget(
        meshUiHarness(
          state: state,
          synchronize:
              ({
                required host,
                required port,
                required secret,
                required modules,
                required isCurrent,
              }) async {
                calls++;
                tokens.add(isCurrent);
                return calls == 1
                    ? meshUiResult
                    : const MeshResult(
                        received: 0,
                        skipped: 0,
                        offered: 1,
                        fetched: false,
                      );
              },
          cancel: () {},
        ),
      );
      await openMeshUi(tester);
      await fillMeshUi(tester);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(tokens.single(), isFalse);
      await tester.ensureVisible(find.byKey(_key));
      await tester.enterText(find.byKey(_key), meshUiTestKey);
      await tapMeshUi(tester, _sync);
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(tokens.last(), isFalse);
      expect(find.textContaining('对端未确认读取索引'), findsOneWidget);
      expect(find.textContaining('对端已读取索引'), findsNothing);
    },
  );
}
