import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const visualCjkFamily = 'LibraryVisualCJK';
const visualManifestPath = 'tool/library_quality/visual_environment.json';

Future<ByteData> _verifiedFont(String name, File file, Object? expected) async {
  if (!await file.exists()) {
    throw StateError('$name font is missing: ${file.path}');
  }
  final bytes = await file.readAsBytes();
  final actual = sha256.convert(bytes).toString();
  if (actual != expected) {
    throw StateError(
      '$name font SHA-256 mismatch at ${file.path}: expected $expected, got $actual',
    );
  }
  return ByteData.sublistView(bytes);
}

Future<void> loadVisualEnvironment() async {
  final manifest = jsonDecode(
    await File(visualManifestPath).readAsString(),
  ) as Map<String, dynamic>;
  if (Platform.operatingSystem != manifest['platform']) {
    throw StateError(
      'Library goldens require ${manifest['platform']}, got ${Platform.operatingSystem}',
    );
  }
  final sdk = Platform.environment['FLUTTER_ROOT'];
  if (sdk == null || sdk.isEmpty) {
    throw StateError(
      'FLUTTER_ROOT is missing; run this fixture with the pinned flutter test runner',
    );
  }
  final versionPath = p.join(sdk, 'bin/cache/flutter.version.json');
  final version = jsonDecode(
    await File(versionPath).readAsString(),
  ) as Map<String, dynamic>;
  final flutter = manifest['flutter'] as Map<String, dynamic>;
  for (final entry in flutter.entries) {
    final actual = version[entry.key];
    if (actual != entry.value) {
      throw StateError(
        'Flutter ${entry.key} mismatch at $versionPath: expected ${entry.value}, got $actual',
      );
    }
  }
  final cjk = manifest['cjkFont'] as Map<String, dynamic>;
  final icons = manifest['materialIcons'] as Map<String, dynamic>;
  final cjkBytes = await _verifiedFont(
    'CJK',
    File(Platform.environment['LIBRARY_CJK_FONT'] ?? cjk['path'] as String),
    cjk['sha256'],
  );
  final iconBytes = await _verifiedFont(
    'MaterialIcons',
    File(p.join(sdk, icons['path'] as String)),
    icons['sha256'],
  );
  for (final (family, bytes) in [
    (visualCjkFamily, cjkBytes),
    ('MaterialIcons', iconBytes),
  ]) {
    final loader = FontLoader(family)..addFont(Future.value(bytes));
    await loader.load();
  }
}
