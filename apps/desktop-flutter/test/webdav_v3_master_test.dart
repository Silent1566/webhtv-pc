import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_v3_master.dart';

const _actor = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const _version = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const _object = 'cccccccc-cccc-cccc-cccc-cccccccccccc';
const _package = 'dddddddd-dddd-dddd-dddd-dddddddddddd';

void main() {
  group('Android WebDAV v3 master codec', () {
    test(
      'round-trips null-object deletion, inline records and opaque modules',
      () {
        final inline = Uint8List.fromList(utf8.encode('{"kind":"History"}'));
        final master = WebDavV3Master(
          generation: 7,
          entries: {
            'db/history/item': WebDavV3Entry(
              module: WebDavV3Module.history,
              versions: [
                WebDavV3Version(
                  id: _version,
                  clock: {_actor: 1},
                  object: _object,
                  hash: Uint8List.fromList(crypto.sha256.convert(inline).bytes),
                  size: inline.length,
                  modifiedAt: 900,
                  file: false,
                  inline: inline,
                ),
              ],
            ),
            'pref/random/future': WebDavV3Entry(
              module: WebDavV3Module.remoteRelay,
              versions: [
                WebDavV3Version(
                  id: _package,
                  clock: {_actor: 2},
                  object: null,
                  hash: null,
                  size: 0,
                  modifiedAt: 901,
                  file: false,
                ),
              ],
            ),
          },
          historyDeletes: {
            _actor: WebDavV3HistoryDeletion(
              id: _actor,
              sourceId: _package,
              configType: 0,
              scope: 'item',
              historyKey: 'vod@@@item',
              siteKey: 'vod',
              vodId: 'item',
              deletedAt: 901,
            ),
          },
        );
        final decoded = WebDavV3MasterCodec.decode(
          WebDavV3MasterCodec.encode(master),
        );
        expect(decoded.generation, 7);
        expect(
          decoded.entries['pref/random/future']!.module,
          WebDavV3Module.remoteRelay,
        );
        expect(
          decoded.entries['pref/random/future']!.versions.single.object,
          isNull,
        );
        expect(
          decoded.entries['db/history/item']!.versions.single.inline,
          inline,
        );
        expect(decoded.historyDeletes[_actor]!.scope, 'item');
      },
    );

    test('validates external package member references and strict IDs', () {
      final bytes = Uint8List.fromList(utf8.encode('remote data'));
      final version = WebDavV3Version(
        id: _version,
        clock: {_actor: 1},
        object: _package,
        hash: Uint8List.fromList(crypto.sha256.convert(bytes).bytes),
        size: bytes.length,
        modifiedAt: 42,
        file: false,
      );
      final master = WebDavV3Master(
        generation: 1,
        entries: {
          'db/custom/item': WebDavV3Entry(
            module: WebDavV3Module.settings,
            versions: [version],
          ),
        },
        packages: {
          _package: WebDavV3Package(
            id: _package,
            module: WebDavV3Module.settings,
            hash: Uint8List(32),
            size: 99,
            members: {_version},
          ),
        },
      );
      expect(
        WebDavV3MasterCodec.decode(WebDavV3MasterCodec.encode(master))
            .packages[_package]!
            .members,
        {_version},
      );
      expect(
        () => WebDavV3MasterCodec.encode(WebDavV3Master(generation: 0)),
        throwsFormatException,
      );
    });

    test('rejects duplicate keys, excess nesting, noncanonical keys, and bad hashes', () {
      final duplicate =
          '{"format":"webhtv-webdav-master","format":"webhtv-webdav-master"}';
      expect(
        () => WebDavV3MasterCodec.decode(
          Uint8List.fromList(utf8.encode(duplicate)),
        ),
        throwsFormatException,
      );
      final nested =
          '{"format":"webhtv-webdav-master","version":1,"generation":1,"entries":[],"packages":[],"retired":[],"historyDeletes":${List.filled(66, '[').join()}0${List.filled(66, ']').join()}}';
      expect(
        () =>
            WebDavV3MasterCodec.decode(Uint8List.fromList(utf8.encode(nested))),
        throwsFormatException,
      );
      final invalid = WebDavV3Master(
        generation: 1,
        entries: {
          'bad\u0000key': WebDavV3Entry(
            module: WebDavV3Module.history,
            versions: [
              WebDavV3Version(
                id: _version,
                clock: {_actor: 1},
                object: null,
                hash: null,
                size: 0,
                modifiedAt: 1,
                file: false,
              ),
            ],
          ),
        },
      );
      expect(() => WebDavV3MasterCodec.encode(invalid), throwsFormatException);
      final goodInline = Uint8List.fromList(utf8.encode('{}'));
      final badHash = WebDavV3Master(
        generation: 1,
        entries: {
          'db/history/item': WebDavV3Entry(
            module: WebDavV3Module.history,
            versions: [
              WebDavV3Version(
                id: _version,
                clock: {_actor: 1},
                object: _object,
                hash: Uint8List(32),
                size: goodInline.length,
                modifiedAt: 1,
                file: false,
                inline: goodInline,
              ),
            ],
          ),
        },
      );
      expect(() => WebDavV3MasterCodec.encode(badHash), throwsFormatException);
    });
  });
}
