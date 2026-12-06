/// media-kit `PlatformPlayer` 上的 MDK 实现。
///
/// **为什么走这个 seam**：项目已有的播放生命周期（打开/重试/续播/跳转/轨道/
/// 音量/倍速/销毁）全部写在 `PlayerController` 里，并且只认 media-kit 的
/// `Player`。把它换掉等于重写控制器；而 media-kit 本来就允许注入
/// `platformPlayer`，于是 MDK 只需实现这一层，控制器、页面与既有回归一行不改。
///
/// **懒加载**：构造适配器**不**加载 libmdk，只有真正 open/applyOptions 时才创建
/// 引擎。选择 MPV 的启动路径因此完全不受影响。
library;

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../core/edited_hls_timeline.dart';
import '../core/player_options.dart';
import '../core/seek_recovery.dart';
import 'mdk/mdk_engine.dart';
import 'texture_playback_backend.dart';

/// MDK 播放器适配器。
class MdkPlatformPlayer extends PlatformPlayer
    implements TexturePlaybackBackend {
  MdkPlatformPlayer({
    super.configuration = const PlayerConfiguration(),
    this.observeEditedHlsTimelineFor,
  });

  final EditedHlsTimelineLookup? Function(String url)?
  observeEditedHlsTimelineFor;
  EditedHlsTimelineLookup? _editedTimeline;
  EditedHlsTimeline? _activeEditedClock;
  int _timestampOriginMs = 0;
  int _initialNativeDurationMs = 0;
  ({int nativeMs, int editedMs})? _lastClockSample;

  MdkEngine? _engineOrNull;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  /// 打开代次：换片后旧 open 的迟到结果必须被丢弃。
  int _generation = 0;
  int _seekSequence = 0;
  int? _activeSeekSequence;
  bool _deferredEof = false;
  int? _openingGeneration;
  bool _disposed = false;
  bool _stoppedWithMedia = false;
  bool _mediaOpen = false;
  final _renderedVideoFrames = StreamController<void>.broadcast();
  Timer? _ticker;

  List<Media> _medias = const [];
  int _index = 0;

  @override
  final ValueNotifier<int?> textureId = ValueNotifier<int?>(null);

  @override
  final ValueNotifier<Size?> videoSize = ValueNotifier<Size?>(null);

  /// 字幕偏移（毫秒）。MDK 没有 mpv 的 `sub-delay`，这里只记录，供字幕层取用。
  int? subtitleOffsetMs;

  /// 音轨偏移（毫秒）。同上：只记录，不往引擎塞 mpv 专有属性。
  int? audioOffsetMs;

  /// 引擎是否已经创建过（诊断用；false 表示一次都没真正播放）。
  bool get hasEngine => _engineOrNull != null;

  bool get hasVideo => _engineOrNull?.mediaInfo.video.isNotEmpty ?? false;

  double? get networkBytesPerSecond {
    if (_disposed ||
        !_mediaOpen ||
        _openingGeneration != null ||
        state.completed) {
      return null;
    }
    final uri = Uri.tryParse(_medias[_index].uri);
    if (uri == null || uri.scheme.length <= 1 || uri.scheme == 'file') {
      return null;
    }
    try {
      final bitRate = _engineOrNull?.mediaInfo.bitRate;
      return bitRate == null || bitRate < 0 ? null : bitRate / 8;
    } catch (_) {
      return null;
    }
  }

  Stream<void> get onRenderedVideoFrame => _renderedVideoFrames.stream;

  MdkEngine _engine() {
    final existing = _engineOrNull;
    if (existing != null) return existing;
    final engine = MdkEngineProvider.factory();
    _engineOrNull = engine;
    _subscriptions
      ..add(engine.onStateChanged.listen(_onEngineState))
      ..add(engine.onMediaStatus.listen(_onEngineStatus))
      ..add(engine.onEvent.listen(_onEngineEvent));
    return engine;
  }

  // ------------------------------------------------------------ 引擎事件

  void _onEngineState(MdkStateChange change) {
    if (_disposed || _openingGeneration != null) return;
    if (change.current != MdkPlaybackState.paused) {
      _mediaOpen =
          change.current == MdkPlaybackState.playing &&
          !_stoppedWithMedia &&
          _medias.isNotEmpty;
    }
    final playing = change.current == MdkPlaybackState.playing;
    if (state.playing == playing) return;
    state = state.copyWith(playing: playing);
    playingController.add(playing);
  }

  void _onEngineStatus(MdkStatusChange change) {
    // FVP can deliver a previous media's event after a new prepare finishes.
    if (change.current.end && _engineOrNull?.mediaStatus.end != true) return;
    _applyMediaStatus(change.current);
  }

  void _applyMediaStatus(MdkMediaStatus status) {
    if (_disposed || _openingGeneration != null) return;
    // 播完之后不再采样：否则一次迟到的 status 会把 position 拉回引擎的当前值，
    // 让「已播完」的界面又跳一下。
    if (!state.completed) _syncProgress();
    if (status.end) {
      if (_activeSeekSequence != null) {
        _deferredEof = true;
      } else {
        _finishPlayback();
      }
    }
    if (status.buffering != state.buffering) {
      state = state.copyWith(buffering: status.buffering);
      bufferingController.add(status.buffering);
    }
  }

  void _finishPlayback({int? landingMs}) {
    if (_disposed || _openingGeneration != null || state.completed) return;
    _syncProgress();
    if (landingMs != null) {
      final observedMs = _playbackPositionMs(landingMs);
      final limit = state.duration.inMilliseconds;
      final position = Duration(
        milliseconds: observedMs.clamp(
          0,
          limit > 0 ? limit : 0x7fffffffffffffff,
        ),
      );
      state = state.copyWith(position: position);
      positionController.add(position);
    }
    _ticker?.cancel();
    _ticker = null;
    // The SDK stops naturally; issuing stop here can unload an active seek.
    state = state.copyWith(completed: true, playing: false);
    completedController.add(true);
    playingController.add(false);
  }

  void _onEngineEvent(MdkEvent event) {
    if (_disposed || _openingGeneration != null) return;
    final text = event.detail.isEmpty
        ? '${event.category} (${event.error})'
        : '${event.category}: ${event.detail}';
    if (event.category == 'render.video' &&
        event.detail == '1st_frame' &&
        event.error >= 0) {
      _renderedVideoFrames.add(null);
      return;
    }
    final isTelemetry =
        event.error > 0 &&
        (event.category == 'reader.buffering' ||
            (event.category.startsWith('thread.') && event.error == 1) ||
            (event.category == 'video' && event.detail == 'size'));
    if (event.error != 0 && !isTelemetry) errorController.add(text);
  }

  int _playbackPositionMs(int nativePositionMs) {
    final clock = _activeEditedClock;
    if (clock == null) return nativePositionMs;
    if (identical(clock, _editedTimeline?.call())) {
      final position = nativePositionMs < 0
          ? null
          : clock.positionForTimestamp(_timestampOriginMs + nativePositionMs);
      if (position != null) {
        _lastClockSample = (nativeMs: nativePositionMs, editedMs: position);
        return position;
      }
      final previous = _lastClockSample;
      // Brief gaps between verified segment samples must not move the playhead
      // into a different time domain. A sustained miss must not freeze it.
      if (previous != null &&
          (nativePositionMs - previous.nativeMs).abs() <= 1000) {
        return previous.editedMs;
      }
    }
    _activeEditedClock = null;
    _editedTimeline = null;
    _lastClockSample = null;
    final observedDuration = _engineOrNull?.mediaInfo.durationMs ?? 0;
    final duration = Duration(
      milliseconds: observedDuration > 0
          ? observedDuration
          : _initialNativeDurationMs,
    );
    if (state.duration != duration) {
      state = state.copyWith(duration: duration);
      durationController.add(duration);
    }
    return nativePositionMs;
  }

  /// 把引擎上报的位置/缓冲搬进 state 与对应流。
  void _syncProgress() {
    if (_disposed || _openingGeneration != null) return;
    final engine = _engineOrNull;
    if (engine == null) return;
    // 位置不得超过总长：MDK 到结尾会继续报超出 duration 的值（实测 2852074 vs
    // 2852040，界面显示成 47:42 / 47:32）。钳住之后界面与「真播完」判定同源。
    final nativePositionMs = engine.positionMs;
    var positionMs = _playbackPositionMs(nativePositionMs);
    final durationMs = state.duration.inMilliseconds;
    if (durationMs > 0 && positionMs > durationMs) positionMs = durationMs;
    if (positionMs < 0) positionMs = 0;
    final position = Duration(milliseconds: positionMs);
    if (position != state.position) {
      state = state.copyWith(position: position);
      positionController.add(position);
    }
    // media-kit exposes an absolute buffer endpoint; MDK exposes its length.
    final bufferedLengthMs = engine.bufferedMs.clamp(0, 0x7fffffffffffffff);
    final timeline = _activeEditedClock;
    var bufferMs = timeline == null
        ? positionMs + bufferedLengthMs
        : timeline.positionForTimestamp(
                _timestampOriginMs + nativePositionMs + bufferedLengthMs,
              ) ??
              positionMs;
    if (bufferMs < positionMs) bufferMs = positionMs;
    if (durationMs > 0 && bufferMs > durationMs) bufferMs = durationMs;
    final buffer = Duration(milliseconds: bufferMs);
    if (buffer != state.buffer) {
      state = state.copyWith(buffer: buffer);
      bufferController.add(buffer);
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 50), (_) {
      // Releasing fvp's texture can detach callbacks from the native player.
      final engine = _engineOrNull;
      if (engine != null) _applyMediaStatus(engine.mediaStatus);
    });
  }

  // ------------------------------------------------------------- 打开媒体

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (_disposed) throw StateError('MDK player disposed');
    final generation = ++_generation;
    final medias = playable is Playlist
        ? playable.medias
        : <Media>[playable as Media];
    final index = playable is Playlist ? playable.index : 0;
    await _openIndex(generation, medias, index, play: play);
  }

  Future<void> _openIndex(
    int generation,
    List<Media> medias,
    int index, {
    required bool play,
    Duration? startPosition,
  }) async {
    if (medias.isEmpty || index < 0 || index >= medias.length) {
      throw ArgumentError('Invalid MDK playlist index');
    }
    final media = medias[index];
    final engine = _engine();
    _openingGeneration = generation;
    _mediaOpen = false;
    _editedTimeline = null;
    _activeEditedClock = null;
    _lastClockSample = null;
    _activeSeekSequence = null;
    _deferredEof = false;
    _ticker?.cancel();
    _ticker = null;
    bool current() => !_disposed && generation == _generation;
    try {
      // SDK Player.h requires a stopped engine before setMedia/prepare.
      await engine.stopAndWait();
      if (!current()) return;
      await _releaseTexture();
      if (!current()) return;
      FvpMdkEngine.clearDiagnostics();
      engine.setProperty('avio.headers', _formatHeaders(media.httpHeaders));
      _applyNetworkProperties(engine);
      final timeline = observeEditedHlsTimelineFor?.call(media.uri);
      engine.setMedia(media.uri);
      final start = startPosition ?? media.start ?? Duration.zero;
      final targetMs = start.inMilliseconds;
      var prepared = await engine.prepare(positionMs: targetMs);
      if (!current()) return;
      var verifiedRetry = false;
      if (prepared == -8 && targetMs > 0) {
        final measured = timeline?.call();
        final timestamp = measured?.timestampForPosition(targetMs);
        final decodedTarget = timestamp == null
            ? null
            : timestamp - engine.mediaInfo.startTimeMs;
        // MDK can select the correct HLS segment but reject all its frames
        // when the requested playlist time is ahead of the packet clock.
        if (decodedTarget != null &&
            decodedTarget >= 0 &&
            targetMs - decodedTarget > seekSettleTolerance.inMilliseconds) {
          await engine.stopAndWait();
          if (!current()) return;
          engine.setMedia(media.uri);
          final retry = await engine.prepare(positionMs: decodedTarget);
          if (!current()) return;
          final actual = retry >= 0 && identical(measured, timeline?.call())
              ? measured?.positionForTimestamp(
                  engine.mediaInfo.startTimeMs + retry,
                )
              : null;
          if (actual != null &&
              (actual - targetMs).abs() <= seekSettleTolerance.inMilliseconds) {
            prepared = retry;
            verifiedRetry = true;
          }
        }
      }
      if (prepared < 0) {
        throw StateError('prepare 返回 $prepared');
      }
      final info = engine.mediaInfo;
      _timestampOriginMs = info.startTimeMs;
      _initialNativeDurationMs = info.durationMs;
      final clock = timeline?.call();
      final editedLanding = clock != null && (clock.wasEdited || verifiedRetry)
          ? clock.positionForTimestamp(_timestampOriginMs + prepared)
          : null;
      if (clock != null && editedLanding != null) {
        _editedTimeline = timeline;
        _activeEditedClock = clock;
        _lastClockSample = (nativeMs: prepared, editedMs: editedLanding);
      }
      final durationMs = _activeEditedClock?.durationMs ?? info.durationMs;
      final size = _videoSizeOf(info);
      final landing = (editedLanding ?? prepared).clamp(
        0,
        durationMs > 0 ? durationMs : 0x7fffffffffffffff,
      );
      _medias = medias;
      _index = index;
      _stoppedWithMedia = false;
      _mediaOpen = true;
      state = state.copyWith(
        playlist: Playlist(medias, index: index),
        duration: Duration(milliseconds: durationMs),
        position: Duration(milliseconds: landing),
        buffer: Duration.zero,
        width: size?.width.round(),
        height: size?.height.round(),
        tracks: _buildTracks(info),
        playing: false,
        completed: false,
        buffering: false,
      );
      _openingGeneration = null;
      durationController.add(state.duration);
      positionController.add(state.position);
      bufferController.add(Duration.zero);
      tracksController.add(state.tracks);
      completedController.add(false);
      playingController.add(false);
      _startTicker();
      unawaited(_attachTexture(generation));
      if (play) {
        engine.setPlaybackState(MdkPlaybackState.playing);
        state = state.copyWith(playing: true);
        playingController.add(true);
      }
    } catch (error, stack) {
      if (!current()) return;
      final detail = _engineDetail('$error');
      _failOpen(engine, media.uri, detail);
      Error.throwWithStackTrace(
        StateError('MDK 打开失败：${media.uri}（$detail）'),
        stack,
      );
    } finally {
      if (_openingGeneration == generation) _openingGeneration = null;
    }
  }

  /// 失败原因 + 引擎自己的告警行（若有）。
  static String _engineDetail(String reason) {
    final diagnostics = FvpMdkEngine.recentDiagnostics();
    return diagnostics.isEmpty ? reason : '$reason；引擎日志：$diagnostics';
  }

  void _failOpen(MdkEngine engine, String uri, String reason) {
    engine.setPlaybackState(MdkPlaybackState.stopped);
    state = state.copyWith(
      playing: false,
      completed: false,
      duration: Duration.zero,
      position: Duration.zero,
      buffer: Duration.zero,
    );
    if (!_disposed) errorController.add('MDK 打开失败：$uri（$reason）');
  }

  /// 网络播放必须的 ffmpeg 属性。
  ///
  /// **为什么不能省**：本地代理把 HLS 分片重写成无后缀的 `/p/<token>/i/<n>`。
  /// ffmpeg 默认开 `extension_picky`，会因扩展名与清单声明的类型不符而**拒绝取分片**——
  /// 表现极具误导性：清单读到了、分片一个不请求，最后只回一个 `prepare -1`。
  /// 本地 mpv 不受影响（mpv 自己放宽了同类判定），所以「同一集 MPV 能播、MDK 不能」
  /// 并不是内核能力差异，而是这条判定。
  ///
  /// 取值与官方 fvp 的网络预设一致（fvp `lib/src/video_player_mdk.dart`）。上游证据：
  /// ffmpeg `libavformat/hls.c` 的 `test_segment()` 在**解析清单阶段**就按扩展名
  /// 拦截（`extension_picky` 默认 1，`hls.c:955-970`，由 `parse_playlist` 调用）；
  /// mpv 则无条件写 `extension_picky=0`（`demux_lavf.c:1509`，注释直言「known FFmpeg
  /// bugs」），这正是同一 URL 两个内核表现不同的原因。fvp 同类症状见 issue #294。
  ///
  /// 不设全局 `timeout`：本机代理取一张 master 可能要 8 秒，通用超时会把「慢」
  /// 误判成「坏」；打开超时由 App 侧的加载超时负责。
  void _applyNetworkProperties(MdkEngine engine) {
    engine.setProperty('avformat.extension_picky', '0');
    engine.setProperty('avformat.allowed_segment_extensions', 'ALL');
    engine.setProperty('avformat.allowed_extensions', 'ALL');
    engine.setProperty('avio.reconnect', '1');
    engine.setProperty('avio.reconnect_delay_max', '7');
  }

  /// `Referer: …\r\nUser-Agent: …\r\n`；空表写空串，清掉上一片。
  String _formatHeaders(Map<String, String>? headers) {
    if (headers == null || headers.isEmpty) return '';
    final buffer = StringBuffer();
    headers.forEach((key, value) => buffer.write('$key: $value\r\n'));
    return buffer.toString();
  }

  Size? _videoSizeOf(MdkMediaInfo info) {
    if (info.video.isEmpty) return null;
    var best = info.video.first;
    for (final stream in info.video) {
      if (stream.width * stream.height > best.width * best.height) {
        best = stream;
      }
    }
    final rotated = best.rotation % 180 == 90;
    final width = rotated ? best.height : best.width;
    final height = rotated ? best.width : best.height;
    if (width <= 0 || height <= 0) return null;
    return Size(width.toDouble(), height.toDouble());
  }

  Tracks _buildTracks(MdkMediaInfo info) => Tracks(
    video: [
      VideoTrack.auto(),
      VideoTrack.no(),
      for (final stream in info.video)
        VideoTrack(
          '${stream.index}',
          stream.codec.isEmpty ? null : stream.codec,
          stream.language.isEmpty ? null : stream.language,
          codec: stream.codec.isEmpty ? null : stream.codec,
        ),
    ],
    audio: [
      AudioTrack.auto(),
      AudioTrack.no(),
      for (final stream in info.audio)
        AudioTrack(
          '${stream.index}',
          stream.codec.isEmpty ? null : stream.codec,
          stream.language.isEmpty ? null : stream.language,
          codec: stream.codec.isEmpty ? null : stream.codec,
        ),
    ],
    subtitle: [
      SubtitleTrack.auto(),
      SubtitleTrack.no(),
      for (final stream in info.subtitle)
        SubtitleTrack(
          '${stream.index}',
          stream.language.isEmpty ? null : stream.language,
          stream.language.isEmpty ? null : stream.language,
          codec: stream.codec.isEmpty ? null : stream.codec,
        ),
    ],
  );

  // --------------------------------------------------------------- 纹理

  Future<void> _attachTexture(int generation) async {
    final engine = _engineOrNull;
    if (engine == null) return;
    final hasVideo = engine.mediaInfo.video.isNotEmpty;
    Size? size;
    try {
      size = await engine.textureSize.timeout(
        hasVideo
            ? const Duration(seconds: 5)
            : const Duration(milliseconds: 400),
        onTimeout: () => null,
      );
    } catch (_) {
      return;
    }
    if (generation != _generation || _disposed || size == null) return;
    try {
      final id = await engine.updateTexture();
      if (generation != _generation || _disposed || id < 0) return;
      videoSize.value = size;
      textureId.value = id;
    } catch (_) {
      if (generation == _generation && !_disposed) {
        errorController.add('MDK 视频纹理创建失败');
      }
    }
  }

  Future<void> _releaseTexture() async {
    final engine = _engineOrNull;
    textureId.value = null;
    videoSize.value = null;
    await engine?.releaseTexture();
  }

  // ------------------------------------------------------------- 传输控制

  @override
  Future<void> play() async {
    if (_disposed) return;
    if (_stoppedWithMedia) {
      await _openIndex(
        ++_generation,
        _medias,
        _index,
        play: true,
        startPosition: Duration.zero,
      );
      return;
    }
    final engine = _engine();
    // 播完之后再点播放 = 重播本集。libmdk 自己会从 0 重放，但**必须显式**把
    // 状态清干净：否则界面还挂着 completed=true，下一次自然结束就不会再触发
    // 连播（completed 没有 false→true 的跳变）。
    if (state.completed) {
      state = state.copyWith(
        completed: false,
        position: Duration.zero,
        buffer: Duration.zero,
      );
      completedController.add(false);
      positionController.add(Duration.zero);
      _startTicker();
    }
    engine.setPlaybackState(MdkPlaybackState.playing);
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    _engine().setPlaybackState(MdkPlaybackState.paused);
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> stop() async {
    if (_disposed) return;
    _mediaOpen = false;
    _ticker?.cancel();
    _ticker = null;
    final generation = ++_generation;
    _openingGeneration = null;
    await _engineOrNull?.stopAndWait();
    if (_disposed || generation != _generation) return;
    await _releaseTexture();
    if (_disposed || generation != _generation) return;
    _stoppedWithMedia = _medias.isNotEmpty;
    state = state.copyWith(
      playing: false,
      completed: false,
      position: Duration.zero,
      buffer: Duration.zero,
    );
    positionController.add(Duration.zero);
    playingController.add(false);
  }

  @override
  Future<void> seek(Duration duration) async {
    if (_disposed) return;
    final engine = _engine();
    final generation = _generation;
    final sequence = ++_seekSequence;
    bool current() =>
        !_disposed && generation == _generation && sequence == _seekSequence;
    var target = duration.isNegative ? Duration.zero : duration;
    if (state.duration > Duration.zero && target >= state.duration) {
      // The duration is an exclusive endpoint, not a decodable frame timestamp.
      target = Duration(milliseconds: state.duration.inMilliseconds - 1);
    }
    if ((state.completed || _stoppedWithMedia) && _medias.isNotEmpty) {
      // Stop and EOF unload the decoder; retain the playlist while re-preparing.
      await _openIndex(
        ++_generation,
        _medias,
        _index,
        play: state.playing,
        startPosition: target,
      );
      return;
    }
    _activeSeekSequence = sequence;
    _deferredEof = false;
    int? acceptedLanding;
    try {
      final result = await engine.seek(target.inMilliseconds, precise: true);
      if (!current()) return;
      if (result < 0) {
        throw StateError(
          'MDK 跳转被拒绝：code=$result target=${target.inMilliseconds}ms',
        );
      }
      acceptedLanding = result;
      _lastClockSample = null;
      if (state.completed) {
        state = state.copyWith(completed: false);
        completedController.add(false);
      }
      // Never publish the requested target as if it were an observed frame.
      _syncProgress();
      if (_ticker == null) _startTicker();
    } catch (error) {
      if (!current()) return;
      errorController.add('MDK 跳转失败：$error');
      rethrow;
    } finally {
      if (_activeSeekSequence == sequence) {
        _activeSeekSequence = null;
        final ended = _deferredEof;
        _deferredEof = false;
        if (ended && current() && acceptedLanding != null) {
          _finishPlayback(landingMs: acceptedLanding);
        }
      }
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    final value = volume.clamp(0.0, 100.0).toDouble();
    final engine = _engine();
    engine.setVolume(value / 100);
    engine.setMute(value <= 0);
    state = state.copyWith(volume: value);
    volumeController.add(value);
  }

  @override
  Future<void> setRate(double rate) async {
    if (_disposed) return;
    final value = rate.clamp(0.25, 4.0).toDouble();
    _engine().setPlaybackRate(value);
    state = state.copyWith(rate: value);
    rateController.add(value);
  }

  @override
  Future<void> next() =>
      jump((_index + 1) % (_medias.isEmpty ? 1 : _medias.length));

  @override
  Future<void> previous() => jump(
    (_index - 1 + (_medias.isEmpty ? 1 : _medias.length)) %
        (_medias.isEmpty ? 1 : _medias.length),
  );

  @override
  Future<void> jump(int index) async {
    if (_disposed || _medias.isEmpty) return;
    if (index < 0 || index >= _medias.length) return;
    await _openIndex(++_generation, _medias, index, play: true);
  }

  // --------------------------------------------------------------- 轨道

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    if (_disposed) return;
    final engine = _engine();
    engine.setActiveTracks(
      MdkMediaType.audio,
      _trackIds(track.id, engine.mediaInfo.audio),
    );
    final nextTrack = state.track.copyWith(audio: track);
    state = state.copyWith(track: nextTrack);
    trackController.add(nextTrack);
  }

  @override
  Future<void> setVideoTrack(VideoTrack track) async {
    if (_disposed) return;
    final engine = _engine();
    engine.setActiveTracks(
      MdkMediaType.video,
      _trackIds(track.id, engine.mediaInfo.video),
    );
    final nextTrack = state.track.copyWith(video: track);
    state = state.copyWith(track: nextTrack);
    trackController.add(nextTrack);
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (_disposed) return;
    final engine = _engine();
    final id = track.id;
    if (id == 'no' || id == 'auto') {
      engine.setActiveTracks(
        MdkMediaType.subtitle,
        _trackIds(id, engine.mediaInfo.subtitle),
      );
    } else if (Uri.tryParse(id)?.hasScheme == true ||
        id.contains('/') ||
        id.contains('\\')) {
      // 外挂字幕：MDK 把它当附加媒体源。
      engine.setSubtitleMedia(id);
    } else {
      engine.setActiveTracks(
        MdkMediaType.subtitle,
        _trackIds(id, engine.mediaInfo.subtitle),
      );
    }
    final nextTrack = state.track.copyWith(subtitle: track);
    state = state.copyWith(track: nextTrack);
    trackController.add(nextTrack);
  }

  List<int> _trackIds(String id, List<MdkStreamInfo> streams) {
    if (id == 'no') return const <int>[];
    if (id == 'auto') return [for (final stream in streams) stream.index];
    final parsed = int.tryParse(id);
    return parsed == null ? const <int>[] : <int>[parsed];
  }

  // --------------------------------------------------------------- 配置

  @override
  Future<void> applyOptions(PlayerOptions options) async {
    if (_disposed) return;
    final engine = _engine();
    engine.setVideoDecoders(videoDecodersFor(options.hardwareDecoding));
    engine.setAudioDecoders(const ['FFmpeg', 'auto']);
    engine.setBufferRange(
      min: options.cache ? -1 : 0,
      max: options.cache ? -1 : 0,
    );
    subtitleOffsetMs = options.subtitleOffsetMs;
    audioOffsetMs = options.audioOffsetMs;
  }

  /// 硬解优先系统解码器，失败回退 FFmpeg；关硬解只留软件解码。
  static List<String> videoDecodersFor(bool hardwareDecoding) {
    if (!hardwareDecoding) return const ['FFmpeg', 'dav1d'];
    if (Platform.isWindows) {
      return const ['MFT:d3d=11', 'D3D11', 'DXVA', 'CUDA', 'FFmpeg', 'dav1d'];
    }
    if (Platform.isLinux) {
      return const [
        'hap',
        'VAAPI',
        'CUDA',
        'VDPAU',
        'vulkan',
        'FFmpeg',
        'dav1d',
      ];
    }
    return const ['VideoToolbox', 'FFmpeg'];
  }

  @override
  Future<void> setSubtitleOffset(int milliseconds) async {
    subtitleOffsetMs = milliseconds;
  }

  @override
  Future<void> setAudioOffset(int milliseconds) async {
    audioOffsetMs = milliseconds;
  }

  @override
  Future<Uint8List?> screenshot({
    String? format,
    bool includeLibassSubtitles = true,
  }) async {
    if (_disposed) return null;
    try {
      return await _engine().snapshot();
    } catch (_) {
      return null;
    }
  }

  // --------------------------------------------------------------- 释放

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _ticker?.cancel();
    _ticker = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    textureId.dispose();
    videoSize.dispose();
    final engine = _engineOrNull;
    _engineOrNull = null;
    if (engine != null) {
      try {
        await engine.disposeAsync();
      } catch (_) {
        // 关闭失败不影响上层生命周期。
      }
    }
    await _renderedVideoFrames.close();
    await super.dispose();
  }
}
