import 'protocol.dart';
import 'search_title_characters.dart';

/// One selectable original result. Never synthesize a site key or playback item.
class AggregateSearchSource {
  const AggregateSearchSource({
    required this.siteKey,
    required this.siteName,
    required this.vod,
  });
  final String siteKey;
  final String siteName;
  final Vod vod;
}

class AggregateSearchGroup {
  AggregateSearchGroup({
    required this.key,
    required List<AggregateSearchSource> sources,
    this.year = '',
  }) : sources = List.unmodifiable(sources);

  final String key;
  final String year;
  final List<AggregateSearchSource> sources;
  int get sourceCount => sources.map((source) => source.siteKey).toSet().length;

  AggregateSearchSource get representative {
    var best = sources.first;
    for (final source in sources.skip(1)) {
      final score = _representativeScore(source.vod);
      final bestScore = _representativeScore(best.vod);
      if (score > bestScore ||
          (score == bestScore &&
              source.vod.vodName.length < best.vod.vodName.length)) {
        best = source;
      }
    }
    return best;
  }

  String? get imageUrl => _field((vod) => vod.vodPic);
  String? get remarks => _field((vod) => vod.vodRemarks);

  String? _field(String? Function(Vod) field) {
    final best = field(representative.vod)?.trim() ?? '';
    if (best.isNotEmpty) return best;
    for (final source in sources) {
      final value = field(source.vod);
      if (value?.trim().isNotEmpty ?? false) return value;
    }
    return null;
  }
}

int _representativeScore(Vod vod) =>
    ((vod.vodPic?.trim().isNotEmpty ?? false) ? 4 : 0) +
    ((vod.vodRemarks?.trim().isNotEmpty ?? false) ? 2 : 0) +
    ((vod.vodYear?.trim().isNotEmpty ?? false) ? 1 : 0);

final _bracket = RegExp(r'[（(\[【〔]([^）)\]】〕]+)[）)\]】〕]');
final _season = RegExp(
  r'(?:第\s*([0-9零〇一二三四五六七八九十百两]+)\s*(?:季|部)'
  r'|season\s*0*([0-9]{1,3})|\bs\s*0*([0-9]{1,3})(?=\s*(?:e\s*[0-9]{1,4})?\b))',
  caseSensitive: false,
);
final _keepBracket = RegExp(
  r'(?:第\s*[0-9零〇一二三四五六七八九十百两]+\s*(?:季|部|辑|期|章|话|集)'
  r'|season\s*0*[0-9]{1,3}|\bs\s*0*[0-9]{1,3}\b'
  r'|特别篇|特别版|番外|剧场版|电影版|电视版|tv版|动画版|真人版|ova|oad|\bsp\b|前篇|后篇|上部|下部'
  r'|上篇|下篇|完结篇|终章|年番|重制版|导演剪辑|加长版|\b(?:19|20)[0-9]{2}\b)',
  caseSensitive: false,
);
final _noise = RegExp(
  r'(?:[\s\-_/·•:：|]+)?(?:国粤双语版?|国语配音|粤语配音|普通话版?|国语版?|粤语版?'
  r'|英语版?|日语版?|韩语版?|台语版?|双语版?|中文字幕|中英双字|中字|无删减版?|未删减版?'
  r'|完整版|修复版|蓝光|超清|高清|枪版|抢先版|预告片?|4k|2160p|1080p|720p|uhd|hdr|bd|hd|tc|ts|cam|dvd)+$',
  caseSensitive: false,
);
final _year = RegExp(r'(?<!\d)((?:19|20)[0-9]{2})(?!\d)');
final _trailingYear = RegExp(r'(?:[\s\-_/·•:：|]+)?(?:19|20)[0-9]{2}$');
final _nonToken = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

String _preprocess(String title) => simplifySearchTitle(
  String.fromCharCodes(
    title.runes.map(
      (rune) => rune == 0x3000
          ? 0x20
          : rune >= 0xff01 && rune <= 0xff5e
          ? rune - 0xfee0
          : rune,
    ),
  ),
).toLowerCase().trim();

String _stripNoise(String value) {
  while (true) {
    final next = value.replaceFirst(_noise, '').trim();
    if (next.isEmpty || next == value) return value;
    value = next;
  }
}

/// Preserve seasons, editions and title-only numbers; discard alias/quality noise.
String normalizeAggregateSearchTitle(String title) {
  var value = _preprocess(title);
  final withoutAliases = value.replaceAllMapped(_bracket, (match) {
    final content = match.group(1)!;
    return _keepBracket.hasMatch(content) ? ' $content ' : ' ';
  }).trim();
  if (withoutAliases.isNotEmpty) value = withoutAliases;
  value = _stripNoise(value);
  final withoutYear = value.replaceFirst(_trailingYear, '').trim();
  if (withoutYear.replaceAll(_nonToken, '').isNotEmpty) value = withoutYear;
  value = value.replaceAllMapped(_season, (match) {
    final raw = match.group(1) ?? match.group(2) ?? match.group(3)!;
    final number = _seasonNumber(raw);
    return number > 0 ? ' s$number ' : ' $raw ';
  });
  return value.replaceAll(_nonToken, '');
}

int _seasonNumber(String raw) {
  final number = int.tryParse(raw);
  if (number != null) return number;
  const digits = {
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
  var total = 0;
  var digit = 0;
  for (final char in raw.split('')) {
    if (char == '十' || char == '百') {
      total += (digit == 0 ? 1 : digit) * (char == '十' ? 10 : 100);
      digit = 0;
    } else {
      digit = digits[char] ?? 0;
    }
  }
  return total + digit;
}

String _extractYear(Vod vod) {
  final direct = _year.firstMatch(_preprocess(vod.vodYear ?? ''))?.group(1);
  if (direct != null) return direct;
  final title = _preprocess(vod.vodName);
  for (final bracket in _bracket.allMatches(title)) {
    final year = _year.firstMatch(bracket.group(1)!)?.group(1);
    if (year != null) return year;
  }
  final stripped = _stripNoise(title);
  final before = stripped.replaceFirst(_trailingYear, '').trim();
  return before.isNotEmpty && before != stripped
      ? _year.firstMatch(stripped.substring(before.length))?.group(1) ?? ''
      : '';
}

/// Two-pass year resolution prevents an early unknown-year item from joining a
/// remake merely because that remake happened to arrive before another year.
/// Output and source ordering follow their first occurrence in the input.
List<AggregateSearchGroup> aggregateSearchResults(
  Iterable<AggregateSearchSource> sources,
) {
  final items = <(AggregateSearchSource, String, String, bool)>[];
  final years = <String, Set<String>>{};
  final seen = <(String, String)>{};
  for (final source in sources) {
    if (!seen.add((source.siteKey, source.vod.vodId))) continue;
    final title = normalizeAggregateSearchTitle(source.vod.vodName);
    final year = _extractYear(source.vod);
    final standalone =
        source.vod.isFolder ||
        (source.vod.extra['action']?.toString().trim().isNotEmpty ?? false) ||
        source.vod.vodTag == 'action' ||
        source.vod.vodId.startsWith('action:') ||
        title.isEmpty;
    items.add((source, title, year, standalone));
    if (!standalone && year.isNotEmpty) {
      (years[title] ??= <String>{}).add(year);
    }
  }
  final grouped = <String, List<AggregateSearchSource>>{};
  final groupYears = <String, String>{};
  for (final (source, title, year, standalone) in items) {
    final known = years[title];
    final resolvedYear = year.isEmpty && known?.length == 1
        ? known!.single
        : year;
    final key = standalone
        ? 'item:${source.siteKey.length}:${source.siteKey}:${source.vod.vodId}'
        : 'title:$title|$resolvedYear';
    (grouped[key] ??= []).add(source);
    groupYears[key] = resolvedYear;
  }
  return List.unmodifiable([
    for (final entry in grouped.entries)
      AggregateSearchGroup(
        key: entry.key,
        sources: entry.value,
        year: groupYears[entry.key]!,
      ),
  ]);
}
