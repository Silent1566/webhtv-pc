import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'lan_mesh.dart';

const _meshGroupPrefix = 'webhtv-lan-mesh-v1:passphrase:';
const _pbkdf2Iterations = 600000;

/// A group secret remains in memory here; callers persist it only through the
/// dedicated credential store and must wipe the returned copy when finished.
final class MeshGroup {
  MeshGroup._(this.groupName, Uint8List secret, {this.host, this.port})
    : _secret = Uint8List.fromList(secret);

  final String groupName;
  final Uint8List _secret;
  final String? host;
  final int? port;

  Uint8List get secret => Uint8List.fromList(_secret);
  String get inviteKey => base64Url.encode(_secret).replaceAll('=', '');
  String get groupId => meshGroupId(_secret);

  static MeshGroup create(String groupName) {
    final name = _validateName(groupName);
    final random = Random.secure();
    return MeshGroup._(name, Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))));
  }

  static MeshGroup fromPassphrase(String groupName, String passphrase) {
    final name = _validateName(groupName);
    if (passphrase.length < 8 || passphrase.length > 256) {
      throw const MeshException('共享组口令长度必须为 8 到 256 个字符');
    }
    final normalized = name.toLowerCase();
    final digest = sha256.convert(utf8.encode('$_meshGroupPrefix$normalized')).bytes;
    final secret = _pbkdf2(utf8.encode(passphrase), digest.sublist(0, 16), _pbkdf2Iterations, 32);
    return MeshGroup._(name, secret);
  }

  Uri joinUri({required String host, required int port}) {
    final address = _privateAddress(host);
    if (port < 1 || port > 65535) throw const MeshException('局域网端口无效');
    final endpoint = address.type == InternetAddressType.IPv6
        ? '[$host]:$port'
        : '$host:$port';
    return Uri(
      scheme: 'webhtv-mesh',
      host: 'join',
      queryParameters: {
        'v': '1',
        'g': inviteKey,
        'n': groupName,
        'h': endpoint,
      },
    );
  }

  static MeshGroup fromJoinUri(String raw) {
    try {
      final uri = Uri.parse(raw);
      if (uri.scheme != 'webhtv-mesh' ||
          uri.host != 'join' ||
          uri.path.isNotEmpty ||
          uri.fragment.isNotEmpty ||
          uri.queryParametersAll.keys.toSet().difference({'v', 'g', 'n', 'h'}).isNotEmpty ||
          uri.queryParametersAll.length != 4 ||
          uri.queryParametersAll.values.any((values) => values.length != 1) ||
          uri.queryParameters['v'] != '1') {
        throw const MeshException('共享组邀请链接无效');
      }
      final name = _validateName(uri.queryParameters['n'] ?? '');
      final secret = parseMeshInviteKey(uri.queryParameters['g'] ?? '');
      final endpoint = uri.queryParameters['h'] ?? '';
      final parsed = _parseEndpoint(endpoint);
      return MeshGroup._(name, secret, host: parsed.$1, port: parsed.$2);
    } on MeshException {
      rethrow;
    } catch (_) {
      throw const MeshException('共享组邀请链接无效');
    }
  }

  static String _validateName(String value) {
    final name = value.trim();
    if (name.isEmpty || name.length > 64 || utf8.encode(name).length > 64) {
      throw const MeshException('共享组名称必须为 1 到 64 个 UTF-8 字节');
    }
    return name;
  }
}

String meshGroupId(List<int> secret) => _deriveHex(secret, 'webhtv-lan-mesh-v1:group-id', 8);
Uint8List meshAuthKey(List<int> secret) => _derive(secret, 'webhtv-lan-mesh-v1:auth', 32);
Uint8List meshBeaconKey(List<int> secret) => _derive(secret, 'webhtv-lan-mesh-v1:beacon', 32);

Uint8List _derive(List<int> secret, String info, int length) {
  if (secret.length != 32) throw const MeshException('共享组密钥无效');
  final prk = Hmac(sha256, List<int>.filled(32, 0)).convert(secret).bytes;
  final context = utf8.encode(info);
  final output = <int>[];
  var previous = <int>[];
  for (var counter = 1; output.length < length; counter++) {
    previous = Hmac(sha256, prk).convert([...previous, ...context, counter]).bytes;
    output.addAll(previous);
  }
  return Uint8List.fromList(output.take(length).toList());
}

String _deriveHex(List<int> secret, String info, int length) =>
    _derive(secret, info, length).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Uint8List _pbkdf2(List<int> passphrase, List<int> salt, int iterations, int length) {
  final hmac = Hmac(sha256, passphrase);
  final block = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
  final result = List<int>.from(block);
  var previous = block;
  for (var iteration = 1; iteration < iterations; iteration++) {
    previous = hmac.convert(previous).bytes;
    for (var i = 0; i < result.length; i++) {
      result[i] ^= previous[i];
    }
  }
  return Uint8List.fromList(result.take(length).toList());
}

InternetAddress _privateAddress(String host) {
  final address = InternetAddress.tryParse(host);
  if (address == null || host.contains('%') || !_isPrivate(address)) {
    throw const MeshException('邀请链接只允许私网字面 IP');
  }
  return address;
}

bool _isPrivate(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    final a = bytes[0], b = bytes[1];
    return a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 169 && b == 254) ||
        a == 127;
  }
  return bytes.length == 16 &&
      ((bytes[0] & 0xfe) == 0xfc || bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 ||
          bytes[0] == 0 && bytes.skip(1).every((byte) => byte == 0));
}

(String, int) _parseEndpoint(String value) {
  final String host;
  final String portText;
  if (value.startsWith('[')) {
    final end = value.indexOf(']');
    if (end <= 1 || end + 1 >= value.length || value[end + 1] != ':') {
      throw const MeshException('邀请链接中的局域网地址无效');
    }
    host = value.substring(1, end);
    portText = value.substring(end + 2);
  } else {
    final colon = value.lastIndexOf(':');
    if (colon <= 0 || colon != value.indexOf(':')) {
      throw const MeshException('邀请链接中的局域网地址无效');
    }
    host = value.substring(0, colon);
    portText = value.substring(colon + 1);
  }
  final port = int.tryParse(portText);
  _privateAddress(host);
  if (port == null || port < 1 || port > 65535) {
    throw const MeshException('邀请链接中的局域网地址无效');
  }
  return (host, port);
}
