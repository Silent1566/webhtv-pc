/// MDK 引擎的窄接口。
///
/// 适配器（`MdkPlatformPlayer`）只依赖这一层，不直接依赖 FVP 的 FFI 细节：
/// 真实实现是 [FvpMdkEngine]（包 `package:fvp/mdk.dart`），测试用假件可以精确
/// 控制 prepare 结果、视频尺寸、媒体信息与事件时序。**这里不出现 media-kit 类型**
/// ——这一层只讲 MDK 自己的语言。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:fvp/mdk.dart' as fvp;

/// MDK 的播放状态（与 FVP `PlaybackState` 的三态对齐）。
enum MdkPlaybackState { stopped, playing, paused }

/// 媒体类型。外挂字幕走 [MdkEngine.setSubtitleMedia]。
enum MdkMediaType { video, audio, subtitle }

/// 一条流的基本信息（已从 FVP 的强类型结构拍平）。
class MdkStreamInfo {
  const MdkStreamInfo({
    required this.index,
    this.codec = '',
    this.width = 0,
    this.height = 0,
    this.rotation = 0,
    this.language = '',
    this.channels = 0,
    this.sampleRate = 0,
  });

  final int index;
  final String codec;
  final int width;
  final int height;

  /// 需要顺时针旋转的角度（0/90/180/270）。
  final int rotation;
  final String language;
  final int channels;
  final int sampleRate;
}

/// 媒体信息。
class MdkMediaInfo {
  const MdkMediaInfo({
    this.startTimeMs = 0,
    this.durationMs = 0,
    this.bitRate,
    this.format,
    this.video = const [],
    this.audio = const [],
    this.subtitle = const [],
  });

  /// Native callback timestamps include this origin; player.position does not.
  final int startTimeMs;
  final int durationMs;
  final int? bitRate;
  final String? format;
  final List<MdkStreamInfo> video;
  final List<MdkStreamInfo> audio;
  final List<MdkStreamInfo> subtitle;
}

/// 引擎上报的媒体状态位。
class MdkMediaStatus {
  const MdkMediaStatus({
    this.end = false,
    this.loaded = false,
    this.buffering = false,
    this.seeking = false,
  });

  final bool end;
  final bool loaded;
  final bool buffering;
  final bool seeking;
}

/// 播放状态变化。
class MdkStateChange {
  const MdkStateChange({required this.previous, required this.current});

  final MdkPlaybackState previous;
  final MdkPlaybackState current;
}

/// 媒体状态变化。
class MdkStatusChange {
  const MdkStatusChange({required this.previous, required this.current});

  final MdkMediaStatus previous;
  final MdkMediaStatus current;
}

/// 引擎事件（错误、缓冲进度等）。
class MdkEvent {
  const MdkEvent({
    required this.error,
    required this.category,
    required this.detail,
  });

  final int error;
  final String category;
  final String detail;
}

/// 适配器唯一依赖的引擎接口。
abstract interface class MdkEngine {
  /// 原生播放器句柄（诊断用）。
  int get nativeHandle;

  bool get isLive;

  MdkMediaInfo get mediaInfo;

  /// 当前播放位置（毫秒）。
  int get positionMs;

  /// 已缓冲时长（毫秒）。
  int get bufferedMs;

  MdkMediaStatus get mediaStatus;

  Stream<MdkStateChange> get onStateChanged;

  Stream<MdkStatusChange> get onMediaStatus;

  Stream<MdkEvent> get onEvent;

  /// 文本字幕回调（毫秒 + 文本行）。
  void onSubtitleText(
    void Function(int startMs, int endMs, List<String> texts)? callback,
  );

  void setMedia(String uri);

  /// 外挂字幕：MDK 把字幕文件也当作一路媒体附加进来。
  void setSubtitleMedia(String uri);

  void setProperty(String name, String value);

  void setVideoDecoders(List<String> decoders);

  void setAudioDecoders(List<String> decoders);

  void setPlaybackState(MdkPlaybackState value);

  Future<void> stopAndWait();

  void setVolume(double value);

  void setMute(bool value);

  void setPlaybackRate(double value);

  void setBufferRange({int min = -1, int max = -1, bool drop = false});

  void setActiveTracks(MdkMediaType type, List<int> ids);

  /// 从 [positionMs] 打开并解出首帧；返回实际落点，负数为失败。
  Future<int> prepare({
    required int positionMs,
    Future<bool> Function()? callback,
  });

  /// [precise] 为真时按帧精确落点（不带 keyFrame 吸附），续播/纠正落点用。
  Future<int> seek(int positionMs, {bool precise = true});

  /// 视频帧尺寸；纯音频或尚未就绪时不完成或返回 null。
  Future<Size?> get textureSize;

  Future<int> updateTexture();

  Future<void> releaseTexture();

  Future<Uint8List?> snapshot({int? width, int? height});

  Future<void> disposeAsync();
}

/// 引擎工厂。生产用 FVP，测试替换成假件。
abstract final class MdkEngineProvider {
  static MdkEngine Function() factory = FvpMdkEngine.create;
}

/// `package:fvp/mdk.dart` 上的真实实现。
///
/// **懒加载**：只有真正构造它才会触发 FFI 库加载，因此选择 MPV 的启动路径
/// 不会拉 libmdk。
class FvpMdkEngine implements MdkEngine {
  FvpMdkEngine._(this._player) {
    _forwardEvents(_player);
  }

  static MdkEngine create() {
    _installDiagnostics();
    return FvpMdkEngine._(fvp.Player());
  }

  /// MDK 最近的告警/错误行。
  ///
  /// 播放失败时只报「prepare -1」等于什么都没说：真正的原因（协议、解复用器、
  /// 分片 4xx、解码器缺失）都在 MDK 自己的日志里。这里留一个环形缓冲，失败时
  /// 由适配器拼进错误文本，用户与日志里都能看到**引擎的原话**。
  static final List<String> _recentLogs = <String>[];
  static bool _diagnosticsInstalled = false;

  static void _installDiagnostics() {
    if (_diagnosticsInstalled) return;
    _diagnosticsInstalled = true;
    try {
      // 让 ffmpeg 侧（avio/avformat）的告警也进 MDK 的日志回调。
      fvp.setGlobalOption('avio.log.level', 'warning');
      fvp.setGlobalOption('avformat.log.level', 'warning');
      fvp.setLogHandler((level, message) {
        if (level == fvp.LogLevel.off) return;
        _recentLogs.add(message.trim());
        if (_recentLogs.length > 40) _recentLogs.removeAt(0);
      });
    } catch (_) {
      // 诊断装不上不能影响播放；失败时错误文本就退回没有细节的版本。
    }
  }

  /// 最近若干条 MDK 日志（换行拼接）；没有则返回空串。
  static String recentDiagnostics() {
    if (_recentLogs.isEmpty) return '';
    return _recentLogs.take(6).join(' | ');
  }

  /// 清空缓冲：每次打开前调用，避免把上一片的错误算到这一片头上。
  static void clearDiagnostics() => _recentLogs.clear();

  fvp.Player _player;
  Future<int>? _preparing;
  Future<int>? _creatingTexture;
  Future<void>? _replacingPlayer;
  bool _disposed = false;
  final _properties = <String, String>{};
  final _decoders = <fvp.MediaType, List<String>>{};
  ({int min, int max, bool drop})? _bufferRange;
  void Function(int, int, List<String>)? _subtitleCallback;
  final _changes = StreamController<MdkStateChange>.broadcast(sync: true);
  final _statuses = StreamController<MdkStatusChange>.broadcast(sync: true);
  final _events = StreamController<MdkEvent>.broadcast(sync: true);

  @override
  int get nativeHandle => _player.nativeHandle;

  @override
  bool get isLive => _player.isLive;

  @override
  int get positionMs => _player.position;

  @override
  int get bufferedMs => _player.buffered();

  @override
  MdkMediaStatus get mediaStatus => _toStatus(_player.mediaStatus);

  @override
  MdkMediaInfo get mediaInfo {
    final info = _player.mediaInfo;
    return MdkMediaInfo(
      startTimeMs: info.startTime,
      durationMs: info.duration,
      bitRate: info.bitRate,
      format: info.format,
      video: [
        for (final stream in info.video ?? const <fvp.VideoStreamInfo>[])
          MdkStreamInfo(
            index: stream.index,
            codec: stream.codec.codec,
            width: stream.codec.width,
            height: stream.codec.height,
            rotation: stream.rotation,
            language: stream.metadata['language'] ?? '',
          ),
      ],
      audio: [
        for (final stream in info.audio ?? const <fvp.AudioStreamInfo>[])
          MdkStreamInfo(
            index: stream.index,
            codec: stream.codec.codec,
            language: stream.metadata['language'] ?? '',
            channels: stream.codec.channels,
            sampleRate: stream.codec.sampleRate,
          ),
      ],
      subtitle: [
        for (final stream in info.subtitle ?? const <fvp.SubtitleStreamInfo>[])
          MdkStreamInfo(
            index: stream.index,
            codec: stream.codec.codec,
            language: stream.metadata['language'] ?? '',
          ),
      ],
    );
  }

  MdkPlaybackState _mapState(fvp.PlaybackState state) {
    switch (state) {
      case fvp.PlaybackState.playing:
        return MdkPlaybackState.playing;
      case fvp.PlaybackState.paused:
        return MdkPlaybackState.paused;
      default:
        return MdkPlaybackState.stopped;
    }
  }

  fvp.MediaType _mapType(MdkMediaType type) => switch (type) {
    MdkMediaType.video => fvp.MediaType.video,
    MdkMediaType.audio => fvp.MediaType.audio,
    MdkMediaType.subtitle => fvp.MediaType.subtitle,
  };

  void _forwardEvents(fvp.Player player) {
    bool current() => !_disposed && identical(player, _player);
    player.onStateChanged.listen((event) {
      if (!current()) return;
      _changes.add(
        MdkStateChange(
          previous: _mapState(event.oldValue),
          current: _mapState(event.newValue),
        ),
      );
    });
    player.onMediaStatus.listen((event) {
      if (!current()) return;
      _statuses.add(
        MdkStatusChange(
          previous: _toStatus(event.oldValue),
          current: _toStatus(event.newValue),
        ),
      );
    });
    player.onEvent.listen((event) {
      if (!current()) return;
      _events.add(
        MdkEvent(
          error: event.error,
          category: event.category,
          detail: event.detail,
        ),
      );
    });
  }

  @override
  Stream<MdkStateChange> get onStateChanged => _changes.stream;

  @override
  Stream<MdkStatusChange> get onMediaStatus => _statuses.stream;

  MdkMediaStatus _toStatus(fvp.MediaStatus status) => MdkMediaStatus(
    end: status.test(fvp.MediaStatus.end),
    loaded: status.test(fvp.MediaStatus.loaded),
    buffering: status.test(fvp.MediaStatus.buffering),
    seeking: status.test(fvp.MediaStatus.seeking),
  );

  @override
  Stream<MdkEvent> get onEvent => _events.stream;

  @override
  void onSubtitleText(
    void Function(int startMs, int endMs, List<String> texts)? callback,
  ) {
    _subtitleCallback = callback;
    _player.onSubtitleText(
      callback == null
          ? null
          : (start, end, texts) =>
                callback((start * 1000).round(), (end * 1000).round(), texts),
    );
  }

  @override
  void setMedia(String uri) => _player.media = uri;

  @override
  void setSubtitleMedia(String uri) =>
      _player.setMedia(uri, fvp.MediaType.subtitle);

  @override
  void setProperty(String name, String value) {
    _properties[name] = value;
    _player.setProperty(name, value);
  }

  @override
  void setVideoDecoders(List<String> decoders) =>
      _setDecoders(fvp.MediaType.video, decoders);

  @override
  void setAudioDecoders(List<String> decoders) =>
      _setDecoders(fvp.MediaType.audio, decoders);

  void _setDecoders(fvp.MediaType type, List<String> decoders) {
    final saved = List<String>.of(decoders);
    _decoders[type] = saved;
    _player.setDecoders(type, saved);
  }

  @override
  void setPlaybackState(MdkPlaybackState value) {
    _player.state = switch (value) {
      MdkPlaybackState.playing => fvp.PlaybackState.playing,
      MdkPlaybackState.paused => fvp.PlaybackState.paused,
      MdkPlaybackState.stopped => fvp.PlaybackState.stopped,
    };
  }

  @override
  void setVolume(double value) => _player.volume = value;

  @override
  void setMute(bool value) => _player.mute = value;

  @override
  void setPlaybackRate(double value) => _player.playbackRate = value;

  @override
  void setBufferRange({int min = -1, int max = -1, bool drop = false}) {
    _bufferRange = (min: min, max: max, drop: drop);
    _player.setBufferRange(min: min, max: max, drop: drop);
  }

  @override
  void setActiveTracks(MdkMediaType type, List<int> ids) =>
      _player.setActiveTracks(_mapType(type), ids);

  @override
  Future<int> prepare({
    required int positionMs,
    Future<bool> Function()? callback,
  }) async {
    final operation = _player.prepare(
      position: positionMs,
      flags: const fvp.SeekFlag(fvp.SeekFlag.fromStart),
      callback: callback,
    );
    _preparing = operation;
    try {
      final result = await operation;
      return result < 0 ? result : _relativeTimestamp(result);
    } finally {
      if (identical(_preparing, operation)) _preparing = null;
    }
  }

  int _relativeTimestamp(int timestamp) =>
      (timestamp - _player.mediaInfo.startTime).clamp(0, 0x7fffffffffffffff);

  @override
  Future<int> seek(int positionMs, {bool precise = true}) async {
    final result = await _player.seek(
      position: positionMs,
      flags: precise
          ? const fvp.SeekFlag(fvp.SeekFlag.fromStart | fvp.SeekFlag.inCache)
          : const fvp.SeekFlag(fvp.SeekFlag.defaultFlags),
    );
    return result < 0 ? result : _relativeTimestamp(result);
  }

  @override
  Future<void> stopAndWait() async {
    final replacing = _replacingPlayer;
    if (replacing != null) await replacing;
    if (_disposed) return;
    _player.state = fvp.PlaybackState.stopped;
    final watch = Stopwatch()..start();
    while (!_player.waitFor(fvp.PlaybackState.stopped, timeout: 0)) {
      if (watch.elapsed >= const Duration(seconds: 5)) {
        throw StateError('MDK 停止上一媒体超时');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final preparing = _preparing;
    if (preparing != null) {
      // fvp has one prepare callback slot. Drain cancellation before reusing it.
      final remainingMs = (5000 - watch.elapsedMilliseconds).clamp(1, 5000);
      await preparing
          .then<void>((_) {}, onError: (Object error, StackTrace stack) {})
          .timeout(Duration(milliseconds: remainingMs));
    }
  }

  @override
  Future<Size?> get textureSize => _player.textureSize;

  @override
  Future<int> updateTexture() async {
    if (_disposed || _replacingPlayer != null) return -1;
    final creating = _creatingTexture;
    if (creating != null) return creating;
    final update = _player.updateTexture();
    _creatingTexture = update;
    try {
      return await update;
    } finally {
      _creatingTexture = null;
    }
  }

  @override
  Future<void> releaseTexture() async {
    final replacing = _replacingPlayer;
    if (replacing != null) return replacing;
    if (_disposed ||
        (_player.textureId.value == null && _creatingTexture == null)) {
      return;
    }
    final replace = _replaceRenderedPlayer();
    _replacingPlayer = replace;
    try {
      await replace;
    } finally {
      _replacingPlayer = null;
    }
  }

  Future<void> _replaceRenderedPlayer() async {
    await _drainTextureUpdate();
    if (_disposed) return;
    final previous = _player;
    // Releasing FVP's texture detaches native callbacks. Reuse the logical
    // engine, but give the next open a fresh native owner and video-size state.
    final next = fvp.Player()
      ..volume = previous.volume
      ..mute = previous.mute
      ..playbackRate = previous.playbackRate;
    _properties.forEach(next.setProperty);
    _decoders.forEach(next.setDecoders);
    if (_bufferRange case final range?) {
      next.setBufferRange(min: range.min, max: range.max, drop: range.drop);
    }
    _player = next;
    _forwardEvents(next);
    if (_subtitleCallback != null) onSubtitleText(_subtitleCallback);
    await previous.disposeAsync();
  }

  Future<void> _drainTextureUpdate() async {
    final creating = _creatingTexture;
    if (creating != null) {
      await creating.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    }
  }

  @override
  Future<Uint8List?> snapshot({int? width, int? height}) =>
      _player.snapshot(width: width, height: height);

  @override
  Future<void> disposeAsync() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await _replacingPlayer;
      await _drainTextureUpdate();
    } finally {
      await _player.disposeAsync();
      await Future.wait([_changes.close(), _statuses.close(), _events.close()]);
    }
  }
}
