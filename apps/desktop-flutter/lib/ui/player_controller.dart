/// 播放器控制器：media-kit 封装与可观测状态（§10.2、§10.3、§10.5）。
///
/// 这是产品代码，不是 Phase 0 探针：它暴露播放/暂停、Seek、音量、静音、倍速、
/// 全屏、上下集、错误与首帧观测，并区分“加载完成”和“首帧已呈现”（Phase 0
/// 已确认 media-kit 无独立首帧回调，因此用 position>0 作为可观测代理）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../services/mdk_player.dart';
import '../services/texture_playback_backend.dart';

import 'package:media_kit_video/media_kit_video.dart';

import 'dart:io';

import '../core/lut.dart';
import '../core/anime4k.dart';
import '../core/media_spec.dart';
import '../core/mpv_properties.dart';
import '../core/mpv_subtitle_track_cache.dart';
import '../core/mpv_start_option.dart';
import '../core/playback_diagnostics.dart';
import '../core/playback_open_policy.dart';
import '../core/player_options.dart';
import '../core/edited_hls_timeline.dart';
import '../core/player_tracks.dart';
import '../core/protocol.dart';
import '../core/proxy_policy.dart' show ProxyTrafficSnapshot;
import '../core/seek_recovery.dart' show seekSettleTolerance;
import '../core/subtitle.dart';
import '../services/subtitle_service.dart';
import '../services/player_thumbnail_service.dart';

// 既有调用点（`player_page.dart` 等）从本文件拿 PlayerFailureKind /
// describePlayerFailure / classifyPlayerError，搬到 core 后原地可见。
export '../core/playback_open_policy.dart';

/// 起播加载超时的默认预算（180 秒）。
///
/// 与站点请求预算 `siteRequestTimeout`（`lib/core/http_api.dart:748`）对齐：
/// 网盘点播是 GB 级**整文件**流，起播前还要经过解析接口、代理隧道与上游首字节，
/// 20 秒会把「慢但真能播」的情况误判成超时（§10.4 只约束「重试一次」，
/// 不约束单次等待时长）。
const Duration playerLoadTimeout = Duration(seconds: 180);

// 失败分类（PlayerFailureKind / classifyPlayerError / describePlayerFailure）与
// 打开策略（PlaybackOpenPolicy）住在 core，见 `lib/core/playback_open_policy.dart`：
// 分类要能脱离控制器单测，控制器只执行策略结论。本文件底部 re-export，既有 import 不变。

/// 一次加载的可观测结果。
class PlayerLoadOutcome {
  const PlayerLoadOutcome({
    required this.succeeded,
    required this.url,
    this.failureKind,
    this.errorMessage,
    this.duration = Duration.zero,
    this.loadElapsed = Duration.zero,
    this.firstFrame,
    this.startLandingPosition,
  });

  final bool succeeded;
  final String url;
  final PlayerFailureKind? failureKind;
  final String? errorMessage;
  final Duration duration;
  final Duration loadElapsed;

  /// `position` 首次大于 0 的相对耗时；未观测到为 null。
  final Duration? firstFrame;

  /// 本次 open 的原始位置流中首个接近 start 的正值；单独不代表起播。
  final Duration? startLandingPosition;

  String get summary =>
      'succeeded=$succeeded url=${redactUrl(url)} '
      'duration=${duration.inMilliseconds}ms '
      'load=${loadElapsed.inMilliseconds}ms '
      'firstFrame=${firstFrame == null ? "unobserved" : "${firstFrame!.inMilliseconds}ms"} '
      '${failureKind == null ? "" : "failure=${failureKind!.name} "}'
      '${errorMessage == null ? "" : "error=${redactLogText(errorMessage!).length > 160 ? redactLogText(errorMessage!).substring(0, 160) : redactLogText(errorMessage!)}"}';
}

/// 一次 mpv 属性写入的结果（[writeMpvPropertyValue] 的输出）。
class MpvPropertyWriteResult {
  const MpvPropertyWriteResult._({required this.applied, this.rejection});

  /// 白名单放行、写入没抛错、回读也匹配上了。
  final bool applied;

  /// 未生效时的一条可读原因（可直接进日志/提示）；生效时为 null。
  final MpvPropertyRejection? rejection;
}

/// 偏移写入的结果；与 [MpvPropertyWriteResult] 同一形态。
///
/// 保留旧名只是不给既有调用方（偏移菜单、单测）添无谓改动：偏移并不是另一条
/// 通道，它只是「回读按 1 ms 容差比」的一种属性写入。
typedef TrackOffsetWriteResult = MpvPropertyWriteResult;

/// 把一条 mpv 属性写进内核：**白名单过滤 → 写入 → 回读**。
///
/// 这是偏移、次字幕（`secondary-sid`）共用的唯一写入通道。独立成顶层函数的
/// 理由与 [writeTrackOffsetProperty] 相同：`PlayerController` 的构造要 MediaKit
/// 内核，单测里造不出来，而「白名单之后真正写了什么值」「回读不匹配怎么降级」
/// 恰恰是必须断言的部分。
///
/// [matches] 决定回读口径（默认 [mpvPropertyReadbackMatches]：数值相等/忽略大小
/// 写；浮点属性传容差版或 [mpvDelayReadbackMatches]）。
///
/// **永不抛异常**：写失败、读失败、白名单拒绝都折成 `applied: false` + 可读原因。
Future<MpvPropertyWriteResult> writeMpvPropertyValue({
  required String key,
  required String value,
  required Future<void> Function(String key, String value) setProperty,
  required Future<String> Function(String key) getProperty,
  bool Function(String written, String actual)? matches,
}) async {
  final filtered = filterMpvProperties({key: value});
  final accepted = filtered.accepted[key];
  if (accepted == null) {
    // 白名单拒了：不写、也不猜一个「近似合法」的值，原因原样带出去。
    final reason = filtered.rejected.isEmpty
        ? '值未通过 mpv 属性白名单'
        : filtered.rejected.single.reason;
    return MpvPropertyWriteResult._(
      applied: false,
      rejection: MpvPropertyRejection(key: key, value: value, reason: reason),
    );
  }
  try {
    await setProperty(key, accepted);
  } catch (error) {
    return MpvPropertyWriteResult._(
      applied: false,
      rejection: MpvPropertyRejection(
        key: key,
        value: accepted,
        reason: '写入失败（$error）',
      ),
    );
  }
  String actual;
  try {
    actual = await getProperty(key);
  } catch (error) {
    return MpvPropertyWriteResult._(
      applied: false,
      rejection: MpvPropertyRejection(
        key: key,
        value: accepted,
        reason: '回读失败（$error）',
      ),
    );
  }
  final ok = (matches ?? mpvPropertyReadbackMatches)(accepted, actual);
  if (ok) return const MpvPropertyWriteResult._(applied: true);
  // 与 applyMpvProperties 的回读失败同一句话：空回读要如实说「空」。
  return MpvPropertyWriteResult._(
    applied: false,
    rejection: MpvPropertyRejection(
      key: key,
      value: accepted,
      reason: '内核未接受写入（回读 ${actual.trim().isEmpty ? '空' : actual.trim()}）',
    ),
  );
}

/// 把一条偏移写进内核：**白名单过滤 → 写入 → 按 1 ms 容差回读**。
///
/// 编排在 [writeMpvPropertyValue] 里（与次字幕共用一条通道），这里只把「偏移是
/// 双精度秒」这件事实翻成回读口径：严格相等会把写成功判成失败。
///
/// 独立成顶层函数的理由：`PlayerController` 的构造要 MediaKit 内核，单测里造不
/// 出来，而「过滤之后到底写了什么值」「回读不匹配怎么降级」正是必须断言的部分。
///
/// **永不抛异常**：写失败、读失败、白名单拒绝都折成 `applied: false` + 可读原因。
Future<TrackOffsetWriteResult> writeTrackOffsetProperty({
  required TrackOffset offset,
  required Future<void> Function(String key, String value) setProperty,
  required Future<String> Function(String key) getProperty,
}) => writeMpvPropertyValue(
  key: offset.kind.mpvPropertyKey,
  value: offset.mpvValue,
  setProperty: setProperty,
  getProperty: getProperty,
  matches: (written, actual) =>
      mpvDelayReadbackMatches(offset.milliseconds, actual),
);

/// 次字幕对应的 mpv 属性名（白名单与取值规则在 `mpv_properties.dart`）。
const String _secondarySidKey = 'secondary-sid';

/// 播放器控制器。
class PlayerController extends ChangeNotifier {
  PlayerController({
    PlayerCore core = PlayerCore.mpv,
    Player? player,
    SubtitleLoader? subtitleLoader,
    PlayerThumbnailService? thumbnailService,
    this.onSeek,
    double initialRate = 1,
    double? initialVolume,
    double initialResumeVolume = 100,
    this.onVolumeChanged,
    Duration Function()? networkClock,
    this.prefetchProbe,
    this.observedMediaFormatFor,
    EditedHlsTimelineLookup? Function(String url)? observeEditedHlsTimelineFor,
  }) : _networkClockOverride = networkClock,
       _player = player ?? _createPlayer(core, observeEditedHlsTimelineFor),
       _thumbnails = thumbnailService ?? PlayerThumbnailService(),
       _subtitleLoader = subtitleLoader ?? SubtitleService() {
    _preferredRate = initialRate.clamp(0.25, 4.0);
    _volume = _safeVolume(initialVolume ?? 100);
    _volumeBeforeMute = _safeVolume(initialResumeVolume);
    if (_volume > 0) _volumeBeforeMute = _volume;
    if (_volumeBeforeMute <= 0) _volumeBeforeMute = 100;
    _muted = _volume == 0;
    _volumeOverridden = initialVolume != null;
    // MDK 的帧是引擎自己的纹理，没有 media-kit 的视频控制器。
    if (_player.platform is! TexturePlaybackBackend) {
      _videoController = VideoController(_player);
    }
    _bind();
    unawaited(_observeSeeking());
  }

  /// Reads positive proxy evidence at load completion; failures stay diagnostic-only.
  final MediaFormat? Function(String url)? observedMediaFormatFor;

  final Player _player;

  /// 「打开时定位」通道（见 [MpvStartOption]）。
  final MpvStartOption _startOption = MpvStartOption();
  final PlayerThumbnailService _thumbnails;
  final Duration Function()? _networkClockOverride;
  final Stopwatch _networkWatch = Stopwatch()..start();

  /// 预取探测实现（迭代 2 Wave 1）。优先级：策略里的 → 这里的 → 内置 HEAD 探测。
  ///
  /// 注入而不是在控制器里 new `HttpClient`：单测能直接断言「先发了探测再开播」，
  /// 真实实现（带站点 Header、走代理）由调用方给。
  final PlaybackPrefetchProbe? prefetchProbe;
  final ValueChanged<Duration>? onSeek;

  /// 仅显式音量/静音操作触发；引擎回报与恢复动作不回写偏好。
  final ValueChanged<double>? onVolumeChanged;

  int get thumbnailGeneration => _thumbnails.generation;

  void setThumbnailPreviewEnabled(bool enabled) {
    if (_disposed) return;
    _thumbnails.setEnabled(enabled);
  }

  Future<Uint8List?> thumbnailAt(Duration target) {
    if (_disposed || _loading || _duration <= Duration.zero) {
      return Future.value();
    }
    return _thumbnails.thumbnailAt(
      target < Duration.zero
          ? Duration.zero
          : target > _duration
          ? _duration
          : target,
    );
  }

  SubtitleDocument? _selectedSubtitleDocument;
  SubtitleDocument? get selectedSubtitleDocument =>
      _selectedSubtitle?.isExternal == true &&
          _selectedSubtitle?.url == _selectedSubtitleDocument?.sourceUrl
      ? _selectedSubtitleDocument
      : null;
  VideoController? _videoController;

  /// 字幕加载器（§10.3）：用宿主自己的 HTTP 客户端携带 Header 拉取，
  /// 再把文本交给播放器，避免字幕请求丢失 Referer/UA/Cookie。
  final SubtitleLoader _subtitleLoader;

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  String? _lastEngineError;
  int _playbackErrorRevision = 0;
  String? _playbackErrorMessage;
  Timer? _retryTimer;
  int _retryCount = 0;
  bool _disposed = false;
  bool _nativeOpenPending = false;
  Timer? _nativeOpenTimer;
  Completer<void>? _liveOpenCancellation;
  bool get hasPendingNativeOpen => _nativeOpenPending;

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  /// 引擎**真实上报**的最后一个位置（不受跳转占位影响）。
  ///
  /// `_position` 在跳转期间会被占位成目标位置，不能拿它判断"是否真的到位"：
  /// 占位一写进去，判据立刻成立，遮罩会在新首帧上屏前就撤掉，旧帧露出来。
  Duration _enginePosition = Duration.zero;

  /// 引擎真实上报的位置（见 [_enginePosition]）。
  Duration get enginePosition => _enginePosition;

  /// 只有原生位置流到达才递增，普通 UI 通知不代表收到了新帧。
  int _enginePositionRevision = 0;
  int get enginePositionRevision => _enginePositionRevision;

  /// 引擎是否上报过真实位置（换媒体后要先清掉）。
  bool _enginePositionSeen = false;

  /// 引擎是否至少上报过一次非零位置。
  bool get enginePositionSeen => _enginePositionSeen;

  /// 跳转重开期间要显示的「目标位置」；null 表示没有正在进行的重开。
  ///
  /// `open()` 内部先 `stop()`，那会把 duration/position 一起清成 0——界面于是
  /// 闪成「00:00 / 00:00」，看起来像从头重播。重开期间把时间轴钉在「目标位置 /
  /// 上一次的时长」上，等新媒体的值到了再自然接管。
  Duration? _repositionTarget;

  /// 跳转重开要显示的目标位置；null 表示没有正在进行的重开。
  Duration? get repositionTarget => _repositionTarget;

  /// 本次跳转的开始时刻；null 表示没有正在进行的重开。
  ///
  /// 用它做**兜底超时**而不是 `Timer`：定时器会随 widget 树销毁一起变成
  /// "still pending"，既污染测试也可能在真实退出时拖住事件循环。播放中位置
  /// 通知每秒多次，判定放在通知里就够了。
  DateTime? _repositionStartedAt;

  /// 兜底上限：跳转重开最长占用遮罩这么久。
  ///
  /// 遮罩撤除的正常条件是「位置真的到达目标」，定位失败时那个条件永远不成立，
  /// 没有这条兜底就会一直黑屏。
  static const Duration repositionGuardTimeout = Duration(seconds: 20);

  /// 标记一次「跳转重开」开始，[target] 为界面期间显示的位置。
  void beginReposition(Duration target) {
    if (_disposed) return;
    _repositionTarget = target;
    _repositionStartedAt = DateTime.now();
    // 上一部片的位置不能拿来判「这一次是否到位」。
    _enginePosition = Duration.zero;
    _enginePositionSeen = false;
    if (target > _position) _position = target;
    notifyListeners();
  }

  /// 兜底超时是否已到（由位置通知驱动，见 [repositionStartedAt]）。
  bool get repositionTimedOut {
    final started = _repositionStartedAt;
    if (started == null) return false;
    return DateTime.now().difference(started) >= repositionGuardTimeout;
  }

  /// 结束跳转重开：清掉占位，时间轴交还给引擎。
  void endReposition() {
    _repositionStartedAt = null;
    if (_repositionTarget == null) return;
    _repositionTarget = null;
    notifyListeners();
  }

  bool get isRepositioning => _repositionTarget != null;
  Duration _buffered = Duration.zero;
  bool _playing = false;
  bool _loading = false;

  /// 播放中途的缓冲状态（
  /// `core-idle` / `paused-for-cache`）。
  ///
  /// 与 [_loading] **不是同一件事**：[_loading] 只覆盖 `open()`
  /// 的生命周期（起播到首帧），它一旦落定就不再变；用户真正会遇到的
  /// "卡住了"全部发生在之后，只能靠这两个流观测。
  bool _buffering = false;

  /// 缓冲百分比（0–100）。
  ///
  /// 来源是 mpv 的 `cache-buffering-state`（media_kit 的
  /// `stream.bufferingPercentage`）。**null 表示"引擎还没上报"**，
  /// 不是 0：两者在界面上是不同形态（无数字的无限环 vs "0%"），
  /// 把"没数据"画成 0% 会让用户以为卡死在零。
  double? _bufferingPercent;

  /// mpv 是否正在定位（`seeking` 属性为 `yes`）。
  ///
  /// **必须单独暴露**：mpv 在 seek 期间**不上报 buffering**——实测
  /// 拖动进度条后 `pause=no` 立刻生效，而 `seeking=yes` 能持续十几秒，
  /// 期间 `core-idle=yes`、`paused-for-cache=no`、
  /// `cache-buffering-state=100`、`demuxer-cache-time=None`。也就是说
  /// media-kit 的 buffering 流永远不会置真，只看 [isBuffering] 的话，
  /// 用户面对的是「画面静止 + 什么都没转」。这两件事对用户是同一件
  /// 「卡住了」，判据的合并留给调用点（见 `showBufferingIndicator`）。
  bool _seeking = false;

  /// 最近一次采样到的网络吞吐（字节/秒）。null 表示**取不到**。
  ///
  /// 为什么是 null 而不是 0：0 会被读成"网络停了"，而真正的 0 只在
  /// 播放器确实没有流量时出现，取不到值完全是另一回事。屏显对两者
  /// 显示不同文本（见 `formatByteRate`）。
  double? _bytesPerSecond;
  bool _completed = false;
  double _volume = 100;
  bool _muted = false;
  double _volumeBeforeMute = 100;
  bool _volumeOverridden = false;
  Future<void> _volumeQueue = Future<void>.value();
  double _rate = 1.0;
  double _preferredRate = 1.0;
  double? _temporaryRate;
  int _rateRevision = 0;
  Future<void> _rateWrites = Future<void>.value();

  /// Session intent, never inferred from delayed engine rate events.
  double get preferredRate => _preferredRate;
  double get _desiredRate => _temporaryRate ?? _preferredRate;
  String? _currentUrl;
  PlayerLoadOutcome? _lastOutcome;

  /// 最近一次失败属于「可回退 / 不可回退」（见 [classifyPlaybackFailureClass]）。
  ///
  /// 只读诊断信息，不参与重试判据；成功时清空。Wave 2 用它决定要不要跑回退阶梯。
  PlaybackFailureClass? _lastFailureClass;

  /// 失败分类结论；null 表示还没有失败，或最近一次已成功。
  PlaybackFailureClass? get lastFailureClass => _lastFailureClass;

  /// 最近一次预取探测的错误文本；null 表示没开预取、探测成功或未执行。
  String? _lastPrefetchError;

  /// 预取探测失败原因（见 [_prefetch]）。探测失败不影响开播。
  String? get lastPrefetchError => _lastPrefetchError;

  /// media-kit 在媒体打开后持续上报的真实媒体元数据。
  bool _mediaSpecsReady = false;
  int _mediaSpecsGeneration = 0;
  VideoParams _videoParams = const VideoParams();
  AudioParams _audioParams = const AudioParams();
  Tracks _tracks = const Tracks();
  int? _videoWidth;
  int? _videoHeight;
  double? _audioBitrate;

  /// 本次播放的诊断信息（§23）。每次 [open] 重建，包含引擎/格式/网络/错误与阶段耗时。
  PlaybackDiagnostics? _diagnostics;
  PlaybackDiagnosticsBuilder? _diagnosticsBuilder;

  /// media-kit 的视频输出。MDK 核心没有它，取用即抛——页面必须走 [MdkVideo]。
  VideoController get videoController {
    final controller = _videoController;
    if (controller == null) {
      throw StateError('MDK 核心没有 media-kit 视频控制器，请用 MdkVideo 渲染纹理');
    }
    return controller;
  }

  /// 当前核心是否是「自带纹理」的实现（MDK）。
  TexturePlaybackBackend? get textureBackend {
    final platform = _player.platform;
    if (platform is TexturePlaybackBackend) {
      return platform as TexturePlaybackBackend;
    }
    return null;
  }

  static Player _createPlayer(
    PlayerCore core,
    EditedHlsTimelineLookup? Function(String url)? observeEditedHlsTimelineFor,
  ) => core == PlayerCore.mdk
      ? Player(
          platformPlayer: MdkPlatformPlayer(
            observeEditedHlsTimelineFor: observeEditedHlsTimelineFor,
          ),
        )
      : Player();
  Player get player => _player;

  Future<Uint8List?>? _transitionCapture;

  Future<Uint8List?> captureEpisodeFrame() async {
    if (_disposed || _transitionCapture != null) return null;
    final platform = _player.platform;
    // A raw screenshot need not take media-kit's open/stop serialization lock.
    final capture = platform is NativePlayer
        ? platform.screenshot(synchronized: false)
        : _player.screenshot();
    _transitionCapture = capture;
    try {
      return await capture;
    } finally {
      _transitionCapture = null;
    }
  }

  Duration get position => _position;
  Duration get duration => _duration;
  Duration get buffered => _buffered;
  bool get isPlaying => _playing;
  bool get isLoading => _loading;

  /// 播放中途是否在缓冲（见 [_buffering]）。
  bool get isBuffering => _buffering;

  /// 缓冲百分比 0–100；null 表示引擎尚未上报（见 [_bufferingPercent]）。
  double? get bufferingPercent => _bufferingPercent;

  /// mpv 是否正在定位（`seeking=yes`，见 [_seeking]）。
  bool get isSeeking => _seeking;

  /// 最近一次采样到的网速（字节/秒）；null 表示取不到（见 [_bytesPerSecond]）。
  double? get bytesPerSecond => _bytesPerSecond;

  bool get isCompleted => _completed;

  /// 显式清除 `completed`（失败/回滚路径用，`design/03` §4.3）。
  ///
  /// **为什么必须显式**：media_kit 的 `completed` 只在下次 `open()` 时复位，
  /// 而失败路径不会再 `open()`（否则就是死循环重试）。若不清除，那个残留的
  /// `completed=true` 会在下一次 `setState`/重建时再次触发连播——
  /// 正是用户实测的「缓存耗尽后跳下一集」（D1 + D2 的叠加形态）。
  ///
  /// 返回是否真的发生了变化，便于调用点与测试断言「失败路径确实清了」。
  bool clearCompleted() {
    if (_disposed) return false;
    if (!_completed) return false;
    _completed = false;
    notifyListeners();
    return true;
  }

  double get volume => _volume;
  bool get muted => _muted;
  ({double volume, double resumeVolume, bool muted}) get volumeState =>
      (volume: _volume, resumeVolume: _volumeBeforeMute, muted: _muted);
  double get rate => _rate;
  String? get currentUrl => _currentUrl;
  PlayerLoadOutcome? get lastOutcome => _lastOutcome;
  String? get lastEngineError => _lastEngineError;
  int get playbackErrorRevision => _playbackErrorRevision;
  String? get playbackErrorMessage => _playbackErrorMessage;

  /// Called before asynchronous URL resolution, not just before engine open.
  void invalidateMediaSpecs({bool notify = true}) {
    _mediaSpecsReady = false;
    _mediaSpecsGeneration++;
    if (notify) notifyListeners();
  }

  List<MediaSpecBadge> get currentMediaSpecs {
    if (!_mediaSpecsReady || _disposed) return const [];
    final current = _player.state;
    final videoTracks = current.tracks.video
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final audioTracks = current.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final videoId = current.track.video.id;
    final audioId = current.track.audio.id;
    final selectedVideo = videoTracks.where((t) => t.id == videoId).toList();
    final selectedAudio = audioTracks.where((t) => t.id == audioId).toList();
    final videoEnabled =
        videoId != 'no' &&
        (selectedVideo.length == 1 ||
            (videoId == 'auto' && videoTracks.isNotEmpty));
    final audioEnabled =
        audioId != 'no' &&
        (selectedAudio.length == 1 ||
            (audioId == 'auto' && audioTracks.isNotEmpty));
    final videoCodec = selectedVideo.length == 1
        ? selectedVideo.single.codec
        : videoId == 'auto' &&
              videoTracks.length == 1 &&
              (current.width != null ||
                  current.videoParams.dw != null ||
                  current.videoParams.w != null)
        ? videoTracks.single.codec
        : null;
    final audioCodec = selectedAudio.length == 1
        ? selectedAudio.single.codec
        : audioId == 'auto' &&
              audioTracks.length == 1 &&
              current.audioParams.channels != null
        ? audioTracks.single.codec
        : null;
    return measuredMediaSpecs(
      width: videoEnabled
          ? current.width ?? current.videoParams.dw ?? current.videoParams.w
          : null,
      height: videoEnabled
          ? current.height ?? current.videoParams.dh ?? current.videoParams.h
          : null,
      videoCodec: videoEnabled ? videoCodec : null,
      audioCodec: audioEnabled ? audioCodec : null,
      channels: audioEnabled ? current.audioParams.channels : null,
    );
  }

  VideoParams get videoParams => _videoParams;
  AudioParams get audioParams => _audioParams;
  Tracks get tracks => _tracks;
  int? get videoWidth => _videoWidth ?? _videoParams.dw ?? _videoParams.w;
  int? get videoHeight => _videoHeight ?? _videoParams.dh ?? _videoParams.h;
  double? get audioBitrate => _audioBitrate;

  /// 当前视频/音频轨，包含 codec、fps、bitrate、采样率等信息。
  VideoTrack? get selectedVideoTrack => _selectedVideoTrack;
  AudioTrack? get selectedAudioTrack => _selectedAudioTrack;

  VideoTrack? get _selectedVideoTrack {
    final id = _player.state.track.video.id;
    for (final track in _tracks.video) {
      if (track.id == id) return track;
    }
    return _tracks.video
        .where((track) => track.id != 'auto' && track.id != 'no')
        .firstOrNull;
  }

  AudioTrack? get _selectedAudioTrack {
    final id = _player.state.track.audio.id;
    for (final track in _tracks.audio) {
      if (track.id == id) return track;
    }
    return _tracks.audio
        .where((track) => track.id != 'auto' && track.id != 'no')
        .firstOrNull;
  }

  /// 引擎上报的原始音轨（标题未加工）。
  ///
  /// 与 [audioTrackOptions] 分开：菜单标签会拼上语言与序号，而轨道记忆要做
  /// title 精确回落，只能拿引擎原文（拼过的标签下次一定对不上）。
  List<PlayerTrackInfo> get audioTrackInfos => _tracks.audio
      .map(
        (track) => PlayerTrackInfo(
          id: track.id,
          title: track.title ?? '',
          language: track.language ?? '',
          isDefault: track.isDefault ?? false,
        ),
      )
      .toList(growable: false);

  /// 引擎上报的原始视频轨（见 [audioTrackInfos]）。
  List<PlayerTrackInfo> get videoTrackInfos => _tracks.video
      .map(
        (track) => PlayerTrackInfo(
          id: track.id,
          title: track.title ?? '',
          language: track.language ?? '',
          isDefault: track.isDefault ?? false,
        ),
      )
      .toList(growable: false);

  /// 内嵌字幕轨，id 用菜单里的 `embedded:<trackId>` 形态。
  ///
  /// 用菜单 id 而不是裸 trackId：记忆写回时拿到的就是菜单项 id，
  /// 两边同一套标识才不用来回剥前缀。
  List<PlayerTrackInfo> get embeddedSubtitleTrackInfos => <PlayerTrackInfo>[
    for (final track in _tracks.subtitle)
      if (isRealSubtitleTrackId(track.id) && !_isExternalSubtitleTrack(track))
        PlayerTrackInfo(
          id: 'embedded:${track.id}',
          title: track.title ?? '',
          language: track.language ?? '',
          isDefault: track.isDefault ?? false,
        ),
  ];

  /// 引擎上报的原始字幕轨（**裸** trackId，不带菜单 id 的 `embedded:` 前缀）。
  ///
  /// 与 [embeddedSubtitleTrackInfos] 的唯一差别就是前缀，但那一层前缀在这里
  /// 必须剥掉：次字幕写的是 mpv 的 `secondary-sid`，它只认 `auto`/`no`/轨道号，
  /// 把 `embedded:1` 写下去会被白名单直接拒掉。
  ///
  /// 轨道记忆也取这份：菜单 id 拼过前缀，引擎原文才做得了 title/language 回落。
  static final RegExp _numericSubtitleTrackIdPattern = RegExp(
    r'^[1-9]\d{0,3}$',
  );

  static bool _isValidNumericSubtitleTrackId(String id) =>
      _numericSubtitleTrackIdPattern.hasMatch(id.trim());

  List<PlayerTrackInfo> get rawSubtitleTrackInfos {
    final seen = <String>{};
    final tracks = <PlayerTrackInfo>[];
    for (final track in _tracks.subtitle) {
      final trackId = track.id.trim();
      if (!_isValidNumericSubtitleTrackId(trackId) || track.uri || track.data) {
        continue;
      }
      if (!seen.add(trackId)) continue;
      final externalOption = _externalOptionForTrackId(trackId);
      tracks.add(
        PlayerTrackInfo(
          id: trackId,
          title: _rawSubtitleTitle(track, externalOption: externalOption),
          language: (track.language ?? '').trim().isNotEmpty
              ? track.language!.trim()
              : (externalOption?.language ?? ''),
          isDefault: track.isDefault ?? false,
        ),
      );
    }
    for (final entry in _externalTrackSources.entries) {
      final trackId = entry.key.trim();
      if (!_isValidNumericSubtitleTrackId(trackId) || !seen.add(trackId)) {
        continue;
      }
      final option = _externalOptionForSource(entry.value);
      tracks.add(
        PlayerTrackInfo(
          id: trackId,
          title: option == null ? '' : _stripSubtitleLanguageSuffix(option),
          language: option?.language ?? '',
          isDefault: option?.isDefault ?? false,
        ),
      );
    }
    return tracks;
  }

  SubtitleOption? _externalOptionForSource(String source) {
    for (final option in _externalSubtitleOptions) {
      if (option.url == source) return option;
    }
    return null;
  }

  SubtitleOption? _externalOptionForTrackId(String trackId) {
    final source = _externalTrackSources[trackId.trim()];
    if (source == null) return null;
    return _externalOptionForSource(source);
  }

  static String _stripSubtitleLanguageSuffix(SubtitleOption option) {
    final label = option.label.trim();
    final lang = option.language.trim();
    if (lang.isNotEmpty) {
      final suffix = '（$lang）';
      if (label.endsWith(suffix) && label.length > suffix.length) {
        return label.substring(0, label.length - suffix.length).trim();
      }
    }
    return label;
  }

  String _rawSubtitleTitle(
    SubtitleTrack track, {
    SubtitleOption? externalOption,
  }) {
    final option = externalOption ?? _externalOptionForTrackId(track.id);
    if (option != null) {
      final stripped = _stripSubtitleLanguageSuffix(option);
      if (stripped.isNotEmpty) return stripped;
    }
    final title = (track.title ?? '').trim();
    if (title.isNotEmpty) return title;
    return '';
  }

  /// 音轨菜单（Phase 9）。空表表示引擎尚未上报轨道。
  List<PlayerTrackOption> get audioTrackOptions => buildPlayerTrackOptions(
    kind: PlayerTrackKind.audio,
    tracks: audioTrackInfos,
    selectedId: _player.state.track.audio.id,
  );

  /// 视频轨菜单（Phase 9）。
  List<PlayerTrackOption> get videoTrackOptions => buildPlayerTrackOptions(
    kind: PlayerTrackKind.video,
    tracks: videoTrackInfos,
    selectedId: _player.state.track.video.id,
  );

  /// 是否值得显示音轨/视频轨入口。
  bool get hasSwitchableAudioTracks => hasSwitchableTracks(audioTrackOptions);
  bool get hasSwitchableVideoTracks => hasSwitchableTracks(videoTrackOptions);

  /// 切换音轨。`auto` 回到引擎默认；失败只记错误，不打断播放。
  Future<bool> selectAudioTrack(String id) async {
    if (_disposed) return false;
    final target = id.trim();
    if (target.isEmpty) return false;
    try {
      if (target == 'auto') {
        await _player.setAudioTrack(AudioTrack.auto());
      } else if (target == 'no') {
        await _player.setAudioTrack(AudioTrack.no());
      } else {
        final source = _tracks.audio.firstWhere(
          (track) => track.id == target,
          orElse: () => const AudioTrack('', null, null),
        );
        if (source.id.isEmpty) return false;
        await _player.setAudioTrack(source);
      }
      return true;
    } catch (error) {
      if (!_disposed) _lastEngineError = '$error';
      return false;
    }
  }

  /// 切换视频轨。语义与音轨一致。
  Future<bool> selectVideoTrack(String id) async {
    if (_disposed) return false;
    final target = id.trim();
    if (target.isEmpty) return false;
    try {
      if (target == 'auto') {
        await _player.setVideoTrack(VideoTrack.auto());
      } else if (target == 'no') {
        await _player.setVideoTrack(VideoTrack.no());
      } else {
        final source = _tracks.video.firstWhere(
          (track) => track.id == target,
          orElse: () => const VideoTrack('', null, null),
        );
        if (source.id.isEmpty) return false;
        await _player.setVideoTrack(source);
      }
      return true;
    } catch (error) {
      if (!_disposed) _lastEngineError = '$error';
      return false;
    }
  }

  /// 切换次字幕（mpv `secondary-sid`）：双字幕里那条「第二条」，与主字幕互不影响。
  ///
  /// 走与 [setTrackOffset] 同一条通道（[writeMpvPropertyValue]：白名单 → 写 →
  /// 回读），差别只在回读口径——这条属性是枚举/轨道号，不是 double。
  ///
  /// **主次同轨在这里就回落「关闭」**：判定来自 core 的
  /// [normalizeSecondarySubtitleId]，比对对象是引擎此刻上报的主字幕 id。界面
  /// 不需要自己判、也不该再判一遍——「同一个 id 写两次」只会把同一行字叠着显示。
  ///
  /// 失败不抛：不是 [NativePlayer]、被白名单拒、回读不匹配都只落日志 + 返回
  /// false，原因从 [rejectedMpvProperties] 可读（与偏移同一口径）；播放不受影响。
  /// 是否支持双字幕（仅 NativePlayer / MPV 支持 `secondary-sid`）。
  bool get supportsSecondarySubtitle => _player.platform is NativePlayer;

  /// 当前会话内核已确认生效的次字幕轨 id（`no` 表示关闭）。
  String get secondarySubtitleId => _secondarySubtitleId;

  /// Decoded external document for the confirmed secondary track in this session.
  /// Embedded/automatic/off tracks have no full text snapshot; this never loads I/O.
  SubtitleDocument? get secondarySubtitleDocument {
    if (_disposed ||
        !_isValidNumericSubtitleTrackId(_secondarySubtitleId) ||
        _secondarySubtitleId == primarySubtitleTrackId) {
      return null;
    }
    final source = _externalTrackSources[_secondarySubtitleId];
    final loaded = source == null ? null : _loadedExternalSubtitles[source];
    return loaded?.trackId == _secondarySubtitleId ? loaded?.document : null;
  }

  /// 当前主字幕对应的引擎轨道 id（用于剔除次字幕候选和同轨碰撞判定）。
  String get primarySubtitleTrackId {
    final selected = _selectedSubtitle;
    if (selected != null) {
      if (selected.id == SubtitleOption.offId) return '';
      if (selected.id.startsWith('embedded:')) {
        final id = selected.id.substring('embedded:'.length).trim();
        return _isValidNumericSubtitleTrackId(id) ? id : '';
      }
      if (selected.isExternal) {
        final loadedId = loadedExternalTrackIdFor(selected.url);
        if (loadedId != null && _isValidNumericSubtitleTrackId(loadedId)) {
          return loadedId;
        }
      }
    }
    final engineId = _player.state.track.subtitle.id.trim();
    return _isValidNumericSubtitleTrackId(engineId) ? engineId : '';
  }

  /// 已加载到 MPV 的外挂字幕对应的数值轨道 id（未加载返回 null）。
  String? loadedExternalTrackIdFor(String? url) {
    final source = url?.trim() ?? '';
    if (source.isEmpty) return null;
    return _loadedExternalSubtitles[source]?.trackId;
  }

  /// 按 MPV 轨道 id 查找已加载的外挂字幕条目（内嵌轨返回 null）。
  SubtitleOption? externalSubtitleForTrackId(String trackId) =>
      _externalOptionForTrackId(trackId);

  String _secondarySubtitleId = secondarySubtitleOffId;

  Future<bool> selectSecondarySubtitle(String id) async {
    if (_disposed) return false;
    if (id.trim().isEmpty) return false;
    final session = _subtitleSession;
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      _rejectedMpvProperties = const [];
      debugPrint('mpv 次字幕未生效：当前平台不是 NativePlayer（secondary-sid=${id.trim()}）');
      return false;
    }
    return _serializeSubtitleWrite(() async {
      if (_disposed || session != _subtitleSession) return false;
      var primary = primarySubtitleTrackId;
      if (primary.isEmpty) {
        final nativeSid = await _readNativeProperty(platform, 'sid');
        if (_isValidNumericSubtitleTrackId(nativeSid)) primary = nativeSid;
      }
      if (_disposed || session != _subtitleSession) return false;
      final target = normalizeSecondarySubtitleId(
        selectedId: id,
        primaryId: primary,
      );
      final filtered = filterMpvProperties({_secondarySidKey: target});
      if (!filtered.accepted.containsKey(_secondarySidKey)) {
        _rejectedMpvProperties = filtered.rejected;
        return false;
      }
      if (target != secondarySubtitleOffId && target != 'auto') {
        var exists = rawSubtitleTrackInfos.any((track) => track.id == target);
        if (!exists) {
          final nativeTracks = await _readNativeSubtitleTracks(platform);
          if (_disposed || session != _subtitleSession) return false;
          exists = nativeTracks.any(
            (track) => track.type == 'sub' && track.id == target,
          );
        }
        if (!exists) {
          final rejection = MpvPropertyRejection(
            key: _secondarySidKey,
            value: target,
            reason: '字幕轨 $target 不存在',
          );
          _rejectedMpvProperties = <MpvPropertyRejection>[rejection];
          debugPrint('mpv 属性未生效：${rejection.describe()}');
          return false;
        }
      }
      final result = await writeMpvPropertyValue(
        key: _secondarySidKey,
        value: target,
        setProperty: (key, value) => platform.setProperty(key, value),
        getProperty: (key) => platform.getProperty(key),
      );
      if (_disposed || session != _subtitleSession) return false;
      final rejection = result.rejection;
      _rejectedMpvProperties = rejection == null
          ? const []
          : <MpvPropertyRejection>[rejection];
      if (rejection != null) {
        debugPrint('mpv 属性未生效：${rejection.describe()}');
      }
      if (result.applied) {
        _secondarySubtitleId = target;
        notifyListeners();
      }
      return result.applied;
    });
  }

  /// 最近一次被白名单拦下的属性（诊断用）。
  List<MpvPropertyRejection> get rejectedMpvProperties =>
      List.unmodifiable(_rejectedMpvProperties);

  List<MpvPropertyRejection> _rejectedMpvProperties = const [];

  /// 注入 mpv 属性。返回 false 表示当前平台不是 NativePlayer、有属性没生效，
  /// 或者内核抛错。
  ///
  /// **只走白名单**（`docs/phase9/design/01` §5.2）：表外的键与非法值在到达
  /// 内核之前就被丢弃，**不抛异常**——一条脏配置不该让整批属性（缓存/硬解）
  /// 一起失效。
  ///
  /// **写后回读**：media-kit 的 `setProperty` 丢掉 mpv 返回码
  /// （`media_kit/.../native/player/real.dart:1239`），非法值（实测
  /// `tone-mapping=bogus` 回 `rc=-9`）不会抛异常。所以可验证的属性写完要
  /// 回读比对，把"静默没写进去"如实算成没生效。被丢弃与被内核拒绝的项都从
  /// [rejectedMpvProperties] 可读。
  Future<void> _nativePropertyWriteQueue = Future<void>.value();

  Future<bool> _enqueueNativePropertyWrite(Future<bool> Function() write) {
    final operation = _nativePropertyWriteQueue.then<bool>((_) async {
      if (_disposed) return false;
      return write();
    });
    _nativePropertyWriteQueue = operation.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    return operation;
  }

  Future<bool> applyMpvProperties(Map<String, String> properties) {
    final snapshot = Map<String, String>.of(properties);
    return _enqueueNativePropertyWrite(() => _applyMpvProperties(snapshot));
  }

  Future<bool> _applyMpvProperties(Map<String, String> properties) async {
    if (_disposed) return false;
    final platform = _player.platform;
    if (platform is! NativePlayer) return false;
    final filtered = filterMpvProperties(properties);
    final rejected = <MpvPropertyRejection>[...filtered.rejected];
    var applied = !filtered.hasRejections;
    String? writingKey;
    try {
      for (final entry in filtered.accepted.entries) {
        if (_disposed) return false;
        writingKey = entry.key;
        if (entry.key == 'af') {
          _audioFilterAttempt++;
          _audioFiltersActive = entry.value.isNotEmpty;
          if (_audioFiltersActive) _audioEnhancementFailureMessage = null;
        }
        await platform.setProperty(entry.key, entry.value);
        final rule = mpvPropertyRule(entry.key);
        if (rule == null || !rule.verifiable) continue;
        final actual = await platform.getProperty(entry.key);
        if (_readbackMatches(entry.key, entry.value, actual)) continue;
        applied = false;
        if (entry.key == 'af' && entry.value.isNotEmpty) {
          await _clearAudioFilters(platform);
        }
        rejected.add(
          MpvPropertyRejection(
            key: entry.key,
            value: entry.value,
            reason:
                '内核未接受写入（回读 ${actual.trim().isEmpty ? '空' : actual.trim()}）',
          ),
        );
      }
    } catch (error) {
      if (writingKey == 'af') await _clearAudioFilters(platform);
      if (!_disposed) _lastEngineError = '$error';
      _rejectedMpvProperties = rejected;
      return false;
    }
    _rejectedMpvProperties = rejected;
    for (final rejection in rejected) {
      debugPrint('mpv 属性未生效：${rejection.describe()}');
    }
    return applied;
  }

  bool _audioFiltersActive = false;
  int _audioFilterAttempt = 0;
  int? _audioFilterRecoveryAttempt;
  String? _audioEnhancementFailureMessage;
  int _audioEnhancementFailureRevision = 0;
  String? get audioEnhancementFailureMessage => _audioEnhancementFailureMessage;
  int get audioEnhancementFailureRevision => _audioEnhancementFailureRevision;

  Future<bool> _clearAudioFilters(NativePlayer platform) async {
    _audioFiltersActive = false;
    try {
      await platform.setProperty('af', '');
      return (await platform.getProperty('af')).isEmpty;
    } catch (_) {
      return false;
    }
  }

  bool _handleAudioFilterError(String message) {
    if ((!_audioFiltersActive &&
            _audioEnhancementFailureMessage == null &&
            _audioFilterRecoveryAttempt == null) ||
        !RegExp(
          r'audio filter|dynaudnorm|equalizer|highpass',
          caseSensitive: false,
        ).hasMatch(message)) {
      return false;
    }
    if (_audioFiltersActive &&
        _audioFilterRecoveryAttempt != _audioFilterAttempt &&
        _player.platform is NativePlayer) {
      final attempt = _audioFilterAttempt;
      _audioFilterRecoveryAttempt = attempt;
      final platform = _player.platform as NativePlayer;
      unawaited(() async {
        var bypassed = false;
        final restored = await _enqueueNativePropertyWrite(() async {
          if (attempt != _audioFilterAttempt) {
            bypassed = true;
            return true;
          }
          try {
            final format = await platform.getProperty(
              'audio-out-params/format',
            );
            // Encoded passthrough cannot run PCM filters; retain them for the
            // next decoded track instead of treating this as playback failure.
            if (format.startsWith('spdif-')) {
              bypassed = true;
              return true;
            }
          } catch (_) {}
          return _clearAudioFilters(platform);
        });
        if (_audioFilterRecoveryAttempt == attempt) {
          _audioFilterRecoveryAttempt = null;
        }
        if (_disposed || bypassed || attempt != _audioFilterAttempt) return;
        _audioEnhancementFailureMessage = restored
            ? '音频增强不可用，已恢复原声'
            : '音频增强不可用，恢复原声失败';
        _audioEnhancementFailureRevision++;
        notifyListeners();
      }());
    }
    return true;
  }

  bool _anime4kActive = false;
  int _anime4kAttempt = 0;
  String? _anime4kFailureMessage;
  int _anime4kFailureRevision = 0;
  String? get anime4kFailureMessage => _anime4kFailureMessage;
  int get anime4kFailureRevision => _anime4kFailureRevision;

  /// Dedicated shader-list channel: it never changes the restricted vf LUT graph.
  Future<bool> applyAnime4kShaderPaths(List<String> paths) {
    final snapshot = List<String>.of(paths);
    return _enqueueNativePropertyWrite(
      () => _applyAnime4kShaderPaths(snapshot),
    );
  }

  Future<bool> _applyAnime4kShaderPaths(List<String> paths) async {
    if (_disposed) return false;
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      return paths.isEmpty && !_anime4kActive;
    }
    if (paths.isNotEmpty) {
      _anime4kAttempt++;
      _anime4kFailureMessage = null;
      _anime4kActive = true;
    } else {
      _anime4kActive = false;
    }
    final applied = await writeAnime4kShaders(
      paths,
      windows: Platform.isWindows,
      write: (argument) => platform.setProperty('glsl-shaders', argument),
      read: () => platform.getProperty('glsl-shaders'),
    );
    return applied && (paths.isEmpty || _anime4kActive);
  }

  bool _handleAnime4kError(String message) {
    if (!isAnime4kShaderError(message) ||
        (!_anime4kActive && _anime4kFailureMessage == null)) {
      return false;
    }
    if (_anime4kActive) {
      _anime4kActive = false;
      _anime4kFailureMessage = 'Anime4K 着色器不可用';
      final attempt = _anime4kAttempt;
      unawaited(() async {
        final restored = await _enqueueNativePropertyWrite(() async {
          if (attempt != _anime4kAttempt) return false;
          return _applyAnime4kShaderPaths(const []);
        });
        if (_disposed || attempt != _anime4kAttempt) return;
        _anime4kFailureMessage = restored
            ? 'Anime4K 着色器不可用，已恢复原画'
            : 'Anime4K 着色器不可用，恢复原画失败';
        _anime4kFailureRevision++;
        notifyListeners();
      }());
    }
    return true;
  }

  /// 回读口径：偏移类属性按 1 ms 容差比，其余按严格相等。
  ///
  /// `sub-delay`/`audio-delay` 在 mpv 里是双精度秒（`%f` 打印），浮点末位不可控；
  /// 严格数值比会把「写进去了」判成失败，界面于是反复重试注入。容差与
  /// [mpvDelayReadbackMatches] 同源（[mpvDelayToleranceSeconds]）。
  static bool _readbackMatches(String key, String expected, String actual) =>
      TrackOffsetKind.fromMpvPropertyKey(key) == null
      ? mpvPropertyReadbackMatches(expected, actual)
      : mpvPropertyReadbackMatches(
          expected,
          actual,
          tolerance: mpvDelayToleranceSeconds,
        );

  /// 采样一次网络吞吐（字节/秒），成功时更新 [bytesPerSecond]。
  ///
  /// **挂在已有的屏显刷新循环上**（`player_page.dart` 的 `_startOsdTicker`，
  /// 1 秒一跳），因此本方法**不持有任何 Timer**：另起一个定时器会多一份
  /// 每秒唤醒，还会让"屏显全关时停止刷新"这条既有优化失效
  /// （那个优化的判据是"没有东西要刷新"，网速就是东西）。
  ///
  /// **双数据源，首选失败才回退**（两拍顺序读会让屏显跳变，所以同一拍内
  /// 完成）：
  /// 1. 首选 `demuxer-cache-state`：它是 JSON 串，内含 `raw-input-rate`。
  ///    `raw-input-rate` **不是独立属性**（`mpv_get_property` 回
  ///    `MPV_ERROR_PROPERTY_NOT_FOUND`），只能从这里取。
  /// 2. 回退 `cache-speed`：独立属性，double 的字符串形式，单位字节/秒。
  ///
  /// 取不到值的四种情形（都返回 null，**不**退化成 0）：
  /// - 当前平台不是 `NativePlayer`（非桌面构建）；
  /// - 属性为空串（`getProperty` 在失败时返回 `""`，见
  ///   `media_kit/.../native/player/real.dart:1278`）。缓存建立前的那一两拍
  ///   `demuxer-cache-state` 正是回 NULL，这里如实给 null、下一拍重试；
  /// - 解析失败（mpv 在某些状态下会回 `"nan"` / `"inf"`）；
  /// - 值为负数或非有限。
  /// 丢弃上一拍基线：换集、换源或刷新循环停过之后，旧增量不能再用来算速度。
  void resetNetworkRate() {
    _proxyBaseline = null;
    _setBytesPerSecond(null);
  }

  /// 回到 [resetNetworkRate] 之后的第一拍状态。
  ({String sessionId, int receivedBytes, Duration at})? _proxyBaseline;

  Duration _networkNow() =>
      _networkClockOverride?.call() ?? _networkWatch.elapsed;

  /// 代理播放的当前速率：**本会话实际收到的上游字节**除以真实间隔。
  ///
  /// 为什么不用 mpv 的 `raw-input-rate`：实测（真实 HLS 源 + 本地代理）跳转后
  /// 缓冲期间该值会整段停在旧值上，直到恢复播放才更新——它来自 demuxer 的
  /// 1 秒窗口平滑（mpv `demux.c` 的 `update_cache`），不跟随代理侧的收包节奏。
  /// 代理这边知道每一块字节什么时候到，所以由它出数。
  double? _proxyRate(ProxyTrafficSnapshot traffic) {
    final now = _networkNow();
    final previous = _proxyBaseline;
    _proxyBaseline = (
      sessionId: traffic.sessionId,
      receivedBytes: traffic.receivedBytes,
      at: now,
    );
    if (previous == null || previous.sessionId != traffic.sessionId) {
      // 新会话（换集/换源/重建代理）没有可比基线，这一拍如实给 null。
      return null;
    }
    final delta = traffic.receivedBytes - previous.receivedBytes;
    final seconds = (now - previous.at).inMicroseconds / 1000000;
    if (delta < 0 || seconds <= 0) return null;
    return delta / seconds;
  }

  Future<double?> sampleNetworkRate({
    ProxyTrafficSnapshot? proxyTraffic,
  }) async {
    if (_disposed) return null;
    if (proxyTraffic != null) {
      final measured = _proxyRate(proxyTraffic);
      _setBytesPerSecond(measured);
      return measured;
    }
    final platform = _player.platform;
    if (platform is MdkPlatformPlayer) {
      final measured = platform.networkBytesPerSecond;
      _setBytesPerSecond(measured);
      return measured;
    }
    if (platform is! NativePlayer) {
      _setBytesPerSecond(null);
      return null;
    }
    String cacheState;
    try {
      cacheState = await platform.getProperty('demuxer-cache-state');
    } catch (error) {
      if (!_disposed) _lastEngineError = '$error';
      cacheState = '';
    }
    var parsed = parseRawInputRateFromCacheState(cacheState);
    if (_disposed) return parsed;
    String? cacheSpeed;
    // 首选真的失败才读回退属性：首选成功时多读一次纯属每秒一次的浪费。
    if (parsed == null) {
      try {
        cacheSpeed = await platform.getProperty('cache-speed');
      } catch (error) {
        if (!_disposed) _lastEngineError = '$error';
      }
    }
    parsed = resolveNetworkRate(parsed, cacheSpeed);
    _setBytesPerSecond(parsed);
    return parsed;
  }

  /// 只在值真的变了时通知，避免每秒一次无意义重建。
  ///
  /// 屏显的时钟本来就在每秒重建，但那是 `setState`（页面级）；这里多通知
  /// 一次会让 `_onControllerChanged` 里的连播判定也跟着每秒跑一遍。
  void _setBytesPerSecond(double? value) {
    if (_disposed || _bytesPerSecond == value) return;
    _bytesPerSecond = value;
    notifyListeners();
  }

  /// 应用播放参数（Phase 9）。失败不阻断播放，只留错误文本。
  Future<bool> applyPlayerOptions(PlayerOptions options) async {
    setThumbnailPreviewEnabled(options.showThumbnailPreview);
    final backend = textureBackend;
    if (backend != null) {
      try {
        await backend.applyOptions(options);
        return true;
      } catch (error) {
        if (!_disposed) _lastEngineError = '$error';
        return false;
      }
    }
    return applyMpvProperties(options.mpvProperties);
  }

  /// 应用/清除 LUT。空路径表示清除。
  Future<bool> applyLut(String? path) =>
      applyMpvProperties({'vf': buildLutVfArgument(path)});

  /// 写入一条字幕/音轨时间偏移（内部毫秒 → mpv 的秒）。
  ///
  /// 与 [applyMpvProperties] 同一条通道：**白名单过滤 → 写入 → 写后回读**；
  /// 差别只在回读口径——偏移是双精度秒，按 [mpvDelayReadbackMatches] 的
  /// 1 ms 容差比（见 [_readbackMatches]），严格比较会把成功判成失败。
  ///
  /// **不抛给 UI**：当前平台不是 [NativePlayer]、内核没有这个属性（老 mpv 会把
  /// 写入静默丢掉，回读给空串），或者写入直接抛错，都只落日志 + 返回 false，
  /// 播放器继续能播。失败原因从 [rejectedMpvProperties] 可读（与整表注入同一口径）。
  Future<bool> setTrackOffset(TrackOffset offset) async {
    if (_disposed) return false;
    // 自带纹理的核心没有 mpv 的 sub-delay/audio-delay：偏移由它自己记录与消费。
    final backend = textureBackend;
    if (backend != null) {
      try {
        if (offset.kind == TrackOffsetKind.subtitle) {
          await backend.setSubtitleOffset(offset.milliseconds);
        } else {
          await backend.setAudioOffset(offset.milliseconds);
        }
        _rejectedMpvProperties = const [];
        return true;
      } catch (error) {
        if (!_disposed) _lastEngineError = '$error';
        return false;
      }
    }
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      debugPrint(
        'mpv 时间偏移未生效：当前平台不是 NativePlayer'
        '（${offset.kind.mpvPropertyKey}=${offset.mpvValue}）',
      );
      return false;
    }
    final result = await writeTrackOffsetProperty(
      offset: offset,
      setProperty: (key, value) => platform.setProperty(key, value),
      getProperty: (key) => platform.getProperty(key),
    );
    final rejection = result.rejection;
    _rejectedMpvProperties = rejection == null
        ? const []
        : <MpvPropertyRejection>[rejection];
    if (rejection != null) {
      debugPrint('mpv 属性未生效：${rejection.describe()}');
    }
    return result.applied;
  }

  /// 最近一次播放的诊断快照（§23）。未开始播放时为 null。
  PlaybackDiagnostics? get diagnostics => _diagnostics;

  /// 诊断里的引擎名：按**实际核心**报告，而不是写死 media-kit。
  String get _diagnosticsEngine =>
      textureBackend == null ? PlaybackEngine.mediaKit : PlaybackEngine.mdk;

  // ---------------------------------------------------------------- 字幕

  /// 外挂字幕候选（由播放结果的 `subs` 构建，§10.3）。
  List<SubtitleOption> _externalSubtitleOptions = const [];

  /// 内嵌字幕候选（由播放器上报的字幕轨构建）。
  List<SubtitleOption> _embeddedSubtitleOptions = const [];

  SubtitleOption? _selectedSubtitle;
  String? _subtitleError;
  bool _subtitleBusy = false;

  /// 外挂字幕落盘后的临时文件路径 → 对应菜单条目。
  ///
  /// 为什么落盘而不是用 `SubtitleTrack.data`：media-kit 的 `.data` 会写一个
  /// **没有扩展名**的临时文件（`TempFile` 用 UUID 命名），mpv 只能靠内容嗅探
  /// 识别格式，并出现“轨已加入但 `tracks`/`track` 状态迟迟不刷新”的观测不一致；
  /// 写成带真实扩展名（`.srt`/`.ass`/…）的临时文件后 mpv 能按扩展名直接识别格式，
  /// 轨表也能立即反映出来（Windows 实测，见 phase3 字幕集成测试）。
  /// 宿主先自己带 Header 拉取文本再落盘，因此不会把 Header 泄漏给播放器。
  final Map<String, SubtitleOption> _externalTrackFiles = {};
  final Map<String, SubtitleDocument> _externalTrackDocuments = {};
  final Map<String, ({String path, SubtitleDocument document, String trackId})>
  _loadedExternalSubtitles = {};
  final Map<String, String> _externalTrackSources = {};
  final Set<String> _sessionSubtitleFiles = {};
  final Set<String> _retiredSubtitleFiles = {};
  final MpvSubtitleTrackCache _mpvSubtitleTrackCache = MpvSubtitleTrackCache();
  Future<void> _subtitleWrites = Future<void>.value();
  int _pendingSubtitleWrites = 0;
  int _subtitleSession = 0;
  int _subtitleSelection = 0;

  static bool _sameSubtitle(SubtitleOption? left, SubtitleOption? right) =>
      identical(left, right) ||
      (left != null &&
          right != null &&
          left.id == right.id &&
          left.kind == right.kind &&
          left.url == right.url &&
          left.label == right.label &&
          left.language == right.language &&
          left.format == right.format &&
          left.isDefault == right.isDefault &&
          left.isForced == right.isForced &&
          left.providerId == right.providerId &&
          left.sourceLabel == right.sourceLabel);

  bool _isExternalSubtitleTrack(SubtitleTrack track) =>
      track.uri ||
      track.data ||
      _externalTrackFiles.containsKey(track.id) ||
      _externalTrackSources.containsKey(track.id);

  /// 字幕菜单（外挂 + 内嵌 + 关闭），供播放器页展示（§17.3）。
  List<SubtitleOption> get subtitleOptions =>
      subtitleMenu(_externalSubtitleOptions, _embeddedSubtitleOptions);

  /// 外挂字幕候选（供页面做丢弃统计/展示）。
  List<SubtitleOption> get externalOptions => _externalSubtitleOptions;

  /// 内嵌字幕轨候选。
  List<SubtitleOption> get embeddedOptions => _embeddedSubtitleOptions;

  /// 当前选中的字幕；null 表示未显式选择（交给播放器默认行为）。
  SubtitleOption? get selectedSubtitle => _selectedSubtitle;

  /// 最近一次字幕错误（§10.4：字幕失败只提示，不影响视频播放）。
  String? get subtitleError => _subtitleError;
  bool get subtitleBusy => _subtitleBusy;
  bool get hasSubtitles => subtitleOptions.length > 1;

  /// 设置本次播放结果携带的外挂字幕。
  ///
  /// [onDiscard] 用于上报被丢弃的条目（缺地址/格式不支持），避免静默丢弃。
  void setExternalSubtitles(
    List<SubtitleInfo> subs, {
    void Function(SubtitleInfo sub, String reason)? onDiscard,
    String providerId = '',
    String sourceLabel = '',
  }) {
    if (_disposed) return;
    final options = externalSubtitleOptions(
      subs,
      onDiscard: onDiscard,
      providerId: providerId,
      sourceLabel: sourceLabel,
    );
    if (_disposed) return;
    if (options.length == _externalSubtitleOptions.length &&
        Iterable<int>.generate(options.length).every(
          (index) =>
              _sameSubtitle(options[index], _externalSubtitleOptions[index]),
        )) {
      return;
    }
    _externalSubtitleOptions = options;
    for (final entry in _externalTrackFiles.entries.toList()) {
      final current = options.where((option) => option.url == entry.value.url);
      if (current.isNotEmpty) _externalTrackFiles[entry.key] = current.first;
    }
    final selected = _selectedSubtitle;
    if (selected?.isExternal == true) {
      final current = options.where((option) => option.url == selected!.url);
      if (current.isNotEmpty) _selectedSubtitle = current.first;
    }
    notifyListeners();
  }

  /// 自动启用默认/强制外挂字幕（§10.3）。
  ///
  /// 内嵌轨的默认选择由 mpv 自己处理（`default` 标记）；这里只负责外挂字幕，
  /// 因为引擎无从知道它们的存在。返回 true 表示已启用。
  Future<bool> applyDefaultSubtitle({
    Map<String, String> headers = const {},
  }) async {
    if (_disposed || _selectedSubtitle != null) return false;
    final option = defaultSubtitleOption(_externalSubtitleOptions);
    if (option == null) return false;
    return selectSubtitle(option, headers: headers);
  }

  // Generated tracks use playback-local identities. They never go through the
  // URL loader or carry authentication headers from the original subtitle.
  final _translations = <String, SubtitleDocument>{};

  Future<bool> applyTranslatedSubtitle(String text, String format) async {
    if (_disposed ||
        !const {'srt', 'vtt', 'ass', 'ssa'}.contains(format) ||
        text.trim().isEmpty ||
        text.length > maxSubtitleBytes) {
      return false;
    }
    final size = utf8.encode(text).length;
    if (size > maxSubtitleBytes) return false;
    for (final option in _externalSubtitleOptions) {
      final cached = _translations[option.url];
      if (cached != null && cached.format == format && cached.text == text) {
        return selectSubtitle(option);
      }
    }
    // Bound temporary media even when translating the same track many times.
    if (_translations.length >= 8) return false;
    final source =
        'webhtv-translation:$_subtitleSession/${_subtitleSelection + 1}.$format';
    _translations[source] = SubtitleDocument(
      text: text,
      format: format,
      sourceUrl: source,
      encoding: 'utf-8',
      byteLength: size,
    );
    final ok = await selectSubtitle(
      SubtitleOption(
        id: source,
        label: '译文 ${_translations.length}',
        sourceLabel: '字幕翻译',
        kind: SubtitleSourceKind.external,
        format: format,
        url: source,
      ),
    );
    if (!ok) _translations.remove(source);
    return ok;
  }

  Future<SubtitleDocument> _subtitleDocumentFor(
    SubtitleOption option,
    Map<String, String> headers,
  ) async {
    final source = option.url?.trim() ?? '';
    if (source.startsWith('webhtv-translation:')) {
      return _translations[source] ?? (throw StateError('译轨已过期'));
    }
    return _subtitleLoader.load(
      SubtitleInfo(
        url: source,
        name: option.label,
        lang: option.language,
        format: option.format,
      ),
      headers: headers,
    );
  }

  /// 选择字幕轨（关闭 / 内嵌 / 外挂）。
  ///
  /// 任何失败都只落到 [subtitleError]，**不抛出、不影响视频播放**（§10.4）。
  Future<bool> selectSubtitle(
    SubtitleOption option, {
    Map<String, String> headers = const {},
  }) async {
    if (_disposed) return false;
    final session = _subtitleSession;
    final selection = ++_subtitleSelection;
    bool isCurrent() =>
        !_disposed &&
        session == _subtitleSession &&
        selection == _subtitleSelection;
    _subtitleBusy = true;
    _subtitleError = null;
    notifyListeners();
    try {
      final platform = _player.platform;
      if (option.id == SubtitleOption.offId) {
        final previous = _player.state.track.subtitle;
        await _serializeSubtitleWrite(
          () => _player.setSubtitleTrack(SubtitleTrack.no()),
        );
        if (!isCurrent()) {
          await _serializeSubtitleWrite(
            () => _player.setSubtitleTrack(previous),
          );
          return false;
        }
        _selectedSubtitle = SubtitleOption.off;
        _selectedSubtitleDocument = null;
        return true;
      }
      if (option.isExternal) {
        if (platform is NativePlayer &&
            await _supportsNativeSubtitleCommands(platform)) {
          if (!isCurrent()) return false;
          try {
            return await _selectNativeExternalSubtitle(
              platform,
              option,
              headers: headers,
              session: session,
              isCurrent: isCurrent,
            );
          } on UnsupportedError {
            // Fall back to setSubtitleTrack on narrow NativePlayer fakes.
          } on NoSuchMethodError {
            // Fall back to setSubtitleTrack on narrow NativePlayer fakes.
          }
        }
        return await _selectExternalSubtitleWithPlayer(
          option,
          headers: headers,
          session: session,
          isCurrent: isCurrent,
        );
      }
      if (!option.id.startsWith('embedded:')) {
        throw ArgumentError.value(
          option.id,
          'option.id',
          'Unknown subtitle option',
        );
      }
      final trackId = option.id.substring('embedded:'.length);
      if (platform is NativePlayer &&
          await _supportsNativeSubtitleCommands(platform)) {
        if (!isCurrent()) return false;
        try {
          return await _serializeSubtitleWrite(() async {
            if (!isCurrent()) return false;
            final previous = await _readNativeProperty(platform, 'sid');
            final selected = await _writeNativeSid(
              platform,
              trackId,
              session: session,
              isCurrent: isCurrent,
            );
            if (!selected) {
              await _restoreNativeSid(platform, previous, session);
              return false;
            }
            await _clearCollidingSecondarySubtitle(platform, trackId, session);
            _selectedSubtitle = option;
            _selectedSubtitleDocument = null;
            _publishNativeSubtitleTrack(platform, trackId, option);
            return true;
          });
        } on UnsupportedError {
          // Fall back to setSubtitleTrack on narrow NativePlayer fakes.
        } on NoSuchMethodError {
          // Fall back to setSubtitleTrack on narrow NativePlayer fakes.
        }
      }
      final previous = _player.state.track.subtitle;
      await _serializeSubtitleWrite(
        () => _player.setSubtitleTrack(
          SubtitleTrack(
            trackId,
            option.label,
            option.language.isEmpty ? null : option.language,
          ),
        ),
      );
      if (!isCurrent()) {
        await _serializeSubtitleWrite(() => _player.setSubtitleTrack(previous));
        return false;
      }
      _selectedSubtitle = option;
      _selectedSubtitleDocument = null;
      return true;
    } catch (error) {
      if (isCurrent()) _subtitleError = describeSubtitleFailure(error);
      return false;
    } finally {
      if (!_disposed && selection == _subtitleSelection) {
        _subtitleBusy = false;
        notifyListeners();
      }
    }
  }

  Future<T> _serializeSubtitleWrite<T>(Future<T> Function() write) {
    _pendingSubtitleWrites++;
    final operation = _subtitleWrites.then((_) => write());
    _subtitleWrites = operation.then<void>(
      (_) {
        _pendingSubtitleWrites--;
      },
      onError: (Object _, StackTrace _) {
        _pendingSubtitleWrites--;
      },
    );
    return operation;
  }

  Future<void> _waitForSubtitleWrites() async {
    while (_pendingSubtitleWrites > 0) {
      final pending = _subtitleWrites;
      await pending;
    }
  }

  void _publishNativeSubtitleTrack(
    NativePlayer player,
    String id,
    SubtitleOption option,
  ) {
    if (_disposed) return;
    try {
      player.state = player.state.copyWith(
        track: player.state.track.copyWith(
          subtitle: SubtitleTrack(
            id,
            option.label,
            option.language.isEmpty ? null : option.language,
          ),
        ),
      );
      // Native sid writes do not update media-kit's selected Track snapshot.
      // ignore: invalid_use_of_protected_member
      if (!player.trackController.isClosed) {
        // ignore: invalid_use_of_protected_member
        player.trackController.add(player.state.track);
      }
    } on NoSuchMethodError {
      // Narrow NativePlayer fakes may not implement mutable PlatformPlayer state.
    }
  }

  Future<String> _readNativeProperty(
    NativePlayer player,
    String property,
  ) async {
    try {
      return (await player.getProperty(property)).trim();
    } catch (_) {
      return '';
    }
  }

  Future<bool> _supportsNativeSubtitleCommands(NativePlayer player) async {
    try {
      final sid = (await player.getProperty('sid')).trim();
      return sid.isNotEmpty;
    } on UnsupportedError {
      return false;
    } on NoSuchMethodError {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _restoreNativeSid(
    NativePlayer player,
    String sid,
    int session,
  ) async {
    if (sid.isEmpty || _disposed || session != _subtitleSession) return;
    try {
      await player.setProperty('sid', sid);
    } catch (_) {
      // The original selection is best-effort if the media is closing.
    }
  }

  Future<void> _restoreNativeSecondarySid(
    NativePlayer player,
    String secondarySid,
    int session,
  ) async {
    if (secondarySid.isEmpty || _disposed || session != _subtitleSession) {
      return;
    }
    try {
      await player.setProperty(_secondarySidKey, secondarySid);
    } catch (_) {
      // Best-effort restore if the media is closing.
    }
  }

  Future<void> _clearCollidingSecondarySubtitle(
    NativePlayer player,
    String primaryTrackId,
    int session,
  ) async {
    if (_disposed || session != _subtitleSession) return;
    final primary = primaryTrackId.trim();
    if (primary.isEmpty || !isRealSubtitleTrackId(primary)) return;
    final actualSecondary = await _readNativeProperty(player, _secondarySidKey);
    if (_secondarySubtitleId != primary && actualSecondary != primary) return;
    if (_disposed || session != _subtitleSession) return;
    try {
      await player.setProperty(_secondarySidKey, secondarySubtitleOffId);
    } catch (_) {
      // Best-effort clear when media is closing.
    }
    if (!_disposed && session == _subtitleSession) {
      _secondarySubtitleId = secondarySubtitleOffId;
    }
  }

  Future<bool> _writeNativeSid(
    NativePlayer player,
    String trackId, {
    String? expectedPath,
    required int session,
    required bool Function() isCurrent,
  }) async {
    final previous = await _readNativeProperty(player, 'sid');
    final previousSecondary = await _readNativeProperty(
      player,
      _secondarySidKey,
    );
    final hadSecondaryCollision =
        _secondarySubtitleId == trackId || previousSecondary == trackId;
    if (hadSecondaryCollision) {
      try {
        await player.setProperty(_secondarySidKey, secondarySubtitleOffId);
      } catch (_) {
        // Best-effort clear before switching primary to the colliding track.
      }
    }
    await player.setProperty('sid', trackId);
    var selected = false;
    for (var attempt = 0; attempt < 16; attempt++) {
      if (_disposed || session != _subtitleSession) break;
      final actual = (await player.getProperty('sid')).trim();
      final tracks = await _readNativeSubtitleTracks(player);
      selected =
          actual == trackId &&
          tracks.any(
            (track) =>
                track.id == trackId &&
                track.type == 'sub' &&
                (expectedPath == null ||
                    track.externalFilename == null ||
                    track.externalFilename == expectedPath),
          );
      if (selected) break;
      if (attempt < 15) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
    if (!selected) {
      await _restoreNativeSid(player, previous, session);
      if (hadSecondaryCollision) {
        await _restoreNativeSecondarySid(player, previousSecondary, session);
      }
      throw StateError('MPV did not confirm subtitle track $trackId');
    }
    if (!isCurrent()) {
      await _restoreNativeSid(player, previous, session);
      if (hadSecondaryCollision) {
        await _restoreNativeSecondarySid(player, previousSecondary, session);
      }
      return false;
    }
    if (hadSecondaryCollision && !_disposed && session == _subtitleSession) {
      _secondarySubtitleId = secondarySubtitleOffId;
    }
    return true;
  }

  Future<
    List<({String id, String type, String? externalFilename, bool external})>
  >
  _readNativeSubtitleTracks(NativePlayer player) async {
    final raw = await _readNativeProperty(player, 'track-list');
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final tracks = decoded
            .whereType<Map>()
            .map((entry) => _nativeTrack(entry))
            .whereType<
              ({
                String id,
                String type,
                String? externalFilename,
                bool external,
              })
            >()
            .toList(growable: false);
        if (tracks.isNotEmpty) return tracks;
      }
    } catch (_) {
      // Native string property readers may expose only indexed track properties.
    }
    final count =
        int.tryParse(await _readNativeProperty(player, 'track-list/count')) ??
        0;
    final tracks =
        <({String id, String type, String? externalFilename, bool external})>[];
    for (var index = 0; index < count.clamp(0, 256); index++) {
      final prefix = 'track-list/$index/';
      final id = await _readNativeProperty(player, '${prefix}id');
      final type = await _readNativeProperty(player, '${prefix}type');
      final filename = await _readNativeProperty(
        player,
        '${prefix}external-filename',
      );
      final external =
          (await _readNativeProperty(player, '${prefix}external')) == 'yes';
      if (id.isNotEmpty) {
        tracks.add((
          id: id,
          type: type,
          externalFilename: filename.isEmpty ? null : filename,
          external: external,
        ));
      }
    }
    return tracks;
  }

  ({String id, String type, String? externalFilename, bool external})?
  _nativeTrack(Map entry) {
    final id = entry['id']?.toString().trim() ?? '';
    final type = entry['type']?.toString().trim() ?? '';
    final filename = entry['external-filename']?.toString().trim() ?? '';
    final rawExternal = entry['external'];
    final external =
        rawExternal == true ||
        rawExternal?.toString().toLowerCase() == 'yes' ||
        rawExternal?.toString().toLowerCase() == 'true';
    if (id.isEmpty || type.isEmpty) return null;
    return (
      id: id,
      type: type,
      externalFilename: filename.isEmpty ? null : filename,
      external: external,
    );
  }

  bool _sameNativeSubtitleTracks(
    List<({String id, String type, String? externalFilename, bool external})>
    left,
    List<({String id, String type, String? externalFilename, bool external})>
    right,
  ) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      final a = left[index];
      final b = right[index];
      if (a.id != b.id ||
          a.type != b.type ||
          a.externalFilename != b.externalFilename ||
          a.external != b.external) {
        return false;
      }
    }
    return true;
  }

  Future<String?> _waitForAddedSubtitleTrack(
    NativePlayer player,
    String path,
    Set<String> previousIds, {
    required int session,
    required String previousSid,
    required bool stableBaseline,
  }) async {
    for (var attempt = 0; attempt < 20; attempt++) {
      if (_disposed || session != _subtitleSession) return null;
      final tracks = await _readNativeSubtitleTracks(player);
      final subtitles = tracks.where((track) => track.type == 'sub').toList();
      final newTrack = subtitles
          .where((track) => !previousIds.contains(track.id))
          .toList();
      final matchingFile = subtitles
          .where((track) => track.externalFilename == path)
          .toList();
      if (matchingFile.length == 1) return matchingFile.single.id;
      final actualSid = await _readNativeProperty(player, 'sid');
      if (newTrack.length == 1 &&
          newTrack.single.id != previousSid &&
          actualSid == newTrack.single.id &&
          (stableBaseline || newTrack.single.external)) {
        return newTrack.single.id;
      }
      if (attempt < 19) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
    return null;
  }

  bool _isLikelyHlsOrDash(String? url) {
    if (url == null) return false;
    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? url.split('?').first).toLowerCase();
    return path.endsWith('.m3u8') ||
        path.endsWith('.m3u') ||
        path.endsWith('.mpd');
  }

  Future<void> _addNativeSubtitle(
    NativePlayer player, {
    required String path,
    required SubtitleOption option,
  }) async {
    final demuxer = await _readNativeProperty(player, 'demuxer');
    final lavfFormat = await _readNativeProperty(player, 'demuxer-lavf-format');
    final resetOptions =
        _isLikelyHlsOrDash(_currentUrl) ||
        demuxer.isNotEmpty ||
        lavfFormat.isNotEmpty;
    try {
      if (resetOptions) {
        await player.setProperty('demuxer', '');
        await player.setProperty('demuxer-lavf-format', '');
      }
      await player.command([
        'sub-add',
        path,
        'select',
        option.label,
        option.language.isEmpty ? 'auto' : option.language,
      ]);
    } finally {
      if (resetOptions) {
        await player.setProperty('demuxer-lavf-format', lavfFormat);
        await player.setProperty('demuxer', demuxer);
      }
    }
  }

  SubtitleOption _registerExternalSubtitle(SubtitleOption option) {
    final existing = _externalSubtitleOptions.indexWhere(
      (candidate) => candidate.url == option.url,
    );
    if (existing >= 0) {
      final current = _externalSubtitleOptions[existing];
      final updated = SubtitleOption(
        id: current.id,
        label: option.label,
        kind: SubtitleSourceKind.external,
        language: option.language,
        isForced: option.isForced,
        isDefault: option.isDefault,
        format: option.format,
        url: current.url,
        providerId: option.providerId,
        sourceLabel: option.sourceLabel,
      );
      final copy = List<SubtitleOption>.of(_externalSubtitleOptions);
      copy.removeAt(existing);
      copy.insert(0, updated);
      _externalSubtitleOptions = copy;
      return updated;
    }
    final all = [..._externalSubtitleOptions, option];
    _externalSubtitleOptions = List<SubtitleOption>.generate(all.length, (
      index,
    ) {
      final candidate = all[index];
      return SubtitleOption(
        id: 'external:$index',
        label: candidate.label,
        kind: SubtitleSourceKind.external,
        language: candidate.language,
        isForced: candidate.isForced,
        isDefault: candidate.isDefault,
        format: candidate.format,
        url: candidate.url,
        providerId: candidate.providerId,
        sourceLabel: candidate.sourceLabel,
      );
    });
    return _externalSubtitleOptions.last;
  }

  void _recordLoadedExternalSubtitle({
    required String source,
    required String path,
    required SubtitleDocument document,
    required String trackId,
    required SubtitleOption option,
  }) {
    _mpvSubtitleTrackCache.remember(source, trackId);
    _loadedExternalSubtitles[source] = (
      path: path,
      document: document,
      trackId: trackId,
    );
    _externalTrackFiles[path] = option;
    _externalTrackDocuments[path] = document;
    _externalTrackSources[trackId] = source;
    _updateEmbeddedSubtitles(_tracks.subtitle);
  }

  Future<bool> _selectNativeExternalSubtitle(
    NativePlayer player,
    SubtitleOption option, {
    required Map<String, String> headers,
    required int session,
    required bool Function() isCurrent,
  }) async {
    final source = option.url?.trim() ?? '';
    if (source.isEmpty) throw ArgumentError.value(source, 'option.url');
    final loaded = _loadedExternalSubtitles[source];
    final cachedId = _mpvSubtitleTrackCache.trackFor(source);
    if (loaded != null && cachedId == loaded.trackId) {
      final reused = await _serializeSubtitleWrite<bool?>(() async {
        if (!isCurrent()) return false;
        final tracks = await _readNativeSubtitleTracks(player);
        final exists = tracks.any(
          (track) =>
              track.id == cachedId &&
              track.type == 'sub' &&
              (track.externalFilename == null ||
                  track.externalFilename == loaded.path),
        );
        if (!exists) return null;
        final selected = await _writeNativeSid(
          player,
          cachedId!,
          expectedPath: loaded.path,
          session: session,
          isCurrent: isCurrent,
        );
        if (!selected) return false;
        await _clearCollidingSecondarySubtitle(player, cachedId, session);
        final registered = _registerExternalSubtitle(option);
        _externalTrackFiles[loaded.path] = registered;
        _selectedSubtitle = registered;
        _selectedSubtitleDocument = loaded.document;
        _publishNativeSubtitleTrack(player, cachedId, registered);
        return true;
      });
      if (reused != null) return reused;
    }
    final document = await _subtitleDocumentFor(option, headers);
    if (!isCurrent()) return false;
    final file = await _writeSubtitleFile(document);
    _sessionSubtitleFiles.add(file.path);
    if (!isCurrent()) {
      _sessionSubtitleFiles.remove(file.path);
      await _deleteSubtitleFiles([file.path]);
      return false;
    }
    return _serializeSubtitleWrite(() async {
      if (!isCurrent()) {
        _sessionSubtitleFiles.remove(file.path);
        await _deleteSubtitleFiles([file.path]);
        return false;
      }
      final previous = await _readNativeProperty(player, 'sid');
      final firstSnapshot = await _readNativeSubtitleTracks(player);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final before = await _readNativeSubtitleTracks(player);
      final stableBaseline = _sameNativeSubtitleTracks(firstSnapshot, before);
      final beforeIds = before.map((track) => track.id).toSet();
      try {
        await _addNativeSubtitle(player, path: file.path, option: option);
        if (session != _subtitleSession) return false;
        final trackId = await _waitForAddedSubtitleTrack(
          player,
          file.path,
          beforeIds,
          session: session,
          previousSid: previous,
          stableBaseline: stableBaseline,
        );
        if (trackId == null) {
          throw StateError('MPV did not report the newly added subtitle track');
        }
        _recordLoadedExternalSubtitle(
          source: source,
          path: file.path,
          document: document,
          trackId: trackId,
          option: option,
        );
        final actualSid = await _readNativeProperty(player, 'sid');
        if (actualSid != trackId) {
          final selected = await _writeNativeSid(
            player,
            trackId,
            expectedPath: file.path,
            session: session,
            isCurrent: isCurrent,
          );
          if (!selected) return false;
        } else {
          final tracks = await _readNativeSubtitleTracks(player);
          if (!tracks.any(
            (track) =>
                track.id == trackId &&
                track.type == 'sub' &&
                (track.externalFilename == null ||
                    track.externalFilename == file.path),
          )) {
            throw StateError(
              'MPV subtitle track does not match the added file',
            );
          }
        }
        if (!isCurrent()) {
          await _restoreNativeSid(player, previous, session);
          return false;
        }
        await _clearCollidingSecondarySubtitle(player, trackId, session);
        final registered = _registerExternalSubtitle(option);
        _externalTrackFiles[file.path] = registered;
        _selectedSubtitle = registered;
        _selectedSubtitleDocument = document;
        _publishNativeSubtitleTrack(player, trackId, registered);
        return true;
      } catch (_) {
        if (session == _subtitleSession && !isCurrent()) {
          await _restoreNativeSid(player, previous, session);
        } else if (session == _subtitleSession) {
          await _restoreNativeSid(player, previous, session);
        }
        rethrow;
      }
    });
  }

  Future<bool> _selectExternalSubtitleWithPlayer(
    SubtitleOption option, {
    required Map<String, String> headers,
    required int session,
    required bool Function() isCurrent,
  }) async {
    final source = option.url?.trim() ?? '';
    if (source.isEmpty) throw ArgumentError.value(source, 'option.url');
    final document = await _subtitleDocumentFor(option, headers);
    if (!isCurrent()) return false;
    final file = await _writeSubtitleFile(document);
    _sessionSubtitleFiles.add(file.path);
    if (!isCurrent()) {
      _sessionSubtitleFiles.remove(file.path);
      await _deleteSubtitleFiles([file.path]);
      return false;
    }
    return _serializeSubtitleWrite(() async {
      if (!isCurrent()) {
        _sessionSubtitleFiles.remove(file.path);
        await _deleteSubtitleFiles([file.path]);
        return false;
      }
      final previous = _player.state.track.subtitle;
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          file.path,
          title: option.label,
          language: option.language.isEmpty ? 'auto' : option.language,
        ),
      );
      if (!isCurrent()) {
        await _player.setSubtitleTrack(previous);
        return false;
      }
      final registered = _registerExternalSubtitle(option);
      _externalTrackFiles[file.path] = registered;
      _externalTrackDocuments[file.path] = document;
      _selectedSubtitleDocument = document;
      _selectedSubtitle = registered;
      return true;
    });
  }

  /// 清空字幕错误（用户重新选择时）。
  void clearSubtitleError() {
    if (_disposed || _subtitleError == null) return;
    _subtitleError = null;
    notifyListeners();
  }

  /// 把字幕文本写入带正确扩展名的临时文件（§10.3）。
  Future<File> _writeSubtitleFile(SubtitleDocument document) async {
    final directory = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}webhtv-pc-subtitles',
    );
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final extension = document.format.isEmpty ? 'srt' : document.format;
    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'sub-${DateTime.now().microsecondsSinceEpoch}.$extension',
    );
    await file.writeAsString(document.text);
    return file;
  }

  Set<String> _invalidateSubtitleSession() {
    _subtitleSession++;
    _subtitleSelection++;
    _subtitleWrites = Future<void>.value();
    _pendingSubtitleWrites = 0;
    _mpvSubtitleTrackCache.clear();
    _loadedExternalSubtitles.clear();
    _externalTrackFiles.clear();
    _externalTrackDocuments.clear();
    _translations.clear();
    _externalTrackSources.clear();
    _retiredSubtitleFiles.addAll(_sessionSubtitleFiles);
    _sessionSubtitleFiles.clear();
    _externalSubtitleOptions = const [];
    _embeddedSubtitleOptions = const [];
    _tracks = const Tracks();
    _selectedSubtitle = null;
    _selectedSubtitleDocument = null;
    _secondarySubtitleId = secondarySubtitleOffId;
    _subtitleError = null;
    if (!_disposed) _subtitleBusy = false;
    return Set<String>.of(_retiredSubtitleFiles);
  }

  Future<void> _deleteSubtitleFiles(Iterable<String> paths) async {
    for (final path in paths) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Temporary-file cleanup is best effort after tracks are unloaded.
      }
    }
  }

  Future<void> _deleteRetiredSubtitleFiles(Set<String> paths) async {
    await _deleteSubtitleFiles(paths);
    _retiredSubtitleFiles.removeAll(paths);
  }

  double get progress {
    if (_duration.inMilliseconds <= 0) return 0;
    return (_position.inMilliseconds / _duration.inMilliseconds).clamp(
      0.0,
      1.0,
    );
  }

  void _bind() {
    _subscriptions.addAll([
      _player.stream.position.listen((value) {
        if (_disposed) return;
        // 引擎的原始上报永远照收：占位只影响显示，不影响"是否真的到位"的判定。
        _enginePositionRevision++;
        _enginePosition = value;
        if (value > Duration.zero) _enginePositionSeen = true;
        // 重开期间引擎会先报 0：那是 stop() 的回声，不是用户的位置。
        final reposition = _repositionTarget;
        if (reposition != null &&
            value < reposition &&
            value <= Duration.zero) {
          _position = reposition;
        } else {
          _position = value;
        }
        notifyListeners();
      }),
      _player.stream.duration.listen((value) {
        if (_disposed) return;
        // 同上：重开期间先到的 0 会清空总时长，界面就成了 00:00/00:00。
        if (value <= Duration.zero &&
            _repositionTarget != null &&
            _duration > Duration.zero) {
          return;
        }
        _duration = value;
        notifyListeners();
      }),
      _player.stream.buffer.listen((value) {
        if (_disposed) return;
        _buffered = value;
        notifyListeners();
      }),
      _player.stream.buffering.listen((value) {
        if (_disposed) return;
        _buffering = value;
        // 停止缓冲时把百分比清空：那是上一次卡顿留下的残值，留着会让
        // 下一次卡顿在引擎上报之前先闪一下旧数字。
        if (!value) _bufferingPercent = null;
        notifyListeners();
      }),
      _player.stream.bufferingPercentage.listen((value) {
        if (_disposed) return;
        // mpv 在非缓冲期也会持续上报 0；0 是真实的"还没填"，不是"没数据"，
        // 这里照收，由界面决定怎么画。
        _bufferingPercent = value.clamp(0, 100).toDouble();
        notifyListeners();
      }),
      _player.stream.playing.listen((value) {
        if (_disposed) return;
        _playing = value;
        notifyListeners();
      }),
      _player.stream.completed.listen((value) {
        if (_disposed) return;
        _completed = value;
        notifyListeners();
      }),
      _player.stream.volume.listen((value) {
        if (_disposed || _volumeOverridden || !value.isFinite) return;
        _volume = _safeVolume(value);
        if (_volume > 0) _volumeBeforeMute = _volume;
        _muted = _volume == 0;
        notifyListeners();
      }),
      _player.stream.rate.listen((value) {
        // Backends update state before enqueueing rate events. Drop stale telemetry.
        if (_disposed || value != _player.state.rate) return;
        _rate = value;
        notifyListeners();
      }),
      _player.stream.videoParams.listen((value) {
        if (_disposed) return;
        _videoParams = value;
        notifyListeners();
      }),
      _player.stream.audioParams.listen((value) {
        if (_disposed) return;
        _audioParams = value;
        notifyListeners();
      }),
      _player.stream.audioBitrate.listen((value) {
        if (_disposed) return;
        _audioBitrate = value;
        notifyListeners();
      }),
      _player.stream.width.listen((value) {
        if (_disposed) return;
        _videoWidth = value;
        notifyListeners();
      }),
      _player.stream.height.listen((value) {
        if (_disposed) return;
        _videoHeight = value;
        notifyListeners();
      }),
      _player.stream.log.listen((entry) {
        if (!_disposed && (entry.level == 'error' || entry.level == 'fatal')) {
          _handleAnime4kError(entry.text);
          _handleAudioFilterError(entry.text);
        }
      }),
      _player.stream.error.listen((message) {
        if (_disposed ||
            _handleAnime4kError(message) ||
            _handleAudioFilterError(message)) {
          return;
        }
        invalidateMediaSpecs(notify: false);
        _lastEngineError = message;
        _playbackErrorMessage = message;
        _playbackErrorRevision++;
        // 非致命告警（无声卡/无 GPU）不应被当成加载失败：加载结果以 duration 判定。
        notifyListeners();
      }),
      _player.stream.tracks.listen((tracks) {
        if (_disposed) return;
        _tracks = tracks;
        _updateEmbeddedSubtitles(tracks.subtitle);
        if (_disposed) return;
        notifyListeners();
      }),
      _player.stream.track.listen((track) {
        if (_disposed) return;
        _syncSelectedSubtitle(track.subtitle);
        if (_disposed) return;
        notifyListeners();
      }),
    ]);
  }

  /// 观察 mpv 的 `seeking` 属性，维护 [isSeeking]。
  ///
  /// **用属性观察而不是轮询**：seek 的开始与结束都是事件，轮询只能把它们
  /// 采样成「大概什么时候开始、什么时候结束」——短 seek 会整段漏掉，长
  /// seek 结束后还会多挂一个采样间隔，而那时提示早该消失了。
  ///
  /// 非 `NativePlayer`（Web/移动构建）没有这个属性，[isSeeking] 安全地保持
  /// false；注册失败同样只影响提示，不影响播放。
  Future<void> _observeSeeking() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.observeProperty('seeking', (value) async {
        _applySeeking(value.trim() == 'yes');
      });
    } catch (_) {
      return;
    }
    // 注册本身是异步的，期间页面可能已经销毁：立刻撤销，免得在已释放的
    // 引擎上留下一个永远不会被移除的观察。
    if (_disposed) unawaited(_unobserveSeeking());
  }

  void _applySeeking(bool value) {
    if (_disposed || _seeking == value) return;
    _seeking = value;
    notifyListeners();
  }

  /// 撤销 `seeking` 观察（见 [_observeSeeking]）。
  ///
  /// 吞掉异常：注册与撤销都是异步的，两者之间有「还没来得及观察」的窗口，
  /// 此时 media-kit 会以 `Not observed` 报错，而它并不代表故障。
  Future<void> _unobserveSeeking() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.unobserveProperty('seeking');
    } catch (_) {
      // 未观察 / 引擎已销毁都无需处理。
    }
  }

  /// 播放器上报的内嵌字幕轨变化（切集/换片后重新计算菜单）。
  void _updateEmbeddedSubtitles(List<SubtitleTrack> tracks) {
    if (_disposed) return;
    final options = embeddedSubtitleOptions(
      tracks
          .where((track) => !_isExternalSubtitleTrack(track))
          .map(
            (track) => (
              id: track.id,
              title: track.title ?? '',
              language: track.language ?? '',
              isDefault: track.isDefault ?? false,
            ),
          ),
    );
    if (options.length == _embeddedSubtitleOptions.length &&
        Iterable<int>.generate(options.length).every(
          (index) =>
              _sameSubtitle(options[index], _embeddedSubtitleOptions[index]),
        )) {
      return;
    }
    _embeddedSubtitleOptions = options;
    notifyListeners();
  }

  /// 播放器当前字幕轨 → 菜单选中态。
  void _syncSelectedSubtitle(SubtitleTrack track) {
    if (_disposed) return;
    if (_isExternalSubtitleTrack(track)) {
      final external = _externalTrackFiles[track.id];
      final source = _externalTrackSources[track.id];
      final loaded = source == null ? null : _loadedExternalSubtitles[source];
      final document = loaded?.document ?? _externalTrackDocuments[track.id];
      final mapped =
          external ??
          (loaded == null ? null : _externalTrackFiles[loaded.path]);
      if (mapped != null) {
        final changed =
            !_sameSubtitle(_selectedSubtitle, mapped) ||
            _selectedSubtitleDocument != document;
        _selectedSubtitle = mapped;
        _selectedSubtitleDocument = document;
        if (changed) notifyListeners();
      }
      return;
    }
    if (!isRealSubtitleTrackId(track.id)) {
      final next = track.id.trim() == 'no' ? SubtitleOption.off : null;
      if (!_sameSubtitle(_selectedSubtitle, next)) {
        _selectedSubtitle = next;
        _selectedSubtitleDocument = null;
        notifyListeners();
      }
      return;
    }
    final matched = _embeddedSubtitleOptions.firstWhere(
      (option) => option.id == 'embedded:${track.id}',
      orElse: () => SubtitleOption.off,
    );
    final next = matched.id == SubtitleOption.offId ? null : matched;
    if (!_sameSubtitle(_selectedSubtitle, next)) {
      _selectedSubtitle = next;
      _selectedSubtitleDocument = null;
      notifyListeners();
    }
  }

  /// 加载媒体。
  ///
  /// [headers] 由 PlaybackResolver 给出，已经完成全局 → 站点 → 播放结果优先级合并。
  /// [diagnosticsBuilder] 由 [openWithRetry] 传入以跨重试累积阶段；直接调用时为 null，
  /// 本次加载自建。
  Future<PlayerLoadOutcome> open(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = playerLoadTimeout,
    Duration firstFrameTimeout = const Duration(seconds: 5),
    bool awaitFirstFrame = true,
    bool play = true,
    PlaybackDiagnosticsBuilder? diagnosticsBuilder,
    String? siteKey,
    String? flag,
    String? episodeName,
    bool Function()? isCurrent,
    Duration? startAt,
  }) async {
    if (_disposed) {
      return _failure(
        url,
        'PlayerController is disposed',
        Stopwatch()..start(),
      );
    }
    if (isCurrent != null && !isCurrent()) {
      return _failure(url, 'Playback superseded', Stopwatch()..start());
    }
    final retiredSubtitleFiles = _invalidateSubtitleSession();
    invalidateMediaSpecs(notify: false);
    final mediaSpecsGeneration = _mediaSpecsGeneration;
    _loading = true;
    // 换媒体就是换会话基线：上一集的字节增量不能算到这一集头上。
    resetNetworkRate();
    _completed = false;
    _lastEngineError = null;
    _playbackErrorMessage = null;
    _currentUrl = url;
    _thumbnails.setMedia(url, headers: headers);

    // 诊断：记录入口地址与注入 Header（输出时统一脱敏，§23）。
    final builder =
        diagnosticsBuilder ??
        PlaybackDiagnosticsBuilder(
          engine: _diagnosticsEngine,
          siteKey: siteKey,
          flag: flag,
          episodeName: episodeName,
        );
    _diagnosticsBuilder = builder;
    builder.setFinalUrl(url);
    builder.setHeaders(headers);
    notifyListeners();

    if (_disposed) {
      return _failure(
        url,
        'PlayerController is disposed',
        Stopwatch()..start(),
      );
    }
    final stopwatch = Stopwatch()..start();
    final loadCompleter = Completer<Duration>();
    final localSubscriptions = <StreamSubscription<dynamic>>[];
    Duration? firstFrame;
    Duration? startLandingPosition;
    var openIssued = false;
    var nativeOpenCompleted = false;
    String? loadError;

    void completeLoad() {
      if (loadCompleter.isCompleted) return;
      if (_player.state.duration <= Duration.zero) return;
      loadCompleter.complete(stopwatch.elapsed);
    }

    localSubscriptions.add(
      _player.stream.error.listen((message) => loadError ??= message),
    );
    localSubscriptions.add(
      _player.stream.duration.listen((value) {
        if (value > Duration.zero) completeLoad();
      }),
    );
    final platform = _player.platform;
    final mdk = platform is MdkPlatformPlayer ? platform : null;
    localSubscriptions.add(
      mdk != null
          ? mdk.onRenderedVideoFrame.listen((_) {
              if (openIssued) firstFrame ??= stopwatch.elapsed;
            })
          : _player.stream.position.listen((value) {
              if (openIssued && value > Duration.zero) {
                firstFrame ??= stopwatch.elapsed;
              }
            }),
    );
    localSubscriptions.add(
      _player.stream.playing.listen((value) {
        if (value) completeLoad();
      }),
    );

    final cancellation = isCurrent == null ? null : Completer<void>();
    _liveOpenCancellation = cancellation;
    try {
      if (_disposed || (isCurrent != null && !isCurrent())) {
        return _failure(url, 'Playback superseded', stopwatch);
      }
      if (_volumeOverridden) {
        final restoration = _restoreVolumeForOpen();
        if (cancellation == null) {
          await restoration;
        } else {
          await _awaitLiveOpen(restoration, timeout, cancellation);
        }
      }
      if (_disposed || (isCurrent != null && !isCurrent())) {
        return _failure(url, 'Playback superseded', stopwatch);
      }
      _nativeOpenPending = true;
      // **起播定位必须在 loadfile 之前写进 mpv 的 `start` 选项**：那样整个定位
      // 发生在**同一条** HTTP 连接内。打开之后再 seek 需要第二条连接，而站点
      // 只允许 1 条活动流，会回 429，seek 失败后 mpv 直接把 `time-pos` 报成
      // `duration`（`.probe/seek-fix-verify` 有实测）。
      //
      // 不能用 media_kit 的 `Media.start`：它走 `setProperty`，实测对 `start`
      // 无效（见 [MpvStartOption] 文件头）。每次 open 都显式写一次目标值或
      // `none`，避免上一次的定位残留到下一集。
      unawaited(_primeNativeHandle());
      // **顺序不能反**：`stop` 会把之前设好的 `start` 清掉（实测：先设后停 →
      // 定位失效、直接落到 duration；先停后设 → 落点正确）。所以先停掉当前流，
      // 再写 option，最后才让 open 去 loadfile。
      if (startAt != null) {
        try {
          // 不加 `.timeout()`：那会留下一个未触发的定时器（widget 树销毁时
          // 变成 "A Timer is still pending"）。并发抢锁已由页面侧
          // `_reloadInFlight` 串行化解决，这里只需要顺序正确。
          await _player.stop();
        } catch (_) {
          // 停不下来也要继续：最坏结果是退回从头播，不该阻断加载。
        }
      }
      final nativeHandle = _startOption.isAvailable ? _nativeHandle : null;
      if (nativeHandle != null) _startOption.apply(nativeHandle, startAt);
      // 同一个定位意图也挂在 [Media] 上：真正生效的是上面那条 option，
      // 这一条是给测试假件模拟内核行为用的（当前内核上它不生效）。
      if (startAt != null) {
        // stop 完成后才订阅，避免收到旧媒体的广播；open 返回前也可能已报落点。
        localSubscriptions.add(
          _player.stream.position.listen((value) {
            if (_disposed || (isCurrent != null && !isCurrent())) return;
            if (value > Duration.zero &&
                (value - startAt).abs() <= seekSettleTolerance) {
              startLandingPosition ??= value;
            }
          }),
        );
      }
      if (mdk != null) openIssued = true;
      final nativeOpen = _player
          .open(
            Media(
              url,
              httpHeaders: Map<String, String>.unmodifiable(headers),
              start: startAt,
            ),
            play: play,
          )
          .whenComplete(() => _nativeOpenPending = false);
      if (isCurrent == null) {
        await nativeOpen;
      } else {
        await _awaitLiveOpen(nativeOpen, timeout, cancellation!);
      }
      nativeOpenCompleted = true;
      if (isCurrent != null && !isCurrent()) {
        return _failure(url, 'Playback superseded', stopwatch);
      }
      openIssued = true;

      final loadElapsed = cancellation == null
          ? await loadCompleter.future.timeout(
              timeout,
              onTimeout: () => throw TimeoutException(
                'load timeout after ${timeout.inSeconds}s',
              ),
            )
          : await _awaitLiveOpen(loadCompleter.future, timeout, cancellation);

      if (play &&
          awaitFirstFrame &&
          firstFrame == null &&
          (mdk == null || mdk.hasVideo)) {
        final deadline = stopwatch.elapsed + firstFrameTimeout;
        while (firstFrame == null &&
            stopwatch.elapsed < deadline &&
            (isCurrent == null || (!_disposed && isCurrent()))) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          if (mdk == null &&
              openIssued &&
              _player.state.position > Duration.zero) {
            firstFrame ??= stopwatch.elapsed;
          }
        }
      }

      final outcome = PlayerLoadOutcome(
        succeeded: true,
        url: url,
        duration: _player.state.duration,
        loadElapsed: loadElapsed,
        firstFrame: firstFrame,
        startLandingPosition: startLandingPosition,
      );
      if (!_disposed && (isCurrent == null || isCurrent())) {
        _lastOutcome = outcome;
        _loading = false;
        if (mediaSpecsGeneration == _mediaSpecsGeneration) {
          // Engines reset PlayerState on open. Read that current snapshot in
          // currentMediaSpecs: media-kit omits audioParams reset events and
          // queued stream callbacks may still contain the previous media.
          _mediaSpecsReady = true;
        }
        _retryCount = 0;
        _finishDiagnostics(
          succeeded: true,
          loadElapsed: loadElapsed,
          firstFrame: firstFrame,
        );
        notifyListeners();
      }
      return outcome;
    } on TimeoutException catch (error) {
      final outcome = _failure(
        url,
        loadError ?? error.message ?? 'timeout',
        stopwatch,
      );
      if (!_disposed && (isCurrent == null || isCurrent())) {
        _lastOutcome = outcome;
        _loading = false;
        _finishFailureDiagnostics(outcome);
        notifyListeners();
      }
      return outcome;
    } catch (error) {
      final outcome = _failure(url, loadError ?? '$error', stopwatch);
      if (!_disposed && (isCurrent == null || isCurrent())) {
        _lastOutcome = outcome;
        _loading = false;
        _finishFailureDiagnostics(outcome);
        notifyListeners();
      }
      return outcome;
    } finally {
      if (identical(_liveOpenCancellation, cancellation)) {
        _liveOpenCancellation = null;
      }
      for (final subscription in localSubscriptions) {
        await subscription.cancel();
      }
      if (nativeOpenCompleted) {
        await _deleteRetiredSubtitleFiles(retiredSubtitleFiles);
      }
    }
  }

  Future<T> _awaitLiveOpen<T>(
    Future<T> operation,
    Duration timeout,
    Completer<void> cancellation,
  ) async {
    final timeoutSignal = Completer<T>();
    final timer = Timer(
      timeout,
      () => timeoutSignal.completeError(TimeoutException('live open timeout')),
    );
    _nativeOpenTimer = timer;
    try {
      return await Future.any<T>([
        operation,
        timeoutSignal.future,
        cancellation.future.then<T>(
          (_) => throw StateError('Playback superseded'),
        ),
      ]);
    } finally {
      timer.cancel();
      if (identical(_nativeOpenTimer, timer)) _nativeOpenTimer = null;
    }
  }

  PlayerLoadOutcome _failure(String url, String message, Stopwatch stopwatch) {
    final kind = classifyPlayerError(message);
    return PlayerLoadOutcome(
      succeeded: false,
      url: url,
      failureKind: kind,
      errorMessage: message,
      loadElapsed: stopwatch.elapsed,
    );
  }

  void _captureObservedFormat(PlaybackDiagnosticsBuilder builder) {
    builder.observedFormat = null;
    try {
      final url = _currentUrl;
      if (url != null) {
        builder.observedFormat = observedMediaFormatFor?.call(url);
      }
    } catch (_) {
      // Diagnostics must never change playback success or failure.
    }
  }

  /// 成功时补齐阶段耗时并落定诊断快照（§23）。
  void _finishDiagnostics({
    required bool succeeded,
    required Duration loadElapsed,
    Duration? firstFrame,
  }) {
    final builder = _diagnosticsBuilder;
    if (builder == null) return;
    builder.addStage(PlaybackStage.load, loadElapsed);
    if (firstFrame != null) {
      builder.addStage(PlaybackStage.firstFrame, firstFrame);
    } else if (succeeded) {
      builder.addStage(PlaybackStage.firstFrame, loadElapsed, note: '首帧未单独观测到');
    }
    builder.addStage(PlaybackStage.playing, Duration.zero);
    builder.succeed();
    _captureObservedFormat(builder);
    _diagnostics = builder.build();
  }

  /// 失败时记录失败分类、引擎错误与用户提示，并落定诊断快照（§10.4、§23）。
  void _finishFailureDiagnostics(PlayerLoadOutcome outcome) {
    final builder = _diagnosticsBuilder;
    if (builder == null) return;
    builder.addStage(PlaybackStage.load, outcome.loadElapsed);
    builder.addStage(PlaybackStage.failed, outcome.loadElapsed);
    final kind = outcome.failureKind;
    builder.fail(
      kind: kind ?? PlayerFailureKind.loadFailed,
      message: outcome.errorMessage,
      hint: kind == null ? null : describePlayerFailure(kind),
    );
    _captureObservedFormat(builder);
    _diagnostics = builder.build();
  }

  /// 超时场景只重试一次（§10.4）——除非调用方用 [policy] 另给了上限。
  ///
  /// 诊断阶段跨重试累积到同一个快照，便于区分「首次失败」与「重试后失败/成功」。
  ///
  /// [policy] 为 null（默认）时**行为与引入策略前逐字节一致**：只有超时/网络失败
  /// 会原地重试，且至多一次。传入策略时：
  /// 1. 先按 [PlaybackOpenPolicy.preload] 发一次预取探测（见 [_prefetch]）；
  /// 2. 重试闸门改由 [PlaybackOpenPolicy.shouldRetryInPlace] 与
  ///    [PlaybackOpenPolicy.retryLimit] 决定，其余（同一 address、600ms 退避、
  ///    诊断累积、同一取消判据）一律不变。
  Future<PlayerLoadOutcome> openWithRetry(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = playerLoadTimeout,
    String? siteKey,
    String? flag,
    String? episodeName,
    bool Function()? isCurrent,
    Duration? startAt,
    bool play = true,
    PlaybackOpenPolicy? policy,
  }) async {
    if (policy != null) {
      await _prefetch(
        url,
        headers: headers,
        policy: policy,
        isCurrent: isCurrent,
      );
    }
    final builder = PlaybackDiagnosticsBuilder(
      engine: _diagnosticsEngine,
      siteKey: siteKey,
      flag: flag,
      episodeName: episodeName,
    );
    var outcome = await open(
      url,
      headers: headers,
      timeout: timeout,
      diagnosticsBuilder: builder,
      isCurrent: isCurrent,
      startAt: startAt,
      play: play,
    );
    if (_disposed || (isCurrent != null && !isCurrent()) || outcome.succeeded) {
      if (outcome.succeeded) _lastFailureClass = null;
      return outcome;
    }
    var kind = outcome.failureKind;
    _lastFailureClass = kind == null
        ? null
        : classifyPlaybackFailureClass(kind);
    final retryLimit = policy?.retryLimit ?? 1;
    while (_retryCount < retryLimit) {
      // 不传策略：历史判据（超时/网络，且上限 1 次）。
      final retryAllowed = policy == null
          ? kind == PlayerFailureKind.timeout ||
                kind == PlayerFailureKind.network
          : policy.shouldRetryInPlace(kind);
      if (!retryAllowed) break;
      _retryCount++;
      final retryStopwatch = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (_disposed || (isCurrent != null && !isCurrent())) break;
      builder.addStage(PlaybackStage.retry, retryStopwatch.elapsed);
      outcome = await open(
        url,
        headers: headers,
        timeout: timeout,
        diagnosticsBuilder: builder,
        isCurrent: isCurrent,
        startAt: startAt,
        play: play,
      );
      if (outcome.succeeded) {
        _lastFailureClass = null;
        break;
      }
      kind = outcome.failureKind;
      _lastFailureClass = kind == null
          ? null
          : classifyPlaybackFailureClass(kind);
    }
    return outcome;
  }

  /// 预取探测（迭代 2 Wave 1）：开播前对地址发一次「这个地址还能不能用」的请求。
  ///
  /// 三条纪律：
  /// - **不阻断开播**：探测失败只记进 [lastPrefetchError]，照常开播。地址可能只是
  ///   不允许 HEAD，或者站点把探测当爬虫——能不能播永远以播放器打开为准；
  /// - **不下载媒体数据**：内置实现只发一次 HEAD（见 [httpPlaybackPrefetchProbe]）；
  /// - **可测**：实现来自 [PlaybackOpenPolicy.prefetch] / [prefetchProbe]，
  ///   控制器里没有任何 `HttpClient`。
  Future<void> _prefetch(
    String url, {
    required Map<String, String> headers,
    required PlaybackOpenPolicy policy,
    bool Function()? isCurrent,
  }) async {
    if (!policy.preload) return;
    if (_disposed || (isCurrent != null && !isCurrent())) return;
    // 本地文件与 rtsp/rtmp 没有 HTTP 语义，探测它们没有意义。
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase() ?? '';
    if (scheme != 'http' && scheme != 'https') return;
    final probe = policy.prefetch ?? prefetchProbe ?? httpPlaybackPrefetchProbe;
    _lastPrefetchError = null;
    try {
      await probe(
        url,
        Map<String, String>.unmodifiable(headers),
      ).timeout(policy.prefetchTimeout);
    } catch (error) {
      // 只记不改判：预取是加速手段，不是开播的前置条件。
      _lastPrefetchError = '$error';
    }
  }

  /// 当前内核句柄（拿不到就返回 null，调用方跳过「打开时定位」）。
  ///
  /// **不能在 `open()` 里 await**：`PlatformPlayer.handle` 在句柄就绪前是一个
  /// 不会完成的 Future，测试替身与某些平台实现上更是永不返回——await 它会把
  /// 整个加载流程挂住（改用侧路预热 + 同步读缓存）。
  int? _nativeHandle;

  Future<void> _primeNativeHandle() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      final handle = await platform.handle;
      if (handle > 0) _nativeHandle = handle;
    } catch (_) {
      // 拿不到就算了：定位退化为「不设 start」，不影响正常播放。
    }
  }

  Future<void> play() => _player.play();

  Future<void> pause() => _player.pause();

  Future<void> playOrPause() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// 最近一次由我方发起的 seek 时刻；null 表示本次媒体还没 seek 过。
  ///
  /// 连播闸门要用它区分「自然播到片尾」与「seek 把人送到片尾」：mpv 在
  /// seek 到尚未缓冲的位置时会短暂走到文件末尾（`eof-reached`），那一帧的
  /// `time-pos` 直接等于 `duration`，与自然播完在数字上完全一样，只能靠
  /// 「刚刚发生过 seek」这条因果来分辨。
  DateTime? _lastSeekAt;

  DateTime? get lastSeekAt => _lastSeekAt;

  int _seekCount = 0;

  /// 累计 seek 次数：闸门用它判断「这次 completed 之前有没有发生过跳转」。
  ///
  /// 用计数而不是时刻：时刻要跟墙钟比，暂停、快进和测试虚拟时间都会让它失真。
  int get seekCount => _seekCount;

  /// 显式清除 seek 溯源（换媒体/恢复继续播放后用）。
  void clearLastSeek() {
    _lastSeekAt = null;
  }

  Future<void> seek(Duration target) {
    _lastSeekAt = DateTime.now();
    _seekCount += 1;
    onSeek?.call(target);
    return _player.seek(target);
  }

  /// Signed epsilon selects the adjacent GOP without an exact or ten-second seek.
  Future<bool> seekToKeyframe({required bool forward}) async {
    if (_disposed || _loading || _duration <= Duration.zero) return false;
    final platform = _player.platform;
    if (platform is! NativePlayer) return false;
    final generation = thumbnailGeneration;
    bool current() =>
        !_disposed && !_loading && thumbnailGeneration == generation;
    try {
      if (await platform.getProperty('seekable') != 'yes' || !current()) {
        return false;
      }
      final before = double.tryParse(await platform.getProperty('time-pos'));
      if (!current() || before == null || !before.isFinite) return false;
      if (!await runNativeNavigationCommand(platform, [
        'seek',
        forward ? '0.0001' : '-0.0001',
        'relative+keyframes',
      ])) {
        return false;
      }
      if (!current()) return false;
      final wait = Stopwatch()..start();
      while (current() && wait.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (!current()) return false;
        final seeking = await platform.getProperty('seeking');
        if (!current()) return false;
        final after = double.tryParse(await platform.getProperty('time-pos'));
        if (!current()) return false;
        if (seeking == 'yes' ||
            after == null ||
            !after.isFinite ||
            (forward ? after <= before : after >= before)) {
          continue;
        }
        onSeek?.call(
          Duration(
            microseconds: (after * Duration.microsecondsPerSecond).round(),
          ),
        );
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> seekBy(Duration delta) {
    final next = _position + delta;
    if (next < Duration.zero) return seek(Duration.zero);
    if (_duration > Duration.zero && next > _duration) {
      return seek(_duration);
    }
    return seek(next);
  }

  static double _safeVolume(double value) =>
      value.isFinite ? value.clamp(0.0, 100.0) : 100;

  Future<void> _writeVolume(double value) {
    final result = _volumeQueue.then((_) async {
      if (!_disposed) await _player.setVolume(value);
    });
    _volumeQueue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _restoreVolumeForOpen() async {
    await _writeVolume(_volume);
    Future<void> tail;
    do {
      tail = _volumeQueue;
      await tail;
    } while (!identical(tail, _volumeQueue));
  }

  Future<void> setVolume(double value) {
    if (_disposed || !value.isFinite) return Future.value();
    _volume = _safeVolume(value);
    if (_volume > 0) _volumeBeforeMute = _volume;
    _muted = _volume == 0;
    _volumeOverridden = true;
    onVolumeChanged?.call(_volume);
    notifyListeners();
    return _writeVolume(_volume);
  }

  Future<void> restoreVolumeState(
    ({double volume, double resumeVolume, bool muted}) snapshot,
  ) {
    if (_disposed) return Future.value();
    _volume = _safeVolume(snapshot.volume);
    _volumeBeforeMute = _safeVolume(snapshot.resumeVolume);
    if (_volumeBeforeMute <= 0) _volumeBeforeMute = 100;
    _muted = snapshot.muted || _volume == 0;
    _volumeOverridden = true;
    notifyListeners();
    return _writeVolume(_volume);
  }

  /// 静音切换：静音时记住原音量，取消静音时恢复，不使用硬编码 100。
  Future<void> toggleMute() {
    if (_disposed) return Future.value();
    return setVolume(_muted || _volume <= 0 ? _volumeBeforeMute : 0);
  }

  Future<void> setRate(double value) {
    if (_disposed) return Future<void>.value();
    _preferredRate = value.clamp(0.25, 4.0);
    return _applyRate();
  }

  Future<void> beginTemporaryRate(double value) {
    if (_disposed) return Future<void>.value();
    _temporaryRate = value.clamp(0.25, 4.0);
    return _applyRate();
  }

  Future<void> endTemporaryRate() {
    if (_disposed || _temporaryRate == null) return Future<void>.value();
    _temporaryRate = null;
    return restoreRate();
  }

  /// Reapply current intent after open; never restore an old rate snapshot.
  Future<void> restoreRate() => _applyRate(retry: true);

  Future<void> _applyRate({bool retry = false}) {
    final revision = ++_rateRevision;
    final operation = _rateWrites.then((_) async {
      for (var attempt = 0; attempt < (retry ? 2 : 1); attempt++) {
        if (_disposed || revision != _rateRevision) return;
        final desired = _desiredRate;
        try {
          await _player.setRate(desired);
          if (!_disposed && revision == _rateRevision) {
            _rate = desired;
            notifyListeners();
          }
          return;
        } catch (_) {
          if (_disposed || revision != _rateRevision) return;
          if (!retry || attempt == 1) rethrow;
        }
      }
    });
    // A rejected write must not poison later intent changes.
    _rateWrites = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> stop() async {
    if (_disposed) return;
    final retired = _invalidateSubtitleSession();
    await _waitForSubtitleWrites();
    await _player.stop();
    await _deleteRetiredSubtitleFiles(retired);
    if (!_disposed) notifyListeners();
  }

  Future<void> cancelPendingOpen() async {
    final cancellation = _liveOpenCancellation;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
    _nativeOpenTimer?.cancel();
    _nativeOpenTimer = null;
    cancelPendingRetries();
    if (_disposed) {
      await _player.stop();
      return;
    }
    final retired = _invalidateSubtitleSession();
    await _waitForSubtitleWrites();
    await _player.stop();
    await _deleteRetiredSubtitleFiles(retired);
    if (!_disposed) notifyListeners();
  }

  /// 取消挂起的重试定时器，避免页面销毁后继续操作引擎。
  void cancelPendingRetries() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  Future<void> _disposePlayerAndSubtitleFiles(Set<String> files) async {
    try {
      await _waitForSubtitleWrites();
      await _player.dispose();
    } finally {
      await _deleteRetiredSubtitleFiles(files);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final subtitleFiles = _invalidateSubtitleSession();
    if (_liveOpenCancellation case final cancellation?) {
      if (!cancellation.isCompleted) cancellation.complete();
    }
    _nativeOpenTimer?.cancel();
    _nativeOpenTimer = null;
    cancelPendingRetries();
    // 必须在 `_player.dispose()` 之前撤销：销毁之后 media-kit 会直接拒绝对
    // 该引擎的属性观察调用。
    unawaited(_unobserveSeeking());
    unawaited(_thumbnails.dispose());
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    final capture = _transitionCapture;
    if (capture == null) {
      unawaited(_disposePlayerAndSubtitleFiles(subtitleFiles));
    } else {
      // Keep the native handle alive until the screenshot isolate releases it.
      // Normal open/stop can proceed without waiting for the snapshot.
      unawaited(
        capture.then<void>(
          (_) => _disposePlayerAndSubtitleFiles(subtitleFiles),
          onError: (Object _, StackTrace _) =>
              _disposePlayerAndSubtitleFiles(subtitleFiles),
        ),
      );
    }
    super.dispose();
  }
}

/// 从 mpv `demuxer-cache-state` 的 JSON 串里取出 `raw-input-rate`。
///
/// **不做整体 JSON 解析、不引入 JSON 依赖**，理由是三条：
/// - 这串是 mpv 自己的 JSON 风格输出（键名带引号、数字不带空格、顺序随
///   版本变），字段会随 mpv 版本增减，整体解析会因无关字段把有用的那个
///   也一起废掉；
/// - 要的只有一个数，定向查找对 mpv 字段增删是免疫的；
/// - 单测要能直接用真实抓到的原串当输入，正则比"喂 JSON 库"更贴事实。
///
/// 键名必须完整匹配：`"raw-input-rate-foo"` 不算命中（正则要求键名右引号
/// 紧跟 `rate`）。值不是数字（`null`、`"abc"`）交给 [parseByteRate] 判空。
double? parseRawInputRateFromCacheState(String? cacheStateJson) {
  if (cacheStateJson == null) return null;
  final match = _rawInputRateField.firstMatch(cacheStateJson);
  if (match == null) return null;
  return parseByteRate(match.group(1));
}

/// `demuxer-cache-state` 里 `raw-input-rate` 字段的值。
///
/// 取到逗号/右花括号/空白为止：mpv 在该字段后面必然跟分隔符，这条边界
/// 同时挡住了把后续字段一起吞进去。
final RegExp _rawInputRateField = RegExp(r'"raw-input-rate"\s*:\s*([^,}\s]+)');

/// 双数据源的落定规则：首选优先，首选没值才看回退。
///
/// 单独一个纯函数是为了让"回退顺序"能在单测里断言（`getProperty` 需要
/// 真引擎，测不了）。[fallbackRaw] 为 null 表示**没有去读**回退属性。
double? resolveNetworkRate(double? primary, String? fallbackRaw) =>
    primary ?? parseByteRate(fallbackRaw);

/// 把 mpv 的 `raw-input-rate` 原始串解析成字节/秒；解析不出来就是 null。
///
/// 为什么单独一个纯函数：这个解析要在单测里覆盖 `nan` / `inf`
/// / 空串 / 负数 / 带小数的各种形态，而 `getProperty` 需要真引擎。
/// 抽出来之后剩下的唯一不知情点就是"引擎给的是不是这个串"。
///
/// 返回 null 的四种情形都**不是 0**：0 会被界面上读成"网速为零（卡了）"，
/// 与"没数据"完全不是一回事（见 `formatByteRate`）。
double? parseByteRate(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  final value = double.tryParse(text);
  if (value == null || !value.isFinite || value < 0) return null;
  return value;
}

/// 把字节/秒格式化成屏显用的短串：`12.8 MB/s` / `860 KB/s` / `—`。
///
/// 三条规则，每条都有理由：
/// - **null 显示 `—`**：取不到值时如实说"没有"，不写 0（见上）；
/// - **1000 进制**而不是 1024：这是**网络吞吐**，链路的 MB/s 是按 10^6 说的，
///   按 1024 算会让 8 Mbps 宽带显示成 `0.95 MB/s`，与运营商口径对不上；
/// - **KB/s 不带小数**：`860.3` 的精度是假的（mpv 自己就在抖），
///   而 MB/s 保留一位是因为那个量级下一位小数肉眼可见地有意义。
String formatByteRate(double? bytesPerSecond) {
  if (bytesPerSecond == null ||
      !bytesPerSecond.isFinite ||
      bytesPerSecond < 0) {
    return '—';
  }
  const kb = 1000.0;
  const mb = 1000.0 * 1000.0;
  if (bytesPerSecond >= mb) {
    return '${(bytesPerSecond / mb).toStringAsFixed(1)} MB/s';
  }
  if (bytesPerSecond >= kb) return '${(bytesPerSecond / kb).round()} KB/s';
  return '${bytesPerSecond.round()} B/s';
}

/// 这一拍要不要采网速。
///
/// 判据是「界面上有没有地方在显示这个数」：屏显右下角开着，或加载/缓冲提示
/// 正挂在画面中央（圈下那行网速）。网速屏显开关是用户的选择，不该成为
/// 加载提示有没有读数的前提——两条都要，任一条成立就采。
bool shouldSampleNetworkRate({
  required bool trafficEnabled,
  required bool isLoading,
  required bool isBuffering,
}) => trafficEnabled || isLoading || isBuffering;
