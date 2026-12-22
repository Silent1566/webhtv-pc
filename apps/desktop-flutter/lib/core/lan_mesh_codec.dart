import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'lan_mesh.dart';

part 'lan_mesh_codec_io.dart';

/// Android LAN Mesh v1 index and module-selection payloads.
///
/// Opaque records in these modules remain opaque. Mapping a database envelope to
/// desktop data belongs to the adapter, never to this binary codec.
abstract final class MeshCodec {
  static Uint8List encode(MeshIndex index) {
    _validate(index);
    final out = _MeshWriter();
    _writeIndex(out, index);
    return out.take();
  }

  /// Phase-1 reader retained as a compatibility surface for existing callers.
  /// New Phase-2/3 endpoints should use [decodeFull].
  static MeshIndex decode(Uint8List bytes) =>
      _decode(bytes, allowExtended: false);

  /// Reads the complete Android v1 module set while keeping the v1 wire format.
  static MeshIndex decodeFull(Uint8List bytes) =>
      _decode(bytes, allowExtended: true);

  /// Android wire scope can differ from the canonical storage owner.
  static bool entryEnabled(
    String key,
    MeshModule owner,
    Set<MeshModule> selected,
  ) => _validKey(key, owner) && _entryEnabled(key, owner, selected);

  static MeshIndex _decode(Uint8List bytes, {required bool allowExtended}) {
    _require(bytes.length <= _maxBytes);
    final input = _MeshReader(bytes);
    _require(input.i32() == _format);
    final actor = input.text(maxUnits: 36);
    final sequence = input.i64();
    _require(isMeshId(actor) && sequence >= 0);
    final moduleCount = input.count(MeshModule.values.length);
    final selected = <MeshModule>{};
    var priorModule = -1;
    for (var n = 0; n < moduleCount; n++) {
      final module = _module(input.text(maxUnits: 32));
      _require(module.index > priorModule);
      priorModule = module.index;
      selected.add(module);
    }
    final count = input.count(_maxItems);
    final entries = <String, MeshEntry>{};
    final ids = <String>{};
    String? priorKey;
    var inlineTotal = 0;
    for (var n = 0; n < count; n++) {
      final key = input.text();
      _require(priorKey == null || priorKey.compareTo(key) < 0);
      priorKey = key;
      final owner = _module(input.text(maxUnits: 32));
      _require(entryEnabled(key, owner, selected));
      final versionCount = input.count(16);
      _require(
        versionCount > 0 &&
            (!owner.recordLike || versionCount == 1) &&
            (allowExtended || versionCount == 1),
      );
      final versions = <MeshVersion>[];
      String? priorVersionId;
      for (var vi = 0; vi < versionCount; vi++) {
        final id = input.text(maxUnits: 36);
        _require(
          isMeshId(id) &&
              ids.add(id) &&
              (priorVersionId == null || priorVersionId.compareTo(id) < 0),
        );
        priorVersionId = id;
        final clock = <String, int>{};
        final actorCount = input.count(_maxActors);
        _require(actorCount > 0);
        String? priorActor;
        for (var a = 0; a < actorCount; a++) {
          final actor = input.text(maxUnits: 36);
          final value = input.i64();
          _require(
            isMeshId(actor) &&
                value > 0 &&
                (priorActor == null || priorActor.compareTo(actor) < 0),
          );
          priorActor = actor;
          clock[actor] = value;
        }
        final modifiedAt = input.i64();
        _require(modifiedAt >= 0);
        final kind = input.u8();
        _require(kind == 0 || kind == 1 || allowExtended && kind == 2);
        final file = kind == 2;
        _require(!file || !owner.recordLike);
        var size = 0;
        Uint8List? hash;
        if (kind != 0) {
          final object = input.text(maxUnits: 36);
          size = input.i64();
          _require(
            isMeshId(object) &&
                size >= 0 &&
                size <= (file ? _maxFile : _maxData),
          );
          hash = input.raw(32);
          _require(object == _portableObjectId(key, owner, id, hash));
        }
        Uint8List? inline;
        final storage = input.u8();
        if (storage == 1) {
          final length = input.count(_maxInline);
          _require(kind == 1 && length == size);
          inlineTotal += length;
          _require(inlineTotal <= _maxInlineTotal);
          inline = input.raw(length);
          _require(_sameBytes(hash!, sha256.convert(inline).bytes));
        } else {
          _require(storage == 0);
        }
        versions.add(
          MeshVersion(
            id: id,
            clock: Map.unmodifiable(clock),
            modifiedAt: modifiedAt,
            size: size,
            hash: hash,
            inline: inline,
            file: file,
          ),
        );
      }
      entries[key] = MeshEntry.withVersions(owner, versions);
    }
    final deletionCount = input.count(_maxItems);
    _require(deletionCount == 0 || selected.contains(MeshModule.history));
    final history = <String, MeshHistoryDeletion>{};
    String? priorDelete;
    for (var n = 0; n < deletionCount; n++) {
      final id = input.text(maxUnits: 36);
      final event = MeshHistoryDeletion(
        id: id,
        sourceId: input.text(maxUnits: 36),
        configType: input.i32(),
        scope: input.text(maxUnits: 4),
        historyKey: input.text(),
        siteKey: input.text(),
        vodId: input.text(),
        deletedAt: input.i64(),
      );
      _validateHistory(id, event);
      _require(priorDelete == null || priorDelete.compareTo(id) < 0);
      priorDelete = id;
      history[id] = event;
    }
    input.end();
    final index = MeshIndex(
      actorId: actor,
      sequence: sequence,
      modules: Set.unmodifiable(selected),
      entries: Map.unmodifiable(entries),
      historyDeletes: Map.unmodifiable(history),
    );
    _validate(index, allowExtended: allowExtended);
    return index;
  }

  /// Same operation digest as Android, independent of actor/sequence/storage.
  static String digest(MeshIndex index) {
    _validate(index);
    // Enforce the wire byte limit here too, without allocating an encoded copy.
    _writeIndex(_MeshWriter(countOnly: true), index);
    final digest = _MeshDigest();
    final keys = _sorted(index.entries.keys);
    for (final module in MeshModule.values) {
      if (!index.modules.contains(module)) continue;
      final part = _MeshDigest()..text(module.name);
      for (final key in keys) {
        final entry = index.entries[key]!;
        if (entry.module != module) continue;
        part
          ..text(key)
          ..i32(entry.versions.length);
        for (final v in entry.versions) {
          part
            ..text(v.id)
            ..i32(v.clock.length);
          for (final actor in _sorted(v.clock.keys)) {
            part
              ..text(actor)
              ..i64(v.clock[actor]!);
          }
          part
            ..i64(v.modifiedAt)
            ..raw([
              v.deleted
                  ? 0
                  : v.file
                  ? 2
                  : 1,
            ]);
          if (!v.deleted) {
            part
              ..i64(v.size)
              ..raw(v.hash!);
          }
        }
      }
      if (module == MeshModule.history) {
        for (final id in _sorted(index.historyDeletes.keys)) {
          final event = index.historyDeletes[id]!;
          part
            ..text(event.id)
            ..text(event.sourceId)
            ..i32(event.configType)
            ..text(event.scope)
            ..text(event.historyKey)
            ..text(event.siteKey)
            ..text(event.vodId)
            ..i64(event.deletedAt);
        }
      }
      digest
        ..text(module.name)
        ..text(part.finish());
    }
    return digest.finish();
  }

  static Uint8List modules(Set<MeshModule> selected) {
    _require(selected.isNotEmpty);
    final out = _MeshWriter(limit: 1024)..u8(selected.length);
    for (final module in MeshModule.values) {
      if (selected.contains(module)) out.text(module.name);
    }
    return out.take();
  }

  /// Android can request all known modules; only the allowed intersection wins.
  /// Legacy Phase-1 request intersection; no new modules are negotiated here.
  static Set<MeshModule> readModules(Uint8List bytes) =>
      _readModules(bytes, allowExtended: false);

  static Set<MeshModule> readFullModules(Uint8List bytes) =>
      _readModules(bytes, allowExtended: true);

  static Set<MeshModule> _readModules(
    Uint8List bytes, {
    required bool allowExtended,
  }) {
    _require(bytes.isNotEmpty && bytes.length <= 1024);
    final input = _MeshReader(bytes);
    final count = input.u8();
    _require(count > 0 && count <= _androidModules.length);
    final seen = <String>{};
    final selected = <MeshModule>{};
    for (var n = 0; n < count; n++) {
      final id = input.text(maxUnits: 32);
      _require(_androidModules.contains(id) && seen.add(id));
      for (final module in MeshModule.values) {
        if (module.name == id &&
            (allowExtended || _phaseOneModules.contains(module))) {
          selected.add(module);
        }
      }
    }
    input.end();
    return Set.unmodifiable(selected);
  }
}

const _format = 0x4c4d4901;
const _maxBytes = 16 * 1024 * 1024;
const _maxItems = 24000;
const _maxActors = 32;
const _maxData = 8 * 1024 * 1024;
const _maxFile = 1024 * 1024 * 1024;
const _maxInline = 8192;
const _maxInlineTotal = 4 * 1024 * 1024;
const _androidModules = {
  'config',
  'history',
  'keep',
  'tracks',
  'devices',
  'search',
  'webHome',
  'settings',
  'spider',
  'loginState',
  'remoteRelay',
  'mpvConfig',
  'wallpaper',
};
const _phaseOneModules = {MeshModule.history, MeshModule.keep};

Never _invalid() => throw const MeshException('无效的局域网同步数据');
void _require(bool valid) {
  if (!valid) _invalid();
}

List<String> _sorted(Iterable<String> values) => values.toList()..sort();
MeshModule _module(String id) {
  for (final module in MeshModule.values) {
    if (module.name == id) return module;
  }
  return _invalid();
}

bool _validKey(String key, MeshModule owner) {
  if (key.isEmpty || key.length > 8192) return false;
  for (final c in key.codeUnits) {
    if (c <= 0x1f || c >= 0x7f && c <= 0x9f) return false;
  }
  if (key == 'file' || key.startsWith('file/')) {
    final lower = key.toLowerCase();
    if (key.contains('\\') ||
        lower.contains('..') ||
        lower.contains('%2e') ||
        lower.contains('%2f') ||
        lower.contains('//') ||
        lower.endsWith('/')) {
      return false;
    }
    for (final blocked in [
      'webdav-settings.enc',
      'lan-mesh-settings.enc',
      'lan-mesh-peers.json',
      'replica.enc',
      '.sync-lock',
      'git_cloud_token.key',
      '/no_backup/',
      '/databases/',
      '/code_cache/',
      '/cache/',
    ]) {
      if (lower.contains(blocked)) return false;
    }
    if (owner == MeshModule.config) {
      return key == 'file/shared/TV/CustomCsp' ||
          key.startsWith('file/shared/TV/CustomCsp/');
    }
    if (owner == MeshModule.spider) {
      return key.startsWith('file/shared/') &&
          !key.startsWith('file/shared/TV/CustomCsp/');
    }
    if (owner == MeshModule.loginState) return key.startsWith('file/login/');
    if (owner == MeshModule.mpvConfig) return key.startsWith('file/mpv/');
    if (owner == MeshModule.wallpaper) return key.startsWith('file/wallpaper/');
    return false;
  }
  if (key == 'pref/cache' || key == 'pref/accounts') return false;
  if (key.startsWith('pref/cache/')) {
    return owner == MeshModule.webHome && _digestKey(key, 'pref/cache/');
  }
  if (key.startsWith('pref/accounts/')) {
    return owner == MeshModule.loginState && _digestKey(key, 'pref/accounts/');
  }
  if (key.startsWith('db/')) {
    for (final row in const {
      'db/config/': MeshModule.config,
      'db/site/': MeshModule.config,
      'db/live/': MeshModule.config,
      'db/history/': MeshModule.history,
      'db/keep/': MeshModule.keep,
      'db/track/': MeshModule.tracks,
      'db/device/': MeshModule.devices,
    }.entries) {
      if (key.startsWith(row.key)) return row.value == owner;
    }
    return false;
  }
  if (key.startsWith('secret/')) {
    return owner == MeshModule.loginState && key.startsWith('secret/gitToken/');
  }
  if (key.startsWith('relay/')) return owner == MeshModule.remoteRelay;
  return true;
}

bool _digestKey(String key, String prefix) {
  if (key.length != prefix.length + 64) return false;
  for (final unit in key.codeUnits.skip(prefix.length)) {
    if (!(unit >= 0x30 && unit <= 0x39) && !(unit >= 0x61 && unit <= 0x66)) {
      return false;
    }
  }
  return true;
}

bool _entryEnabled(String key, MeshModule owner, Set<MeshModule> selected) {
  if (key == 'file/shared/TV/CustomCsp' ||
      key.startsWith('file/shared/TV/CustomCsp/')) {
    return owner == MeshModule.config &&
        (selected.contains(MeshModule.config) ||
            selected.contains(MeshModule.webHome) ||
            selected.contains(MeshModule.spider));
  }
  if (owner == MeshModule.spider &&
      _legacySettingsKey(key) &&
      (selected.contains(MeshModule.settings) ||
          selected.contains(MeshModule.spider))) {
    return true;
  }
  if (selected.contains(owner)) return true;
  if (key.startsWith('pref/cache/')) {
    return owner == MeshModule.webHome && selected.contains(MeshModule.spider);
  }
  if (key.startsWith('pref/accounts/')) {
    return owner == MeshModule.loginState &&
        (selected.contains(MeshModule.spider) ||
            selected.contains(MeshModule.settings));
  }
  return false;
}

bool _legacySettingsKey(String key) {
  const names = {
    'ai_ad_detection',
    'ai_config',
    'ai_recommendation',
    'ai_title_extraction',
    'audio_config',
    'auto_skip_intro_outro',
    'builtin_hls_rule_overrides',
    'custom_aspect_height',
    'custom_aspect_width',
    'detail_interaction_mode',
    'detail_open_mode',
    'detail_theme_mode',
    'disabled_default_rule_ids',
    'disabled_group_rule_ids',
    'display_mini',
    'display_progress',
    'display_size',
    'display_time',
    'display_title',
    'display_traffic',
    'episode_history',
    'following_enabled',
    'following_notifications',
    'following_server_import',
    'following_source_probe',
    'github_proxy',
    'github_proxy_enabled',
    'github_proxy_mode',
    'global_history_mode',
    'history_aggregation_by_tmdb',
    'interface_failover_mode',
    'interface_order_vod',
    'personal_recommendation',
    'playback_overlay_enabled',
    'player_failure_fallback',
    'player_osd_media_badge_position',
    'player_osd_media_badges',
    'player_osd_media_badges_persist',
    'short_drama_config',
    'site_names',
    'subtitle_ai_chunk_count',
    'subtitle_ai_max_concurrency',
    'theme_mode',
    'theme_profile_v2_json',
    'theme_profile_v2_last_good',
    'theme_profile_v2_schema',
    'tmdb_config',
    'tmdb_detail_backdrop_slide',
    'tmdb_detail_theme',
    'tmdb_enabled',
    'tmdb_model',
    'touch_optimized',
    'user_ad_rules',
    'user_group_rules',
    'web_home_theme_enabled',
    'web_home_theme_url',
  };
  for (final name in names) {
    final identity = 'pref/${sha256.convert(utf8.encode('["pref","$name"]'))}';
    if (key == identity) return true;
  }
  return false;
}

void _validate(MeshIndex index, {bool allowExtended = true}) {
  _require(
    isMeshId(index.actorId) &&
        index.sequence >= 0 &&
        index.modules.length <= MeshModule.values.length &&
        index.entries.length <= _maxItems &&
        index.historyDeletes.length <= _maxItems,
  );
  if (!allowExtended) {
    _require(
      index.modules.every(_phaseOneModules.contains) &&
          index.entries.values.every(
            (entry) => _phaseOneModules.contains(entry.module),
          ),
    );
  }
  final ids = <String>{};
  var inlineTotal = 0;
  for (final row in index.entries.entries) {
    final entry = row.value;
    _require(
      MeshCodec.entryEnabled(row.key, entry.module, index.modules) &&
          entry.versions.isNotEmpty &&
          entry.versions.length <= 16 &&
          (!entry.module.recordLike || entry.versions.length == 1),
    );
    String? previousVersionId;
    for (final v in entry.versions) {
      _require(
        isMeshId(v.id) &&
            ids.add(v.id) &&
            (previousVersionId == null ||
                previousVersionId.compareTo(v.id) < 0) &&
            v.modifiedAt >= 0 &&
            v.clock.isNotEmpty &&
            v.clock.length <= _maxActors,
      );
      previousVersionId = v.id;
      for (final part in v.clock.entries) {
        _require(isMeshId(part.key) && part.value > 0);
      }
      if (v.deleted) {
        _require(!v.file && v.size == 0 && v.inline == null);
      } else {
        _require(
          v.hash!.length == 32 &&
              v.size >= 0 &&
              v.size <= (v.file ? _maxFile : _maxData) &&
              (!v.file || !entry.module.recordLike),
        );
        final inline = v.inline;
        if (inline != null) {
          _require(
            !v.file &&
                inline.length == v.size &&
                inline.length <= _maxInline &&
                _sameBytes(v.hash!, sha256.convert(inline).bytes),
          );
          inlineTotal += inline.length;
          _require(inlineTotal <= _maxInlineTotal);
        }
      }
    }
  }
  _require(
    index.historyDeletes.isEmpty || index.modules.contains(MeshModule.history),
  );
  for (final row in index.historyDeletes.entries) {
    _validateHistory(row.key, row.value);
  }
}

void _validateHistory(String id, MeshHistoryDeletion event) {
  _require(
    isMeshId(id) &&
        id == event.id &&
        isMeshId(event.sourceId) &&
        event.deletedAt > 0 &&
        event.configType >= -0x80000000 &&
        event.configType <= 0x7fffffff &&
        const {'all', 'site', 'item'}.contains(event.scope) &&
        event.historyKey.length <= 8192 &&
        event.siteKey.length <= 8192 &&
        event.vodId.length <= 8192,
  );
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var n = 0; n < a.length; n++) {
    difference |= a[n] ^ b[n];
  }
  return difference == 0;
}

void _writeIndex(_MeshWriter out, MeshIndex index) {
  out
    ..i32(_format)
    ..text(index.actorId)
    ..i64(index.sequence)
    ..i32(index.modules.length);
  for (final module in MeshModule.values) {
    if (index.modules.contains(module)) out.text(module.name);
  }
  out.i32(index.entries.length);
  for (final key in _sorted(index.entries.keys)) {
    final entry = index.entries[key]!;
    out
      ..text(key)
      ..text(entry.module.name)
      ..i32(entry.versions.length);
    for (final v in entry.versions) {
      out
        ..text(v.id)
        ..i32(v.clock.length);
      for (final actor in _sorted(v.clock.keys)) {
        out
          ..text(actor)
          ..i64(v.clock[actor]!);
      }
      out
        ..i64(v.modifiedAt)
        ..u8(
          v.deleted
              ? 0
              : v.file
              ? 2
              : 1,
        );
      if (!v.deleted) {
        out
          ..text(_portableObjectId(key, entry.module, v.id, v.hash!))
          ..i64(v.size)
          ..raw(v.hash!);
      }
      final inline = v.inline;
      out.u8(inline == null ? 0 : 1);
      if (inline != null) {
        out
          ..i32(inline.length)
          ..raw(inline);
      }
    }
  }
  out.i32(index.historyDeletes.length);
  for (final id in _sorted(index.historyDeletes.keys)) {
    final event = index.historyDeletes[id]!;
    out
      ..text(event.id)
      ..text(event.sourceId)
      ..i32(event.configType)
      ..text(event.scope)
      ..text(event.historyKey)
      ..text(event.siteKey)
      ..text(event.vodId)
      ..i64(event.deletedAt);
  }
}

String _portableObjectId(
  String key,
  MeshModule module,
  String id,
  List<int> hash,
) {
  final fields = _MeshDigest()
    ..text('webhtv-lan-mesh-object-v1')
    ..text(module.name)
    ..text(key)
    ..text(id)
    ..raw(hash);
  final bytes = sha256.convert(fields.bytes.takeBytes()).bytes.toList();
  bytes[6] = (bytes[6] & 15) | 0x50;
  bytes[8] = (bytes[8] & 63) | 0x80;
  final hex = bytes
      .take(16)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// Canonical Android v1 content-address identifier for an index-granted object.
String meshPortableObjectId(
  String key,
  MeshModule module,
  String versionId,
  List<int> hash,
) => _portableObjectId(key, module, versionId, hash);

class _MeshDigest {
  final bytes = BytesBuilder(copy: false);
  void raw(List<int> value) => bytes.add(value);
  void i32(int value) =>
      raw((ByteData(4)..setInt32(0, value)).buffer.asUint8List());
  void i64(int value) =>
      raw((ByteData(8)..setInt64(0, value)).buffer.asUint8List());
  void text(String value) {
    final encoded = _javaUtf8(value);
    i32(encoded.length);
    raw(encoded);
  }

  String finish() => sha256.convert(bytes.takeBytes()).toString();
}
