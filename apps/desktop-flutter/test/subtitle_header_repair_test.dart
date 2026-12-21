import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/subtitle_asset_store.dart';
import 'package:webhtv_pc/services/subtitle_service.dart';

const _damaged =
    'ipt Info]\r\n; This is an Advanced Sub Station Alpha v4+ script.';
List<int> _utf16le(String text) => [
  for (final unit in text.codeUnits) ...[unit & 0xff, unit >> 8],
];
final _payload = _utf16le('$_damaged\r\n[Events]\r\n');
final _repaired = _utf16le('\uFEFF[Scr$_damaged\r\n[Events]\r\n');

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('ass_header_repair_');
  });
  tearDown(() => temp.delete(recursive: true));

  SubtitleAssetStore store(List<int> bytes, {int? cap}) => SubtitleAssetStore(
    cacheDir: '${temp.path}/managed',
    client: MockClient((_) async => http.Response.bytes(bytes, 200)),
    maxDownloadBytes: cap ?? 1024,
  );

  test(
    'managed ASS download restores only the exact UTF-16LE damaged prefix',
    () async {
      final asset = await store(_payload)
          .download(url: 'https://subs.test/sub.ass', nameHint: 'subtitle');
      expect(await File(asset.path).readAsBytes(), _repaired);
      for (final entry in <(String, List<int>)>[
        ('srt', _payload),
        ('ass', _utf16le(_damaged.replaceFirst('v4+', 'v4'))),
      ]) {
        final untouched = await store(entry.$2).download(
          url: 'https://subs.test/untouched.${entry.$1}',
          nameHint: 'untouched',
        );
        expect(await File(untouched.path).readAsBytes(), entry.$2);
      }
    },
  );

  test(
    'managed ASS repair counts all ten injected bytes against download cap',
    () async {
      final exact = await store(
        _payload,
        cap: _payload.length + 10,
      ).download(url: 'https://subs.test/exact.ass', nameHint: 'exact');
      expect(await File(exact.path).length(), _payload.length + 10);
      await expectLater(
        store(
          _payload,
          cap: _payload.length + 9,
        ).download(url: 'https://subs.test/overflow.ass', nameHint: 'overflow'),
        throwsA(
          isA<SubtitleResolveException>().having(
            (e) => e.code,
            'code',
            'too_large',
          ),
        ),
      );
      expect(await Directory('${temp.path}/managed').list().length, 1);
    },
  );

  test('direct local and HTTP ASS loads repair before decoding and report repaired length', () async {
    final file = File('${temp.path}/subtitle.ass');
    await file.writeAsBytes(_payload);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.add(_payload);
      await request.response.close();
    });
    final service = SubtitleService(maxBytes: _payload.length + 10);
    addTearDown(service.close);
    for (final url in [
      file.path,
      'http://127.0.0.1:${server.port}/subtitle.ass',
    ]) {
      final document = await service.load(SubtitleInfo(url: url));
      expect(
        document.text,
        '[Script Info]\r\n; This is an Advanced Sub Station Alpha v4+ script.\r\n[Events]\r\n',
      );
      expect(document.encoding, 'utf-16le');
      expect(document.byteLength, _payload.length + 10);
    }
  });

  test('direct local and HTTP ASS repair rejects payload plus prefix exceeding cap', () async {
    final file = File('${temp.path}/subtitle.ass');
    await file.writeAsBytes(_payload);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.add(_payload);
      await request.response.close();
    });
    final service = SubtitleService(maxBytes: _payload.length + 9);
    addTearDown(service.close);
    for (final url in [
      file.path,
      'http://127.0.0.1:${server.port}/subtitle.ass',
    ]) {
      await expectLater(
        service.load(SubtitleInfo(url: url)),
        throwsA(
          isA<AppError>().having(
            (e) => e.kind,
            'kind',
            AppErrorKind.subtitleTooLarge,
          ),
        ),
      );
    }
  });
}
