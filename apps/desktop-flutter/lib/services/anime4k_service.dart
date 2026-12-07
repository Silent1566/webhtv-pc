import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/anime4k.dart';

typedef Anime4kShaderWriter = Future<bool> Function(List<String> paths);

/// Materializes only bundled, checksum-verified shaders; never downloads at play time.
class Anime4kService {
  Anime4kService({required this.cacheDirectory, AssetBundle? bundle})
    : _bundle = bundle ?? rootBundle;

  final String cacheDirectory;
  final AssetBundle _bundle;
  String? lastError;

  Future<bool> apply(
    Anime4kPreset preset, {
    required Anime4kShaderWriter writeShaders,
  }) async {
    lastError = null;
    try {
      final paths = <String>[];
      for (final filename in preset.shaderFiles) {
        paths.add(await _materialize(filename));
      }
      if (await writeShaders(paths)) return true;
      lastError = '当前渲染器未接受 Anime4K 着色器';
    } catch (error) {
      lastError = error.toString();
    }
    try {
      await writeShaders(const []);
    } catch (_) {
      // An unavailable/disposed backend cannot be cleared, but must not stop playback.
    }
    return false;
  }

  Future<String> _materialize(String filename) async {
    final expected = anime4kShaderDigests[filename]!;
    final file = File(p.join(cacheDirectory, 'anime4k-v4.0.1', filename));
    if (await file.exists() &&
        sha256.convert(await file.readAsBytes()).toString() == expected) {
      return file.path;
    }
    final asset = await _bundle.load('assets/shaders/anime4k/$filename');
    final bytes = asset.buffer.asUint8List(
      asset.offsetInBytes,
      asset.lengthInBytes,
    );
    if (sha256.convert(bytes).toString() != expected) {
      throw StateError('Anime4K 资源校验失败：$filename');
    }
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }
}
