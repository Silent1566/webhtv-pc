import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Only synthetic test data travels over these local Java process pipes.
class JavaPeer {
  JavaPeer._(this._process)
    : _lines = StreamIterator(
        _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ) {
    _process.stderr.drain<void>();
  }

  final Process _process;
  final StreamIterator<String> _lines;

  static String get androidRoot =>
      Platform.environment['WEBHTV_ANDROID_BETA_ROOT'] ??
      '../../../workspaces/webhtv/beta';
  static String get sourceDirectory =>
      '$androidRoot/app/src/main/java/com/fongmi/android/tv/lanmesh';
  static bool get sourcesAvailable =>
      File('$sourceDirectory/LanMeshSessions.java').existsSync() &&
      File('$sourceDirectory/LanMeshCrypto.java').existsSync();

  static Future<Directory> compile() async {
    final parent = Platform.environment['WEBHTV_MESH_SESSION_TEST_TMP'];
    final root =
        await (parent == null ? Directory.systemTemp : Directory(parent))
            .createTemp('webhtv-mesh-session-java-');
    final source = Directory('${root.path}/src/com/fongmi/android/tv/lanmesh');
    await source.create(recursive: true);
    final sessions = await File('$sourceDirectory/LanMeshSessions.java')
        .readAsString();
    var crypto = await File('$sourceDirectory/LanMeshCrypto.java')
        .readAsString();
    // Remove only the unused WebDAV bridges from the *temporary copy*. The
    // Android session, KDF, EC and framed AES-GCM methods stay unmodified.
    for (final bridge in ['WebDavCrypto', 'WebDavJournal']) {
      crypto = crypto.replaceFirst(
        'import com.fongmi.android.tv.webdav.$bridge;\n',
        '',
      );
    }
    for (final method in ['deriveGroupId', 'deriveGroupSecretFromPassphrase']) {
      final start = crypto.contains('    public static String $method(')
          ? crypto.indexOf('    public static String $method(')
          : crypto.indexOf('    public static byte[] $method(');
      if (start < 0) throw StateError('Missing unused Android platform bridge');
      final body = crypto.indexOf('{', start);
      var depth = 1, end = body + 1;
      for (; depth != 0 && end < crypto.length; end++) {
        if (crypto[end] == '{') depth++;
        if (crypto[end] == '}') depth--;
      }
      if (depth != 0) throw StateError('Invalid Android platform bridge');
      crypto = crypto.replaceRange(start, end, '');
    }
    await File('${source.path}/LanMeshSessions.java').writeAsString(sessions);
    await File('${source.path}/LanMeshCrypto.java').writeAsString(crypto);
    await File('test/support/lan_mesh_session/SessionInterop.java')
        .copy('${source.path}/SessionInterop.java');
    final result = await Process.run('javac', [
      '-encoding',
      'UTF-8',
      '-d',
      '${root.path}/classes',
      '${source.path}/LanMeshSessions.java',
      '${source.path}/LanMeshCrypto.java',
      '${source.path}/SessionInterop.java',
    ], workingDirectory: root.path);
    if (result.exitCode != 0) {
      throw StateError(
        'Offline Android Java compilation failed (exit ${result.exitCode})',
      );
    }
    return root;
  }

  static Future<JavaPeer> start(Directory root) async => JavaPeer._(
    await Process.start('java', [
      '-cp',
      '${root.path}/classes',
      'com.fongmi.android.tv.lanmesh.SessionInterop',
    ], workingDirectory: root.path),
  );

  Future<List<String>> command(List<String> parts) async {
    _process.stdin.writeln(parts.join(' '));
    await _process.stdin.flush();
    if (!await _lines.moveNext().timeout(const Duration(seconds: 20))) {
      throw StateError('Offline Android Java peer closed its output');
    }
    final reply = _lines.current.split(' ');
    if (reply.isEmpty || reply.first == 'ERROR') {
      throw StateError(
        'Offline Android Java peer rejected a contract operation',
      );
    }
    return reply;
  }

  Future<void> close() async {
    try {
      await command(['quit']);
      await _process.stdin.close();
      final exit = await _process.exitCode.timeout(const Duration(seconds: 10));
      if (exit != 0) {
        throw StateError('Offline Android Java peer exited unexpectedly');
      }
    } finally {
      _process.kill();
      await _lines.cancel();
    }
  }
}

String wireEncode(Uint8List bytes) =>
    bytes.isEmpty ? '-' : base64.encode(bytes);
Uint8List wireDecode(String text) =>
    text == '-' ? Uint8List(0) : base64.decode(text);
String textEncode(String text) =>
    wireEncode(Uint8List.fromList(utf8.encode(text)));
String textDecode(String text) => utf8.decode(wireDecode(text));
