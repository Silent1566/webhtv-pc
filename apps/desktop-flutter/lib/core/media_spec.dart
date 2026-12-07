enum MediaSpecKind {
  resolution,
  videoCodec,
  dynamicRange,
  audioCodec,
  channels,
  audioFeature,
}

class MediaSpecBadge {
  const MediaSpecBadge(this.kind, this.label);

  final MediaSpecKind kind;
  final String label;
}

final _sourceRules = <MediaSpecKind, Map<String, String>>{
  MediaSpecKind.resolution: {
    '8K': r'8k|4320p',
    '4K': r'4k|2160p',
    '1440p': r'1440p|qhd',
    '2K': r'2k',
    '1080p': r'1080p|fhd',
    '1080i': r'1080i',
    '720p': r'720p',
    '480p': r'480p',
  },
  MediaSpecKind.videoCodec: {
    'AV1': r'av1|av01',
    'HEVC': r'hevc|h[. _-]?265|x265|hvc1|hev1',
    'H.264': r'avc|avc1|h[. _-]?264|x264',
    'VP9': r'vp9|vp09',
  },
  MediaSpecKind.dynamicRange: {
    'Dolby Vision': r'dolby[. _-]?vision|dovi|dv|杜比视界',
    'HDR10+': r'hdr10\+',
    'HDR10': r'hdr10',
    'HDR': r'hdr',
    'HLG': r'hlg',
  },
  MediaSpecKind.audioCodec: {
    'TrueHD': r'true[. _-]?hd',
    'DTS-HD': r'dts[. _-]?hd',
    'DTS': r'dts',
    'E-AC-3': r'e[. _-]?ac[. _-]?3|ddp|dd\+',
    'AC-3': r'ac[. _-]?3',
    'AAC': r'aac',
    'FLAC': r'flac',
    'Opus': r'opus',
    'MP3': r'mp3',
  },
  MediaSpecKind.channels: {
    '7.1': r'7\.1',
    '5.1': r'5\.1',
    '双声道': r'stereo|2\.0|双声道',
    '单声道': r'mono|1\.0|单声道',
  },
  MediaSpecKind.audioFeature: {'Atmos': r'atmos|杜比全景声'},
};

final _compiledSourceRules = {
  for (final group in _sourceRules.entries)
    group.key: {
      for (final rule in group.value.entries)
        rule.key: RegExp(
          '(?:^|[^a-z0-9])(?:${rule.value})(?![a-z0-9])',
          caseSensitive: false,
        ),
    },
};

/// Source claims only, ordered from specific text to fallback remarks.
/// Inputs must be descriptive text, not full URLs or HTML.
List<MediaSpecBadge> parseSourceMediaSpecs(Iterable<String?> sources) {
  final texts = sources
      .take(8)
      .map((s) => (s ?? '').substring(0, (s ?? '').length.clamp(0, 1024)))
      .toList(growable: false);
  final badges = <MediaSpecBadge>[];
  for (final group in _compiledSourceRules.entries) {
    String? label;
    for (final text in texts) {
      for (final rule in group.value.entries) {
        if (!rule.value.hasMatch(text)) continue;
        label = rule.key;
        break;
      }
      if (label != null) break;
    }
    if (label != null) badges.add(MediaSpecBadge(group.key, label));
  }
  return badges;
}

/// Reads the filename locally; authority, query, and fragment never add claims.
String mediaSpecFilename(String? url) {
  if (url == null || url.length > 8192) return '';
  try {
    final rawPath = url.split(RegExp(r'[?#]')).first;
    if (RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(rawPath)) return '';
    final uri = Uri.tryParse(url);
    if (uri == null || !const {'http', 'https', 'file'}.contains(uri.scheme)) {
      return '';
    }
    return uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
  } on FormatException {
    return '';
  }
}

List<MediaSpecBadge> measuredMediaSpecs({
  int? width,
  int? height,
  String? videoCodec,
  String? audioCodec,
  String? channels,
}) {
  final video = _videoCodecNames[_codecKey(videoCodec)];
  final audio = _audioCodecNames[_codecKey(audioCodec)];
  final channel = _channelLabel(channels);
  return [
    if (width != null && height != null && width > 0 && height > 0)
      MediaSpecBadge(MediaSpecKind.resolution, '$width×$height'),
    if (video != null) MediaSpecBadge(MediaSpecKind.videoCodec, video),
    if (audio != null) MediaSpecBadge(MediaSpecKind.audioCodec, audio),
    if (channel != null) MediaSpecBadge(MediaSpecKind.channels, channel),
  ];
}

String _codecKey(String? value) =>
    (value ?? '').trim().toLowerCase().replaceAll(RegExp(r'[. _-]'), '');

const _videoCodecNames = {
  'h264': 'H.264',
  'avc': 'H.264',
  'avc1': 'H.264',
  'h265': 'HEVC',
  'hevc': 'HEVC',
  'hvc1': 'HEVC',
  'hev1': 'HEVC',
  'av1': 'AV1',
  'av01': 'AV1',
  'vp9': 'VP9',
  'vp09': 'VP9',
  'vp8': 'VP8',
  'mpeg2video': 'MPEG-2',
  'mpeg4': 'MPEG-4',
};

const _audioCodecNames = {
  'aac': 'AAC',
  'ac3': 'AC-3',
  'eac3': 'E-AC-3',
  'dts': 'DTS',
  'truehd': 'TrueHD',
  'flac': 'FLAC',
  'opus': 'Opus',
  'mp3': 'MP3',
  'vorbis': 'Vorbis',
  'alac': 'ALAC',
};

String? _channelLabel(String? value) {
  final normalized = (value ?? '').trim().toLowerCase();
  if (RegExp(r'^7\.1(?:\([^)]*\))?$').hasMatch(normalized)) return '7.1';
  if (RegExp(r'^5\.1(?:\([^)]*\))?$').hasMatch(normalized)) return '5.1';
  if (const {'stereo', '2.0', '2 channels', '双声道'}.contains(normalized)) {
    return '双声道';
  }
  if (const {'mono', '1.0', '1 channel', '单声道'}.contains(normalized)) {
    return '单声道';
  }
  return null;
}
