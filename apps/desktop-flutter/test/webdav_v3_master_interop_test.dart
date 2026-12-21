import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_v3_master.dart';

import 'support/webdav_v3/master_peer.dart';

const _actor = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const _secondActor = '44444444-4444-4444-4444-444444444444';
const _externalVersion = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const _package = 'cccccccc-cccc-cccc-cccc-cccccccccccc';
const _opaqueObject = 'dddddddd-dddd-dddd-dddd-dddddddddddd';
const _opaqueVersion = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';
const _tombstoneVersion = 'ffffffff-ffff-ffff-ffff-ffffffffffff';
const _deletion = '11111111-1111-1111-1111-111111111111';
const _retired = '22222222-2222-2222-2222-222222222222';
const _zipMember = '33333333-3333-3333-3333-333333333333';

final _skipForMissingJavaOrAndroidSources =
    WebDavMasterJavaPeer.unavailableReason ?? false;

void main() {
  group('Android WebDAV v3 master interoperability', () {
    Directory? javaRoot;
    WebDavMasterJavaPeer? peer;

    setUpAll(() async {
      final root = await WebDavMasterJavaPeer.compile();
      javaRoot = root;
      peer = await WebDavMasterJavaPeer.start(root);
    });

    tearDownAll(() async {
      await peer?.close();
      final root = javaRoot;
      if (root != null && await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    test(
      'round-trips bounded masters through both real Android codec directions',
      () async {
        final expected = _fixture();
        final dartBytes = WebDavV3MasterCodec.encode(expected);
        final androidEcho = WebDavV3MasterCodec.decode(
          await peer!.roundTrip(dartBytes),
        );
        _expectSameMaster(androidEcho, expected);

        final androidBytes = await peer!.encodeMaster();
        _expectSameMaster(WebDavV3MasterCodec.decode(androidBytes), expected);
      },
    );

    test(
      'rejects an invalid master fixture in Android source validation',
      () async {
        final invalid = Uint8List.fromList(
          utf8.encode(
            '''
{"format":"webhtv-webdav-master","version":1,"generation":1,"entries":[{"key":"db/history/item","module":"history","versions":[{"id":"bad-id","clock":{"$_actor":1},"object":null,"hash":null,"size":0,"modifiedAt":1,"file":false,"inline":null}]}],"packages":[],"retired":[],"historyDeletes":[]}''',
          ),
        );
        expect(await peer!.rejects(invalid), isTrue);
      },
    );

    test(
      'accepts each side ZIP output with the other side validator',
      () async {
        final content = Uint8List.fromList(
          List<int>.generate(4097, (index) => (index * 41 + 17) & 0xff),
        );
        final dartZip = webDavV3Pack({_zipMember: content});
        expect(await peer!.unpackZip(_zipMember, dartZip), content);

        final androidZip = await peer!.packZip(_zipMember, content);
        expect(webDavV3Unpack(androidZip, {_zipMember})[_zipMember], content);
      },
    );
  }, skip: _skipForMissingJavaOrAndroidSources);
}

WebDavV3Master _fixture() {
  final externalBytes = _externalBytes();
  final opaqueBytes = _opaqueBytes();
  return WebDavV3Master(
    generation: 37,
    entries: {
      'db/history/item': WebDavV3Entry(
        module: WebDavV3Module.history,
        versions: [
          WebDavV3Version(
            id: _externalVersion,
            clock: {_actor: 4, _secondActor: 2},
            object: _package,
            hash: _sha(externalBytes),
            size: externalBytes.length,
            modifiedAt: 1700000000001,
            file: false,
          ),
        ],
      ),
      'pref/random/future': WebDavV3Entry(
        module: WebDavV3Module.remoteRelay,
        versions: [
          WebDavV3Version(
            id: _opaqueVersion,
            clock: {_actor: 3, _secondActor: 1},
            object: _opaqueObject,
            hash: _sha(opaqueBytes),
            size: opaqueBytes.length,
            modifiedAt: 1700000000002,
            file: false,
            inline: opaqueBytes,
          ),
        ],
      ),
      'db/keep/deleted': WebDavV3Entry(
        module: WebDavV3Module.keep,
        versions: [
          WebDavV3Version(
            id: _tombstoneVersion,
            clock: {_actor: 5},
            object: null,
            hash: null,
            size: 0,
            modifiedAt: 1700000000003,
            file: false,
          ),
        ],
      ),
    },
    packages: {
      _package: WebDavV3Package(
        id: _package,
        module: WebDavV3Module.history,
        hash: _packageHash(),
        size: 765432,
        members: {_externalVersion},
      ),
    },
    retired: {_retired: 1700000000004},
    historyDeletes: {
      _deletion: WebDavV3HistoryDeletion(
        id: _deletion,
        sourceId: _package,
        configType: 3,
        scope: 'site',
        historyKey: 'vod@@@episode-9',
        siteKey: 'vod',
        vodId: 'episode-9',
        deletedAt: 1700000000005,
      ),
    },
  );
}

Uint8List _externalBytes() => Uint8List.fromList(
  List<int>.generate(257, (index) => (index * 29 + 5) & 0xff),
);

Uint8List _opaqueBytes() => Uint8List.fromList(
  List<int>.generate(513, (index) => (index * 73 + 19) & 0xff),
);

Uint8List _packageHash() => Uint8List.fromList(
  List<int>.generate(32, (index) => (index * 13 + 7) & 0xff),
);

Uint8List _sha(List<int> bytes) =>
    Uint8List.fromList(crypto.sha256.convert(bytes).bytes);

void _expectSameMaster(WebDavV3Master actual, WebDavV3Master expected) {
  expect(actual.generation, expected.generation);
  expect(actual.entries.keys, unorderedEquals(expected.entries.keys));
  for (final key in expected.entries.keys) {
    final actualEntry = actual.entries[key]!;
    final expectedEntry = expected.entries[key]!;
    expect(actualEntry.module, expectedEntry.module, reason: key);
    expect(actualEntry.versions, hasLength(expectedEntry.versions.length));
    for (var index = 0; index < expectedEntry.versions.length; index++) {
      final actualVersion = actualEntry.versions[index];
      final expectedVersion = expectedEntry.versions[index];
      expect(actualVersion.id, expectedVersion.id, reason: key);
      expect(actualVersion.clock, expectedVersion.clock, reason: key);
      expect(actualVersion.object, expectedVersion.object, reason: key);
      _expectBytes(actualVersion.hash, expectedVersion.hash, key);
      expect(actualVersion.size, expectedVersion.size, reason: key);
      expect(actualVersion.modifiedAt, expectedVersion.modifiedAt, reason: key);
      expect(actualVersion.file, expectedVersion.file, reason: key);
      _expectBytes(actualVersion.inline, expectedVersion.inline, key);
    }
  }
  expect(actual.packages.keys, unorderedEquals(expected.packages.keys));
  for (final id in expected.packages.keys) {
    final actualPackage = actual.packages[id]!;
    final expectedPackage = expected.packages[id]!;
    expect(actualPackage.id, expectedPackage.id);
    expect(actualPackage.module, expectedPackage.module);
    _expectBytes(actualPackage.hash, expectedPackage.hash, id);
    expect(actualPackage.size, expectedPackage.size);
    expect(actualPackage.members, unorderedEquals(expectedPackage.members));
  }
  expect(actual.retired, expected.retired);
  expect(
    actual.historyDeletes.keys,
    unorderedEquals(expected.historyDeletes.keys),
  );
  for (final id in expected.historyDeletes.keys) {
    final actualEvent = actual.historyDeletes[id]!;
    final expectedEvent = expected.historyDeletes[id]!;
    expect(actualEvent.id, expectedEvent.id);
    expect(actualEvent.sourceId, expectedEvent.sourceId);
    expect(actualEvent.configType, expectedEvent.configType);
    expect(actualEvent.scope, expectedEvent.scope);
    expect(actualEvent.historyKey, expectedEvent.historyKey);
    expect(actualEvent.siteKey, expectedEvent.siteKey);
    expect(actualEvent.vodId, expectedEvent.vodId);
    expect(actualEvent.deletedAt, expectedEvent.deletedAt);
  }
}

void _expectBytes(Uint8List? actual, Uint8List? expected, String reason) {
  if (expected == null) {
    expect(actual, isNull, reason: reason);
  } else {
    expect(actual, orderedEquals(expected), reason: reason);
  }
}
