import 'tmdb_media.dart';
import 'tmdb_title.dart';

/// 历史和首页共用的展示标签。原始集名仍用于定位续播。
class ResumeEpisode {
  ResumeEpisode(String name, {required String workTitle, bool movie = false})
    : raw = name.trim() {
    if (movie ||
        isAncillaryEpisode(raw) ||
        _leadingYear.hasMatch(raw) ||
        _updateStatus.hasMatch(raw)) {
      return;
    }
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
    if (!_shouldNormalize(raw)) return raw;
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

  static bool _shouldNormalize(String raw) {
    if (_seasonEpisodeCode.hasMatch(raw)) return true;
    final cleaned = raw
        .replaceAll(_bracketNoise, ' ')
        .replaceAll(_extension, ' ')
        .replaceAll(_qualityNoise, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return _bareEpisode.hasMatch(cleaned);
  }

  static final _placeholder = RegExp(
    r'^(?:S\d+[-._\s]*E\d+|(?:episode|ep|e)\s*\d+|第\s*[0-9零〇一二三四五六七八九十百两]+\s*[集话話]|\d+)$',
    caseSensitive: false,
  );

  static final _leadingYear = RegExp(r'^(?:19|20)\d{2}(?=$|[._\s-])');
  static final _updateStatus = RegExp(
    r'^(?:更新至|更至|连载至|連載至|全\s*[0-9零〇一二三四五六七八九十两百]+\s*[集话話期])',
  );
  static final _specialSeason = RegExp(
    r'(?:第\s*[0零〇]\s*[季部]|season\s*0+|(?<![a-z0-9])s0+[-._\s]*e\d+)',
    caseSensitive: false,
  );
  static final _seasonEpisodeCode = RegExp(
    r'(?<![a-z0-9])s\d{1,2}[-._\s]*e\d{1,3}(?!\d)',
    caseSensitive: false,
  );
  static final _bracketNoise = RegExp(
    r'[\[【(（]\s*(?:\d+(?:\.\d+)?\s*[KMGT]i?B?|(?:2160|1080|720|480)[pi]|[48]k|高清|超清|蓝光|原画)\s*[\]】)）]',
    caseSensitive: false,
  );
  static final _extension = RegExp(
    r'\.(?:mkv|mp4|avi|mov|wmv|flv|rmvb|ts|m2ts|m3u8|webm|m4v)(?=$|[\s\[【(（])',
    caseSensitive: false,
  );
  static final _qualityNoise = RegExp(
    r'(?:(?<![a-z0-9])(?:(?:2160|1080|720|480)[pi]|[48]k|[hx]\.?26[45]|10bit|hdr10|hdr|hevc|web[._-]?dl|webrip|bluray|remux)(?![a-z0-9])|高清|超清|蓝光)',
    caseSensitive: false,
  );
  static final _bareEpisode = RegExp(
    r'^(?:(?:ep|e|episode)\s*0*\d{1,5}|0*\d{1,4}|第\s*[0-9零〇一二三四五六七八九十两百]+\s*[集话話回期章节節])$',
    caseSensitive: false,
  );
}
