/// 弹幕外部字体管理（对齐安卓 `player/danmaku/DanmakuFonts.java`）。
///
/// 职责：
/// - 扫描受管目录 `danmaku_fonts/` 下的 `.ttf`/`.otf`/`.ttc` 字体；
/// - 校验字体文件魔数与体积上限，防止把损坏文件或非字体文件载入渲染器；
/// - 导入用户选择的本地字体（净化文件名、内容一致则去重、不同则自动编号）；
/// - 通过 Flutter [FontLoader] 动态注册字体家族，按 `(key, mtime, length)` 缓存，
///   避免每帧读盘；缺失或损坏时静默回退到系统默认字体（返回 `null`）。
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// 允许的字体扩展名（小写）。
const Set<String> kDanmakuFontExtensions = {'.ttf', '.otf', '.ttc'};

/// 单个字体文件大小上限（50 MiB）。
const int kMaxDanmakuFontBytes = 50 * 1024 * 1024;

/// 一条已导入的弹幕字体。
class DanmakuFontEntry {
  const DanmakuFontEntry({
    required this.key,
    required this.displayName,
    required this.path,
    required this.byteLength,
  });

  /// 持久化键（受管目录内的文件名）。
  final String key;

  /// 去掉扩展名后的展示名。
  final String displayName;

  /// 受管目录内的绝对路径。
  final String path;

  final int byteLength;

  @override
  bool operator ==(Object other) =>
      other is DanmakuFontEntry &&
      other.key == key &&
      other.displayName == displayName &&
      other.path == path &&
      other.byteLength == byteLength;

  @override
  int get hashCode => Object.hash(key, displayName, path, byteLength);

  @override
  String toString() => 'DanmakuFontEntry($key, $byteLength bytes)';
}

/// 字体注册回调（默认走 Flutter [FontLoader]，测试可注入内存桩）。
typedef DanmakuFontRegistrar =
    Future<void> Function(String family, Uint8List bytes);

/// 弹幕外部字体服务。
class DanmakuFontService {
  DanmakuFontService({
    required this.directoryPath,
    DanmakuFontRegistrar? registrar,
    this.maxBytes = kMaxDanmakuFontBytes,
  }) : _registrar = registrar ?? _defaultRegistrar;

  final String directoryPath;
  final DanmakuFontRegistrar _registrar;
  final int maxBytes;

  /// 缓存：key -> (mtimeMs, length, familyName)。
  final Map<String, ({int mtimeMs, int length, String family})> _loaded = {};
  int _loadCounter = 0;

  static Future<void> _defaultRegistrar(String family, Uint8List bytes) async {
    final loader = FontLoader(family);
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }

  /// 校验是否为常见 OpenType / TrueType / TTC 字体头。
  static bool isValidFontHeader(Uint8List bytes) {
    if (bytes.length < 4) return false;
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    final b3 = bytes[3];
    // TrueType: 0x00 0x01 0x00 0x00
    if (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) return true;
    // Apple TrueType: 'true'
    if (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) return true;
    // OpenType CFF: 'OTTO'
    if (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F) return true;
    // TrueType Collection: 'ttcf'
    if (b0 == 0x74 && b1 == 0x74 && b2 == 0x63 && b3 == 0x66) return true;
    return false;
  }

  /// 同步列出受管目录内所有有效字体（按展示名升序），供 UI 首帧直接展示。
  List<DanmakuFontEntry> listFontsSync() {
    final dir = Directory(directoryPath);
    if (!dir.existsSync()) return const [];
    final entries = <DanmakuFontEntry>[];
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final ext = p.extension(name).toLowerCase();
        if (!kDanmakuFontExtensions.contains(ext)) continue;
        try {
          final stat = entity.statSync();
          if (stat.size <= 0 || stat.size > maxBytes) continue;
          entries.add(
            DanmakuFontEntry(
              key: name,
              displayName: p.basenameWithoutExtension(name),
              path: entity.path,
              byteLength: stat.size,
            ),
          );
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      return const [];
    }
    entries.sort(
      (a, b) =>
          a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
    );
    return List.unmodifiable(entries);
  }

  /// 列出受管目录内所有有效字体（按展示名升序）。
  Future<List<DanmakuFontEntry>> listFonts() async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) return const [];
    final entries = <DanmakuFontEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      final ext = p.extension(name).toLowerCase();
      if (!kDanmakuFontExtensions.contains(ext)) continue;
      try {
        final stat = await entity.stat();
        if (stat.size <= 0 || stat.size > maxBytes) continue;
        entries.add(
          DanmakuFontEntry(
            key: name,
            displayName: p.basenameWithoutExtension(name),
            path: entity.path,
            byteLength: stat.size,
          ),
        );
      } catch (_) {
        continue;
      }
    }
    entries.sort(
      (a, b) =>
          a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
    );
    return List.unmodifiable(entries);
  }

  /// 从本地路径导入字体文件到受管目录。
  ///
  /// 校验扩展名、体积与字体头；若受管目录内已有完全相同内容的字体则直接复用。
  Future<DanmakuFontEntry> importFont(String sourcePath) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw const FormatException('字体文件不存在');
    }
    final rawName = p.basename(sourcePath);
    final ext = p.extension(rawName).toLowerCase();
    if (!kDanmakuFontExtensions.contains(ext)) {
      throw const FormatException('仅支持 .ttf、.otf、.ttc 字体文件');
    }
    final stat = await source.stat();
    if (stat.size <= 0) {
      throw const FormatException('字体文件为空');
    }
    if (stat.size > maxBytes) {
      throw FormatException('字体文件超过上限（${maxBytes ~/ (1024 * 1024)} MB）');
    }
    final bytes = await source.readAsBytes();
    if (!isValidFontHeader(bytes)) {
      throw const FormatException('不是有效的 TrueType/OpenType 字体文件');
    }

    final dir = Directory(directoryPath);
    await dir.create(recursive: true);

    final digest = sha256.convert(bytes).toString();
    final existing = await listFonts();
    for (final entry in existing) {
      if (entry.byteLength != bytes.length) continue;
      try {
        final existingBytes = await File(entry.path).readAsBytes();
        if (sha256.convert(existingBytes).toString() == digest) {
          return entry;
        }
      } catch (_) {
        continue;
      }
    }

    final base = _sanitizeBaseName(p.basenameWithoutExtension(rawName));
    var candidate = '$base$ext';
    var suffix = 2;
    while (await File(p.join(directoryPath, candidate)).exists()) {
      candidate = '${base}_$suffix$ext';
      suffix++;
    }
    final targetPath = p.join(directoryPath, candidate);
    await File(targetPath).writeAsBytes(bytes, flush: true);
    return DanmakuFontEntry(
      key: candidate,
      displayName: p.basenameWithoutExtension(candidate),
      path: targetPath,
      byteLength: bytes.length,
    );
  }

  /// 删除受管目录内的指定字体；返回是否真的删除了文件。
  Future<bool> deleteFont(String key) async {
    final file = _resolveSafeFile(key);
    if (file == null) return false;
    _loaded.remove(key);
    if (!await file.exists()) return false;
    await file.delete();
    return true;
  }

  /// 确保 [key] 对应的字体已注册到 Flutter 引擎并返回可用 `fontFamily`。
  ///
  /// [key] 为空、文件缺失、越界或头校验失败时返回 `null`（回退系统默认字体）。
  Future<String?> ensureLoaded(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return null;
    final file = _resolveSafeFile(trimmed);
    if (file == null) return null;
    try {
      if (!await file.exists()) {
        _loaded.remove(trimmed);
        return null;
      }
      final stat = await file.stat();
      if (stat.size <= 0 || stat.size > maxBytes) {
        _loaded.remove(trimmed);
        return null;
      }
      final mtimeMs = stat.modified.millisecondsSinceEpoch;
      final cached = _loaded[trimmed];
      if (cached != null &&
          cached.mtimeMs == mtimeMs &&
          cached.length == stat.size) {
        return cached.family;
      }
      final bytes = await file.readAsBytes();
      if (!isValidFontHeader(bytes)) {
        _loaded.remove(trimmed);
        return null;
      }
      _loadCounter++;
      final family = 'webhtv_danmaku_font_$_loadCounter';
      await _registrar(family, bytes);
      _loaded[trimmed] = (
        mtimeMs: mtimeMs,
        length: stat.size,
        family: family,
      );
      return family;
    } catch (_) {
      _loaded.remove(trimmed);
      return null;
    }
  }

  /// 同步读取已加载缓存的家族名（尚未加载则返回 null）。
  String? cachedFamilyFor(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return null;
    return _loaded[trimmed]?.family;
  }

  File? _resolveSafeFile(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains('/') ||
        trimmed.contains(r'\') ||
        trimmed == '.' ||
        trimmed == '..' ||
        trimmed.contains('..')) {
      return null;
    }
    final resolvedDir = p.normalize(directoryPath);
    final resolvedFile = p.normalize(p.join(resolvedDir, trimmed));
    if (!p.isWithin(resolvedDir, resolvedFile)) return null;
    return File(resolvedFile);
  }

  static String _sanitizeBaseName(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'danmaku_font';
    }
    return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
  }
}
