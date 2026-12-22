import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh_session.dart';

import 'support/lan_mesh_session/java_peer.dart';

const _context = 'POST /lanmesh/历史?批次=一';
Uint8List _secret() => Uint8List.fromList(List.generate(32, (i) => i + 1));
Uint8List _text(String value) => Uint8List.fromList(utf8.encode(value));

void main() {
  group(
    'read-only Android Java v1 interoperability',
    () {
      late Directory compiled;
      setUpAll(() async {
        compiled = await JavaPeer.compile();
      });
      tearDownAll(() async {
        // compile() creates and owns this unique directory; never touch sources.
        if (await compiled.exists()) await compiled.delete(recursive: true);
      });

      test('Dart client exchanges UTF-8, multi-frame and empty responses with Java server', () async {
        final java = await JavaPeer.start(compiled);
        addTearDown(java.close);
        final handshake = MeshClientHandshake(
          actorId: 'dart-client-桌面',
          name: '桌面 Dart 🖥',
          secret: _secret(),
        );
        addTearDown(handshake.close);
        final reply = await java.command([
          'server-hello',
          wireEncode(handshake.request()),
        ]);
        final client = handshake.accept(wireDecode(reply[1]));
        addTearDown(client.close);
        expect(client.peerId, 'java-actor-电视');
        expect(client.peerName, '安卓 Java 📺');
        final cases = [
          (plain: _text('你好 Android，历史与收藏独立。🎬'), response: _text('已收到 ✅')),
          (
            plain: Uint8List.fromList(List.generate(65537, (i) => i % 251)),
            response: Uint8List.fromList(
              List.generate(131073, (i) => (i + 7) % 251),
            ),
          ),
          (plain: Uint8List(0), response: Uint8List(0)),
          (plain: _text('空响应'), response: Uint8List(0)),
        ];
        for (final value in cases) {
          final packet = client.packet(_context, value.plain);
          final frame = await java.command([
            'server-open',
            packet.sessionId,
            '${packet.sequence}',
            textEncode(_context),
            wireEncode(packet.payload),
          ]);
          expect(frame[0], 'F');
          expect(textDecode(frame[2]), 'dart-client-桌面');
          expect(wireDecode(frame[3]), value.plain);
          final encrypted = await java.command([
            'server-respond',
            frame[1],
            wireEncode(value.response),
          ]);
          expect(
            client.response(packet, _context, wireDecode(encrypted[1])),
            value.response,
          );
        }
      });

      test('Java client exchanges UTF-8, multi-frame and empty responses with Dart server', () async {
        final java = await JavaPeer.start(compiled);
        addTearDown(java.close);
        final server = MeshSessionServer(
          actorId: 'dart-server-电视',
          name: '桌面 Dart 🖥',
          secret: _secret(),
        );
        addTearDown(server.close);
        final hello = await java.command(['client-hello']);
        final reply = server.hello('192.168.50.2', wireDecode(hello[1]));
        final accepted = await java.command([
          'client-accept',
          wireEncode(reply),
        ]);
        expect(textDecode(accepted[1]), 'dart-server-电视');
        expect(textDecode(accepted[2]), '桌面 Dart 🖥');
        final cases = [
          (plain: _text('你好 Dart，双向互通。📺'), response: _text('确认 ✅')),
          (
            plain: Uint8List.fromList(List.generate(131073, (i) => i % 251)),
            response: Uint8List.fromList(
              List.generate(65537, (i) => (i + 7) % 251),
            ),
          ),
          (plain: Uint8List(0), response: Uint8List(0)),
          (plain: _text('空响应'), response: Uint8List(0)),
        ];
        for (final value in cases) {
          final outgoing = await java.command([
            'client-packet',
            textEncode(_context),
            wireEncode(value.plain),
          ]);
          final packet = MeshPacket(
            outgoing[1],
            int.parse(outgoing[2]),
            wireDecode(outgoing[3]),
          );
          final frame = server.open('192.168.50.2', packet, _context);
          expect(frame.peerId, 'java-client-桌面');
          expect(frame.plaintext, value.plain);
          final encrypted = server.respond(frame, value.response);
          final opened = await java.command([
            'client-response',
            packet.sessionId,
            '${packet.sequence}',
            wireEncode(packet.payload),
            textEncode(_context),
            wireEncode(encrypted),
          ]);
          expect(wireDecode(opened[1]), value.response);
        }
      });
    },
    skip: JavaPeer.sourcesAvailable ? false : 'Read-only Android checkout unavailable; set WEBHTV_ANDROID_BETA_ROOT',
  );

  test(
    'production TTL, rollback and expiry cleanup are checked in the Dart VM',
    () async {
      final flutterRoot = Platform.environment['FLUTTER_ROOT'];
      final candidate = flutterRoot == null
          ? null
          : File(
              '$flutterRoot/bin/cache/dart-sdk/bin/'
              '${Platform.isWindows ? 'dart.exe' : 'dart'}',
            );
      final executable = candidate != null && candidate.existsSync()
          ? candidate.path
          : 'dart';
      final result = await Process.run(
        executable,
        [
          '--packages=.dart_tool/package_config.json',
          'test/support/lan_mesh_session/session_clock_probe.dart.vm',
        ],
        workingDirectory: Directory.current.path,
        runInShell: Platform.isWindows && executable == 'dart',
      );
      expect(
        result.exitCode,
        0,
        reason:
            'VM expiry lifecycle probe must succeed: '
            '${result.stdout}\n${result.stderr}',
      );
      expect((result.stdout as String).trim(), 'TTL lifecycle checks passed');
    },
  );
}
