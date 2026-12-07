import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/anime4k.dart';
import 'package:webhtv_pc/services/anime4k_service.dart';

class _ShaderBundle extends CachingAssetBundle {
  int loads = 0;
  bool fail = false;
  @override
  Future<ByteData> load(String key) async {
    loads++;
    if (fail) throw StateError('missing asset');
    final bytes = await File(key).readAsBytes();
    return ByteData.sublistView(bytes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late _ShaderBundle bundle;
  late Anime4kService service;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('webhtv-anime4k-test-');
    bundle = _ShaderBundle();
    service = Anime4kService(cacheDirectory: temp.path, bundle: bundle);
  });
  tearDown(() async => temp.delete(recursive: true));

  test('off does not load assets, clears only shader list', () async {
    final writes = <List<String>>[];
    expect(
      await service.apply(
        Anime4kPreset.off,
        writeShaders: (paths) async {
          writes.add(paths);
          return true;
        },
      ),
      isTrue,
    );
    expect(writes, [<String>[]]);
    expect(bundle.loads, 0);
  });

  test(
    'tier chains are fixed, bundled and cached bytes repair corruption',
    () async {
      expect(Anime4kPreset.performance.shaderFiles.length, 2);
      expect(Anime4kPreset.balanced.shaderFiles.length, 3);
      expect(Anime4kPreset.highQuality.shaderFiles.length, 3);
      for (final preset in Anime4kPreset.values.where(
        (p) => p != Anime4kPreset.off,
      )) {
        var written = <String>[];
        expect(
          await service.apply(
            preset,
            writeShaders: (paths) async {
              written = paths;
              return true;
            },
          ),
          isTrue,
        );
        expect(
          written.map((p) => p.split(Platform.pathSeparator).last),
          preset.shaderFiles,
        );
        for (var i = 0; i < written.length; i++) {
          final original = await File(
            'assets/shaders/anime4k/${preset.shaderFiles[i]}',
          ).readAsBytes();
          expect(await File(written[i]).readAsBytes(), original);
        }
        await File(written.first).writeAsString('corrupt');
        expect(
          await service.apply(preset, writeShaders: (_) async => true),
          isTrue,
        );
        expect(await File(written.first).length(), greaterThan(100));
      }
    },
  );

  test(
    'asset failure clears shaders and leaves caller playback running',
    () async {
      bundle.fail = true;
      final writes = <List<String>>[];
      expect(
        await service.apply(
          Anime4kPreset.balanced,
          writeShaders: (paths) async {
            writes.add(paths);
            return true;
          },
        ),
        isFalse,
      );
      expect(writes, [<String>[]]);
    },
  );

  test('failed native write and exceptions attempt a safe clear', () async {
    for (final throws in [false, true]) {
      final writes = <List<String>>[];
      expect(
        await service.apply(
          Anime4kPreset.performance,
          writeShaders: (paths) async {
            writes.add(paths);
            if (paths.isEmpty) return true;
            if (throws) throw StateError('unsupported shader backend');
            return false;
          },
        ),
        isFalse,
      );
      expect(writes.length, 2);
      expect(writes.last, isEmpty);
    }
  });

  test('shader writes verify the unescaped ordered path list', () async {
    final paths = ['/cache/a:dir/Anime4K_Clamp_Highlights.glsl'];
    String? written;
    expect(
      await writeAnime4kShaders(
        paths,
        windows: false,
        write: (value) async => written = value,
        read: () async => paths.single,
      ),
      isTrue,
    );
    expect(written, r'/cache/a\:dir/Anime4K_Clamp_Highlights.glsl');
    expect(
      await writeAnime4kShaders(
        paths,
        windows: false,
        write: (_) async {},
        read: () async => '',
      ),
      isFalse,
    );
    expect(
      await writeAnime4kShaders(
        const [],
        windows: false,
        write: (_) async {},
        read: () async => '',
      ),
      isTrue,
    );
  });

  test('Windows shader path list preserves directory backslashes', () async {
    final paths = [
      r'C:\Cache Dir\Anime4K_Clamp_Highlights.glsl',
      r'\\server\cache;dir\Anime4K_Restore_CNN_S.glsl',
    ];
    String? written;
    expect(
      await writeAnime4kShaders(
        paths,
        windows: true,
        write: (value) async => written = value,
        read: () async => written!.replaceAll(r'\;', ';'),
      ),
      isTrue,
    );
    expect(
      written,
      r'C:\Cache Dir\Anime4K_Clamp_Highlights.glsl;'
      r'\\server\cache\;dir\Anime4K_Restore_CNN_S.glsl',
    );
  });

  test('shader runtime errors are distinguished from network/audio errors', () {
    for (final message in [
      'Anime4K file missing',
      'Failed compiling shader',
      'user shader parse error',
      'Hook tried changing size of unscalable texture MAIN!',
      'Hook tried to align unresizable texture MAIN!',
      'Error: framebuffer completeness check failed (error=36054).',
      'Error: texture could not be created.',
      'Failed creating uniform buffer!',
    ]) {
      expect(isAnime4kShaderError(message), isTrue);
    }
    for (final message in [
      'HTTP error 404',
      'audio initialization failed',
      'gpu: suspected software renderer or indirect context',
      'vo: failed to configure output',
      '',
    ]) {
      expect(isAnime4kShaderError(message), isFalse);
    }
  });

  test('path list escapes separators and rejects non-preset or relative paths', () {
    expect(
      buildAnime4kShaderArgument([
        '/cache/a:dir/Anime4K_Clamp_Highlights.glsl',
      ], windows: false),
      r'/cache/a\:dir/Anime4K_Clamp_Highlights.glsl',
    );
    expect(
      () => buildAnime4kShaderArgument(['/tmp/unsafe.glsl'], windows: false),
      throwsArgumentError,
    );
    expect(
      () => buildAnime4kShaderArgument([
        'relative/Anime4K_Clamp_Highlights.glsl',
      ], windows: false),
      throwsArgumentError,
    );
    expect(buildAnime4kShaderArgument([], windows: true), '');
  });
}
