import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/services/lan_mesh_portable_codec.dart';
import 'package:webhtv_pc/services/lan_mesh_portable_inbox.dart';
import 'package:webhtv_pc/services/lan_mesh_credential_store.dart';

String keyFor(String kind, Map<String, Object?> row) =>
    meshPortableKey(kind, row);
Uint8List envelope(String kind, Map<String, Object?> row) =>
    Uint8List.fromList(utf8.encode(jsonEncode({'kind': kind, 'row': row})));

class _Secure implements MeshCredentialBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _Unavailable implements MeshCredentialBackend {
  @override
  Future<String?> read(String key) async => throw StateError('unavailable');
  @override
  Future<void> write(String key, String value) async =>
      throw StateError('unavailable');
  @override
  Future<void> delete(String key) async => throw StateError('unavailable');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Secure secure;
  late MeshPortableInbox inbox;
  setUp(() {
    root = Directory.systemTemp.createTempSync('portable-');
    secure = _Secure();
    inbox = MeshPortableInbox(
      dataDir: root.path,
      profile: '/test/profile',
      groupId: '0123456789abcdef',
      secureBackend: secure,
    );
  });
  tearDown(() {
    root.deleteSync(recursive: true);
  });

  test('Android hashed pref keys and exact envelopes reject invented names and wrong types', () {
    final row = <String, Object?>{
      'name': 'theme_mode',
      'type': 'int',
      'value': 1,
    };
    final key = keyFor('pref', row);
    expect(key, 'pref/${sha256.convert(utf8.encode('["pref","theme_mode"]'))}');
    expect(
      meshPortableProject(key, MeshModule.settings, envelope('pref', row)),
      isNotNull,
    );
    expect(
      meshPortableProject(
        'pref/theme_mode',
        MeshModule.settings,
        envelope('pref', row),
      ),
      isNull,
    );
    expect(
      meshPortableProject(
        key,
        MeshModule.settings,
        envelope('pref', {...row, 'value': '1'}),
      ),
      isNull,
    );
    expect(
      meshPortableProject(key, MeshModule.spider, envelope('pref', row)),
      isNull,
    );
    expect(
      meshPortableProject(
        keyFor('pref', {'name': 'tmdb_config'}),
        MeshModule.settings,
        envelope('pref', {
          'name': 'tmdb_config',
          'type': 'string',
          'value': 'credential',
        }),
      ),
      isNull,
    );
  });

  test('config projects real Android row to public subscription candidate, excluding executable fields', () async {
    final row = <String, Object?>{
      'type': 0,
      'time': 10,
      'url': 'https://example.org/source.json',
      'json': '{"spider":"evil.jar"}',
      'name': 'Source',
      'logo': null,
      'home': 'bad',
      'parse': 'bad',
      'syncIdentity': '01234567-89ab-4cde-8fab-0123456789ab',
      'syncAddressAliasesJson': '[]',
    };
    final projected = meshPortableProject(
      keyFor('Config', row),
      MeshModule.config,
      envelope('Config', row),
    )!;
    final safe = jsonDecode(utf8.decode(projected.bytes)) as Map;
    expect(safe['row']['url'], row['url']);
    expect(safe['row']['json'], isNull);
    expect(safe['row']['home'], isNull);
    expect(safe['row']['parse'], isNull);
    expect(await inbox.put(projected), isTrue);
    expect((await inbox.records()).single.key, projected.key);
    for (final url in [
      'http://127.0.0.1/x',
      'https://user:pass@example.org/x',
      'file:///tmp/x',
      'http://10.0.0.1/x',
      'https://example.org/x?token=secret',
    ]) {
      final unsafe = {...row, 'url': url};
      expect(
        meshPortableProject(
          keyFor('Config', unsafe),
          MeshModule.config,
          envelope('Config', unsafe),
        ),
        isNull,
      );
    }
  });

  test('foreign track and device rows are identity verified and durable inert only', () async {
    final track = <String, Object?>{
      'type': 1,
      'key': 'site@@@movie',
      'name': 'Chinese',
      'format': 'aac',
      'selected': 1,
    };
    final device = <String, Object?>{
      'uuid': '0123456789abcdef',
      'name': 'TV',
      'ip': '192.168.1.40',
      'type': 0,
    };
    for (final (kind, module, row) in [
      ('Track', MeshModule.tracks, track),
      ('Device', MeshModule.devices, device),
    ]) {
      final item = meshPortableProject(
        keyFor(kind, row),
        module,
        envelope(kind, row),
      )!;
      expect(await inbox.put(item), isTrue);
      expect(
        meshPortableProject(
          '${keyFor(kind, row)}0',
          module,
          envelope(kind, row),
        ),
        isNull,
      );
      expect(
        meshPortableProject(
          keyFor(kind, row),
          module,
          envelope(kind, {...row, 'trust': true}),
        ),
        isNull,
      );
    }
    final restored = MeshPortableInbox(
      dataDir: root.path,
      profile: '/test/profile',
      groupId: '0123456789abcdef',
      secureBackend: secure,
    );
    expect((await restored.records()).length, 2);
    final other = MeshPortableInbox(
      dataDir: root.path,
      profile: '/test/profile',
      groupId: 'fedcba9876543210',
      secureBackend: secure,
    );
    expect(await other.records(), isEmpty);
  });

  test('search, webHome and spider accept proven inert Android prefs, never caches', () async {
    for (final (module, name, type, value) in [
      (MeshModule.search, 'keyword', 'string', '["电影"]'),
      (MeshModule.webHome, 'web_home_extension', 'boolean', true),
      (MeshModule.spider, 'search_similarity', 'int', 42),
    ]) {
      final row = <String, Object?>{'name': name, 'type': type, 'value': value};
      final item = meshPortableProject(
        keyFor('pref', row),
        module,
        envelope('pref', row),
      )!;
      expect(await inbox.put(item), isTrue);
    }
    for (final name in [
      'cache_search',
      'search_cache',
      'git_cloud_accounts',
      'web_home_extension_user_sources',
    ]) {
      final row = <String, Object?>{
        'name': name,
        'type': 'string',
        'value': 'script-or-secret',
      };
      for (final module in [
        MeshModule.search,
        MeshModule.webHome,
        MeshModule.spider,
        MeshModule.loginState,
      ]) {
        expect(
          meshPortableProject(
            keyFor('pref', row),
            module,
            envelope('pref', row),
          ),
          isNull,
        );
      }
    }
    expect(await inbox.counts(), containsPair(MeshModule.search, 1));
  });

  test('wallpaper permits bounded PNG raster only, no SVG, scripts or arbitrary paths', () async {
    final png = Uint8List.fromList(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
      ),
    );
    final item = meshPortableProject(
      'file/wallpaper/wallpaper_1',
      MeshModule.wallpaper,
      png,
    )!;
    expect(await inbox.put(item), isTrue);
    expect(
      meshPortableProject(
        'file/wallpaper/../../outside.png',
        MeshModule.wallpaper,
        png,
      ),
      isNull,
    );
    expect(
      meshPortableProject(
        'file/wallpaper/wallpaper_1.svg',
        MeshModule.wallpaper,
        Uint8List.fromList(utf8.encode('<svg onload="evil()"/>')),
      ),
      isNull,
    );
  });

  test('login metadata is group/profile isolated secure storage only and never Git tokens', () async {
    final row = <String, Object?>{
      'name': 'login_state_snapshot',
      'type': 'string',
      'value': '{"entries":[{"path":"app/files/session.json","size":12,"modified":13}]}',
    };
    final item = meshPortableProject(
      keyFor('pref', row),
      MeshModule.loginState,
      envelope('pref', row),
    )!;
    expect(await inbox.put(item), isTrue);
    expect(secure.values, hasLength(1));
    expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(
      (await inbox.records(includeSensitive: true)).single.bytes,
      item.bytes,
    );
    expect(await inbox.records(), isEmpty);
    final other = MeshPortableInbox(
      dataDir: root.path,
      profile: '/other/profile',
      groupId: '0123456789abcdef',
      secureBackend: secure,
    );
    expect(await other.records(includeSensitive: true), isEmpty);
    expect(
      meshPortableProject(
        'secret/gitToken/abc',
        MeshModule.loginState,
        Uint8List.fromList([1]),
      ),
      isNull,
    );
    await inbox.clear();
    expect(secure.values, isEmpty);
  });

  test('symlink paths and inbox quotas fail closed before writes', () async {
    final target = Directory('${root.path}/outside')..createSync();
    final link = Link('${root.path}/lan-mesh-portable')
      ..createSync(target.path);
    final web = <String, Object?>{
      'name': 'web_home_extension',
      'type': 'boolean',
      'value': true,
    };
    final pref = meshPortableProject(
      keyFor('pref', web),
      MeshModule.webHome,
      envelope('pref', web),
    )!;
    expect(await inbox.put(pref), isFalse);
    expect(target.listSync(), isEmpty);
    link.deleteSync();
    for (var i = 0; i < MeshPortableInbox.maxModuleRecords; i++) {
      final device = <String, Object?>{
        'uuid': i.toRadixString(16).padLeft(16, '0'),
        'name': 'TV $i',
        'ip': '192.168.1.40',
        'type': 0,
      };
      expect(
        await inbox.put(
          meshPortableProject(
            keyFor('Device', device),
            MeshModule.devices,
            envelope('Device', device),
          )!,
        ),
        isTrue,
      );
    }
    final excess = <String, Object?>{
      'uuid': 'fedcba9876543210',
      'name': 'TV',
      'ip': '192.168.1.40',
      'type': 0,
    };
    expect(
      await inbox.put(
        meshPortableProject(
          keyFor('Device', excess),
          MeshModule.devices,
          envelope('Device', excess),
        )!,
      ),
      isFalse,
    );
    expect((await inbox.records()).length, MeshPortableInbox.maxModuleRecords);
  });

  test('secure-backend unavailability does not spill data into a plaintext fallback', () async {
    final row = <String, Object?>{
      'name': 'login_state_snapshot',
      'type': 'string',
      'value': '{"entries":[{"path":"app/files/session.json","size":12,"modified":13}]}',
    };
    final item = meshPortableProject(
      keyFor('pref', row),
      MeshModule.loginState,
      envelope('pref', row),
    )!;
    final broken = MeshPortableInbox(
      dataDir: root.path,
      profile: '/test/profile',
      groupId: '0123456789abcdef',
      secureBackend: _Unavailable(),
    );
    expect(await broken.put(item), isFalse);
    expect(await broken.records(includeSensitive: true), isEmpty);
    expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
    await expectLater(broken.clear(), throwsStateError);
  });

  test('portable source URLs reject private address syntax, private names and host paths', () {
    for (final url in [
      'http://[::1]/x',
      'http://2130706433/x',
      'http://127.1/x',
      'http://0x7f000001/x',
      'http://example.local/x',
      'http://foo.internal/x',
      'https://example.org/home/user/config',
      'https://example.org/%2e%2e/x',
      'http://169.254.1.1/x',
    ]) {
      expect(meshPortablePublicUrl(url), isFalse, reason: url);
    }
  });

  test(
    'inbox rejects absent groups, caps, symlinks and corrupt persisted records',
    () async {
      final row = <String, Object?>{
        'name': 'web_home_extension',
        'type': 'boolean',
        'value': true,
      };
      final item = meshPortableProject(
        keyFor('pref', row),
        MeshModule.webHome,
        envelope('pref', row),
      )!;
      final noGroup = MeshPortableInbox(
        dataDir: root.path,
        profile: '/test/profile',
        secureBackend: secure,
      );
      expect(await noGroup.put(item), isFalse);
      expect(await noGroup.records(), isEmpty);
      expect(
        meshPortableProject(item.key, item.module, Uint8List(1024 * 1024 + 1)),
        isNull,
      );
      expect(await inbox.put(item), isTrue);
      final file = root.listSync(recursive: true).whereType<File>().single;
      file.writeAsStringSync('{not json');
      expect(await inbox.records(), isEmpty);
    },
  );
}
