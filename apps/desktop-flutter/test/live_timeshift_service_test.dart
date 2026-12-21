import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/services/live_service.dart';

void main() {
  late HttpServer server;
  late LiveService service;
  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    service = LiveService(timeout: const Duration(milliseconds: 150));
  });
  tearDown(() async {
    service.close();
    await server.close(force: true);
  });
  String base() => 'http://127.0.0.1:${server.port}';

  test('resolver 接受 direct Result 的 URL、format 和显式 Header', () async {
    server.listen((request) {
      request.response.write(
        jsonEncode({
          'url': '${base()}/replay.m3u8',
          'format': 'application/x-mpegURL',
          'header': {'User-Agent': 'result-agent'},
          'timeshift': {'url': 'https://unrelated.test/{time}'},
        }),
      );
      unawaited(request.response.close());
    });
    final result = await service.resolveTimeshift(
      url: '${base()}/resolve?time=1700000000000',
      source: LiveSource(name: '本地夹具', type: 3),
      channelUrl: '${base()}/live.m3u8',
    );
    expect(result.url, '${base()}/replay.m3u8');
    expect(result.format, 'application/x-mpegURL');
    expect(result.headers['User-Agent'], 'result-agent');
  });

  test('host 规则 → 频道非凭据头 → 返回 Header，跨 origin 不继承凭据', () async {
    final seen = <Map<String, String>>[];
    server.listen((request) {
      final headers = <String, String>{};
      request.headers.forEach(
        (name, values) => headers[name] = values.join(', '),
      );
      seen.add(headers);
      request.response.write(
        jsonEncode({
          'url': 'https://media.example.test/replay.m3u8',
          'header': {
            'User-Agent': 'result-agent',
            'Authorization': 'Bearer fresh',
          },
        }),
      );
      unawaited(request.response.close());
    });
    final result = await service.resolveTimeshift(
      url: '${base()}/resolve?time=0',
      source: LiveSource(name: '本地夹具', type: 3, userAgent: 'source-agent'),
      channelUrl: 'https://source.example.test/live.m3u8',
      channelHeaders: HeaderMap({
        'User-Agent': 'channel-agent',
        'Cookie': 'old-session=secret',
        'Authorization': 'Bearer old',
        'Proxy-Authorization': 'proxy-secret',
      }),
      globalHeaders: [
        HeaderRule(
          host: '127.0.0.1',
          header: HeaderMap({'X-Host-Rule': 'resolver'}),
        ),
      ],
    );
    expect(seen.single['user-agent'], 'channel-agent');
    expect(seen.single['x-host-rule'], 'resolver');
    expect(seen.single.containsKey('cookie'), isFalse);
    expect(seen.single.containsKey('authorization'), isFalse);
    expect(seen.single.containsKey('proxy-authorization'), isFalse);
    expect(result.headers['User-Agent'], 'result-agent');
    expect(result.headers['Authorization'], 'Bearer fresh');
    expect(result.headers.containsKey('Cookie'), isFalse);
    expect(result.headers.containsKey('X-Host-Rule'), isFalse);
  });

  test('resolver 重定向跨 origin 不发送旧凭据或复制旧 query', () async {
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => other.close(force: true));
    final captured = Completer<HttpRequest>();
    other.listen((request) {
      captured.complete(request);
      request.response.write(
        jsonEncode({'url': 'https://media.example.test/replay.m3u8'}),
      );
      unawaited(request.response.close());
    });
    server.listen((request) {
      request.response.statusCode = 302;
      request.response.headers.set(
        'location',
        'http://127.0.0.1:${other.port}/result',
      );
      unawaited(request.response.close());
    });
    await service.resolveTimeshift(
      url: '${base()}/resolve?time=0&token=resolver-secret',
      source: LiveSource(name: '本地夹具', type: 3),
      channelUrl: '${base()}/live.m3u8',
      globalHeaders: [
        HeaderRule(
          host: '127.0.0.1',
          header: HeaderMap({
            'Authorization': 'Bearer rule-secret',
            'Cookie': 'rule-session=secret',
          }),
        ),
      ],
    );
    final request = await captured.future;
    expect(request.headers.value('authorization'), isNull);
    expect(request.headers.value('cookie'), isNull);
    expect(request.uri.hasQuery, isFalse);
  });

  for (final payload in <Object?>[
    null,
    [],
    {'url': ''},
    {'url': 'https://media.test/video', 'parse': 1},
    {'url': 'https://media.test/video', 'jx': 1},
    {'url': 'https://media.test/video', 'playUrl': 'https://parser.test/'},
    {'url': 'https://media.test/video', 'msg': '拒绝'},
    {
      'url': ['https://media.test/a', 'https://media.test/b'],
    },
    {'url': 'file:///etc/passwd'},
    {'url': 'https://user:pass@media.test/video'},
  ]) {
    test('resolver 拒绝非 direct Result: $payload', () async {
      server.listen((request) {
        request.response.write(jsonEncode(payload));
        unawaited(request.response.close());
      });
      await expectLater(
        service.resolveTimeshift(
          url: '${base()}/resolve',
          source: LiveSource(name: '夹具', type: 3),
          channelUrl: '${base()}/live',
        ),
        throwsA(isA<AppError>()),
      );
    });
  }

  test('resolver HTTP 错误不产生可替换媒体', () async {
    server.listen((request) {
      request.response.statusCode = 503;
      unawaited(request.response.close());
    });
    await expectLater(
      service.resolveTimeshift(
        url: '${base()}/resolve',
        source: LiveSource(name: '夹具', type: 3),
        channelUrl: '${base()}/live',
      ),
      throwsA(isA<AppError>().having((e) => e.statusCode, 'status', 503)),
    );
  });

  test('resolver 慢响应超时、取消请求只结束本次等待', () async {
    final reached = Completer<void>();
    server.listen((request) => reached.complete());
    final cancellation = RequestCancellation();
    final pending = service.resolveTimeshift(
      url: '${base()}/resolve',
      source: LiveSource(name: '夹具', type: 3),
      channelUrl: '${base()}/live',
      cancellation: cancellation,
    );
    final expectation = expectLater(pending, throwsA(isA<AppError>()));
    await reached.future;
    cancellation.cancel();
    await expectation;
    expect(cancellation.isCancelled, isTrue);
  });
}
