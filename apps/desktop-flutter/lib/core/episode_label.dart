/// 解析网盘条目和发布文件名。只处理副本，不修改播放地址或原始集名。
library;

/// 中文数字 → 阿拉伯数字（`01` §3.5 要求）。
const Map<String, int> _chineseDigits = {
  '零': 0,
  '〇': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

/// 把中文数字串（`零〇一二三四五六七八九十两` 与阿拉伯数字混排）转为整数。
///
/// 支持 `二`、`十二`、`一百零二`、`〇` 等。
/// 无法解析时返回 `null`。
int? parseChineseNumber(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  if (RegExp(r'^\d+$').hasMatch(text)) return int.tryParse(text);

  var total = 0;
  var current = 0;
  var sawAny = false;
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    if (char == '十' || char == '百' || char == '千') {
      // 单独的「十」表示 10；「二十」表示 2*10；「二十三」表示 20+3。
      final unit = char == '十'
          ? 10
          : char == '百'
          ? 100
          : 1000;
      total += (current == 0 ? 1 : current) * unit;
      current = 0;
      sawAny = true;
      continue;
    }
    final digit = _chineseDigits[char] ?? int.tryParse(char);
    if (digit == null) return null;
    current = current * 10 + digit;
    sawAny = true;
  }
  if (!sawAny) return null;
  return total + current;
}

// 只折叠等长字符，以便容量标记的位置能直接用于原始标题。
final _wide = RegExp(r'[！-～　【】]');
String normalizeEpisodeText(String name) => name.replaceAllMapped(_wide, (m) {
  final char = m[0]!;
  return switch (char) {
    '【' => '[',
    '】' => ']',
    '　' => ' ',
    _ => String.fromCharCode(char.codeUnitAt(0) - 0xfee0),
  };
});

final _sizeOpen = RegExp(r'[\[(]\s*$');
final _sizeClose = RegExp(r'^\s*[\])]');

class EpisodeFileSize {
  const EpisodeFileSize({required this.label, required this.bytes});

  final String label;
  final double bytes;

  static String range(double min, double max, String unit) {
    final scale = _sizeUnits[unit]!;
    final low = _number(min / scale);
    final high = _number(max / scale);
    return min == max ? '$low $unit' : '$low–$high $unit';
  }

  static EpisodeFileSize? parse(String input) {
    final tokens = _sizeTokens(input);
    return tokens.length == 1 ? tokens.single.size : null;
  }

  static String strip(String input) {
    final tokens = _sizeTokens(input);
    if (tokens.isEmpty) return input;
    var text = input;
    for (final token in tokens.reversed) {
      text = text.replaceRange(token.start, token.end, '');
    }
    return text
        .replaceAll(RegExp(r'\[\s*\]|【\s*】|［\s*］|\(\s*\)|（\s*）'), '')
        .replaceAllMapped(RegExp(r'\s+([\]】)）])'), (match) => match.group(1)!)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

final _sizePattern = RegExp(
  r'(?<![a-zA-Z0-9.+-])(\d+(?:[.,]\d+)?)\s*(KiB|MiB|GiB|TiB|KB|MB|GB|TB|M|G|T)(?![a-zA-Z0-9])',
  caseSensitive: false,
);

List<({int start, int end, EpisodeFileSize size})> _sizeTokens(String input) {
  final tokens = <({int start, int end, EpisodeFileSize size})>[];
  final text = normalizeEpisodeText(input);
  for (final match in _sizePattern.allMatches(text)) {
    if (RegExp(
      r'^\s*/\s*s',
      caseSensitive: false,
    ).hasMatch(text.substring(match.end))) {
      continue;
    }
    final value = double.tryParse(match.group(1)!.replaceAll(',', '.'));
    if (value == null || !value.isFinite || value <= 0) continue;
    final rawUnit = match.group(2)!.toUpperCase();
    // 5G Show 和 3M Show 是片名，简写单位只在完整括号中表示容量。
    if (rawUnit.length == 1 &&
        !(_sizeOpen.hasMatch(text.substring(0, match.start)) &&
            _sizeClose.hasMatch(text.substring(match.end)))) {
      continue;
    }
    final unit = switch (rawUnit) {
      'M' => 'MB',
      'G' => 'GB',
      'T' => 'TB',
      'KIB' => 'KiB',
      'MIB' => 'MiB',
      'GIB' => 'GiB',
      'TIB' => 'TiB',
      _ => rawUnit,
    };
    final bytes = value * _sizeUnits[unit]!;
    if (!bytes.isFinite) continue;
    tokens.add((
      start: match.start,
      end: match.end,
      size: EpisodeFileSize(label: '${_number(value)} $unit', bytes: bytes),
    ));
  }
  return tokens;
}

const _sizeUnits = <String, double>{
  'KB': 1e3,
  'MB': 1e6,
  'GB': 1e9,
  'TB': 1e12,
  'KiB': 1024,
  'MiB': 1048576,
  'GiB': 1073741824,
  'TiB': 1099511627776,
};

String _number(double value) =>
    value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

const _digits = r'[0-9零〇一二三四五六七八九十两百千]{1,8}';
final sourceSeasonPattern = RegExp(
  '第\\s*($_digits)\\s*[季部]'
  r'|(?<![a-z0-9])season[ ._-]*(\d{1,3})(?!\d)'
  r'|(?<![a-z0-9])s\s*(\d{1,3})(?!\d)'
  r'|(?<![a-z0-9])(\d{1,2})(?=x\d{1,4}(?![a-z0-9]))',
  caseSensitive: false,
);

int? _seasonFromMarker(RegExpMatch match) =>
    parseChineseNumber(match[1] ?? match[2] ?? match[3] ?? match[4]!);

/// 返回所有季号（含特别季 0），由调用方区分首个有效季号与多季冲突。
Iterable<int> sourceSeasonNumbers(String? input) => sourceSeasonPattern
    .allMatches(normalizeEpisodeText(input ?? ''))
    .map(_seasonFromMarker)
    .whereType<int>();

const _compound =
    r'(?<![a-z0-9])(?:s\s*\d{1,3}[-._\s]*e\s*(\d{1,4})(?!\d)|\d{1,2}x(\d{1,4})(?![a-z0-9]))';
final seasonEpisodePattern = RegExp(_compound, caseSensitive: false);
final episodeMarker = RegExp(
  '$_compound|'
  r'(?<![a-z0-9])(?:episode|ep|e)\s*(\d{1,4})(?!\d)'
  '|第\\s*($_digits)\\s*[集话話回期章节節]',
  caseSensitive: false,
);
const _bracketSize = r'\[\s*\d+(?:[.,]\d+)?\s*(?:[kmgt]i?b|[mgt])\s*\]';
final _driveIndex = RegExp(
  r'^\d{1,4}\s*[-–—]?\s*' + _bracketSize + r'\s*(?=[^\s.])',
  caseSensitive: false,
);
final _driveSize = RegExp(r'^\s*' + _bracketSize, caseSensitive: false);
final _extension = RegExp(
  r'\.(?:mkv|mp4|avi|ts|m2ts|mov|wmv|flv|rmvb|webm|m4v|m3u8|strm)$',
  caseSensitive: false,
);
final _collection = RegExp(
  r'合集|全集|合并|合輯|\b(?:complete|batch)\b|上(?:中)?下(?:篇|集|期|部)?(?=$|[\s.\])])'
  r'|e\d{1,4}[ ._-]*e\d|e\d+\.\d{1,3}(?![a-z0-9])'
  r'|(?:e(?:p|pisode)?\s*|第\s*|(?<![a-z0-9])\d{1,2}x)'
  '$_digits'
  r'[集话話期]?\s*[-–—~_至到&+/、,]\s*(?:第|e(?:p|pisode)?)?\s*'
  '$_digits'
  r'(?![a-z0-9])'
  r'|(?:^|\s[-–—])\s*\d{1,4}\s*[-–—~至到&+/_]\s*\d+\s*$',
  caseSensitive: false,
);
final _slashRange = RegExp(
  r'(?:^|e|ep|episode|第|(?<![a-z0-9])\d{1,2}x)\s*\d{1,3}[集话話期]?\s*/\s*\d',
  caseSensitive: false,
);
final _filmYear = RegExp(r'^\d+.*\(\s*(?:19|20)\d{2}\s*\)');
final _bracketNumber = RegExp(r'\[\s*(\d{1,4})\s*\]');
final _openingEnding = RegExp(
  r'(?<![a-z])nc(?:op|ed)\d*',
  caseSensitive: false,
);
final episodeReleaseNumber = RegExp(
  r'(?:^|\s[-–—]\s+)(\d{1,4})(?:v\d{1,2})?(?:\s+\(\s*(?!(?:19|20)\d{2})\d{1,4}\s*\))?\s*$',
  caseSensitive: false,
);
final _taggedNumber = RegExp(r'^\[\s*(\d{1,4})\s*\]$');
final _qualitySuffix = RegExp(
  r'[._\s-]+\[?(?:[48]k|(?:480|576|720|1080|2160|4320)[pi]|[fu]hd)\]?$',
  caseSensitive: false,
);
final _leading = RegExp(
  r'^(\d{1,4})(?=[.\s_-])(?![._-]\d|\s+[a-z])',
  caseSensitive: false,
);

String episodeSourceText(String name) => EpisodeFileSize.strip(
  normalizeEpisodeText(name).trim().replaceFirst(_driveIndex, ''),
).replaceFirst(_extension, '').trim();

/// 仅用于版本比较。重复坐标仍须参与解析，不能在检查冲突前删掉。
String episodeEditionText(String name) {
  var text = normalizeEpisodeText(name).trim().replaceFirst(_driveIndex, '');
  final marker = episodeMarker.matchAsPrefix(text);
  if (marker != null) {
    final tail = text.substring(marker.end);
    if (_driveSize.hasMatch(tail) && episodeMarker.hasMatch(tail)) text = tail;
  }
  return EpisodeFileSize.strip(text);
}

/// 未识别与有冲突不同：后者不能再回退到列表序号、首个数字或猜测的坐标。
class EpisodeLabel {
  const EpisodeLabel(
    this.season,
    this.number, {
    this.ambiguous = false,
    this.weak = false,
  });

  final int season;
  final int number;
  final bool ambiguous;
  final bool weak;

  static EpisodeLabel parse(String name) {
    final text = episodeSourceText(name);
    final seasons = sourceSeasonNumbers(text).toSet();
    final season = seasons.length == 1 ? seasons.single : -1;
    final invalid = EpisodeLabel(season, -1, ambiguous: true);
    final leaf = text.substring(text.lastIndexOf(RegExp(r'[/\\]')) + 1).trim();
    final stem = leaf.replaceFirst(_qualitySuffix, '').trim();
    if (seasons.length > 1 ||
        _slashRange.hasMatch(text) ||
        _collection.hasMatch(stem) ||
        _openingEnding.hasMatch(leaf)) {
      return invalid;
    }

    int? number;
    var issue = false;
    for (final match in episodeMarker.allMatches(leaf)) {
      final n = parseChineseNumber(
        match[1] ?? match[2] ?? match[3] ?? match[4]!,
      );
      final isIssue = match[0]!.endsWith('期');
      if (n == null ||
          n <= 0 ||
          n > 9999 ||
          (number != null && (number != n || issue != isIssue))) {
        return invalid;
      }
      number = n;
      issue = isIssue;
    }
    if (number != null) {
      for (final tag in _bracketNumber.allMatches(leaf)) {
        final n = int.parse(tag[1]!);
        if (n != number && (n < 1900 || n > 2099)) return invalid;
      }
      return EpisodeLabel(season, number);
    }
    if (_filmYear.hasMatch(leaf)) return invalid;

    // 动画发布名取本地集号，括号内总集号仅在明确的数字对中忽略。
    final strong =
        episodeReleaseNumber.firstMatch(stem) ?? _taggedNumber.firstMatch(stem);
    final candidate = strong ?? _leading.firstMatch(stem);
    if (candidate == null) {
      if (_driveIndex.hasMatch(normalizeEpisodeText(name).trim())) {
        return invalid;
      }
      return EpisodeLabel(season, -1);
    }
    final n = int.parse(candidate[1]!);
    if (n == 0 ||
        n >= 1900 && n <= 2099 ||
        const {480, 576, 720, 1080, 2160, 4320}.contains(n)) {
      return invalid;
    }
    // 兼容带中文副标题的数字前缀，但不凭此前缀合并多个文件。
    return EpisodeLabel(season, n, weak: strong == null);
  }
}
