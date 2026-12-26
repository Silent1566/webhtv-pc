/// 同名作品（真人剧 / 动漫 / 多季连载）自动匹配消歧纯逻辑。
///
/// 这一层不依赖 Flutter、不依赖 `dart:io`，供 TMDB 身份匹配与豆瓣/Bangumi
/// 外部元数据匹配共用（对齐安卓 `TmdbMatchPolicy` PR #652）。
library;

import 'episode_label.dart' show EpisodeLabel;
import 'protocol.dart';
import 'tmdb_identity.dart';
import 'tmdb_title.dart';

/// TMDB 动画流派 ID（Animation）。
const int tmdbGenreAnimation = 16;

const int _animationMatchBonus = 90;
const int _animationMismatchPenalty = -90;
const int _liveActionMatchBonus = 70;
const int _liveActionMismatchPenalty = -70;
const int _multiEpisodeMoviePenalty = -60;
const int _minEpisodeProximityCount = 6;
const int _minOngoingProximityCount = 12;
const int _maxValidEpisodeNumber = 2500;

final RegExp _asciiAnimationToken = RegExp(
  r'(?<![a-z0-9])(anime|animation|ova|oad|ona)(?![a-z0-9])',
  caseSensitive: false,
);

final RegExp _completedEpisodeCount = RegExp(
  r'(?:[全共]\s*(\d{1,4})\s*[集话話期]|(\d{1,4})\s*[集话話期]\s*(?:全|完结|完結))',
);

final RegExp _ongoingEpisodeCount = RegExp(
  r'(?:更新至|更至|连载至|連載至|更新到|更到)\s*(?:第\s*)?(\d{1,4})\s*[集话話期]?',
);

final RegExp _leadingEpisodeIndex = RegExp(r'^\s*(\d{1,4})\s*[.、:：\-]');

final RegExp _singleDigitToken = RegExp(r'(?<!\d)(\d{1,3})(?!\d)');

final RegExp _preprocessExtension = RegExp(
  r'\.(?:mp4|mkv|avi|flv|ts|m3u8|webm|mov|wmv|rmvb)(?![a-z0-9])',
  caseSensitive: false,
);

final RegExp _preprocessDate = RegExp(
  r'(?<!\d)(?:19|20)\d{2}[-_.](?:0?[1-9]|1[0-2])[-_.](?:0?[1-9]|[12]\d|3[01])(?!\d)',
);

final RegExp _preprocessSize = RegExp(
  r'[\[\(【]\s*\d+(?:\.\d+)?\s*[GMK]i?B?\s*[\]\)】]',
  caseSensitive: false,
);

final RegExp _preprocessQuality = RegExp(
  r'(?:2160|1080|720|480)[pi]|[48]k|(?:[hx]\.?26[45])|10bit|hdr10|hdr|hevc',
  caseSensitive: false,
);

final RegExp _numericRange = RegExp(r'^\d{1,4}[-_.]\d');

const List<String> _explicitLiveActionTokens = ['真人版', '真人剧', '真人劇', '真人'];

const List<String> _animationTokens = [
  '动漫',
  '動漫',
  '动画片',
  '動畫片',
  '动画',
  '動畫',
  '国漫',
  '國漫',
  '日漫',
  '美漫',
  '韩漫',
  '韓漫',
  '番剧',
  '番劇',
  '新番',
  '里番',
  '裏番',
  '年番',
  '剧场版',
  '劇場版',
  '卡通',
];

const List<String> _liveActionDramaTokens = [
  '电视剧',
  '電視劇',
  '国产剧',
  '國產劇',
  '大陆剧',
  '大陸劇',
  '内地剧',
  '內地劇',
  '陆剧',
  '陸劇',
  '港剧',
  '港劇',
  '台剧',
  '台劇',
  '韩剧',
  '韓劇',
  '日剧',
  '日劇',
  '美剧',
  '美劇',
  '英剧',
  '英劇',
  '泰剧',
  '泰劇',
  '短剧',
  '短劇',
  '网剧',
  '網劇',
  '连续剧',
  '連續劇',
  '古装剧',
  '古裝劇',
  '偶像剧',
  '偶像劇',
  '悬疑剧',
  '懸疑劇',
  '都市剧',
  '都市劇',
  '年代剧',
  '年代劇',
  '武侠剧',
  '武俠劇',
  '仙侠剧',
  '仙俠劇',
];

const List<String> _extraFlagTokens = [
  '花絮',
  '预告',
  '預告',
  '特辑',
  '特輯',
  '彩蛋',
  '论道',
  '論道',
  '解说',
  '解說',
  '幕后',
  '幕後',
  '采访',
  '採訪',
  '周边',
  '周邊',
  'pv',
  'cm',
  'trailer',
];

/// 站源显式表达的形态类别。
enum SourceKind { animation, liveAction, unknown }

/// 站源集数与连载状态证据。
class SourceEpisodeEvidence {
  const SourceEpisodeEvidence({
    this.observedCount = 0,
    this.maxEpisodeNumber = 0,
    int? capacityRequired,
    this.explicitSeason = -1,
    bool ongoing = false,
    this.completed = false,
  }) : capacityRequired = (capacityRequired ?? 0) > observedCount
           ? (capacityRequired ?? 0)
           : observedCount,
       ongoing = ongoing && !completed;

  static const SourceEpisodeEvidence empty = SourceEpisodeEvidence();

  final int observedCount;
  final int maxEpisodeNumber;
  final int capacityRequired;
  final int explicitSeason;
  final bool ongoing;
  final bool completed;

  bool get hasSignal => observedCount >= 2 || capacityRequired >= 2;

  String get cacheKey =>
      '$observedCount|$capacityRequired|$explicitSeason|${ongoing ? 1 : 0}|${completed ? 1 : 0}';
}

/// 仅结合站源分类、标题、备注与搜索词识别动画/真人形态；不扫描简介文本。
SourceKind detectSourceKind({
  String? typeName,
  String? title,
  String? remarks,
  String? keyword,
}) {
  final raw = [
    typeName ?? '',
    title ?? '',
    remarks ?? '',
    keyword ?? '',
  ].join(' ');
  final canonical = normalizeTitle(raw);
  if (canonical.isEmpty) return SourceKind.unknown;
  for (final token in _explicitLiveActionTokens) {
    if (canonical.contains(token)) return SourceKind.liveAction;
  }
  for (final token in _animationTokens) {
    if (canonical.contains(token)) return SourceKind.animation;
  }
  if (_asciiAnimationToken.hasMatch(raw)) return SourceKind.animation;
  for (final token in _liveActionDramaTokens) {
    if (canonical.contains(token)) return SourceKind.liveAction;
  }
  return SourceKind.unknown;
}

/// 从 TMDB 列表项 `genreIds` 与详情 `genres` 判断候选是否为动画；缺少流派返回 `null`。
bool? isTmdbAnimation(TmdbItem? item, Map<String, Object?>? detail) {
  var hasGenreInfo = false;
  if (item != null && item.genreIds.isNotEmpty) {
    hasGenreInfo = true;
    if (item.genreIds.contains(tmdbGenreAnimation)) return true;
  }
  final rawGenres = detail?['genres'];
  if (rawGenres is List) {
    if (rawGenres.isNotEmpty) hasGenreInfo = true;
    for (final entry in rawGenres) {
      if (entry is! Map) continue;
      if (_asInt(entry['id']) == tmdbGenreAnimation) return true;
      final name = normalizeTitle(_asString(entry['name']) ?? '');
      if (name.contains('动画') ||
          name.contains('動畫') ||
          name.contains('animation')) {
        return true;
      }
    }
  }
  return hasGenreInfo ? false : null;
}

/// 候选池中是否同时存在动画与真人作品。
bool hasAnimationVsLiveActionConflict(
  List<TmdbItem> items, [
  List<Map<String, Object?>?>? details,
]) {
  if (items.length < 2) return false;
  var hasAnimation = false;
  var hasLiveAction = false;
  for (var i = 0; i < items.length; i++) {
    final detail = details != null && i < details.length ? details[i] : null;
    final animation = isTmdbAnimation(items[i], detail);
    if (animation == true) {
      hasAnimation = true;
    } else if (animation == false) {
      hasLiveAction = true;
    }
    if (hasAnimation && hasLiveAction) return true;
  }
  return false;
}

/// 站源详情尚未返回时，对动画/真人冲突、跨媒体类型与双剧集同名平局延迟锁定。
bool shouldDeferPreVodExactTie(TmdbItem? first, TmdbItem? second) {
  if (first == null || second == null) return false;
  if (hasAnimationVsLiveActionConflict([first, second])) return true;
  if (first.mediaType != second.mediaType) return true;
  return first.mediaType == TmdbMediaType.tv;
}

/// 动画/真人形态打分；源类别未知或候选流派未知时返回 `0`。
int animationKindScore(SourceKind sourceKind, bool? candidateIsAnimation) {
  if (sourceKind == SourceKind.unknown || candidateIsAnimation == null) {
    return 0;
  }
  if (sourceKind == SourceKind.animation) {
    return candidateIsAnimation
        ? _animationMatchBonus
        : _animationMismatchPenalty;
  }
  return candidateIsAnimation
      ? _liveActionMismatchPenalty
      : _liveActionMatchBonus;
}

/// 提取单集集号（供站源集数统计去重，对齐安卓 `TmdbMatchPolicy.extractEpisodeNumber`）。
int extractPolicyEpisodeNumber(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return -1;
  final label = EpisodeLabel.parse(trimmed);
  if (label.ambiguous) return -1;
  final direct = label.number;
  if (direct > 0 && direct <= _maxValidEpisodeNumber) return direct;
  final processed = trimmed
      .replaceAll(_preprocessExtension, ' ')
      .replaceAll(_preprocessDate, ' ')
      .replaceAll(_preprocessSize, ' ')
      .replaceAll(_preprocessQuality, ' ')
      .trim();
  if (processed.isNotEmpty && !_numericRange.hasMatch(processed)) {
    var single = -1;
    var multiple = false;
    for (final match in _singleDigitToken.allMatches(processed)) {
      final value = int.tryParse(match.group(1)!);
      if (value == null || value <= 0 || (value >= 1900 && value <= 2099)) {
        continue;
      }
      if (single > 0) {
        multiple = true;
        break;
      }
      single = value;
    }
    if (!multiple && single > 0 && single <= 999) return single;
  }
  final leading = _leadingEpisodeIndex.firstMatch(trimmed);
  if (leading != null) {
    final index = int.tryParse(leading.group(1)!);
    if (index != null &&
        index > 0 &&
        index <= _maxValidEpisodeNumber &&
        (index < 1900 || index > 2099)) {
      return index;
    }
  }
  return -1;
}

/// 汇总线路播放列表与备注，提取去重集数、连载状态与显式季号。
SourceEpisodeEvidence extractSourceEpisodeEvidence({
  String? keyword,
  String? title,
  String? remarks,
  int explicitSeasonOverride = -1,
  List<VodPlayLine> playLines = const [],
}) {
  var explicitSeason = explicitSeasonOverride > 0
      ? explicitSeasonOverride
      : sourceSeasonNumber(title);
  if (explicitSeason <= 0) explicitSeason = sourceSeasonNumber(keyword);

  var bestFlagCount = 0;
  var bestFlagMaxNum = 0;
  var bestFlagCapacity = 0;
  final hasMainFeature = playLines.any(
    (line) => line.flag.trim() == '正片' && line.episodes.isNotEmpty,
  );

  for (final line in playLines) {
    if (line.episodes.isEmpty) continue;
    // 自定义栏目可能比正片长得多，不能把栏目长度当成剧集总数。
    if (hasMainFeature
        ? line.flag.trim() != '正片'
        : _isExtraOnlyFlag(line.flag)) {
      continue;
    }
    final rawCount = line.episodes.length;
    final distinctNumbers = <int>{};
    var numberedItems = 0;
    var minNum = 1 << 30;
    var maxNum = 0;
    for (final episode in line.episodes) {
      final number = extractPolicyEpisodeNumber(episode.name);
      if (number > 0 && number <= _maxValidEpisodeNumber) {
        numberedItems++;
        distinctNumbers.add(number);
        if (number < minNum) minNum = number;
        if (number > maxNum) maxNum = number;
      }
    }
    final flagCount =
        (distinctNumbers.isNotEmpty && numberedItems * 2 >= rawCount)
        ? distinctNumbers.length
        : rawCount;
    final contiguous =
        distinctNumbers.length >= 2 &&
        maxNum >= minNum &&
        (maxNum - minNum + 1) <= distinctNumbers.length * 2;
    final flagCapacity = contiguous
        ? (flagCount > maxNum ? flagCount : maxNum)
        : flagCount;
    if (flagCount > bestFlagCount ||
        (flagCount == bestFlagCount && flagCapacity > bestFlagCapacity)) {
      bestFlagCount = flagCount;
      bestFlagMaxNum = contiguous ? maxNum : flagCount;
      bestFlagCapacity = flagCapacity;
    }
  }

  return _combineEpisodeEvidence(
    remarks: remarks,
    explicitSeason: explicitSeason,
    bestFlagCount: bestFlagCount,
    bestFlagMaxNum: bestFlagMaxNum,
    bestFlagCapacity: bestFlagCapacity,
  );
}

SourceEpisodeEvidence _combineEpisodeEvidence({
  required String? remarks,
  required int explicitSeason,
  required int bestFlagCount,
  required int bestFlagMaxNum,
  required int bestFlagCapacity,
}) {
  final text = remarks ?? '';
  var completed = false;
  var ongoing = false;
  var remarkCount = 0;

  final completedMatch = _completedEpisodeCount.firstMatch(text);
  if (completedMatch != null) {
    final raw = completedMatch.group(1) ?? completedMatch.group(2) ?? '';
    remarkCount = _parsePositiveInt(raw);
    if (remarkCount > 0) completed = true;
  }
  final ongoingMatch = _ongoingEpisodeCount.firstMatch(text);
  if (!completed && ongoingMatch != null) {
    final parsed = _parsePositiveInt(ongoingMatch.group(1) ?? '');
    if (parsed > remarkCount) remarkCount = parsed;
    ongoing = true;
  }
  final normalizedRemarks = normalizeTitle(text);
  if (normalizedRemarks.contains('完结') ||
      normalizedRemarks.contains('完結') ||
      normalizedRemarks.contains('全集')) {
    completed = true;
    ongoing = false;
  } else if (!completed &&
      (normalizedRemarks.contains('更新至') ||
          normalizedRemarks.contains('更至') ||
          normalizedRemarks.contains('连载') ||
          normalizedRemarks.contains('連載') ||
          normalizedRemarks.contains('更新到') ||
          normalizedRemarks.contains('更到'))) {
    ongoing = true;
  }
  if (remarkCount > _maxValidEpisodeNumber) remarkCount = 0;

  final observed = bestFlagCount > remarkCount ? bestFlagCount : remarkCount;
  final maxNum = bestFlagMaxNum > remarkCount ? bestFlagMaxNum : remarkCount;
  final capacity = bestFlagCapacity > remarkCount
      ? bestFlagCapacity
      : remarkCount;
  return SourceEpisodeEvidence(
    observedCount: observed,
    maxEpisodeNumber: maxNum,
    capacityRequired: capacity,
    explicitSeason: explicitSeason > 0 ? explicitSeason : -1,
    ongoing: ongoing,
    completed: completed,
  );
}

/// 集数分层打分：容量溢出强扣分 + 保守接近度加分；无信号或元数据缺失返回 `0`。
int episodeCountScore(
  SourceEpisodeEvidence source,
  TmdbItem item,
  Map<String, Object?>? detail,
) {
  if (!source.hasSignal) return 0;
  if (item.mediaType == TmdbMediaType.movie) {
    return (source.observedCount >= 3 || source.capacityRequired >= 3)
        ? _multiEpisodeMoviePenalty
        : 0;
  }
  if (item.mediaType != TmdbMediaType.tv || detail == null) return 0;

  final seasonCounts = <int, int>{};
  var maxSeasonNumber = 0;
  var seasonSum = 0;
  final rawSeasons = detail['seasons'];
  if (rawSeasons is List) {
    for (final entry in rawSeasons) {
      if (entry is! Map) continue;
      final seasonNumber = _asInt(entry['season_number']);
      final epCount = _asInt(entry['episode_count']);
      if (seasonNumber <= 0) continue;
      if (seasonNumber > maxSeasonNumber) maxSeasonNumber = seasonNumber;
      if (epCount > 0) {
        seasonCounts[seasonNumber] = epCount;
        seasonSum += epCount;
      }
    }
  }
  var totalEpisodes = _asInt(detail['number_of_episodes']);
  if (totalEpisodes <= 0) totalEpisodes = seasonSum;
  if (totalEpisodes <= 0 && seasonCounts.isEmpty) return 0;

  final status = (_asString(detail['status']) ?? '').toLowerCase();
  final hasInProduction =
      detail.containsKey('in_production') && detail['in_production'] != null;
  final inProduction = detail['in_production'] == true;
  final returning =
      status == 'returning series' ||
      status == 'in production' ||
      status == 'planned' ||
      inProduction;
  final ended =
      status == 'ended' ||
      status == 'canceled' ||
      (!returning && hasInProduction && !inProduction);

  if (source.explicitSeason > 0) {
    final season = source.explicitSeason;
    if (seasonCounts.isNotEmpty && !seasonCounts.containsKey(season)) {
      if (ended && maxSeasonNumber > 0 && maxSeasonNumber < season) return -70;
      if (maxSeasonNumber > 0 && maxSeasonNumber < season) return -35;
      return 0;
    }
    final target = seasonCounts[season];
    if (target != null && target > 0) {
      if (source.observedCount > target &&
          totalEpisodes > 0 &&
          source.capacityRequired > totalEpisodes) {
        return _overflowPenalty(source.capacityRequired, totalEpisodes, ended);
      }
      return _proximityBonus(
        source,
        targetEpisodes: target,
        ended: ended,
        returning: returning,
        explicitSeason: true,
      );
    }
  }

  if (totalEpisodes > 0 && source.capacityRequired > totalEpisodes) {
    final penalty = _overflowPenalty(
      source.capacityRequired,
      totalEpisodes,
      ended,
    );
    if (penalty < 0) return penalty;
  }

  var bestScore = totalEpisodes > 0
      ? _proximityBonus(
          source,
          targetEpisodes: totalEpisodes,
          ended: ended,
          returning: returning,
          explicitSeason: false,
        )
      : 0;
  if (seasonCounts.length >= 2 &&
      !source.ongoing &&
      source.observedCount >= _minEpisodeProximityCount) {
    for (final seasonEps in seasonCounts.values) {
      if (seasonEps < _minEpisodeProximityCount) continue;
      final seasonScore = _singleSeasonProximityBonus(
        source.observedCount,
        seasonEps,
        source.completed,
      );
      if (seasonScore > bestScore) bestScore = seasonScore;
    }
  }
  return bestScore;
}

/// 外部元数据源（豆瓣/Bangumi，无季数组/完结状态时）用的保守集数打分。
int externalEpisodeCountScore({
  required SourceEpisodeEvidence source,
  required TmdbMediaType mediaType,
  required int candidateEpisodes,
}) {
  if (!source.hasSignal) return 0;
  if (mediaType == TmdbMediaType.movie) {
    return (source.observedCount >= 3 || source.capacityRequired >= 3)
        ? _multiEpisodeMoviePenalty
        : 0;
  }
  if (candidateEpisodes <= 0) return 0;
  if (source.capacityRequired > candidateEpisodes) {
    // 外部源常缺 in_production 字段：用较宽松的连载阈值，避免误伤未更新完的番剧。
    final overflow = source.capacityRequired - candidateEpisodes;
    final ratio = source.capacityRequired / candidateEpisodes;
    if (overflow >= 15 && ratio >= 1.8) return -90;
    if (overflow >= 8 && ratio >= 1.5) return -55;
    return 0;
  }
  return _proximityBonus(
    source,
    targetEpisodes: candidateEpisodes,
    ended: false,
    returning: true,
    explicitSeason: source.explicitSeason > 0,
  );
}

int _overflowPenalty(int capacityRequired, int totalEpisodes, bool ended) {
  if (totalEpisodes <= 0 || capacityRequired <= totalEpisodes) return 0;
  final overflow = capacityRequired - totalEpisodes;
  final ratio = capacityRequired / totalEpisodes;
  if (ended) {
    if (overflow >= 5 && ratio >= 1.5) return -90;
    if (overflow >= 3 && ratio >= 1.2) return -55;
    if (overflow >= 2) return -20;
    return 0;
  }
  if (overflow >= 15 && ratio >= 1.8) return -70;
  if (overflow >= 8 && ratio >= 1.4) return -35;
  return 0;
}

int _proximityBonus(
  SourceEpisodeEvidence source, {
  required int targetEpisodes,
  required bool ended,
  required bool returning,
  required bool explicitSeason,
}) {
  final observed = source.observedCount;
  if (targetEpisodes <= 0 || observed < _minEpisodeProximityCount) return 0;
  if (source.ongoing) {
    if (observed < _minOngoingProximityCount || (ended && !returning)) {
      return 0;
    }
    final compareValue = explicitSeason
        ? observed
        : (observed > source.capacityRequired
              ? observed
              : source.capacityRequired);
    final diff = (compareValue - targetEpisodes).abs();
    final denom = compareValue > targetEpisodes ? compareValue : targetEpisodes;
    final relDiff = diff / denom;
    if (diff <= 3 || relDiff <= 0.08) return 30;
    if (relDiff <= 0.20) return 15;
    return 0;
  }
  final diff = (observed - targetEpisodes).abs();
  final denom = observed > targetEpisodes ? observed : targetEpisodes;
  final relDiff = diff / denom;
  if (diff == 0) return source.completed ? 55 : 45;
  if (diff <= 2 || relDiff <= 0.08) return 35;
  if (relDiff <= 0.20) return 15;
  return 0;
}

int _singleSeasonProximityBonus(
  int observed,
  int seasonEpisodes,
  bool completed,
) {
  final diff = (observed - seasonEpisodes).abs();
  final denom = observed > seasonEpisodes ? observed : seasonEpisodes;
  final relDiff = diff / denom;
  if (diff == 0) return completed ? 35 : 30;
  if (diff <= 2 || relDiff <= 0.08) return 20;
  return 0;
}

/// 校验自动匹配/自动缓存是否与站源明显不兼容（动画/真人冲突或严重集数溢出）。
bool isAutoMatchIncompatible({
  required SourceKind sourceKind,
  required SourceEpisodeEvidence episodeEvidence,
  required TmdbItem item,
  required Map<String, Object?>? detail,
}) {
  if (animationKindScore(sourceKind, isTmdbAnimation(item, detail)) < 0) {
    return true;
  }
  return episodeCountScore(episodeEvidence, item, detail) <= -55;
}

/// 长篇连载剧在播年加分：站源常把更新年份（2025/2026）填在 vodYear，
/// 对应老番分季首播年命中给 +120，last_air_date >= sourceYear 给 +80。
int activeBroadcastYearBonus(
  int sourceYear,
  TmdbItem item,
  Map<String, Object?>? detail,
) {
  if (sourceYear <= 0 || item.mediaType != TmdbMediaType.tv || detail == null) {
    return 0;
  }
  var firstAirYear = firstYear(_asString(detail['first_air_date']));
  if (firstAirYear <= 0) firstAirYear = item.year;
  if (firstAirYear <= 0 || firstAirYear >= sourceYear) return 0;
  final seasons = detail['seasons'];
  if (seasons is List) {
    for (final entry in seasons) {
      if (entry is! Map) continue;
      if (_asInt(entry['season_number']) <= 0) continue;
      if (firstYear(_asString(entry['air_date'])) == sourceYear) return 120;
    }
  }
  final status = (_asString(detail['status']) ?? '').toLowerCase();
  if (status == 'ended' || status == 'canceled') return 0;
  final ongoing =
      detail['in_production'] == true ||
      status == 'returning series' ||
      status == 'in production';
  if (!ongoing) return 0;
  return firstYear(_asString(detail['last_air_date'])) >= sourceYear ? 80 : 0;
}

/// 智能模式下是否保留早于 `sourceYear` 的 TV 候选参与在播年核验。
bool shouldRetainOlderTvCandidate({
  required int sourceYear,
  required int itemYear,
  required TmdbItem item,
  required SourceKind sourceKind,
  required SourceEpisodeEvidence episodeEvidence,
  required bool hasAnimationConflict,
  required bool hasSourceContext,
}) {
  if (sourceYear <= 0 ||
      itemYear <= 0 ||
      itemYear >= sourceYear ||
      !hasSourceContext ||
      item.mediaType != TmdbMediaType.tv) {
    return false;
  }
  if (hasAnimationConflict) return true;
  if (sourceKind == SourceKind.animation) return true;
  return episodeEvidence.capacityRequired >= 20;
}

/// 源演员/导演/简介与 TMDB 详情演职人员姓名命中加分（用于同名作品消歧）。
int peopleMatchScore(
  Map<String, Object?>? detail, {
  String? actor,
  String? director,
  String? content,
}) {
  if (detail == null) return 0;
  final source = normalizeTitle(
    [actor ?? '', director ?? '', content ?? ''].join(' '),
  );
  if (source.isEmpty) return 0;

  var score = 0;
  var hits = 0;
  final seen = <String>{};
  for (final name in _detailCastNames(detail)) {
    if (hits >= 3) break;
    final key = normalizeTitle(name);
    if (key.length < 2 || !seen.add(key) || !source.contains(key)) continue;
    score += 80;
    hits++;
  }
  for (final name in _detailCreatorNames(detail)) {
    if (hits >= 4) break;
    final key = normalizeTitle(name);
    if (key.length < 2 || !seen.add(key) || !source.contains(key)) continue;
    score += 70;
    hits++;
  }
  return score;
}

/// 仅在站源显式声明产地时按 TMDB 制作地区加减分；未声明地区返回 `0`。
int explicitCountryMatchScore(
  Map<String, Object?>? detail, {
  String? area,
  String? typeName,
  String? remarks,
  String? title,
}) {
  if (detail == null) return 0;
  final preferred = _explicitCountryCodes(
    area: area,
    typeName: typeName,
    remarks: remarks,
    title: title,
  );
  if (preferred.isEmpty) return 0;
  final countries = _tmdbCountryCodes(detail);
  if (countries.isEmpty) return 0;
  for (final code in preferred) {
    if (countries.contains(code)) return 60;
  }
  return -40;
}

/// 源分类/备注对电影/剧集类型的轻量加减分。
int sourceMediaTypeScore({
  String? typeName,
  String? remarks,
  required TmdbMediaType mediaType,
}) {
  final text = normalizeTitle('${typeName ?? ''} ${remarks ?? ''}');
  if (text.isEmpty) return 0;
  final movie =
      text.contains('电影') ||
      text.contains('電影') ||
      text.contains('影片') ||
      text.contains('剧场版') ||
      text.contains('劇場版');
  final tv =
      !movie &&
      (text.contains('剧') ||
          text.contains('劇') ||
          text.contains('集') ||
          text.contains('连续') ||
          text.contains('連續') ||
          text.contains('番'));
  if (tv && mediaType == TmdbMediaType.tv) return 20;
  if (movie && mediaType == TmdbMediaType.movie) return 20;
  if ((tv && mediaType == TmdbMediaType.movie) ||
      (movie && mediaType == TmdbMediaType.tv)) {
    return -30;
  }
  return 0;
}

bool _isExtraOnlyFlag(String flagName) {
  final canonical = normalizeTitle(flagName);
  if (canonical.isEmpty) return false;
  for (final token in _extraFlagTokens) {
    if (canonical.contains(token)) return true;
  }
  return false;
}

Iterable<String> _detailCastNames(Map<String, Object?> detail) sync* {
  final agg = detail['aggregate_credits'];
  final credits = detail['credits'];
  final raw = (agg is Map && agg['cast'] is List)
      ? agg['cast'] as List
      : (credits is Map && credits['cast'] is List)
      ? credits['cast'] as List
      : const [];
  for (final item in raw) {
    if (item is! Map) continue;
    final name = _asString(item['name']) ?? '';
    if (name.isNotEmpty) yield name;
  }
}

Iterable<String> _detailCreatorNames(Map<String, Object?> detail) sync* {
  final createdBy = detail['created_by'];
  if (createdBy is List) {
    for (final item in createdBy) {
      if (item is! Map) continue;
      final name = _asString(item['name']) ?? '';
      if (name.isNotEmpty) yield name;
    }
  }
  final credits = detail['credits'];
  if (credits is Map && credits['crew'] is List) {
    for (final item in credits['crew'] as List) {
      if (item is! Map) continue;
      final job = (_asString(item['job']) ?? '').toLowerCase();
      if (job != 'director' && job != 'writer' && job != 'creator') continue;
      final name = _asString(item['name']) ?? '';
      if (name.isNotEmpty) yield name;
    }
  }
}

Set<String> _explicitCountryCodes({
  String? area,
  String? typeName,
  String? remarks,
  String? title,
}) {
  final text = normalizeTitle(
    [area ?? '', typeName ?? '', remarks ?? '', title ?? ''].join(' '),
  );
  if (text.isEmpty) return const {};
  final codes = <String>{};
  void add(String code, List<String> words) {
    for (final word in words) {
      if (text.contains(word)) {
        codes.add(code);
        return;
      }
    }
  }

  add('CN', [
    '中国',
    '中國',
    '大陆',
    '大陸',
    '内地',
    '內地',
    '国产',
    '國產',
    '华语',
    '華語',
    '国漫',
    '國漫',
    '陆剧',
    '陸劇',
  ]);
  add('HK', ['香港', '港剧', '港劇']);
  add('TW', ['台湾', '台灣', '台剧', '台劇']);
  add('JP', ['日本', '日剧', '日劇', '日影', '日漫']);
  add('KR', ['韩国', '韓國', '韩剧', '韓劇', '韩影', '韓影', '韩漫', '韓漫']);
  add('US', ['美国', '美國', '美剧', '美劇', '欧美', '歐美', '美漫']);
  add('GB', ['英国', '英國', '英剧', '英劇']);
  add('TH', ['泰国', '泰國', '泰剧', '泰劇']);
  add('IN', ['印度']);
  return codes;
}

Set<String> _tmdbCountryCodes(Map<String, Object?> detail) {
  final codes = <String>{};
  final origin = detail['origin_country'];
  if (origin is List) {
    for (final item in origin) {
      final code = (_asString(item) ?? '').trim().toUpperCase();
      if (code.isNotEmpty) codes.add(code);
    }
  }
  final prod = detail['production_countries'];
  if (prod is List) {
    for (final item in prod) {
      if (item is! Map) continue;
      final code = (_asString(item['iso_3166_1']) ?? '').trim().toUpperCase();
      if (code.isNotEmpty) codes.add(code);
      final name = normalizeTitle(_asString(item['name']) ?? '');
      if (name.contains('china') ||
          name.contains('中国') ||
          name.contains('中國') ||
          name.contains('大陆') ||
          name.contains('大陸') ||
          name.contains('内地') ||
          name.contains('內地')) {
        codes.add('CN');
      }
    }
  }
  return codes;
}

int _parsePositiveInt(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 0;
  final parsed = int.tryParse(trimmed);
  return parsed != null && parsed > 0 ? parsed : 0;
}

String? _asString(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  return value.toString();
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}
