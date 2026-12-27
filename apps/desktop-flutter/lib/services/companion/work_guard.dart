import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'playback.dart';

/// 本机按作品记忆防剧透开关。目录由调用方提供，不解析用户配置。
final class WorkGuard {
  WorkGuard(Directory directory)
    : _file = File(path.join(directory.path, 'work_guard.json'));

  final File _file;
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  static final _spaces = RegExp(r'\s+');
  static final _nonWord = RegExp(r'[^\p{L}\p{N}]', unicode: true);
  static const _placeholders = {
    '', '当前影片', '当前视频', '未知', '未知名称', '未知影片', '未知视频',
    '未知电影', '未知片名', '未知标题', '未知剧集', '未知作品', '未命名',
    '无标题', '暂无片名', 'unknown', 'unknowntitle', 'unknownname', 'untitled',
  };

  // mediaKey 包含季集；这里有有效 TMDB ID 时连标题和年份也不参与。
  static String? _key(CompanionPlayback p) {
    final id = p.tmdbId;
    final List<Object?> work;
    if (id != null && id > 0) {
      work = [p.isTv, 'tmdb', id];
    } else {
      final title = p.title.trim().toLowerCase().replaceAll(_spaces, ' ');
      if (_placeholders.contains(title.replaceAll(_nonWord, ''))) return null;
      work = [p.isTv, 'title', title, (p.year ?? 0) > 0 ? p.year : null];
    }
    return sha256.convert(utf8.encode(jsonEncode(work))).toString();
  }

  // 损坏的数据可在下次保存时重建；I/O 失败则拒绝覆盖原文件。
  Map<String, bool>? _load() {
    try {
      final type = FileSystemEntity.typeSync(_file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return {};
      if (type != FileSystemEntityType.file) return null;
      final data = jsonDecode(utf8.decode(_file.readAsBytesSync()));
      if (data is! Map<String, dynamic>) return {};
      return {
        for (final entry in data.entries)
          if (_hash.hasMatch(entry.key) && entry.value is bool)
            entry.key: entry.value as bool,
      };
    } on FormatException {
      return {};
    } on FileSystemException {
      return null;
    }
  }

  bool read(CompanionPlayback p) {
    final key = _key(p);
    return key != null && _load()?[key] == true;
  }

  bool save(CompanionPlayback p, bool enabled) {
    final key = _key(p);
    if (key == null) return false;
    final values = _load();
    if (values == null) return false;
    values[key] = enabled;

    try {
      _file.parent.createSync(recursive: true);
      final temp = File(
        '${_file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
      )..createSync(exclusive: true);
      try {
        temp.writeAsStringSync(jsonEncode(values), flush: true);
        temp.renameSync(_file.path);
        return true;
      } on FileSystemException {
        temp.deleteSync();
        rethrow;
      }
    } on FileSystemException {
      return false;
    }
  }
}
