import 'tmdb_media.dart';
import 'tmdb_title.dart';

/// 历史和首页共用的展示标签。原始集名仍用于定位续播。
class ResumeEpisode {
  ResumeEpisode(String name, {required String workTitle, bool movie = false})
    : raw = name.trim() {
    if (movie || isAncillaryEpisode(raw) || _leadingYear.hasMatch(raw)) return;
    final parsed = sourceEpisodeNumber(raw);
    if (parsed <= 0) return;
    number = parsed;
    if (_specialSeason.hasMatch(raw)) return;
    final season = sourceSeasonNumber(raw);
    seasonNumber = season > 0 ? season : sourceSeasonNumber(workTitle);
  }

  final String raw;
  int number = -1;
  int seasonNumber = -1;

  bool get hasSeason => number > 0 && seasonNumber > 0;

  String get label {
    if (number <= 0 || RegExp(r'^第\d+集$').hasMatch(raw)) return raw;
    return '第$number集';
  }

  String scrapedLabel(Iterable<TmdbEpisode> episodes) {
    if (!hasSeason) return '';
    final episode = episodes.where((item) =>
        item.number == number && item.seasonNumber == seasonNumber).firstOrNull;
    final title = episode?.title.trim() ?? '';
    if (title.isEmpty || title == raw || title == episode?.date ||
        _placeholder.hasMatch(title)) {
      return '';
    }
    return '第$number集 · $title';
  }

  static final _placeholder = RegExp(
    r'^(?:S\d+[-._\s]*E\d+|(?:episode|ep|e)\s*\d+|第\s*[0-9零〇一二三四五六七八九十百两]+\s*[集话話]|\d+)$',
    caseSensitive: false,
  );

  static final _leadingYear = RegExp(r'^(?:19|20)\d{2}(?=$|[._\s-])');
  static final _specialSeason = RegExp(
    r'(?:第\s*[0零〇]\s*[季部]|season\s*0+|(?<![a-z0-9])s0+[-._\s]*e\d+)',
    caseSensitive: false,
  );
}
