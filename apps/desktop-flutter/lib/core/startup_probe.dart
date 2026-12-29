import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:isolate';

/// 同一进程的单调时基；不能用独立 Stopwatch 的 elapsed 值相减。
int startupNowUs() => Timeline.now;

/// 只允许固定任务名，避免把站点内容或路径带入启动统计。
enum StartupTask {
  homeProject,
  siteItems,
  notify,
  pythonPublish,
  pythonStart,
  configRead,
  configWrite,
  configRules,
  configPublish,
  heroBatch,
  historyRead,
  historyIndex,
  historyGroup,
  httpDecode,
  httpParse,
  sidecarParse,
  siteHealth,
  homeLocal,
  homeRank,
  homeDisplay,
  logFlush,
  historyCaptionMeasure,
  historyMetadata,
  historySeasonCards,
  historyPosterScan,
  homeRankCandidates,
  homeRankProfile,
  homeRankSelect,
}

/// 用同一单调时钟记录主端派发、worker 实际开始/结束及主端接收。
/// 仅数字，不携带解释器路径、环境内容或版本。
class StartupWorkerTiming {
  const StartupWorkerTiming({
    required this.dispatchedUs,
    required this.startedUs,
    required this.finishedUs,
    required this.receivedUs,
  });
  final int dispatchedUs;
  final int startedUs;
  final int finishedUs;
  final int receivedUs;
}

/// 异步跨度包含调度与子任务，不属于同步阻塞时间。
enum StartupWait { siteHome, httpResponse, sidecarResponse }

/// 仅在启动期间的站点首页调用链内注入；不要求数据层依赖 Flutter。
abstract interface class StartupProbe {
  T measure<T>(StartupTask task, T Function() action);
  Future<T> waitFor<T>(StartupWait stage, Future<T> Function() action);
}

T startupSync<T>(StartupTask task, T Function() action) {
  final probe = Zone.current[StartupProbe] as StartupProbe?;
  return probe == null ? action() : probe.measure(task, action);
}

Future<T> startupWait<T>(StartupWait stage, Future<T> Function() action) {
  final probe = Zone.current[StartupProbe] as StartupProbe?;
  return probe == null ? action() : probe.waitFor(stage, action);
}

/// 旁路线程只传单调时间戳。主线程积压时最多排队 100 个整数。
/// 生产采样不请求帧，退场时发停止信号，工作端也有独立的上限。
Stream<int> startupHeartbeats() async* {
  final inbox = ReceivePort();
  SendPort? stop;
  try {
    await Isolate.spawn(_sendBeats, inbox.sendPort, onExit: inbox.sendPort);
    await for (final message in inbox) {
      if (message == null) break;
      if (message is SendPort) stop = message;
      if (message is int) yield message;
    }
  } on Object {
    // 诊断通道无法启动，不影响原有事件循环统计。
  } finally {
    stop?.send(null);
    inbox.close();
  }
}

void _sendBeats(SendPort target) {
  final stop = ReceivePort();
  target.send(stop.sendPort);
  final timer = Timer.periodic(const Duration(milliseconds: 200), (timer) {
    target.send(startupNowUs());
    if (timer.tick >= 100) {
      timer.cancel();
      stop.close();
    }
  });
  stop.listen((_) {
    timer.cancel();
    stop.close();
  });
}
