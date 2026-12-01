/// 测试用 MDK 引擎假件。
///
/// [MdkEngine] 是适配器唯一依赖的窄接口，因此这个假件可以完全替代真实
/// libmdk：用例精确控制 prepare 结果、视频尺寸、媒体信息与事件时序，并
/// 记录适配器发出的每一次调用（顺序敏感的契约靠 `calls` 断言）。
///
/// 只服务测试；生产代码不引用它。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:webhtv_pc/services/mdk/mdk_engine.dart';

class FakeMdkEngine implements MdkEngine {
  FakeMdkEngine({
    this.hasVideo = true,
    this.videoSize = const Size(1280, 720),
    this.textureId = 7,
  });

  /// 媒体是否带视频流；false 时 [mediaInfo] 的 video 列表应为空。
  bool hasVideo;

  /// [textureSize] 的返回值。
  Size? videoSize;

  /// [updateTexture] 返回的纹理 id。
  int textureId;

  /// 调用流水（按发生顺序），例如 `setProperty:avio.headers=...`。
  final List<String> calls = [];

  final Map<String, String> properties = {};
  final List<int> preparePositions = [];
  final List<int> seekPositions = [];
  final Map<MdkMediaType, List<int>> activeTracks = {};
  final List<({String uri, MdkMediaType type})> externalMedia = [];
  final List<({int min, int max, bool drop})> bufferRanges = [];

  String? mediaUri;
  List<String>? videoDecoders;
  List<String>? audioDecoders;
  double volume = 1;
  bool mute = false;
  double rate = 1;
  MdkPlaybackState playbackState = MdkPlaybackState.stopped;
  MdkMediaInfo info = const MdkMediaInfo();
  int prepareResult = 0;
  int Function(int positionMs)? prepareReply;
  bool holdPrepare = false;
  final List<Completer<int>> pendingPrepares = [];
  bool textureSizeHangs = false;
  int updateTextureCalls = 0;
  int releaseTextureCalls = 0;
  int snapshotCalls = 0;
  bool disposed = false;
  void Function(int startMs, int endMs, List<String> texts)? subtitleCallback;

  final StreamController<MdkStateChange> _stateCb =
      StreamController<MdkStateChange>.broadcast();
  final StreamController<MdkStatusChange> _statusCb =
      StreamController<MdkStatusChange>.broadcast();
  final StreamController<MdkEvent> _eventCb =
      StreamController<MdkEvent>.broadcast();

  MdkMediaStatus _status = const MdkMediaStatus();

  @override
  int get nativeHandle => 42;

  @override
  bool get isLive => false;

  @override
  MdkMediaInfo get mediaInfo => info;

  /// 引擎上报的播放位置（毫秒），用例直接赋值。
  int positionValue = 0;

  /// 引擎上报的已缓冲时长（毫秒）。
  int bufferedValue = 0;

  @override
  int get positionMs => positionValue;

  @override
  int get bufferedMs => bufferedValue;

  @override
  MdkMediaStatus get mediaStatus => _status;

  @override
  Stream<MdkStateChange> get onStateChanged => _stateCb.stream;

  @override
  Stream<MdkStatusChange> get onMediaStatus => _statusCb.stream;

  @override
  Stream<MdkEvent> get onEvent => _eventCb.stream;

  @override
  void onSubtitleText(
    void Function(int startMs, int endMs, List<String> texts)? callback,
  ) {
    subtitleCallback = callback;
  }

  void emitState(MdkPlaybackState value) {
    final previous = playbackState;
    playbackState = value;
    if (_stateCb.isClosed) return;
    _stateCb.add(MdkStateChange(previous: previous, current: value));
  }

  void emitStatus(MdkMediaStatus value, {bool notify = true}) {
    final previous = _status;
    _status = value;
    if (!notify || _statusCb.isClosed) return;
    _statusCb.add(MdkStatusChange(previous: previous, current: value));
  }

  void emitEvent(int error, String category, String detail) {
    if (_eventCb.isClosed) return;
    _eventCb.add(MdkEvent(error: error, category: category, detail: detail));
  }

  void emitSubtitle(int startMs, int endMs, List<String> texts) {
    subtitleCallback?.call(startMs, endMs, texts);
  }

  @override
  void setMedia(String uri) {
    _status = const MdkMediaStatus();
    mediaUri = uri;
    calls.add('setMedia:$uri');
  }

  @override
  void setSubtitleMedia(String uri) {
    externalMedia.add((uri: uri, type: MdkMediaType.subtitle));
    calls.add('setSubtitleMedia:$uri');
  }

  @override
  void setProperty(String name, String value) {
    properties[name] = value;
    calls.add('setProperty:$name=$value');
  }

  @override
  void setVideoDecoders(List<String> decoders) {
    videoDecoders = List<String>.of(decoders);
    calls.add('setVideoDecoders:${decoders.join(",")}');
  }

  @override
  void setAudioDecoders(List<String> decoders) {
    audioDecoders = List<String>.of(decoders);
  }

  @override
  void setPlaybackState(MdkPlaybackState value) {
    playbackState = value;
    calls.add('setPlaybackState:${value.name}');
  }

  @override
  void setVolume(double value) {
    volume = value;
  }

  @override
  void setMute(bool value) {
    mute = value;
  }

  @override
  void setPlaybackRate(double value) {
    rate = value;
  }

  @override
  void setBufferRange({int min = -1, int max = -1, bool drop = false}) {
    bufferRanges.add((min: min, max: max, drop: drop));
  }

  @override
  void setActiveTracks(MdkMediaType type, List<int> ids) {
    activeTracks[type] = List<int>.of(ids);
    calls.add('setActiveTracks:${type.name}=${ids.join(",")}');
  }

  @override
  Future<int> prepare({
    required int positionMs,
    Future<bool> Function()? callback,
  }) {
    preparePositions.add(positionMs);
    calls.add('prepare:$positionMs');
    if (holdPrepare) {
      final completer = Completer<int>();
      pendingPrepares.add(completer);
      return completer.future;
    }
    return Future<int>.value(prepareReply?.call(positionMs) ?? prepareResult);
  }

  @override
  Future<void> stopAndWait() async {
    setPlaybackState(MdkPlaybackState.stopped);
  }

  @override
  Future<int> seek(int positionMs, {bool precise = true}) {
    if (precise) calls.add('preciseSeek:$positionMs');
    seekPositions.add(positionMs);
    return Future<int>.value(positionMs);
  }

  @override
  Future<Size?> get textureSize {
    if (textureSizeHangs) return Completer<Size?>().future;
    return Future<Size?>.value(hasVideo ? videoSize : null);
  }

  @override
  Future<int> updateTexture() {
    updateTextureCalls++;
    calls.add('updateTexture');
    return Future<int>.value(textureId);
  }

  @override
  Future<void> releaseTexture() {
    releaseTextureCalls++;
    return Future<void>.value();
  }

  @override
  Future<Uint8List?> snapshot({int? width, int? height}) {
    snapshotCalls++;
    return Future<Uint8List?>.value(Uint8List.fromList(<int>[1, 2, 3]));
  }

  @override
  Future<void> disposeAsync() async {
    disposed = true;
    await _stateCb.close();
    await _statusCb.close();
    await _eventCb.close();
  }
}
