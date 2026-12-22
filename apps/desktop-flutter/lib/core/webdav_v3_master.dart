import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:archive/archive.dart';

import 'webdav_crypto.dart';

const int webDavV3MaxItems = 24000;
const int webDavV3MaxVariants = 16;
const int webDavV3MaxActors = 32;
const int webDavV3MaxFileBytes = 512 * 1024 * 1024;
const int webDavV3MaxDataBytes = 8 * 1024 * 1024;
const int webDavV3MaxCaptureBytes = 1024 * 1024 * 1024;
const int webDavV3MaxInlineBytes = 8 * 1024;
const int webDavV3MaxInlineTotalBytes = 4 * 1024 * 1024;
const int webDavV3MaxManifestBytes = 16 * 1024 * 1024;
const int _maxJsonDepth = 64;
const int _maxJsonNodes = 1000000;
const int _maxLong = 0x7fffffffffffffff;
const String _format = 'webhtv-webdav-master';
const int _maxPackageRawBytes =
    webDavV3MaxCaptureBytes + webDavV3MaxItems * 192 + 1024 * 1024;
const int _maxSealedPackageBytes =
    36 +
    _maxPackageRawBytes +
    ((_maxPackageRawBytes + 65535) ~/ 65536 + 1) * 20;
final Random _v3SecureRandom = Random.secure();
final RegExp _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

enum WebDavV3Module {
  config,
  history,
  keep,
  tracks,
  devices,
  search,
  webHome,
  settings,
  spider,
  loginState,
  remoteRelay,
  mpvConfig,
  wallpaper,
}

extension WebDavV3ModuleWire on WebDavV3Module {
  String get id => switch (this) {
    WebDavV3Module.config => 'config',
    WebDavV3Module.history => 'history',
    WebDavV3Module.keep => 'keep',
    WebDavV3Module.tracks => 'tracks',
    WebDavV3Module.devices => 'devices',
    WebDavV3Module.search => 'search',
    WebDavV3Module.webHome => 'webHome',
    WebDavV3Module.settings => 'settings',
    WebDavV3Module.spider => 'spider',
    WebDavV3Module.loginState => 'loginState',
    WebDavV3Module.remoteRelay => 'remoteRelay',
    WebDavV3Module.mpvConfig => 'mpvConfig',
    WebDavV3Module.wallpaper => 'wallpaper',
  };
  bool get recordLike =>
      this == WebDavV3Module.history || this == WebDavV3Module.keep;
}

class WebDavV3Version {
  WebDavV3Version({
    required this.id,
    required Map<String, int> clock,
    required this.object,
    required List<int>? hash,
    required this.size,
    required this.modifiedAt,
    required this.file,
    List<int>? inline,
  }) : clock = Map.unmodifiable(Map<String, int>.of(clock)),
       hash = hash == null ? null : Uint8List.fromList(hash),
       inline = inline == null ? null : Uint8List.fromList(inline);
  final String id;
  final Map<String, int> clock;
  final String? object;
  final Uint8List? hash;
  final int size, modifiedAt;
  final bool file;
  final Uint8List? inline;
  bool get deleted => object == null;
}

class WebDavV3Entry {
  WebDavV3Entry({required this.module, required List<WebDavV3Version> versions})
    : versions = List.unmodifiable(versions);
  final WebDavV3Module module;
  final List<WebDavV3Version> versions;
}

class WebDavV3Package {
  WebDavV3Package({
    required this.id,
    required this.module,
    required List<int> hash,
    required this.size,
    required Set<String> members,
  }) : hash = Uint8List.fromList(hash),
       members = Set.unmodifiable(members);
  final String id;
  final WebDavV3Module module;
  final Uint8List hash;
  final int size;
  final Set<String> members;
}

class WebDavV3HistoryDeletion {
  const WebDavV3HistoryDeletion({
    required this.id,
    required this.sourceId,
    required this.configType,
    required this.scope,
    required this.historyKey,
    required this.siteKey,
    required this.vodId,
    required this.deletedAt,
  });
  final String id, sourceId, scope, historyKey, siteKey, vodId;
  final int configType, deletedAt;
}

class WebDavV3Master {
  WebDavV3Master({
    required this.generation,
    Map<String, WebDavV3Entry> entries = const {},
    Map<String, WebDavV3Package> packages = const {},
    Map<String, int> retired = const {},
    Map<String, WebDavV3HistoryDeletion> historyDeletes = const {},
  }) : entries = Map.unmodifiable(Map<String, WebDavV3Entry>.of(entries)),
       packages = Map.unmodifiable(Map<String, WebDavV3Package>.of(packages)),
       retired = Map.unmodifiable(Map<String, int>.of(retired)),
       historyDeletes = Map.unmodifiable(
         Map<String, WebDavV3HistoryDeletion>.of(historyDeletes),
       );
  final int generation;
  final Map<String, WebDavV3Entry> entries;
  final Map<String, WebDavV3Package> packages;
  final Map<String, int> retired;
  final Map<String, WebDavV3HistoryDeletion> historyDeletes;
}

class WebDavV3FetchedMaster {
  WebDavV3FetchedMaster({
    required List<int>? bytes,
    required this.etag,
    required this.exists,
  }) : bytes = bytes == null ? null : Uint8List.fromList(bytes);
  final Uint8List? bytes;
  final String? etag;
  final bool exists;
}

abstract interface class WebDavV3Remote {
  Future<WebDavV3FetchedMaster> fetchMaster(
    String namespace, {
    required int maxBytes,
  });
  Future<Uint8List?> fetchObject(String objectId, {required int maxBytes});
  Future<bool> putImmutableObject(
    String objectId,
    Uint8List bytes, {
    required int maxBytes,
  });
  Future<bool> publishMaster(
    String namespace,
    Uint8List bytes,
    WebDavV3FetchedMaster current, {
    required int maxBytes,
  });
}

/// Strict version-1 Android WebDAV master JSON codec.
abstract final class WebDavV3MasterCodec {
  static Uint8List encode(WebDavV3Master master) {
    _validate(master);
    final root = <String, Object?>{
      'entries': [
        for (final key in master.entries.keys.toList()..sort())
          _entryJson(key, master.entries[key]!),
      ],
      'format': _format,
      'generation': master.generation,
      'historyDeletes': [
        for (final id in master.historyDeletes.keys.toList()..sort())
          _deletionJson(master.historyDeletes[id]!),
      ],
      'packages': [
        for (final id in master.packages.keys.toList()..sort())
          _packageJson(master.packages[id]!),
      ],
      'retired': [
        for (final id in master.retired.keys.toList()..sort())
          {'id': id, 'retiredAt': master.retired[id]},
      ],
      'version': 1,
    };
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(root)));
    if (bytes.length > webDavV3MaxManifestBytes) {
      throw const FormatException('WebDAV master exceeds size limit');
    }
    _checkJsonBudget(utf8.decode(bytes));
    return bytes;
  }

  static WebDavV3Master decode(List<int> bytes) {
    if (bytes.length > webDavV3MaxManifestBytes) {
      throw const FormatException('WebDAV master exceeds size limit');
    }
    final text = utf8.decode(bytes);
    _checkJsonBudget(text);
    final rootValue = jsonDecode(text);
    if (rootValue is! Map) throw const FormatException('Invalid WebDAV master');
    final root = Map<String, Object?>.from(rootValue);
    _exact(root, const {
      'format',
      'version',
      'generation',
      'entries',
      'packages',
      'retired',
      'historyDeletes',
    });
    if (root['format'] != _format || _int(root['version']) != 1) {
      throw const FormatException('Unsupported WebDAV master');
    }
    final generation = _long(root['generation'], positive: true);
    final entries = <String, WebDavV3Entry>{};
    final packages = <String, WebDavV3Package>{};
    final retired = <String, int>{};
    final deletes = <String, WebDavV3HistoryDeletion>{};
    var inlineTotal = 0;
    final ids = <String>{};
    for (final raw in _list(root['entries'])) {
      final map = _map(raw);
      _exact(map, const {'key', 'module', 'versions'});
      final key = _string(map['key']);
      final module = _module(_string(map['module']));
      if (!_validKey(key) || !_canonical(key, module)) {
        throw const FormatException('Invalid WebDAV entry key');
      }
      final rawVersions = _list(map['versions']);
      if (rawVersions.isEmpty ||
          rawVersions.length > webDavV3MaxVariants ||
          module.recordLike && rawVersions.length != 1 ||
          entries.containsKey(key)) {
        throw const FormatException('Invalid WebDAV variants');
      }
      final versions = <WebDavV3Version>[];
      for (final rawVersion in rawVersions) {
        final item = _map(rawVersion);
        _exact(item, const {
          'id',
          'clock',
          'object',
          'hash',
          'size',
          'modifiedAt',
          'file',
          'inline',
        });
        final id = _string(item['id']);
        if (!_isUuid(id) || !ids.add(id)) {
          throw const FormatException('Invalid WebDAV version id');
        }
        final clockMap = _map(item['clock']);
        if (clockMap.isEmpty || clockMap.length > webDavV3MaxActors) {
          throw const FormatException('Invalid WebDAV clock');
        }
        final clock = <String, int>{};
        for (final part in clockMap.entries) {
          if (!_isUuid(part.key)) {
            throw const FormatException('Invalid WebDAV actor');
          }
          clock[part.key] = _long(part.value, positive: true);
        }
        final object = item['object'] == null ? null : _string(item['object']);
        final hashText = item['hash'] == null ? null : _string(item['hash']);
        final inlineText = item['inline'] == null
            ? null
            : _string(item['inline']);
        final file = _bool(item['file']);
        final size = _long(item['size']);
        final modifiedAt = _long(item['modifiedAt']);
        final hash = hashText == null ? null : _unhex(hashText);
        Uint8List? inline;
        if (object == null) {
          if (hash != null || size != 0 || file || inlineText != null) {
            throw const FormatException('Invalid WebDAV tombstone');
          }
        } else {
          if (!_isUuid(object) ||
              hash == null ||
              size > (file ? webDavV3MaxFileBytes : webDavV3MaxDataBytes)) {
            throw const FormatException('Invalid WebDAV object');
          }
          if (inlineText != null) {
            try {
              inline = Uint8List.fromList(base64.decode(inlineText));
            } on FormatException {
              throw const FormatException('Invalid WebDAV inline data');
            }
            if (file ||
                size != inline.length ||
                inline.length > webDavV3MaxInlineBytes ||
                !_equalBytes(hash, _sha(inline))) {
              throw const FormatException('Invalid WebDAV inline hash');
            }
            inlineTotal += inline.length;
            if (inlineTotal > webDavV3MaxInlineTotalBytes) {
              throw const FormatException('WebDAV inline budget exceeded');
            }
          }
        }
        versions.add(
          WebDavV3Version(
            id: id,
            clock: clock,
            object: object,
            hash: hash,
            size: size,
            modifiedAt: modifiedAt,
            file: file,
            inline: inline,
          ),
        );
      }
      entries[key] = WebDavV3Entry(module: module, versions: versions);
      if (entries.length > webDavV3MaxItems) {
        throw const FormatException('Too many WebDAV entries');
      }
    }
    for (final raw in _list(root['packages'])) {
      final item = _map(raw);
      _exact(item, const {'id', 'module', 'hash', 'size', 'members'});
      final id = _string(item['id']);
      final module = _module(_string(item['module']));
      final members = <String>{};
      for (final member in _list(item['members'])) {
        final value = _string(member);
        if (!_isUuid(value) || !members.add(value)) {
          throw const FormatException('Invalid WebDAV package members');
        }
      }
      final hash = _unhex(_string(item['hash']));
      final size = _long(item['size']);
      if (!_isUuid(id) ||
          packages.containsKey(id) ||
          members.isEmpty ||
          size > _maxSealedPackageBytes) {
        throw const FormatException('Invalid WebDAV package');
      }
      packages[id] = WebDavV3Package(
        id: id,
        module: module,
        hash: hash,
        size: size,
        members: members,
      );
      if (packages.length > webDavV3MaxItems) {
        throw const FormatException('Too many WebDAV packages');
      }
    }
    for (final raw in _list(root['retired'])) {
      final item = _map(raw);
      _exact(item, const {'id', 'retiredAt'});
      final id = _string(item['id']);
      if (!_isUuid(id) || retired.containsKey(id)) {
        throw const FormatException('Invalid retired WebDAV package');
      }
      retired[id] = _long(item['retiredAt'], positive: true);
      if (retired.length > webDavV3MaxItems) {
        throw const FormatException('Too many retired packages');
      }
    }
    for (final raw in _list(root['historyDeletes'])) {
      final item = _map(raw);
      _exact(item, const {
        'id',
        'sourceId',
        'configType',
        'scope',
        'historyKey',
        'siteKey',
        'vodId',
        'deletedAt',
      });
      final event = WebDavV3HistoryDeletion(
        id: _string(item['id']),
        sourceId: _string(item['sourceId']),
        configType: _int(item['configType']),
        scope: _string(item['scope']),
        historyKey: _string(item['historyKey']),
        siteKey: _string(item['siteKey']),
        vodId: _string(item['vodId']),
        deletedAt: _long(item['deletedAt'], positive: true),
      );
      if (!_isUuid(event.id) ||
          !_isUuid(event.sourceId) ||
          !const {'all', 'site', 'item'}.contains(event.scope) ||
          deletes.containsKey(event.id)) {
        throw const FormatException('Invalid history deletion');
      }
      deletes[event.id] = event;
      if (deletes.length > webDavV3MaxItems) {
        throw const FormatException('Too many history deletions');
      }
    }
    final result = WebDavV3Master(
      generation: generation,
      entries: entries,
      packages: packages,
      retired: retired,
      historyDeletes: deletes,
    );
    _validate(result);
    return result;
  }

  static void _validate(WebDavV3Master master) {
    if (master.generation <= 0 ||
        master.generation > _maxLong ||
        master.entries.length > webDavV3MaxItems ||
        master.packages.length > webDavV3MaxItems ||
        master.retired.length > webDavV3MaxItems ||
        master.historyDeletes.length > webDavV3MaxItems) {
      throw const FormatException('Invalid WebDAV master bounds');
    }
    final versionIds = <String>{};
    final packageMembers = <String>{};
    final required = <String, Set<String>>{};
    final packageModules = <String, WebDavV3Module>{};
    var inlineTotal = 0;
    for (final row in master.entries.entries) {
      final key = row.key;
      final entry = row.value;
      if (!_validKey(key) ||
          !_canonical(key, entry.module) ||
          entry.versions.isEmpty ||
          entry.versions.length > webDavV3MaxVariants ||
          entry.module.recordLike && entry.versions.length != 1) {
        throw const FormatException('Invalid WebDAV entry');
      }
      for (final version in entry.versions) {
        if (!_isUuid(version.id) ||
            !versionIds.add(version.id) ||
            version.clock.isEmpty ||
            version.clock.length > webDavV3MaxActors ||
            version.clock.entries.any(
              (e) => !_isUuid(e.key) || e.value <= 0 || e.value > _maxLong,
            ) ||
            version.size < 0 ||
            version.size > _maxLong ||
            version.modifiedAt < 0 ||
            version.modifiedAt > _maxLong) {
          throw const FormatException('Invalid WebDAV version');
        }
        if (version.deleted) {
          if (version.hash != null ||
              version.size != 0 ||
              version.file ||
              version.inline != null) {
            throw const FormatException('Invalid WebDAV tombstone');
          }
          continue;
        }
        final hash = version.hash;
        final object = version.object;
        if (object == null ||
            !_isUuid(object) ||
            hash == null ||
            hash.length != 32 ||
            version.size >
                (version.file ? webDavV3MaxFileBytes : webDavV3MaxDataBytes)) {
          throw const FormatException('Invalid WebDAV object metadata');
        }
        final inline = version.inline;
        if (inline != null) {
          if (version.file ||
              inline.length != version.size ||
              inline.length > webDavV3MaxInlineBytes ||
              !_equalBytes(hash, _sha(inline))) {
            throw const FormatException('Invalid WebDAV inline object');
          }
          inlineTotal += inline.length;
        }
        if (inline == null) {
          (required[object] ??= <String>{}).add(version.id);
          final previous = packageModules[object];
          if (previous != null && previous != entry.module) {
            throw const FormatException('Object reused across WebDAV modules');
          }
          packageModules[object] = entry.module;
        }
      }
    }
    if (inlineTotal > webDavV3MaxInlineTotalBytes) {
      throw const FormatException('WebDAV inline budget exceeded');
    }
    for (final row in master.packages.entries) {
      final package = row.value;
      if (!_isUuid(row.key) ||
          row.key != package.id ||
          package.hash.length != 32 ||
          package.size < 0 ||
          package.size > _maxSealedPackageBytes ||
          package.members.isEmpty) {
        throw const FormatException('Invalid WebDAV package');
      }
      for (final member in package.members) {
        if (!_isUuid(member) || !packageMembers.add(member)) {
          throw const FormatException('Duplicate WebDAV package member');
        }
      }
    }
    for (final item in required.entries) {
      final package = master.packages[item.key];
      if (package == null ||
          package.module != packageModules[item.key] ||
          !package.members.containsAll(item.value)) {
        throw const FormatException('Missing WebDAV package members');
      }
    }
    for (final row in master.retired.entries) {
      if (!_isUuid(row.key) || row.value <= 0 || row.value > _maxLong) {
        throw const FormatException('Invalid retired package');
      }
    }
    for (final row in master.historyDeletes.entries) {
      final event = row.value;
      if (row.key != event.id ||
          !_isUuid(row.key) ||
          !_isUuid(event.sourceId) ||
          event.deletedAt <= 0 ||
          event.deletedAt > _maxLong ||
          !const {'all', 'site', 'item'}.contains(event.scope)) {
        throw const FormatException('Invalid history deletion');
      }
    }
  }
}

Map<String, Object?> _entryJson(String key, WebDavV3Entry entry) => {
  'key': key,
  'module': entry.module.id,
  'versions': [
    for (final v in entry.versions)
      {
        'id': v.id,
        'clock': {
          for (final actor in v.clock.keys.toList()..sort())
            actor: v.clock[actor],
        },
        'object': v.object,
        'hash': v.hash == null ? null : _hex(v.hash!),
        'size': v.size,
        'modifiedAt': v.modifiedAt,
        'file': v.file,
        'inline': v.inline == null ? null : base64.encode(v.inline!),
      },
  ],
};
Map<String, Object?> _packageJson(WebDavV3Package value) => {
  'id': value.id,
  'module': value.module.id,
  'hash': _hex(value.hash),
  'size': value.size,
  'members': value.members.toList()..sort(),
};
Map<String, Object?> _deletionJson(WebDavV3HistoryDeletion value) => {
  'id': value.id,
  'sourceId': value.sourceId,
  'configType': value.configType,
  'scope': value.scope,
  'historyKey': value.historyKey,
  'siteKey': value.siteKey,
  'vodId': value.vodId,
  'deletedAt': value.deletedAt,
};

WebDavV3Module _module(String value) {
  for (final module in WebDavV3Module.values) {
    if (module.id == value) return module;
  }
  throw const FormatException('Unknown WebDAV module');
}

bool _isUuid(String value) => _uuid.hasMatch(value);
bool _validKey(String value) =>
    value.isNotEmpty &&
    value.length <= 8192 &&
    value.codeUnits.every((c) => c > 0x1f && (c < 0x7f || c > 0x9f));
bool _canonical(String key, WebDavV3Module module) {
  if (key == 'file/shared/TV/CustomCsp' ||
      key.startsWith('file/shared/TV/CustomCsp/')) {
    return module == WebDavV3Module.config;
  }
  if (key.startsWith('pref/cache/')) {
    return module == WebDavV3Module.webHome && _digestKey(key, 'pref/cache/');
  }
  if (key.startsWith('pref/accounts/')) {
    return module == WebDavV3Module.loginState &&
        _digestKey(key, 'pref/accounts/');
  }
  return key != 'pref/cache' && key != 'pref/accounts';
}

bool _digestKey(String key, String prefix) =>
    key.length == prefix.length + 64 &&
    RegExp(r'^[0-9a-f]{64}$').hasMatch(key.substring(prefix.length));
bool _equalBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List _sha(List<int> bytes) =>
    Uint8List.fromList(crypto.sha256.convert(bytes).bytes);
String _hex(List<int> bytes) =>
    bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
String _newUuid() {
  final bytes = List<int>.generate(16, (_) => _v3SecureRandom.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = _hex(bytes);
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

Uint8List _unhex(String value) {
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
    throw const FormatException('Invalid WebDAV hash');
  }
  return Uint8List.fromList(
    List<int>.generate(
      32,
      (i) => int.parse(value.substring(i * 2, i * 2 + 2), radix: 16),
    ),
  );
}

/// Builds deterministic ZIP bytes containing exactly `<version-id>.bin` entries.
Uint8List webDavV3Pack(Map<String, Uint8List> members) {
  if (members.length > webDavV3MaxItems) {
    throw const FormatException('Too many ZIP members');
  }
  var total = 0;
  final archive = Archive();
  final ids = members.keys.toList()..sort();
  for (final id in ids) {
    final bytes = members[id]!;
    if (!_isUuid(id) ||
        bytes.length > webDavV3MaxFileBytes ||
        bytes.length > webDavV3MaxCaptureBytes - total) {
      throw const FormatException('Invalid ZIP member');
    }
    total += bytes.length;
    archive.addFile(
      ArchiveFile.bytes('$id.bin', bytes)
        ..lastModTime = 0
        ..mode = 0x1a4,
    );
  }
  // Android `ZipEntry.setTime(0)` is represented by the minimum DOS date,
  // 1980-01-01 00:00:00, not Unix epoch (which Dart encoders serialize as
  // a different DOS year). Pin the archive timestamp globally to match it.
  final encoded = ZipEncoder().encodeBytes(
    archive,
    level: 6,
    modified: DateTime.utc(1980, 1, 1),
  );
  if (encoded.length > _maxPackageRawBytes) {
    throw const FormatException('ZIP package exceeds limit');
  }
  return Uint8List.fromList(encoded);
}

/// Verifies archive names, CRCs, bounds and the complete expected member set.
Map<String, Uint8List> webDavV3Unpack(
  List<int> bytes,
  Set<String> expectedMembers,
) {
  if (bytes.length > _maxPackageRawBytes ||
      expectedMembers.length > webDavV3MaxItems ||
      expectedMembers.any((id) => !_isUuid(id))) {
    throw const FormatException('Invalid ZIP package');
  }
  late Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes, verify: true);
  } catch (_) {
    throw const FormatException('Invalid ZIP package');
  }
  if (archive.files.length != expectedMembers.length) {
    throw const FormatException('Invalid ZIP member count');
  }
  final result = <String, Uint8List>{};
  var total = 0;
  for (final file in archive.files) {
    if (!file.isFile ||
        file.isSymbolicLink ||
        file.name.contains('..') ||
        file.name.contains('\\') ||
        file.name.startsWith('/') ||
        file.name.endsWith('/') ||
        !file.name.endsWith('.bin')) {
      throw const FormatException('Unsafe ZIP member');
    }
    final id = file.name.substring(0, file.name.length - 4);
    if (!_isUuid(id) ||
        '$id.bin' != file.name ||
        !expectedMembers.contains(id) ||
        result.containsKey(id)) {
      throw const FormatException('Unexpected ZIP member');
    }
    if (file.size < 0 ||
        file.size > webDavV3MaxFileBytes ||
        file.size > webDavV3MaxCaptureBytes - total) {
      throw const FormatException('ZIP member exceeds limit');
    }
    final data = Uint8List.fromList(file.content as List<int>);
    if (data.length != file.size) {
      throw const FormatException('Invalid ZIP member bytes');
    }
    total += data.length;
    result[id] = data;
  }
  if (!result.keys.toSet().containsAll(expectedMembers)) {
    throw const FormatException('Missing ZIP members');
  }
  return result;
}

/// Incremental Android-v3 master/package CAS, preserving all unknown modules.
class WebDavV3Engine {
  WebDavV3Engine({
    required this.remote,
    required this.namespace,
    required this.actorId,
    this.crypto,
    this.maxCasRetries = 4,
    this.onPhase,
    this.isCancelled,
  }) {
    if (namespace != 'dottyback-plain-v3' &&
        namespace != 'dottyback-encrypted-v3') {
      throw ArgumentError.value(namespace, 'namespace');
    }
    if (!_isUuid(actorId)) throw ArgumentError.value(actorId, 'actorId');
    if (maxCasRetries < 1 || maxCasRetries > 4) {
      throw ArgumentError.value(maxCasRetries, 'maxCasRetries');
    }
    if ((namespace == 'dottyback-encrypted-v3') != (crypto != null)) {
      throw ArgumentError('Encryption mode must match namespace');
    }
  }
  final WebDavV3Remote remote;
  final String namespace, actorId;
  final WebDavCrypto? crypto;
  final int maxCasRetries;
  final void Function(String)? onPhase;
  final bool Function()? isCancelled;
  void _check() {
    if (isCancelled?.call() ?? false) {
      throw const WebDavV3Exception('SYNC_CANCELLED');
    }
  }

  void _phase(String value) {
    try {
      onPhase?.call(value);
    } catch (_) {}
  }

  Future<Uint8List> _seal(Uint8List bytes, String context) async =>
      crypto == null
      ? bytes
      : crypto!.sealBytes(
          bytes,
          context: context,
          maxPlainBytes: context == 'manifest-v3'
              ? webDavV3MaxManifestBytes
              : _maxPackageRawBytes,
        );
  Future<Uint8List> _open(Uint8List bytes, String context) async =>
      crypto == null
      ? bytes
      : crypto!.openBytes(
          bytes,
          context: context,
          maxPlainBytes: context == 'manifest-v3'
              ? webDavV3MaxManifestBytes
              : _maxPackageRawBytes,
        );

  Future<WebDavV3Master> fetch() async {
    _check();
    final fetched = await remote.fetchMaster(
      namespace,
      maxBytes: crypto == null
          ? webDavV3MaxManifestBytes
          : _maxSealedManifestBytes,
    );
    _check();
    if (!fetched.exists) return WebDavV3Master(generation: 1);
    if (fetched.bytes == null) throw const WebDavV3Exception('INVALID_MASTER');
    return WebDavV3MasterCodec.decode(
      await _open(fetched.bytes!, 'manifest-v3'),
    );
  }

  /// Fetch only understood record modules. Verify the sealed package and every
  /// selected member before any caller can apply rows to a local database.
  Future<Map<String, Uint8List>> payloads(
    WebDavV3Master master,
    Set<WebDavV3Module> modules,
  ) async {
    final result = <String, Uint8List>{};
    final packages = <String, Map<String, Uint8List>>{};
    var total = 0;
    for (final entry in master.entries.values) {
      if (!modules.contains(entry.module)) continue;
      for (final version in entry.versions) {
        _check();
        if (version.deleted || version.file) continue;
        Uint8List? bytes = version.inline;
        if (bytes == null) {
          final id = version.object!;
          final info = master.packages[id];
          if (info == null || info.module != entry.module) {
            throw const WebDavV3Exception('INVALID_PACKAGE');
          }
          var members = packages[id];
          if (members == null) {
            final wire = await remote.fetchObject(id, maxBytes: info.size);
            _check();
            if (wire == null ||
                wire.length != info.size ||
                !_same(cryptoHash(wire), info.hash)) {
              throw const WebDavV3Exception('OBJECT_VERIFICATION_FAILED');
            }
            members = webDavV3Unpack(
              await _open(wire, 'bundle-v3:$id'),
              info.members,
            );
            packages[id] = members;
          }
          bytes = members[version.id];
        }
        if (bytes == null ||
            bytes.length != version.size ||
            !_same(cryptoHash(bytes), version.hash!)) {
          throw const WebDavV3Exception('OBJECT_VERIFICATION_FAILED');
        }
        total += bytes.length;
        if (total > webDavV3MaxCaptureBytes) {
          throw const WebDavV3Exception('CAPTURE_TOO_LARGE');
        }
        result[version.id] = bytes;
      }
    }
    return result;
  }

  /// Writes the merged complete master while retaining all opaque Android data.
  Future<WebDavV3Master> publish(
    WebDavV3Master outgoing, {
    Map<String, Uint8List> packageMembers = const {},
  }) async {
    if (packageMembers.length > webDavV3MaxItems) {
      throw const WebDavV3Exception('INVALID_MASTER');
    }
    var desired = outgoing;
    _check();
    _phase('stage');
    // Stage all new immutable data first; every failed manifest CAS leaves
    // immutable blobs available for later convergence and never mutates peers.
    if (packageMembers.isNotEmpty) {
      final entryForVersion = <String, MapEntry<String, WebDavV3Entry>>{};
      for (final row in desired.entries.entries) {
        for (final version in row.value.versions) {
          if (packageMembers.containsKey(version.id)) {
            entryForVersion[version.id] = row;
          }
        }
      }
      if (entryForVersion.length != packageMembers.length) {
        throw const WebDavV3Exception('INVALID_MASTER');
      }
      final byModule = <WebDavV3Module, Map<String, Uint8List>>{};
      for (final row in packageMembers.entries) {
        final module = entryForVersion[row.key]!.value.module;
        (byModule[module] ??= <String, Uint8List>{})[row.key] = row.value;
      }
      var updatedEntries = Map<String, WebDavV3Entry>.of(desired.entries);
      var updatedPackages = Map<String, WebDavV3Package>.of(desired.packages);
      for (final group in byModule.entries) {
        _check();
        final packageId = _newUuid();
        final packed = webDavV3Pack(group.value);
        final sealed = await _seal(packed, 'bundle-v3:$packageId');
        if (sealed.length > _maxSealedPackageBytes) {
          throw const WebDavV3Exception('PACKAGE_TOO_LARGE');
        }
        final created = await remote.putImmutableObject(
          packageId,
          sealed,
          maxBytes: _maxSealedPackageBytes,
        );
        if (!created) throw const WebDavV3Exception('OBJECT_ID_CONFLICT');
        final verified = await remote.fetchObject(
          packageId,
          maxBytes: _maxSealedPackageBytes,
        );
        if (verified == null ||
            verified.length != sealed.length ||
            !_same(cryptoHash(verified), cryptoHash(sealed))) {
          throw const WebDavV3Exception('OBJECT_VERIFICATION_FAILED');
        }
        final verifiedPlain = await _open(verified, 'bundle-v3:$packageId');
        final unpacked = webDavV3Unpack(
          verifiedPlain,
          group.value.keys.toSet(),
        );
        for (final row in group.value.entries) {
          if (!_same(cryptoHash(unpacked[row.key]!), cryptoHash(row.value))) {
            throw const WebDavV3Exception('OBJECT_VERIFICATION_FAILED');
          }
        }
        for (final entryRow in entryForVersion.entries) {
          if (!group.value.containsKey(entryRow.key)) continue;
          final sourceRow = entryRow.value;
          final versions = sourceRow.value.versions.map((version) {
            if (version.id != entryRow.key) return version;
            final member = group.value[version.id]!;
            return WebDavV3Version(
              id: version.id,
              clock: version.clock,
              object: packageId,
              hash: cryptoHash(member),
              size: member.length,
              modifiedAt: version.modifiedAt,
              file: version.file,
            );
          }).toList();
          updatedEntries[sourceRow.key] = WebDavV3Entry(
            module: sourceRow.value.module,
            versions: versions,
          );
        }
        updatedPackages[packageId] = WebDavV3Package(
          id: packageId,
          module: group.key,
          hash: cryptoHash(sealed),
          size: sealed.length,
          members: group.value.keys.toSet(),
        );
      }
      desired = WebDavV3Master(
        generation: desired.generation,
        entries: updatedEntries,
        packages: updatedPackages,
        retired: desired.retired,
        historyDeletes: desired.historyDeletes,
      );
    }
    _check();
    for (var attempt = 0; attempt < maxCasRetries; attempt++) {
      _phase('fetch');
      final fetched = await remote.fetchMaster(
        namespace,
        maxBytes: crypto == null
            ? webDavV3MaxManifestBytes
            : _maxSealedManifestBytes,
      );
      _check();
      var base = WebDavV3Master(generation: 1);
      if (fetched.exists) {
        final bytes = fetched.bytes;
        if (bytes == null) throw const WebDavV3Exception('INVALID_MASTER');
        final plain = await _open(bytes, 'manifest-v3');
        base = WebDavV3MasterCodec.decode(plain);
      }
      _phase('merge');
      final merged = await _mergeOpaque(base, desired);
      if (fetched.exists &&
          _same(
            WebDavV3MasterCodec.encode(base),
            WebDavV3MasterCodec.encode(merged),
          )) {
        return base;
      }
      final publish = WebDavV3Master(
        generation: base.generation + 1,
        entries: merged.entries,
        packages: merged.packages,
        retired: merged.retired,
        historyDeletes: merged.historyDeletes,
      );
      final plain = WebDavV3MasterCodec.encode(publish);
      final wire = await _seal(plain, 'manifest-v3');
      _check();
      _phase('publish');
      if (!await remote.publishMaster(
        namespace,
        wire,
        fetched,
        maxBytes: crypto == null
            ? webDavV3MaxManifestBytes
            : _maxSealedManifestBytes,
      )) {
        continue;
      }
      _phase('confirm');
      final confirmed = await remote.fetchMaster(
        namespace,
        maxBytes: crypto == null
            ? webDavV3MaxManifestBytes
            : _maxSealedManifestBytes,
      );
      if (!confirmed.exists || confirmed.bytes == null) continue;
      final confirmedMaster = WebDavV3MasterCodec.decode(
        await _open(confirmed.bytes!, 'manifest-v3'),
      );
      if (confirmedMaster.generation == publish.generation &&
          _same(WebDavV3MasterCodec.encode(confirmedMaster), plain)) {
        return confirmedMaster;
      }
    }
    throw const WebDavV3Exception('REMOTE_CHANGED_RETRY');
  }

  Future<WebDavV3Master> _mergeOpaque(
    WebDavV3Master base,
    WebDavV3Master outgoing,
  ) async {
    final entries = Map<String, WebDavV3Entry>.of(base.entries);
    final extraPackages = <String, WebDavV3Package>{};
    for (final row in outgoing.entries.entries) {
      final previous = entries[row.key];
      if (previous == null) {
        entries[row.key] = row.value;
        continue;
      }
      if (previous.module != row.value.module) continue;
      if (previous.module.recordLike) {
        final versions = <String, WebDavV3Version>{};
        for (final version in [...previous.versions, ...row.value.versions]) {
          final old = versions[version.id];
          if (old != null && !_sameVersion(old, version)) {
            throw const WebDavV3Exception('VERSION_ID_COLLISION');
          }
          versions[version.id] = version;
        }
        final all = versions.values.toList();
        final live = all
            .where(
              (version) => !all.any(
                (other) =>
                    other.id != version.id &&
                    _dominates(other.clock, version.clock),
              ),
            )
            .toList();
        var winner = live.reduce((a, b) => _compareVersions(a, b) >= 0 ? a : b);
        final clock = <String, int>{};
        for (final version in all) {
          for (final part in version.clock.entries) {
            clock[part.key] = max(clock[part.key] ?? 0, part.value);
          }
        }
        if (!_sameClock(winner.clock, clock)) {
          final id = _newUuid();
          String? object = winner.object;
          Uint8List? inline = winner.inline;
          if (!winner.deleted && inline == null) {
            final source = WebDavV3Master(
              generation: base.generation,
              entries: {
                row.key: WebDavV3Entry(
                  module: row.value.module,
                  versions: [winner],
                ),
              },
              packages: {...base.packages, ...outgoing.packages},
            );
            final data = (await payloads(source, {
              row.value.module,
            }))[winner.id];
            if (data == null) {
              throw const WebDavV3Exception('OBJECT_VERIFICATION_FAILED');
            }
            if (data.length <= webDavV3MaxInlineBytes) {
              inline = data;
              object = _newUuid();
            } else {
              object = _newUuid();
              final packed = await _seal(
                webDavV3Pack({id: data}),
                'bundle-v3:$object',
              );
              if (!await remote.putImmutableObject(
                object,
                packed,
                maxBytes: _maxSealedPackageBytes,
              )) {
                throw const WebDavV3Exception('OBJECT_ID_CONFLICT');
              }
              final verified = await remote.fetchObject(
                object,
                maxBytes: _maxSealedPackageBytes,
              );
              if (verified == null || !_same(packed, verified)) {
                throw const WebDavV3Exception('OBJECT_VERIFICATION_FAILED');
              }
              extraPackages[object] = WebDavV3Package(
                id: object,
                module: row.value.module,
                hash: cryptoHash(packed),
                size: packed.length,
                members: {id},
              );
            }
          }
          winner = WebDavV3Version(
            id: id,
            clock: clock,
            object: object,
            hash: winner.hash,
            size: winner.size,
            modifiedAt: winner.modifiedAt,
            file: winner.file,
            inline: inline,
          );
        }
        entries[row.key] = WebDavV3Entry(
          module: row.value.module,
          versions: [winner],
        );
        continue;
      }
      final versions = <String, WebDavV3Version>{};
      for (final version in [...previous.versions, ...row.value.versions]) {
        final sameId = versions[version.id];
        if (sameId != null && !_sameVersion(sameId, version)) {
          throw const WebDavV3Exception('VERSION_ID_COLLISION');
        }
        versions[version.id] = version;
      }
      final all = versions.values.toList();
      final live = all
          .where(
            (version) => !all.any(
              (other) =>
                  other.id != version.id &&
                  _dominates(other.clock, version.clock),
            ),
          )
          .toList();
      if (live.length > webDavV3MaxVariants) {
        throw const WebDavV3Exception('TOO_MANY_CONFLICTS');
      }
      entries[row.key] = WebDavV3Entry(module: previous.module, versions: live);
      // A module/key mismatch belongs to Android and remains byte-for-byte intact.
    }
    final packages = Map<String, WebDavV3Package>.of(base.packages)
      ..addAll(extraPackages);
    for (final row in outgoing.packages.entries) {
      final old = packages[row.key];
      if (old != null && !_samePackage(old, row.value)) {
        throw const WebDavV3Exception('PACKAGE_ID_COLLISION');
      }
      packages[row.key] = row.value;
    }
    final retired = Map<String, int>.of(base.retired)..addAll(outgoing.retired);
    final deletes = Map<String, WebDavV3HistoryDeletion>.of(
      base.historyDeletes,
    );
    for (final row in outgoing.historyDeletes.entries) {
      final old = deletes[row.key];
      if (old != null && !_sameDeletion(old, row.value)) {
        throw const WebDavV3Exception('DELETION_ID_COLLISION');
      }
      deletes[row.key] = row.value;
    }
    return WebDavV3Master(
      generation: max(base.generation, outgoing.generation),
      entries: entries,
      packages: packages,
      retired: retired,
      historyDeletes: deletes,
    );
  }

  static bool _sameClock(Map<String, int> a, Map<String, int> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
  static int _compareVersions(WebDavV3Version a, WebDavV3Version b) {
    var result = (a.deleted ? 1 : 0).compareTo(b.deleted ? 1 : 0);
    if (result == 0) {
      result = (a.modifiedAt > 0 ? a.modifiedAt : 0).compareTo(
        b.modifiedAt > 0 ? b.modifiedAt : 0,
      );
    }
    if (result == 0) {
      for (var i = 0; i < min(a.hash?.length ?? 0, b.hash?.length ?? 0); i++) {
        result = a.hash![i].compareTo(b.hash![i]);
        if (result != 0) break;
      }
    }
    if (result == 0) result = (a.file ? 1 : 0).compareTo(b.file ? 1 : 0);
    if (result == 0) result = a.size.compareTo(b.size);
    return result == 0 ? a.id.compareTo(b.id) : result;
  }

  static bool _dominates(Map<String, int> a, Map<String, int> b) {
    var greater = false;
    for (final row in b.entries) {
      if ((a[row.key] ?? 0) < row.value) return false;
      if ((a[row.key] ?? 0) > row.value) greater = true;
    }
    for (final row in a.entries) {
      if (!b.containsKey(row.key) && row.value > 0) greater = true;
    }
    return greater;
  }

  static bool _sameVersion(WebDavV3Version a, WebDavV3Version b) =>
      a.id == b.id &&
      a.object == b.object &&
      a.size == b.size &&
      a.modifiedAt == b.modifiedAt &&
      a.file == b.file &&
      _same(a.hash ?? const [], b.hash ?? const []) &&
      _same(a.inline ?? const [], b.inline ?? const []) &&
      a.clock.length == b.clock.length &&
      a.clock.entries.every((row) => b.clock[row.key] == row.value);
  static bool _samePackage(WebDavV3Package a, WebDavV3Package b) =>
      a.id == b.id &&
      a.module == b.module &&
      a.size == b.size &&
      _same(a.hash, b.hash) &&
      a.members.length == b.members.length &&
      a.members.containsAll(b.members);
  static bool _sameDeletion(
    WebDavV3HistoryDeletion a,
    WebDavV3HistoryDeletion b,
  ) =>
      a.id == b.id &&
      a.sourceId == b.sourceId &&
      a.configType == b.configType &&
      a.scope == b.scope &&
      a.historyKey == b.historyKey &&
      a.siteKey == b.siteKey &&
      a.vodId == b.vodId &&
      a.deletedAt == b.deletedAt;
}

const int _maxSealedManifestBytes =
    36 +
    webDavV3MaxManifestBytes +
    ((webDavV3MaxManifestBytes + 65535) ~/ 65536 + 1) * 20;
Uint8List cryptoHash(List<int> bytes) =>
    Uint8List.fromList(crypto.sha256.convert(bytes).bytes);
bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var value = 0;
  for (var i = 0; i < a.length; i++) {
    value |= a[i] ^ b[i];
  }
  return value == 0;
}

class WebDavV3Exception implements Exception {
  const WebDavV3Exception(this.code);
  final String code;
  @override
  String toString() => 'WebDavV3Exception($code)';
}

Map<String, Object?> _map(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException('Expected WebDAV object');
  }
  return Map<String, Object?>.from(value);
}

List<Object?> _list(Object? value) {
  if (value is! List) throw const FormatException('Expected WebDAV array');
  return value.cast<Object?>();
}

String _string(Object? value) {
  if (value is! String) throw const FormatException('Expected WebDAV string');
  return value;
}

bool _bool(Object? value) {
  if (value is! bool) throw const FormatException('Expected WebDAV boolean');
  return value;
}

int _long(Object? value, {bool positive = false}) {
  final result = _number(value);
  if (result < 0 || positive && result == 0) {
    throw const FormatException('Invalid WebDAV integer');
  }
  return result;
}

int _int(Object? value) {
  final result = _number(value);
  if (result < -0x80000000 || result > 0x7fffffff) {
    throw const FormatException('Invalid WebDAV integer');
  }
  return result;
}

int _number(Object? value) {
  if (value is int && value <= _maxLong && value >= -0x8000000000000000) {
    return value;
  }
  if (value is double &&
      value.isFinite &&
      value == value.truncateToDouble() &&
      value.abs() <= _maxLong) {
    return value.toInt();
  }
  throw const FormatException('Invalid WebDAV number');
}

void _exact(Map<String, Object?> map, Set<String> expected) {
  if (map.length != expected.length || !map.keys.every(expected.contains)) {
    throw const FormatException('Unexpected WebDAV fields');
  }
}

class _JsonFrame {
  _JsonFrame(this.object);
  final bool object;
  bool expectsKey = true;
  final Set<String> keys = <String>{};
}

void _checkJsonBudget(String text) {
  final frames = <_JsonFrame>[];
  var nodes = 0;
  var index = 0;
  while (index < text.length) {
    final code = text.codeUnitAt(index);
    if (code == 0x20 || code == 0x09 || code == 0x0a || code == 0x0d) {
      index++;
      continue;
    }
    if (code == 0x22) {
      final start = index++;
      var escaped = false;
      var end = -1;
      while (index < text.length) {
        final next = text.codeUnitAt(index);
        if (!escaped && next == 0x22) {
          end = index;
          index++;
          break;
        }
        if (!escaped && next == 0x5c) {
          escaped = true;
        } else {
          escaped = false;
        }
        index++;
      }
      if (end < 0) return;
      final isKey =
          frames.isNotEmpty && frames.last.object && frames.last.expectsKey;
      if (isKey) {
        final key = jsonDecode(text.substring(start, end + 1)) as String;
        if (!frames.last.keys.add(key)) {
          throw const FormatException('Duplicate JSON key');
        }
        frames.last.expectsKey = false;
      } else {
        nodes++;
      }
    } else if (code == 0x7b || code == 0x5b) {
      nodes++;
      frames.add(_JsonFrame(code == 0x7b));
      if (frames.length - 1 > _maxJsonDepth) {
        throw const FormatException('JSON nesting limit exceeded');
      }
      index++;
    } else if (code == 0x7d || code == 0x5d) {
      if (frames.isNotEmpty) frames.removeLast();
      index++;
    } else if (code == 0x2c) {
      if (frames.isNotEmpty && frames.last.object) {
        frames.last.expectsKey = true;
      }
      index++;
    } else if (code == 0x3a) {
      index++;
    } else {
      nodes++;
      while (index < text.length) {
        final next = text.codeUnitAt(index);
        if (next == 0x20 ||
            next == 0x09 ||
            next == 0x0a ||
            next == 0x0d ||
            next == 0x2c ||
            next == 0x5d ||
            next == 0x7d) {
          break;
        }
        index++;
      }
    }
    if (nodes > _maxJsonNodes) {
      throw const FormatException('JSON node limit exceeded');
    }
  }
}
