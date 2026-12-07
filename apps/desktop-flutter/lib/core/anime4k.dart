import 'package:path/path.dart' as p;

/// Anime4K v4.0.1 MIT shaders; this is a fixed allowlist, not a shader loader UI.
enum Anime4kPreset {
  off('off', '关闭', []),
  performance('performance', '性能', [
    'Anime4K_Clamp_Highlights.glsl',
    'Anime4K_Restore_CNN_S.glsl',
  ]),
  balanced('balanced', '均衡', [
    'Anime4K_Clamp_Highlights.glsl',
    'Anime4K_Restore_CNN_M.glsl',
    'Anime4K_Upscale_CNN_x2_S.glsl',
  ]),
  highQuality('highQuality', '高画质', [
    'Anime4K_Clamp_Highlights.glsl',
    'Anime4K_Restore_CNN_VL.glsl',
    'Anime4K_Upscale_CNN_x2_M.glsl',
  ]);

  const Anime4kPreset(this.id, this.label, this.shaderFiles);
  final String id;
  final String label;
  final List<String> shaderFiles;

  static Anime4kPreset fromId(Object? value) =>
      values.firstWhere((preset) => preset.id == value, orElse: () => off);
}

// Official bloc97/Anime4K v4.0.1 release ZIP bytes (including Clamp's CRLF).
const anime4kShaderDigests = <String, String>{
  'Anime4K_Clamp_Highlights.glsl':
      '8c5fb67c76bed3021f8a27b050c3b97a6ac1b284f9ce91c04189015c354c0217',
  'Anime4K_Restore_CNN_S.glsl':
      '97c24dc370ab300c108bfaa09db7f175aeff343674842c299cf3940a3d330427',
  'Anime4K_Restore_CNN_M.glsl':
      '67ea3ed26539e8de3b7d307688535d2ff17e8d147e11dda0247da7770dbecf41',
  'Anime4K_Restore_CNN_VL.glsl':
      '35036722733305cd4d4e57660b883bbe2569ba2914033c254327107d7b77e35e',
  'Anime4K_Upscale_CNN_x2_S.glsl':
      '4c53ec2e287908f7ee7bcb266b0170421626d663576468b7d7dafc62962649a4',
  'Anime4K_Upscale_CNN_x2_M.glsl':
      '716e02098a68f0d648761f2b96b4dd139e1cb09b174bb369fca3aa34328fff7e',
};

String buildAnime4kShaderArgument(List<String> paths, {required bool windows}) {
  final context = windows ? p.windows : p.posix;
  final separator = windows ? ';' : ':';
  for (final path in paths) {
    if (!context.isAbsolute(path) ||
        !anime4kShaderDigests.containsKey(context.basename(path)) ||
        path.contains(RegExp(r'[\x00\r\n]'))) {
      throw ArgumentError.value(path, 'paths', '仅允许内置 Anime4K 文件的绝对路径');
    }
  }
  return paths
      .map(
        (path) => path
            .replaceAll(r'\', r'\\')
            .replaceAll(separator, r'\' + separator),
      )
      .join(separator);
}

Future<bool> writeAnime4kShaders(
  List<String> paths, {
  required bool windows,
  required Future<void> Function(String) write,
  required Future<String> Function() read,
}) async {
  try {
    final argument = buildAnime4kShaderArgument(paths, windows: windows);
    await write(argument);
    // mpv prints an unescaped list even when the input used escaped separators.
    return await read() == paths.join(windows ? ';' : ':');
  } catch (_) {
    return false;
  }
}

bool isAnime4kShaderError(String message) => RegExp(
  r'anime4k|user.?shader|shader.*(fail|error)|(fail|error).*shader|'
  r'hook tried (changing size of unscalable|to align unresizable) texture|'
  r'error: (framebuffer completeness check failed|texture could not be created)|'
  r'failed creating uniform buffer!',
  caseSensitive: false,
).hasMatch(message);
