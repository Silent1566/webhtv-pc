import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_crypto.dart';

import 'support/webdav_v3/java_peer.dart';

const _passphrase = 'WebDAV 🧷 exact passphrase';
const _context = 'manifest-v3';
final _salt = Uint8List.fromList(List<int>.generate(16, (index) => index + 1));
Uint8List _bytes(int length) =>
    Uint8List.fromList(List<int>.generate(length, (index) => index % 251));

void main() {
  group('WebDAV v3 stream crypto', () {
    late WebDavCrypto crypto;
    setUpAll(() async {
      crypto = await WebDavCrypto.derive(_passphrase, salt: _salt);
    });
    tearDownAll(() => crypto.close());

    test(
      'validates non-blank raw UTF-16 passphrases up to 1024 code units',
      () async {
        await expectLater(
          WebDavCrypto.derive('  	', salt: _salt),
          throwsArgumentError,
        );
        await expectLater(
          WebDavCrypto.derive(List.filled(1025, 'x').join(), salt: _salt),
          throwsArgumentError,
        );
        final accepted = await WebDavCrypto.derive(
          '${List.filled(1022, 'x').join()}🧷',
          salt: _salt,
        );
        accepted.close();
      },
    );

    test('round-trips mandatory-final-frame boundary vectors', () async {
      for (final length in [0, 1, 65535, 65536, 65537, 3 * 65536 + 17]) {
        final plain = _bytes(length);
        final sealed = await crypto.sealBytes(
          plain,
          context: _context,
          maxPlainBytes: plain.length,
        );
        expect(sealed.sublist(0, 4), [0x57, 0x44, 0x45, 0x01]);
        expect(sealed.sublist(4, 20), _salt);
        expect(
          await crypto.openBytes(
            sealed,
            context: _context,
            maxPlainBytes: plain.length,
          ),
          plain,
        );
      }
    });

    test(
      'rejects context/key mismatch, truncation, tampering, and trailing bytes',
      () async {
        final sealed = await crypto.sealBytes(_bytes(65537), context: _context);
        await expectLater(
          crypto.openBytes(sealed, context: 'bundle-v3:other'),
          throwsFormatException,
        );
        final wrongKey = await WebDavCrypto.derive(
          'wrong passphrase',
          salt: _salt,
        );
        addTearDown(wrongKey.close);
        await expectLater(
          wrongKey.openBytes(sealed, context: _context),
          throwsFormatException,
        );
        await expectLater(
          crypto.openBytes(
            sealed.sublist(0, sealed.length - 1),
            context: _context,
          ),
          throwsFormatException,
        );
        final tampered = Uint8List.fromList(sealed)..[41] ^= 0x40;
        await expectLater(
          crypto.openBytes(tampered, context: _context),
          throwsFormatException,
        );
        await expectLater(
          crypto.openBytes([...sealed, 0], context: _context),
          throwsFormatException,
        );
      },
    );

    test(
      'matches the unchanged Android implementation in both directions',
      () async {
        final javaRoot = await WebDavJavaPeer.compile();
        addTearDown(() async {
          if (await javaRoot.exists()) await javaRoot.delete(recursive: true);
        });
        final peer = await WebDavJavaPeer.start(javaRoot, _passphrase, _salt);
        addTearDown(peer.close);
        for (final length in [0, 1, 65535, 65536, 65537, 3 * 65536 + 17]) {
          final plain = _bytes(length);
          final dartSealed = await crypto.sealBytes(
            plain,
            context: _context,
            maxPlainBytes: plain.length,
          );
          expect(
            await peer.open(_context, dartSealed),
            plain,
            reason: 'Dart -> Android length $length',
          );
          final javaSealed = await peer.seal(_context, plain);
          expect(
            await crypto.openBytes(
              javaSealed,
              context: _context,
              maxPlainBytes: plain.length,
            ),
            plain,
            reason: 'Android -> Dart length $length',
          );
        }
      },
      skip: WebDavJavaPeer.unavailableReason,
    );

    test(
      'accepts segmented input without requiring a full plaintext input buffer',
      () async {
        final plain = _bytes(196613);
        final sealed = <Uint8List>[];
        await for (final part in crypto.seal(
          Stream<List<int>>.fromIterable([
            plain.sublist(0, 17),
            plain.sublist(17, 90000),
            plain.sublist(90000),
          ]),
          context: 'bundle-v3:org.webhtv.test',
          maxPlainBytes: plain.length,
        )) {
          sealed.add(part);
        }
        final opened = <int>[];
        await for (final part in crypto.open(
          Stream<Uint8List>.fromIterable(sealed),
          context: 'bundle-v3:org.webhtv.test',
          maxPlainBytes: plain.length,
        )) {
          opened.addAll(part);
        }
        expect(opened, plain);
      },
    );
  });
}
