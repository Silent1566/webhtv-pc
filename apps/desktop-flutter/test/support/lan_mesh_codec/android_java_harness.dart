import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Compiles original, unchanged Android sources in task-private temporary storage.
class AndroidJavaHarness {
  AndroidJavaHarness._(this.directory);
  final Directory directory;
  static String get androidRoot =>
      Platform.environment['WEBHTV_ANDROID_BETA_ROOT'] ??
      '../../../workspaces/webhtv/beta';

  static Future<String?> unavailableReason() async {
    if (!File(
      p.join(
        androidRoot,
        'app/src/main/java/com/fongmi/android/tv/',
        'lanmesh/LanMeshProtocol.java',
      ),
    ).existsSync()) {
      return 'Original Android checkout unavailable; offline vectors remain tested';
    }
    try {
      final result = await Process.run('javac', ['-version']);
      if (result.exitCode == 0) return null;
    } on ProcessException {
      // Offline fixed vectors run even when Java is not installed.
    }
    return 'javac unavailable; offline vectors remain tested';
  }

  static Future<AndroidJavaHarness> compile() async {
    final directory = await Directory.systemTemp.createTemp('mesh-index-java-');
    final harness = AndroidJavaHarness._(directory);
    final stubRoot = p.join(directory.path, 'stubs');
    const webdav = 'com/fongmi/android/tv/webdav';
    final stubs = <String, List<String>>{
      '$webdav/WebDavCrypto.java': [
        'package com.fongmi.android.tv.webdav;',
        'public final class WebDavCrypto {',
        '  public interface Check { void run() throws java.io.IOException; }',
        '}',
      ],
      '$webdav/WebDavJsonMaster.java': [
        'package com.fongmi.android.tv.webdav;',
        'public final class WebDavJsonMaster {',
        '  public static final class HistoryDeletion {',
        '    public final String id, sourceId, scope, historyKey, siteKey, vodId;',
        '    public final int configType; public final long deletedAt;',
        '    public HistoryDeletion(String id, String sourceId, int configType, String scope, String historyKey, String siteKey, String vodId, long deletedAt) {',
        '      this.id=id; this.sourceId=sourceId; this.configType=configType; this.scope=scope;',
        '      this.historyKey=historyKey; this.siteKey=siteKey; this.vodId=vodId; this.deletedAt=deletedAt;',
        '    }',
        '  }',
        '}',
      ],
      'com/google/gson/JsonObject.java': [
        'package com.google.gson;',
        'public final class JsonObject {',
        '  public void addProperty(String key, String value) { throw new UnsupportedOperationException(); }',
        '}',
      ],
      '$webdav/WebDavDataCodec.java': [
        'package com.fongmi.android.tv.webdav;',
        'public final class WebDavDataCodec {',
        '  public static String identity(String kind, com.google.gson.JsonObject row, com.google.gson.JsonObject source) { throw new UnsupportedOperationException(); }',
        '}',
      ],
    };
    final sources = <String>[];
    try {
      for (final row in stubs.entries) {
        final file = File(p.join(stubRoot, row.key));
        await file.parent.create(recursive: true);
        await file.writeAsString(row.value.join('\n'));
        sources.add(file.path);
      }
      final sourceRoot = p.join(androidRoot, 'app/src/main/java');
      final fixture = jsonDecode(
        await File('test/support/lan_mesh_codec/android_vectors.json')
            .readAsString(),
      ) as Map<String, dynamic>;
      final expectedHashes = fixture['sha256'] as Map<String, dynamic>;
      for (final path in [
        'com/fongmi/android/tv/lanmesh/LanMeshProtocol.java',
        'com/fongmi/android/tv/lanmesh/LanMeshWire.java',
        '$webdav/WebDavProtocolState.java',
        '$webdav/WebDavModule.java',
      ]) {
        final file = File(p.join(sourceRoot, path));
        if (sha256.convert(await file.readAsBytes()).toString() !=
            expectedHashes[path]) {
          throw StateError('Android fixture source revision mismatch: $path');
        }
        sources.add(file.path);
      }
      sources.add(
        p.absolute('test/support/lan_mesh_codec/AndroidMeshCodecBridge.java'),
      );
      final result = await Process.run('javac', [
        '-encoding',
        'UTF-8',
        '-sourcepath',
        stubRoot,
        '-d',
        directory.path,
        ...sources,
      ], workingDirectory: Directory.current.path);
      if (result.exitCode != 0) {
        throw StateError(
          'Original Android compilation failed: ${result.stderr}',
        );
      }
      return harness;
    } catch (_) {
      await harness.dispose();
      rethrow;
    }
  }

  Future<String> run(String command, {List<String> input = const []}) async {
    final process = await Process.start('java', [
      '-cp',
      directory.path,
      'com.fongmi.android.tv.lanmesh.AndroidMeshCodecBridge',
      command,
    ], workingDirectory: directory.path);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    for (final line in input) {
      process.stdin.writeln(line);
    }
    await process.stdin.close();
    final code = await process.exitCode;
    final text = await output;
    final error = await errors;
    if (code != 0) throw StateError('Original Android bridge failed: $error');
    return text;
  }

  Future<void> dispose() async {
    if (p.basename(directory.path).startsWith('mesh-index-java-')) {
      await directory.delete(recursive: true);
    }
  }
}
