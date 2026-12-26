import 'dart:collection';

import 'episode_label.dart';
import 'protocol.dart';
import 'tmdb_title.dart' show isAncillaryEpisode;

export 'episode_label.dart' show EpisodeFileSize;

/// 提取综艺播出日期（`YYYY-MM-DD`）；忽略目录前缀，存在多个不同日期或无效日期返回空串。
String episodeAirDate(String name) {
  final slash = mathMaxIndex(name.lastIndexOf('/'), name.lastIndexOf(r'\'));
  final fileName = slash >= 0 ? name.substring(slash + 1) : name;
  final text = episodeSourceText(fileName);
  final dates = <String>{};
  for (final match in _airDatePattern.allMatches(text)) {
    final year = int.parse(match.group(1) ?? match.group(4) ?? match.group(7)!);
    final month = int.parse(
      match.group(2) ?? match.group(5) ?? match.group(8)!,
    );
    final day = int.parse(match.group(3) ?? match.group(6) ?? match.group(9)!);
    if (year < 1950 || year > 2100 || month < 1 || month > 12 || day < 1) {
      continue;
    }
    final maxDay = DateTime(year, month + 1, 0).day;
    if (day > maxDay) continue;
    final mm = month.toString().padLeft(2, '0');
    final dd = day.toString().padLeft(2, '0');
    dates.add('$year-$mm-$dd');
  }
  return dates.length == 1 ? dates.single : '';
}

int mathMaxIndex(int a, int b) => a > b ? a : b;

final _airDatePattern = RegExp(
  r'(?<!\d)(\d{4})[-./](\d{1,2})[-./](\d{1,2})(?!\d)'
  r'|(?<!\d)(\d{4})(\d{2})(\d{2})(?!\d)'
  r'|(?<!\d)(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日',
);

/// 提取综艺内容版本标签（`member` / `extra` / `pure` / `behind`，多个按字母排序）。
String episodeVarietyVariant(String name) {
  final text = episodeSourceText(name);
  final tags = <String>{};
  if (_varietyMember.hasMatch(text)) tags.add('member');
  if (_varietyExtra.hasMatch(text)) tags.add('extra');
  if (_varietyPure.hasMatch(text)) tags.add('pure');
  if (_varietyBehind.hasMatch(text)) tags.add('behind');
  if (tags.isEmpty) return '';
  final sorted = tags.toList()..sort();
  return sorted.join('+');
}

final _varietyMember = RegExp(
  r'会员版|會員版|会员专享|會員專享|大会员版|大會員版|会员抢先|會員搶先|(?<![a-z0-9])vip版',
  caseSensitive: false,
);
final _varietyExtra = RegExp(r'加更版|加更|衍生版|超长版|超長版');
final _varietyPure = RegExp(r'纯享版|純享版|舞台纯享|舞台純享|纯享|純享');
final _varietyBehind = RegExp(r'未播片段|未播|幕后花絮|幕後花絮|幕后|幕後');

/// 自动刮削只使用源名中可确证的单集号，不使用播放列表位置；
/// 综艺播出日期集与会员/加更/纯享/幕后变体不映射为 TMDB 单集坐标（`isApiSafe` 守卫）。
int metadataEpisodeNumber(String name) {
  final text = episodeSourceText(name);
  if (isAncillaryEpisode(text) ||
      _parts(text).isNotEmpty ||
      episodeAirDate(text).isNotEmpty ||
      episodeVarietyVariant(text).isNotEmpty) {
    return -1;
  }
  return EpisodeLabel.parse(name).number;
}

/// Maps rendered episodes to the first unused source index, preferring object
/// identity, then URL and name, then URL alone. Missing episodes map to -1.
List<int> sourceEpisodeIndices(
  List<VodEpisode> source,
  List<VodEpisode> rendered,
) {
  if (identical(source, rendered)) {
    return List.generate(source.length, (index) => index, growable: false);
  }
  if (rendered.isEmpty) return const [];

  final byIdentity = Map<VodEpisode, Queue<int>>.identity();
  final byUrlAndName = <(String, String), Queue<int>>{};
  final byUrl = <String, Queue<int>>{};
  final length = source.length;
  for (var i = 0; i < length; i++) {
    final episode = source[i];
    final key = (episode.url, episode.name);
    (byIdentity[episode] ??= Queue<int>()).addLast(i);
    (byUrlAndName[key] ??= Queue<int>()).addLast(i);
    (byUrl[episode.url] ??= Queue<int>()).addLast(i);
  }

  final used = List.filled(length, false);
  int? take(Queue<int>? indices) {
    if (indices == null) return null;
    // A source index may have been consumed through a stronger or weaker key.
    while (indices.isNotEmpty) {
      final index = indices.removeFirst();
      if (used[index]) continue;
      used[index] = true;
      return index;
    }
    return null;
  }

  return [
    for (final episode in rendered)
      take(byIdentity[episode]) ??
          take(byUrlAndName[(episode.url, episode.name)]) ??
          take(byUrl[episode.url]) ??
          -1,
  ];
}

class EpisodeVersion {
  const EpisodeVersion({
    required this.episode,
    required this.sourceIndex,
    this.fileSize,
  });

  final VodEpisode episode;
  final int sourceIndex;
  final EpisodeFileSize? fileSize;

  String get label => _profile(episode.name).values.join(' · ');
}

class EpisodeGroup {
  EpisodeGroup({
    required this.key,
    required this.seasonNumber,
    required this.episodeNumber,
    required List<EpisodeVersion> versions,
  }) : versions = List.unmodifiable(versions);

  final String key;
  final int seasonNumber;
  final int episodeNumber;
  final List<EpisodeVersion> versions;

  bool get isMultiple => versions.length > 1;

  String get label {
    if (episodeNumber <= 0) {
      return versions.isEmpty
          ? ''
          : EpisodeFileSize.strip(versions.first.episode.name);
    }
    final base = seasonNumber >= 0
        ? 'S${seasonNumber}E$episodeNumber'
        : '第$episodeNumber集';
    final part = versions.isEmpty
        ? ''
        : _contentPart(versions.first.episode.name);
    return part.isEmpty ? base : '$base $part';
  }

  String get sizeSummary {
    final sizes = versions
        .map((v) => v.fileSize)
        .whereType<EpisodeFileSize>()
        .toList();
    if (sizes.isEmpty) return '';
    if (sizes.length != versions.length) return '大小不全';
    if (sizes.length == 1) return sizes.single.label;
    var min = sizes.first.bytes;
    var max = min;
    for (final size in sizes.skip(1)) {
      if (size.bytes < min) min = size.bytes;
      if (size.bytes > max) max = size.bytes;
    }
    final units = sizes.map((s) => s.label.split(' ').last).toSet();
    final unit = units.length == 1
        ? units.single
        : max >= 1e12
        ? 'TB'
        : max >= 1e9
        ? 'GB'
        : max >= 1e6
        ? 'MB'
        : 'KB';
    return EpisodeFileSize.range(min, max, unit);
  }
}

abstract final class EpisodeAggregation {
  static String contentPart(String sourceName) => _contentPart(sourceName);

  static List<EpisodeGroup> build(
    List<VodEpisode> episodes, {
    String scope = '',
    List<int>? sourceIndices,
  }) {
    final grouped = <String, List<EpisodeVersion>>{};
    final identities = <String, ({int season, int episode})>{};
    for (var i = 0; i < episodes.length; i++) {
      final episode = episodes[i];
      final sourceIndex = sourceIndices != null && i < sourceIndices.length
          ? sourceIndices[i]
          : i;
      final label = EpisodeLabel.parse(episode.name);
      final identity = _identity(episode, label);
      final airDate = label.ambiguous ? '' : episodeAirDate(episode.name);
      final variant = episodeVarietyVariant(episode.name);
      final part = _contentPart(episode.name);
      var key = identity != null
          ? '$scope|S${identity.season}E${identity.episode}|$part|${airDate.isEmpty ? '' : '@$airDate'}|$variant'
          : airDate.isNotEmpty
          ? '$scope|date:$airDate|$part|$variant'
          : '$scope|unknown:$sourceIndex';
      if (identity == null && airDate.isEmpty && grouped.containsKey(key)) {
        key = '$key:$i';
      }
      identities[key] = identity ?? (season: label.season, episode: 0);
      (grouped[key] ??= []).add(
        EpisodeVersion(
          episode: episode,
          sourceIndex: sourceIndex,
          fileSize: EpisodeFileSize.parse(episode.name),
        ),
      );
    }
    return List.unmodifiable([
      for (final entry in grouped.entries)
        EpisodeGroup(
          key: entry.key,
          seasonNumber: identities[entry.key]!.season,
          episodeNumber: identities[entry.key]!.episode,
          versions: entry.value,
        ),
    ]);
  }

  static EpisodeVersion? preferredVersion(
    EpisodeGroup group,
    VodEpisode previous,
  ) {
    final previousFeatures = _versionFeatures(previous.name);
    if (previousFeatures == null) return null;
    final previousProfile = previousFeatures.profile;
    final previousEdition = _edition(previous, previousFeatures.remainder);
    if (previousEdition.conflicting) return null;
    if (previousProfile.isEmpty && previousEdition.key == null) return null;
    EpisodeVersion? selected;
    for (final version in group.versions) {
      final features = _versionFeatures(version.episode.name);
      if (features == null) continue;
      final edition = _edition(version.episode, features.remainder);
      if (edition.conflicting ||
          (previousEdition.key != null && edition.key != previousEdition.key)) {
        continue;
      }
      final profile = features.profile;
      if (!previousProfile.entries.every((e) => profile[e.key] == e.value)) {
        continue;
      }
      if (selected != null) return null;
      selected = version;
    }
    return selected;
  }

  static EpisodeGroup? adjacentGroup(
    List<EpisodeGroup> groups, {
    required int currentSourceIndex,
    required int direction,
    bool stayInSeason = true,
  }) {
    if ((direction != -1 && direction != 1) || currentSourceIndex < 0) {
      return null;
    }
    final current = groups.indexWhere(
      (g) => g.versions.any((v) => v.sourceIndex == currentSourceIndex),
    );
    if (current < 0) return null;
    final target = current + direction;
    if (target < 0 || target >= groups.length) return null;
    if (stayInSeason &&
        groups[current].seasonNumber != groups[target].seasonNumber) {
      return null;
    }
    return groups[target];
  }
}

({int season, int episode})? _identity(VodEpisode episode, EpisodeLabel label) {
  if (label.ambiguous ||
      isAncillaryEpisode(episode.name) ||
      _parts(episode.name).length > 1) {
    return null;
  }
  final sourceSeason = label.season;
  final sourceNumber = label.weak ? -1 : label.number;
  final extra = episode.extra;
  if (extra['episode_identity_confirmed'] == true) {
    final season = extra['tmdb_season_number'];
    final number = extra['tmdb_episode_number'];
    if (season is! int || season < 0 || number is! int || number <= 0) {
      return null;
    }
    if ((sourceNumber > 0 && sourceNumber != number) ||
        (sourceSeason >= 0 && sourceSeason != season)) {
      return null;
    }
    return (season: season, episode: number);
  }
  if (sourceNumber <= 0) return null;
  return (season: sourceSeason, episode: sourceNumber);
}

String _contentPart(String text) => _parts(text).join(' ');

Set<String> _parts(String text) {
  text = text
      .replaceAll(RegExp(r'[【「『〔［]'), '[')
      .replaceAll(RegExp(r'[】」』〕］]'), ']');
  final parts = <String>{};
  for (final match in seasonEpisodePattern.allMatches(text)) {
    final suffix = RegExp(
      r'^([上中下])(?=$|[\s._\-\[\]()（）]|(?:480|576|720|1080|2160|4320)[pi](?![a-z0-9])|(?:4k|8k|uhd|fhd)(?![a-z0-9]))',
      caseSensitive: false,
    ).firstMatch(text.substring(match.end));
    if (suffix != null) {
      parts.add(switch (suffix.group(1)!) {
        '上' => '上篇',
        '中' => '中篇',
        _ => '下篇',
      });
    }
  }
  for (final row in <(RegExp, String)>[
    (
      RegExp(
        r'上(?:篇|部|半)|[（(\[]\s*上\s*[）)\]]|[集话話]\s*上|(?:^|[\s._-])上(?:$|[\s._-])',
      ),
      '上篇',
    ),
    (
      RegExp(
        r'中(?:篇|部)|[（(\[]\s*中\s*[）)\]]|[集话話]\s*中|(?:^|[\s._-])中(?:$|[\s._-])',
      ),
      '中篇',
    ),
    (
      RegExp(
        r'下(?:篇|部|半)|[（(\[]\s*下\s*[）)\]]|[集话話]\s*下|(?:^|[\s._-])下(?:$|[\s._-])',
      ),
      '下篇',
    ),
  ]) {
    if (row.$1.hasMatch(text)) parts.add(row.$2);
  }
  for (final match in RegExp(
    r'(?<![a-z0-9])(?:part|pt|cd|disc)\s*[._-]?\s*(\d+|[ivxlcdm]+|[a-z])(?![a-z0-9])',
    caseSensitive: false,
  ).allMatches(text)) {
    final raw = match.group(1)!;
    parts.add('Part ${int.tryParse(raw) ?? raw.toUpperCase()}');
  }
  return parts;
}

Map<String, String> _profile(String name) =>
    _versionFeatures(name)?.profile ?? const {};

({String? key, bool conflicting}) _edition(
  VodEpisode episode,
  String remainder,
) {
  final label = EpisodeLabel.parse(episode.name);
  if (label.ambiguous) return (key: null, conflicting: true);
  // 匹配和切片必须使用同一份已移除技术特征的文本。
  final title = episodeSourceText(
    remainder.replaceAll(RegExp(r'\[\s*\]'), ' '),
  );
  final marker =
      episodeMarker.firstMatch(title) ?? episodeReleaseNumber.firstMatch(title);
  final prefix = marker == null
      ? ''
      : _editionLabel(
          title.substring(0, marker.start).replaceAll(sourceSeasonPattern, ''),
        );
  final explicit = RegExp(
    r'(?:^|[\s._\-\[\]【】()（）])((?:番综|番綜|特别版|特別版|正片))(?=$|[\s._\-\[\]【】()（）])',
  ).allMatches(remainder).map((match) => _editionLabel(match.group(1)!)).toSet();
  if (const {'正片', '番综', '特别版'}.contains(prefix)) explicit.add(prefix);
  if (explicit.length > 1) return (key: null, conflicting: true);
  if (_identity(episode, label) == null) return (key: null, conflicting: false);
  if (marker == null) {
    return (
      key: RegExp(r'^\d{1,3}$').hasMatch(EpisodeFileSize.strip(episode.name))
          ? ''
          : null,
      conflicting: false,
    );
  }
  // 集号后的自由标题不参与匹配；显式版别先验冲突，再归一正片。
  final labels = {
    if (prefix.isNotEmpty && prefix != '正片') prefix,
    ...explicit.where((label) => label != '正片'),
  };
  return (key: labels.join('|'), conflicting: false);
}

String _editionLabel(String text) {
  final label = text
      .replaceAll(RegExp(r'[\s._\-\[\]【】()（）]+'), '')
      .replaceAll('番綜', '番综')
      .replaceAll('特別版', '特别版')
      .toLowerCase();
  return label;
}

({Map<String, String> profile, String remainder})? _versionFeatures(
  String name,
) {
  final text = episodeEditionText(name);
  final profile = <String, String>{};
  final recognized = <RegExp>[];
  var ambiguous = false;
  void feature(String field, List<(RegExp, String)> patterns) {
    final found = <String>{};
    for (final row in patterns) {
      recognized.add(row.$1);
      if (row.$1.hasMatch(text)) found.add(row.$2);
    }
    if (found.length == 1) profile[field] = found.single;
    if (found.length > 1) ambiguous = true;
  }

  RegExp token(String value) =>
      RegExp('(?<![a-z0-9])(?:$value)(?![a-z0-9])', caseSensitive: false);
  feature('resolution', [
    (token('480p'), '480p'),
    (token('720p'), '720p'),
    (token('1080[pi]|full[ ._-]?hd|fhd'), '1080p'),
    (token('2160p|4k|uhd'), '2160p'),
    (token('4320p|8k'), '4320p'),
  ]);
  feature('codec', [
    (token(r'h[._-]?264|x264|avc'), 'H.264'),
    (token(r'h[._-]?265|x265|hevc'), 'H.265'),
    (token('av1'), 'AV1'),
  ]);
  feature('dynamicRange', [
    (token(r'hdr10\+|hdr10plus'), 'HDR10+'),
    (token(r'hdr10(?!\+)'), 'HDR10'),
    (token('hdr'), 'HDR'),
    (token(r'dv|dolby[ ._-]?vision'), 'Dolby Vision'),
    (token('sdr'), 'SDR'),
  ]);
  feature('source', [
    (token(r'web[ ._-]?dl'), 'WEB-DL'),
    (token(r'web[ ._-]?rip'), 'WEBRip'),
    (token(r'bluray|blu[ ._-]?ray|bdrip'), 'BluRay'),
  ]);
  feature('packaging', [(token('remux'), 'REMUX')]);
  RegExp language(String chinese, String english) => RegExp(
    '(?:$chinese)|(?<![a-z0-9])(?:$english)(?![a-z0-9])',
    caseSensitive: false,
  );
  feature('language', [
    (language('国语|國語|普通话|普通話', 'mandarin'), '国语'),
    (language('粤语|粵語', 'cantonese'), '粤语'),
    (language('日语|日語', 'japanese|jpn'), '日语'),
    (language('英语|英語', 'english|eng'), '英语'),
    (language('韩语|韓語', 'korean|kor'), '韩语'),
    (language('法语|法語', 'french|fra'), '法语'),
    (language('德语|德語', 'german|deu'), '德语'),
    (language('西班牙语|西班牙語', 'spanish|spa'), '西班牙语'),
    (language('俄语|俄語', 'russian|rus'), '俄语'),
    (language('泰语|泰語', 'thai'), '泰语'),
    (language('台语|台語|闽南语|閩南語', 'hokkien'), '闽南语'),
  ]);
  if (RegExp(
    r'双语|雙語|多语|多語|双音轨|雙音軌|多音轨|多音軌|\b(?:dual|multi)[ ._-]*audio\b',
    caseSensitive: false,
  ).hasMatch(text)) {
    ambiguous = true;
  }
  final revisionPattern = RegExp(
    r'(?<![a-z])v(?:er(?:sion)?)?[ ._-]?(\d{1,2})(?![a-z0-9])',
    caseSensitive: false,
  );
  recognized.add(revisionPattern);
  final revisions = revisionPattern
      .allMatches(text)
      .map((match) => int.parse(match.group(1)!))
      .toSet();
  if (revisions.length == 1) profile['revision'] = 'v${revisions.single}';
  if (revisions.length > 1) ambiguous = true;
  final releasePattern = RegExp(
    r'-([a-z][a-z0-9]{1,23})\.(?:mkv|mp4|avi|ts|m2ts|mov|webm)$',
    caseSensitive: false,
  );
  final release = releasePattern.firstMatch(text);
  if (release != null) {
    final name = release.group(1)!.toUpperCase();
    if (!const {
      'DL',
      'RIP',
      'WEBRIP',
      'BLURAY',
      'REMUX',
      'HDR',
      'HDR10',
      'SDR',
      'AVC',
      'HEVC',
      'AV1',
      'X264',
      'X265',
      'H264',
      'H265',
    }.contains(name)) {
      profile['release'] = name;
      recognized.add(releasePattern);
    }
  }
  if (ambiguous) return null;
  var remainder = text;
  for (final pattern in recognized) {
    remainder = remainder.replaceAll(pattern, ' ');
  }
  return (profile: profile, remainder: remainder);
}
