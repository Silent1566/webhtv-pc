import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class WebDavMasterJavaPeer {
  WebDavMasterJavaPeer._(this._process)
    : _lines = StreamIterator(
        _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ) {
    _process.stderr.drain<void>();
  }

  static const _androidFiles = <String>[
    'WebDavCrypto.java',
    'WebDavProtocolState.java',
    'WebDavModule.java',
    'WebDavBundleCodec.java',
    'WebDavJsonMaster.java',
    'WebDavJsonMasterCodec.java',
  ];

  static String get androidRoot =>
      Platform.environment['WEBHTV_ANDROID_BETA_ROOT'] ??
      '../../../workspaces/webhtv/beta';
  static String get sourceDirectory =>
      '$androidRoot/app/src/main/java/com/fongmi/android/tv/webdav';
  static bool get androidSourcesAvailable => _androidFiles.every(
    (name) => File('$sourceDirectory/$name').existsSync(),
  );
  static String? get unavailableReason {
    if (!androidSourcesAvailable) {
      return 'Read-only Android WebDAV Java sources are unavailable';
    }
    for (final executable in ['java', 'javac']) {
      try {
        final result = Process.runSync(executable, ['-version']);
        if (result.exitCode != 0) {
          throw StateError(
            '$executable version probe failed: ${result.stderr}',
          );
        }
      } on ProcessException catch (failure) {
        if (failure.errorCode == 2 || failure.errorCode == 3) {
          return 'Java executable $executable is unavailable';
        }
        rethrow;
      }
    }
    return null;
  }

  static String get _gsonPath {
    final configured = Platform.environment['WEBHTV_GSON_JAR'];
    if (configured != null && configured.isNotEmpty) return configured;
    return File(
      '${Directory.current.path}/../../sidecars/spider-host-jvm/lib/gson-2.11.0.jar',
    ).absolute.path;
  }

  final Process _process;
  final StreamIterator<String> _lines;

  static Future<Directory> compile() async {
    if (!androidSourcesAvailable) {
      throw StateError('Read-only Android WebDAV Java sources unavailable');
    }
    final gson = File(_gsonPath);
    if (!await gson.exists()) {
      throw StateError('Local Gson jar unavailable: ${gson.path}');
    }
    final root = await Directory.systemTemp.createTemp(
      'webdav-v3-master-java-',
    );
    final source = Directory('${root.path}/src/com/fongmi/android/tv/webdav');
    final classes = Directory('${root.path}/classes');
    await source.create(recursive: true);
    await classes.create(recursive: true);
    final sourcePaths = <String>[];
    for (final name in _androidFiles) {
      final destination = File('${source.path}/$name');
      await destination.writeAsBytes(
        await File('$sourceDirectory/$name').readAsBytes(),
      );
      sourcePaths.add(destination.path);
    }
    final bridge = File('test/support/webdav_v3/WebDavMasterInterop.java');
    final bridgePath = '${source.path}/WebDavMasterInterop.java';
    await File(bridgePath).writeAsString(await bridge.readAsString());
    sourcePaths.add(bridgePath);
    final result = await Process.run('javac', [
      '-encoding',
      'UTF-8',
      '-cp',
      gson.path,
      '-d',
      classes.path,
      ...sourcePaths,
    ], workingDirectory: Directory.current.path);
    if (result.exitCode != 0) {
      await root.delete(recursive: true);
      throw StateError(
        'Android master Java compile failed (${result.exitCode}): '
        '${result.stdout}${result.stderr}',
      );
    }
    return root;
  }

  static Future<WebDavMasterJavaPeer> start(Directory root) async {
    final classPath = [
      '${root.path}/classes',
      _gsonPath,
    ].join(Platform.isWindows ? ';' : ':');
    final process = await Process.start('java', [
      '-cp',
      classPath,
      'com.fongmi.android.tv.webdav.WebDavMasterInterop',
    ], workingDirectory: root.path);
    return WebDavMasterJavaPeer._(process);
  }

  Future<Uint8List> roundTrip(Uint8List bytes) async =>
      _decode((await _command(['roundtrip', _wire(bytes)]))[1]);

  Future<Uint8List> encodeMaster() async =>
      _decode((await _command(['master']))[1]);

  Future<bool> rejects(Uint8List bytes) async =>
      (await _command(['reject', _wire(bytes)]))[1] == 'REJECTED';

  Future<Uint8List> unpackZip(String memberId, Uint8List zipBytes) async =>
      _decode((await _command(['zip-unpack', memberId, _wire(zipBytes)]))[1]);

  Future<Uint8List> packZip(String memberId, Uint8List bytes) async =>
      _decode((await _command(['zip-pack', memberId, _wire(bytes)]))[1]);

  Future<List<String>> _command(List<String> parts) async {
    _process.stdin.writeln(parts.join(' '));
    await _process.stdin.flush();
    if (!await _lines.moveNext().timeout(const Duration(seconds: 60))) {
      throw StateError('Android master Java peer closed');
    }
    final reply = _lines.current.split(' ');
    if (reply.firstOrNull != 'OK') {
      throw StateError('Android master Java peer operation failed');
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
