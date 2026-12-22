/// Independent local translation settings. Never modifies settings.json or AI.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/subtitle_translation.dart';

class SubtitleTranslationSettingsStore {
  SubtitleTranslationSettingsStore({required this.path});
  final String path;
  SubtitleTranslationSettings settings = SubtitleTranslationSettings();
  String? error;
  bool _loaded = false, _readable = true;
  Future<void> _writes = Future.value();
  int _serial = 0;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final file = File(path);
      if (await file.exists()) {
        if (await file.length() > 262144) {
          throw const FormatException('too large');
        }
        settings = SubtitleTranslationSettings.fromJson(
          jsonDecode(await file.readAsString()),
        );
      }
      _loaded = true;
    } catch (_) {
      _loaded = true;
      _readable = false;
      error = '读取翻译设置失败；已保留原文件，未自动覆盖';
    }
  }

  Future<bool> save(SubtitleTranslationSettings next) {
    final result = Completer<bool>();
    _writes = _writes.then((_) async {
      await load();
      if (!_readable) {
        result.complete(false);
        return;
      }
      final file = File(path);
      final temporary = File(
        '$path.$pid.${DateTime.now().microsecondsSinceEpoch}.${++_serial}.part',
      );
      try {
        if (await FileSystemEntity.type(path, followLinks: false) ==
            FileSystemEntityType.link) {
          throw const FileSystemException('symlink refused');
        }
        final encoded = jsonEncode(next.toJson());
        if (next.services.length > 64 || utf8.encode(encoded).length > 262144) {
          throw const FormatException('translation settings limit');
        }
        await file.parent.create(recursive: true);
        await temporary.writeAsString(encoded, flush: true);
        await temporary.rename(path);
        settings = next;
        error = null;
        result.complete(true);
      } catch (_) {
        error = '保存翻译设置失败，请检查应用配置目录权限';
        result.complete(false);
      } finally {
        try {
          if (await temporary.exists()) await temporary.delete();
        } catch (_) {}
      }
    });
    return result.future;
  }
}
