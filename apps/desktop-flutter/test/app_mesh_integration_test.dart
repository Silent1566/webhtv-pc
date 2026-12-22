import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/state/app_state.dart';

import 'support/detail_test_seams.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('bootstrap owns one disabled mesh; private mode blocks startup without enabling legacy sync', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('webhtv-mesh-app-');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${dir.path}/config',
          'data': '${dir.path}/data',
          'cache': '${dir.path}/cache',
          'state': '${dir.path}/state',
        },
      ),
      log: MemoryOnlyLogService(),
      httpClient: MockClient((_) async => http.Response('{}', 404)),
    );
    addTearDown(state.dispose);
    await bootstrapWithoutExternalMeta(state);
    final mesh = state.lanMesh;
    final daemon = mesh.daemon!;
    expect(daemon.deviceId, state.syncState.deviceUuid);
    expect(daemon.enabled, isFalse);
    expect(daemon.running, isFalse);
    expect(state.syncState.serverEnabled, isFalse);
    expect(daemon.startServices, isNotNull);
    expect(daemon.stopServices, isNotNull);
    // Enable only while private; the actual service callbacks must never open a socket.
    expect(daemon.incognito, isFalse);
    await daemon.createGroup('fixture');
    expect(state.lanMesh, same(mesh));
    expect(state.syncState.serverEnabled, isFalse);
    expect(await state.rememberMeshSearchKeywords([' a ', 'a', 'b']), isTrue);
    expect(state.recentSearchKeywords, ['a', 'b']);
    final persisted = UiPreferencesStore(path: state.paths.settingsPath);
    await persisted.load();
    expect(persisted.searchKeywords, state.recentSearchKeywords);
    expect(await state.setIncognito(true), isTrue);
    expect(daemon.running, isFalse);
    expect(daemon.incognito, isTrue);
    await daemon.save(
      enabled: true,
      managementEnabled: false,
      modules: {MeshModule.history},
    );
    expect(daemon.running, isFalse);
    expect(await state.rememberMeshSearchKeywords(['ignored']), isFalse);
    expect(state.recentSearchKeywords, ['a', 'b']);
    await daemon.leaveGroup();
    expect(await state.setIncognito(false), isTrue);
    expect(daemon.incognito, isFalse);
    expect(state.syncState.serverEnabled, isFalse);
    expect(daemon.running, isFalse);
  });
}
