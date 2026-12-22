import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/lan_mesh.dart';

const meshPortableModules = <MeshModule>{
  MeshModule.config,
  MeshModule.tracks,
  MeshModule.devices,
  MeshModule.search,
  MeshModule.webHome,
  MeshModule.settings,
  MeshModule.spider,
  MeshModule.loginState,
  MeshModule.wallpaper,
};
const meshPortableMaxObject = 256 * 1024;

/// A validated desktop-safe projection, not permission to execute or activate it.
final class MeshPortableRecord {
  MeshPortableRecord(this.key, this.module, List<int> bytes)
    : bytes = Uint8List.fromList(bytes);
  final String key;
  final MeshModule module;
  final Uint8List bytes;
  bool get sensitive => module == MeshModule.loginState;
}

/// Android WebDavDataCodec.identity: exact compact JSON array, then SHA-256.
String meshPortableKey(
  String kind,
  Map<String, Object?> row, {
  Map<String, Object?>? source,
}) {
  final parts = <Object?>[kind];
  if (source != null) {
    parts.add({
      'type': source['type'],
      'identity': _text(source['syncIdentity']).isEmpty
          ? source['url']
          : source['syncIdentity'],
    });
  }
  switch (kind) {
    case 'Config':
      parts.addAll([
        _text(row['syncIdentity']).isEmpty ? row['url'] : row['syncIdentity'],
        row['type'],
      ]);
    case 'Track':
      parts.addAll([row['key'], row['type']]);
    case 'Device':
      parts.addAll([row['uuid'], row['name']]);
    case 'pref':
      parts.add(row['name']);
    default:
      throw const FormatException('Unsupported portable kind');
  }
  final prefix = kind == 'pref' ? 'pref/' : 'db/${kind.toLowerCase()}/';
  return '$prefix${sha256.convert(utf8.encode(jsonEncode(parts)))}';
}

/// Does not resolve DNS, open paths, fetch URLs, inspect active credentials, or run code.
MeshPortableRecord? meshPortableProject(
  String key,
  MeshModule module,
  List<int> input,
) {
  if (!meshPortableModules.contains(module) ||
      input.isEmpty ||
      input.length > meshPortableMaxObject) {
    return null;
  }
  try {
    if (module == MeshModule.wallpaper) {
      if (!RegExp(r'^file/wallpaper/wallpaper_[A-Za-z0-9_-]{1,64}$')
              .hasMatch(key) ||
          !_png(input)) {
        return null;
      }
      return MeshPortableRecord(key, module, input);
    }
    final raw = jsonDecode(utf8.decode(input));
    if (raw is! Map<String, dynamic> ||
        !_keys(raw, {'kind', 'row'}, {'source', 'cidSuffix'})) {
      return null;
    }
    final kind = raw['kind'], r = raw['row'];
    if (kind is! String || r is! Map<String, dynamic>) return null;
    final row = Map<String, Object?>.from(r);
    Map<String, Object?>? source;
    if (raw.containsKey('source')) {
      if (kind != 'Track' || raw['source'] is! Map<String, dynamic>) {
        return null;
      }
      source = Map<String, Object?>.from(raw['source'] as Map);
      if (!_source(source)) return null;
    }
    if (raw.containsKey('cidSuffix') &&
        (kind != 'Track' || source == null || raw['cidSuffix'] != true)) {
      return null;
    }
    if (meshPortableKey(kind, row, source: source) != key) return null;
    Map<String, Object?>? safe;
    switch (kind) {
      case 'Config':
        if (module != MeshModule.config ||
            !_keys(row, {
              'type',
              'time',
              'url',
              'json',
              'name',
              'logo',
              'home',
              'parse',
              'syncIdentity',
              'syncAddressAliasesJson',
            })) {
          return null;
        }
        if (!_integer(row['type'], 0, 1) ||
            !_integer(row['time'], 0, 9007199254740991) ||
            !meshPortablePublicUrl(row['url']) ||
            !_nullableText(row['name'], 160) ||
            !_nullableText(row['syncIdentity'], 256)) {
          return null;
        }
        safe = {
          ...row,
          'json': null,
          'logo': null,
          'home': null,
          'parse': null,
          'syncAddressAliasesJson': '[]',
        };
      case 'Track':
        if (module != MeshModule.tracks ||
            !_keys(row, {'type', 'key', 'name', 'format', 'selected'}) ||
            !_integer(row['type'], 1, 3) ||
            !_plain(row['key'], 2048) ||
            !_nullableText(row['name'], 256) ||
            !_nullableText(row['format'], 256) ||
            !_integer(row['selected'], 0, 1)) {
          return null;
        }
        safe = row;
      case 'Device':
        if (module != MeshModule.devices ||
            !_keys(row, {'uuid', 'name', 'ip', 'type'}) ||
            !_deviceUuid(row['uuid']) ||
            !_plain(row['name'], 128) ||
            !_integer(row['type'], 0, 16)) {
          return null;
        }
        final ip = row['ip'] is String
            ? InternetAddress.tryParse(row['ip'] as String)
            : null;
        if (ip == null || !_private(ip)) return null;
        safe = row;
      case 'pref':
        if (source != null ||
            !_keys(row, {'name', 'type', 'value'}) ||
            row['name'] is! String) {
          return null;
        }
        safe = _preference(module, row);
      default:
        return null;
    }
    if (safe == null) return null;
    return MeshPortableRecord(
      key,
      module,
      utf8.encode(
        jsonEncode({
          'kind': kind,
          'row': safe,
          'source': ?source,
          if (raw['cidSuffix'] == true) 'cidSuffix': true,
        }),
      ),
    );
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  } on TypeError {
    return null;
  }
}

Map<String, Object?>? _preference(MeshModule module, Map<String, Object?> row) {
  final name = row['name'], type = row['type'], value = row['value'];
  switch (module) {
    case MeshModule.settings:
      if (name == 'theme_mode' && type == 'int' && _integer(value, -1, 1)) {
        return row;
      }
      if (name == 'global_history_mode' &&
          type == 'int' &&
          _integer(value, 0, 1)) {
        return row;
      }
      if (name == 'history_aggregation_by_tmdb' &&
          type == 'boolean' &&
          value is bool) {
        return row;
      }
    case MeshModule.search:
      if (name != 'keyword' ||
          type != 'string' ||
          value is! String ||
          value.length > 8192) {
        return null;
      }
      final words = jsonDecode(value);
      if (words is! List ||
          words.length > 100 ||
          words.any((word) => !_plain(word, 256))) {
        return null;
      }
      final unique = <String>{for (final word in words) (word as String).trim()}
          .take(10)
          .toList();
      return {...row, 'value': jsonEncode(unique)};
    case MeshModule.webHome:
      if (name == 'web_home_extension' && type == 'boolean' && value is bool) {
        return row;
      }
    case MeshModule.spider:
      // Android classifies these pre-existing scalar prefs as SPIDER, not SETTINGS.
      if (name == 'search_similarity' &&
          type == 'int' &&
          _integer(value, 0, 100)) {
        return row;
      }
      if (name == 'search_thread' && type == 'int' && _integer(value, 1, 100)) {
        return row;
      }
    case MeshModule.loginState:
      // Only known learning metadata. No token records, accounts, arbitrary file contents or paths to open.
      if (name != 'login_state_snapshot' ||
          type != 'string' ||
          value is! String ||
          value.length > 16384) {
        return null;
      }
      final snapshot = jsonDecode(value);
      if (snapshot is! Map<String, dynamic> ||
          !_keys(snapshot, {'entries'}) ||
          snapshot['entries'] is! List) {
        return null;
      }
      final entries = snapshot['entries'] as List;
      if (entries.length > 64) return null;
      for (final item in entries) {
        if (item is! Map<String, dynamic> ||
            !_keys(item, {'path', 'size', 'modified'}) ||
            !_portableLoginPath(item['path']) ||
            !_integer(item['size'], 0, 1048576) ||
            !_integer(item['modified'], 0, 9007199254740991)) {
          return null;
        }
      }
      return row;
    default:
      return null;
  }
  return null;
}

bool meshPortablePublicUrl(Object? raw) {
  if (raw is! String ||
      raw.length > 2048 ||
      raw.contains('\\') ||
      raw.contains('%') ||
      raw.contains(RegExp(r'[\x00-\x20\x7f]'))) {
    return false;
  }
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      !['http', 'https'].contains(uri.scheme) ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.host.isEmpty ||
      uri.port < 1 ||
      uri.port > 65535) {
    return false;
  }
  final path = uri.path.toLowerCase().replaceAll(RegExp(r'/+'), '/');
  if (const [
        '/home/',
        '/users/',
        '/private/',
        '/var/',
        '/tmp/',
        '/mnt/',
        '/etc/',
      ].any(path.startsWith) ||
      uri.pathSegments.any((part) => part == '..' || part == '.')) {
    return false;
  }
  final host = uri.host.toLowerCase();
  final ip = InternetAddress.tryParse(host);
  if (ip != null) {
    if (ip.type != InternetAddressType.IPv4) return false;
    final b = ip.rawAddress;
    return !_private(ip) &&
        b[0] != 0 &&
        b[0] != 127 &&
        b[0] < 224 &&
        !(b[0] == 169 && b[1] == 254) &&
        !(b[0] == 100 && b[1] >= 64 && b[1] <= 127) &&
        !(b[0] == 192 && b[1] == 0) &&
        !(b[0] == 198 && (b[1] == 18 || b[1] == 19));
  }
  if (!host.contains('.') ||
      host.endsWith('.') ||
      host.endsWith('.local') ||
      host.endsWith('.localhost') ||
      host.endsWith('.internal') ||
      host.endsWith('.home') ||
      host.endsWith('.lan')) {
    return false;
  }
  if (RegExp(r'^[0-9.]+$').hasMatch(host) || host.startsWith('0x')) {
    return false;
  }
  return host
      .split('.')
      .every(
        (label) =>
            RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(label),
      );
}

bool _source(Map<String, Object?> s) =>
    _keys(s, {'url', 'type', 'syncIdentity', 'syncAddressAliasesJson'}) &&
    meshPortablePublicUrl(s['url']) &&
    _integer(s['type'], 0, 1) &&
    _nullableText(s['syncIdentity'], 256) &&
    s['syncAddressAliasesJson'] == '[]';
bool _keys(Map map, Set<String> required, [Set<String> optional = const {}]) =>
    map.keys.toSet().containsAll(required) &&
    map.keys.every((key) => required.contains(key) || optional.contains(key));
String _text(Object? value) => value is String ? value : '';
bool _plain(Object? value, int max) =>
    value is String &&
    value.trim().isNotEmpty &&
    value.length <= max &&
    !value.contains(RegExp(r'[\x00-\x1f\x7f]'));
bool _nullableText(Object? value, int max) =>
    value == null ||
    value is String &&
        value.length <= max &&
        !value.contains(RegExp(r'[\x00-\x1f\x7f]'));
bool _integer(Object? value, int min, int max) =>
    value is int && value >= min && value <= max;
bool _deviceUuid(Object? value) =>
    value is String &&
    (RegExp(r'^[0-9A-Fa-f]{16}$').hasMatch(value) ||
        RegExp(
          r'^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[1-8][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}$',
        ).hasMatch(value));
bool _private(InternetAddress ip) {
  final b = ip.rawAddress;
  return ip.type == InternetAddressType.IPv4 &&
      (b[0] == 10 ||
          b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
          b[0] == 192 && b[1] == 168);
}

bool _portableLoginPath(Object? value) {
  if (value is! String ||
      value.length > 160 ||
      !RegExp(
        r'^app/files/(?:[A-Za-z0-9_-]{1,40}/){0,2}[A-Za-z0-9_-]{1,64}\.(?:json|dat)$',
      ).hasMatch(value)) {
    return false;
  }
  final lower = value.toLowerCase();
  return ![
    'git',
    'token',
    'secret',
    'credential',
    'password',
    'account',
  ].any(lower.contains);
}

bool _png(List<int> raw) {
  if (raw.length < 57 || raw.length > meshPortableMaxObject) return false;
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  for (var i = 0; i < 8; i++) {
    if (raw[i] != signature[i]) return false;
  }
  final data = ByteData.sublistView(Uint8List.fromList(raw));
  var at = 8, parts = 0;
  var image = false;
  while (at + 12 <= raw.length) {
    final length = data.getUint32(at);
    if (length > meshPortableMaxObject || at + 12 + length > raw.length) {
      return false;
    }
    final kind = String.fromCharCodes(raw.sublist(at + 4, at + 8));
    if (parts == 0) {
      if (kind != 'IHDR' || length != 13) return false;
      final width = data.getUint32(at + 8), height = data.getUint32(at + 12);
      if (width == 0 ||
          height == 0 ||
          width > 2048 ||
          height > 2048 ||
          raw[at + 16] != 8 ||
          ![0, 2, 4, 6].contains(raw[at + 17]) ||
          raw[at + 18] != 0 ||
          raw[at + 19] != 0 ||
          raw[at + 20] != 0) {
        return false;
      }
    } else if (kind == 'IDAT') {
      image = true;
    } else if (kind == 'IEND') {
      return length == 0 && image && at + 12 == raw.length;
    } else {
      return false;
    }
    at += 12 + length;
    parts++;
    if (parts > 128) return false;
  }
  return false;
}
