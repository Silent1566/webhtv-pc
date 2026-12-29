import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

import '../services/startup_trace.dart';

/// 解码回调在帧间到达时，立刻交给外壳，下一帧即可绘制。
/// 热缓存可能在 build 内同步返回；这种情况下仍在帧末交接。
void handOffHeroBackdrop(VoidCallback publish) {
  final binding = SchedulerBinding.instance;
  if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    binding.addPostFrameCallback((_) => publish());
  } else {
    publish();
  }
}

/// 只观测首页第一次本地横图，复用原有 FileImage 的缓存和解码。
/// 时长包含等待 UI isolate 调度的时间，不代表纯 I/O 或纯 CPU 耗时。
class HomeHeroFrameTrace {
  HomeHeroFrameTrace({
    int Function() nowMs = StartupTrace.nowMilliseconds,
    this._stageMs = StartupTrace.stageMilliseconds,
  }) : _nowMs = nowMs,
       _started = nowMs();

  final int Function() _nowMs;
  final int? Function(String) _stageMs;
  final int _started;
  int? _opened;
  int? _buffer;
  int? _decoded;
  int? _handedOff;
  bool _primed = false;
  bool _verified = false;

  ImageProvider<FileImage> provider(FileImage file) =>
      _TimedFileImage(file, this);

  void decoded() => _decoded ??= _nowMs();
  void handedOff() => _handedOff ??= _nowMs();

  /// 各时长共用首图帧回调时刻，不代表 GPU 实际呈现。
  /// `totalMs` 仍从创建本次首图追踪开始计算。
  String report() {
    final opened = _opened;
    final buffer = _buffer;
    final decoded = _decoded;
    final handedOff = _handedOff;
    final now = _nowMs();
    final entry = _stageMs('entry');
    final interactive = _stageMs('interactive');
    return [
      'event=home_first_image',
      'primed=$_primed',
      'cache=${opened == null ? 'shared' : _verified ? 'verified' : 'cold'}',
      if (opened != null && buffer != null)
        '${_verified ? 'bufferMs' : 'readMs'}=${buffer - opened}',
      if (buffer != null && decoded != null) 'decodeMs=${decoded - buffer}',
      if (decoded != null) 'toPresentedMs=${now - decoded}',
      if (decoded != null && handedOff != null)
        'handoffMs=${handedOff - decoded}',
      if (handedOff != null) 'shellToFrameMs=${now - handedOff}',
      'totalMs=${now - _started}',
      if (entry != null && entry <= now) 'entryToFrameMs=${now - entry}',
      if (interactive != null && interactive <= now)
        'interactiveToFrameMs=${now - interactive}',
    ].join(' ');
  }
}

/// 只为匹配当前在追首位的已校验原图提前 resolve。交接前持有同一条流，
/// 不提前发布内容；换图、失败或离开时仍走原显示逻辑。
class PrimedHeroFrame {
  PrimedHeroFrame(this.file, this.trace, {Uint8List? verifiedBytes}) {
    trace._primed = true;
    stream = _TimedFileImage(file, trace, verifiedBytes)
        .resolve(ImageConfiguration.empty);
    _listener = ImageStreamListener((frame, _) {
      frame.dispose();
      trace.decoded();
    }, onError: (_, _) {});
    stream.addListener(_listener);
  }

  final FileImage file;
  final HomeHeroFrameTrace trace;
  late final ImageStream stream;
  late final ImageStreamListener _listener;

  void dispose() => stream.removeListener(_listener);
}

class _TimedFileImage extends ImageProvider<FileImage> {
  const _TimedFileImage(this.file, this.trace, [this.verifiedBytes]);
  final Uint8List? verifiedBytes;
  final ImageProvider<FileImage> file;
  final HomeHeroFrameTrace trace;

  @override
  Future<FileImage> obtainKey(ImageConfiguration configuration) =>
      file.obtainKey(configuration);

  @override
  ImageStreamCompleter loadImage(FileImage key, ImageDecoderCallback decode) {
    trace._opened = trace._nowMs();
    final bytes = verifiedBytes;
    if (bytes != null) {
      // ImageCache 仍用相同的 FileImage 键；命中 pending/热缓存时不会进入这里。
      trace._verified = true;
      return MultiFrameImageStreamCompleter(
        codec: _decodeVerified(bytes, trace, decode),
        scale: key.scale,
      );
    }
    return file.loadImage(key, (buffer, {getTargetSize}) {
      trace._buffer = trace._nowMs();
      return decode(buffer, getTargetSize: getTargetSize);
    });
  }

  static Future<ui.Codec> _decodeVerified(
    Uint8List bytes, HomeHeroFrameTrace trace, ImageDecoderCallback decode,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    trace._buffer = trace._nowMs();
    return decode(buffer);
  }
}
