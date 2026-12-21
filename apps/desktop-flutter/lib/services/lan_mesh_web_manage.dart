import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'lan_mesh_http_server.dart';

final class LanMeshManageResponse {
  const LanMeshManageResponse({
    required this.status,
    required this.body,
    this.contentType = 'application/json; charset=utf-8',
    this.headers = const {},
  });
  final int status;
  final String body;
  final String contentType;
  final Map<String, String> headers;
  Map<String, Object?>? get json {
    try {
      final value = jsonDecode(body);
      return value is Map<String, Object?> ? value : null;
    } catch (_) {
      return null;
    }
  }
}

/// Native controls behind the desktop browser manage page.
abstract interface class LanMeshManageController {
  Map<String, Object?> snapshot();
  Future<Map<String, Object?>> invite();
  Future<Map<String, Object?>> action(String action, Map<String, String> form);
}

/// Browser-facing LAN sharing routes with the same private-LAN boundary as Android.
final class LanMeshWebManage {
  LanMeshWebManage({
    required this.controller,
    this.allowLoopback = false,
    this.accessCode,
  });
  final LanMeshManageController controller;
  final bool allowLoopback;
  final String? accessCode;
  static const _actions = {
    'invite',
    'create',
    'join',
    'save',
    'sync',
    'peer',
    'rotate',
    'leave',
  };
  static const _proxyHeaders = {
    'forwarded',
    'x-forwarded-for',
    'x-forwarded-host',
    'x-forwarded-proto',
    'x-forwarded-port',
    'x-real-ip',
    'via',
    'proxy-connection',
  };
  static const _sensitiveKeys = {
    'invitekey',
    'joinuri',
    'qrpayload',
    'secret',
    'groupsecret',
    'groupkey',
    'key',
    'accesscode',
    'admincode',
    'password',
    'token',
    'credential',
    'authorization',
  };
  static const _timeout = Duration(seconds: 5);
  int _inFlight = 0;

  String manageHtml() => _manageHtml;

  /// Delegation seam for SyncServer: returns false outside `/manage*`.
  Future<bool> tryHandle(HttpRequest request) async {
    final path = request.uri.path;
    if (path != '/manage.html' &&
        path != '/manage' &&
        !path.startsWith('/manage/lan-mesh')) {
      return false;
    }
    final remote = request.connectionInfo?.remoteAddress;
    final headers = <String, String>{};
    request.headers.forEach((name, values) {
      headers[name.toLowerCase()] = values.join(',');
    });
    LanMeshManageResponse response;
    final gate = _gate(
      request.method,
      path,
      headers,
      remote?.address ?? '',
      request.uri.queryParameters,
    );
    final host = Uri.tryParse('http://${headers['host'] ?? ''}');
    final localPort = request.connectionInfo?.localPort;
    final hostIp = host == null ? null : InternetAddress.tryParse(host.host);
    final hostMatches =
        !path.startsWith('/manage/lan-mesh') ||
        host != null &&
            hostIp != null &&
            localPort != null &&
            host.port == localPort &&
            isPrivateMeshAddress(hostIp, allowLoopback: allowLoopback);
    final admitted = gate == null && hostMatches && _inFlight < 4;
    if (admitted) _inFlight++;
    try {
      if (gate != null) {
        response = gate;
      } else if (!hostMatches) {
        response = _error(HttpStatus.forbidden, '管理访问验证失败');
      } else if (!admitted) {
        response = _error(
          HttpStatus.serviceUnavailable,
          'Management service is busy',
        );
      } else {
        final body = request.method == 'POST'
            ? await _readForm(request).timeout(_timeout)
            : const <String, String>{};
        response = await handle(
          request.method,
          path,
          headers,
          remote?.address ?? '',
          form: body,
          query: request.uri.queryParameters,
        ).timeout(_timeout);
      }
    } catch (_) {
      response = _error(HttpStatus.badRequest, '管理请求无效');
    } finally {
      if (admitted) _inFlight--;
    }
    final output = request.response;
    output.statusCode = response.status;
    output.headers.set(HttpHeaders.contentTypeHeader, response.contentType);
    output.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    output.headers.set('x-content-type-options', 'nosniff');
    output.headers.set('x-frame-options', 'DENY');
    output.headers.set('referrer-policy', 'no-referrer');
    output.headers.set(
      'content-security-policy',
      "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
    );
    for (final entry in response.headers.entries) {
      output.headers.set(entry.key, entry.value);
    }
    final bytes = utf8.encode(response.body);
    output.contentLength = bytes.length;
    output.add(bytes);
    await output.close().timeout(_timeout);
    return true;
  }

  Future<LanMeshManageResponse> handle(
    String method,
    String path,
    Map<String, String> headers,
    String remoteIp, {
    Map<String, String> form = const {},
    Map<String, String> query = const {},
  }) async {
    final gate = _gate(method, path, headers, remoteIp, query);
    if (gate != null) return gate;
    if (path == '/manage.html' || path == '/manage') {
      return LanMeshManageResponse(
        status: HttpStatus.ok,
        body: manageHtml(),
        contentType: 'text/html; charset=utf-8',
        headers: const {HttpHeaders.cacheControlHeader: 'no-store'},
      );
    }
    if (path == '/manage/lan-mesh') {
      return _json(HttpStatus.ok, _redact(controller.snapshot()));
    }
    final action = path.substring('/manage/lan-mesh/'.length);
    try {
      if (form.length > 16 ||
          form.entries.any(
            (row) => row.key.length > 128 || row.value.length > 8192,
          )) {
        return _error(HttpStatus.badRequest, '参数无效');
      }
      if (action == 'invite') {
        return _json(HttpStatus.ok, await controller.invite());
      }
      final safe = Map<String, String>.from(form);
      if (action == 'save') {
        if (form.keys.any(
          (key) => !const {'enabled', 'modules', 'groupName'}.contains(key),
        )) {
          return _error(HttpStatus.badRequest, '参数无效');
        }
        final requested = (form['modules'] ?? '')
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet();
        if (requested.contains('loginState')) {
          return _error(HttpStatus.forbidden, '登录状态不能通过此页面管理');
        }
        final current = controller.snapshot()['modules'];
        if (current is List && current.contains('loginState')) {
          requested.add('loginState');
        }
        safe['modules'] = requested.join(',');
        safe['managementEnabled'] =
            controller.snapshot()['managementEnabled'] == true
            ? 'true'
            : 'false';
      }
      return _json(
        HttpStatus.ok,
        _redact(await controller.action(action, safe)),
      );
    } catch (_) {
      return _error(HttpStatus.badRequest, '管理操作失败，请检查输入或在本机应用中重试');
    }
  }

  LanMeshManageResponse? _gate(
    String method,
    String path,
    Map<String, String> headers,
    String remoteIp,
    Map<String, String> query,
  ) {
    final ip = InternetAddress.tryParse(remoteIp);
    if (ip == null || !isPrivateMeshAddress(ip, allowLoopback: allowLoopback)) {
      return _error(HttpStatus.forbidden, '仅允许局域网内访问');
    }
    for (final name in headers.keys) {
      if (_proxyHeaders.contains(name.toLowerCase())) {
        return _error(HttpStatus.forbidden, '不允许通过代理访问管理页');
      }
    }
    if (path == '/manage.html' || path == '/manage') {
      if (method != 'GET') {
        return _error(HttpStatus.methodNotAllowed, '此页面仅接受 GET 请求');
      }
      return null;
    }
    if (!path.startsWith('/manage/lan-mesh')) {
      return _error(HttpStatus.notFound, '未找到管理接口');
    }
    if (!_sameOrigin(headers, method) || !_authorized(headers)) {
      return _error(HttpStatus.forbidden, '管理访问验证失败');
    }
    if (query.isNotEmpty || path.contains('?')) {
      return _error(HttpStatus.badRequest, '管理参数不能放在网址中');
    }
    if (path == '/manage/lan-mesh') {
      if (method != 'GET') {
        return _error(HttpStatus.methodNotAllowed, '此页面仅接受 GET 请求');
      }
      return null;
    }
    if (!path.startsWith('/manage/lan-mesh/')) {
      return _error(HttpStatus.notFound, '未找到管理接口');
    }
    final action = path.substring('/manage/lan-mesh/'.length);
    if (!_actions.contains(action)) {
      return _error(HttpStatus.notFound, '未找到管理操作');
    }
    if (method != 'POST') {
      return _error(HttpStatus.methodNotAllowed, '此操作仅接受 POST 请求');
    }
    return null;
  }

  Future<Map<String, String>> _readForm(HttpRequest request) async {
    final contentType = request.headers.contentType;
    const limit = 16 * 1024;
    if (request.headers.chunkedTransferEncoding ||
        request.contentLength < 0 ||
        request.contentLength > limit) {
      throw const FormatException('Request body is too large');
    }
    final bytes = <int>[];
    final iterator = StreamIterator<List<int>>(request);
    try {
      while (await iterator.moveNext().timeout(_timeout)) {
        final chunk = iterator.current;
        if (bytes.length + chunk.length > limit) {
          throw const FormatException('Request body is too large');
        }
        bytes.addAll(chunk);
      }
    } finally {
      await iterator.cancel();
    }
    if (bytes.length != request.contentLength) {
      throw const FormatException('Invalid request body');
    }
    if (bytes.isEmpty) return const {};
    final text = utf8.decode(bytes, allowMalformed: false);
    if (contentType?.mimeType == 'application/json') {
      final decoded = jsonDecode(text);
      if (decoded is! Map || decoded.length > 32) {
        throw const FormatException('Expected a bounded JSON object');
      }
      final out = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String ||
            entry.value is! String ||
            (entry.key as String).length > 128 ||
            (entry.value as String).length > 8192) {
          throw const FormatException('Invalid field');
        }
        out[entry.key as String] = entry.value as String;
      }
      return out;
    }
    if (contentType?.mimeType != 'application/x-www-form-urlencoded') {
      throw const FormatException('Unsupported content type');
    }
    final out = Uri.splitQueryString(text, encoding: utf8);
    if (out.length > 32 ||
        out.entries.any(
          (entry) => entry.key.length > 128 || entry.value.length > 8192,
        )) {
      throw const FormatException('Invalid fields');
    }
    return out;
  }

  bool _authorized(Map<String, String> headers) {
    final expected = accessCode;
    final supplied = headers['x-mesh-admin'];
    if (expected == null ||
        expected.isEmpty ||
        expected.length > 256 ||
        supplied == null ||
        supplied.length > 256 ||
        expected.length != supplied.length) {
      return false;
    }
    var mismatch = 0;
    for (var i = 0; i < expected.length; i++) {
      mismatch |= expected.codeUnitAt(i) ^ supplied.codeUnitAt(i);
    }
    return mismatch == 0;
  }

  bool _sameOrigin(Map<String, String> headers, String method) {
    final rawHost = headers['host'];
    if (rawHost == null ||
        rawHost.isEmpty ||
        rawHost.contains(',') ||
        rawHost.contains('@')) {
      return false;
    }
    final target = Uri.tryParse('http://$rawHost');
    if (target == null ||
        !target.hasAuthority ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        target.path.isNotEmpty ||
        target.hasQuery ||
        target.hasFragment) {
      return false;
    }
    final address = InternetAddress.tryParse(target.host);
    if (address == null ||
        !isPrivateMeshAddress(address, allowLoopback: allowLoopback)) {
      return false;
    }
    final rawOrigin = headers['origin'];
    if (rawOrigin == null) {
      return method == 'GET' && headers['sec-fetch-site'] == 'same-origin';
    }
    final origin = Uri.tryParse(rawOrigin);
    if (origin == null ||
        !origin.hasAuthority ||
        origin.userInfo.isNotEmpty ||
        origin.path.isNotEmpty ||
        origin.query.isNotEmpty ||
        origin.fragment.isNotEmpty ||
        origin.scheme != 'http') {
      return false;
    }
    return origin.host.toLowerCase() == target.host.toLowerCase() &&
        origin.port == target.port;
  }

  static Map<String, Object?> _redact(Map<String, Object?> input) {
    final result = <String, Object?>{};
    for (final entry in input.entries) {
      if (_sensitiveKeys.contains(entry.key.toLowerCase())) continue;
      final value = entry.value;
      if (value is Map) {
        result[entry.key] = _redact(value.map((k, v) => MapEntry('$k', v)));
      } else if (value is List) {
        result[entry.key] = [
          for (final item in value)
            if (entry.key == 'modules' || entry.key == 'availableModules'
                ? item != 'loginState'
                : true)
              if (item is Map)
                _redact(item.map((k, v) => MapEntry('$k', v)))
              else
                item,
        ];
      } else {
        result[entry.key] = value;
      }
    }
    return result;
  }

  static LanMeshManageResponse _json(int status, Map<String, Object?> body) =>
      LanMeshManageResponse(
        status: status,
        body: jsonEncode(body),
        headers: const {HttpHeaders.cacheControlHeader: 'no-store'},
      );
  static LanMeshManageResponse _error(int status, String message) =>
      _json(status, {'error': message});
}

const _manageHtml = r'''<!doctype html>
<html lang='zh-CN'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><meta name='color-scheme' content='light'>
<title>WebHTV · 局域网共享</title><style>
*{box-sizing:border-box}body{margin:0;min-height:100vh;padding:28px 16px 54px;background:radial-gradient(ellipse at 50% -15%,#d9e9ff 0,transparent 56%),#edf2f8;color:#172235;font-family:Inter,ui-sans-serif,system-ui,-apple-system,'Segoe UI',sans-serif}.shell{max-width:780px;margin:auto}.brand{display:flex;align-items:center;gap:13px;margin-bottom:22px}.mark{display:grid;place-items:center;width:42px;height:42px;border-radius:14px;background:#174ea6;color:#fff;font-size:20px;font-weight:750;box-shadow:0 8px 20px #174ea633}.eyebrow{margin:0;color:#426189;font-size:.73rem;font-weight:750;letter-spacing:.14em}.brand h1{margin:3px 0 0;font-size:1.55rem;letter-spacing:-.025em}.intro{margin:0 0 18px;color:#50647f;line-height:1.6}.card{margin:14px 0;padding:19px;border:1px solid #d8e1ed;border-radius:17px;background:#fff;box-shadow:0 7px 24px #203c5e0a}.card h2{margin:0 0 13px;font-size:1.02rem}.row{display:flex;gap:10px;align-items:end;flex-wrap:wrap}.field{flex:1 1 190px;min-width:0}label{display:block;margin:0 0 6px;color:#344966;font-size:.86rem;font-weight:650}input{width:100%;min-height:44px;padding:10px 12px;border:1px solid #c7d3e2;border-radius:10px;background:#fff;color:#172235;font:inherit}input:focus-visible,button:focus-visible{outline:3px solid #89b8ff;outline-offset:2px}button{min-height:44px;padding:10px 14px;border:1px solid #b9c9dc;border-radius:10px;background:#fff;color:#203854;font:inherit;font-weight:650;cursor:pointer;transition:background .16s ease,border-color .16s ease,transform .16s ease}button:hover{background:#f2f7ff;border-color:#8faed2}button:active{transform:translateY(1px)}button.primary{border-color:#174ea6;background:#174ea6;color:#fff}button.primary:hover{background:#103f8e}button.danger{border-color:#e8c7c5;color:#982d27}.hint,footer{color:#687b93;font-size:.82rem;line-height:1.5}.hint{margin:9px 0 0}.status{min-height:46px;padding:12px 14px;border-radius:11px;background:#f3f7fc;color:#344966;white-space:pre-wrap;overflow-wrap:anywhere}.status[data-error=true]{background:#fff1f0;color:#8c2924}.status[data-good=true]{background:#edf8f1;color:#24633c}.modules{display:grid;grid-template-columns:repeat(auto-fit,minmax(165px,1fr));gap:7px;margin:13px 0}.module{display:flex;gap:9px;align-items:center;min-height:42px;padding:8px 10px;border:1px solid #e0e7f0;border-radius:10px;color:#344966;font-size:.9rem}.module input,.check input{width:18px;height:18px;min-height:0;margin:0;accent-color:#174ea6}.check{display:flex;align-items:center;gap:9px;min-height:42px;margin:5px 0 13px}.actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:13px}.actions button{flex:1 1 126px}.output{margin:12px 0 0;padding:12px;border-radius:10px;background:#f5f7fa;color:#2c415d;white-space:pre-wrap;overflow-wrap:anywhere;font:.82rem/1.5 ui-monospace,SFMono-Regular,Consolas,monospace}footer{padding:8px 2px}@media(max-width:520px){body{padding:19px 12px 40px}.card{padding:15px;border-radius:14px}.brand h1{font-size:1.35rem}.row>button{width:100%}}@media(prefers-reduced-motion:reduce){button{transition:none}}
</style></head><body><main class='shell' id='lanMesh'>
<header class='brand'><div class='mark' aria-hidden='true'>W</div><h1>局域网共享管理</h1></header>
<p class='intro'>管理可信设备之间的共享组、临时邀请和同步范围。只有启用后台同步时，本机才会持续提供网格服务。</p>
<section class='card' aria-labelledby='authTitle'><h2 id='authTitle'>本机管理验证</h2><div class='row'><div class='field'><label for='accessCode'>桌面应用中的临时访问码</label><input id='accessCode' type='password' autocomplete='off' spellcheck='false' placeholder='输入临时访问码'></div><button id='unlock' class='primary' type='button'>连接管理页</button></div><p class='hint'>访问码仅保存在当前页面内存中，经 x-mesh-admin 请求头发送；不会进入网址、请求正文或浏览器存储。</p></section>
<section class='card' aria-labelledby='statusTitle'><h2 id='statusTitle'>当前状态</h2><div id='state' class='status' role='status' aria-live='polite'>请输入访问码后连接。</div></section>
<section class='card' aria-labelledby='groupTitle'><h2 id='groupTitle'>共享组</h2><div class='row'><div class='field'><label for='name'>共享组名称</label><input id='name' maxlength='128' autocomplete='off' placeholder='例如：客厅设备'></div><div class='field'><label for='key'>加入密钥</label><input id='key' type='password' maxlength='43' autocomplete='off' spellcheck='false' placeholder='粘贴 43 位邀请密钥'></div></div><div class='actions'><button id='create' class='primary' type='button'>创建共享组</button><button id='join' type='button'>使用密钥加入</button><button id='invite' type='button'>生成邀请</button><button id='rotate' type='button'>轮换邀请密钥</button><button id='sync' type='button'>立即同步</button><button id='leave' class='danger' type='button'>退出共享组</button></div><pre id='out' class='output' aria-live='polite'></pre></section>
<section class='card' aria-labelledby='peerTitle'><h2 id='peerTitle'>手动连接设备</h2><div class='row'><div class='field'><label for='host'>局域网 IP 地址</label><input id='host' inputmode='decimal' autocomplete='off' placeholder='192.168.1.20'></div><div class='field'><label for='port'>端口</label><input id='port' inputmode='numeric' type='number' min='1' max='65535' placeholder='9978'></div><button id='peer' type='button'>同步设备</button></div></section>
<section class='card' aria-labelledby='optionsTitle'><h2 id='optionsTitle'>后台同步设置</h2><label class='check'><input type='checkbox' id='enabled'> 启用后台同步服务</label><div id='modules' class='modules' aria-label='同步模块'></div><button id='save' class='primary' type='button'>保存同步范围</button><p class='hint'>登录状态属于本机敏感配置，不会通过网页管理；如需调整，请在桌面应用中操作。</p></section>
<footer>管理接口只接受同一私有局域网中的同源请求，并要求桌面应用提供临时访问码。请不要将访问码或邀请密钥分享给不可信设备。</footer></main>
<script>
const $=id=>document.getElementById(id);let adminCode='';const out=v=>$('out').textContent=typeof v==='string'?v:JSON.stringify(v,null,2);
function status(text,error=false,good=false){$('state').textContent=text;$('state').dataset.error=String(error);$('state').dataset.good=String(good)}
async function api(path,body){if(!adminCode)throw Error('请先输入本机临时访问码');const post=body!==undefined;const headers={'x-mesh-admin':adminCode};if(post)headers['content-type']='application/json';const r=await fetch('/manage/lan-mesh'+path,{method:post?'POST':'GET',headers,body:post?JSON.stringify(body):undefined,credentials:'omit',cache:'no-store',redirect:'error'});let value;try{value=await r.json()}catch(_){throw Error('管理服务响应无效')}if(!r.ok)throw Error(value.error||'管理操作失败');return value}
async function refresh(){try{const s=await api('');$('enabled').checked=!!s.enabled;$('name').value=s.groupName||'';status((s.enabled?'后台同步已启用':'后台同步未启用')+' · '+(s.groupName||'尚未加入共享组')+'\n'+(Array.isArray(s.peers)?s.peers.length:0)+' 个已知设备');const moduleLabels={config:'配置',history:'播放记录',keep:'收藏夹',tracks:'追剧',devices:'设备',search:'搜索',webHome:'首页',settings:'设置',spider:'爬虫',remoteRelay:'远程中继',mpvConfig:'播放器配置',wallpaper:'壁纸',loginState:'登录状态'};const mods=$('modules');mods.replaceChildren();for(const m of (s.availableModules||s.modules||[])){if(typeof m!=='string'||m==='loginState')continue;const label=document.createElement('label');label.className='module';const input=document.createElement('input');input.type='checkbox';input.name='module';input.value=m;input.checked=Array.isArray(s.modules)&&s.modules.includes(m);const text=document.createElement('span');text.textContent=moduleLabels[m]||m;label.append(input,text);mods.append(label)}}catch(e){status(String(e),true)}}
async function action(path,body,refreshAfter=true){try{const value=await api(path,body);out(value);status('操作已完成。',false,true);if(refreshAfter)await refresh()}catch(e){out(String(e));status(String(e),true)}}
$('unlock').addEventListener('click',()=>{adminCode=$('accessCode').value.trim();refresh()});$('accessCode').addEventListener('keydown',e=>{if(e.key==='Enter')$('unlock').click()});
$('create').addEventListener('click',()=>action('/create',{groupName:$('name').value}));$('join').addEventListener('click',()=>action('/join',{inviteKey:$('key').value,groupName:$('name').value}));$('invite').addEventListener('click',()=>action('/invite',{} ,false));$('rotate').addEventListener('click',()=>{if(confirm('轮换密钥会使此前邀请失效。继续吗？'))action('/rotate',{})});$('sync').addEventListener('click',()=>action('/sync',{}));$('leave').addEventListener('click',()=>{if(confirm('确定退出当前共享组？'))action('/leave',{})});
$('peer').addEventListener('click',()=>action('/peer',{host:$('host').value.trim(),port:$('port').value.trim()}));$('save').addEventListener('click',()=>action('/save',{enabled:String($('enabled').checked),groupName:$('name').value,modules:[...document.querySelectorAll('#modules input:checked')].map(input=>input.value).join(',')}));
if(new URLSearchParams(location.search).get('view')==='lanMesh')$('lanMesh').scrollIntoView();
</script></body></html>''';
