import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

typedef Persona = ({String id, String name});

/// Ephemeral, bound to one literal local origin. No app proxy, logs or storage.
final class CompanionClient {
  CompanionClient(String address, String token)
      : _base = _origin(address.trim()), _token = token.trim() {
    if(RegExp(r'[^!-~]').hasMatch(_token)) throw const FormatException('无效的令牌');
  }

  static const defaultAddress = 'http://127.0.0.1:8765';
  static const _timeout = Duration(seconds: 5);
  static const _sessions = '/api/v1/watch/sessions';
  final Uri _base;
  final String _token;

  static Uri _origin(String value) {
    if(RegExp(r'^http://(?:127(?:[.][0-9]{1,3}){3}|[[]::1[]])(?::[0-9]{1,5})?/?$').hasMatch(value)){
      final uri=Uri.tryParse(value);
      if(uri!=null && uri.port>0 && uri.port<=65535 && InternetAddress.tryParse(uri.host)?.isLoopback==true) return uri;
    }
    throw const FormatException('请填写数字环回地址，例如 http://127.0.0.1:8765');
  }

  Future<T> _request<T>(String path,Future<T> Function(HttpClientRequest) exchange,{bool post=false}) async {
    final http=HttpClient()..connectionTimeout=_timeout..findProxy=(_)=>'DIRECT';
    try {
      final request=await http.openUrl(post?'POST':'GET', _base.replace(path:path)).timeout(_timeout);
      request.followRedirects=false;
      if(_token.isNotEmpty) request.headers.set(HttpHeaders.authorizationHeader,'Bearer $_token');
      return await exchange(request).timeout(_timeout);
    } finally { http.close(force:true); }
  }

  Future<dynamic> _json(String path,[Map<String,Object?>? body])=>_request(path,(request) async {
    if(body!=null){request.headers.contentType=ContentType.json; request.write(jsonEncode(body));}
    final response=await request.close();
    if(response.statusCode<200 || response.statusCode>=300) throw const HttpException('影伴请求失败');
    final bytes=<int>[];
    await for(final chunk in response){
      if(bytes.length+chunk.length>1024*1024) throw const FormatException();
      bytes.addAll(chunk);
    }
    return jsonDecode(utf8.decode(bytes));
  },post:body!=null);

  Future<List<Persona>> personas() async {
    final list=await _json('/api/v1/personas') as List;
    return [for(final item in list) if(item case {'id':String id,'name':String name}) (id:id,name:name)];
  }

  Future<String> create(String persona,Map<String,Object?> media,String mode) async {
    final response=await _json(_sessions, {
      'persona_id':persona,'client_type':'webhtv_pc','media_ref':media,'proactive_mode':mode,
    });
    final id=response['id'] as String;
    if(!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id)) throw const FormatException();
    return id;
  }

  Future<void> end(String id,{required bool completed}) async {
    await _json('$_sessions/$id/end',{'status':completed?'completed':'abandoned'});
  }

  // WebSocket.connect follows HTTP redirects internally. Do the upgrade with the
  // same non-redirecting client as REST, then hand framing back to dart:io.
  Future<WebSocket> openRoom(String id)=>_request('/ws/v1/watch/room/$id',(request) async {
    final random=Random.secure();
    final key=base64Encode(List.generate(16,(_)=>random.nextInt(256)));
    request.headers
      ..set('Connection','Upgrade')
      ..set('Upgrade','websocket')
      ..set('Sec-WebSocket-Key',key)
      ..set('Sec-WebSocket-Version','13');
    final response=await request.close();
    final challenge=ascii.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11');
    if(response.statusCode!=HttpStatus.switchingProtocols ||
        response.headers.value('Upgrade')?.toLowerCase()!='websocket' ||
        response.headers.value('Sec-WebSocket-Accept')!=base64Encode(sha1.convert(challenge).bytes)){
      throw const WebSocketException('无法进入影伴房间');
    }
    return WebSocket.fromUpgradedSocket(await response.detachSocket(),serverSide:false)..pingInterval=const Duration(seconds:20);
  });
}
