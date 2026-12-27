import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

typedef _Json = Map<String, Object?>;

/// 本机只读播放上下文。仅在用户明确启用后调用 [start]，关闭或退出时调用 [stop]。
/// `readSnapshot` 应同步返回当前内存快照（无播放为 null），不做 I/O。
///
/// Streamable HTTP 客户端配置示例（仅占位；端口和独立凭据每次开启后重新获取，勿持久化）：
/// ```json
/// {"url":"http://127.0.0.1:<port>/mcp","headers":{"Authorization":"Bearer <token>"}}
/// ```
class PlaybackMcpServer {
  PlaybackMcpServer({required this._readSnapshot});

  static const _versions = ['2025-11-25', '2025-06-18', '2025-03-26'];
  static const _tool = 'get_playback_context';
  static const _maxBytes = 64 * 1024;
  static const _timeout = Duration(seconds: 5);

  final _Json? Function() _readSnapshot;
  HttpServer? _server;
  String? _token;
  Future<void> _lifecycle = Future.value();

  bool get isRunning => _server != null;
  String? get token => _token;
  Uri? get endpoint =>
      _server == null ? null : Uri.http('127.0.0.1:${_server!.port}', '/mcp');

  // 串行化快速开关，防止 stop 先于异步 bind 返回后又留下监听。
  Future<void> _serialize(Future<void> Function() action) {
    final next = _lifecycle.then((_) => action());
    _lifecycle = next.catchError((Object _) {});
    return next;
  }

  Future<void> start() => _serialize(() async {
    if (isRunning) return;
    final random = Random.secure();
    final secret = base64Url
        .encode(List.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _token = secret;
    server.idleTimeout = _timeout;
    server.listen(
      (request) => _handle(server, request),
      onError: (Object _) {},
    );
  });

  Future<void> stop() => _serialize(() async {
    final server = _server;
    _server = null;
    _token = null;
    await server?.close(force: true); // 包括已连接和正在收包的客户端。
  });

  Future<void> _handle(HttpServer owner, HttpRequest request) async {
    final response = request.response;
    try {
      response.deadline = _timeout + const Duration(seconds: 1);
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.set('X-Content-Type-Options', 'nosniff');
      final status = _checkRequest(owner, request);
      if (status != null) {
        response.persistentConnection = false;
        response.statusCode = status;
        // 不让 dart:io 等待未发送完的请求体再发错误状态。
        request.drain<void>().ignore();
      } else {
        final bytes = await _readBody(request).timeout(_timeout);
        if (_server != owner) return;
        if (bytes == null) {
          response.persistentConnection = false;
          response.statusCode = HttpStatus.requestEntityTooLarge;
        } else {
          _reply(response, jsonDecode(utf8.decode(bytes)));
        }
      }
    } on TimeoutException {
      response.persistentConnection = false;
      response.statusCode = HttpStatus.requestTimeout;
    } on FormatException {
      // JSON-RPC protocol errors are JSON responses over HTTP 200.
      response.statusCode = HttpStatus.ok;
      _json(response, _error(null, -32700, 'Parse error'));
    } on Object {
      // 不回显或记录请求、凭据、快照或底层异常。
      response.statusCode = HttpStatus.internalServerError;
    }
    try {
      await response.close();
    } on Object {
      // stop、对端断开或响应截止时连接可能已释放。
    }
  }

  int? _checkRequest(HttpServer owner, HttpRequest request) {
    final headers = request.headers;
    if (_server != owner ||
        headers['Origin'] != null ||
        headers['Host']?.singleOrNull != '127.0.0.1:${owner.port}') {
      return HttpStatus.forbidden;
    }
    if (headers['Authorization']?.singleOrNull != 'Bearer $_token') {
      request.response.headers.set('WWW-Authenticate', 'Bearer');
      return HttpStatus.unauthorized;
    }
    if (request.uri.toString() != '/mcp') return HttpStatus.notFound;
    final versions = headers['MCP-Protocol-Version'];
    if (versions != null && !_versions.contains(versions.singleOrNull)) {
      return HttpStatus.badRequest;
    }
    if (request.method != 'POST') {
      request.response.headers.set('Allow', 'POST');
      return HttpStatus.methodNotAllowed;
    }
    final types = headers['Accept']?.join(',').toLowerCase().split(',') ?? [];
    final accepted = <String>{};
    for (final type in types) {
      final fields = type.split(';').map((s) => s.trim());
      if (!fields
          .skip(1)
          .any(
            (s) =>
                s.startsWith('q=') &&
                (double.tryParse(s.substring(2)) ?? 0) <= 0,
          )) {
        accepted.add(fields.first);
      }
    }
    if (!accepted.containsAll({'application/json', 'text/event-stream'})) {
      return HttpStatus.notAcceptable;
    }
    if (headers['Content-Type']?.singleOrNull
            ?.split(';')
            .first
            .trim()
            .toLowerCase() !=
        'application/json') {
      return HttpStatus.unsupportedMediaType;
    }
    if (request.contentLength > _maxBytes) {
      return HttpStatus.requestEntityTooLarge;
    }
    return null;
  }

  // 仅累积上限内的字节。超限时不能先取消分块流，否则 socket 在 413 发送前被关闭。
  static Future<Uint8List?> _readBody(HttpRequest request) {
    final body = BytesBuilder(copy: false);
    final result = Completer<Uint8List?>();
    request.listen(
      (chunk) {
        if (result.isCompleted) return;
        if (body.length + chunk.length > _maxBytes) {
          result.complete(null);
        } else {
          body.add(chunk);
        }
      },
      onDone: () {
        if (!result.isCompleted) result.complete(body.takeBytes());
      },
      onError: (Object error) {
        if (!result.isCompleted) result.completeError(error);
      },
    );
    return result.future;
  }

  // 无会话模式：版本逐请求校验；沿用早期客户端的 2025-03-26 缺省语义。
  void _reply(HttpResponse response, Object? message) {
    if (message is! _Json || message['jsonrpc'] != '2.0') {
      response.statusCode = HttpStatus.badRequest;
      _json(response, _error(null, -32600, 'Invalid Request'));
      return;
    }
    final id = message['id'];
    final hasId = message.containsKey('id');
    final method = message['method'];
    final validId =
        id is int ||
        (id is String && id.length <= 512 && !id.contains(_token!));
    final hasResult = message.containsKey('result');
    final hasError = message.containsKey('error');
    if (validId &&
        !message.containsKey('method') &&
        hasResult != hasError &&
        (message['result'] is _Json || message['error'] is _Json)) {
      response.statusCode = HttpStatus.accepted;
      return;
    }
    if (method is! String || hasResult || hasError || (hasId && !validId)) {
      response.statusCode = HttpStatus.badRequest;
      _json(response, _error(null, -32600, 'Invalid Request'));
      return;
    }
    if (!hasId) {
      // 通知没有 JSON-RPC 回复，绝不以通知方式触发工具。
      response.statusCode = HttpStatus.accepted;
      return;
    }
    final params = message.containsKey('params')
        ? message['params']
        : const <String, Object?>{};
    if (params is! _Json) {
      _json(response, _error(id, -32602, 'Invalid params'));
      return;
    }
    _json(response, _dispatch(id!, method, params));
  }

  static void _json(HttpResponse response, _Json message) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(message));
  }

  static _Json _error(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  _Json _dispatch(Object id, String method, _Json params) {
    _Json success(_Json result) => {
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    };
    switch (method) {
      case 'initialize':
        final version = params['protocolVersion'];
        final client = params['clientInfo'];
        if (version is! String ||
            version.isEmpty ||
            params['capabilities'] is! _Json ||
            client is! _Json ||
            client['name'] is! String ||
            client['version'] is! String) {
          return _error(id, -32602, 'Invalid initialize params');
        }
        return success({
          'protocolVersion': _versions.contains(version)
              ? version
              : _versions.first,
          'capabilities': {'tools': {}},
          'serverInfo': {'name': 'webhtv-playback', 'version': '0.1.0'},
        });
      case 'ping':
        return success({});
      case 'tools/list':
        return success({
          'tools': [
            {
              'name': _tool,
              'description': 'Read title, episode, timing, playing state and up to 30 ended subtitles from the past 120 seconds.',
              'inputSchema': {
                'type': 'object',
                'properties': {},
                'additionalProperties': false,
              },
              'annotations': {'readOnlyHint': true, 'openWorldHint': false},
            },
          ],
        });
      case 'tools/call':
        final arguments = params['arguments'];
        if (params['name'] != _tool ||
            params.keys.any(
              (key) => !const {'name', 'arguments', '_meta'}.contains(key),
            ) ||
            (params.containsKey('arguments') &&
                (arguments is! _Json || arguments.isNotEmpty))) {
          return _error(id, -32602, 'Unknown tool or invalid arguments');
        }
        try {
          final text = jsonEncode(_project(_readSnapshot()));
          return success({
            'content': [
              {'type': 'text', 'text': text},
            ],
          });
        } on Object {
          return success({
            'isError': true,
            'content': [
              {'type': 'text', 'text': 'Playback context unavailable.'},
            ],
          });
        }
      default:
        return _error(id, -32601, 'Method not found');
    }
  }

  _Json _project(_Json? snapshot) {
    final position = _milliseconds(snapshot?['position_ms']);
    final source = snapshot?['cues'];
    final cues = <({int start, int end, String text})>[];
    // 只处理小窗口快照，异常整轨输入直接降级，避免在播放器线程上遍历无界数据。
    if (position != null && source is List && source.length <= 1024) {
      for (final cue in source) {
        if (cue is! _Json) continue;
        final start = _milliseconds(cue['start_ms']);
        final end = _milliseconds(cue['end_ms']);
        if (start == null ||
            end == null ||
            start >= end ||
            start < position - 120000 ||
            end > position) {
          continue;
        }
        final text = _text(cue['text']);
        if (text != null) cues.add((start: start, end: end, text: text));
      }
      cues.sort(
        (a, b) => a.end != b.end
            ? a.end.compareTo(b.end)
            : a.start.compareTo(b.start),
      );
    }
    return {
      'title': _text(snapshot?['title']),
      'episode_label': ?_text(snapshot?['episode_label']),
      'position_ms': position,
      'duration_ms': _milliseconds(snapshot?['duration_ms']),
      'is_playing': snapshot?['is_playing'] == true,
      'cues': [
        for (final cue in cues.skip(max(0, cues.length - 30)))
          {'start_ms': cue.start, 'end_ms': cue.end, 'text': cue.text},
      ],
    };
  }

  static int? _milliseconds(Object? value) =>
      value is int && value >= 0 && value <= 9007199254740991 ? value : null;

  // 白名单字段也可能直接取自本地文件名、媒体地址或字幕行。整段舍弃可疑内容。
  static final _unsafe = RegExp(
    r'[\x00-\x08\x0b\x0c\x0e-\x1f/\\]|%(?:2f|5c)|::|(?:[0-9a-f]{1,4}:){3}'
    r'|(?:\d{1,3}\.){3}\d{1,3}|[\w-]+\.[a-z]{2,}\b|\blocalhost\b'
    r'|\b(?:data|file|magnet|mailto|https?|rtsp|ftp):|\b(?:bearer|basic)\s+'
    r'|(?:authorization|cookie|token|password|secret|api[_-]?key)\s*[:=]'
    r'|[A-Za-z0-9_-]{40,}',
    caseSensitive: false,
  );

  String? _text(Object? value) {
    if (value is! String || value.length > 256) return null;
    final text = value.trim();
    if (text.isEmpty || text.contains(_token!) || _unsafe.hasMatch(text)) {
      return null;
    }
    return text;
  }
}
