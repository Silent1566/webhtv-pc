import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_codec.dart';

import 'support/lan_mesh_codec/android_java_harness.dart';

const actor = '00000000-0000-0000-0000-000000000001';
const other = '00000000-0000-0000-0000-000000000002';
const revision = '00000000-0000-0000-0000-000000000101';
const eventId = '00000000-0000-0000-0000-000000000201';
String id(int n) => '00000000-0000-0000-0000-${n.toString().padLeft(12, '0')}';
String repeat(String char, int n) => List.filled(n, char).join();
final invalid = throwsA(isA<MeshException>());

MeshVersion version({
  String versionId = revision,
  Map<String, int> clock = const {other: 4, actor: 2},
  int modifiedAt = 1700000000101,
  String? text = 'body',
  bool inline = true,
}) {
  final body = text == null ? null : Uint8List.fromList(utf8.encode(text));
  return MeshVersion(
    id: versionId,
    clock: clock,
    modifiedAt: modifiedAt,
    size: body?.length ?? 0,
    hash: body == null ? null : Uint8List.fromList(sha256.convert(body).bytes),
    inline: inline ? body : null,
  );
}

MeshHistoryDeletion deletion({
  String identifier = eventId,
  String sourceId = other,
  int configType = -1,
  String scope = 'all',
  String historyKey = '历史\u0000🎬',
  String siteKey = '站点',
  String vodId = '影片',
  int deletedAt = 1700000000101,
}) => MeshHistoryDeletion(
  id: identifier,
  sourceId: sourceId,
  configType: configType,
  scope: scope,
  historyKey: historyKey,
  siteKey: siteKey,
  vodId: vodId,
  deletedAt: deletedAt,
);

MeshIndex index({
  String actorId = actor,
  int sequence = 0,
  Set<MeshModule> modules = const {MeshModule.history},
  Map<String, MeshEntry> entries = const {},
  Map<String, MeshHistoryDeletion> historyDeletes = const {},
}) => MeshIndex(
  actorId: actorId,
  sequence: sequence,
  modules: modules,
  entries: entries,
  historyDeletes: historyDeletes,
);

MeshIndex rich() => index(
  sequence: 0x7fffffffffffffff,
  modules: {MeshModule.keep, MeshModule.history},
  entries: {
    'pref/${repeat('c', 64)}': MeshEntry(
      MeshModule.history,
      version(
        versionId: id(103),
        modifiedAt: 1700000000103,
        text: '{"kind":"pref","value":"opaque"}',
      ),
    ),
    'opaque/keep/🎬': MeshEntry(
      MeshModule.keep,
      version(versionId: id(104), modifiedAt: 1700000000104, text: null),
    ),
    'db/keep/${repeat('b', 64)}': MeshEntry(
      MeshModule.keep,
      version(
        versionId: id(102),
        modifiedAt: 1700000000102,
        inline: false,
        text: '{"kind":"Keep","row":{"key":"site@@vod","type":0}}',
      ),
    ),
    'db/history/${repeat('a', 64)}': MeshEntry(
      MeshModule.history,
      version(text: '{"kind":"History","row":{"key":"站点@@影片🎬"}}'),
    ),
  },
  historyDeletes: {
    id(203): deletion(
      identifier: id(203),
      configType: 1,
      scope: 'item',
      deletedAt: 1700000000103,
    ),
    id(202): deletion(
      identifier: id(202),
      configType: 0,
      scope: 'site',
      deletedAt: 1700000000102,
    ),
    eventId: deletion(),
  },
);

Map<String, dynamic> fixtures() =>
    (jsonDecode(
          File('test/support/lan_mesh_codec/android_vectors.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>)['vectors']
        as Map<String, dynamic>;
Uint8List vector(String name) =>
    base64Decode(fixtures()[name]['base64'] as String);

/// Independent DataOutputStream-shaped input builder for hostile wire messages.
class Wire {
  final bytes = BytesBuilder(copy: false);
  void u8(int n) => bytes.add([n]);
  void i32(int n) =>
      bytes.add((ByteData(4)..setInt32(0, n)).buffer.asUint8List());
  void i64(int n) =>
      bytes.add((ByteData(8)..setInt64(0, n)).buffer.asUint8List());
  void raw(List<int> value) => bytes.add(value);
  void text(String value) {
    final encoded = <int>[];
    for (final c in value.codeUnits) {
      if (c > 0 && c < 128) {
        encoded.add(c);
      } else if (c < 2048) {
        encoded.addAll([192 | c >> 6, 128 | c & 63]);
      } else {
        encoded.addAll([224 | c >> 12, 128 | (c >> 6) & 63, 128 | c & 63]);
      }
    }
    raw([encoded.length >> 8, encoded.length & 255]);
    raw(encoded);
  }

  Uint8List take() => bytes.takeBytes();
}

Uint8List moduleWire(List<String> modules) {
  final wire = Wire()..u8(modules.length);
  for (final m in modules) {
    wire.text(m);
  }
  return wire.take();
}

Uint8List rawIndex({
  String actorId = actor,
  int sequence = 0,
  List<String> modules = const ['history'],
  List<String> keys = const [],
  String owner = 'history',
  int variants = 1,
  int kind = 0,
  int storage = 0,
  int size = 0,
  int inlineSize = 0,
  List<int>? hash,
  List<int> body = const [],
  String object = actor,
  String versionId = revision,
  List<String> actors = const [actor],
  int clockValue = 1,
  int modifiedAt = 0,
  int? entriesCount,
  int? clockCount,
  int? deletesCount,
  List<MeshHistoryDeletion> historyDeletes = const [],
}) {
  final wire = Wire()
    ..i32(0x4c4d4901)
    ..text(actorId)
    ..i64(sequence)
    ..i32(modules.length);
  for (final m in modules) {
    wire.text(m);
  }
  wire.i32(entriesCount ?? keys.length);
  for (final key in keys) {
    wire
      ..text(key)
      ..text(owner)
      ..i32(variants);
    for (int j = 0; j < variants; j++) {
      wire
        ..text(versionId)
        ..i32(clockCount ?? actors.length);
      for (final a in actors) {
        wire
          ..text(a)
          ..i64(clockValue);
      }
      wire
        ..i64(modifiedAt)
        ..u8(kind);
      if (kind != 0) {
        wire
          ..text(object)
          ..i64(size)
          ..raw(hash ?? List.filled(32, 0));
      }
      wire.u8(storage);
      if (storage == 1) {
        wire
          ..i32(inlineSize)
          ..raw(body);
      }
    }
  }
  wire.i32(deletesCount ?? historyDeletes.length);
  for (final d in historyDeletes) {
    wire
      ..text(d.id)
      ..text(d.sourceId)
      ..i32(d.configType)
      ..text(d.scope)
      ..text(d.historyKey)
      ..text(d.siteKey)
      ..text(d.vodId)
      ..i64(d.deletedAt);
  }
  return wire.take();
}

Future<void> main() async {
  group('original Android offline interoperability', () {
    test(
      'Dart encoding and digest equal original Java bytes for rich index',
      () {
        expect(MeshCodec.encode(rich()), vector('rich'));
        expect(MeshCodec.digest(rich()), fixtures()['rich']['digest']);
      },
    );
    test(
      'decodes original Java and re-encodes unchanged, including tombstones',
      () {
        final result = MeshCodec.decode(vector('rich'));
        expect(result.actorId, actor);
        expect(result.sequence, 0x7fffffffffffffff);
        expect(result.modules, {MeshModule.history, MeshModule.keep});
        expect(result.entries.length, 4);
        expect(result.historyDeletes.length, 3);
        expect(result.entries['opaque/keep/🎬']!.version.deleted, isTrue);
        expect(
          result.entries['db/keep/${repeat('b', 64)}']!.version.inline,
          isNull,
        );
        expect(result.historyDeletes[eventId]!.historyKey, '历史\u0000🎬');
        expect(MeshCodec.encode(result), vector('rich'));
        expect(MeshCodec.digest(result), fixtures()['rich']['digest']);
      },
    );
    test(
      'supports empty index and Modified UTF unpaired surrogate like Java',
      () {
        expect(MeshCodec.encode(index(modules: {})), vector('empty'));
        expect(
          MeshCodec.digest(index(modules: {})),
          fixtures()['empty']['digest'],
        );
        final odd = MeshCodec.decode(vector('surrogate'));
        expect(odd.entries.keys.single.codeUnits.last, 0xd800);
        expect(MeshCodec.encode(odd), vector('surrogate'));
        expect(MeshCodec.digest(odd), fixtures()['surrogate']['digest']);
      },
    );
    test('digest ignores local sequence, actor and inline storage choices', () {
      final source = rich();
      final relocated = index(
        actorId: other,
        sequence: 3,
        modules: source.modules,
        historyDeletes: source.historyDeletes,
        entries: {
          for (final row in source.entries.entries)
            row.key: MeshEntry(
              row.value.module,
              MeshVersion(
                id: row.value.version.id,
                clock: Map.fromEntries(
                  row.value.version.clock.entries.toList().reversed,
                ),
                modifiedAt: row.value.version.modifiedAt,
                size: row.value.version.size,
                hash: row.value.version.hash,
              ),
            ),
        },
      );
      expect(MeshCodec.digest(relocated), fixtures()['rich']['digest']);
    });
  });

  group('bounded module request codec', () {
    test('writes only explicitly selected modules in Android enum order', () {
      expect(
        MeshCodec.modules({MeshModule.keep, MeshModule.history}),
        moduleWire(['history', 'keep']),
      );
      expect(MeshCodec.modules({MeshModule.keep}), moduleWire(['keep']));
      expect(MeshCodec.readModules(moduleWire(['keep'])), {MeshModule.keep});
      expect(() => MeshCodec.modules({}), invalid);
    });
    test(
      'Android all-known request is intersected without negotiating extras',
      () {
        expect(MeshCodec.readModules(vector('modules')), {
          MeshModule.history,
          MeshModule.keep,
        });
        expect(
          MeshCodec.readModules(moduleWire(['config', 'spider'])),
          isEmpty,
        );
        expect(MeshCodec.readModules(moduleWire(['keep', 'history'])), {
          MeshModule.history,
          MeshModule.keep,
        });
      },
    );
    test(
      'rejects empty, duplicate, unknown, malformed or oversized requests',
      () {
        for (final bytes in [
          Uint8List(0),
          Uint8List.fromList([0]),
          Uint8List.fromList([14]),
          moduleWire(['history', 'history']),
          moduleWire(['unknown']),
          Uint8List.fromList([
            ...moduleWire(['history']),
            0,
          ]),
          Uint8List(1025),
          Uint8List.fromList([1, 0, 1, 0xff]),
        ]) {
          expect(() => MeshCodec.readModules(bytes), invalid);
        }
      },
    );
  });

  group('strict index validation', () {
    test('validates actor UUID and negative sequence before entries', () {
      for (final uuid in [
        '',
        'not-a-uuid',
        actor.toUpperCase().replaceFirst('0', 'A'),
        '$actor\n',
      ]) {
        expect(() => MeshCodec.decode(rawIndex(actorId: uuid)), invalid);
      }
      expect(() => MeshCodec.decode(rawIndex(sequence: -1)), invalid);
    });
    test('rejects every truncation, trailing bytes, bad magic and >16MiB', () {
      final bytes = vector('rich');
      for (var n = 0; n < bytes.length; n++) {
        expect(
          () => MeshCodec.decode(Uint8List.sublistView(bytes, 0, n)),
          invalid,
          reason: 'prefix $n',
        );
      }
      expect(
        () => MeshCodec.decode(Uint8List.fromList([...bytes, 0])),
        invalid,
      );
      final badMagic = Uint8List.fromList(bytes)..[0] = 0;
      expect(() => MeshCodec.decode(badMagic), invalid);
      expect(() => MeshCodec.decode(Uint8List(16 * 1024 * 1024 + 1)), invalid);
    });
    test('rejects unsorted modules, keys, clocks and duplicate revisions', () {
      for (final bytes in [
        rawIndex(modules: ['keep', 'history']),
        rawIndex(modules: ['history', 'history']),
        rawIndex(modules: ['config']),
        rawIndex(keys: ['z', 'a']),
        rawIndex(keys: ['a', 'a']),
        rawIndex(keys: ['a', 'b']),
        rawIndex(keys: ['a'], actors: [other, actor]),
        rawIndex(keys: ['a'], actors: [actor, actor]),
        rawIndex(keys: ['a'], variants: 0),
        rawIndex(keys: ['a'], variants: 2),
      ]) {
        expect(() => MeshCodec.decode(bytes), invalid);
      }
    });
    test(
      'enforces count limits before allocating or reading their contents',
      () {
        for (final count in [-1, 24001, 0x7fffffff]) {
          expect(
            () => MeshCodec.decode(rawIndex(entriesCount: count)),
            invalid,
          );
          expect(
            () => MeshCodec.decode(rawIndex(deletesCount: count)),
            invalid,
          );
        }
        for (final count in [-1, 0, 33, 0x7fffffff]) {
          expect(
            () => MeshCodec.decode(rawIndex(keys: ['a'], clockCount: count)),
            invalid,
          );
        }
        expect(
          () => MeshCodec.decode(rawIndex(keys: ['a'], clockValue: 0)),
          invalid,
        );
        expect(
          () => MeshCodec.decode(rawIndex(keys: ['a'], clockValue: -1)),
          invalid,
        );
        expect(
          () => MeshCodec.decode(rawIndex(keys: ['a'], modifiedAt: -1)),
          invalid,
        );
      },
    );
    test(
      'rejects file data, cross-module ownership and noncanonical special keys',
      () {
        for (final key in [
          'file/a',
          'file',
          'db/keep/x',
          'db/config/x',
          'pref/cache',
          'pref/cache/${repeat('a', 64)}',
          'pref/accounts/x',
        ]) {
          expect(
            () => MeshCodec.decode(rawIndex(keys: [key])),
            invalid,
            reason: key,
          );
          expect(
            () => MeshCodec.encode(
              index(entries: {key: MeshEntry(MeshModule.history, version())}),
            ),
            invalid,
            reason: key,
          );
        }
        expect(() => MeshCodec.decode(rawIndex(keys: ['a'], kind: 2)), invalid);
        expect(
          () => MeshCodec.decode(rawIndex(keys: ['a'], owner: 'keep')),
          invalid,
        );
        expect(() => MeshCodec.decode(rawIndex(keys: ['a'], kind: 3)), invalid);
        expect(
          () => MeshCodec.decode(rawIndex(keys: ['a'], storage: 2)),
          invalid,
        );
        expect(
          () => MeshCodec.decode(rawIndex(keys: ['a'], storage: 1)),
          invalid,
        );
      },
    );
    test(
      'allows same-module opaque records without treating them as DB rows',
      () {
        for (final key in [
          'pref/${repeat('e', 64)}',
          'synthetic/history',
          '条目/🎬',
          repeat('界', 8192),
        ]) {
          final source = index(
            entries: {key: MeshEntry(MeshModule.history, version())},
          );
          expect(MeshCodec.decode(MeshCodec.encode(source)).entries.keys, [
            key,
          ]);
        }
      },
    );
    test(
      'validates key text and Java Modified UTF instead of standard UTF-8',
      () {
        for (final key in [
          '',
          'a\n',
          'a\u007f',
          'a\u0085',
          repeat('a', 8193),
        ]) {
          expect(() => MeshCodec.decode(rawIndex(keys: [key])), invalid);
          expect(
            () => MeshCodec.encode(
              index(entries: {key: MeshEntry(MeshModule.history, version())}),
            ),
            invalid,
          );
        }
        final header = (Wire()..i32(0x4c4d4901)).take();
        for (final malformed in [
          [0],
          [0xc0],
          [0xc1, 0x81],
          [0xe0, 0x80, 0x81],
          [0xc2, 0x20],
          [0xf0, 0x9f, 0x8e, 0xac],
          [0xff],
        ]) {
          final wire = Wire()
            ..raw(header)
            ..raw([0, malformed.length])
            ..raw(malformed);
          expect(() => MeshCodec.decode(wire.take()), invalid);
          // Use deletion text so a wrong UTF decoder cannot be masked by a UUID
          // or key validation failure elsewhere in the same message.
          final deletionWire = rawIndex(
            historyDeletes: [deletion(historyKey: 'x')],
          );
          expect(
            MeshCodec.decode(deletionWire).historyDeletes[eventId]!.historyKey,
            'x',
          );
          final keyOffset =
              deletionWire.length -
              2 -
              utf8.encode('影片').length -
              8 -
              2 -
              utf8.encode('站点').length -
              3;
          final badText = Uint8List.fromList([
            ...deletionWire.sublist(0, keyOffset),
            0,
            malformed.length,
            ...malformed,
            ...deletionWire.sublist(keyOffset + 3),
          ]);
          expect(
            () => MeshCodec.decode(badText),
            invalid,
            reason: 'malformed deletion MUTF $malformed',
          );
        }
      },
    );
    test('validates portable object UUID and payload hash independently', () {
      final bytes = vector('rich');
      final plain = utf8.encode('{"kind":"History","row":{"key":"站点@@影片🎬"}}');
      int find(List<int> needle) {
        for (int i = 0; i <= bytes.length - needle.length; i++) {
          if (List.generate(needle.length, (n) => bytes[i + n]).join(',') ==
              needle.join(',')) {
            return i;
          }
        }
        throw StateError('Fixture field missing');
      }

      final payload = Uint8List.fromList(bytes)..[find(plain)] ^= 1;
      expect(() => MeshCodec.decode(payload), invalid);
      final hash = Uint8List.fromList(bytes)
        ..[find(sha256.convert(plain).bytes)] ^= 1;
      expect(() => MeshCodec.decode(hash), invalid);
      // A valid-format UUID is still invalid when not the derived portable ID.
      final marker = utf8.encode(revision);
      final start =
          find(marker) + marker.length + 4 + 2 * (2 + 36 + 8) + 8 + 1 + 2;
      final object = Uint8List.fromList(bytes);
      object[start] = object[start] == 97 ? 98 : 97;
      expect(() => MeshCodec.decode(object), invalid);
    });
    test('validates UUIDs, metadata, tombstones, sizes and inline hashes on encode', () {
      final v = version();
      for (final broken in [
        version(versionId: 'BAD'),
        version(clock: {}),
        version(clock: {'bad': 1}),
        version(clock: {actor: 0}),
        version(clock: {actor: -1}),
        version(modifiedAt: -1),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: 1,
          hash: null,
        ),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: 0,
          hash: null,
          inline: Uint8List(0),
        ),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: -1,
          hash: Uint8List(32),
        ),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: 8 * 1024 * 1024 + 1,
          hash: Uint8List(32),
        ),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: 0,
          hash: Uint8List(31),
        ),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: 4,
          hash: Uint8List(32),
          inline: v.inline,
        ),
        MeshVersion(
          id: revision,
          clock: v.clock,
          modifiedAt: 0,
          size: 3,
          hash: v.hash,
          inline: v.inline,
        ),
        version(text: repeat('x', 8193)),
        version(clock: {for (int n = 1; n <= 33; n++) id(n): 1}),
      ]) {
        final source = index(
          entries: {'a': MeshEntry(MeshModule.history, broken)},
        );
        expect(() => MeshCodec.encode(source), invalid);
        expect(() => MeshCodec.digest(source), invalid);
      }
      expect(
        () => MeshCodec.encode(
          index(actorId: actor.toUpperCase().replaceFirst('0', 'A')),
        ),
        invalid,
      );
      expect(() => MeshCodec.encode(index(sequence: -1)), invalid);
      expect(
        () => MeshCodec.encode(
          index(
            entries: {
              'a': MeshEntry(MeshModule.history, v),
              'b': MeshEntry(MeshModule.history, v),
            },
          ),
        ),
        invalid,
      );
    });
    test(
      'enforces total inline and item bounds but permits maximum data size',
      () {
        final blob = Uint8List(8192);
        final hash = Uint8List.fromList(sha256.convert(blob).bytes);
        MeshEntry entry(int n) => MeshEntry(
          MeshModule.history,
          MeshVersion(
            id: id(n),
            clock: const {actor: 1},
            modifiedAt: 0,
            size: blob.length,
            hash: hash,
            inline: blob,
          ),
        );
        final allowed = index(
          entries: {for (int n = 1; n <= 512; n++) 'opaque/$n': entry(n)},
        );
        expect(MeshCodec.decode(MeshCodec.encode(allowed)).entries.length, 512);
        final over = index(
          entries: {...allowed.entries, 'overflow': entry(513)},
        );
        expect(() => MeshCodec.encode(over), invalid);
        expect(() => MeshCodec.digest(over), invalid);
        // Split two individually valid messages into a 513-record wire index.
        // Independent wire composition exercises the decode cumulative limit.
        final encoded = MeshCodec.encode(allowed);
        final extra = MeshCodec.encode(
          index(entries: {'zz-overflow': entry(513)}),
        );
        final headerSize = 4 + 2 + 36 + 8 + 4 + 2 + 7;
        final combined = Uint8List.fromList([
          ...encoded.sublist(0, headerSize),
          0,
          0,
          2,
          1,
          ...encoded.sublist(headerSize + 4, encoded.length - 4),
          ...extra.sublist(headerSize + 4, extra.length - 4),
          0,
          0,
          0,
          0,
        ]);
        expect(() => MeshCodec.decode(combined), invalid);
        // Prove the combined message is otherwise valid by dropping one full
        // record and adjusting the count, while keeping the same appended row.
        final reduced = MeshCodec.encode(
          index(
            entries: {
              for (final row in allowed.entries.entries.take(511))
                row.key: row.value,
              'zz-overflow': entry(513),
            },
          ),
        );
        expect(MeshCodec.decode(reduced).entries.length, 512);
        final many = index(
          entries: {
            for (int n = 1; n <= 24001; n++)
              'opaque/$n': MeshEntry(
                MeshModule.history,
                version(versionId: id(n), text: null),
              ),
          },
        );
        expect(() => MeshCodec.encode(many), invalid);
        final big = index(
          entries: {
            'opaque': MeshEntry(
              MeshModule.history,
              MeshVersion(
                id: revision,
                clock: const {actor: 1},
                modifiedAt: 0,
                size: 8 * 1024 * 1024,
                hash: Uint8List(32),
              ),
            ),
          },
        );
        expect(
          MeshCodec.decode(MeshCodec.encode(big))
              .entries['opaque']!
              .version
              .size,
          8 * 1024 * 1024,
        );
      },
    );
    test(
      'enforces 16MiB output limit for encode and digest even without inline',
      () {
        final long = repeat('界', 8186);
        // Keys must be valid by themselves, otherwise the byte-limit test could
        // pass because key length rather than overall wire length was rejected.
        final valid = index(
          entries: {
            for (int n = 1; n <= 700; n++)
              '$long/${n.toString().padLeft(4, '0')}': MeshEntry(
                MeshModule.history,
                version(versionId: id(n), text: null),
              ),
          },
        );
        final first = valid.entries.entries.first;
        expect(
          MeshCodec.decode(
            MeshCodec.encode(index(entries: {first.key: first.value})),
          ).entries.length,
          1,
        );
        expect(() => MeshCodec.encode(valid), invalid);
        expect(() => MeshCodec.digest(valid), invalid);
      },
    );
    test(
      'validates deletion ownership, identifiers, scope, bounds and sort order',
      () {
        for (final d in [
          deletion(identifier: 'bad'),
          deletion(sourceId: 'bad'),
          deletion(scope: 'unknown'),
          deletion(deletedAt: 0),
          deletion(deletedAt: -1),
          deletion(historyKey: repeat('x', 8193)),
          deletion(siteKey: repeat('x', 8193)),
          deletion(vodId: repeat('x', 8193)),
          deletion(configType: 0x80000000),
        ]) {
          expect(
            () => MeshCodec.encode(index(historyDeletes: {d.id: d})),
            invalid,
          );
          expect(
            () => MeshCodec.digest(index(historyDeletes: {d.id: d})),
            invalid,
          );
        }
        expect(
          () => MeshCodec.encode(index(historyDeletes: {other: deletion()})),
          invalid,
        );
        expect(
          () => MeshCodec.encode(
            index(
              modules: {MeshModule.keep},
              historyDeletes: {eventId: deletion()},
            ),
          ),
          invalid,
        );
        expect(
          () => MeshCodec.decode(
            rawIndex(
              historyDeletes: [
                deletion(identifier: id(202)),
                deletion(),
              ],
            ),
          ),
          invalid,
        );
        expect(
          () => MeshCodec.decode(
            rawIndex(historyDeletes: [deletion(), deletion()]),
          ),
          invalid,
        );
      },
    );
    test(
      'all invalid data errors are static and do not echo private input',
      () {
        const private = 'private-field-do-not-log';
        try {
          MeshCodec.decode(rawIndex(keys: [private], versionId: private));
          fail('must reject');
        } on MeshException catch (error) {
          expect(error.toString(), isNot(contains(private)));
        }
      },
    );
  });

  test('original Java independently decodes Dart and returns matching bytes/digests', () async {
    final harness = await AndroidJavaHarness.compile();
    try {
      final fresh = await harness.run('fixtures');
      final fixed = fixtures();
      for (final line in const LineSplitter().convert(fresh)) {
        final parts = line.split('\t');
        expect(parts[1], fixed[parts[0]]['base64']);
        if (parts.length > 2) expect(parts[2], fixed[parts[0]]['digest']);
      }
      final names = ['empty', 'rich', 'surrogate'];
      final sources = [
        index(modules: {}),
        rich(),
        MeshCodec.decode(vector('surrogate')),
      ];
      final reply = await harness.run(
        'verify',
        input: sources.map((s) => base64Encode(MeshCodec.encode(s))).toList(),
      );
      final lines = const LineSplitter().convert(reply);
      expect(lines.length, names.length);
      for (int n = 0; n < names.length; n++) {
        final parts = lines[n].split('\t');
        expect(parts[1], fixed[names[n]]['base64']);
        expect(parts[2], MeshCodec.digest(sources[n]));
      }
      final requests = [
        MeshCodec.modules({MeshModule.history}),
        MeshCodec.modules({MeshModule.keep}),
        MeshCodec.modules({MeshModule.keep, MeshModule.history}),
      ].map(base64Encode).toList();
      final modulesReply = await harness.run('verify-modules', input: requests);
      expect(const LineSplitter().convert(modulesReply), requests);
    } finally {
      await harness.dispose();
    }
  }, skip: await AndroidJavaHarness.unavailableReason());

  test(
    'full v1 reader accepts Android db keys and portable multi-version indexes',
    () {
      for (final row in const [
        ('db/config/main', 'config'),
        ('db/site/main', 'config'),
        ('db/live/main', 'config'),
        ('db/track/main', 'tracks'),
        ('db/device/main', 'devices'),
        ('file/login/profile.json', 'loginState'),
        ('file/mpv/profile.json', 'mpvConfig'),
        ('file/wallpaper/main.jpg', 'wallpaper'),
        ('file/shared/TV/CustomCsp/site.js', 'config'),
        ('file/shared/script.js', 'spider'),
        ('pref/example', 'settings'),
        ('secret/gitToken/value', 'loginState'),
        ('relay/peer', 'remoteRelay'),
      ]) {
        final bytes = rawIndex(
          modules: [row.$2],
          keys: [row.$1],
          owner: row.$2,
        );
        expect(MeshCodec.decodeFull(bytes).entries.keys, [
          row.$1,
        ], reason: row.$1);
      }
      for (final row in const [
        ('file/login/../secret', 'loginState'),
        ('file/login/%2e%2e/secret', 'loginState'),
        ('file/login//secret', 'loginState'),
        ('file/shared/TV/CustomCsp/site.js', 'spider'),
        ('pref/cache/value', 'spider'),
        ('pref/accounts/value', 'settings'),
        ('db/track/main', 'devices'),
        ('db/config', 'config'),
        ('secret/gitToken/value', 'settings'),
        ('relay/peer', 'spider'),
      ]) {
        expect(
          () => MeshCodec.decodeFull(
            rawIndex(modules: [row.$2], keys: [row.$1], owner: row.$2),
          ),
          invalid,
          reason: row.$1,
        );
      }

      for (final row in [
        ('pref/cache/${repeat('a', 64)}', 'webHome', 'webHome'),
        ('pref/cache/${repeat('a', 64)}', 'webHome', 'spider'),
        ('pref/accounts/${repeat('b', 64)}', 'loginState', 'settings'),
        ('pref/accounts/${repeat('b', 64)}', 'loginState', 'spider'),
        ('file/shared/TV/CustomCsp', 'config', 'spider'),
        ('file/shared/TV/CustomCsp/site.js', 'config', 'spider'),
        ('file/shared/TV/CustomCsp/site.js', 'config', 'webHome'),
      ]) {
        final wire = rawIndex(modules: [row.$3], keys: [row.$1], owner: row.$2);
        final decoded = MeshCodec.decodeFull(wire);
        expect(decoded.entries.keys, [row.$1], reason: row.toString());
        expect(() => MeshCodec.encode(decoded), returnsNormally);
      }
      final legacy =
          'pref/${sha256.convert(utf8.encode('["pref","ai_config"]'))}';
      for (final module in ['spider', 'settings']) {
        expect(
          MeshCodec.decodeFull(
            rawIndex(modules: [module], keys: [legacy], owner: 'spider'),
          ).entries.keys,
          [legacy],
        );
      }
      expect(
        () => MeshCodec.decodeFull(
          rawIndex(modules: ['webHome'], keys: [legacy], owner: 'spider'),
        ),
        invalid,
      );
      for (final row in [
        ('pref/cache/${repeat('a', 64)}', 'settings', 'settings'),
        ('pref/accounts/${repeat('b', 64)}', 'webHome', 'webHome'),
        ('file/shared/TV/CustomCsp/site.js', 'config', 'settings'),
      ]) {
        expect(
          () => MeshCodec.decodeFull(
            rawIndex(modules: [row.$3], keys: [row.$1], owner: row.$2),
          ),
          invalid,
        );
      }

      final multi = index(
        modules: {MeshModule.config},
        entries: {
          'db/site/main': MeshEntry.withVersions(MeshModule.config, [
            version(versionId: id(102), text: null),
            version(versionId: id(103), text: null),
          ]),
        },
      );
      final encoded = MeshCodec.encode(multi);
      expect(
        MeshCodec.decodeFull(encoded).entries.values.single.versions,
        hasLength(2),
      );
      expect(() => MeshCodec.decode(encoded), invalid);
    },
  );
}
