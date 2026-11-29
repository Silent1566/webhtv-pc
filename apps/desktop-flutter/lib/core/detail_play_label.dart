import 'history_view.dart';
import 'tmdb_detail_model.dart';
import 'tmdb_title.dart';

enum DetailPlayKind { series, variety, movie, unknown }

String detailPlayLabel({
  required HistoryResumeTarget target,
  required Duration? resumePosition,
  required DetailPlayKind kind,
  TmdbEpisodeCard? card,
  String contentPart = '',
  bool includeTitle = true,
}) {
  if (kind == DetailPlayKind.movie) {
    return target.matched && resumePosition != null ? '继续播放' : '播放正片';
  }
  final raw = target.episodeName.trim();
  final sourceNumber = sourceEpisodeNumber(raw);
  final number = card != null && card.number > 0 ? card.number : sourceNumber;
  final sourceSeason = sourceSeasonNumber(raw);
  final season = card != null && card.seasonNumber >= 0
      ? card.seasonNumber
      : sourceSeason;
  final date = kind == DetailPlayKind.variety ? _sourceDate(raw) : '';
  final title = _scrapedTitle(card, raw);
  final part = contentPart.trim();
  final suffix = part.isEmpty ? '' : '（$part）';
  final unit = date.isNotEmpty
      ? '$date期'
      : number > 0
      ? _episodeUnit(number, season, kind)
      : '';
  final reliableNumber =
      sourceNumber > 0 ||
      (card != null && card.number > 0 && card.title.trim() != raw);
  final shortPart = part
      .replaceAll('上篇', '上')
      .replaceAll('中篇', '中')
      .replaceAll('下篇', '下');
  final shortSuffix = shortPart.isEmpty ? '' : '（$shortPart）';
  final label = !includeTitle
      ? date.isNotEmpty || reliableNumber
            ? unit + shortSuffix
            : ''
      : title.isNotEmpty
      ? [if (unit.isNotEmpty) unit + suffix, title].join(' · ')
      : date.isNotEmpty || _canonicalEpisodeName(raw)
      ? unit + suffix
      : raw;
  if (!includeTitle && target.matched && label.isEmpty) {
    return resumePosition == null ? '播放' : '继续播放';
  }
  final fallback = switch (kind) {
    DetailPlayKind.variety => '播放第一期',
    DetailPlayKind.unknown => '立即播放',
    _ => '播放第一集',
  };
  if (!target.matched &&
      label.isNotEmpty &&
      kind != DetailPlayKind.unknown &&
      (number > 1 ||
          season > 1 ||
          season == 0 ||
          date.isNotEmpty ||
          part.isNotEmpty)) {
    return '播放 · $label';
  }
  if (!target.matched &&
      includeTitle &&
      label.isNotEmpty &&
      (title.isNotEmpty || !_canonicalEpisodeName(raw))) {
    final action = kind == DetailPlayKind.unknown ? fallback : '播放';
    return '$action · $label';
  }
  return historyPlayLabel(
    target: HistoryResumeTarget(
      flag: target.flag,
      episodeIndex: target.episodeIndex,
      episodeName: label,
      matched: target.matched,
    ),
    resumePosition: resumePosition,
    fallback: fallback,
  );
}

String _episodeUnit(int number, int season, DetailPlayKind kind) {
  final unit = kind == DetailPlayKind.variety ? '期' : '集';
  if (season == 0) return '特别篇第$number$unit';
  if (season > 1) return '第$season季第$number$unit';
  return '第$number$unit';
}

String _scrapedTitle(TmdbEpisodeCard? card, String sourceName) {
  if (card == null) return '';
  var title = card.title.trim();
  if (title == sourceName) return '';
  title = title
      .replaceFirst(RegExp(r'^E\d+(?:\s+|·\s*)', caseSensitive: false), '')
      .replaceFirst(RegExp(r'^·\s*'), '')
      .trim();
  if (title.isEmpty ||
      title == card.date.trim() ||
      _canonicalEpisodeName(title)) {
    return '';
  }
  return title;
}

bool _canonicalEpisodeName(String name) => RegExp(
  r'^(?:0*\d{1,4}|[Ss]\d{1,2}[-._\s]*[Ee]\d{1,3}|(?:EP|E|Episode)\s*0*\d{1,5}|第\s*[0-9零〇一二三四五六七八九十两百]+\s*[集话話回期章节節])$',
  caseSensitive: false,
).hasMatch(name.trim());

String _sourceDate(String name) {
  final match =
      RegExp(r'(?<!\d)((?:19|20)\d{2})(\d{2})(\d{2})(?!\d)').firstMatch(name) ??
      RegExp(
        r'(?<!\d)((?:19|20)\d{2})[-._/\s年](\d{1,2})[-._/\s月](\d{1,2})(?:日)?(?!\d)',
      ).firstMatch(name);
  if (match == null) return '';
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return '';
  return '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
}
