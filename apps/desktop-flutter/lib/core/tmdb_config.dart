/// TMDB 配置归一化与站点策略（`docs/phase4/design/03` §5、`01` §6）。
///
/// 这一层是**纯逻辑**：不依赖 Flutter，也不依赖 `dart:io`。
///
/// 上游对应实现：`bean/TmdbConfig`（308 行）、`setting/TmdbSitePolicy`。
///
/// 关键契约：
/// - `sanitize()` 的 13 条归一化规则顺序固定（`03` §5.2），其后是两条本地
///   追加规则：14（官方 `w780` 后景升级到 `w1280`）、15（后景跟随图片线路）。
/// - 站点策略判定顺序固定为 7 步（`01` §6.1），**不可调换**。
/// - 括号归一（`「」【】〔〕［］` → `[]`）必须实现，否则猫源默认规则一条也匹配不上。
/// - `[书]` 与 `[小说]`、`[漫]` 与 `[漫画]` **不可互换**（子串包含语义）。
library;

import 'tmdb_route.dart';

// ---------------------------------------------------------------------------
// 默认值（`03` §5.1）
// ---------------------------------------------------------------------------

const String tmdbDefaultApiBase = 'https://api.tmdb.org/3';
const String tmdbDefaultImageHost = 'https://images.tmdb.org';
const String tmdbDefaultImageBase = 'https://images.tmdb.org/t/p/w342';

/// 后景（详情页全屏背景）默认尺寸。
///
/// 用 `w1280` 而不是 `w780`：TMDB 官方后景尺寸只有 `w300/w780/w1280/original`
/// 四档，`w780` 在 1300+ 宽的窗口里被拉满会明显发虚（用户反馈 2026-10-10：
/// 「清晰度不够没有选原画吗？」）。实测同一张后景：`w780` 48KB、`w1280` 121KB、
/// `original` 983KB——`w1280` 在清晰度与流量之间最划算；用户想要更高清可在
/// 设置里自己改成 `original`。
const String tmdbDefaultBackdropSize = 'w1280';
const String tmdbDefaultBackdropBase =
    'https://images.tmdb.org/t/p/$tmdbDefaultBackdropSize';
const String tmdbDefaultLanguage = 'zh-CN';

/// TMDB 官方图床域名（含官方别名）。
///
/// 用来判断「后景还是不是官方默认地址」——换图片线路时只有官方默认值才跟随，
/// 用户自建/反代的后景一律不动。
const Set<String> tmdbOfficialImageHosts = {
  'images.tmdb.org',
  'image.tmdb.org',
  'media.themoviedb.org',
};

/// 是否是 TMDB 官方图床（按主机名判定，尺寸与路径不参与）。
bool tmdbIsOfficialImageHost(String value) {
  final host = Uri.tryParse(value.trim())?.host.toLowerCase() ?? '';
  return tmdbOfficialImageHosts.contains(host);
}

/// 默认不富集 TMDB 的站点规则（`01` §6.2）。
///
/// 非影视内容（音频/有声/小说/漫画/短剧/画）加上配置类站点。
///
/// **注意**：`[书]` 与 `[小说]`、`[漫]` 与 `[漫画]` 不可互替——匹配是子串包含，
/// `[书]` 命中 `[书]xxx` 但不命中 `[小说]xxx`，因为 `[小说]` 里 `[书` 后面跟的是
/// `说` 而非 `]`。`配置` 不带括号，纯文本子串匹配。
const List<String> tmdbDefaultDisabledRules = [
  '[音]',
  '[听]',
  '[书]',
  '[漫]',
  '[短]',
  '[设]',
  '[画]',
  '[漫画]',
  '[小说]',
  '配置',
  '[配]',
];

final RegExp _imageSizeSuffix = RegExp(r'/(?:w\d+|h\d+|original)$');
final RegExp _ipLikeHost = RegExp(r'^\d+\.\d+\.\d+\.\d+(:\d+)?$');

// ---------------------------------------------------------------------------
// 归一化辅助（`03` §5.2）
// ---------------------------------------------------------------------------

String _trimOr(String? value, String fallback) {
  final text = (value ?? '').trim();
  return text.isEmpty ? fallback : text;
}

String _trimTrailingSlash(String value) {
  var text = value.trim();
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}

bool _isHttpUrl(String value) =>
    value.startsWith('http://') || value.startsWith('https://');

/// `looksLikeHost`：含 `.` 或 `localhost` 或 IP 形态，且不含 `://`、空格，不以 `/` 开头。
bool _looksLikeHost(String value) {
  final text = _trimTrailingSlash(value);
  if (text.isEmpty ||
      text.contains('://') ||
      text.contains(' ') ||
      text.startsWith('/')) {
    return false;
  }
  final slash = text.indexOf('/');
  final host = slash < 0 ? text : text.substring(0, slash);
  return host.contains('.') ||
      host.toLowerCase() == 'localhost' ||
      _ipLikeHost.hasMatch(host);
}

String _ensureHttpScheme(String value) {
  if (value.isEmpty || _isHttpUrl(value)) return value;
  if (_looksLikeHost(value)) return 'https://${value.trim()}';
  return value;
}

String _joinUrl(String base, String path) =>
    '${_trimTrailingSlash(base)}/$path';

String _stripImageSize(String value) {
  var image = _trimTrailingSlash(value);
  while (_imageSizeSuffix.hasMatch(image)) {
    image = image.substring(0, image.lastIndexOf('/'));
    image = _trimTrailingSlash(image);
  }
  return image;
}

bool _isImageHost(String value) {
  final image = _trimTrailingSlash(value);
  return image.endsWith('/t/p') ||
      image == tmdbDefaultImageHost ||
      image.endsWith('.tmdb.org') ||
      _isHttpUrl(image) ||
      _looksLikeHost(image);
}

/// 由「图片主机或主机 + /t/p」补出某一档尺寸的图片基址（构建图片 URL 的前缀）。
///
/// 对反代同样成立：`https://<反代>/https://image.tmdb.org` 补出
/// `…/https://image.tmdb.org/t/p/w342`，wsrv 那种把目标地址放进查询参数的形态
/// 也落在同一份拼接里（尺寸段接在 `?url=` 的目标地址之后）。
String tmdbImageBaseOf(String value, String size) {
  final image = _stripImageSize(value);
  if (image.endsWith('/t/p')) return _joinUrl(image, size);
  return _joinUrl(_joinUrl(image, 't/p'), size);
}

String _normalizeApiBase(String value) {
  final api = _ensureHttpScheme(_trimTrailingSlash(value));
  if (api.endsWith('/3')) return api;
  return _joinUrl(api, '3');
}

/// 由「API 主机 / 线路值」补出以 `/3` 结尾的基址（自动哨兵原样返回）。
///
/// 自动模式要在多个候选之间切换，路径后缀必须与 `sanitize()` 完全一致，
/// 因此这一条归一化只能有一份实现。
String tmdbApiBaseOf(String value) {
  if (tmdbIsAutoRoute(value)) return tmdbAutoRoute;
  return _normalizeApiBase(_trimOr(value, tmdbDefaultApiBase));
}

String _normalizeImageInput(String value) {
  if (value.isEmpty) return value;
  return _ensureHttpScheme(value.trim());
}

/// access token 形态判定：以 `.` 分成 ≥ 3 段（JWT）。
bool _isAccessToken(String value) => value.trim().split('.').length >= 3;

List<String> _cleanList(List<String>? values) {
  final result = <String>[];
  if (values == null) return result;
  for (final value in values) {
    final item = value.trim();
    if (item.isNotEmpty && !result.contains(item)) result.add(item);
  }
  return result;
}

List<String> _mergeList(List<String> first, List<String> second) {
  final result = <String>[];
  for (final value in [...first, ...second]) {
    if (value.isNotEmpty && !result.contains(value)) result.add(value);
  }
  return result;
}

/// 括号写法归一（`01` §6.2）。
///
/// 同一分类标记在不同源里写作 `[音]`、`「音」`、`【音】`——猫源全用全角角括号，
/// TVBox 配置多用半角。一条规则该把这些写法都覆盖住，否则默认规则一条也匹配不上。
String normalizeBrackets(String value) => value
    .replaceAll('「', '[')
    .replaceAll('」', ']')
    .replaceAll('【', '[')
    .replaceAll('】', ']')
    .replaceAll('〔', '[')
    .replaceAll('〕', ']')
    .replaceAll('［', '[')
    .replaceAll('］', ']');

/// 子串包含匹配（归一后小写）。
bool _matches(List<String> rules, String value) {
  if (rules.isEmpty || value.isEmpty) return false;
  final target = normalizeBrackets(value).toLowerCase();
  for (final rule in rules) {
    final normalized = normalizeBrackets(rule.trim()).toLowerCase();
    if (normalized.isEmpty) continue;
    if (target.contains(normalized)) return true;
  }
  return false;
}

/// 精确匹配（归一后忽略大小写）。
bool _matchesExact(List<String> rules, String value) {
  if (rules.isEmpty || value.isEmpty) return false;
  final target = normalizeBrackets(value).trim();
  for (final rule in rules) {
    final normalized = normalizeBrackets(rule.trim());
    if (normalized.isEmpty) continue;
    if (target.toLowerCase() == normalized.toLowerCase()) return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// TmdbConfig
// ---------------------------------------------------------------------------

/// TMDB 配置（`03` §5.1）。字段与上游 `TmdbConfig` 逐字段对齐。
class TmdbConfig {
  const TmdbConfig({
    this.enabled = true,
    this.apiBase = tmdbAutoRoute,
    this.apiKey = '',
    this.accessToken = '',
    this.omdbApiKey = '',
    this.mdblistApiKey = '',
    this.language = tmdbDefaultLanguage,
    this.imageBase = tmdbAutoRoute,
    this.backdropBase = tmdbAutoRoute,
    this.enabledSites = const [],
    this.disabledSites = tmdbDefaultDisabledRules,
    this.allowedSites = const [],
    this.excludeKeywordsConfigured = true,
    this.smartMatch = true,
    this.heuristicSeasonGuessing = true,
    this._compatExcludeKeywords = const [],
    this._subscriptionApiKey,
  });

  final bool enabled;
  final String apiBase;
  final String apiKey;
  final String accessToken;

  /// 瞬时订阅凭据来源标记，copy/sanitize 保留，序列化永不包含。
  final String? _subscriptionApiKey;

  /// 仅用户配置可保存；延迟保存旧的有效快照也不能把订阅凭据写回。
  TmdbConfig get userSettings {
    final marker = _subscriptionApiKey?.trim();
    if (marker == null) return this;
    return TmdbConfig.fromMap({
      ...toJson(),
      'apiKey': apiKey.trim() == marker ? '' : apiKey,
      'accessToken': accessToken.trim() == marker ? '' : accessToken,
      'omdbApiKey': omdbApiKey.trim() == marker ? '' : omdbApiKey,
      'mdblistApiKey': mdblistApiKey.trim() == marker ? '' : mdblistApiKey,
    });
  }

  TmdbConfig withSubscriptionApiKey(String key) => TmdbConfig(
    enabled: enabled,
    apiBase: apiBase,
    apiKey: key,
    accessToken: '',
    omdbApiKey: omdbApiKey,
    mdblistApiKey: mdblistApiKey,
    language: language,
    imageBase: imageBase,
    backdropBase: backdropBase,
    enabledSites: enabledSites,
    disabledSites: disabledSites,
    allowedSites: allowedSites,
    excludeKeywordsConfigured: excludeKeywordsConfigured,
    smartMatch: smartMatch,
    heuristicSeasonGuessing: heuristicSeasonGuessing,
    subscriptionApiKey: key,
  );

  /// 用于详情页 IMDb / 烂番茄 / Metacritic 评分；为空时 PC 端一次都不请求 OMDb。
  final String omdbApiKey;

  /// 用于 MDBList 作品元数据和多平台评分；为空时一次都不请求 MDBList。
  final String mdblistApiKey;
  final String language;
  final String imageBase;
  final String backdropBase;
  final List<String> enabledSites;
  final List<String> disabledSites;
  final List<String> allowedSites;
  final bool excludeKeywordsConfigured;
  final bool smartMatch;
  final bool heuristicSeasonGuessing;

  /// 兼容旧版字段 `excludeKeywords` / `exclude` / `blockedKeywords` /
  /// `skipKeywords`，在 [sanitize] 第 10 步合并进 `disabledSites`。
  final List<String> _compatExcludeKeywords;

  /// 是否已配置凭据且总开关开启（`03` §5.2）。
  bool get isReady =>
      enabled && (accessToken.trim().isNotEmpty || apiKey.trim().isNotEmpty);

  /// 是否存在任何站点规则（`01` §6）。
  bool get hasSiteRules =>
      enabledSites.isNotEmpty ||
      allowedSites.isNotEmpty ||
      disabledSites.isNotEmpty;

  /// API 主机（去掉末尾 `/3` 与斜杠），供设置页展示。
  ///
  /// 自动线路没有固定主机，原样返回哨兵（设置页按它显示「自动」）。
  String get apiHost {
    if (tmdbIsAutoRoute(apiBase)) return tmdbAutoRoute;
    var api = _trimTrailingSlash(
      apiBase.isEmpty ? tmdbDefaultApiBase : apiBase,
    );
    if (api.endsWith('/3')) api = api.substring(0, api.length - 2);
    return _trimTrailingSlash(api);
  }

  /// 图片主机（去掉尺寸段与 `/t/p`）。自动线路原样返回哨兵。
  String get imageHost {
    if (tmdbIsAutoRoute(imageBase)) return tmdbAutoRoute;
    var base = _stripImageSize(
      imageBase.isEmpty ? tmdbDefaultImageBase : imageBase,
    );
    if (base.endsWith('/t/p')) base = base.substring(0, base.length - 4);
    base = _trimTrailingSlash(base);
    if (_isHttpUrl(base)) return base;
    final withScheme = _ensureHttpScheme(base);
    return _isHttpUrl(withScheme) ? withScheme : tmdbDefaultImageHost;
  }

  /// 站点是否允许被 TMDB 富集（`01` §6.1 的 7 步判定）。
  bool isSiteEnabled(String key, String name) {
    // 1. 黑名单精确命中 → 禁用（优先级最高）
    if (_matchesExact(disabledSites, key) ||
        _matchesExact(disabledSites, name)) {
      return false;
    }
    // 2. 白名单精确命中 → 启用
    if (_matchesExact(allowedSites, key) || _matchesExact(allowedSites, name)) {
      return true;
    }
    // 3. 启用规则精确命中 → 启用
    if (_matchesExact(enabledSites, key) || _matchesExact(enabledSites, name)) {
      return true;
    }
    // 4. 黑名单子串命中 → 禁用
    if (_matches(disabledSites, key) || _matches(disabledSites, name)) {
      return false;
    }
    // 5. 启用规则为空 → 允许
    if (enabledSites.isEmpty) return true;
    // 6. 启用规则子串命中 → 允许
    if (_matches(enabledSites, key) || _matches(enabledSites, name)) {
      return true;
    }
    // 7. 否则拒绝
    return false;
  }

  /// 从 JSON 构造并归一化（`03` §5.2）。无法解析时返回默认配置。
  static TmdbConfig fromJson(Object? value) {
    if (value is! Map) return const TmdbConfig();
    return TmdbConfig.fromMap(value.cast<Object?, Object?>());
  }

  /// 从 Map 构造并归一化。兼容上游全部别名键。
  static TmdbConfig fromMap(Map<Object?, Object?> map) {
    String pick(List<String> keys) {
      for (final key in keys) {
        final raw = map[key];
        if (raw is String && raw.trim().isNotEmpty) return raw.trim();
        if (raw is num || raw is bool) return raw.toString();
      }
      return '';
    }

    List<String>? pickList(List<String> keys) {
      for (final key in keys) {
        final raw = map[key];
        if (raw is List) {
          return raw
              .map((item) => item is String ? item.trim() : '$item'.trim())
              .where((item) => item.isNotEmpty)
              .toList();
        }
      }
      return null;
    }

    bool pickBool(String key, bool fallback) {
      final raw = map[key];
      if (raw is bool) return raw;
      if (raw is num) return raw != 0;
      if (raw is String) {
        final text = raw.trim().toLowerCase();
        if (text == 'true' || text == '1') return true;
        if (text == 'false' || text == '0') return false;
      }
      return fallback;
    }

    return TmdbConfig(
      enabled: pickBool('enabled', true),
      apiBase: pick(['apiBase', 'api_base']),
      apiKey: pick(['apiKey', 'apikey', 'api_key', 'tmdbApiKey', 'key']),
      accessToken: pick([
        'accessToken',
        'token',
        'readAccessToken',
        'bearerToken',
      ]),
      omdbApiKey: pick(['omdbApiKey', 'omdbKey', 'imdbApiKey']),
      mdblistApiKey: pick(['mdblistApiKey', 'mdblistKey']),
      language: pick(['language']),
      imageBase: pick(['imageBase', 'image_base']),
      backdropBase: pick(['backdropBase', 'backdrop_base']),
      enabledSites:
          pickList(['enabledSites', 'siteKeys', 'sites', 'matchSites']) ??
          const [],
      disabledSites: pickList(['disabledSites']) ?? const [],
      allowedSites:
          pickList(['allowedSites', 'includeSites', 'whitelistSites']) ??
          const [],
      excludeKeywordsConfigured:
          map.containsKey('excludeKeywordsConfigured') &&
          pickBool('excludeKeywordsConfigured', false),
      smartMatch: pickBool('smartMatch', true),
      heuristicSeasonGuessing: pickBool('heuristicSeasonGuessing', true),
      compatExcludeKeywords:
          pickList([
            'excludeKeywords',
            'exclude',
            'blockedKeywords',
            'skipKeywords',
          ]) ??
          const [],
    ).sanitize();
  }

  /// 13 条归一化规则（`03` §5.2）。顺序固定，不可调换。
  TmdbConfig sanitize() {
    // 1. apiBase：空值与 `auto` 都落到「自动线路」——默认就是自动（对齐安卓：
    // 没显式选过线路时按低延迟优先并允许失败切换）。`auto` 是语义哨兵，
    // 绝不能当主机名补协议/补 /3。
    final rawApi = _trimOr(apiBase, '');
    final api = rawApi.isEmpty || tmdbIsAutoRoute(rawApi)
        ? tmdbAutoRoute
        : _normalizeApiBase(rawApi);

    // 2/3. apiKey 与 accessToken
    final key = _trimOr(apiKey, '');
    var token = _trimOr(accessToken, '');
    if (token.isNotEmpty && token == key && !_isAccessToken(token)) {
      token = '';
    }

    // 4. language
    final lang = _trimOr(language, tmdbDefaultLanguage);

    // 5/6/7/8. 图片基址（`auto` 是哨兵，解析发生在读取时，见 TmdbRouteSelector；
    // 空值同样落到自动，即默认就是自动线路）
    final rawImage = _trimOr(imageBase, '');
    final imageAuto = rawImage.isEmpty || tmdbIsAutoRoute(rawImage);
    var image = imageAuto
        ? tmdbAutoRoute
        : _normalizeImageInput(rawImage);
    // 后景单独判：只在「显式 auto」或「图片自动且后景没写」时跟随自动。
    // 手改 settings.json 指定的自定义后景（含自选尺寸）必须留着——规则 14
    // 存在的前提就是用户能自己定这一项。
    final rawBackdrop = _trimOr(backdropBase, '');
    final backdropAuto =
        tmdbIsAutoRoute(rawBackdrop) || (imageAuto && rawBackdrop.isEmpty);
    var backdrop = backdropAuto
        ? tmdbAutoRoute
        : _normalizeImageInput(rawBackdrop);
    if (!imageAuto) {
      if (backdrop.isEmpty && _isImageHost(image)) {
        backdrop = tmdbImageBaseOf(image, tmdbDefaultBackdropSize);
      }
      if (_isImageHost(image)) image = tmdbImageBaseOf(image, 'w342');
    }
    // 后景单独归一：显式写了后景（含自选尺寸）时，即使图片是自动也要按规则 8
    // 补出尺寸段，否则用户手改的裸主机地址会停在没有 /t/p/<尺寸> 的形态上。
    if (!backdropAuto) {
      backdrop = _trimOr(backdrop, tmdbDefaultBackdropBase);
      if (_isImageHost(backdrop) && !backdrop.contains('/t/p/')) {
        backdrop = tmdbImageBaseOf(backdrop, tmdbDefaultBackdropSize);
      }
    }
    // 15. 图片线路跟随：海报换成反代/代理后，存量配置里的后景仍是官方默认地址，
    // 照旧走打不开的 `images.tmdb.org`——「换了图片线路」就只对海报生效。
    // 只在后景仍是官方默认值时跟随；用户显式指定的自定义后景（含规则 14 的
    // 自选尺寸）一律不动。
    if (!imageAuto &&
        !backdropAuto &&
        !tmdbIsOfficialImageHost(image) &&
        tmdbIsOfficialImageHost(backdrop)) {
      backdrop = tmdbImageBaseOf(image, tmdbDefaultBackdropSize);
    }
    // 存量配置升级：早期默认是 `w780`（仅 780px 宽），全屏铺开必然发虚
    // （用户反馈 2026-10-10：「清晰度不够没有选原画吗？」）。TMDB 官方后景尺寸
    // 只有 w300/w780/w1280/original 四档，`w780` 是最容易让人误以为“没选原画”的
    // 那一档，因此把**官方图床上的 w780 后景**自动升到 w1280；用户显式指定的
    // 其它尺寸（含 original、w300）与自建图床一律不动。
    if (backdrop.contains('images.tmdb.org/t/p/w780')) {
      backdrop = backdrop.replaceFirst('/w780', '/$tmdbDefaultBackdropSize');
    }

    // 9/10/11/12/13. 站点规则
    final cleanEnabled = _cleanList(enabledSites);
    final cleanDisabled = _mergeList(
      _cleanList(_compatExcludeKeywords),
      _cleanList(disabledSites),
    );
    final cleanAllowed = _cleanList(allowedSites);
    final excludeConfigured =
        excludeKeywordsConfigured || cleanDisabled.isNotEmpty;
    final finalDisabled = (!excludeConfigured && cleanDisabled.isEmpty)
        ? List<String>.from(tmdbDefaultDisabledRules)
        : cleanDisabled;

    return TmdbConfig(
      enabled: enabled,
      apiBase: api,
      apiKey: key,
      accessToken: token,
      omdbApiKey: _trimOr(omdbApiKey, ''),
      mdblistApiKey: _trimOr(mdblistApiKey, ''),
      language: lang,
      imageBase: image,
      backdropBase: backdrop,
      enabledSites: List.unmodifiable(cleanEnabled),
      disabledSites: List.unmodifiable(finalDisabled),
      allowedSites: List.unmodifiable(cleanAllowed),
      excludeKeywordsConfigured: excludeConfigured,
      smartMatch: smartMatch,
      heuristicSeasonGuessing: heuristicSeasonGuessing,
      subscriptionApiKey: _subscriptionApiKey?.trim(),
    );
  }

  /// 序列化。`includeCredentials = false` 时**不写出**任何凭据（`03` §5.5）。
  Map<String, Object?> toJson({bool includeCredentials = true}) => {
    'enabled': enabled,
    'apiBase': apiBase,
    if (includeCredentials) 'apiKey': _subscriptionApiKey == null ? apiKey : '',
    if (includeCredentials)
      'accessToken': _subscriptionApiKey == null ? accessToken : '',
    if (includeCredentials && omdbApiKey.isNotEmpty)
      'omdbApiKey':
          _subscriptionApiKey?.trim() == omdbApiKey.trim() &&
              _subscriptionApiKey != null
          ? ''
          : omdbApiKey,
    if (includeCredentials && mdblistApiKey.isNotEmpty)
      'mdblistApiKey':
          _subscriptionApiKey?.trim() == mdblistApiKey.trim() &&
              _subscriptionApiKey != null
          ? ''
          : mdblistApiKey,
    'language': language,
    'imageBase': imageBase,
    'backdropBase': backdropBase,
    'enabledSites': enabledSites,
    'disabledSites': disabledSites,
    'allowedSites': allowedSites,
    'excludeKeywordsConfigured': excludeKeywordsConfigured,
    'smartMatch': smartMatch,
    'heuristicSeasonGuessing': heuristicSeasonGuessing,
  };

  TmdbConfig copyWith({
    bool? enabled,
    String? apiBase,
    String? apiKey,
    String? accessToken,
    String? omdbApiKey,
    String? mdblistApiKey,
    String? language,
    String? imageBase,
    String? backdropBase,
    List<String>? enabledSites,
    List<String>? disabledSites,
    List<String>? allowedSites,
    bool? excludeKeywordsConfigured,
    bool? smartMatch,
    bool? heuristicSeasonGuessing,
  }) {
    final marker = _subscriptionApiKey?.trim();
    final nextApiKey = apiKey ?? this.apiKey;
    final nextAccessToken = accessToken ?? this.accessToken;
    final nextOmdbApiKey = omdbApiKey ?? this.omdbApiKey;
    final nextMdblistApiKey = mdblistApiKey ?? this.mdblistApiKey;
    return TmdbConfig(
      enabled: enabled ?? this.enabled,
      apiBase: apiBase ?? this.apiBase,
      apiKey: nextApiKey,
      accessToken: nextAccessToken,
      omdbApiKey: nextOmdbApiKey,
      mdblistApiKey: nextMdblistApiKey,
      language: language ?? this.language,
      imageBase: imageBase ?? this.imageBase,
      backdropBase: backdropBase ?? this.backdropBase,
      enabledSites: enabledSites ?? this.enabledSites,
      disabledSites: disabledSites ?? this.disabledSites,
      allowedSites: allowedSites ?? this.allowedSites,
      excludeKeywordsConfigured:
          excludeKeywordsConfigured ?? this.excludeKeywordsConfigured,
      smartMatch: smartMatch ?? this.smartMatch,
      heuristicSeasonGuessing:
          heuristicSeasonGuessing ?? this.heuristicSeasonGuessing,
      subscriptionApiKey: marker,
    );
  }

  /// 切换图片线路：海报与后景必须同线路。
  ///
  /// 设置页选内置预设时用这里，而不是直接 `copyWith(imageBase:)`——只换海报
  /// 不换后景，详情页背景照样走打不开的官方图床。自定义输入用
  /// [tmdbImageBaseOf] 推出的同线路后景（见设置页），两者结果一致。
  TmdbConfig withImageRoute(String value) {
    if (tmdbIsAutoRoute(value)) {
      return copyWith(
        imageBase: tmdbAutoRoute,
        backdropBase: tmdbAutoRoute,
      ).sanitize();
    }
    final image = _trimOr(value, tmdbDefaultImageBase);
    return copyWith(
      imageBase: image,
      backdropBase: tmdbImageBaseOf(image, tmdbDefaultBackdropSize),
    ).sanitize();
  }

  /// 重置为默认禁用规则（`04` §10.2「重置默认规则」）。
  TmdbConfig withDefaultDisabledRules() => copyWith(
    disabledSites: List<String>.from(tmdbDefaultDisabledRules),
    excludeKeywordsConfigured: true,
  );

  /// 凭据脱敏后的展示串（`03` §5.4）。
  ///
  /// 只保留末 4 位，其余替换为 `*`；长度 ≤ 4 时全部替换。
  String get redactedApiKey => redactCredential(apiKey);
  String get redactedAccessToken => redactCredential(accessToken);
  String get redactedOmdbApiKey => redactCredential(omdbApiKey);
  String get redactedMdblistApiKey => redactCredential(mdblistApiKey);

  @override
  String toString() =>
      'TmdbConfig(ready=$isReady enabled=$enabled lang=$language '
      'enabledSites=${enabledSites.length} '
      'disabledSites=${disabledSites.length} '
      'allowedSites=${allowedSites.length})';
}

/// 凭据脱敏（`03` §5.4）：只保留末 4 位。
String redactCredential(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return '';
  if (text.length <= 4) return '****';
  return '****${text.substring(text.length - 4)}';
}
