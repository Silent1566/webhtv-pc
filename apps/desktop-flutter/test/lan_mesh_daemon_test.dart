import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';
import 'package:webhtv_pc/state/lan_mesh_daemon.dart';

final class _MemoryCredentialBackend implements MeshCredentialBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  late Directory root;
  late _MemoryCredentialBackend backend;
  late LanMeshCredentialStore credentials;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lan-mesh-daemon-');
    backend = _MemoryCredentialBackend();
    credentials = LanMeshCredentialStore(backend: backend);
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test('changing scope during a flush invalidates the entire old batch', () async {
    final arrived = Completer<void>();
    final release = Completer<void>();
    final calls = <Set<MeshModule>>[];
    final daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      syncPeer: (config, peer) async {
        calls.add(config.modules);
        if (!arrived.isCompleted) {
          arrived.complete();
          await release.future;
          throw const MeshException('old session closed');
        }
        return const MeshResult(received: 0, skipped: 0, offered: 0, fetched: true);
      },
    );
    addTearDown(daemon.disposeAsync);
    await daemon.createGroup('Living room');
    Future<void> select(MeshModule module) => daemon.save(
      enabled: true,
      managementEnabled: false,
      modules: {module},
    );
    await select(MeshModule.keep);
    daemon.addPeer('192.168.1.20', 9978);
    daemon.addPeer('192.168.1.21', 9978);
    final oldBatch = daemon.syncNow();
    await arrived.future;
    await select(MeshModule.history);
    release.complete();
    await oldBatch;
    expect(calls, [{MeshModule.keep}]);
    expect(daemon.healthError, isNull);
    expect(daemon.lastSyncAt, isNull);
    await daemon.syncNow();
    expect(calls.skip(1), [{MeshModule.history}, {MeshModule.history}]);
  });

  test('create persists metadata but keeps group secret out of profile', () async {
    final started = <LanMeshDaemonConfig>[];
    final daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      startServices: (config, accessCode) async => started.add(config),
    );
    await daemon.createGroup('Living room');
    final snapshot = daemon.snapshot();
    expect(snapshot['enabled'], isFalse);
    expect(snapshot['groupName'], 'Living room');
    expect(snapshot['modules'], ['history', 'keep']);
    expect(started, isEmpty);
    final profile = await File('${root.path}/lan-mesh-profile.json').readAsString();
    final secret = await credentials.loadGroupSecret(snapshot['groupId']! as String);
    expect(secret, hasLength(32));
    expect(profile, isNot(contains(base64Url.encode(secret!))));
    expect(snapshot.containsKey('inviteKey'), isFalse);
    await daemon.disposeAsync();
  });

  test('invite is on-demand, join recovers credential and leave erases it', () async {
    final owner = LanMeshDaemon(dataDir: root.path, deviceId: 'pc-owner', credentials: credentials);
    await owner.createGroup('Shared');
    final invite = await owner.invite();
    final key = invite['inviteKey']! as String;
    final guestRoot = await Directory.systemTemp.createTemp('lan-mesh-guest-');
    final guestCredentials = LanMeshCredentialStore(backend: backend);
    final guest = LanMeshDaemon(dataDir: guestRoot.path, deviceId: 'pc-guest', credentials: guestCredentials);
    await guest.joinGroup(key, 'Shared');
    expect(guest.snapshot()['groupId'], owner.snapshot()['groupId']);
    expect(guest.snapshot()['groupName'], 'Shared');
    expect(guest.snapshot().containsKey('inviteKey'), isFalse);
    final guestId = guest.snapshot()['groupId']! as String;
    expect(await guestCredentials.loadGroupSecret(guestId), hasLength(32));
    await guest.leaveGroup();
    expect(await guestCredentials.loadGroupSecret(guestId), isNull);
    await owner.disposeAsync();
    await guest.disposeAsync();
    await guestRoot.delete(recursive: true);
  });

  test('restore starts only explicitly enabled group and incognito closes it', () async {
    var starts = 0;
    var stops = 0;
    final daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      startServices: (config, accessCode) async { starts++; },
      stopServices: () async { stops++; },
    );
    await daemon.createGroup('Home');
    await daemon.save(enabled: true, managementEnabled: false, modules: {MeshModule.history});
    expect(starts, 1);
    await daemon.disposeAsync();

    final restored = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      startServices: (config, accessCode) async { starts++; },
      stopServices: () async { stops++; },
    );
    await restored.startDaemon();
    expect(restored.snapshot()['enabled'], isTrue);
    expect(starts, 2);
    await restored.onIncognitoChanged(true);
    expect(restored.running, isFalse);
    expect(stops, greaterThanOrEqualTo(1));
    await restored.disposeAsync();
  });

  test('manual peer accepts private literal only and management code is ephemeral', () async {
    final daemon = LanMeshDaemon(dataDir: root.path, deviceId: 'pc-test', credentials: credentials);
    await daemon.createGroup('Home');
    expect(() => daemon.addPeer('example.invalid', 9978), throwsA(isA<ArgumentError>()));
    daemon.addPeer('192.168.1.20', 9978);
    expect((daemon.snapshot()['peers']! as List).single['host'], '192.168.1.20');
    await daemon.save(enabled: false, managementEnabled: true, modules: {MeshModule.history});
    final code = daemon.managementCode;
    expect(code, isNotEmpty);
    expect(daemon.snapshot().containsKey('accessCode'), isFalse);
    await daemon.stopDaemon();
    expect(daemon.managementCode, isNull);
    await daemon.disposeAsync();
  });

  test('changing management options restarts live services with matching access code', () async {
    final starts = <String?>[];
    var stops = 0;
    final daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      startServices: (config, code) async => starts.add(code),
      stopServices: () async { stops++; },
    );
    addTearDown(daemon.disposeAsync);
    await daemon.createGroup('Home');
    await daemon.save(enabled: true, managementEnabled: false, modules: {MeshModule.history});
    await daemon.save(enabled: true, managementEnabled: true, modules: {MeshModule.history});
    expect(starts, hasLength(2));
    expect(starts.last, daemon.managementCode);
    expect(starts.last, isNotNull);
    expect(stops, 1);
  });

  test('saving preferences while incognito cannot reopen services', () async {
    var starts = 0;
    final daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      startServices: (_, _) async { starts++; },
    );
    addTearDown(daemon.disposeAsync);
    await daemon.createGroup('Home');
    await daemon.onIncognitoChanged(true);
    await daemon.save(enabled: true, managementEnabled: true, modules: {MeshModule.history});
    expect(starts, 0);
    expect(daemon.running, isFalse);
    expect(daemon.managementCode, isNull);
  });

  test('authenticated notification learns endpoint and suppresses repeated digest', () async {
    var syncs = 0;
    final daemon = LanMeshDaemon(
      dataDir: root.path,
      deviceId: 'pc-test',
      credentials: credentials,
      syncPeer: (_, _) async {
        syncs++;
        return const MeshResult(received: 0, skipped: 0, offered: 0, fetched: false);
      },
    );
    addTearDown(daemon.disposeAsync);
    await daemon.createGroup('Home');
    await daemon.save(enabled: true, managementEnabled: false, modules: {MeshModule.history});
    const actor = '22222222-2222-4222-8222-222222222222';
    final ip = InternetAddress('192.168.1.20');
    await daemon.onPeerNotify(actor, ip, 9978, 'a' * 64);
    await daemon.onPeerNotify(actor, ip, 9978, 'a' * 64);
    expect(syncs, 1);
    expect(daemon.peers.single.port, 9978);
    expect(daemon.peers.single.actorId, actor);
  });
}
