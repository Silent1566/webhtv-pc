/// 跨通道同步协调器（对齐 Android `SyncCoordinator`）。
///
/// 统一串行化 WebDAV 与 LAN Mesh 的读写任务，提供：
/// - 通道级可重入 `applying` 标记（防止同步落库触发本地变更回声）；
/// - 进程内单车道 FIFO 串行调度（互不踩踏、单次异常不污染后续任务）；
/// - 私有状态目录 `.sync-lock` 互斥锁（防止并发同步损坏状态文件）。
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

final class SyncBusyException implements Exception {
  const SyncBusyException([this.message = 'Another sync run is active']);
  final String message;

  @override
  String toString() => 'SyncBusyException: $message';
}

final class SyncCoordinator {
  SyncCoordinator._();

  static const String channelWebDav = 'webdav';
  static const String channelLanMesh = 'lanmesh';

  static final Map<String, int> _applying = <String, int>{};
  static Future<void> _serialTail = Future<void>.value();
  static final Set<String> _activeLocks = <String>{};

  static bool isApplying(String channel) => (_applying[channel] ?? 0) > 0;

  static bool get isAnyApplying => _applying.values.any((count) => count > 0);

  static Future<T> applying<T>(
    String channel,
    Future<T> Function() operation,
  ) async {
    _applying[channel] = (_applying[channel] ?? 0) + 1;
    try {
      return await operation();
    } finally {
      final remaining = (_applying[channel] ?? 1) - 1;
      if (remaining <= 0) {
        _applying.remove(channel);
      } else {
        _applying[channel] = remaining;
      }
    }
  }

  static Future<T> serialize<T>(Future<T> Function() operation) {
    final completer = Completer<T>();
    final previous = _serialTail;
    final next = previous.catchError((_) {}).then((_) async {
      try {
        final value = await operation();
        completer.complete(value);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    _serialTail = next.catchError((_) {});
    return completer.future;
  }

  static Future<T> exclusive<T>(
    Directory directory,
    Future<T> Function() operation, {
    bool waitForLock = false,
  }) async {
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    final canonical = p.normalize(directory.absolute.path);
    if (_activeLocks.contains(canonical)) {
      throw const SyncBusyException();
    }
    final lockFile = File(p.join(canonical, '.sync-lock'));
    RandomAccessFile? handle;
    var locked = false;
    _activeLocks.add(canonical);
    try {
      handle = await lockFile.open(mode: FileMode.write);
      try {
        await handle.lock(
          waitForLock ? FileLock.blockingExclusive : FileLock.exclusive,
        );
        locked = true;
      } on FileSystemException catch (_) {
        throw const SyncBusyException();
      }
      return await operation();
    } finally {
      if (handle != null) {
        if (locked) {
          try {
            await handle.unlock();
          } catch (_) {}
        }
        try {
          await handle.close();
        } catch (_) {}
      }
      _activeLocks.remove(canonical);
    }
  }

  static void replaceFileSync(File source, File target) {
    if (!target.parent.existsSync()) {
      target.parent.createSync(recursive: true);
    }
    try {
      source.renameSync(target.path);
    } on FileSystemException catch (_) {
      if (!Platform.isWindows || !target.existsSync()) rethrow;
      target.deleteSync();
      source.renameSync(target.path);
    }
  }
}
