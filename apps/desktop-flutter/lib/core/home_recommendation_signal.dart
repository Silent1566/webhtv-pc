library;

import 'tmdb_identity.dart';

/// 首页及推荐体系中的交互来源标识。
///
/// 用于归因用户「查看详情 / 点击播放」究竟来自哪一条推荐源，
/// 从而在首页大推荐位排序中给高转化来源（例如个性推荐 · AI）更高加权。
enum HomeRecommendationOrigin {
  homeHero('home_hero'),
  recommendAi('recommend_ai'),
  recommendTmdb('recommend_tmdb'),
  recommendDouban('recommend_douban'),
  trendingTmdbTv('trending_tmdb_tv'),
  trendingTmdb('trending_tmdb'),
  hotTv('hot_tv'),
  hotMovie('hot_movie'),
  hotVariety('hot_variety'),
  resume('resume'),
  following('following'),
  detailRecommend('detail_recommend');

  const HomeRecommendationOrigin(this.wireName);

  final String wireName;

  bool get isDiscoverySource => switch (this) {
    HomeRecommendationOrigin.recommendAi ||
    HomeRecommendationOrigin.recommendTmdb ||
    HomeRecommendationOrigin.recommendDouban ||
    HomeRecommendationOrigin.trendingTmdbTv ||
    HomeRecommendationOrigin.trendingTmdb ||
    HomeRecommendationOrigin.hotTv ||
    HomeRecommendationOrigin.hotMovie ||
    HomeRecommendationOrigin.hotVariety => true,
    _ => false,
  };

  static HomeRecommendationOrigin? parse(Object? raw) {
    if (raw is! String) return null;
    final value = raw.trim().toLowerCase();
    for (final origin in values) {
      if (origin.wireName == value || origin.name.toLowerCase() == value) {
        return origin;
      }
    }
    return null;
  }
}

/// 交互动作类别：点击播放比仅查看详情具有更强的正向兴趣信号。
enum HomeInteractionAction {
  detail('detail', 1.0),
  play('play', 2.5);

  const HomeInteractionAction(this.wireName, this.weight);

  final String wireName;
  final double weight;

  static HomeInteractionAction? parse(Object? raw) {
    if (raw is! String) return null;
    switch (raw.trim().toLowerCase()) {
      case 'detail':
        return HomeInteractionAction.detail;
      case 'play':
        return HomeInteractionAction.play;
      default:
        return null;
    }
  }
}

/// 单条用户点击/播放归因信号。
class HomeInteractionSignal {
  const HomeInteractionSignal({
    required this.origin,
    required this.action,
    required this.workKey,
    required this.title,
    required this.timestampMs,
    this.tmdbId = 0,
    this.mediaType = '',
    this.genres = const [],
    this.countries = const [],
  });

  final HomeRecommendationOrigin origin;
  final HomeInteractionAction action;
  final String workKey;
  final String title;
  final int timestampMs;
  final int tmdbId;
  final String mediaType;
  final List<String> genres;
  final List<String> countries;

  TmdbMediaType? get parsedMediaType => TmdbMediaType.parse(mediaType);

  Map<String, Object?> toJson() => {
    'origin': origin.wireName,
    'action': action.wireName,
    'workKey': workKey,
    'title': title,
    'timestampMs': timestampMs,
    if (tmdbId > 0) 'tmdbId': tmdbId,
    if (mediaType.isNotEmpty) 'mediaType': mediaType,
    if (genres.isNotEmpty) 'genres': genres,
    if (countries.isNotEmpty) 'countries': countries,
  };

  static HomeInteractionSignal? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final origin = HomeRecommendationOrigin.parse(raw['origin']);
    final action = HomeInteractionAction.parse(raw['action']);
    final workKey = raw['workKey'];
    final title = raw['title'];
    final timestampMs = raw['timestampMs'];
    if (origin == null ||
        action == null ||
        workKey is! String ||
        workKey.trim().isEmpty ||
        title is! String ||
        timestampMs is! int ||
        timestampMs <= 0) {
      return null;
    }
    final rawGenres = raw['genres'];
    final rawCountries = raw['countries'];
    return HomeInteractionSignal(
      origin: origin,
      action: action,
      workKey: workKey.trim(),
      title: title.trim(),
      timestampMs: timestampMs,
      tmdbId: raw['tmdbId'] is int ? raw['tmdbId']! as int : 0,
      mediaType: raw['mediaType'] is String ? (raw['mediaType']! as String).trim() : '',
      genres: rawGenres is List
          ? [
              for (final g in rawGenres)
                if (g is String && g.trim().isNotEmpty) g.trim(),
            ].take(6).toList()
          : const [],
      countries: rawCountries is List
          ? [
              for (final c in rawCountries)
                if (c is String && c.trim().isNotEmpty) c.trim(),
            ].take(4).toList()
          : const [],
    );
  }
}

/// 将中英文国家/地区名或 ISO-3166 代码归一为标准大写双字母代码。
String normalizeOriginCountry(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  final upper = text.toUpperCase();
  if (_isoCountries.contains(upper)) return upper;
  final lower = text.toLowerCase();
  final exact = _countryAliases[lower];
  if (exact != null) return exact;
  for (final entry in _countrySubstringAliases) {
    if (lower.contains(entry.$1)) return entry.$2;
  }
  return '';
}

/// 缺失 origin_country 时，按原语言做保守国家回退（英文因跨美/英/加/澳不做强猜）。
String countryFromLanguage(String language) {
  switch (language.trim().toLowerCase()) {
    case 'zh':
    case 'cn':
      return 'CN';
    case 'ja':
      return 'JP';
    case 'ko':
      return 'KR';
    case 'th':
      return 'TH';
    case 'fr':
      return 'FR';
    case 'de':
      return 'DE';
    case 'es':
      return 'ES';
    case 'it':
      return 'IT';
    case 'ru':
      return 'RU';
    case 'hi':
      return 'IN';
    case 'sv':
      return 'SE';
    default:
      return '';
  }
}

/// 从 TMDB 详情 JSON 提取标准化的国家代码列表。
List<String> extractTmdbDetailCountries(Map<String, Object?> detail) {
  final result = <String>[];
  void add(Object? raw) {
    if (raw is! String) return;
    final code = normalizeOriginCountry(raw);
    if (code.isNotEmpty && !result.contains(code)) result.add(code);
  }

  final origin = detail['origin_country'];
  if (origin is List) {
    for (final entry in origin) {
      add(entry);
    }
  }
  final prod = detail['production_countries'];
  if (prod is List) {
    for (final entry in prod) {
      if (entry is Map) {
        add(entry['iso_3166_1']);
        add(entry['name']);
      }
    }
  }
  if (result.isEmpty) {
    final lang = detail['original_language'];
    if (lang is String) {
      final fallback = countryFromLanguage(lang);
      if (fallback.isNotEmpty) result.add(fallback);
    }
  }
  return result;
}

/// 从 TMDB 详情 JSON 提取标准化的题材标签列表。
List<String> extractTmdbDetailGenres(Map<String, Object?> detail) {
  final result = <String>[];
  void add(String tag) {
    if (tag.isNotEmpty && !result.contains(tag)) result.add(tag);
  }

  final genres = detail['genres'];
  if (genres is List) {
    for (final entry in genres) {
      if (entry is Map) {
        final id = entry['id'];
        if (id is int) {
          for (final tag in normalizeTmdbGenreId(id)) {
            add(tag);
          }
        }
        final name = entry['name'];
        if (name is String) {
          for (final tag in normalizeGenreTags(name)) {
            add(tag);
          }
        }
      }
    }
  }
  final ids = detail['genre_ids'];
  if (ids is List) {
    for (final id in ids) {
      if (id is int) {
        for (final tag in normalizeTmdbGenreId(id)) {
          add(tag);
        }
      }
    }
  }
  return result;
}

/// 将 TMDB 官方电影/剧集 genre_id 映射为标准题材桶。
List<String> normalizeTmdbGenreId(int id) => switch (id) {
  28 => const ['action'],
  12 => const ['adventure'],
  10759 => const ['action', 'adventure'],
  16 => const ['animation'],
  35 => const ['comedy'],
  80 => const ['crime'],
  99 => const ['documentary'],
  18 => const ['drama'],
  10751 => const ['family'],
  14 => const ['fantasy'],
  36 => const ['history'],
  27 => const ['horror'],
  10402 => const ['music'],
  9648 => const ['mystery'],
  10749 => const ['romance'],
  878 => const ['scifi'],
  10765 => const ['scifi', 'fantasy'],
  53 => const ['thriller'],
  10752 => const ['war'],
  10768 => const ['war', 'politics'],
  37 => const ['western'],
  10762 => const ['kids'],
  10764 => const ['reality'],
  10767 => const ['talk'],
  10766 => const ['soap'],
  10763 => const ['news'],
  _ => const [],
};

/// 将中英文题材/站源分类字符串拆解并归一为标准题材桶。
List<String> normalizeGenreTags(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const [];
  final parts = text.split(RegExp(r'[,，/、|｜;；&＆\s]+'));
  final tags = <String>[];
  void add(String tag) {
    if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
  }

  for (final part in parts) {
    final key = part.trim().toLowerCase();
    if (key.isEmpty) continue;
    final exact = _genreAliases[key];
    if (exact != null) {
      for (final tag in exact) {
        add(tag);
      }
      continue;
    }
    var matched = false;
    for (final entry in _genreSubstringAliases) {
      if (key.contains(entry.$1)) {
        add(entry.$2);
        matched = true;
      }
    }
    if (!matched && !_nonGenreLabels.contains(key)) {
      add(key);
    }
  }
  return tags;
}

/// 从站源分类/标签推断媒体类型（例如「国产剧/美剧/电视剧」→ tv，「电影」→ movie）。
TmdbMediaType? inferMediaTypeFromLabels(Iterable<String> labels) {
  for (final raw in labels) {
    final text = raw.trim().toLowerCase();
    if (text.isEmpty) continue;
    if (text == 'tv' ||
        text == 'series' ||
        text.contains('电视剧') ||
        text.contains('连续剧') ||
        text.contains('剧集') ||
        text.contains('国产剧') ||
        text.contains('内地剧') ||
        text.contains('美剧') ||
        text.contains('韩剧') ||
        text.contains('日剧') ||
        text.contains('港剧') ||
        text.contains('台剧') ||
        text.contains('泰剧') ||
        text.contains('英剧') ||
        text.contains('番剧') ||
        text.contains('综艺')) {
      return TmdbMediaType.tv;
    }
    if (text == 'movie' ||
        text == 'film' ||
        text.contains('电影') ||
        text.contains('影院')) {
      return TmdbMediaType.movie;
    }
  }
  return null;
}

const _isoCountries = <String>{
  'CN', 'HK', 'TW', 'JP', 'KR', 'US', 'GB', 'TH', 'FR', 'DE', 'IN',
  'CA', 'AU', 'ES', 'IT', 'RU', 'SE', 'DK', 'NO', 'NL', 'BE', 'MX',
  'BR', 'SG', 'MY', 'VN', 'ID', 'PH', 'TR', 'PL', 'IE', 'NZ', 'CH',
};

const _countryAliases = <String, String>{
  'china': 'CN',
  'mainland china': 'CN',
  'prc': 'CN',
  '中国': 'CN',
  '中国大陆': 'CN',
  '大陆': 'CN',
  '内地': 'CN',
  '国产': 'CN',
  '国产剧': 'CN',
  '内地剧': 'CN',
  '陆剧': 'CN',
  '国漫': 'CN',
  'hong kong': 'HK',
  '香港': 'HK',
  '中国香港': 'HK',
  '港剧': 'HK',
  'taiwan': 'TW',
  '台湾': 'TW',
  '中国台湾': 'TW',
  '台剧': 'TW',
  'japan': 'JP',
  '日本': 'JP',
  '日剧': 'JP',
  '日漫': 'JP',
  'south korea': 'KR',
  'korea': 'KR',
  'republic of korea': 'KR',
  '韩国': 'KR',
  '韩剧': 'KR',
  'united states': 'US',
  'united states of america': 'US',
  'usa': 'US',
  'america': 'US',
  '美国': 'US',
  '美剧': 'US',
  'united kingdom': 'GB',
  'uk': 'GB',
  'britain': 'GB',
  'great britain': 'GB',
  'england': 'GB',
  '英国': 'GB',
  '英剧': 'GB',
  'thailand': 'TH',
  '泰国': 'TH',
  '泰剧': 'TH',
  'france': 'FR',
  '法国': 'FR',
  'germany': 'DE',
  '德国': 'DE',
  'india': 'IN',
  '印度': 'IN',
  'canada': 'CA',
  '加拿大': 'CA',
  'australia': 'AU',
  '澳大利亚': 'AU',
  '澳洲': 'AU',
  'spain': 'ES',
  '西班牙': 'ES',
  'italy': 'IT',
  '意大利': 'IT',
  'russia': 'RU',
  '俄罗斯': 'RU',
  'sweden': 'SE',
  '瑞典': 'SE',
  'singapore': 'SG',
  '新加坡': 'SG',
};

const _countrySubstringAliases = <(String, String)>[
  ('香港', 'HK'),
  ('台湾', 'TW'),
  ('大陆', 'CN'),
  ('内地', 'CN'),
  ('国产', 'CN'),
  ('中国', 'CN'),
  ('日本', 'JP'),
  ('日剧', 'JP'),
  ('韩国', 'KR'),
  ('韩剧', 'KR'),
  ('美国', 'US'),
  ('美剧', 'US'),
  ('英国', 'GB'),
  ('英剧', 'GB'),
  ('泰国', 'TH'),
  ('泰剧', 'TH'),
  ('法国', 'FR'),
  ('德国', 'DE'),
  ('印度', 'IN'),
  ('西班牙', 'ES'),
  ('加拿大', 'CA'),
  ('澳大利亚', 'AU'),
];

const _genreAliases = <String, List<String>>{
  'drama': ['drama'],
  '剧情': ['drama'],
  'comedy': ['comedy'],
  '喜剧': ['comedy'],
  'action': ['action'],
  '动作': ['action'],
  'adventure': ['adventure'],
  '冒险': ['adventure'],
  'action & adventure': ['action', 'adventure'],
  '动作冒险': ['action', 'adventure'],
  'animation': ['animation'],
  'anime': ['animation'],
  '动画': ['animation'],
  '动漫': ['animation'],
  '番剧': ['animation'],
  'crime': ['crime'],
  '犯罪': ['crime'],
  'mystery': ['mystery'],
  '悬疑': ['mystery'],
  'sci-fi': ['scifi'],
  'science fiction': ['scifi'],
  '科幻': ['scifi'],
  'fantasy': ['fantasy'],
  '奇幻': ['fantasy'],
  'sci-fi & fantasy': ['scifi', 'fantasy'],
  'romance': ['romance'],
  '爱情': ['romance'],
  '言情': ['romance'],
  'thriller': ['thriller'],
  '惊悚': ['thriller'],
  'horror': ['horror'],
  '恐怖': ['horror'],
  'documentary': ['documentary'],
  '纪录': ['documentary'],
  '纪录片': ['documentary'],
  'family': ['family'],
  '家庭': ['family'],
  'history': ['history'],
  '历史': ['history'],
  '古装': ['costume'],
  '武侠': ['wuxia'],
  '仙侠': ['xianxia'],
  'war': ['war'],
  '战争': ['war'],
  'war & politics': ['war', 'politics'],
  'music': ['music'],
  '音乐': ['music'],
  'western': ['western'],
  '西部': ['western'],
  'reality': ['reality'],
  '真人秀': ['reality'],
  '综艺': ['reality'],
  'kids': ['kids'],
  '儿童': ['kids'],
  'talk': ['talk'],
  '脱口秀': ['talk'],
  'soap': ['soap'],
  '肥皂剧': ['soap'],
};

const _genreSubstringAliases = <(String, String)>[
  ('剧情', 'drama'),
  ('喜剧', 'comedy'),
  ('动作', 'action'),
  ('冒险', 'adventure'),
  ('动画', 'animation'),
  ('动漫', 'animation'),
  ('犯罪', 'crime'),
  ('刑侦', 'crime'),
  ('悬疑', 'mystery'),
  ('推理', 'mystery'),
  ('科幻', 'scifi'),
  ('奇幻', 'fantasy'),
  ('爱情', 'romance'),
  ('言情', 'romance'),
  ('甜宠', 'romance'),
  ('惊悚', 'thriller'),
  ('恐怖', 'horror'),
  ('纪录', 'documentary'),
  ('家庭', 'family'),
  ('历史', 'history'),
  ('古装', 'costume'),
  ('武侠', 'wuxia'),
  ('仙侠', 'xianxia'),
  ('战争', 'war'),
  ('综艺', 'reality'),
  ('真人秀', 'reality'),
];

const _nonGenreLabels = <String>{
  'movie', 'tv', 'series', '电影', '电视剧', '连续剧', '剧集',
  '国产剧', '内地剧', '美剧', '韩剧', '日剧', '港剧', '台剧', '泰剧', '英剧',
  '大陆', '内地', '国产', '香港', '台湾', '日本', '韩国', '美国', '英国', '泰国', '欧美',
};
