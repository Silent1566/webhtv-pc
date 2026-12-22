/// 显式 JSON 直播时移；所有时间均为 Unix 毫秒或毫秒时长。
class LiveTimeshiftSpec {
  const LiveTimeshiftSpec({
    required this.url,
    required this.startMs,
    required this.windowMs,
  });

  final String url;
  final int startMs;
  final int windowMs;
  static final _time = RegExp(r'{time}|%7btime%7d', caseSensitive: false);

  static LiveTimeshiftSpec? fromJson(Object? value) {
    if (value is! Map || value['url'] is! String) return null;
    int? milliseconds(Object? value) {
      if (value is! num || !value.isFinite || value != value.roundToDouble()) {
        return null;
      }
      if (value <= 0 || value >= 9223372036854775808.0) return null;
      return value.toInt();
    }

    final start = milliseconds(value['start']);
    final window = milliseconds(value['window']);
    if (start == null || window == null) return null;
    return LiveTimeshiftSpec(
      url: value['url'] as String,
      startMs: start,
      windowMs: window,
    );
  }

  bool isValidAt(int nowMs) {
    if (startMs <= 0 ||
        startMs >= nowMs ||
        windowMs <= 0 ||
        !_time.hasMatch(url) ||
        RegExp(r'[\s\\]').hasMatch(url)) {
      return false;
    }
    final uri = Uri.tryParse(urlFor(0));
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !(uri.isScheme('http') || uri.isScheme('https'))) {
      return false;
    }
    return uri.port > 0 && uri.port <= 65535;
  }

  String urlFor(int epochMs) => url.replaceAll(_time, epochMs.toString());

  LiveTimeshiftWindow windowAt(int nowMs) => LiveTimeshiftWindow(
    startMs: startMs > nowMs - windowMs ? startMs : nowMs - windowMs,
    endMs: nowMs,
  );

  Map<String, Object?> toJson() => {
    'url': url,
    'start': startMs,
    'window': windowMs,
  };
}

/// 一次窗口快照。拖动保存绝对 epoch，而不是会随窗口前移的相对位置。
class LiveTimeshiftWindow {
  const LiveTimeshiftWindow({required this.startMs, required this.endMs});
  final int startMs;
  final int endMs;
  int get durationMs => (endMs - startMs).clamp(0, 9223372036854775807);
  int positionFor(int epochMs) => (epochMs - startMs).clamp(0, durationMs);
  int seekEpoch(int? positionMs) =>
      positionMs == null || positionMs >= durationMs
      ? 0
      : startMs + positionMs.clamp(0, durationMs);
  int clampEpoch(int epochMs) =>
      epochMs == 0 || epochMs >= endMs ? 0 : epochMs.clamp(startMs, endMs);
}

/// resolver 返回的唯一 direct Result；不含可递归替换来源的 timeshift 字段。
class LiveTimeshiftResult {
  LiveTimeshiftResult({
    required this.url,
    Map<String, String> headers = const {},
    this.format,
  }) : headers = Map.unmodifiable(headers);
  final String url;
  final Map<String, String> headers;
  final String? format;
}

/// Android Result.format 的常见 MIME/容器提示；未知值保持引擎自动探测。
String? liveTimeshiftDemuxerFor(String? format) =>
    switch (format?.trim().toLowerCase()) {
      'm3u8' ||
      'hls' ||
      'application/x-mpegurl' ||
      'application/vnd.apple.mpegurl' => 'hls',
      'mpd' || 'dash' || 'application/dash+xml' => 'dash',
      'ts' || 'mpegts' || 'video/mp2t' => 'mpegts',
      'flv' || 'video/x-flv' => 'flv',
      'mkv' || 'matroska' || 'video/x-matroska' => 'matroska',
      'mp4' || 'mov' || 'video/mp4' => 'mov',
      _ => null,
    };
