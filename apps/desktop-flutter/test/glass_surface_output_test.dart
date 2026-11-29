import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'glass_surface_test.dart' as legacy;

String _functionBody(String source, String name) {
  final declaration = RegExp(
    '(?:Directory|String) $name'
    r'\([^)]*\)\s*(?:=>[^;]*;|\{)',
  ).firstMatch(source)!;
  final start = declaration.start;
  if (source.substring(declaration.start, declaration.end).contains('=>')) {
    return source.substring(start, declaration.end);
  }
  var depth = 1;
  var end = declaration.end;
  while (depth > 0) {
    switch (source[end++]) {
      case '{':
        depth++;
      case '}':
        depth--;
    }
  }
  return source.substring(start, end);
}

void main() {
  final source = File('test/glass_surface_test.dart').readAsStringSync();

  test(
    'resolver rejects normalized historical and symlink overlap before writing',
    () {
      final temp = Directory.systemTemp.createTempSync('glass-output-guard-');
      try {
        final history = Directory(
          p.join(temp.path, '.superpowers', 'sdd', 'history'),
        )..createSync(recursive: true);
        final alias = Link(p.join(temp.path, 'history-alias'))
          ..createSync(history.path);
        final cases = [
          history.path,
          p.relative(history.path, from: Directory.current.path),
          p.join(history.path, '..', 'history'),
          p.join(history.path, 'new-child'),
          temp.path,
          alias.path,
          p.join(alias.path, 'new-child'),
        ];
        final before =
            temp
                .listSync(recursive: true, followLinks: false)
                .map((entry) => entry.path)
                .toList()
              ..sort();
        for (final candidate in cases) {
          expect(
            () => legacy.resolveGlassSurfaceEvidenceRoot(
              candidate,
              historicalRoot: history,
            ),
            throwsArgumentError,
            reason: candidate,
          );
        }
        final after =
            temp
                .listSync(recursive: true, followLinks: false)
                .map((entry) => entry.path)
                .toList()
              ..sort();
        expect(after, before, reason: 'reject before any mkdir or write');
        final safe = p.join(temp.path, 'safe-output');
        final canonicalSafe = p.join(
          temp.resolveSymbolicLinksSync(),
          'safe-output',
        );
        final safeAlias = Link(p.join(temp.path, 'safe-alias'))
          ..createSync(temp.path);
        expect(
          legacy
              .resolveGlassSurfaceEvidenceRoot(safe, historicalRoot: history)
              .path,
          canonicalSafe,
        );
        expect(
          legacy
              .resolveGlassSurfaceEvidenceRoot(
                p.join(safeAlias.path, 'safe-output'),
                historicalRoot: history,
              )
              .path,
          canonicalSafe,
        );
        expect(
          Directory(safe).existsSync(),
          isFalse,
          reason: 'resolution is side effect free',
        );
        for (final empty in [null, '', '   ']) {
          expect(
            legacy
                .resolveGlassSurfaceEvidenceRoot(empty, historicalRoot: history)
                .path,
            p.normalize(p.absolute('../../.local/test-evidence/glass-surface')),
          );
        }
      } finally {
        temp.deleteSync(recursive: true);
      }
    },
  );

  test('every legacy output directory resolves from the isolated evidence root', () {
    for (final name in ['_captureDir', '_glowDir']) {
      final body = _functionBody(source, name);
      expect(
        body,
        contains('_evidenceRoot()'),
        reason:
            '$name must route PNG, probe and matrix writes into isolated evidence',
      );
      expect(
        body,
        isNot(contains('.superpowers')),
        reason: '$name must never create a historical output directory',
      );
    }
  });

  test(
    'source contract routes unset and blank overrides to the safe default',
    () {
      final root = _functionBody(source, '_evidenceRoot');
      expect(
        root,
        contains("Platform.environment['GLASS_SURFACE_EVIDENCE_DIR']"),
      );
      expect(root, contains('resolveGlassSurfaceEvidenceRoot'));
      final resolver = _functionBody(source, 'resolveGlassSurfaceEvidenceRoot');
      expect(resolver, contains("'../../.local/test-evidence/glass-surface'"));
      expect(resolver, contains('override.trim().isEmpty'));
    },
  );

  test(
    'baseline generation mode still writes through the isolated glow output',
    () {
      final path = _functionBody(source, '_glowCapturePath');
      expect(path, contains('_glowDir().path'));
      expect(path, contains("_glowBaselineMode ? 'before' : 'after'"));
      expect(path, isNot(contains('_historicalGlowDir')));
      final historyReferences = RegExp(r'_historicalGlowDir\(\)')
          .allMatches(source);
      expect(
        historyReferences,
        hasLength(4),
        reason: 'declaration, readonly overlap resolver, and two readonly image callers',
      );
    },
  );

  test('historical image reads use a distinct readonly baseline root', () {
    final reads = RegExp(
      r'_glowRead\(\s*tester,\s*([^;]*?)\);',
      dotAll: true,
    ).allMatches(source).toList();
    expect(reads, hasLength(2));
    for (final read in reads) {
      expect(read.group(1), contains('_historicalGlowDir()'));
      expect(read.group(1), isNot(contains('_glowDir()')));
    }
    final history = _functionBody(source, '_historicalGlowDir');
    expect(history, isNot(contains('createSync')));
    expect(history, isNot(contains('writeAs')));
  });
}
