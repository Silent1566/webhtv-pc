import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class WebDavJavaPeer {
  WebDavJavaPeer._(this._process)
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
      '$androidRoot/app/src/main/java/com/fongmi/android/tv/webdav';
  static String? get unavailableReason {
    if (!File('$sourceDirectory/WebDavCrypto.java').existsSync()) {
      return 'Read-only Android WebDAV Java sources are unavailable';
    }
    for (final executable in ['java', 'javac']) {
      try {
        final result = Process.runSync(executable, ['-version']);
        if (result.exitCode != 0) {
          return 'Java executable $executable is unavailable';
        }
      } on ProcessException {
        return 'Java executable $executable is unavailable';
      }
    }
    return null;
  }

  static Future<Directory> compile() async {
    final root = await Directory.systemTemp.createTemp(
      'webhtv-webdav-v3-java-',
    );
    final source = Directory('${root.path}/src/com/fongmi/android/tv/webdav');
    final classes = Directory('${root.path}/classes');
    await source.create(recursive: true);
    await classes.create(recursive: true);
    final androidCrypto = File('$sourceDirectory/WebDavCrypto.java');
    if (!await androidCrypto.exists()) {
      await root.delete(recursive: true);
      throw StateError('Read-only Android WebDavCrypto.java unavailable');
    }
    await File('${source.path}/WebDavCrypto.java')
        .writeAsString(await androidCrypto.readAsString());
    final bridge = await File('test/support/webdav_v3/WebDavCryptoInterop.java')
        .readAsString();
    await File('${source.path}/WebDavCryptoInterop.java').writeAsString(bridge);
    final result = await Process.run('javac', [
      '-encoding',
      'UTF-8',
      '-d',
      classes.path,
      '${source.path}/WebDavCrypto.java',
      '${source.path}/WebDavCryptoInterop.java',
    ], workingDirectory: Directory.current.path);
    if (result.exitCode != 0) {
      await root.delete(recursive: true);
      throw StateError(
        'Android Java compile failed (${result.exitCode}): ${result.stderr}',
      );
    }
    return root;
  }

  static Future<WebDavJavaPeer> start(
    Directory root,
    String passphrase,
    Uint8List salt,
  ) async {
    final process = await Process.start('java', [
      '-cp',
      '${root.path}/classes',
      'com.fongmi.android.tv.webdav.WebDavCryptoInterop',
      base64.encode(utf8.encode(passphrase)),
      base64.encode(salt),
    ], workingDirectory: root.path);
    return WebDavJavaPeer._(process);
  }

  Future<Uint8List> seal(String context, Uint8List plain) async =>
      _decode((await _command(['seal', _wireText(context), _wire(plain)]))[1]);
  Future<Uint8List> open(String context, Uint8List sealed) async =>
      _decode((await _command(['open', _wireText(context), _wire(sealed)]))[1]);
  Future<List<String>> _command(List<String> parts) async {
    _process.stdin.writeln(parts.join(' '));
    await _process.stdin.flush();
    if (!await _lines.moveNext().timeout(const Duration(seconds: 60))) {
      throw StateError('Android Java peer closed');
    }
    final reply = _lines.current.split(' ');
    if (reply.firstOrNull != 'OK') {
      throw StateError('Android Java crypto operation failed');
    }
    return reply;
  }

  Future<void> close() async {
    try {
      await _command(['quit']);
      await _process.stdin.close();
      await _process.exitCode.timeout(const Duration(seconds: 10));
    } finally {
      _process.kill();
      await _lines.cancel();
    }
  }
}

String _wire(Uint8List bytes) => bytes.isEmpty ? '-' : base64.encode(bytes);
Uint8List _decode(String value) =>
    value == '-' ? Uint8List(0) : Uint8List.fromList(base64.decode(value));
String _wireText(String text) => _wire(Uint8List.fromList(utf8.encode(text)));
