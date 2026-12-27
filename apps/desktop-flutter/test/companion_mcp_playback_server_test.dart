import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/companion_mcp/playback_mcp_server.dart';

typedef _Json = Map<String, dynamic>;
const _ping = {'jsonrpc': '2.0', 'id': 0, 'method': 'ping'};
const _tool = 'get_playback_context';
const _call = {
  'jsonrpc': '2.0',
  'method': 'tools/call',
  'id': 'sample',
  'params': {'name': _tool, 'arguments': {}},
};

void main() {
  Map<String, Object?>? snapshot;
  late int reads;
  late PlaybackMcpServer server;

  setUp(() {
    reads = 0;
    snapshot = null;
    server = PlaybackMcpServer(
      readSnapshot: () {
        reads++;
        return snapshot;
      },
    );
  });
  tearDown(() => server.stop());

  test('显式启用，重复启用不换凭据；关闭释放端口，重新启用旧凭据失效', () async {
    expect(server.isRunning, isFalse);
    expect(server.endpoint, isNull);
    expect(server.token, isNull);
    await server.stop();
    await server.start();
    final endpoint = server.endpoint!;
    final token = server.token!;
    expect(server.isRunning, isTrue);
    expect(endpoint.port, greaterThan(0));
    expect(endpoint.toString(), 'http://127.0.0.1:${endpoint.port}/mcp');
    expect(token.length, greaterThanOrEqualTo(32));
    await server.start();
    expect(server.token == token, isTrue);
    await server.stop();
    expect(server.isRunning, isFalse);
    expect(server.endpoint, isNull);
    expect(server.token, isNull);
    final bound = await ServerSocket.bind(endpoint.host, endpoint.port);
    await bound.close();
    await server.start();
    expect(server.token == token, isFalse);
    final stale = await _send(server, auth: 'Bearer $token');
    expect(stale.status, 401);
    expect((await _send(server)).status, 200);
  });

  test('开启未完成就关闭时不会留下监听，活动请求也随关闭断开', () async {
    await Future.wait([server.start(), server.stop()]);
    expect(server.endpoint, isNull);
    await server.start();
    final socket = await _partialPost(server);
    final closed = socket.drain<void>().onError<SocketException>((_, _) {});
    expect((await _send(server)).status, 200);
    await server.stop().timeout(const Duration(seconds: 2));
    await closed.timeout(const Duration(seconds: 2));
    expect(reads, 0);
  });

  test('Bearer 必须走请求头，拒绝伪 Host、错误端口和任意 Origin', () async {
    await server.start();
    for (final auth in ['', 'Bearer invalid', 'Basic invalid']) {
      expect((await _send(server, json: _call, auth: auth)).status, 401);
    }
    for (final host in [
      'localhost:${server.endpoint!.port}',
      '127.0.0.1:1',
      '127.0.0.1',
    ]) {
      expect((await _send(server, json: _call, host: host)).status, 403);
    }
    for (final origin in [
      'null',
      'https://example.invalid',
      server.endpoint!.origin,
    ]) {
      expect((await _send(server, json: _call, origin: origin)).status, 403);
    }
    expect(
      (await _send(server, json: _call, query: 'token=dummy')).status,
      404,
    );
    expect(reads, 0);
  });

  test('只接受 /mcp JSON POST 和标准 Accept；不提供 GET SSE 或 DELETE', () async {
    await server.start();
    for (final method in ['GET', 'DELETE', 'OPTIONS']) {
      final response = await _send(server, method: method);
      expect(response.status, 405);
      expect(response.allow, 'POST');
    }
    expect((await _send(server, path: '/other')).status, 404);
    expect((await _send(server, mime: 'text/plain')).status, 415);
    expect((await _send(server, accept: 'text/event-stream')).status, 406);
    expect(
      (await _send(
        server,
        accept: 'application/json;q=0, text/event-stream',
      )).status,
      406,
    );
    expect((await _send(server, version: '2099-01-01')).status, 400);
    expect(reads, 0);
  });

  test('兼容影伴 2025-03-26、当前版本和无版本头协商；未知版本回报支持的最新版本', () async {
    await server.start();
    for (final version in [
      '2025-03-26',
      '2025-06-18',
      '2025-11-25',
      '2099-01-01',
    ]) {
      final init = await _send(
        server,
        version: version == '2025-03-26' ? version : null,
        json: {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {
            'protocolVersion': version,
            'capabilities': {},
            'clientInfo': {'name': 'test', 'version': '1'},
          },
        },
      );
      expect(init.status, 200);
      expect(init.mime, 'application/json');
      expect(init.body['id'], 1);
      final result = init.body['result'];
      expect(
        result['protocolVersion'],
        version == '2099-01-01' ? '2025-11-25' : version,
      );
      expect(result['serverInfo']['version'], '0.1.0');
      expect(result['capabilities'].keys, ['tools']);
    }
    final ping = await _send(server, version: null);
    expect(ping.body, {'jsonrpc': '2.0', 'id': 0, 'result': {}});
    expect(reads, 0);
  });

  test('通知与响应返回空 202，不触发快照读取', () async {
    await server.start();
    for (final message in [
      {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      {
        'jsonrpc': '2.0',
        'method': 'notifications/cancelled',
        'params': {'requestId': 1},
      },
      {..._call}..remove('id'),
      {'jsonrpc': '2.0', 'id': 1, 'result': {}},
    ]) {
      final response = await _send(
        server,
        json: message,
        version: '2025-03-26',
      );
      expect(response.status, 202);
      expect(response.text, isEmpty);
    }
    expect(reads, 0);
  });

  test('工具发现只注册一个无参只读工具', () async {
    await server.start();
    final reply = await _send(
      server,
      json: {..._ping, 'method': 'tools/list', 'params': {}},
    );
    final tools = reply.body['result']['tools'] as List;
    expect(tools, hasLength(1));
    expect(tools.single['name'], _tool);
    expect(tools.single['inputSchema'], {
      'type': 'object',
      'properties': {},
      'additionalProperties': false,
    });
    expect(tools.single['annotations']['readOnlyHint'], isTrue);
    expect(reads, 0);
  });

  test('拒绝错误方法、控制工具和多余参数，不读取快照', () async {
    await server.start();
    final unknown = await _send(
      server,
      json: {..._ping, 'method': 'playback/pause'},
    );
    expect(unknown.body['error']['code'], -32601);
    for (final params in [
      {'name': 'pause'},
      {
        'name': _tool,
        'arguments': {'include_paths': true},
      },
      {'name': _tool, 'arguments': null},
      {'name': _tool, 'arguments': []},
      {'name': _tool, 'frame': true},
    ]) {
      final reply = await _send(server, json: {..._call, 'params': params});
      expect(reply.body['error']['code'], -32602);
      expect(reply.body['id'], 'sample');
    }
    expect(reads, 0);
  });

  test('拒绝批量、损坏 JSON 和错误 id，不回显原文', () async {
    await server.start();
    final malformed = await _send(server, body: '{secret-marker');
    expect(malformed.status, 200);
    expect(malformed.body['error']['code'], -32700);
    expect(malformed.text, isNot(contains('secret-marker')));
    expect((await _send(server, json: [_ping])).status, 400);
    for (final id in [
      null,
      true,
      1.5,
      {'secret-marker': 'nested'},
    ]) {
      final reply = await _send(server, json: {..._call, 'id': id});
      expect(reply.body['error']['code'], -32600);
      expect(reply.text, isNot(contains('secret-marker')));
    }
    expect(reads, 0);
  });

  for (final chunked in [false, true]) {
    test('请求限制为 64 KiB（chunked=$chunked）', () async {
      await server.start();
      final reply = await _send(server, body: 'x' * 70000, chunked: chunked);
      expect(reply.status, 413);
      expect(reads, 0);
    });
  }

  test('未发完的请求超时，不阻塞其他请求', () async {
    await server.start();
    final socket = await _partialPost(server);
    expect((await _send(server)).status, 200);
    final response = await utf8.decoder
        .bind(socket)
        .join()
        .timeout(const Duration(seconds: 8));
    expect(response, startsWith('HTTP/1.1 408'));
    expect(reads, 0);
  });

  test('每次读取实时落点，窗口内只给已结束的 cue，拖回时丢弃未来字幕', () async {
    await server.start();
    snapshot = {
      'title': '演示电影',
      'episode_label': '第 2 集',
      'position_ms': 500000,
      'duration_ms': 900000,
      'is_playing': true,
      'path': r'C:\private\clip.mkv',
      'url': 'https://example.invalid',
      'frame': [1, 2],
      'headers': {'Authorization': 'secret'},
      'cues': [
        _cue(379000, 379999, '太久'),
        _cue(379999, 380001, '跨越窗口'),
        {..._cue(380000, 381000, '边界'), 'frame': 'hidden'},
        _cue(499000, 500000, '恰好结束'),
        _cue(499000, 500001, '还在播放'),
        _cue(502000, 503000, '未来'),
        _cue(470000, 469999, '时间倒置'),
        {'start_ms': 'abc', 'end_ms': 465000, 'text': '无效'},
      ],
    };
    expect(await _context(server), {
      'title': '演示电影',
      'episode_label': '第 2 集',
      'position_ms': 500000,
      'duration_ms': 900000,
      'is_playing': true,
      'cues': [_cue(380000, 381000, '边界'), _cue(499000, 500000, '恰好结束')],
    });
    snapshot!['position_ms'] = 380000;
    expect((await _context(server))['cues'], [_cue(379000, 379999, '太久')]);
    snapshot = null;
    final empty = await _context(server);
    expect(empty['is_playing'], isFalse);
    expect(empty['title'], isNull);
    expect(empty['position_ms'], isNull);
    expect(empty['cues'], isEmpty);
    expect(reads, 3);
  });

  test('乱序时按实际结束时间排序，保留最近 30 条而非输入前 30 条', () async {
    await server.start();
    snapshot = {
      'position_ms': 500000,
      'cues': [
        for (var i = 31; i >= 0; i--) _cue(390000 + i, 400000 + i, 'cue-$i'),
      ],
    };
    final cues = (await _context(server))['cues'] as List;
    expect(cues, hasLength(30));
    expect(cues.first['text'], 'cue-2');
    expect(cues.last['text'], 'cue-31');
  });

  test('白名单文本字段仍屏蔽路径、地址、凭据和超长内容，缺失时钟不给字幕', () async {
    await server.start();
    snapshot = {
      'title': r'C:\private\clip.mkv',
      'episode_label': 'file:///secret',
      'position_ms': 1000,
      'cues': [
        for (final text in [
          'https://example.invalid',
          'rtsp://example.invalid',
          '/opt/private',
          r'\\server\share\clip.mkv',
          '127.0.0.1:8765',
          'example.invalid',
          'Bearer fake',
          'Cookie: fake',
          'api_key=secret',
          'token=secret',
          'secret ${server.token}',
          'x' * 50000,
        ])
          _cue(0, 50, text),
        _cue(40, 1000, '安全的文字'),
      ],
    };
    final safe = await _context(server);
    expect(safe['title'], isNull);
    expect(safe.containsKey('episode_label'), isFalse);
    expect((safe['cues'] as List).length, 1);
    expect(safe['cues'], [_cue(40, 1000, '安全的文字')]);
    snapshot!['position_ms'] = -1;
    expect((await _context(server))['cues'], isEmpty);
  });

  test('回调失败只给工具级脱敏提示，不泄漏原始异常', () async {
    server = PlaybackMcpServer(
      readSnapshot: () => throw StateError('private-marker'),
    );
    await server.start();
    final reply = await _send(
      server,
      json: {
        ..._call,
        'params': {'name': _tool},
      },
    );
    expect(reply.status, 200);
    expect(reply.body['result']['isError'], true);
    expect(reply.text, isNot(contains('private-marker')));
    expect((await _send(server)).status, 200);
  });
}

_Json _cue(int start, int end, String text) => {
  'start_ms': start,
  'end_ms': end,
  'text': text,
};

Future<_Json> _context(PlaybackMcpServer server) async {
  final response = await _send(server, json: _call);
  expect(response.status, 200);
  expect(response.body['id'], 'sample');
  final content = response.body['result']['content'] as List;
  expect(content.single['type'], 'text');
  return jsonDecode(content.single['text'] as String) as _Json;
}

class _Reply {
  _Reply(HttpClientResponse reply, this.text)
    : status = reply.statusCode,
      mime = reply.headers.contentType?.mimeType,
      allow = reply.headers.value('allow');

  final int status;
  final String text;
  final String? mime;
  final String? allow;
  _Json get body => jsonDecode(text) as _Json;
}

Future<_Reply> _send(
  PlaybackMcpServer server, {
  Object json = _ping,
  String? body,
  bool chunked = false,
  String method = 'POST',
  String? path,
  String? query,
  String? host,
  String? origin,
  String? auth,
  String? version = '2025-11-25',
  String mime = 'application/json',
  String accept = 'application/json, text/event-stream',
}) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final uri = server.endpoint!.replace(path: path, query: query);
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    request.headers.set('Accept', accept);
    request.headers.set('Content-Type', mime);
    if (host != null) request.headers.set('Host', host);
    if (origin != null) request.headers.set('Origin', origin);
    if (auth != '') {
      request.headers.set('Authorization', auth ?? 'Bearer ${server.token}');
    }
    if (version != null) request.headers.set('MCP-Protocol-Version', version);
    if (method == 'POST') {
      final data = utf8.encode(body ?? jsonEncode(json));
      if (!chunked) request.contentLength = data.length;
      request.add(data);
    }
    final reply = await request.close();
    return _Reply(reply, await utf8.decoder.bind(reply).join());
  } finally {
    client.close(force: true);
  }
}

Future<Socket> _partialPost(PlaybackMcpServer server) async {
  final endpoint = server.endpoint!;
  final socket = await Socket.connect(endpoint.host, endpoint.port);
  addTearDown(socket.destroy);
  socket.write(
    [
      'POST /mcp HTTP/1.1',
      'Host: ${endpoint.authority}',
      'Authorization: Bearer ${server.token}',
      'Accept: application/json, text/event-stream',
      'Content-Type: application/json',
      'Content-Length: 100',
      '',
      '{',
    ].join('\r\n'),
  );
  await socket.flush();
  return socket;
}
