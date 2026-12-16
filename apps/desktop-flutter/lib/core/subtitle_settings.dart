/// 字幕源设置（`docs/phase9/design/02` §3、`docs/superpowers/plans/2026-11-15-subtitle-online-search.md`）。
///
/// 免密钥字幕源（迅雷、射手、SubtitleDB、Gestdown、Subtis）默认开启；需密钥源与 `autoMatch` 默认关闭，启动时不自动发外部请求。
library;

import 'subtitle_provider.dart' show kDefaultSubtitleLanguages;

class SubtitleSettings {
  SubtitleSettings({
    this.autoMatch = false,
    List<String>? preferredLanguages,
    this.httpEndpoint = '',
    this.httpToken = '',
    List<String>? localDirectories,
    this.assrtToken = '',
    this.xunleiEnabled = true,
    this.shooterEnabled = true,
    this.subtitleDbEnabled = true,
    this.gestdownEnabled = true,
    this.subtisEnabled = true,
    this.subdlEnabled = false,
    this.subdlToken = '',
    this.openSubtitlesEnabled = false,
    this.openSubtitlesToken = '',
    this.subSourceEnabled = false,
    this.subSourceToken = '',
  }) : preferredLanguages = List.unmodifiable(
         preferredLanguages ?? kDefaultSubtitleLanguages,
       ),
       localDirectories = List.unmodifiable(localDirectories ?? const []);

  /// 播放结果没有字幕时是否自动匹配。
  final bool autoMatch;

  /// 语言优先级（越靠前越优先）。
  final List<String> preferredLanguages;

  /// 通用 HTTP 字幕源的搜索地址；空表示未配置。
  final String httpEndpoint;

  /// HTTP 源令牌（可选，**不得进日志**）。
  final String httpToken;

  /// 本地字幕目录（递归两层）。
  final List<String> localDirectories;

  /// ASSRT 令牌（可选，**不得进日志**）；空 = 该源不启用。
  ///
  /// 与安卓 `AssrtSubtitleProvider.isEnabled()` 同语义：没有 token 就没有
  /// 该源，而不是「有源但永远 401」。
  final String assrtToken;

  /// 迅雷字幕源开关（免 token，按片名搜索）。
  final bool xunleiEnabled;

  /// 射手字幕源开关。
  ///
  /// 只在本地文件播放时有输入（按文件哈希搜索），网络流播放恒无结果；
  /// UI 必须写明这一点，否则看起来像源坏了。
  final bool shooterEnabled;

  final bool subtitleDbEnabled;
  final bool gestdownEnabled;
  final bool subtisEnabled;
  final bool subdlEnabled;
  final String subdlToken;
  final bool openSubtitlesEnabled;
  final String openSubtitlesToken;
  final bool subSourceEnabled;
  final String subSourceToken;

  bool get hasHttpProvider => httpEndpoint.trim().isNotEmpty;

  bool get hasLocalProvider =>
      localDirectories.any((dir) => dir.trim().isNotEmpty);

  bool get hasAssrt => assrtToken.trim().isNotEmpty;

  bool get hasXunlei => xunleiEnabled;

  bool get hasShooter => shooterEnabled;

  bool get hasSubtitleDb => subtitleDbEnabled;

  bool get hasGestdown => gestdownEnabled;

  bool get hasSubtis => subtisEnabled;

  bool get hasSubdl => subdlEnabled && subdlToken.trim().isNotEmpty;

  bool get hasOpenSubtitles =>
      openSubtitlesEnabled &&
      isPrintableAsciiSubtitleCredential(openSubtitlesToken);

  bool get hasSubSource =>
      subSourceEnabled && isPrintableAsciiSubtitleCredential(subSourceToken);

  bool get hasAnyProvider =>
      hasHttpProvider ||
      hasLocalProvider ||
      hasAssrt ||
      hasXunlei ||
      hasShooter ||
      hasSubtitleDb ||
      hasGestdown ||
      hasSubtis ||
      hasSubdl ||
      hasOpenSubtitles ||
      hasSubSource;

  bool get isEnabled => autoMatch && hasAnyProvider;

  /// 未启用的源 id，按注册顺序；用于「说真话」的空态。
  List<String> get disabledSourceIds => [
    if (!hasLocalProvider) 'local',
    if (!hasHttpProvider) 'http',
    if (!hasAssrt) 'assrt',
    if (!hasXunlei) 'xunlei',
    if (!hasShooter) 'shooter',
    if (!hasSubtitleDb) 'subtitledb',
    if (!hasGestdown) 'gestdown',
    if (!hasSubtis) 'subtis',
    if (!hasSubdl) 'subdl',
    if (!hasOpenSubtitles) 'opensubtitles',
    if (!hasSubSource) 'subsource',
  ];

  SubtitleSettings copyWith({
    bool? autoMatch,
    List<String>? preferredLanguages,
    String? httpEndpoint,
    String? httpToken,
    List<String>? localDirectories,
    String? assrtToken,
    bool? xunleiEnabled,
    bool? shooterEnabled,
    bool? subtitleDbEnabled,
    bool? gestdownEnabled,
    bool? subtisEnabled,
    bool? subdlEnabled,
    String? subdlToken,
    bool? openSubtitlesEnabled,
    String? openSubtitlesToken,
    bool? subSourceEnabled,
    String? subSourceToken,
  }) => SubtitleSettings(
    autoMatch: autoMatch ?? this.autoMatch,
    preferredLanguages: preferredLanguages ?? this.preferredLanguages,
    httpEndpoint: httpEndpoint ?? this.httpEndpoint,
    httpToken: httpToken ?? this.httpToken,
    localDirectories: localDirectories ?? this.localDirectories,
    assrtToken: assrtToken ?? this.assrtToken,
    xunleiEnabled: xunleiEnabled ?? this.xunleiEnabled,
    shooterEnabled: shooterEnabled ?? this.shooterEnabled,
    subtitleDbEnabled: subtitleDbEnabled ?? this.subtitleDbEnabled,
    gestdownEnabled: gestdownEnabled ?? this.gestdownEnabled,
    subtisEnabled: subtisEnabled ?? this.subtisEnabled,
    subdlEnabled: subdlEnabled ?? this.subdlEnabled,
    subdlToken: subdlToken ?? this.subdlToken,
    openSubtitlesEnabled: openSubtitlesEnabled ?? this.openSubtitlesEnabled,
    openSubtitlesToken: openSubtitlesToken ?? this.openSubtitlesToken,
    subSourceEnabled: subSourceEnabled ?? this.subSourceEnabled,
    subSourceToken: subSourceToken ?? this.subSourceToken,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'autoMatch': autoMatch,
    'preferredLanguages': preferredLanguages,
    if (httpEndpoint.trim().isNotEmpty) 'httpEndpoint': httpEndpoint.trim(),
    if (httpToken.trim().isNotEmpty) 'httpToken': httpToken.trim(),
    if (localDirectories.isNotEmpty)
      'localDirectories': [
        for (final dir in localDirectories)
          if (dir.trim().isNotEmpty) dir.trim(),
      ],
    if (assrtToken.trim().isNotEmpty) 'assrtToken': assrtToken.trim(),
    if (!xunleiEnabled) 'xunleiEnabled': false,
    if (!shooterEnabled) 'shooterEnabled': false,
    if (!subtitleDbEnabled) 'subtitleDbEnabled': false,
    if (!gestdownEnabled) 'gestdownEnabled': false,
    if (!subtisEnabled) 'subtisEnabled': false,
    if (subdlEnabled) 'subdlEnabled': true,
    if (subdlToken.trim().isNotEmpty) 'subdlToken': subdlToken.trim(),
    if (openSubtitlesEnabled) 'openSubtitlesEnabled': true,
    if (openSubtitlesToken.trim().isNotEmpty)
      'openSubtitlesToken': openSubtitlesToken.trim(),
    if (subSourceEnabled) 'subSourceEnabled': true,
    if (subSourceToken.trim().isNotEmpty)
      'subSourceToken': subSourceToken.trim(),
  };

  factory SubtitleSettings.fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    bool boolOf(String key, bool fallback) {
      final value = map[key];
      return value is bool ? value : fallback;
    }

    final languages = <String>[];
    final rawLanguages = map['preferredLanguages'];
    if (rawLanguages is List) {
      for (final item in rawLanguages) {
        if (item is String && item.trim().isNotEmpty) {
          languages.add(item.trim());
        }
      }
    }

    final directories = <String>[];
    final rawDirs = map['localDirectories'];
    if (rawDirs is List) {
      for (final item in rawDirs) {
        if (item is String && item.trim().isNotEmpty) {
          directories.add(item.trim());
        }
      }
    }

    return SubtitleSettings(
      autoMatch: boolOf('autoMatch', false),
      preferredLanguages: languages.isEmpty
          ? kDefaultSubtitleLanguages
          : languages,
      httpEndpoint: map['httpEndpoint'] is String
          ? (map['httpEndpoint'] as String).trim()
          : '',
      httpToken: map['httpToken'] is String
          ? (map['httpToken'] as String).trim()
          : '',
      localDirectories: directories,
      assrtToken: map['assrtToken'] is String
          ? (map['assrtToken'] as String).trim()
          : '',
      xunleiEnabled: boolOf('xunleiEnabled', true),
      shooterEnabled: boolOf('shooterEnabled', true),
      subtitleDbEnabled: boolOf('subtitleDbEnabled', true),
      gestdownEnabled: boolOf('gestdownEnabled', true),
      subtisEnabled: boolOf('subtisEnabled', true),
      subdlEnabled: boolOf('subdlEnabled', false),
      subdlToken: map['subdlToken'] is String
          ? (map['subdlToken'] as String).trim()
          : '',
      openSubtitlesEnabled: boolOf('openSubtitlesEnabled', false),
      openSubtitlesToken: map['openSubtitlesToken'] is String
          ? (map['openSubtitlesToken'] as String).trim()
          : '',
      subSourceEnabled: boolOf('subSourceEnabled', false),
      subSourceToken: map['subSourceToken'] is String
          ? (map['subSourceToken'] as String).trim()
          : '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SubtitleSettings &&
      other.autoMatch == autoMatch &&
      _listEquals(other.preferredLanguages, preferredLanguages) &&
      other.httpEndpoint == httpEndpoint &&
      other.httpToken == httpToken &&
      _listEquals(other.localDirectories, localDirectories) &&
      other.assrtToken == assrtToken &&
      other.xunleiEnabled == xunleiEnabled &&
      other.shooterEnabled == shooterEnabled &&
      other.subtitleDbEnabled == subtitleDbEnabled &&
      other.gestdownEnabled == gestdownEnabled &&
      other.subtisEnabled == subtisEnabled &&
      other.subdlEnabled == subdlEnabled &&
      other.subdlToken == subdlToken &&
      other.openSubtitlesEnabled == openSubtitlesEnabled &&
      other.openSubtitlesToken == openSubtitlesToken &&
      other.subSourceEnabled == subSourceEnabled &&
      other.subSourceToken == subSourceToken;

  @override
  int get hashCode => Object.hash(
    autoMatch,
    Object.hashAll(preferredLanguages),
    httpEndpoint,
    httpToken,
    Object.hashAll(localDirectories),
    assrtToken,
    xunleiEnabled,
    shooterEnabled,
    subtitleDbEnabled,
    gestdownEnabled,
    subtisEnabled,
    subdlEnabled,
    subdlToken,
    openSubtitlesEnabled,
    openSubtitlesToken,
    subSourceEnabled,
    subSourceToken,
  );

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

bool isPrintableAsciiSubtitleCredential(String value) {
  final token = value.trim();
  return token.isNotEmpty &&
      token.codeUnits.every((codeUnit) => codeUnit >= 32 && codeUnit < 127);
}
