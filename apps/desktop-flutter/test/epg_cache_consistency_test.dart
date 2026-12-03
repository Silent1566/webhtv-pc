import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/epg.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/epg_service.dart';

const _validXml = '''<?xml version="1.0" encoding="UTF-8"?>
<tv>
  <channel id="news.xmltv">
    <display-name>News Channel</display-name>
  </channel>
  <channel id="sports.xmltv">
    <display-name>Sports Channel</display-name>
  </channel>
  <programme channel="news.xmltv"
      start="20261202100000 +0000" stop="20261202110000 +0000">
    <title>Morning news</title><desc>Daily bulletin</desc>
  </programme>
  <programme channel="sports.xmltv"
      start="20261202100000 +0000" stop="20261202110000 +0000">
    <title>Sports bulletin</title>
  </programme>
</tv>''';

Matcher _throwsEpg(AppErrorKind kind) => throwsA(
  isA<AppError>().having((error) => error.kind, 'kind', kind),
);

Matcher _throwsEmptyGuide(AppErrorKind kind) => throwsA(
  isA<AppError>()
      .having((error) => error.kind, 'kind', kind)
      .having(
        (error) => error.message,
        'message',
        contains('节目 0 条，丢弃 0 条'),
      ),
);

void _expectRawGuide(
  EpgLoadResult result, {
  String newsTitle = 'Morning news',
}) {
  expect(
    result.guide.channels.keys,
    unorderedEquals(['news.xmltv', 'sports.xmltv']),
  );
  expect(result.guide.totalPrograms, 2);
  expect(result.guide.skippedPrograms, 0);
  final news = result.guide.channels['news.xmltv']!.programs.single;
  expect(news.title, newsTitle);
  expect(news.description, 'Daily bulletin');
  expect(news.startMs, DateTime.utc(2026, 12, 2, 10).millisecondsSinceEpoch);
  expect(news.stopMs, DateTime.utc(2026, 12, 2, 11).millisecondsSinceEpoch);
  expect(
    result.guide.channels['sports.xmltv']!.programs.single.title,
    'Sports bulletin',
  );
}

void main() {
  group('EpgService persisted cache consistency', () {
    late Directory root;
    late HttpServer server;
    late EpgService service;
    late DateTime now;
    late List<int> responseBytes;
    String? contentEncoding;
    var requests = 0;

    String cachePath() => p.join(root.path, 'cache');
    String sourceUrl() => 'http://127.0.0.1:${server.port}/guide.xml';

    EpgService openService() {
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      final instance = EpgService(
        httpClient: client,
        cacheDir: cachePath(),
        clock: () => now,
      );
      addTearDown(instance.close);
      return instance;
    }

    Future<List<File>> cacheFiles() async {
      final directory = Directory(cachePath());
      if (!await directory.exists()) return [];
      final files = <File>[];
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File && entity.path.endsWith('.epg')) files.add(entity);
      }
      return files;
    }

    Future<File> publishedCache() async {
      final files = await cacheFiles();
      expect(files, hasLength(1));
      final file = files.single;
      await file.setLastModified(now);
      return file;
    }

    setUp(() async {
      now = DateTime(2026, 12, 2, 12);
      requests = 0;
      contentEncoding = null;
      responseBytes = utf8.encode(_validXml);
      root = await Directory.systemTemp.createTemp('webhtv-epg-consistency-');
      addTearDown(() => root.delete(recursive: true));
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requests++;
        request.response.headers.contentType = ContentType(
          'application',
          'xml',
          charset: 'utf-8',
        );
        if (contentEncoding != null) {
          request.response.headers.set(
            HttpHeaders.contentEncodingHeader,
            contentEncoding!,
          );
        }
        request.response.add(responseBytes);
        await request.response.close();
      });
      service = openService();
    });

    test('HTTP gzip survives a persisted cache hit', () async {
      responseBytes = gzip.encode(utf8.encode(_validXml));
      contentEncoding = 'gzip';
      final first = await service.load(url: sourceUrl());
      _expectRawGuide(first);
      expect(first.fromCache, isFalse);
      expect(first.bytes, responseBytes.length);
      final cache = await publishedCache();
      expect(await cache.readAsBytes(), orderedEquals(responseBytes));

      final second = await openService().load(url: sourceUrl());
      _expectRawGuide(second);
      expect(second.fromCache, isTrue);
      expect(second.bytes, responseBytes.length);
      expect(await cache.readAsBytes(), orderedEquals(responseBytes));
      expect(requests, 1);
    });

    test('local gzip cache hit survives removed source', () async {
      final compressed = gzip.encode(utf8.encode(_validXml));
      final source = File(p.join(root.path, 'local-guide.xml'));
      await source.writeAsBytes(compressed, flush: true);
      final first = await service.load(url: source.path);
      _expectRawGuide(first);
      expect(first.fromCache, isFalse);
      expect(first.bytes, compressed.length);
      final cache = await publishedCache();
      expect(await cache.readAsBytes(), orderedEquals(compressed));
      await source.delete();

      final second = await openService().load(url: source.path);
      _expectRawGuide(second);
      expect(second.fromCache, isTrue);
      expect(second.bytes, compressed.length);
      expect(requests, 0);
    });

    final invalidResponses = [
      (
        name: 'malformed XML',
        bytes: utf8.encode('<tv><programme'),
        kind: AppErrorKind.epgInvalid,
      ),
      (
        name: 'non-XMLTV root',
        bytes: utf8.encode('<html><body>Unavailable</body></html>'),
        kind: AppErrorKind.epgInvalid,
      ),
      (
        name: 'empty guide',
        bytes: utf8.encode('<tv><channel id="news.xmltv"/></tv>'),
        kind: AppErrorKind.epgEmpty,
      ),
      (
        name: 'corrupt gzip',
        bytes: <int>[
          0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03,
          0x07, // Reserved DEFLATE block type, not just an incomplete header.
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ],
        kind: AppErrorKind.epgDecode,
      ),
    ];

    for (final invalid in invalidResponses) {
      test('fresh ${invalid.name} is not published', () async {
        responseBytes = invalid.bytes;
        await expectLater(
          service.load(url: sourceUrl()),
          _throwsEpg(invalid.kind),
        );
        expect(
          await cacheFiles(),
          isEmpty,
          reason: 'Rejected content must not be published',
        );

        responseBytes = utf8.encode(_validXml);
        final recovered = await service.load(url: sourceUrl());
        _expectRawGuide(recovered);
        expect(recovered.fromCache, isFalse);
        expect(recovered.bytes, responseBytes.length);
        expect(
          await (await publishedCache()).readAsBytes(),
          orderedEquals(responseBytes),
        );
        expect(requests, 2);
      });

      test('forced ${invalid.name} keeps valid cache', () async {
        final validBytes = List<int>.of(responseBytes);
        await service.load(url: sourceUrl());
        final cache = await publishedCache();
        final before = await cache.readAsBytes();
        final modifiedBefore = await cache.lastModified();
        expect(before, orderedEquals(validBytes));
        responseBytes = invalid.bytes;

        await expectLater(
          service.load(url: sourceUrl(), forceRefresh: true),
          _throwsEpg(invalid.kind),
        );
        expect(await cache.readAsBytes(), orderedEquals(before));
        expect(await cache.lastModified(), modifiedBefore);

        final retained = await openService().load(url: sourceUrl());
        _expectRawGuide(retained);
        expect(retained.fromCache, isTrue);
        expect(retained.bytes, validBytes.length);
        expect(
          requests,
          2,
          reason: 'A failed force refresh must leave a usable cache',
        );
      });
    }

    for (final corrupt in [invalidResponses.first, invalidResponses.last]) {
      test('legacy ${corrupt.name} cache is recovered', () async {
        await service.load(url: sourceUrl());
        final cache = await publishedCache();
        await cache.writeAsBytes(corrupt.bytes, flush: true);
        await cache.setLastModified(now);
        expect(await cache.readAsBytes(), orderedEquals(corrupt.bytes));
        responseBytes = utf8.encode(
          _validXml.replaceFirst('Morning news', 'Recovered news'),
        );
        final restarted = openService();

        final recovered = await restarted.load(url: sourceUrl());
        _expectRawGuide(recovered, newsTitle: 'Recovered news');
        expect(recovered.fromCache, isFalse);
        expect(recovered.bytes, responseBytes.length);
        final recoveredCache = await publishedCache();
        expect(
          await recoveredCache.readAsBytes(),
          orderedEquals(responseBytes),
        );

        final second = await restarted.load(url: sourceUrl());
        _expectRawGuide(second, newsTitle: 'Recovered news');
        expect(second.fromCache, isTrue);
        expect(second.bytes, responseBytes.length);
        expect(requests, 2);
      });
    }

    for (final expiry in [
      (
        name: 'same-day TTL expiry',
        clock: DateTime(2026, 12, 2, 12),
        age: const Duration(hours: 7),
      ),
      (
        name: 'previous-day cache within TTL',
        clock: DateTime(2026, 12, 2, 0, 30),
        age: const Duration(hours: 1),
      ),
    ]) {
      test('${expiry.name} retains bytes on invalid refresh', () async {
        now = expiry.clock;
        final validBytes = List<int>.of(responseBytes);
        await service.load(url: sourceUrl());
        final cache = await publishedCache();
        await cache.setLastModified(now.subtract(expiry.age));
        final modifiedBefore = await cache.lastModified();
        responseBytes = invalidResponses.first.bytes;

        await expectLater(
          service.load(url: sourceUrl()),
          _throwsEpg(AppErrorKind.epgInvalid),
        );
        expect(await cache.readAsBytes(), orderedEquals(validBytes));
        expect(await cache.lastModified(), modifiedBefore);
        expect(requests, 2);

        responseBytes = utf8.encode(
          _validXml.replaceFirst('Morning news', 'Refreshed news'),
        );
        final refreshed = await service.load(url: sourceUrl());
        _expectRawGuide(refreshed, newsTitle: 'Refreshed news');
        expect(refreshed.fromCache, isFalse);
        expect(refreshed.bytes, responseBytes.length);
        expect(
          await (await publishedCache()).readAsBytes(),
          orderedEquals(responseBytes),
        );
        expect(requests, 3);
      });
    }

    for (final compressed in [false, true]) {
      test('${compressed ? 'gzip' : 'raw'} cache maps each caller', () async {
        if (compressed) responseBytes = gzip.encode(responseBytes);
        final first = await service.load(
          url: sourceUrl(),
          liveChannels: [
            LiveChannel(name: 'First caller news', epgId: 'news.xmltv'),
          ],
          sourceName: 'first-caller',
        );
        expect(first.guide.channels.keys, ['news.xmltv']);
        expect(first.guide.totalPrograms, 1);
        expect(first.guide.skippedPrograms, 1);
        expect(first.guide.sourceName, 'first-caller');
        expect(
          first.guide.channels['news.xmltv']!.programs.single.title,
          'Morning news',
        );
        final cache = await publishedCache();
        final sports = LiveChannel(
          name: 'Second caller sports',
          epgId: 'sports-live',
          extra: {'tvgName': 'Sports Channel'},
        );

        final second = await openService().load(
          url: sourceUrl(),
          liveChannels: [sports],
          sourceName: 'second-caller',
        );
        expect(second.fromCache, isTrue);
        expect(second.bytes, responseBytes.length);
        expect(second.guide.channels.keys, ['sports-live']);
        expect(second.guide.totalPrograms, 1);
        expect(second.guide.skippedPrograms, 1);
        expect(second.guide.sourceName, 'second-caller');
        expect(
          epgGuideForChannel(second.guide, sports)!.programs.single.title,
          'Sports bulletin',
        );
        expect(await cache.readAsBytes(), orderedEquals(responseBytes));
        expect(requests, 1);
      });
    }

    test('unmatched caller retains valid cached guide', () async {
      await service.load(url: sourceUrl());
      final cache = await publishedCache();
      final before = await cache.readAsBytes();
      await expectLater(
        openService().load(
          url: sourceUrl(),
          liveChannels: [
            LiveChannel(name: 'Unrelated channel', epgId: 'unrelated'),
          ],
        ),
        _throwsEpg(AppErrorKind.epgEmpty),
      );
      expect(await cache.readAsBytes(), orderedEquals(before));
      final matching = await openService().load(url: sourceUrl());
      _expectRawGuide(matching);
      expect(matching.fromCache, isTrue);
      expect(requests, 1, reason: 'Caller mismatch is not a malformed cache');
    });

    for (final compressed in [false, true]) {
      final format = compressed ? 'gzip' : 'raw';
      test('$format cold unmatched caller publishes valid feed', () async {
        if (compressed) responseBytes = gzip.encode(responseBytes);
        final validBytes = List<int>.of(responseBytes);
        final unrelated = LiveChannel(
          name: 'Unrelated channel',
          epgId: 'unrelated',
        );
        expect(await cacheFiles(), isEmpty);

        await expectLater(
          service.load(url: sourceUrl(), liveChannels: [unrelated]),
          _throwsEpg(AppErrorKind.epgEmpty),
        );
        expect(requests, 1);
        final cache = await publishedCache();
        final modifiedBefore = await cache.lastModified();
        expect(await cache.readAsBytes(), orderedEquals(validBytes));
        responseBytes = utf8.encode('<tv><programme');

        await expectLater(
          openService().load(url: sourceUrl(), liveChannels: [unrelated]),
          _throwsEpg(AppErrorKind.epgEmpty),
        );
        expect(requests, 1, reason: 'Caller mismatch must reuse valid feed');
        expect(await cache.readAsBytes(), orderedEquals(validBytes));
        expect(await cache.lastModified(), modifiedBefore);

        final sports = LiveChannel(
          name: 'Matching sports caller',
          epgId: 'sports-live',
          extra: {'tvgName': 'Sports Channel'},
        );
        final matching = await openService().load(
          url: sourceUrl(),
          liveChannels: [sports],
          sourceName: 'cold-matching-caller',
        );
        expect(matching.fromCache, isTrue);
        expect(matching.bytes, validBytes.length);
        expect(matching.guide.channels.keys, ['sports-live']);
        expect(matching.guide.sourceName, 'cold-matching-caller');
        expect(matching.guide.totalPrograms, 1);
        expect(matching.guide.skippedPrograms, 1);
        expect(
          epgGuideForChannel(matching.guide, sports)!.programs.single.title,
          'Sports bulletin',
        );
        expect(await cache.readAsBytes(), orderedEquals(validBytes));
        expect(await cache.lastModified(), modifiedBefore);
        expect(requests, 1);
      });

      for (final invalid in [invalidResponses[0], invalidResponses[2]]) {
        test('$format cold unmatched ${invalid.name} is uncacheable', () async {
          responseBytes = compressed
              ? gzip.encode(invalid.bytes)
              : invalid.bytes;
          final unrelated = LiveChannel(
            name: 'Unrelated channel',
            epgId: 'unrelated',
          );
          expect(await cacheFiles(), isEmpty);

          await expectLater(
            service.load(url: sourceUrl(), liveChannels: [unrelated]),
            invalid.kind == AppErrorKind.epgEmpty
                ? _throwsEmptyGuide(invalid.kind)
                : _throwsEpg(invalid.kind),
          );
          expect(await cacheFiles(), isEmpty);
          expect(requests, 1);

          await expectLater(
            openService().load(
              url: sourceUrl(),
              liveChannels: [
                LiveChannel(name: 'News caller', epgId: 'news.xmltv'),
              ],
            ),
            invalid.kind == AppErrorKind.epgEmpty
                ? _throwsEmptyGuide(invalid.kind)
                : _throwsEpg(invalid.kind),
          );
          expect(await cacheFiles(), isEmpty);
          expect(requests, 2);

          responseBytes = utf8.encode(_validXml);
          if (compressed) responseBytes = gzip.encode(responseBytes);
          final recovered = await openService().load(url: sourceUrl());
          _expectRawGuide(recovered);
          expect(recovered.fromCache, isFalse);
          expect(recovered.bytes, responseBytes.length);
          final cache = await publishedCache();
          expect(await cache.readAsBytes(), orderedEquals(responseBytes));
          expect(requests, 3);

          final cached = await openService().load(url: sourceUrl());
          _expectRawGuide(cached);
          expect(cached.fromCache, isTrue);
          expect(cached.bytes, responseBytes.length);
          expect(requests, 3);
        });
      }
    }
  });
}
