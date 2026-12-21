import 'protocol.dart';
import 'search_title_characters.dart';

/// Match result for an explicit `vod_play_id` entry.
class ExplicitEpisodeMatch {
  const ExplicitEpisodeMatch({
    required this.line,
    required this.episodeIndex,
    required this.episode,
  });

  final VodPlayLine line;
  final int episodeIndex;
  final VodEpisode episode;
}

/// Android-compatible explicit episode resolution.
///
/// Order is significant: preferred line exact URL, remaining lines exact URL,
/// then normalized episode-name matching in that same line order. A miss is
/// `null`; callers must show an explicit error and never select episode zero.
ExplicitEpisodeMatch? resolveExplicitEpisode(
  List<VodPlayLine> lines,
  String? playId, {
  String? preferredFlag,
}) {
  if (lines.isEmpty || playId == null || playId.isEmpty) return null;
  final preferred = _preferredLine(lines, preferredFlag);
  final exact = _findOnLine(preferred, playId, matchUrl: true);
  if (exact != null) return exact;
  for (final line in lines) {
    final found = _findOnLine(line, playId, matchUrl: true);
    if (found != null) return found;
  }
  final normalized = simplifySearchTitle(playId);
  final byName = _findByName(preferred, normalized);
  if (byName != null) return byName;
  for (final line in lines) {
    final found = _findByName(line, normalized);
    if (found != null) return found;
  }
  return null;
}

VodPlayLine _preferredLine(List<VodPlayLine> lines, String? preferredFlag) {
  if (preferredFlag != null && preferredFlag.isNotEmpty) {
    for (final line in lines) {
      if (line.flag == preferredFlag || line.playbackFlag == preferredFlag) {
        return line;
      }
    }
  }
  return lines.first;
}

ExplicitEpisodeMatch? _findOnLine(
  VodPlayLine line,
  String value, {
  required bool matchUrl,
}) {
  for (var index = 0; index < line.episodes.length; index++) {
    final episode = line.episodes[index];
    if (matchUrl && episode.url == value) {
      return ExplicitEpisodeMatch(
        line: line,
        episodeIndex: index,
        episode: episode,
      );
    }
  }
  return null;
}

ExplicitEpisodeMatch? _findByName(VodPlayLine line, String name) {
  if (line.episodes.isEmpty) return null;
  final target = _normalize(name);
  final targetNumber = episodeNumber(name);
  var bestIndex = -1;
  var bestScore = 0;
  for (var index = 0; index < line.episodes.length; index++) {
    final episodeName = _normalize(
      simplifySearchTitle(line.episodes[index].name),
    );
    final score = _score(
      episodeName,
      target,
      targetNumber,
      episodeNumber(episodeName),
    );
    if (score > bestScore) {
      bestScore = score;
      bestIndex = index;
    }
  }
  if (bestIndex < 0) return null;
  return ExplicitEpisodeMatch(
    line: line,
    episodeIndex: bestIndex,
    episode: line.episodes[bestIndex],
  );
}

int _score(String episodeName, String name, int number, int episodeNumber) {
  if (episodeName == name) return 100;
  if (number > 0 && episodeNumber == number) return 80;
  if (number <= 0 && name.length >= 2 && episodeName.contains(name)) return 70;
  if (number <= 0 && episodeName.length >= 2 && name.contains(episodeName)) {
    return 60;
  }
  return 0;
}

String _normalize(String value) => value.trim().toLowerCase();

/// Matches a saved history entry against an explicit episode.
///
/// Explicit selection compares raw URLs only; legacy/name matching remains
/// available for callers that need it.
bool matchesExplicitHistoryEpisode({
  required String historyEpisodeUrl,
  required String historyEpisodeName,
  required String episodeUrl,
  required String episodeName,
  required bool matchById,
}) {
  if (matchById) {
    return episodeUrl.isNotEmpty && episodeUrl == historyEpisodeUrl;
  }
  return _normalize(simplifySearchTitle(episodeName)) ==
      _normalize(simplifySearchTitle(historyEpisodeName));
}

/// Episode number extraction aligned with Android `Util.getEpisodeNumber`.
int episodeNumber(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return -1;
  final seasonEpisode = RegExp(
    r'(?<![a-z0-9])s\d{1,2}[-._\s]*e(\d{1,4})(?!\d)',
    caseSensitive: false,
  ).firstMatch(text);
  if (seasonEpisode != null) return int.tryParse(seasonEpisode.group(1)!) ?? -1;
  final explicit = RegExp(
    r'(?:episode|ep|e)\s*(\d{1,4})(?!\d)',
    caseSensitive: false,
  ).firstMatch(text);
  if (explicit != null) return int.tryParse(explicit.group(1)!) ?? -1;
  final chinese = RegExp(r'第\s*([0-9零〇一二三四五六七八九十百两]+)\s*[集话話回期章节節]')
      .firstMatch(text);
  if (chinese != null) return _chineseNumber(chinese.group(1)!);
  text = text.replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)'), ' ');
  final matches = RegExp(r'\d+').allMatches(text);
  for (final match in matches) {
    final number = int.tryParse(match.group(0)!);
    if (number != null && number > 0) return number;
  }
  return -1;
}

int _chineseNumber(String input) {
  final normalized = input.replaceAll('两', '二');
  final direct = int.tryParse(normalized);
  if (direct != null) return direct;
  const digits = {
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  const units = {'十': 10, '百': 100};
  var result = 0;
  var current = 0;
  for (final rune in normalized.runes) {
    final char = String.fromCharCode(rune);
    if (digits.containsKey(char)) {
      current = digits[char]!;
    } else if (units.containsKey(char)) {
      result += (current == 0 ? 1 : current) * units[char]!;
      current = 0;
    } else {
      return -1;
    }
  }
  result += current;
  return result > 0 ? result : -1;
}
