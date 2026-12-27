/// 弹幕显示设置（Phase 9 · P0-7 + 安卓 dev2 弹幕设置升级对齐）。
///
/// 语义对齐安卓 `setting/DanmakuSetting.java` 的四页显示参数：
/// - 外观：`textScale`、`opacity`、`strokeWidth`、`textBold`、`colorMode`、`fontKey`；
/// - 时间：`scrollDurationMs`、`fixedDurationMs`、`timeOffsetMs`（±300s，播放会话临时偏移）；
/// - 轨道/密度：`areaRatio`、`lineSpacing`、`maxTracks`、`maxOnScreen`、`massiveMode`、`safeArea`；
/// - 显隐：`enabled`、`showScroll`、`showTop`、`showBottom`、`showReverse`、`showSpecial`。
library;

import 'dart:math' as math;

/// 弹幕色彩模式（对齐安卓 `DanmakuConfig.COLOR_MODE_*`）。
enum DanmakuColorMode {
  /// 保持弹幕原始颜色。
  original,

  /// 统一纯白，减少彩色弹幕干扰。
  white,

  /// 炫彩描边高亮。
  colorful;

  static DanmakuColorMode fromJson(Object? raw) {
    if (raw is String) {
      final name = raw.trim().toLowerCase();
      for (final mode in DanmakuColorMode.values) {
        if (mode.name == name) return mode;
      }
    }
    return DanmakuColorMode.original;
  }
}

/// 下标与安卓偏好及随机特效位序一致，只能在末尾追加。
enum DanmakuRichStrength { still, local, enhanced, prism }

enum DanmakuPrismEffect {
  aurora,
  stars,
  arc,
  embers,
  wave,
  meteor,
  crystal,
  impact,
  fan,
  beat,
  bubbles,
  orbit;

  static const allMask = (1 << 12) - 1;
  int get bit => 1 << index;

  static int sanitizeMask(int mask) {
    final known = mask & allMask;
    return known == 0 ? allMask : known;
  }
}

/// 弹幕显示设置。
class DanmakuStyle {
  const DanmakuStyle({
    this.enabled = true,
    this.opacity = 0.8,
    this.textScale = 1.0,
    this.textBold = false,
    this.fontKey = '',
    this.colorMode = DanmakuColorMode.original,
    this.richStyleEnabled = false,
    this.richStyleStrength = DanmakuRichStrength.local,
    this.richStyleRatio = 35,
    this.prismRandom = false,
    this.prismEffectMask = DanmakuPrismEffect.allMask,
    this.showScroll = true,
    this.showTop = true,
    this.showBottom = true,
    this.showReverse = true,
    this.showSpecial = true,
    this.strokeWidth = 1.2,
    this.scrollDurationMs = 20000,
    this.fixedDurationMs = 4000,
    this.areaRatio = 0.5,
    this.lineSpacing = 1.2,
    this.maxTracks = 0,
    this.maxOnScreen = 0,
    this.massiveMode = false,
    this.safeArea = true,
    this.timeOffsetMs = 0,
  });

  /// 与 Phase 3–9 默认渲染完全等价的默认值。
  static const DanmakuStyle defaults = DanmakuStyle();

  /// 临时时间偏移上限（±300s，对齐安卓 `DanmakuSetting` / 上游 ±300s）。
  static const int minTimeOffsetMs = -300000;
  static const int maxTimeOffsetMs = 300000;

  /// 总开关。
  final bool enabled;

  /// 整体不透明度（0.1..1.0）。
  final double opacity;

  /// 字号缩放（0.5..3.0）。
  final double textScale;

  /// 粗体开关（对齐安卓 `isTextBold`）。
  final bool textBold;

  /// 外部字体键（空串表示系统默认字体，对齐安卓 `getFontKey`）。
  final String fontKey;

  /// 弹幕色彩模式（原色 / 纯白 / 炫彩）。
  final DanmakuColorMode colorMode;

  /// 普通滚动弹幕的客户端装饰，与 mode 7 的 showSpecial 无关。
  final bool richStyleEnabled;
  final DanmakuRichStrength richStyleStrength;
  final int richStyleRatio;
  final bool prismRandom;
  final int prismEffectMask;

  int get activePrismMask =>
      richStyleEnabled &&
          richStyleStrength == DanmakuRichStrength.prism &&
          prismRandom
      ? DanmakuPrismEffect.sanitizeMask(prismEffectMask)
      : 0;

  final bool showScroll;
  final bool showTop;
  final bool showBottom;
  final bool showReverse;
  final bool showSpecial;

  /// 描边宽度（0..3，0 = 关闭描边）。
  final double strokeWidth;

  /// 滚动弹幕时长（2000..60000 ms）。
  final int scrollDurationMs;

  /// 顶部/底部弹幕停留时长（1000..10000 ms）。
  final int fixedDurationMs;

  /// 滚动区域占画面高度的比例（0.1..1.0）。
  final double areaRatio;

  /// 弹幕行距倍数（1.0..2.0）。
  final double lineSpacing;

  /// 最大轨道数（0..10，0 = 不限，只受 [areaRatio] 限制）。
  final int maxTracks;

  /// 同屏弹幕数量上限（0..500，0 = 不限）。
  final int maxOnScreen;

  /// 海量弹幕模式（轨道满时允许叠加而不丢弃）。
  final bool massiveMode;

  /// 为底部字幕预留安全区。
  final bool safeArea;

  /// 时间偏移（-300000..300000 ms，正数＝弹幕延后）。
  final int timeOffsetMs;

  /// 作用在播放位置上的偏移后的毫秒数（永不为负）。
  int offsetPositionMs(int positionMs) =>
      math.max(0, positionMs - timeOffsetMs);

  /// 剥离播放会话临时偏移，用于持久化到全局偏好。
  DanmakuStyle withoutSessionOffset() =>
      timeOffsetMs == 0 ? this : copyWith(timeOffsetMs: 0);

  /// 仅重置「外观/显示」页签参数。
  DanmakuStyle resetDisplay() => copyWith(
    enabled: defaults.enabled,
    opacity: defaults.opacity,
    textScale: defaults.textScale,
    strokeWidth: defaults.strokeWidth,
    textBold: defaults.textBold,
    colorMode: defaults.colorMode,
    richStyleEnabled: defaults.richStyleEnabled,
    richStyleStrength: defaults.richStyleStrength,
    richStyleRatio: defaults.richStyleRatio,
    prismRandom: defaults.prismRandom,
    prismEffectMask: defaults.prismEffectMask,
    fontKey: defaults.fontKey,
  );

  /// 仅重置「时间」页签参数（含临时偏移归零）。
  DanmakuStyle resetTiming() => copyWith(
    scrollDurationMs: defaults.scrollDurationMs,
    fixedDurationMs: defaults.fixedDurationMs,
    timeOffsetMs: defaults.timeOffsetMs,
  );

  /// 仅重置「轨道/密度与显隐」页签参数。
  DanmakuStyle resetTracks() => copyWith(
    areaRatio: defaults.areaRatio,
    lineSpacing: defaults.lineSpacing,
    maxTracks: defaults.maxTracks,
    maxOnScreen: defaults.maxOnScreen,
    massiveMode: defaults.massiveMode,
    safeArea: defaults.safeArea,
    showScroll: defaults.showScroll,
    showTop: defaults.showTop,
    showBottom: defaults.showBottom,
    showReverse: defaults.showReverse,
    showSpecial: defaults.showSpecial,
  );

  DanmakuStyle copyWith({
    bool? enabled,
    double? opacity,
    double? textScale,
    bool? textBold,
    String? fontKey,
    DanmakuColorMode? colorMode,
    bool? richStyleEnabled,
    DanmakuRichStrength? richStyleStrength,
    int? richStyleRatio,
    bool? prismRandom,
    int? prismEffectMask,
    bool? showScroll,
    bool? showTop,
    bool? showBottom,
    bool? showReverse,
    bool? showSpecial,
    double? strokeWidth,
    int? scrollDurationMs,
    int? fixedDurationMs,
    double? areaRatio,
    double? lineSpacing,
    int? maxTracks,
    int? maxOnScreen,
    bool? massiveMode,
    bool? safeArea,
    int? timeOffsetMs,
  }) {
    return DanmakuStyle(
      enabled: enabled ?? this.enabled,
      opacity: _clampDouble(opacity ?? this.opacity, 0.1, 1.0),
      textScale: _clampDouble(textScale ?? this.textScale, 0.5, 3.0),
      textBold: textBold ?? this.textBold,
      fontKey: (fontKey ?? this.fontKey).trim(),
      colorMode: colorMode ?? this.colorMode,
      richStyleEnabled: richStyleEnabled ?? this.richStyleEnabled,
      richStyleStrength: richStyleStrength ?? this.richStyleStrength,
      richStyleRatio: _clampInt(richStyleRatio ?? this.richStyleRatio, 0, 100),
      prismRandom: prismRandom ?? this.prismRandom,
      prismEffectMask: DanmakuPrismEffect.sanitizeMask(
        prismEffectMask ?? this.prismEffectMask,
      ),
      showScroll: showScroll ?? this.showScroll,
      showTop: showTop ?? this.showTop,
      showBottom: showBottom ?? this.showBottom,
      showReverse: showReverse ?? this.showReverse,
      showSpecial: showSpecial ?? this.showSpecial,
      strokeWidth: _clampDouble(strokeWidth ?? this.strokeWidth, 0, 3),
      scrollDurationMs: _clampInt(
        scrollDurationMs ?? this.scrollDurationMs,
        2000,
        60000,
      ),
      fixedDurationMs: _clampInt(
        fixedDurationMs ?? this.fixedDurationMs,
        1000,
        10000,
      ),
      areaRatio: _clampDouble(areaRatio ?? this.areaRatio, 0.1, 1.0),
      lineSpacing: _clampDouble(lineSpacing ?? this.lineSpacing, 1.0, 2.0),
      maxTracks: _clampInt(maxTracks ?? this.maxTracks, 0, 10),
      maxOnScreen: _clampInt(maxOnScreen ?? this.maxOnScreen, 0, 500),
      massiveMode: massiveMode ?? this.massiveMode,
      safeArea: safeArea ?? this.safeArea,
      timeOffsetMs: _clampInt(
        timeOffsetMs ?? this.timeOffsetMs,
        minTimeOffsetMs,
        maxTimeOffsetMs,
      ),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'enabled': enabled,
    'opacity': opacity,
    'textScale': textScale,
    if (textBold) 'textBold': textBold,
    if (fontKey.isNotEmpty) 'fontKey': fontKey,
    if (colorMode != DanmakuColorMode.original) 'colorMode': colorMode.name,
    if (richStyleEnabled) 'richStyleEnabled': true,
    if (richStyleStrength != defaults.richStyleStrength)
      'richStyleStrength': richStyleStrength.index,
    if (richStyleRatio != defaults.richStyleRatio)
      'richStyleRatio': richStyleRatio,
    if (prismRandom) 'prismRandom': true,
    if (prismEffectMask != defaults.prismEffectMask)
      'prismEffectMask': prismEffectMask,
    'showScroll': showScroll,
    'showTop': showTop,
    'showBottom': showBottom,
    if (!showReverse) 'showReverse': showReverse,
    if (!showSpecial) 'showSpecial': showSpecial,
    'strokeWidth': strokeWidth,
    'scrollDurationMs': scrollDurationMs,
    'fixedDurationMs': fixedDurationMs,
    'areaRatio': areaRatio,
    if (lineSpacing != defaults.lineSpacing) 'lineSpacing': lineSpacing,
    'maxTracks': maxTracks,
    if (maxOnScreen != defaults.maxOnScreen) 'maxOnScreen': maxOnScreen,
    if (massiveMode) 'massiveMode': massiveMode,
    if (!safeArea) 'safeArea': safeArea,
    'timeOffsetMs': timeOffsetMs,
  };

  /// 宽松解析：缺字段/类型不对回落到默认值；数值越界按 `copyWith` 的规则夹取。
  factory DanmakuStyle.fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    bool readBool(String key, bool fallback) {
      final value = map[key];
      return value is bool ? value : fallback;
    }

    double readDouble(String key, double fallback) {
      final value = map[key];
      if (value is num) return value.toDouble();
      return fallback;
    }

    int readInt(String key, int fallback) {
      final value = map[key];
      if (value is num && value.isFinite) return value.round();
      return fallback;
    }

    String readString(String key, String fallback) {
      final value = map[key];
      return value is String ? value : fallback;
    }

    const defaults = DanmakuStyle.defaults;
    return DanmakuStyle.defaults.copyWith(
      enabled: readBool('enabled', defaults.enabled),
      opacity: readDouble('opacity', defaults.opacity),
      textScale: readDouble('textScale', defaults.textScale),
      textBold: readBool('textBold', defaults.textBold),
      fontKey: readString('fontKey', defaults.fontKey),
      colorMode: DanmakuColorMode.fromJson(map['colorMode']),
      richStyleEnabled: readBool('richStyleEnabled', defaults.richStyleEnabled),
      richStyleStrength:
          DanmakuRichStrength.values[_clampInt(
            readInt('richStyleStrength', defaults.richStyleStrength.index),
            0,
            DanmakuRichStrength.values.length - 1,
          )],
      richStyleRatio: readInt('richStyleRatio', defaults.richStyleRatio),
      prismRandom: readBool('prismRandom', defaults.prismRandom),
      prismEffectMask: readInt('prismEffectMask', defaults.prismEffectMask),
      showScroll: readBool('showScroll', defaults.showScroll),
      showTop: readBool('showTop', defaults.showTop),
      showBottom: readBool('showBottom', defaults.showBottom),
      showReverse: readBool('showReverse', defaults.showReverse),
      showSpecial: readBool('showSpecial', defaults.showSpecial),
      strokeWidth: readDouble('strokeWidth', defaults.strokeWidth),
      scrollDurationMs: readInt('scrollDurationMs', defaults.scrollDurationMs),
      fixedDurationMs: readInt('fixedDurationMs', defaults.fixedDurationMs),
      areaRatio: readDouble('areaRatio', defaults.areaRatio),
      lineSpacing: readDouble('lineSpacing', defaults.lineSpacing),
      maxTracks: readInt('maxTracks', defaults.maxTracks),
      maxOnScreen: readInt('maxOnScreen', defaults.maxOnScreen),
      massiveMode: readBool('massiveMode', defaults.massiveMode),
      safeArea: readBool('safeArea', defaults.safeArea),
      timeOffsetMs: readInt('timeOffsetMs', defaults.timeOffsetMs),
    );
  }

  /// 是否为默认值（偏好存储据此决定是否写盘）。
  bool get isDefault => this == DanmakuStyle.defaults;

  @override
  bool operator ==(Object other) =>
      other is DanmakuStyle &&
      other.enabled == enabled &&
      other.opacity == opacity &&
      other.textScale == textScale &&
      other.textBold == textBold &&
      other.fontKey == fontKey &&
      other.colorMode == colorMode &&
      other.richStyleEnabled == richStyleEnabled &&
      other.richStyleStrength == richStyleStrength &&
      other.richStyleRatio == richStyleRatio &&
      other.prismRandom == prismRandom &&
      other.prismEffectMask == prismEffectMask &&
      other.showScroll == showScroll &&
      other.showTop == showTop &&
      other.showBottom == showBottom &&
      other.showReverse == showReverse &&
      other.showSpecial == showSpecial &&
      other.strokeWidth == strokeWidth &&
      other.scrollDurationMs == scrollDurationMs &&
      other.fixedDurationMs == fixedDurationMs &&
      other.areaRatio == areaRatio &&
      other.lineSpacing == lineSpacing &&
      other.maxTracks == maxTracks &&
      other.maxOnScreen == maxOnScreen &&
      other.massiveMode == massiveMode &&
      other.safeArea == safeArea &&
      other.timeOffsetMs == timeOffsetMs;

  @override
  int get hashCode => Object.hashAll([
    enabled,
    opacity,
    textScale,
    textBold,
    fontKey,
    colorMode,
    richStyleEnabled,
    richStyleStrength,
    richStyleRatio,
    prismRandom,
    prismEffectMask,
    showScroll,
    showTop,
    showBottom,
    showReverse,
    showSpecial,
    strokeWidth,
    scrollDurationMs,
    fixedDurationMs,
    areaRatio,
    lineSpacing,
    maxTracks,
    maxOnScreen,
    massiveMode,
    safeArea,
    timeOffsetMs,
  ]);

  @override
  String toString() =>
      'DanmakuStyle(enabled=$enabled, opacity=$opacity, '
      'textScale=$textScale, bold=$textBold, font=$fontKey, '
      'color=${colorMode.name}, scroll=$scrollDurationMs, '
      'area=$areaRatio, lineSpacing=$lineSpacing, tracks=$maxTracks, '
      'maxOnScreen=$maxOnScreen, offset=$timeOffsetMs)';
}

double _clampDouble(double value, double min, double max) =>
    value.isNaN ? min : value.clamp(min, max).toDouble();

int _clampInt(int value, int min, int max) =>
    value < min ? min : (value > max ? max : value);
