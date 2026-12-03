import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/csp_jar_probe.dart';
import 'package:webhtv_pc/services/jar_intake.dart';
import 'package:webhtv_pc/services/spider_registry.dart';

// The override delays real reads only on the caller. Workers use the same fixture
// without the override; the returned inspection/checksum outcome proves it was read.
class _ObservedFile implements File {
  _ObservedFile(this.delegate, this.onRead, this.delayOpen);
  final File delegate;
  final void Function() onRead;
  final bool delayOpen;

  @override
  String get path => delegate.path;
  @override
  Future<bool> exists() => delegate.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      delegate.delete(recursive: recursive);
  @override
  Future<File> rename(String newPath) => delegate.rename(newPath);
  @override
  bool existsSync() => delegate.existsSync();
  @override
  int lengthSync() => delegate.lengthSync();
  @override
  FileStat statSync() => delegate.statSync();
  @override
  Uint8List readAsBytesSync() {
    if (!delayOpen) onRead();
    return delegate.readAsBytesSync();
  }

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    if (delayOpen) onRead();
    return delegate.openSync(mode: mode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _SlowReadOverrides extends IOOverrides {
  _SlowReadOverrides(this.observedPath, {required this.delayOpen});
  final String observedPath;
  final bool delayOpen;
  final callerReads = <int>[];
  @override
  File createFile(String path) {
    final file = super.createFile(path);
    if (path != observedPath) return file;
    return _ObservedFile(file, () {
      callerReads.add(Isolate.current.hashCode);
      sleep(const Duration(milliseconds: 1500));
    }, delayOpen);
  }
}

class _BlockedCopyFile extends _ObservedFile {
  _BlockedCopyFile(File file, this.started, this.release)
    : super(file, () {}, false);
  final Completer<void> started;
  final Completer<void> release;
  @override
  Future<File> copy(String newPath) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    return delegate.copy(newPath);
  }
}

final class _CommitBarrierOverrides extends IOOverrides {
  _CommitBarrierOverrides(this.source, this.started, this.release);
  final String source;
  final Completer<void> started;
  final Completer<void> release;
  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == source ? _BlockedCopyFile(file, started, release) : file;
  }
}

class _SnapshotFile extends _ObservedFile {
  _SnapshotFile(File file, this.snapshot, this.releasePath)
    : super(file, () {}, false);
  final SendPort snapshot;
  final String releasePath;
  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => delegate.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );
  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    final value = delegate.readAsStringSync(encoding: encoding);
    final claimed = File('$releasePath.claimed');
    if (!claimed.existsSync()) {
      claimed.writeAsStringSync('claimed');
      snapshot.send(Isolate.current.hashCode);
      final deadline = Stopwatch()..start();
      while (!File(releasePath).existsSync()) {
        if (deadline.elapsed > const Duration(seconds: 10)) {
          throw StateError('manifest snapshot release was not signalled');
        }
        sleep(const Duration(milliseconds: 1));
      }
    }
    return value;
  }
}

final class _SnapshotOverrides extends IOOverrides {
  _SnapshotOverrides(this.manifestPath, this.snapshot, this.releasePath);
  final String manifestPath;
  final SendPort snapshot;
  final String releasePath;
  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == manifestPath
        ? _SnapshotFile(file, snapshot, releasePath)
        : file;
  }
}

class _SnapshotBinding extends CspJvmBinding {
  _SnapshotBinding({
    required super.root,
    required this.manifestPath,
    required this.snapshot,
    required this.releasePath,
    required this.owner,
  });
  final String manifestPath;
  final SendPort snapshot;
  final String releasePath;
  final int owner;
  @override
  String directoryFor(String siteKey) => p.dirname(manifestPath);
  @override
  String? entryFor(String siteKey) {
    if (Isolate.current.hashCode != owner) {
      IOOverrides.global = _SnapshotOverrides(
        manifestPath,
        snapshot,
        releasePath,
      );
    }
    return super.entryFor(siteKey);
  }
}

Future<T> _responsive<T>(Future<T> Function() work) async {
  final clock = Stopwatch()..start();
  var previous = 0;
  var maxGap = 0;
  var ticks = 0;
  final timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
    final now = clock.elapsedMilliseconds;
    final gap = now - previous;
    if (gap > maxGap) maxGap = gap;
    previous = now;
    ticks++;
  });
  final firstTurn = Completer<int>();
  Timer.run(() => firstTurn.complete(clock.elapsedMilliseconds));
  try {
    final result = await work();
    final delay = await firstTurn.future;
    final tail = clock.elapsedMilliseconds - previous;
    if (tail > maxGap) maxGap = tail;
    // ignore: avoid_print
    print('CSP_IO_HEARTBEAT timerDelayMs=$delay maxGapMs=$maxGap ticks=$ticks');
    expect(delay, lessThan(750));
    expect(maxGap, lessThan(750));
    return result;
  } finally {
    timer.cancel();
  }
}

List<int> _jar(String entry) => ZipEncoder().encode(
  Archive()..addFile(ArchiveFile(entry, 4, [0xca, 0xfe, 0xba, 0xbe])),
);

void main() {
  test(
    'worker manifest snapshot cannot overwrite a completed manual import',
    () async {
      final temp = await Directory.systemTemp.createTemp('csp-align-manual-');
      final base = CspJvmBinding(root: p.join(temp.path, 'csp'));
      final target = base.directoryFor('demo');
      final source = File(p.join(temp.path, 'auto.jar'));
      await source.writeAsBytes(_jar('Old.class'));
      expect(
        (await JarIntake.install(
          sourcePath: source.path,
          targetDir: target,
          siteKey: 'demo',
          className: 'Old',
        )).ok,
        isTrue,
      );
      await JarIntake.writeProbe(target, {
        'siteKey': 'demo',
        'sourceUrl': 'https://fixture.invalid/align.jar',
        'installed': true,
        'verdict': 'desktopReady',
        'outcome': 'installed',
        'semanticsVersion': CspJarProbe.probeSemanticsVersion,
      });
      final manifest = File(p.join(target, 'manifest.json'));
      final release = File(p.join(temp.path, 'snapshot-release'));
      final snapshots = ReceivePort();
      final binding = _SnapshotBinding(
        root: base.root,
        manifestPath: manifest.path,
        snapshot: snapshots.sendPort,
        releasePath: release.path,
        owner: Isolate.current.hashCode,
      );
      final client = MockClient(
        (_) async => throw StateError('installed entry must not download'),
      );
      final probe = CspJarProbe(
        root: temp.path,
        binding: binding,
        client: client,
      );
      Future<CspProbeReport>? automatic;
      try {
        automatic = probe.materialize(
          AppConfig(
            sites: [
              Site(
                key: 'demo',
                name: 'Demo',
                type: 3,
                api: 'csp_Auto',
                jar: 'https://fixture.invalid/align.jar',
              ),
            ],
          ),
        );
        final worker = await snapshots.first.timeout(
          const Duration(seconds: 10),
        );
        expect(worker, isNot(Isolate.current.hashCode));
        final manual = File(p.join(temp.path, 'manual.jar'));
        final manualBytes = _jar('Manual.class');
        await manual.writeAsBytes(manualBytes);
        expect(
          (await JarIntake.install(
            sourcePath: manual.path,
            targetDir: target,
            siteKey: 'demo',
            className: 'Manual',
            manualOverride: true,
          )).ok,
          isTrue,
        );
        final manualManifest = await manifest.readAsString();
        await release.writeAsString('release');
        final report = await automatic;
        expect(await manifest.readAsString(), manualManifest);
        expect(
          await File(p.join(target, 'index.jar')).readAsBytes(),
          manualBytes,
        );
        expect(JarIntake.intakeRecord(target)?['manualOverride'], isTrue);
        expect(report.entries.single.outcome, CspProbeOutcome.skippedInstalled);
      } finally {
        await release.writeAsString('release');
        if (automatic != null) await automatic;
        snapshots.close();
        client.close();
        await temp.delete(recursive: true);
      }
    },
  );

  test('writeProbe notifies changed records when afterCommit throws', () async {
    final temp = await Directory.systemTemp.createTemp('csp-probe-hook-');
    final before = JarIntake.siteFilesRevision;
    final failure = StateError('afterCommit fixture failure');
    try {
      await expectLater(
        JarIntake.writeProbe(temp.path, {
          'siteKey': 'first',
        }, afterCommit: () async => throw failure),
        throwsA(same(failure)),
      );
      expect(
        jsonDecode(await File(p.join(temp.path, 'probe.json')).readAsString()),
        {'siteKey': 'first'},
      );
      final changed = JarIntake.siteFilesRevision;
      await JarIntake.writeProbe(temp.path, {'siteKey': 'second'});
      expect(JarIntake.probeRecord(temp.path)?['siteKey'], 'second');
      expect(changed, greaterThan(before));
      expect(JarIntake.siteFilesRevision, greaterThan(changed));
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test('cached jar integrity reads stay off caller and preserve exact SHA', () async {
    final temp = await Directory.systemTemp.createTemp('csp-cache-heartbeat-');
    final bytes = _jar('assets/test.guard');
    final digest = sha256.convert(bytes).toString();
    const url = 'https://fixture.invalid/cached.jar';
    final key = sha256.convert(utf8.encode(url)).toString();
    final cache = Directory(p.join(temp.path, 'probe-cache'));
    final blob = File(p.join(cache.path, 'jar', '$digest.jar'));
    await blob.parent.create(recursive: true);
    await blob.writeAsBytes(bytes);
    await File(p.join(cache.path, 'jar-index.json')).writeAsString(
      jsonEncode({
        'version': 1,
        'entries': {
          key: {'sha256': digest, 'size': bytes.length, 'at': 1},
        },
      }),
    );
    final binding = CspJvmBinding(root: p.join(temp.path, 'csp'));
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 404);
    });
    final overrides = _SlowReadOverrides(blob.path, delayOpen: false);
    final caller = Isolate.current.hashCode;
    final callbackIsolates = <int>[];
    final probe = CspJarProbe(
      root: temp.path,
      binding: binding,
      client: client,
      shellRuntimeInstalled: () => false,
    );
    final config = AppConfig(
      sites: [
        Site(key: 'demo', name: 'Demo', type: 3, api: 'csp_Demo', jar: url),
      ],
    );
    try {
      final report = await IOOverrides.runWithIOOverrides(
        () => _responsive(
          () => probe.unpackSelected(
            config,
            jarUrls: {url},
            onProgress: (_) => callbackIsolates.add(Isolate.current.hashCode),
          ),
        ),
        overrides,
      );
      expect(report.entries.single.outcome, CspProbeOutcome.needsShellRuntime);
      expect(report.entries.single.inspection?.verdict, JarVerdict.shellGuard);
      expect(requests, 0);
      expect(overrides.callerReads, isEmpty);
      expect(callbackIsolates, isNotEmpty);
      expect(callbackIsolates.every((id) => id == caller), isTrue);
      expect(CspJarProbe.recordFor(binding, 'demo')?['sha256'], digest);

      // Equal length and mtime must not bypass the exact content digest check.
      final before = await blob.stat();
      final corrupt = List<int>.from(bytes);
      corrupt[0] ^= 1;
      await blob.writeAsBytes(corrupt);
      await blob.setLastModified(before.modified);
      final retry = await probe.unpackSelected(config, jarUrls: {url});
      expect(retry.entries.single.outcome, CspProbeOutcome.failed);
      expect(requests, 1);
    } finally {
      client.close();
      await temp.delete(recursive: true);
    }
  });

  test(
    'late manual import survives automatic post-inspection commit',
    () async {
      final temp = await Directory.systemTemp.createTemp('csp-manual-commit-');
      final binding = CspJvmBinding(root: p.join(temp.path, 'csp'));
      final target = binding.directoryFor('demo');
      final automaticBytes = _jar('Auto.class');
      final manualBytes = _jar('Manual.class');
      final sha = sha256.convert(automaticBytes).toString();
      final blob = p.join(temp.path, 'probe-cache', 'jar', '$sha.jar');
      final started = Completer<void>();
      final release = Completer<void>();
      final client = MockClient(
        (_) async => http.Response.bytes(automaticBytes, 200),
      );
      final probe = CspJarProbe(
        root: temp.path,
        binding: binding,
        client: client,
      );
      Future<CspProbeReport>? automatic;
      try {
        automatic = IOOverrides.runWithIOOverrides(
          () => probe.materialize(
            AppConfig(
              sites: [
                Site(
                  key: 'demo',
                  name: 'Demo',
                  type: 3,
                  api: 'csp_Auto',
                  jar: 'https://fixture.invalid/auto.jar',
                ),
              ],
            ),
          ),
          _CommitBarrierOverrides(blob, started, release),
        );
        await started.future;
        final manual = File(p.join(temp.path, 'manual.jar'));
        await manual.writeAsBytes(manualBytes);
        final imported = await JarIntake.install(
          sourcePath: manual.path,
          targetDir: target,
          siteKey: 'demo',
          className: 'Manual',
          manualOverride: true,
        );
        expect(imported.ok, isTrue);
        final manifest = await File(p.join(target, 'manifest.json'))
            .readAsString();
        final intake = await File(p.join(target, 'intake.json')).readAsString();
        release.complete();
        final report = await automatic!;
        expect(
          await File(p.join(target, 'index.jar')).readAsBytes(),
          manualBytes,
        );
        expect(
          await File(p.join(target, 'manifest.json')).readAsString(),
          manifest,
        );
        expect(
          await File(p.join(target, 'intake.json')).readAsString(),
          intake,
        );
        expect(report.entries.single.outcome, CspProbeOutcome.skippedInstalled);
        expect(CspJarProbe.recordFor(binding, 'demo'), isNull);
      } finally {
        if (!release.isCompleted) release.complete();
        if (automatic != null) await automatic;
        client.close();
        await temp.delete(recursive: true);
      }
    },
  );

  test('late manual import survives shell assembly and metadata commit', () async {
    final temp = await Directory.systemTemp.createTemp(
      'csp-shell-manual-commit-',
    );
    final binding = CspJvmBinding(root: p.join(temp.path, 'csp'));
    final target = binding.directoryFor('demo');
    final shellArchive = Archive()
      ..addFile(ArchiveFile('classes.dex', 3, [100, 101, 120]))
      ..addFile(ArchiveFile('assets/test.guard', 1, [1]));
    final shellBytes = ZipEncoder().encode(shellArchive);
    final payloadBytes = ZipEncoder().encode(
      Archive()..addFile(ArchiveFile('classes.dex', 3, [100, 101, 120])),
    );
    final manualBytes = _jar('Manual.class');
    final manual = File(p.join(temp.path, 'manual.jar'));
    await manual.writeAsBytes(manualBytes);
    final blob = p.join(
      temp.path,
      'probe-cache',
      'jar',
      '${sha256.convert(shellBytes)}.jar',
    );
    final started = Completer<void>();
    final release = Completer<void>();
    final client = MockClient(
      (_) async => http.Response.bytes(shellBytes, 200),
    );
    final probe = CspJarProbe(
      root: temp.path,
      binding: binding,
      client: client,
      shellRuntimeInstalled: () => true,
      shellUnpack: ({required shellJar, required outJar}) async {
        await File(outJar).writeAsBytes(payloadBytes);
        return {'ok': true};
      },
      dexTranslate: ({required siteDir, required archive}) async => {
        'ok': false,
        'stage': 'fixture',
        'message': 'no JVM required',
      },
    );
    var phase = 'start';
    Future<CspProbeReport>? automatic;
    Future<JarInstallResult>? importing;
    try {
      await IOOverrides.runWithIOOverrides(() async {
        automatic = probe.materialize(
          AppConfig(
            sites: [
              Site(
                key: 'demo',
                name: 'Demo',
                type: 3,
                api: 'csp_AutoGuard',
                jar: 'https://fixture.invalid/shell.jar',
              ),
            ],
          ),
        );
        phase = 'waiting-shell-copy';
        await started.future;
        phase = 'manual-install';
        importing = JarIntake.install(
          sourcePath: manual.path,
          targetDir: target,
          siteKey: 'demo',
          className: 'Manual',
          manualOverride: true,
        );
        expect((await importing!).ok, isTrue);
        phase = 'manual-complete';
        release.complete();
        await automatic!;
        phase = 'automatic-complete';
      }, _CommitBarrierOverrides(blob, started, release));
      expect(
        await File(p.join(target, 'index.jar')).readAsBytes(),
        manualBytes,
      );
      final intake = JarIntake.intakeRecord(target)!;
      expect(intake['manualOverride'], isTrue);
      expect(intake['sourcePath'], p.normalize(manual.path));
      expect(intake['sourceSha256'], sha256.convert(manualBytes).toString());
      final manifest = jsonDecode(
        await File(p.join(target, 'manifest.json')).readAsString(),
      ) as Map;
      expect((manifest['config'] as Map)['className'], 'Manual');
      expect(CspJarProbe.recordFor(binding, 'demo'), isNull);
    } finally {
      // ignore: avoid_print
      print(
        'SHELL_RACE_PHASE $phase started=${started.isCompleted} release=${release.isCompleted}',
      );
      if (!release.isCompleted) release.complete();
      if (automatic != null) await automatic;
      if (importing != null) await importing;
      client.close();
      await temp.delete(recursive: true);
    }
  });

  test(
    'DEX shared-cache hashing keeps timers and injected callbacks on owner',
    () async {
      final temp = await Directory.systemTemp.createTemp('csp-dex-heartbeat-');
      final binding = CspJvmBinding(root: p.join(temp.path, 'csp'));
      final target = binding.directoryFor('demo');
      final archive = Archive()
        ..addFile(ArchiveFile('classes.dex', 3, [100, 101, 120]));
      final bytes = ZipEncoder().encode(archive);
      final client = MockClient((_) async => http.Response.bytes(bytes, 200));
      final overrides = _SlowReadOverrides(
        p.join(target, 'index.jar'),
        delayOpen: false,
      );
      final calls = <int>[];
      final caller = Isolate.current.hashCode;
      final revision = JarIntake.siteFilesRevision;
      final probe = CspJarProbe(
        root: temp.path,
        binding: binding,
        client: client,
        dexTranslate: ({required siteDir, required archive}) async {
          calls.add(Isolate.current.hashCode);
          return {
            'ok': false,
            'stage': 'fixture',
            'message': 'no JVM required',
          };
        },
      );
      try {
        final report = await IOOverrides.runWithIOOverrides(
          () => _responsive(
            () => probe.materialize(
              AppConfig(
                sites: [
                  Site(
                    key: 'demo',
                    name: 'Demo',
                    type: 3,
                    api: 'csp_Demo',
                    jar: 'https://fixture.invalid/dex.jar',
                  ),
                ],
              ),
            ),
          ),
          overrides,
        );
        expect(
          report.installed,
          1,
          reason: report.entries.map((entry) => entry.message).join('; '),
        );
        expect(calls, [caller]);
        expect(overrides.callerReads, isEmpty);
        expect(JarIntake.siteFilesRevision, greaterThan(revision));
        expect(await File(p.join(target, 'index.jar')).readAsBytes(), bytes);
      } finally {
        client.close();
        await temp.delete(recursive: true);
      }
    },
  );

  test('install static ZIP inspection never blocks caller timers', () async {
    final temp = await Directory.systemTemp.createTemp(
      'csp-inspection-heartbeat-',
    );
    final jar = File(p.join(temp.path, 'native.jar'));
    await jar.writeAsBytes(_jar('lib/arm64-v8a/libnative.so'));
    final overrides = _SlowReadOverrides(jar.path, delayOpen: true);
    final target = p.join(temp.path, 'installed');
    try {
      final result = await IOOverrides.runWithIOOverrides(
        () => _responsive(
          () => JarIntake.install(
            sourcePath: jar.path,
            targetDir: target,
            siteKey: 'native',
          ),
        ),
        overrides,
      );
      expect(result.ok, isFalse);
      expect(result.inspection?.verdict, JarVerdict.nativeLibrary);
      expect(await Directory(target).exists(), isFalse);
      expect(overrides.callerReads, isEmpty);
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
