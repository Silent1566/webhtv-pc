/// 播放参数与失败回退策略（`docs/phase9/design/01` §5）。
///
/// 纯数据 + 校验：不碰播放器、不读磁盘。播放器消费播放参数与手势选项；
/// 设置持久化消费 `toJson`/`fromJson`。
///
/// 缺省值**必须等价于当前行为**：缓存开、硬解自动、自动连播开、失败不自动回退
/// （[failureFallback] 默认 [PlayerFailureFallback.off]，2026-11 迭代 3-C 起）。
/// 两处刻意变更过的默认值：① [longPressSpeed] 默认 3×（此前写死 2×）；
/// ② [failureFallback] 默认 off（此前构造默认 line，等于未开启也自动换线路）。
/// 两处都是需求方明确要的变更，不是漏改。
library;

import 'package:flutter/foundation.dart' show listEquals;

import 'mpv_properties.dart';
import 'anime4k.dart';
import 'voice_enhancement.dart';
import 'playback_open_policy.dart';
import 'player_core.dart';
import 'player_tracks.dart';
import 'skip_plan.dart';
import 'skip_segment_colors.dart';

export 'player_core.dart';

/// 失败回退阶梯。
///
/// [off] 是**构造函数默认值**（2026-11 迭代 3-C 起）：自动换线路/换解析源必须
/// 由用户显式开启。老配置里显式存了 [line] 的仍然是 [line]——那是用户在设置页
/// 做过的选择，不静默改写；缺键与脏值才落到 [off]（见 [fromId]）。
enum PlayerFailureFallback {
  /// 不自动回退，直接把错误交给 UI。
  off('off', '不自动回退'),

  /// 只切当前线路内的下一个地址。
  line('line', '只切线路'),

  /// 线路失败后再试下一个解析接口。
  lineAndParse('line_parse', '线路 → 解析接口'),

  /// 线路、解析都失败后再尝试换源。
  lineAndParseAndSource('line_parse_source', '线路 → 解析 → 换源');

  const PlayerFailureFallback(this.id, this.label);

  /// 落盘标识，**不得改名**。
  final String id;

  final String label;

  static PlayerFailureFallback fromId(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final item in values) {
      if (item.id == value) return item;
    }
    // 缺键（老配置从没存过这一档）与脏值都落到 off：默认不自动切换。
    // **不**把历史默认 line 当成「用户的选择」——那只是旧版本的构造默认值，
    // 凭它替用户开启自动换线路，正是这次要修的行为。
    return PlayerFailureFallback.off;
  }

  bool get allowsParse => this == lineAndParse || this == lineAndParseAndSource;

  bool get allowsSource => this == lineAndParseAndSource;
}

/// HDR 色调映射算法（mpv `tone-mapping`）。
///
/// 只在「片源是 HDR、显示端只能吃 SDR」时起作用：把高动态范围压回可用亮度。
/// [auto] 是 mpv 默认，等价于改造前的行为。
enum HdrToneMapping {
  auto('auto', '自动（跟随内核）'),
  bt2390('bt.2390', 'BT.2390'),
  spline('spline', 'Spline'),
  mobius('mobius', 'Mobius'),
  reinhard('reinhard', 'Reinhard'),
  clip('clip', 'Clip（直接裁剪）');

  const HdrToneMapping(this.id, this.label);

  /// 落盘标识，**不得改名**；同时就是 mpv 的取值。
  final String id;

  final String label;

  /// 注入 mpv 的取值。
  String get mpvValue => id;

  static HdrToneMapping fromId(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final item in values) {
      if (item.id == value) return item;
    }
    return HdrToneMapping.auto;
  }
}

/// 峰值亮度计算（mpv `hdr-compute-peak`）。
///
/// [auto] 是 mpv 默认（内核按输出后端决定），因此默认值不改变既有行为。
enum HdrPeakCompute {
  auto('auto', 'auto', '自动（跟随内核）'),
  on('on', 'yes', '按帧计算（更亮，更吃性能）'),
  off('off', 'no', '不计算（按元数据静态压缩）');

  const HdrPeakCompute(this.id, this.mpvValue, this.label);

  /// 落盘标识，**不得改名**。
  final String id;

  /// 注入 mpv 的取值：`auto` / `yes` / `no`。
  final String mpvValue;

  final String label;

  static HdrPeakCompute fromId(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final item in values) {
      if (item.id == value) return item;
    }
    return HdrPeakCompute.auto;
  }
}

/// 画面左右半屏各自的双击动作；默认保持只切换全屏。
enum PlayerDoubleClickAction {
  toggleFullscreen('toggleFullscreen', '切换全屏'),
  togglePlayback('togglePlayback', '播放 / 暂停'),
  seekBackward('seekBackward', '快退'),
  seekForward('seekForward', '快进'),
  volumeUp('volumeUp', '音量增加'),
  volumeDown('volumeDown', '音量减少'),
  none('none', '无动作');

  const PlayerDoubleClickAction(this.id, this.label);

  final String id;
  final String label;

  bool get isSeek => this == seekBackward || this == seekForward;

  static PlayerDoubleClickAction fromId(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final item in values) {
      if (item.id.toLowerCase() == value) return item;
    }
    return toggleFullscreen;
  }
}

/// 播放器参数。
class PlayerOptions {
  const PlayerOptions({
    this.playbackCore = PlayerCore.mpv,
    this.hardwareDecoding = true,
    this.cache = true,
    this.showThumbnailPreview = false,
    this.dragPause = true,
    this.demuxerMaxBytesMiB = defaultDemuxerMaxMiB,
    this.demuxerMaxBackBytesMiB = defaultDemuxerBackMiB,
    this.audioPassthrough = false,
    this.audioNormalization = false,
    this.voiceEnhancement = VoiceEnhancementPreset.off,
    this.anime4k = Anime4kPreset.off,
    this.toneMapping = HdrToneMapping.auto,
    this.hdrPeakCompute = HdrPeakCompute.auto,
    this.autoNext = true,
    this.failureFallback = PlayerFailureFallback.off,
    this.preloadNext = false,
    SkipMode skipMode = SkipMode.off,
    int skipKinds = SkipKindBits.defaults,
    this.skipRemoteEnabled = true,
    this.skipSources = defaultSkipSources,
    this.skipSourceOrder = SkipSourceBits.ids,
    this.skipSegmentColors = const SkipSegmentColors(),
    this.showSkipSegmentHighlights = true,
    this.skipPrefetch = true,
    bool? autoSkipIntro,
    bool? autoSkipOutro,
    this.longPressSpeed = defaultLongPressSpeed,
    this.doubleClickLeft = PlayerDoubleClickAction.toggleFullscreen,
    this.doubleClickRight = PlayerDoubleClickAction.toggleFullscreen,
    this.lutPath = '',
    this.lutPresetId = '',
    this.subtitleOffsetMs = defaultTrackOffsetMs,
    this.audioOffsetMs = defaultTrackOffsetMs,
    this.secondarySubtitleId = secondarySubtitleOffId,
  }) : skipMode = autoSkipIntro == true || autoSkipOutro == true
           ? (skipMode == SkipMode.off ? SkipMode.auto : skipMode)
           : skipMode,
       // 旧参数的翻译：true 置位，false 清位，两者都没传时保留 skipKinds。
       skipKinds =
           (skipKinds |
               (autoSkipIntro == true ? SkipKindBits.intro : 0) |
               (autoSkipOutro == true ? SkipKindBits.outro : 0)) &
           ~((autoSkipIntro == false ? SkipKindBits.intro : 0) |
               (autoSkipOutro == false ? SkipKindBits.outro : 0));

  /// 默认值：与 Phase 0–8 的行为一致（唯一例外见 [longPressSpeed]：默认 3×）。
  const PlayerOptions.defaults() : this();

  static const int defaultDemuxerMaxMiB = 256;
  static const int defaultDemuxerBackMiB = 64;
  static const int minDemuxerMaxMiB = 16;
  static const int maxDemuxerMaxMiB = 2048;
  static const int minDemuxerBackMiB = 8;
  static const int maxDemuxerBackMiB = 512;

  /// 远端标定默认全开（IntroDB / TheIntroDB / TODB）。
  static const int defaultSkipSources = SkipSourceBits.defaults;

  /// 长按画面期间的临时倍速（松开恢复）的默认值与合法区间。
  ///
  /// 2026-11 起可配置；默认 3×（此前在 `_beginGestureSpeed` 里写死 2×）。
  /// 只影响长按手势，不改变正常播放速率，也不写 mpv 属性。
  static const double defaultLongPressSpeed = 3;
  static const double minLongPressSpeed = 2;
  static const double maxLongPressSpeed = 4;

  /// 设置页与右键菜单提供的常用档位（区间内还允许手改成别的值，见 [normalized]）。
  static const List<double> longPressSpeedChoices = [2, 2.5, 3, 4];

  final PlayerCore playbackCore;

  /// `hwdec=auto-safe`；关闭时 `no`。
  final bool hardwareDecoding;

  /// mpv `cache=yes/no`。
  final bool cache;

  /// 导航栏缩略图预览；默认关闭，开启可能增加网络请求。
  final bool showThumbnailPreview;

  /// 拖动进度条时先暂停，松手按拖动前的状态续播。
  ///
  /// 默认开：网络流每拖一格就 seek 一次，边播边丢缓冲会让拖动变成"拖不动"，
  /// 而且用户看不出松手后是继续播还是停住。关掉等于回到今天的手感（拖动中
  /// 继续播），只在本地文件、或者想边拖边看画面时才值得关。
  final bool dragPause;

  /// 前向 demuxer 缓存上限（MiB）。
  final int demuxerMaxBytesMiB;

  /// 回看缓存上限（MiB）。
  final int demuxerMaxBackBytesMiB;

  /// 音频直通（`audio-spdif`）。桌面默认关闭：直通需要接收端支持。
  final bool audioPassthrough;

  /// 全局实时音量归一（`af=dynaudnorm`，见 [audioNormalizationAf]）。
  /// 默认关闭，不改变音量偏好。
  final bool audioNormalization;

  final VoiceEnhancementPreset voiceEnhancement;
  final Anime4kPreset anime4k;

  /// HDR 色调映射算法（`tone-mapping`）。默认跟随内核。
  final HdrToneMapping toneMapping;

  /// 峰值亮度计算（`hdr-compute-peak`）。默认跟随内核。
  final HdrPeakCompute hdrPeakCompute;

  /// 真正播完后是否自动进下一集（`PlaybackRepeat.off` 时生效）。
  final bool autoNext;

  /// 失败回退阶梯（[PlayerFailureFallback]）。
  ///
  /// 它回答「回退能走多深」（只切线路 / 再试解析接口 / 再换源），**不**回答
  /// 「这次失败值不值得回退」——后者由失败性质决定，见
  /// [classifyPlaybackFailureClass]：403/404、401、网络不可达、超时是可回退的；
  /// 解码器缺失、格式不支持（`could not open codec` 等）换地址也打不开，
  /// 属于不可回退，硬试只会把黑屏时间拉长。
  ///
  /// **默认 [off]**：用户没有显式开启自动回退时，起播失败就停在失败态，由
  /// 失败态的三个出口（重试 / 续播 / 下一集）决定下一步。理由：自动换线路会
  /// 让用户在毫无预期的情况下被换到别的线路或解析源，画质、字幕、音轨都可能
  /// 变样，而用户根本不知道自己被换了——这比多看一眼错误提示更糟。
  ///
  /// 消费点：① [openPolicy] 会把 [off] 翻成「不允许重试/回退」；
  /// ② `lib/core/playback_fallback.dart` 的阶梯只在这个档位不是 [off] 时才
  /// 给出换线路/换解析源。
  final PlayerFailureFallback failureFallback;

  /// 允许在点播期间预载后续剧集的起播窗口。
  final bool preloadNext;

  /// 本次播放要用的打开策略：把设置页的两个开关翻成控制器认的策略对象。
  ///
  /// 唯一消费点是 `PlayerController.openWithRetry(policy:)`；传 `null` 时控制器
  /// 保持历史行为（超时/网络失败原地重试一次），因此这里不给「默认策略」暗开任何开关。
  /// [failureFallback] 为 [PlayerFailureFallback.off] 时策略不含重试，也不含回退。
  PlaybackOpenPolicy get openPolicy => PlaybackOpenPolicy(
    fallbackOnFailure: failureFallback != PlayerFailureFallback.off,
  );

  /// 跳过模式：关、静默跳、跳前询问（见 [SkipMode]）。
  final SkipMode skipMode;

  /// 允许自动跳过的片段类型位图（见 [SkipKindBits]）。
  final int skipKinds;

  /// 是否向远端数据源查询片头/片尾时间轴。
  final bool skipRemoteEnabled;

  /// 启用的远端数据源位图（见 [SkipSourceBits]）。
  final int skipSources;

  /// 来源优先级与开关分开保存，重新启用后仍沿用原顺序。
  final List<String> skipSourceOrder;

  /// 用户自定义的进度条片段颜色；与跳过模式和类型开关独立。
  final SkipSegmentColors skipSegmentColors;

  /// 仅控制进度条分类颜色，不影响片段识别、提示或自动跳过。
  final bool showSkipSegmentHighlights;
  final bool skipPrefetch;

  /// 旧字段的派生态：模式开着且类型位包含片头。
  bool get autoSkipIntro =>
      skipMode != SkipMode.off && (skipKinds & SkipKindBits.intro) != 0;

  /// 旧字段的派生态：模式开着且类型位包含片尾。
  bool get autoSkipOutro =>
      skipMode != SkipMode.off && (skipKinds & SkipKindBits.outro) != 0;

  /// 长按画面期间的临时倍速（松开恢复原速）。见 [defaultLongPressSpeed]。
  final double longPressSpeed;

  final PlayerDoubleClickAction doubleClickLeft;
  final PlayerDoubleClickAction doubleClickRight;

  /// 选中的 LUT 文件路径；空串表示未启用。
  final String lutPath;

  bool get hasLut => lutPath.trim().isNotEmpty;

  /// 选中的内置预设 id（`builtinLutPresets` 里的一项）；空串表示选的是用户文件或未选。
  ///
  /// 它**不参与**播放：mpv 注入只看 [lutPath]。存它是为了让界面在缓存被清理、
  /// 或换了机器之后仍知道「当前是哪一档」，并按 id 重新落盘。
  final String lutPresetId;

  /// 字幕/音轨时间偏移（毫秒）的默认值。
  ///
  /// 合法区间由 [TrackOffset.maxMilliseconds]（±60 s）定义，**夹取而不拒绝**
  /// （见 [normalized]）：越界不是「另一个合法意图」，而是手滑或手改配置写错
  /// 位数；夹住保证「记住的那一档仍然生效」，最多顶到 ±60 s，用户仍看得见。
  static const int defaultTrackOffsetMs = 0;

  /// 字幕时间偏移（毫秒，正数＝字幕晚出）。见 [TrackOffset]。
  ///
  /// 需要配字幕轨时用；单位是毫秒，写 mpv 时才换算成秒
  /// （[TrackOffset.mpvValue]）。
  final int subtitleOffsetMs;

  /// 音轨时间偏移（毫秒，正数＝声音晚出）。见 [TrackOffset]。
  final int audioOffsetMs;

  /// 次字幕轨（mpv `secondary-sid`）：[secondarySubtitleOffId]（默认关闭）、
  /// `auto`，或引擎轨道号。
  ///
  /// 为什么要落盘：双字幕是「同一部剧一直想开两条字幕」的偏好，每次开播都要
  /// 重选一遍，等于没有这个功能。
  ///
  /// **缺键读成「关闭」**（见 [fromJson]），不改变既有行为。**主次同轨的回落
  /// 不在这里判断**——本对象不知道主字幕是哪条；判定在
  /// [normalizeSecondarySubtitleId]，拿到主字幕的调用方用 [withSecondarySubtitle]
  /// 传进来，或自己调那个函数后 [copyWith]。
  final String secondarySubtitleId;

  /// 写回一次次字幕选择：主次同轨、以及白名单不认的形态都回落「关闭」。
  ///
  /// 判定全在 core（[normalizeSecondarySubtitleId] + mpv 白名单），界面只传
  /// 「用户点了哪一项」和「此刻主字幕是哪一条」，不自己判——把规则留在两处，
  /// 迟早出现「界面显示开着、内核写的是 no」。
  PlayerOptions withSecondarySubtitle({
    required String id,
    String? primaryId,
  }) => copyWith(
    secondarySubtitleId: _acceptedSecondarySubtitleId(
      normalizeSecondarySubtitleId(selectedId: id, primaryId: primaryId),
    ),
  );

  /// 取某一类轨的当前偏移（毫秒已在这个对象里夹进 ±60 s）。
  TrackOffset trackOffset(TrackOffsetKind kind) => TrackOffset(
    kind: kind,
    milliseconds: kind == TrackOffsetKind.subtitle
        ? subtitleOffsetMs
        : audioOffsetMs,
  );

  /// 写回一条偏移。毫秒已由 [TrackOffset] 夹好，这里不再判断区间。
  PlayerOptions withTrackOffset(TrackOffset offset) =>
      offset.kind == TrackOffsetKind.subtitle
      ? copyWith(subtitleOffsetMs: offset.milliseconds)
      : copyWith(audioOffsetMs: offset.milliseconds);

  /// 夹到合法区间并在类型异常时回落默认。
  PlayerOptions normalized() {
    int clamp(int value, int min, int max, int fallback) {
      if (value < min || value > max) {
        if (value < min) return min;
        if (value > max) return max;
        return fallback;
      }
      return value;
    }

    // 非有限值（NaN/Infinity）没有"夹"的意义，直接回落默认。
    final speed = longPressSpeed.isFinite
        ? longPressSpeed.clamp(minLongPressSpeed, maxLongPressSpeed).toDouble()
        : defaultLongPressSpeed;

    return PlayerOptions(
      playbackCore: playbackCore,
      hardwareDecoding: hardwareDecoding,
      cache: cache,
      showThumbnailPreview: showThumbnailPreview,
      dragPause: dragPause,
      demuxerMaxBytesMiB: clamp(
        demuxerMaxBytesMiB,
        minDemuxerMaxMiB,
        maxDemuxerMaxMiB,
        defaultDemuxerMaxMiB,
      ),
      demuxerMaxBackBytesMiB: clamp(
        demuxerMaxBackBytesMiB,
        minDemuxerBackMiB,
        maxDemuxerBackMiB,
        defaultDemuxerBackMiB,
      ),
      audioPassthrough: audioPassthrough,
      audioNormalization: audioNormalization,
      voiceEnhancement: voiceEnhancement,
      anime4k: anime4k,
      toneMapping: toneMapping,
      hdrPeakCompute: hdrPeakCompute,
      autoNext: autoNext,
      failureFallback: failureFallback,
      preloadNext: preloadNext,
      skipMode: skipMode,
      skipKinds: clamp(
        skipKinds,
        SkipKindBits.none,
        SkipKindBits.all,
        SkipKindBits.defaults,
      ),
      skipRemoteEnabled: skipRemoteEnabled,
      skipSourceOrder: SkipSourceBits.normalizeOrder(skipSourceOrder),
      skipSegmentColors: skipSegmentColors.normalized(),
      showSkipSegmentHighlights: showSkipSegmentHighlights,
      skipPrefetch: skipPrefetch,
      // 上界是「全部已知源位」，不是「出厂默认源位」：新增第 4 个源时
      // [SkipSourceBits.allBits] 会跟着长，[SkipSourceBits.defaults] 不会。
      skipSources: clamp(
        skipSources,
        SkipSourceBits.none,
        SkipSourceBits.allBits,
        SkipSourceBits.defaults,
      ),
      longPressSpeed: speed,
      doubleClickLeft: doubleClickLeft,
      doubleClickRight: doubleClickRight,
      lutPath: lutPath.trim(),
      lutPresetId: lutPresetId.trim(),
      // 夹取而不是拒绝，理由见 [defaultTrackOffsetMs]。
      subtitleOffsetMs: TrackOffset.clampMilliseconds(subtitleOffsetMs),
      audioOffsetMs: TrackOffset.clampMilliseconds(audioOffsetMs),
      // 与偏移同样「夹取而不拒绝」：脏值回落「关闭」，界面与内核两边都不会
      // 出现这条属性认不出的取值。
      secondarySubtitleId: _acceptedSecondarySubtitleId(secondarySubtitleId),
    );
  }

  /// 要注入 mpv 的属性。空值/默认项也写：保证切换设置后不回落到引擎旧值。
  Map<String, String> get mpvProperties => <String, String>{
    'hwdec': hardwareDecoding ? 'auto-safe' : 'no',
    'cache': cache ? 'yes' : 'no',
    'demuxer-max-bytes': '${demuxerMaxBytesMiB * 1024 * 1024}',
    'demuxer-max-back-bytes': '${demuxerMaxBackBytesMiB * 1024 * 1024}',
    'audio-spdif': audioPassthrough ? 'ac3,eac3,dts' : '',
    'af': voiceEnhancement.audioFilter(normalize: audioNormalization),
    'tone-mapping': toneMapping.mpvValue,
    'hdr-compute-peak': hdrPeakCompute.mpvValue,
    // 偏移必须跟着整表一起注入：mpv 的 `sub-delay`/`audio-delay` 是**按文件**
    // 的选项，换集/换源会回到 0；不在这里写一遍，「记住的偏移」下一集就失效，
    // 而界面还显示着上一集的值。
    'sub-delay': mpvSecondsFromMilliseconds(subtitleOffsetMs),
    'audio-delay': mpvSecondsFromMilliseconds(audioOffsetMs),
  };

  PlayerOptions copyWith({
    PlayerCore? playbackCore,
    bool? hardwareDecoding,
    bool? cache,
    bool? showThumbnailPreview,
    bool? dragPause,
    int? demuxerMaxBytesMiB,
    int? demuxerMaxBackBytesMiB,
    bool? audioPassthrough,
    bool? audioNormalization,
    VoiceEnhancementPreset? voiceEnhancement,
    Anime4kPreset? anime4k,
    HdrToneMapping? toneMapping,
    HdrPeakCompute? hdrPeakCompute,
    bool? autoNext,
    PlayerFailureFallback? failureFallback,
    bool? preloadNext,
    SkipMode? skipMode,
    int? skipKinds,
    bool? skipRemoteEnabled,
    int? skipSources,
    List<String>? skipSourceOrder,
    SkipSegmentColors? skipSegmentColors,
    bool? showSkipSegmentHighlights,
    bool? skipPrefetch,
    bool? autoSkipIntro,
    bool? autoSkipOutro,
    double? longPressSpeed,
    PlayerDoubleClickAction? doubleClickLeft,
    PlayerDoubleClickAction? doubleClickRight,
    String? lutPath,
    String? lutPresetId,
    int? subtitleOffsetMs,
    int? audioOffsetMs,
    String? secondarySubtitleId,
  }) => PlayerOptions(
    playbackCore: playbackCore ?? this.playbackCore,
    hardwareDecoding: hardwareDecoding ?? this.hardwareDecoding,
    cache: cache ?? this.cache,
    showThumbnailPreview: showThumbnailPreview ?? this.showThumbnailPreview,
    dragPause: dragPause ?? this.dragPause,
    demuxerMaxBytesMiB: demuxerMaxBytesMiB ?? this.demuxerMaxBytesMiB,
    demuxerMaxBackBytesMiB:
        demuxerMaxBackBytesMiB ?? this.demuxerMaxBackBytesMiB,
    audioPassthrough: audioPassthrough ?? this.audioPassthrough,
    audioNormalization: audioNormalization ?? this.audioNormalization,
    voiceEnhancement: voiceEnhancement ?? this.voiceEnhancement,
    anime4k: anime4k ?? this.anime4k,
    toneMapping: toneMapping ?? this.toneMapping,
    hdrPeakCompute: hdrPeakCompute ?? this.hdrPeakCompute,
    autoNext: autoNext ?? this.autoNext,
    failureFallback: failureFallback ?? this.failureFallback,
    preloadNext: preloadNext ?? this.preloadNext,
    skipMode: skipMode ?? this.skipMode,
    skipKinds: skipKinds ?? this.skipKinds,
    skipRemoteEnabled: skipRemoteEnabled ?? this.skipRemoteEnabled,
    skipSources: skipSources ?? this.skipSources,
    skipSourceOrder: skipSourceOrder ?? this.skipSourceOrder,
    skipSegmentColors: skipSegmentColors ?? this.skipSegmentColors,
    showSkipSegmentHighlights:
        showSkipSegmentHighlights ?? this.showSkipSegmentHighlights,
    skipPrefetch: skipPrefetch ?? this.skipPrefetch,
    autoSkipIntro: autoSkipIntro,
    autoSkipOutro: autoSkipOutro,
    longPressSpeed: longPressSpeed ?? this.longPressSpeed,
    doubleClickLeft: doubleClickLeft ?? this.doubleClickLeft,
    doubleClickRight: doubleClickRight ?? this.doubleClickRight,
    lutPath: lutPath ?? this.lutPath,
    lutPresetId: lutPresetId ?? this.lutPresetId,
    subtitleOffsetMs: subtitleOffsetMs ?? this.subtitleOffsetMs,
    audioOffsetMs: audioOffsetMs ?? this.audioOffsetMs,
    secondarySubtitleId: secondarySubtitleId ?? this.secondarySubtitleId,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'playbackCore': playbackCore.id,
    'hardwareDecoding': hardwareDecoding,
    'cache': cache,
    'showThumbnailPreview': showThumbnailPreview,
    'dragPause': dragPause,
    'demuxerMaxBytesMiB': demuxerMaxBytesMiB,
    'demuxerMaxBackBytesMiB': demuxerMaxBackBytesMiB,
    'audioPassthrough': audioPassthrough,
    'audioNormalization': audioNormalization,
    'voiceEnhancement': voiceEnhancement.id,
    'anime4k': anime4k.id,
    'toneMapping': toneMapping.id,
    'hdrPeakCompute': hdrPeakCompute.id,
    'autoNext': autoNext,
    'failureFallback': failureFallback.id,
    'preloadNext': preloadNext,
    'skipMode': skipMode.name,
    'skipKinds': skipKinds,
    'skipRemoteEnabled': skipRemoteEnabled,
    'skipSources': skipSources,
    'skipSourceOrder': skipSourceOrder,
    'skipSegmentColors': skipSegmentColors.toJson(),
    'showSkipSegmentHighlights': showSkipSegmentHighlights,
    'skipPrefetch': skipPrefetch,
    // 旧键照写派生值：老版本读新配置时仍能认出「跳过片头/片尾」。
    'autoSkipIntro': autoSkipIntro,
    'autoSkipOutro': autoSkipOutro,
    'longPressSpeed': longPressSpeed,
    'doubleClickLeft': doubleClickLeft.id,
    'doubleClickRight': doubleClickRight.id,
    'lutPath': lutPath,
    'lutPresetId': lutPresetId,
    'subtitleOffsetMs': subtitleOffsetMs,
    'audioOffsetMs': audioOffsetMs,
    'secondarySubtitleId': secondarySubtitleId,
  };

  /// 宽松解析：任何缺失/非法字段回落默认，**不抛异常**（设置文件可能被手改）。
  factory PlayerOptions.fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    bool boolOf(String key, bool fallback) {
      final value = map[key];
      return value is bool ? value : fallback;
    }

    int intOf(String key, int fallback) {
      final value = map[key];
      return value is num ? value.toInt() : fallback;
    }

    double doubleOf(String key, double fallback) {
      final value = map[key];
      return value is num && value.isFinite ? value.toDouble() : fallback;
    }

    // 片头/片尾：新键优先；只有旧布尔键时按旧语义折成「模式 + 类型位」。
    //
    // 旧配置里没有任何「回顾」信息，所以迁移只能还原用户真开过的那两类；两个
    // 都为 false（等于从没用过这功能）时回落到出厂默认，而不是留下一张空表——
    // 否则用户日后打开「自动跳过」会发现片头片尾都不跳。
    final hasSkipMode = map.containsKey('skipMode');
    final hasLegacySkip =
        map.containsKey('autoSkipIntro') || map.containsKey('autoSkipOutro');
    final legacyIntro = boolOf('autoSkipIntro', false);
    final legacyOutro = boolOf('autoSkipOutro', false);
    final legacyKinds =
        (legacyIntro ? SkipKindBits.intro : 0) |
        (legacyOutro ? SkipKindBits.outro : 0);

    return PlayerOptions(
      playbackCore: PlayerCore.fromId(map['playbackCore']),
      hardwareDecoding: boolOf('hardwareDecoding', true),
      cache: boolOf('cache', true),
      showThumbnailPreview: boolOf('showThumbnailPreview', false),
      // 旧 settings.json 里没有这个键：缺键即默认开（不是"缺键即关"）。
      dragPause: boolOf('dragPause', true),
      demuxerMaxBytesMiB: intOf('demuxerMaxBytesMiB', defaultDemuxerMaxMiB),
      demuxerMaxBackBytesMiB: intOf(
        'demuxerMaxBackBytesMiB',
        defaultDemuxerBackMiB,
      ),
      audioPassthrough: boolOf('audioPassthrough', false),
      audioNormalization: boolOf('audioNormalization', false),
      voiceEnhancement: VoiceEnhancementPreset.fromId(map['voiceEnhancement']),
      anime4k: Anime4kPreset.fromId(map['anime4k']),
      toneMapping: HdrToneMapping.fromId(map['toneMapping']),
      hdrPeakCompute: HdrPeakCompute.fromId(map['hdrPeakCompute']),
      autoNext: boolOf('autoNext', true),
      failureFallback: PlayerFailureFallback.fromId(map['failureFallback']),
      preloadNext: boolOf('preloadNext', false),
      skipMode: hasSkipMode
          ? SkipMode.fromName(map['skipMode'])
          : (legacyIntro || legacyOutro ? SkipMode.auto : SkipMode.off),
      skipKinds: hasSkipMode || !hasLegacySkip
          ? intOf('skipKinds', SkipKindBits.defaults)
          : (legacyKinds == 0 ? SkipKindBits.defaults : legacyKinds),
      skipRemoteEnabled: boolOf('skipRemoteEnabled', true),
      skipSources: intOf('skipSources', defaultSkipSources),
      skipSourceOrder: SkipSourceBits.normalizeOrder(map['skipSourceOrder']),
      skipSegmentColors: SkipSegmentColors.fromJson(map['skipSegmentColors']),
      showSkipSegmentHighlights: boolOf('showSkipSegmentHighlights', true),
      skipPrefetch: boolOf('skipPrefetch', true),
      longPressSpeed: doubleOf('longPressSpeed', defaultLongPressSpeed),
      doubleClickLeft: PlayerDoubleClickAction.fromId(map['doubleClickLeft']),
      doubleClickRight: PlayerDoubleClickAction.fromId(map['doubleClickRight']),
      lutPath: map['lutPath'] is String
          ? (map['lutPath'] as String).trim()
          : '',
      lutPresetId: map['lutPresetId'] is String
          ? (map['lutPresetId'] as String).trim()
          : '',
      // 老 settings.json 没有这两个键：缺键即 0（不是「缺键即非法」），
      // 这保证升级后既没有偏移、也不会把旧配置读成脏数据。
      subtitleOffsetMs: intOf('subtitleOffsetMs', defaultTrackOffsetMs),
      audioOffsetMs: intOf('audioOffsetMs', defaultTrackOffsetMs),
      // 旧 settings.json 没有这个键：缺键即「关闭」（不是「缺键即非法」）。
      // 非字符串（手改配置塞了数字）同样回落——轨道号必须是字符串，否则
      // 「1」与「auto」两种形态在类型层就分不开。
      secondarySubtitleId: map['secondarySubtitleId'] is String
          ? (map['secondarySubtitleId'] as String).trim()
          : secondarySubtitleOffId,
    ).normalized();
  }

  @override
  bool operator ==(Object other) =>
      other is PlayerOptions &&
      other.playbackCore == playbackCore &&
      other.hardwareDecoding == hardwareDecoding &&
      other.cache == cache &&
      other.showThumbnailPreview == showThumbnailPreview &&
      other.dragPause == dragPause &&
      other.demuxerMaxBytesMiB == demuxerMaxBytesMiB &&
      other.demuxerMaxBackBytesMiB == demuxerMaxBackBytesMiB &&
      other.audioPassthrough == audioPassthrough &&
      other.audioNormalization == audioNormalization &&
      other.voiceEnhancement == voiceEnhancement &&
      other.anime4k == anime4k &&
      other.toneMapping == toneMapping &&
      other.hdrPeakCompute == hdrPeakCompute &&
      other.autoNext == autoNext &&
      other.failureFallback == failureFallback &&
      other.preloadNext == preloadNext &&
      other.skipMode == skipMode &&
      other.skipKinds == skipKinds &&
      other.skipRemoteEnabled == skipRemoteEnabled &&
      other.skipSources == skipSources &&
      listEquals(other.skipSourceOrder, skipSourceOrder) &&
      other.skipSegmentColors == skipSegmentColors &&
      other.showSkipSegmentHighlights == showSkipSegmentHighlights &&
      other.skipPrefetch == skipPrefetch &&
      other.longPressSpeed == longPressSpeed &&
      other.doubleClickLeft == doubleClickLeft &&
      other.doubleClickRight == doubleClickRight &&
      other.lutPath == lutPath &&
      other.lutPresetId == lutPresetId &&
      other.subtitleOffsetMs == subtitleOffsetMs &&
      other.audioOffsetMs == audioOffsetMs &&
      other.secondarySubtitleId == secondarySubtitleId;

  @override
  int get hashCode => Object.hashAll([
    playbackCore,
    hardwareDecoding,
    cache,
    showThumbnailPreview,
    dragPause,
    demuxerMaxBytesMiB,
    demuxerMaxBackBytesMiB,
    audioPassthrough,
    audioNormalization,
    voiceEnhancement,
    anime4k,
    toneMapping,
    hdrPeakCompute,
    autoNext,
    failureFallback,
    preloadNext,
    skipMode,
    skipKinds,
    skipRemoteEnabled,
    skipSources,
    Object.hashAll(skipSourceOrder),
    skipSegmentColors,
    showSkipSegmentHighlights,
    skipPrefetch,
    longPressSpeed,
    doubleClickLeft,
    doubleClickRight,
    lutPath,
    lutPresetId,
    subtitleOffsetMs,
    audioOffsetMs,
    secondarySubtitleId,
  ]);

  @override
  String toString() =>
      'PlayerOptions(core=${playbackCore.id} hwdec=$hardwareDecoding cache=$cache '
      'max=${demuxerMaxBytesMiB}MiB back=${demuxerMaxBackBytesMiB}MiB '
      'spdif=$audioPassthrough normalizer=$audioNormalization '
      'tone=${toneMapping.id} '
      'peak=${hdrPeakCompute.id} autoNext=$autoNext ${failureFallback.id} '
      'preload=$preloadNext skip=${skipMode.name} kinds=$skipKinds '
      'src=$skipSources remote=$skipRemoteEnabled '
      'speed=$longPressSpeed lut="${lutPath.isEmpty ? '' : 'set'}" '
      'secondary=$secondarySubtitleId)';
}

/// 次字幕取值只留白名单认的三种形态（`auto` / `no` / 轨道号），其余回落「关闭」。
///
/// 复用 [filterMpvProperties] 而不是在本文件重写一遍正则：写内核的那道闸就是
/// 权威；两处各写一份，迟早放宽到能写进非法值（`embedded:1`、路径片段）。
String _acceptedSecondarySubtitleId(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return secondarySubtitleOffId;
  final accepted = filterMpvProperties({'secondary-sid': value}).accepted;
  return accepted['secondary-sid'] ?? secondarySubtitleOffId;
}
