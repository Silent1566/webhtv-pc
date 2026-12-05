import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../core/webdav_sync.dart';

/// 远端抓取结果（携带强 ETag 与存在性）。
class WebDavFetchedDocument {
  const WebDavFetchedDocument({
    required this.document,
    required this.etag,
    required this.exists,
  });

  final WebDavSyncDocument document;
  final String? etag;
  final bool exists;
}

/// WebDAV 传输层脱敏诊断异常（绝不包含 URL、凭据、请求头或响应体原文）。
class WebDavTransportException extends WebDavSyncException {
  const WebDavTransportException(
    super.code, {
    required this.method,
    required this.stage,
    this.statusCode,
    this.osErrorCode,
  });

  /// 当前失败对应的受控 HTTP/WebDAV 方法：'' / 'GET' / 'PUT' / 'MOVE' / 'DELETE'。
  final String method;

  /// 当前失败所处的受控阶段：'connect' / 'request' / 'response' / 'decode' / 'verify'。
  final String stage;

  /// HTTP 响应状态码（若有）。
  final int? statusCode;

  /// 脱敏后的底层 OS 错误码（若有）。
  final int? osErrorCode;

  @override
  String toString() {
    final parts = <String>[code];
    if (method.isNotEmpty) {
      parts.add('method=$method');
    }
    parts.add('stage=$stage');
    if (statusCode != null) {
      parts.add('statusCode=$statusCode');
    }
    if (osErrorCode != null) {
      parts.add('osErrorCode=$osErrorCode');
    }
    return 'WebDavTransportException(${parts.join(', ')})';
  }
}

/// 远端 WebDAV 抽象接口，便于单测注入内存桩或真实 HTTP 传输。
abstract interface class WebDavRemote {
  Future<WebDavFetchedDocument> get();

  /// 条件写入远端文档；若因远端并发修改（412/409）被拒绝返回 `false`。
  Future<bool> put(WebDavSyncDocument document, WebDavFetchedDocument fetched);
}

class _OperationScope {
  _OperationScope({required this.activeMethod, required this.activeStage});

  final Set<HttpClientRequest> requests = <HttpClientRequest>{};
  final Completer<void> abortSignal = Completer<void>();
  bool aborted = false;
  String activeMethod;
  String activeStage;
  WebDavTransportException? primaryError;

  void abort() {
    if (aborted) {
      return;
    }
    aborted = true;
    abortSignal.complete();
    for (final request in List<HttpClientRequest>.of(requests)) {
      request.abort(const SocketException('WebDAV request aborted'));
    }
  }
}

/// 安全的 WebDAV 条件同步传输层：
/// - 默认强制 HTTPS；仅在调用方显式传入 `allowInsecureHttp: true` 时放行明文 HTTP（测试 override 仍严格限制 loopback 且不可绕过生产策略）
/// - 拒绝 URL 内嵌凭据、query 参数、fragment 与路径穿越
/// - 禁用 HTTP 重定向与跨 origin 请求，防止凭据转发到第三方主机
/// - 严格校验单一强 ETag / 受限裸修订标识
/// - 更新强制强 ETag `If-Match`；首次创建走 `If-None-Match: *` 临时文件 + 正文校验 + `MOVE Overwrite: F`
/// - 限制 4 MiB 流式收发上限、总请求 deadline 与可主动取消 abort
class HttpWebDavTransport implements WebDavRemote {
  HttpWebDavTransport({
    required String endpointUrl,
    required String username,
    required String password,
    HttpClient? httpClient,
    bool allowLoopbackHttpForTest = false,
    Uri? overrideEndpointForTest,
    bool allowInsecureHttp = false,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _httpClient = httpClient ?? _defaultClient(),
       _ownsClient = httpClient == null {
    final normalized = normalizeEndpoint(
      endpointUrl,
      allowInsecureHttp: allowInsecureHttp,
    );
    if (username.contains(':') ||
        _containsHeaderControl(username) ||
        _containsHeaderControl(password)) {
      throw const WebDavTransportException(
        'INVALID_WEBDAV_CREDENTIALS',
        method: '',
        stage: 'verify',
      );
    }
    if (overrideEndpointForTest != null) {
      final original = Uri.parse(endpointUrl.trim());
      if (!allowLoopbackHttpForTest ||
          !_isLoopback(original.host) ||
          overrideEndpointForTest.scheme != 'http' ||
          !_isLoopback(overrideEndpointForTest.host) ||
          overrideEndpointForTest.userInfo.isNotEmpty ||
          overrideEndpointForTest.hasQuery ||
          overrideEndpointForTest.hasFragment ||
          overrideEndpointForTest.pathSegments.any(
            (s) => s == '..' || s == '.',
          ) ||
          overrideEndpointForTest.origin !=
              original.replace(scheme: 'http').origin) {
        throw const WebDavTransportException(
          'INVALID_TEST_ENDPOINT_OVERRIDE',
          method: '',
          stage: 'verify',
        );
      }
      endpoint = overrideEndpointForTest;
    } else {
      endpoint = normalized;
    }
    _authorization = username.isEmpty && password.isEmpty
        ? null
        : 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
  }

  static const String defaultFileName = 'webhtv-pc-sync-v1.json';
  static const int _maxBytes = webDavMaxDocumentBytes;
  static final Random _random = Random.secure();

  final Duration requestTimeout;
  late final Uri endpoint;
  final HttpClient _httpClient;
  final bool _ownsClient;
  late final String? _authorization;
  final Set<_OperationScope> _activeScopes = <_OperationScope>{};
  bool _cancelled = false;
  bool _closed = false;
  bool _ownedClientClosed = false;

  static HttpClient _defaultClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..idleTimeout = const Duration(seconds: 20)
    ..autoUncompress = true;

  static bool _containsHeaderControl(String value) =>
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);

  static bool _isLoopback(String host) =>
      host == 'localhost' ||
      (InternetAddress.tryParse(host)?.isLoopback ?? false);

  /// 校验并规范化 WebDAV 地址；默认仅允许 HTTPS，仅当 [allowInsecureHttp] 为 true 时允许明文 HTTP。
  /// 始终拒绝 URL 内嵌凭据、query、fragment 与路径穿越。
  static Uri normalizeEndpoint(String raw, {bool allowInsecureHttp = false}) {
    final parsed = Uri.tryParse(raw.trim());
    if (parsed == null ||
        parsed.host.isEmpty ||
        parsed.hasPort && (parsed.port < 1 || parsed.port > 65535)) {
      throw const WebDavTransportException(
        'INVALID_WEBDAV_URL',
        method: '',
        stage: 'verify',
      );
    }
    if (parsed.userInfo.isNotEmpty) {
      throw const WebDavTransportException(
        'URL_CREDENTIALS_NOT_ALLOWED',
        method: '',
        stage: 'verify',
      );
    }
    if (parsed.hasQuery) {
      throw const WebDavTransportException(
        'URL_QUERY_NOT_ALLOWED',
        method: '',
        stage: 'verify',
      );
    }
    if (parsed.hasFragment) {
      throw const WebDavTransportException(
        'URL_FRAGMENT_NOT_ALLOWED',
        method: '',
        stage: 'verify',
      );
    }
    final scheme = parsed.scheme.toLowerCase();
    if (scheme != 'https' && !(allowInsecureHttp && scheme == 'http')) {
      if (scheme == 'http' || !allowInsecureHttp) {
        throw const WebDavTransportException(
          'HTTPS_WEBDAV_URL_REQUIRED',
          method: '',
          stage: 'verify',
        );
      }
      throw const WebDavTransportException(
        'INVALID_WEBDAV_URL',
        method: '',
        stage: 'verify',
      );
    }
    if (parsed.pathSegments.any((s) => s == '..' || s == '.')) {
      throw const WebDavTransportException(
        'INVALID_WEBDAV_URL',
        method: '',
        stage: 'verify',
      );
    }
    final path = parsed.path;
    if (path.isEmpty || path.endsWith('/')) {
      final base = path.isEmpty ? '/' : path;
      return parsed.replace(path: '$base$defaultFileName');
    }
    return parsed;
  }

  /// 校验单一强 ETag（quoted opaque-tag）或受限裸修订标识；拒绝弱 ETag、通配符、列表与控制字符。
  static bool isUsableEtag(String? raw) {
    if (raw == null || raw.isEmpty || raw.trim() != raw) {
      return false;
    }
    if (raw.startsWith('W/') || raw.startsWith('w/') || raw == '*') {
      return false;
    }
    if (raw.startsWith('"') || raw.endsWith('"')) {
      if (raw.length < 2 || !raw.startsWith('"') || !raw.endsWith('"')) {
        return false;
      }
      for (final unit in raw.substring(1, raw.length - 1).codeUnits) {
        if (unit == 0x22 || unit == 0x7f || unit < 0x21 || unit > 0xff) {
          return false;
        }
      }
      return true;
    }
    return RegExp(r'^[A-Za-z0-9._~-]{1,200}$').hasMatch(raw);
  }

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    for (final scope in List<_OperationScope>.of(_activeScopes)) {
      scope.abort();
    }
    _closeOwnedClient();
  }

  void _closeOwnedClient() {
    if (_ownsClient && !_ownedClientClosed) {
      _ownedClientClosed = true;
      _httpClient.close(force: true);
    }
  }

  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    cancel();
    _closeOwnedClient();
  }

  void _checkActive(
    _OperationScope? scope, {
    required String method,
    required String stage,
  }) {
    if (_cancelled || _closed) {
      throw WebDavTransportException(
        'SYNC_CANCELLED',
        method: scope?.activeMethod ?? method,
        stage: scope?.activeStage ?? stage,
      );
    }
    if (scope != null && scope.aborted) {
      throw WebDavTransportException(
        'WEBDAV_TIMEOUT',
        method: scope.activeMethod,
        stage: scope.activeStage,
      );
    }
  }

  Future<T> _withDeadline<T>(
    Future<T> Function(_OperationScope scope) action, {
    required String initialMethod,
    String initialStage = 'verify',
  }) async {
    _checkActive(null, method: initialMethod, stage: initialStage);
    final scope = _OperationScope(
      activeMethod: initialMethod,
      activeStage: initialStage,
    );
    _activeScopes.add(scope);
    var expired = false;
    final timer = Timer(requestTimeout, () {
      expired = true;
      scope.abort();
    });
    try {
      return await action(scope).timeout(
        requestTimeout,
        onTimeout: () {
          expired = true;
          scope.abort();
          throw scope.primaryError ??
              WebDavTransportException(
                'WEBDAV_TIMEOUT',
                method: scope.activeMethod,
                stage: scope.activeStage,
              );
        },
      );
    } catch (error) {
      if (scope.primaryError != null) {
        throw scope.primaryError!;
      }
      if (_cancelled || _closed) {
        throw WebDavTransportException(
          'SYNC_CANCELLED',
          method: scope.activeMethod,
          stage: scope.activeStage,
        );
      }
      if (expired) {
        throw WebDavTransportException(
          'WEBDAV_TIMEOUT',
          method: scope.activeMethod,
          stage: scope.activeStage,
        );
      }
      rethrow;
    } finally {
      timer.cancel();
      scope.abort();
      _activeScopes.remove(scope);
    }
  }

  @override
  Future<WebDavFetchedDocument> get() => _withDeadline(initialMethod: 'GET', (
    scope,
  ) async {
    final response = await _send(scope: scope, method: 'GET', uri: endpoint);
    if (response.statusCode == 404) {
      return WebDavFetchedDocument(
        document: WebDavSyncDocument.empty(),
        etag: null,
        exists: false,
      );
    }
    if (response.statusCode != 200) {
      throw WebDavTransportException(
        'HTTP_${response.statusCode}',
        method: 'GET',
        stage: 'response',
        statusCode: response.statusCode,
      );
    }
    if (!isUsableEtag(response.etag)) {
      throw WebDavTransportException(
        'SERVER_NO_STRONG_ETAG',
        method: 'GET',
        stage: 'verify',
        statusCode: response.statusCode,
      );
    }
    if (_isHtmlContentType(response.contentType)) {
      throw WebDavTransportException(
        'WEBDAV_INVALID_RESPONSE',
        method: 'GET',
        stage: 'verify',
        statusCode: response.statusCode,
      );
    }
    try {
      return WebDavFetchedDocument(
        document: WebDavSyncDocument.decode(response.body),
        etag: response.etag,
        exists: true,
      );
    } on FormatException {
      throw WebDavTransportException(
        'WEBDAV_INVALID_RESPONSE',
        method: 'GET',
        stage: 'decode',
        statusCode: response.statusCode,
      );
    }
  });

  @override
  Future<bool> put(
    WebDavSyncDocument document,
    WebDavFetchedDocument fetched,
  ) => _withDeadline(initialMethod: 'PUT', (scope) async {
    final encoded = document.encode();
    final bytes = utf8.encode(encoded);
    if (bytes.length > _maxBytes) {
      throw const WebDavTransportException(
        'WEBDAV_DOC_TOO_LARGE',
        method: 'PUT',
        stage: 'request',
      );
    }
    if (fetched.exists) {
      final etag = fetched.etag;
      if (!isUsableEtag(etag)) {
        throw const WebDavTransportException(
          'SERVER_NO_STRONG_ETAG',
          method: 'PUT',
          stage: 'verify',
        );
      }
      final response = await _send(
        scope: scope,
        method: 'PUT',
        uri: endpoint,
        headers: <String, String>{
          'If-Match': etag!,
          'Content-Type': 'application/json; charset=utf-8',
        },
        body: bytes,
      );
      if (response.statusCode == 412 || response.statusCode == 409) {
        return false;
      }
      if (!_isSuccessWriteStatus(response.statusCode)) {
        throw WebDavTransportException(
          'HTTP_${response.statusCode}',
          method: 'PUT',
          stage: 'response',
          statusCode: response.statusCode,
        );
      }
      return true;
    }

    final tempUri = _tempUploadUri();
    var ownsTemp = false;
    String? tempEtag;
    try {
      final putResponse = await _send(
        scope: scope,
        method: 'PUT',
        uri: tempUri,
        headers: const <String, String>{
          'If-None-Match': '*',
          'Content-Type': 'application/json; charset=utf-8',
        },
        body: bytes,
      );
      if (putResponse.statusCode == 412 || putResponse.statusCode == 409) {
        return false;
      }
      if (!_isSuccessWriteStatus(putResponse.statusCode)) {
        throw WebDavTransportException(
          'HTTP_${putResponse.statusCode}',
          method: 'PUT',
          stage: 'response',
          statusCode: putResponse.statusCode,
        );
      }
      final temp = await _send(scope: scope, method: 'GET', uri: tempUri);
      if (temp.statusCode != 200) {
        throw WebDavTransportException(
          'HTTP_${temp.statusCode}',
          method: 'GET',
          stage: 'response',
          statusCode: temp.statusCode,
        );
      }
      if (!isUsableEtag(temp.etag)) {
        throw WebDavTransportException(
          'SERVER_NO_STRONG_ETAG',
          method: 'GET',
          stage: 'verify',
          statusCode: temp.statusCode,
        );
      }
      if (temp.body != encoded) {
        throw WebDavTransportException(
          'WEBDAV_TEMP_VERIFICATION_FAILED',
          method: 'GET',
          stage: 'verify',
          statusCode: temp.statusCode,
        );
      }
      tempEtag = temp.etag!;
      ownsTemp = true;

      final moved = await _send(
        scope: scope,
        method: 'MOVE',
        uri: tempUri,
        headers: <String, String>{
          'Destination': endpoint.toString(),
          'Overwrite': 'F',
          'If-Match': tempEtag,
        },
      );
      if (moved.statusCode == 412 || moved.statusCode == 409) {
        return false;
      }
      if (!_isSuccessWriteStatus(moved.statusCode)) {
        throw WebDavTransportException(
          'HTTP_${moved.statusCode}',
          method: 'MOVE',
          stage: 'response',
          statusCode: moved.statusCode,
        );
      }
      ownsTemp = false;
      return true;
    } catch (error) {
      if (error is WebDavTransportException) scope.primaryError = error;
      rethrow;
    } finally {
      if (ownsTemp && !_cancelled && !_closed && !scope.aborted) {
        try {
          await _send(
            scope: scope,
            method: 'DELETE',
            uri: tempUri,
            headers: <String, String>{'If-Match': ?tempEtag},
            updateScopeContext: scope.primaryError == null,
          );
        } on Object catch (_) {
          // Best-effort cleanup only for proven-owned temporary resource;
          // never mask primary create/MOVE failure context.
        }
      }
    }
  });

  static bool _isSuccessWriteStatus(int statusCode) =>
      statusCode == 200 || statusCode == 201 || statusCode == 204;

  static bool _isHtmlContentType(ContentType? contentType) {
    final mime = contentType?.mimeType.toLowerCase();
    return mime == 'text/html' || mime == 'application/xhtml+xml';
  }

  Uri _tempUploadUri() {
    final token = List<String>.generate(
      24,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    final segments = List<String>.from(endpoint.pathSegments);
    if (segments.isEmpty) {
      segments.add('webhtv-pc-sync-upload-$token.tmp');
    } else {
      segments[segments.length - 1] = 'webhtv-pc-sync-upload-$token.tmp';
    }
    return endpoint.replace(pathSegments: segments);
  }

  Future<_WebDavHttpResponse> _send({
    required _OperationScope scope,
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? body,
    bool updateScopeContext = true,
  }) async {
    if (updateScopeContext) {
      scope.activeMethod = method;
      scope.activeStage = 'verify';
    }
    _checkActive(scope, method: method, stage: 'verify');
    if (uri.origin != endpoint.origin) {
      throw WebDavTransportException(
        'CROSS_ORIGIN_REQUEST_REJECTED',
        method: method,
        stage: 'verify',
      );
    }
    if (body != null && body.length > _maxBytes) {
      throw WebDavTransportException(
        'WEBDAV_DOC_TOO_LARGE',
        method: method,
        stage: 'request',
      );
    }
    HttpClientRequest? request;
    var localStage = 'connect';
    if (updateScopeContext) {
      scope.activeStage = 'connect';
    }
    try {
      final opening = _httpClient.openUrl(method, uri).then((opened) {
        if (scope.aborted || _cancelled || _closed) {
          opened.abort(const SocketException('WebDAV request aborted'));
        } else {
          scope.requests.add(opened);
        }
        return opened;
      });
      // Prevent unhandled async errors if abort wins Future.any before openUrl settles.
      unawaited(opening.then<void>((_) {}, onError: (Object _) {}));
      final activeRequest = await Future.any<HttpClientRequest>(
        <Future<HttpClientRequest>>[
          opening,
          scope.abortSignal.future.then<HttpClientRequest>((_) {
            _checkActive(scope, method: method, stage: localStage);
            throw WebDavTransportException(
              'WEBDAV_TIMEOUT',
              method: method,
              stage: localStage,
            );
          }),
        ],
      );
      request = activeRequest;
      _checkActive(scope, method: method, stage: localStage);
      localStage = 'request';
      if (updateScopeContext) {
        scope.activeStage = 'request';
      }
      activeRequest.followRedirects = false;
      activeRequest.maxRedirects = 0;
      if (_authorization != null) {
        activeRequest.headers.set(
          'Authorization',
          _authorization,
          preserveHeaderCase: true,
        );
      }
      for (final entry in headers.entries) {
        activeRequest.headers.set(
          entry.key,
          entry.value,
          preserveHeaderCase: true,
        );
      }
      if (body != null) {
        activeRequest.contentLength = body.length;
        activeRequest.add(body);
      }
      final response = await activeRequest.close();
      localStage = 'response';
      if (updateScopeContext) {
        scope.activeStage = 'response';
      }
      _checkActive(scope, method: method, stage: 'response');
      if (response.statusCode != 200) {
        await response.listen((_) {}, cancelOnError: true).cancel();
        activeRequest.abort();
        return _WebDavHttpResponse(
          statusCode: response.statusCode,
          etag: response.headers.value(HttpHeaders.etagHeader),
          contentType: response.headers.contentType,
          body: '',
        );
      }
      if (response.contentLength > _maxBytes) {
        await response.listen((_) {}, cancelOnError: true).cancel();
        final tooLarge = WebDavTransportException(
          'WEBDAV_DOC_TOO_LARGE',
          method: method,
          stage: 'response',
          statusCode: response.statusCode,
        );
        activeRequest.abort(tooLarge);
        throw tooLarge;
      }
      final builder = BytesBuilder(copy: false);
      final completer = Completer<void>();
      late final StreamSubscription<List<int>> subscription;
      subscription = response.listen(
        (chunk) {
          if (builder.length + chunk.length > _maxBytes) {
            final tooLarge = WebDavTransportException(
              'WEBDAV_DOC_TOO_LARGE',
              method: method,
              stage: 'response',
              statusCode: response.statusCode,
            );
            if (!completer.isCompleted) {
              completer.completeError(tooLarge);
            }
            unawaited(subscription.cancel());
            activeRequest.abort(tooLarge);
            return;
          }
          builder.add(chunk);
        },
        onError: (Object error, StackTrace stack) {
          if (!completer.isCompleted) {
            completer.completeError(error, stack);
          }
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
        cancelOnError: true,
      );
      try {
        await completer.future;
      } finally {
        await subscription.cancel();
      }
      final result = builder.takeBytes();
      localStage = 'decode';
      if (updateScopeContext) {
        scope.activeStage = 'decode';
      }
      String text;
      try {
        text = utf8.decode(result);
      } on FormatException {
        throw WebDavTransportException(
          'WEBDAV_INVALID_RESPONSE',
          method: method,
          stage: 'decode',
          statusCode: response.statusCode,
        );
      }
      return _WebDavHttpResponse(
        statusCode: response.statusCode,
        etag: response.headers.value(HttpHeaders.etagHeader),
        contentType: response.headers.contentType,
        body: text,
      );
    } on WebDavTransportException {
      rethrow;
    } on WebDavSyncException catch (error) {
      throw WebDavTransportException(
        error.code,
        method: method,
        stage: localStage,
      );
    } catch (error) {
      _checkActive(scope, method: method, stage: localStage);
      throw _classifyTransportError(error, method: method, stage: localStage);
    } finally {
      if (request != null) {
        if (_cancelled || _closed || scope.aborted) {
          request.abort();
        }
        scope.requests.remove(request);
      }
    }
  }

  static WebDavTransportException _classifyTransportError(
    Object error, {
    required String method,
    required String stage,
  }) {
    if (error is TlsException) {
      final osCode = error.osError?.errorCode;
      final combined = '${error.message} ${error.osError?.message ?? ''}'
          .toLowerCase();
      if (error is CertificateException || _isCertificateFailure(combined)) {
        return WebDavTransportException(
          'TLS_CERTIFICATE_FAILED',
          method: method,
          stage: 'connect',
          osErrorCode: osCode,
        );
      }
      if (_isTlsProtocolMismatch(combined)) {
        return WebDavTransportException(
          'TLS_PROTOCOL_MISMATCH',
          method: method,
          stage: 'connect',
          osErrorCode: osCode,
        );
      }
      return WebDavTransportException(
        'TLS_HANDSHAKE_FAILED',
        method: method,
        stage: 'connect',
        osErrorCode: osCode,
      );
    }
    if (error is SocketException) {
      final osCode = error.osError?.errorCode;
      final msgLower = error.message.toLowerCase();
      final osMsgLower = (error.osError?.message ?? '').toLowerCase();
      if (_isDnsFailure(msgLower, osMsgLower, osCode)) {
        return WebDavTransportException(
          'DNS_LOOKUP_FAILED',
          method: method,
          stage: 'connect',
          osErrorCode: osCode,
        );
      }
      if (_isConnectionRefused(msgLower, osMsgLower, osCode)) {
        return WebDavTransportException(
          'CONNECTION_REFUSED',
          method: method,
          stage: 'connect',
          osErrorCode: osCode,
        );
      }
      if (_isNetworkUnreachable(msgLower, osMsgLower, osCode)) {
        return WebDavTransportException(
          'NETWORK_UNREACHABLE',
          method: method,
          stage: 'connect',
          osErrorCode: osCode,
        );
      }
      if (_isSocketTimeout(msgLower, osMsgLower, osCode)) {
        return WebDavTransportException(
          'WEBDAV_TIMEOUT',
          method: method,
          stage: stage,
          osErrorCode: osCode,
        );
      }
      return WebDavTransportException(
        stage == 'connect' ? 'CONNECTION_FAILED' : 'NETWORK_IO_FAILED',
        method: method,
        stage: stage,
        osErrorCode: osCode,
      );
    }
    if (error is HttpException) {
      return WebDavTransportException(
        'NETWORK_IO_FAILED',
        method: method,
        stage: stage == 'connect' ? 'response' : stage,
      );
    }
    if (error is TimeoutException) {
      return WebDavTransportException(
        'WEBDAV_TIMEOUT',
        method: method,
        stage: stage,
      );
    }
    if (error is IOException) {
      return WebDavTransportException(
        stage == 'connect' ? 'CONNECTION_FAILED' : 'NETWORK_IO_FAILED',
        method: method,
        stage: stage,
      );
    }
    return WebDavTransportException(
      'UNEXPECTED_ERROR',
      method: method,
      stage: stage,
    );
  }

  static bool _isCertificateFailure(String combinedLower) =>
      combinedLower.contains('certificate_verify_failed') ||
      combinedLower.contains('certificate verify failed') ||
      combinedLower.contains('self signed certificate') ||
      combinedLower.contains('self-signed certificate') ||
      combinedLower.contains('unable to get local issuer certificate') ||
      combinedLower.contains('certificate has expired') ||
      combinedLower.contains('hostname mismatch') ||
      combinedLower.contains('bad certificate') ||
      combinedLower.contains('unknown ca') ||
      combinedLower.contains('cert_untrusted') ||
      combinedLower.contains('cert_authority_invalid');

  static bool _isTlsProtocolMismatch(String combinedLower) =>
      combinedLower.contains('wrong_version_number') ||
      combinedLower.contains('wrong version number') ||
      combinedLower.contains('record_layer_failure') ||
      combinedLower.contains('record layer failure') ||
      combinedLower.contains('http_request') ||
      combinedLower.contains('http request') ||
      combinedLower.contains('unknown_protocol') ||
      combinedLower.contains('unknown protocol') ||
      combinedLower.contains('wrong_ssl_version') ||
      combinedLower.contains('packet_length_too_long');

  static bool _isDnsFailure(String msgLower, String osMsgLower, int? osCode) =>
      msgLower.contains('failed host lookup') ||
      osMsgLower.contains('name or service not known') ||
      osMsgLower.contains('temporary failure in name resolution') ||
      osMsgLower.contains('no address associated with hostname') ||
      osMsgLower.contains('nodename nor servname provided') ||
      osMsgLower.contains('no such host is known') ||
      osCode == 11001 ||
      osCode == 11002 ||
      osCode == 11004;

  static bool _isConnectionRefused(
    String msgLower,
    String osMsgLower,
    int? osCode,
  ) =>
      msgLower.contains('connection refused') ||
      osMsgLower.contains('connection refused') ||
      osMsgLower.contains('actively refused') ||
      osCode == 111 ||
      osCode == 61 ||
      osCode == 1225 || // WinError.h ERROR_CONNECTION_REFUSED (ConnectEx).
      osCode == 10061;

  static bool _isNetworkUnreachable(
    String msgLower,
    String osMsgLower,
    int? osCode,
  ) =>
      msgLower.contains('network is unreachable') ||
      osMsgLower.contains('network is unreachable') ||
      msgLower.contains('no route to host') ||
      osMsgLower.contains('no route to host') ||
      msgLower.contains('host is unreachable') ||
      osMsgLower.contains('host is unreachable') ||
      osCode == 101 ||
      osCode == 113 ||
      osCode == 51 ||
      osCode == 65 ||
      osCode == 10051 ||
      osCode == 10065;

  static bool _isSocketTimeout(
    String msgLower,
    String osMsgLower,
    int? osCode,
  ) =>
      msgLower.contains('timed out') ||
      osMsgLower.contains('timed out') ||
      osCode == 110 ||
      osCode == 60 ||
      osCode == 10060;
}

class _WebDavHttpResponse {
  const _WebDavHttpResponse({
    required this.statusCode,
    required this.etag,
    required this.contentType,
    required this.body,
  });

  final int statusCode;
  final String? etag;
  final ContentType? contentType;
  final String body;
}
