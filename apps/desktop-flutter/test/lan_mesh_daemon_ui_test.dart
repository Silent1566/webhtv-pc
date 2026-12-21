import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/lan_mesh_daemon.dart';
import 'package:webhtv_pc/state/lan_mesh_sync.dart';
import 'package:webhtv_pc/ui/lan_mesh_section.dart';
import 'package:webhtv_pc/ui/qr_code_view.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'support/test_fonts.dart';

const _capture = ValueKey('lan-mesh-persistent-controls-capture');
Future<void> _captureAfter(WidgetTester tester, String name) async {
  final directory = Platform.environment['LAN_MESH_UI_EVIDENCE_DIR'];
  if (directory == null || directory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_capture));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$directory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

final class _MemoryBackend implements MeshCredentialBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

final class _State extends ChangeNotifier implements AppState {
  @override
  bool get incognito => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() async {
    for (final family in ['Microsoft YaHei UI', 'Roboto']) {
      await loadFixtureFonts(cjkFamily: family);
    }
  });
  late Directory root;
  late _State appState;
  late LanMeshDaemon daemon;
  late LanMeshSync sync;
  late _MemoryBackend backend;
  Completer<void>? servicesStarted;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lan-mesh-ui-');
    appState = _State();
    backend = _MemoryBackend();
    daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'test-desktop',
      credentials: LanMeshCredentialStore(backend: backend),
      startServices: (config, code) async {
        servicesStarted?.complete();
        servicesStarted = null;
      },
    );
    sync = LanMeshSync.forTesting(appState, suppliedDaemon: daemon);
    final testSecret = Uint8List.fromList(List.generate(32, (i) => i + 1));
    await daemon.joinGroup(base64Url.encode(testSecret).replaceAll('=', ''), 'Test group');
  });

  tearDown(() async {
    sync.dispose();
    await daemon.disposeAsync();
    appState.dispose();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  testWidgets('native panel manages persistent group and hides invite until requested', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(key: _capture, child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(Brightness.light),
      home: Scaffold(body: SingleChildScrollView(child: LanMeshSection(
        state: appState,
        mesh: sync,
        synchronize: ({required host, required port, required secret, required modules, required isCurrent}) async =>
            const MeshResult(received: 0, skipped: 0, offered: 0, fetched: false),
        cancel: () {},
      ))),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Test group'), findsOneWidget);
    expect(find.byKey(const ValueKey('lan-mesh-invite-qr')), findsNothing);

    await tester.runAsync(() async {
      final started = Completer<void>();
      servicesStarted = started;
      await tester.tap(find.byKey(const ValueKey('lan-mesh-enable')));
      await started.future;
    });
    await tester.pumpAndSettle();
    expect(daemon.enabled, isTrue);
    await tester.runAsync(() async {
      final started = Completer<void>();
      servicesStarted = started;
      await tester.tap(find.byKey(const ValueKey('lan-mesh-management-enable')));
      await started.future;
    });
    await tester.pumpAndSettle();
    expect(daemon.managementEnabled, isTrue);
    expect(find.textContaining(daemon.managementCode!), findsOneWidget);

    daemon.setManagementUrl('http://192.168.1.22:9090/manage.html');
    await tester.pumpAndSettle();
    final manageQr = tester.widget<QrCodeView>(find.byKey(const ValueKey('lan-mesh-manage-qr')));
    expect(manageQr.data, 'http://192.168.1.22:9090/manage.html');
    expect(manageQr.data, isNot(contains(daemon.managementCode!)));
    await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-manage-qr')));
    await tester.pumpAndSettle();
    await _captureAfter(tester, 'persistent-management-url-qr-after');

    await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-show-invite')));
    await tester.tap(find.byKey(const ValueKey('lan-mesh-show-invite')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan-mesh-invite-qr')), findsOneWidget);
    final inviteQr = tester.widget<QrCodeView>(find.byKey(const ValueKey('lan-mesh-invite-qr')));
    final inviteUri = Uri.parse(inviteQr.data);
    expect(inviteUri.scheme, 'webhtv-mesh');
    expect(inviteUri.host, 'join');
    expect(inviteUri.queryParameters['v'], '1');
    expect(inviteUri.queryParameters['g'], hasLength(43));
    expect(inviteUri.queryParameters['n'], 'Test group');
    await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-invite-qr')));
    await tester.pumpAndSettle();
    await _captureAfter(tester, 'one-shot-secret-invite-qr-after');
    await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-hide-invite')));
    await tester.tap(find.byKey(const ValueKey('lan-mesh-hide-invite')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan-mesh-invite-qr')), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  });

  testWidgets('route cover clears one-time invite QR immediately', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(RepaintBoundary(key: _capture, child: MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.dark),
      home: Scaffold(body: SingleChildScrollView(child: LanMeshSection(
        state: appState,
        mesh: sync,
        synchronize: ({required host, required port, required secret, required modules, required isCurrent}) async =>
            const MeshResult(received: 0, skipped: 0, offered: 0, fetched: false),
        cancel: () {},
      ))),
    )));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('lan-mesh-show-invite')));
    await tester.tap(find.byKey(const ValueKey('lan-mesh-show-invite')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan-mesh-invite-qr')), findsOneWidget);
    unawaited(navigatorKey.currentState!.push<void>(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Cover')))));
    await tester.pumpAndSettle();
    expect(find.text('Cover'), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan-mesh-invite-qr')), findsNothing);
  });
}
