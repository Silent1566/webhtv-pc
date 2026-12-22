import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/lan_mesh_web_manage.dart';

final class _FakeController implements LanMeshManageController {
  Map<String, Object?> state = {
    'enabled': true,
    'hasGroup': true,
    'groupName': 'Home',
    'groupId': '0011223344556677',
    'modules': ['history'],
    'peers': <Object?>[],
  };
  String? lastAction;
  @override
  Map<String, Object?> snapshot() => state;
  @override
  Future<Map<String, Object?>> invite() async => {
    'groupName': 'Home',
    'groupId': '0011223344556677',
    'inviteKey': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    'joinUri': 'webhtv-mesh://join?v=1&g=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&n=Home&h=192.168.1.2%3A9978',
  };
  @override
  Future<Map<String, Object?>> action(
    String action,
    Map<String, String> form,
  ) async {
    lastAction = '$action:$form';
    return state;
  }
}

Map<String, String> _sameOriginHeaders([String code = 'mesh-code']) => {
  'host': '127.0.0.1:9978',
  'origin': 'http://127.0.0.1:9978',
  'x-mesh-admin': code,
};

void main() {
  test('manage HTML and state never leak invite secret', () async {
    final controller = _FakeController();
    final web = LanMeshWebManage(
      controller: controller,
      allowLoopback: true,
      accessCode: 'mesh-code',
    );
    final html = web.manageHtml();
    expect(html, contains('lanMesh'));
    expect(html, contains('播放记录'));
    expect(html, contains('远程中继'));
    expect(html, isNot(contains('receivingCodeReceives')));
    final stateRequest = await web.handle(
      'GET',
      '/manage/lan-mesh',
      _sameOriginHeaders(),
      '127.0.0.1',
    );
    expect(stateRequest.status, HttpStatus.ok);
    expect(stateRequest.headers[HttpHeaders.cacheControlHeader], 'no-store');
    final state = stateRequest.json!;
    expect(state, isNot(contains('inviteKey')));
    expect(state, isNot(contains('groupSecret')));
    final invite = await web.handle(
      'POST',
      '/manage/lan-mesh/invite',
      _sameOriginHeaders(),
      '192.168.1.8',
    );
    expect(invite.json?['inviteKey'], hasLength(43));
  });

  test('guards remote IPs, proxy headers and method mismatches', () async {
    final web = LanMeshWebManage(
      controller: _FakeController(),
      allowLoopback: true,
      accessCode: 'mesh-code',
    );
    expect(
      (await web.handle('GET', '/manage/lan-mesh', const {}, '8.8.8.8')).status,
      HttpStatus.forbidden,
    );
    expect(
      (await web.handle('GET', '/manage/lan-mesh', {
        'x-forwarded-for': '192.168.1.5',
      }, '127.0.0.1')).status,
      HttpStatus.forbidden,
    );
    expect(
      (await web.handle('GET', '/manage/lan-mesh', {
        'forwarded': 'for=192.168.1.5',
      }, '192.168.1.5')).status,
      HttpStatus.forbidden,
    );
    expect(
      (await web.handle(
        'GET',
        '/manage/lan-mesh/invite',
        _sameOriginHeaders(),
        '192.168.1.5',
      )).status,
      HttpStatus.methodNotAllowed,
    );
    expect(
      (await web.handle(
        'POST',
        '/manage/lan-mesh/leave',
        _sameOriginHeaders(),
        '192.168.1.5',
      )).status,
      HttpStatus.ok,
    );
  });

  test(
    'management APIs require same-origin host and ephemeral access code',
    () async {
      final controller = _FakeController();
      final web = LanMeshWebManage(
        controller: controller,
        allowLoopback: true,
        accessCode: 'mesh-code',
      );
      expect(
        (await web.handle(
          'GET',
          '/manage/lan-mesh',
          const {},
          '127.0.0.1',
        )).status,
        HttpStatus.forbidden,
      );
      expect(
        (await web.handle('GET', '/manage/lan-mesh', {
          ..._sameOriginHeaders(),
          'x-mesh-admin': 'wrong',
        }, '127.0.0.1')).status,
        HttpStatus.forbidden,
      );
      expect(
        (await web.handle('GET', '/manage/lan-mesh', {
          ..._sameOriginHeaders(),
          'origin': 'http://evil.example',
        }, '127.0.0.1')).status,
        HttpStatus.forbidden,
      );
      expect(
        (await web.handle('GET', '/manage/lan-mesh', {
          ..._sameOriginHeaders(),
          'host': 'evil.example',
        }, '127.0.0.1')).status,
        HttpStatus.forbidden,
      );
      final urlCode = await web.handle(
        'GET',
        '/manage/lan-mesh?accessCode=mesh-code',
        _sameOriginHeaders(),
        '127.0.0.1',
        query: const {'accessCode': 'mesh-code'},
      );
      expect(urlCode.status, HttpStatus.badRequest);
      expect(
        (await web.handle(
          'GET',
          '/manage/lan-mesh',
          _sameOriginHeaders(),
          '127.0.0.1',
        )).status,
        HttpStatus.ok,
      );

      final denied = await web.handle(
        'POST',
        '/manage/lan-mesh/save',
        _sameOriginHeaders(),
        '127.0.0.1',
        form: const {'enabled': 'true', 'modules': 'loginState,history'},
      );
      expect(denied.status, HttpStatus.forbidden);
      expect(controller.lastAction, isNull);
    },
  );

  test(
    'missing access code fails closed while static page remains available',
    () async {
      final web = LanMeshWebManage(
        controller: _FakeController(),
        allowLoopback: true,
      );
      expect(
        (await web.handle(
          'GET',
          '/manage/lan-mesh',
          _sameOriginHeaders(),
          '127.0.0.1',
        )).status,
        HttpStatus.forbidden,
      );
      expect(
        (await web.handle('GET', '/manage.html', const {}, '127.0.0.1')).status,
        HttpStatus.ok,
      );
    },
  );

  test('loopback management route bounds parsing, rejects rebinding and preserves native login scope', () async {
    final controller = _FakeController();
    controller.state['modules'] = ['history', 'loginState'];
    controller.state['managementEnabled'] = true;
    controller.state['availableModules'] = ['history', 'config', 'loginState'];
    controller.state['joinUri'] = 'secret-invite-uri';
    final web = LanMeshWebManage(
      controller: controller,
      allowLoopback: true,
      accessCode: 'mesh-code',
    );
    final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => listener.close(force: true));
    listener.listen(web.tryHandle);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final origin = 'http://127.0.0.1:${listener.port}';
    Future<({int status, String body, String? cache})> send(
      String method,
      String path, {
      String? body,
      String type = 'application/json',
      bool auth = true,
      String? host,
      String? sourceOrigin,
    }) async {
      final req = await client.openUrl(method, Uri.parse('$origin$path'));
      if (host != null) req.headers.set('host', host);
      req.headers.set('origin', sourceOrigin ?? origin);
      if (auth) req.headers.set('x-mesh-admin', 'mesh-code');
      if (body != null) {
        final data = utf8.encode(body);
        req.headers.contentType = ContentType.parse(type);
        req.contentLength = data.length;
        req.add(data);
      } else if (method == 'POST') {
        req.contentLength = 0;
      }
      final response = await req.close();
      final data = await utf8.decoder.bind(response).join();
      return (
        status: response.statusCode,
        body: data,
        cache: response.headers.value('cache-control'),
      );
    }

    final denied = await send(
      'POST',
      '/manage/lan-mesh/leave',
      body: '{}',
      auth: false,
    );
    expect(denied.status, HttpStatus.forbidden);
    expect(controller.lastAction, isNull);
    final state = await send('GET', '/manage/lan-mesh');
    expect(state.status, HttpStatus.ok);
    expect(state.cache, 'no-store');
    expect(state.body, isNot(contains('secret-invite-uri')));
    expect(state.body, isNot(contains('loginState')));
    expect(
      (await send(
        'POST',
        '/manage/lan-mesh/save',
        body: jsonEncode({'modules': 'history', 'enabled': 'true'}),
      )).status,
      HttpStatus.ok,
    );
    expect(controller.lastAction, contains('loginState'));
    expect(controller.lastAction, contains('managementEnabled: true'));
    expect(
      (await send('POST', '/manage/lan-mesh/leave', body: '{')).status,
      HttpStatus.badRequest,
    );
    expect(
      (await send(
        'POST',
        '/manage/lan-mesh/leave',
        body: '{}',
        type: 'text/plain',
      )).status,
      HttpStatus.badRequest,
    );
    expect(
      (await send(
        'POST',
        '/manage/lan-mesh/leave',
        body: jsonEncode({'inviteKey': 'x' * 17000}),
      )).status,
      HttpStatus.badRequest,
    );
    expect(
      (await send(
        'GET',
        '/manage/lan-mesh',
        host: 'evil.example',
        sourceOrigin: 'http://evil.example',
      )).status,
      HttpStatus.forbidden,
    );
    expect(
      (await send('GET', '/manage/lan-mesh?inviteKey=never-in-url')).status,
      HttpStatus.badRequest,
    );
    final invite = await send('POST', '/manage/lan-mesh/invite', body: '{}');
    expect(invite.status, HttpStatus.ok);
    expect(invite.body, contains('inviteKey'));
  });
}
