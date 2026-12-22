/// 直播源加载服务（设计文档 §13.1、§13.3）。
///
/// 职责边界：
/// - 按 [LiveSource] 拉取直播清单（HTTP/本地文件），解码后交给
///   [parseLivePlaylist] 解析；不涉及 UI，也不改变播放策略；
/// - 失败统一归一化为 [AppError]，由调用方决定是否阻塞（单源失败不得阻塞其他源）；
/// - 复用 [decodeConfigText] 的编码探测（UTF-8 → GBK 兜底），与配置导入一致；
/// - 简单内存缓存：同一 URL 在 TTL 内复用，避免频繁拉取（§14.1 缓存风格）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/app_error.dart';
import '../core/http_api.dart';
import '../core/live_playlist.dart';
import '../core/live_timeshift.dart';
import '../core/protocol.dart';
import '../core/request_cancellation.dart';
import '../core/text_codec.dart';

/// 一次直播清单加载结果。
class LiveLoadResult {
  const LiveLoadResult({
    required this.playlist,
    required this.source,
    required this.latency,
    this.fromCache = false,
  });

  final LivePlaylist playlist;
  final LiveSource source;
  final Duration latency;

  /// 是否命中内存缓存。
  final bool fromCache;
}

/// 直播源加载服务。
class LiveService {
  LiveService({
    HttpClient? httpClient,
    this.maxBytes = 8 * 1024 * 1024,
    this.timeout = const Duration(seconds: 15),
    this.cacheTtl = const Duration(minutes: 5),
    this.userAgent = 'WebHTV-PC/0.1 (Windows)',
  }) : _client = httpClient ?? HttpClient() {
    _client.autoUncompress = true;
    _client.connectionTimeout = timeout;
  }

  /// 单份清单大小上限（§7.4.1 同量级 8 MiB）。
  final int maxBytes;
  final Duration timeout;
  final Duration cacheTtl;
  final String userAgent;
  final HttpClient _client;

  final Map<String, _CacheEntry> _cache = {};

  void close() => _client.close(force: true);

  /// 清空内存缓存（配置切换或手动刷新时调用）。
  void invalidate([String? url]) {
    if (url == null) {
      _cache.clear();
    } else {
      _cache.remove(url);
    }
  }

  /// 加载并解析一个直播源。
  ///
  /// [useCache] 为 false 时跳过缓存（手动刷新）。
  Future<LiveLoadResult> load(LiveSource source, {bool useCache = true}) async {
    final url = source.url?.trim() ?? '';
    if (url.isEmpty) {
      throw AppError(
        AppErrorKind.liveUnsupported,
        '直播源「${source.name}」未配置 url',
        detail: 'name=${source.name} type=${source.type}',
      );
    }

    if (useCache) {
      final cached = _cache[url];
      if (cached != null && !cached.isExpired(cacheTtl)) {
        return LiveLoadResult(
          playlist: cached.playlist,
          source: source,
          latency: Duration.zero,
          fromCache: true,
        );
      }
    }

    final stopwatch = Stopwatch()..start();
    final text = await _readText(url, source);
    final playlist = parseLivePlaylist(
      source.name,
      text,
      declaredType: source.type,
    );
    _cache[url] = _CacheEntry(playlist: playlist, storedAt: DateTime.now());
    return LiveLoadResult(
      playlist: playlist,
      source: source,
      latency: stopwatch.elapsed,
    );
  }

  /// 仅请求声明的时移解析接口，不走站点/嗅探解析，也不操作当前播放器。
  /// 复用直播宿主的 HttpClient、解码、大小限制；重定向逐跳校验并隔离凭据。
  Future<LiveTimeshiftResult> resolveTimeshift({
    required String url,
    required LiveSource source,
    required String channelUrl,
    HeaderMap? channelHeaders,
    List<HeaderRule> globalHeaders = const [],
    RequestCancellation? cancellation,
  }) async {
    final signal = cancellation ?? RequestCancellation();
    try {
      return await signal
          .bind(
            _fetchTimeshift(
              url: url,
              source: source,
              channelHeaders: channelHeaders,
              globalHeaders: globalHeaders,
              signal: signal,
            ),
          )
          .timeout(timeout);
    } on TimeoutException catch (error) {
      final failure = AppError(
        AppErrorKind.liveHttp,
        '时移请求超时，已保持当前播放',
        cause: error,
        retryable: true,
      );
      signal.cancel(failure);
      throw failure;
    }
  }

  static const _credentialHeaders = {
    'authorization',
    'cookie',
    'proxy-authorization',
  };

  static Uri _timeshiftUri(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.port <= 0 ||
        uri.port > 65535) {
      throw AppError(AppErrorKind.liveInvalid, '时移解析接口不是有效 HTTP(S) 地址');
    }
    return uri;
  }

  static bool _sameOrigin(Uri a, Uri b) =>
      a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      a.port == b.port;

  Future<LiveTimeshiftResult> _fetchTimeshift({
    required String url,
    required LiveSource source,
    required HeaderMap? channelHeaders,
    required List<HeaderRule> globalHeaders,
    required RequestCancellation signal,
  }) async {
    var uri = _timeshiftUri(url);
    var allowCredentials = true;
    for (var redirects = 0; redirects <= 5; redirects++) {
      signal.throwIfCancelled();
      final headers = HeaderMap.merge([
        HeaderMap({
          'Accept': '*/*',
          'User-Agent': source.userAgent ?? userAgent,
          if (source.referer != null) 'Referer': source.referer,
        }),
        globalHeadersFor(globalHeaders, uri.host),
        // 频道媒体的 Authorization/Digest/Cookie 属于媒体资源，不能套到 resolver。
        HeaderMap({
          for (final entry
              in channelHeaders?.entries ?? <MapEntry<String, String>>[])
            if (!_credentialHeaders.contains(entry.key.toLowerCase()) &&
                entry.key.toLowerCase() != 'host')
              entry.key: entry.value,
        }),
      ]);
      final request = await _client.getUrl(uri);
      request.followRedirects = false;
      unawaited(signal.whenCancelled.then((_) => request.abort(signal.reason)));
      signal.throwIfCancelled();
      for (final entry in headers.entries) {
        if (!allowCredentials &&
            _credentialHeaders.contains(entry.key.toLowerCase())) {
          continue;
        }
        request.headers.set(entry.key, entry.value);
      }
      final response = await signal.bind(request.close());
      final status = response.statusCode;
      if ({301, 302, 303, 307, 308}.contains(status)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await signal.bind(response.drain<void>());
        if (location == null || redirects == 5) {
          throw AppError(AppErrorKind.liveHttp, '时移接口重定向无效或过多');
        }
        final next = _timeshiftUri(uri.resolve(location).toString());
        allowCredentials = allowCredentials && _sameOrigin(uri, next);
        uri = next;
        continue;
      }
      if (status < 200 || status >= 300) {
        await signal.bind(response.drain<void>());
        throw AppError(
          AppErrorKind.liveHttp,
          '时移接口返回 HTTP $status',
          statusCode: status,
          retryable: status >= 500,
        );
      }
      if (response.headers.contentLength > maxBytes) {
        request.abort();
        throw AppError(AppErrorKind.liveDecode, '时移响应超过大小上限');
      }
      final bytes = await signal.bind(_readBounded(response, uri));
      signal.throwIfCancelled();
      final text = _decode(
        bytes,
        charsetFromContentType(
          response.headers.value(HttpHeaders.contentTypeHeader),
        ),
      );
      return _directTimeshiftResult(
        text,
        source,
        channelHeaders,
        globalHeaders,
      );
    }
    throw AppError(AppErrorKind.liveHttp, '时移接口重定向过多');
  }

  LiveTimeshiftResult _directTimeshiftResult(
    String text,
    LiveSource source,
    HeaderMap? channelHeaders,
    List<HeaderRule> globalHeaders,
  ) {
    Object? value;
    try {
      value = jsonDecode(text);
    } on FormatException {
      throw AppError(AppErrorKind.liveDecode, '时移接口未返回有效 JSON Result');
    }
    if (value is! Map ||
        !value.containsKey('url') ||
        asNonEmptyString(value['playUrl']) != null) {
      throw AppError(AppErrorKind.liveInvalid, '时移接口必须返回单个 direct Result');
    }
    final result = HttpApiResponseParser.parse(text, siteKey: source.name);
    if (result.msg?.isNotEmpty == true ||
        (result.parse ?? 0) != 0 ||
        (result.jx ?? 0) != 0 ||
        result.qualities.length != 1) {
      throw AppError(AppErrorKind.liveInvalid, '时移结果为空、多线路或仍需解析');
    }
    final media = Uri.tryParse(result.playUrl ?? '');
    if (media == null ||
        media.host.isEmpty ||
        media.userInfo.isNotEmpty ||
        !{
          'http',
          'https',
          'rtsp',
          'rtmp',
          'udp',
          'rtp',
        }.contains(media.scheme.toLowerCase()) ||
        (media.hasPort && (media.port <= 0 || media.port > 65535))) {
      throw AppError(AppErrorKind.liveInvalid, '时移结果不是受支持的网络媒体地址');
    }
    final headers = HeaderMap.merge([
      HeaderMap({
        for (final entry
            in channelHeaders?.entries ?? <MapEntry<String, String>>[])
          if (!_credentialHeaders.contains(entry.key.toLowerCase()) &&
              entry.key.toLowerCase() != 'host')
            entry.key: entry.value,
      }),
      globalHeadersFor(globalHeaders, media.host),
      result.header,
    ]);
    return LiveTimeshiftResult(
      url: media.toString(),
      headers: headers.asRequestHeaders,
      format: result.format,
    );
  }

  Future<String> _readText(String url, LiveSource source) async {
    // Windows 盘符路径（`C:\...` / `C:/...`）不是 URI，必须先于 URI 解析判定，
    // 否则 `Uri.parse` 会把盘符当成 scheme（§7.4.1 本地文件分支同理）。
    if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(url)) {
      return _readFile(url);
    }
    if (url.toLowerCase().startsWith('file://')) {
      final fileUri = Uri.tryParse(url);
      if (fileUri == null) {
        throw AppError(
          AppErrorKind.liveInvalid,
          '直播源地址非法',
          detail: redactUrl(url),
        );
      }
      return _readFile(fileUri.toFilePath());
    }

    final uri = Uri.tryParse(url);
    if (uri == null) {
      throw AppError(
        AppErrorKind.liveInvalid,
        '直播源地址非法',
        detail: redactUrl(url),
      );
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https') {
      return _fetchUrl(uri, source);
    }
    if (scheme.isEmpty) {
      // 裸路径（相对/绝对）视为本地文件（与配置导入的 file 分支同语义）。
      return _readFile(url);
    }
    throw AppError(
      AppErrorKind.liveUnsupported,
      '直播源地址协议不受支持：$scheme',
      detail: redactUrl(url),
    );
  }

  Future<String> _readFile(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw AppError(AppErrorKind.liveInvalid, '直播清单文件不存在', detail: path);
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxBytes) {
      throw AppError(
        AppErrorKind.liveDecode,
        '直播清单超过大小上限（${maxBytes ~/ (1024 * 1024)} MiB）',
        detail: '${bytes.length} bytes',
      );
    }
    return _decode(bytes, null);
  }

  Future<String> _fetchUrl(Uri uri, LiveSource source) async {
    final request = await _client.getUrl(uri).timeout(timeout);
    request.headers.set(HttpHeaders.acceptHeader, '*/*');
    request.headers.set(
      HttpHeaders.userAgentHeader,
      source.userAgent ?? userAgent,
    );
    if (source.referer != null && source.referer!.isNotEmpty) {
      request.headers.set(HttpHeaders.refererHeader, source.referer!);
    }

    final response = await request.close().timeout(timeout);
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      await response.drain<void>();
      throw AppError(
        AppErrorKind.liveHttp,
        '直播清单下载返回 HTTP $status',
        detail: redactUrl(uri.toString()),
        statusCode: status,
        retryable: status >= 500,
      );
    }

    final declaredLength = response.headers.contentLength;
    if (declaredLength > maxBytes) {
      await response.drain<void>();
      throw AppError(
        AppErrorKind.liveDecode,
        '直播清单声明长度超过上限',
        detail: 'Content-Length=$declaredLength',
      );
    }

    final bytes = await _readBounded(response, uri);
    final charset = charsetFromContentType(
      response.headers.value(HttpHeaders.contentTypeHeader),
    );
    return _decode(bytes, charset);
  }

  Future<List<int>> _readBounded(HttpClientResponse response, Uri uri) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw AppError(
          AppErrorKind.liveDecode,
          '直播清单超过大小上限（${maxBytes ~/ (1024 * 1024)} MiB）',
          detail: redactUrl(uri.toString()),
        );
      }
    }
    return builder.takeBytes();
  }

  String _decode(List<int> bytes, String? charset) {
    try {
      return decodeConfigText(bytes, declaredCharset: charset);
    } on AppError catch (error) {
      // 编码失败归一到直播错误分类，保留原始 detail。
      throw AppError(
        AppErrorKind.liveDecode,
        error.message,
        detail: error.detail,
        cause: error,
      );
    }
  }
}

class _CacheEntry {
  _CacheEntry({required this.playlist, required this.storedAt});

  final LivePlaylist playlist;
  final DateTime storedAt;

  bool isExpired(Duration ttl) => DateTime.now().difference(storedAt) > ttl;
}
