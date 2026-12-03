import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'poster_image.dart';

/// 从已解码的 provider 导出启动图片；每个等待者独立超时，原生导出按图片共享。
class HomeHeroStartupImageEncoder {
  final Set<_StartupImageWaiter> _pending = {};
  final Set<_StartupImageExport> _exports = {};
  static const _maxResults = 12;
  static const _maxResultBytes = 6 * 1024 * 1024;
  static const _maxRetainedBytes = 18 * 1024 * 1024;
  int _retainedBytes = 0;
  int _generation = 0;
  bool _disposed = false;

  Future<Uint8List?> encode(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 4),
  }) {
    if (_disposed) return Future.value(null);
    final waiter = _StartupImageWaiter();
    _pending.add(waiter);
    waiter.timer = Timer(timeout, () => _finish(waiter, null));
    try {
      final requestHeaders = headers == null
          ? null
          : Map<String, String>.unmodifiable(headers);
      final canonical = [
        for (final entry in requestHeaders?.entries ??
            <MapEntry<String, String>>[])
          [entry.key.toLowerCase(), entry.value],
      ]..sort((a, b) {
          final name = a[0].compareTo(b[0]);
          return name == 0 ? a[1].compareTo(b[1]) : name;
        });
      final key = jsonEncode([_generation, url, canonical]);
      final stream = posterImageProvider(
        url,
        headers: requestHeaders,
      ).resolve(ImageConfiguration.empty);
      var takingFrame = false;
      final listener = ImageStreamListener(
        (info, _) {
          if (takingFrame || waiter.done.isCompleted) {
            info.dispose();
            return;
          }
          takingFrame = true;
          waiter.detach?.call();
          waiter.detach = null;
          _share(key, waiter, info);
        },
        onError: (Object error, StackTrace? stack) => _finish(waiter, null),
        reportErrors: false,
      );
      waiter.detach = () => stream.removeListener(listener);
      stream.addListener(listener);
    } catch (_) {
      _finish(waiter, null);
    }
    return waiter.done.future;
  }

  void _share(String key, _StartupImageWaiter waiter, ImageInfo info) {
    _StartupImageExport? shared;
    for (final export in _exports) {
      if (export.key == key && export.frame.image.isCloneOf(info.image)) {
        shared = export;
        break;
      }
    }
    if (shared != null) {
      info.dispose();
      final bytes = shared.bytes;
      if (bytes != null) {
        _exports.remove(shared);
        _exports.add(shared);
        _finish(waiter, bytes);
        return;
      }
      waiter.export = shared;
      shared.waiters.add(waiter);
      return;
    }
    final export = _StartupImageExport(key, _generation, info);
    _exports.add(export);
    waiter.export = export;
    export.waiters.add(waiter);
    unawaited(_encode(export));
  }

  Future<void> _encode(_StartupImageExport export) async {
    Uint8List? result;
    try {
      final data = await export.frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (data != null && data.lengthInBytes > 0) {
        result = data.buffer
            .asUint8List(data.offsetInBytes, data.lengthInBytes)
            .asUnmodifiableView();
      }
    } catch (_) {
      result = null;
    }
    if (!_disposed &&
        export.generation == _generation &&
        _exports.contains(export) &&
        export.waiters.isNotEmpty &&
        result != null) {
      export.bytes = result;
      _retainedBytes += result.length;
      for (final waiter in export.waiters.toList()) {
        _finish(waiter, result);
      }
      if (result.length > _maxResultBytes) _discard(export);
      _trim();
    } else {
      _discard(export);
      for (final waiter in export.waiters.toList()) {
        _finish(waiter, null);
      }
    }
    export.running = false;
    if (!_exports.contains(export)) export.frame.dispose();
  }

  void _finish(_StartupImageWaiter waiter, Uint8List? bytes) {
    if (waiter.done.isCompleted) return;
    waiter.timer?.cancel();
    waiter.timer = null;
    waiter.detach?.call();
    waiter.detach = null;
    _pending.remove(waiter);
    final export = waiter.export;
    waiter.export = null;
    if (export != null) {
      export.waiters.remove(waiter);
      if (export.waiters.isEmpty && export.bytes == null) _discard(export);
    }
    waiter.done.complete(bytes);
  }

  void _discard(_StartupImageExport export) {
    if (!_exports.remove(export)) return;
    _retainedBytes -= export.bytes?.length ?? 0;
    if (!export.running) export.frame.dispose();
  }

  void _trim() {
    final results = _exports.where((export) => export.bytes != null).toList();
    var remaining = results.length;
    for (final export in results) {
      if (remaining <= _maxResults && _retainedBytes <= _maxRetainedBytes) {
        break;
      }
      _discard(export);
      remaining--;
    }
  }

  void clear() {
    ++_generation;
    for (final waiter in _pending.toList()) {
      _finish(waiter, null);
    }
    for (final export in _exports.toList()) {
      _discard(export);
    }
  }

  void dispose() {
    _disposed = true;
    clear();
  }
}

class _StartupImageWaiter {
  final done = Completer<Uint8List?>();
  Timer? timer;
  void Function()? detach;
  _StartupImageExport? export;
}

class _StartupImageExport {
  _StartupImageExport(this.key, this.generation, this.frame);
  final String key;
  final int generation;
  final ImageInfo frame;
  final Set<_StartupImageWaiter> waiters = {};
  Uint8List? bytes;
  bool running = true;
}
