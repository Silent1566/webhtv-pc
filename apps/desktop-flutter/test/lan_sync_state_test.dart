import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/android_bridge.dart';
import 'package:webhtv_pc/core/android_sync.dart';
import 'package:webhtv_pc/services/android_bridge_service.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/lan_sync_transport.dart';
import 'package:webhtv_pc/services/sync_client.dart';
import 'package:webhtv_pc/state/sync_state.dart';

import 'support/lan_sync_fixture.dart';

class _Host implements SyncStateHost {
  @override
  String? syncConfigJson() => '{"configKey":"test-source"}';
  @override
  List<SyncHistoryItem> syncHistoryItems({int limit = 2000}) => [];
  @override
  List<SyncFavoriteItem> syncFavoriteItems({int limit = 2000}) => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory temp;
  late LanSyncFixture fixture;
  late SyncState state;
  late LogService log;
  late int exportCalls;
  setUp(() async {
    temp = Directory('.local/tmp-lan-sync/state');
    await temp.create(recursive: true);
    fixture = await LanSyncFixture.start();
    exportCalls = 0;
    log = LogService();
    final client = SyncClient(
      log: log,
      secureTransport: LanSyncTransport.forTesting(tlsPort: fixture.port),
    );
    state = SyncState(
      log: log,
      host: _Host(),
      settingsPath: '${temp.path}/settings.json',
      bridgeService: AndroidBridgeService(log: log),
      client: client,
      settingsExporter: (allowSensitive) async {
        exportCalls++;
        return {'secret': 'must-never-read'};
      },
    );
    await state.load();
  });
  tearDown(() async {
    state.dispose();
    await log.dispose();
    await fixture.close();
  });

  test(
    'discovery whitelist authorization is independent from pinned LAN pairing',
    () async {
      final device = const AndroidDevice(
        uuid: testDeviceUuid,
        name: 'APK',
        reachableBase: 'http://127.0.0.1:9978',
        reportedIp: '',
        type: 1,
      );
      await state.authorizePeer(device);
      expect(state.isPeerAuthorized(testDeviceUuid), isTrue);
      expect(
        state.isLanPeerPaired(
          deviceBase: device.reachableBase,
          targetUuid: device.uuid,
        ),
        isFalse,
      );
    },
  );

  test('probe and pairing create session-only peer auth; revoke and restart clear it', () async {
    final device = const AndroidDevice(
      uuid: testDeviceUuid,
      name: 'APK',
      reachableBase: 'http://127.0.0.1:9978',
      reportedIp: '',
      type: 1,
    );
    final pin = await state.probeLanFingerprint(device.reachableBase);
    expect(fixture.requests, isEmpty);
    await state.pairLanPeer(
      deviceBase: device.reachableBase,
      targetUuid: device.uuid,
      fingerprint: pin,
      code: testCode,
    );
    expect(
      state.isLanPeerPaired(
        deviceBase: device.reachableBase,
        targetUuid: device.uuid,
      ),
      isTrue,
    );
    expect(File('${temp.path}/settings.json').existsSync(), isTrue);
    expect(
      await File('${temp.path}/settings.json').readAsString(),
      isNot(contains(testCredential)),
    );
    await state.revokeLanPairing(device.uuid);
    expect(
      state.isLanPeerPaired(
        deviceBase: device.reachableBase,
        targetUuid: device.uuid,
      ),
      isFalse,
    );
  });
  test('state cannot send with a different UUID on a paired address', () async {
    final pin = await state.probeLanFingerprint(fixture.base);
    await state.pairLanPeer(
      deviceBase: fixture.base,
      targetUuid: testDeviceUuid,
      fingerprint: pin,
      code: testCode,
    );
    await state.setPushEnabled(true);
    final result = await state.pushKeepTo(
      SyncPeer(uuid: 'other-uuid', name: 'Impostor', address: fixture.base),
    );
    expect(result, isNull);
    expect(fixture.requests.length, 2);
  });
  test(
    'settings push refuses before exporter reads secrets or payload',
    () async {
      await state.setPushEnabled(true);
      final result = await state.pushSettingsTo(
        const SyncPeer(
          uuid: 'apk-test-device',
          name: 'APK',
          address: 'http://127.0.0.1:9978',
        ),
      );
      expect(result, isNull);
      expect(exportCalls, 0);
      expect(fixture.requests, isEmpty);
      expect(state.lastError?.statusCode, 403);
    },
  );
}
