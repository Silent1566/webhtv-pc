import '../../core/danmaku.dart';
import '../../core/danmaku_content.dart';
import '../../core/danmaku_match.dart';
import '../../core/subtitle_provider.dart' show normalizeSubtitleTitle;

/// Evidence belongs to one successfully loaded, sorted VOD document. Never
/// publish a remembered URL, raw import, live chat or a fuzzy search result.
final class CompanionDanmaku {
  CompanionDanmaku._(this._generation, this._selection, this._items);

  final int _generation, _selection;
  final List<DanmakuItem> _items;

  static CompanionDanmaku? bind({
    required int generation,
    required int selection,
    required List<DanmakuItem> items,
    required String title,
    required int? year,
    required int? season,
    required int? episode,
    required bool isTv,
    required String episodeLabel,
    required bool fromEpisodeSource,
    String matchTitle = '',
    String matchEpisode = '',
    int? matchNumber,
  }) {
    if (items.isEmpty) return null;
    // A source carried by this exact playback request is already scoped.
    // A library or history hit needs stronger evidence than the ranking score.
    if (!fromEpisodeSource) {
      final want = parseDanmakuTitleInfo(title);
      final got = parseDanmakuTitleInfo(matchTitle);
      final base = normalizeSubtitleTitle(want.base);
      if (base.isEmpty || base != normalizeSubtitleTitle(got.base)) return null;
      final expectedYear = year ?? want.year;
      if (got.year != null && expectedYear != null && got.year != expectedYear) return null;
      final expectedSeason = season ?? want.season;
      if (got.season != null && got.season != expectedSeason) return null;
      final episodeSeason = RegExp(r'[Ss](\d{1,2})[ ._-]*[Ee]\d').firstMatch(matchEpisode);
      if (isTv) {
        if (episodeSeason != null && int.parse(episodeSeason[1]!) != expectedSeason) return null;
        final expected = episode ?? extractEpisodeNumber(episodeLabel);
        final parsed = extractEpisodeNumber(matchEpisode);
        if (matchNumber != null && parsed != null && matchNumber != parsed) return null;
        final candidate = matchNumber ?? parsed;
        if (expected == null || expected != candidate) return null;
      }
    }
    return CompanionDanmaku._(generation, selection, items);
  }

  Iterable<({int atMs, String text})> window({
    required int generation,
    required int selection,
    required List<DanmakuItem> items,
    required int positionMs,
    required int offsetMs,
  }) sync* {
    if (generation != _generation || selection != _selection || !identical(items, _items)) return;
    final last = currentDanmakuContentIndex(items, positionMs: positionMs, timeOffsetMs: offsetMs);
    // Bound even pathological bursts before anonymization and deduplication.
    for (var i = last < 119 ? 0 : last - 119; i <= last; i++) {
      final item = items[i];
      final atMs = item.timeMs + offsetMs;
      if (atMs < 0 || atMs < positionMs - 15000) continue;
      yield (atMs: atMs, text: item.text);
    }
  }
}
