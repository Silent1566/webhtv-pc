import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/http_api.dart';
import 'package:webhtv_pc/core/image_headers.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/ui/image_header_scope.dart';
import 'package:webhtv_pc/ui/poster_image.dart';

class _FinalUriClient extends http.BaseClient {
  _FinalUriClient(this.body, this.finalUri);
  final List<int> body;
  final Uri finalUri;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return _UrlResponse(request, body, finalUri);
  }
}

class _UrlResponse extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _UrlResponse(http.BaseRequest request, List<int> bytes, this.url)
    : super(Stream.value(bytes), 200, request: request);
  @override
  final Uri url;
}

void main() {
  group('relative covers', () {
    const base = 'https://example.test/catalog/api?pg=1';
    final baseUri = Uri.parse(base);
    for (final (pic, expected) in [
      ('/upload/a.jpg', 'https://example.test/upload/a.jpg'),
      ('img/a.jpg', 'https://example.test/catalog/img/a.jpg'),
      ('//cdn.example.com/a.jpg', 'https://cdn.example.com/a.jpg'),
    ]) {
      test(pic, () {
        expect(resolveVodPic(pic, baseUri), expected);
      });
    }
    for (final suffix in [
      '@Headers={"X-Key":"a b"}',
      '@Cookie=id=a b; key=c',
      '@Referer=https://origin.test/watch?a=1&b=2',
      '@User-Agent=TV Box/1.0',
    ]) {
      test('keeps image header suffix verbatim: $suffix', () {
        expect(
          resolveVodPic('img/a.jpg$suffix', baseUri),
          'https://example.test/catalog/img/a.jpg$suffix',
        );
      });
    }
    test('absolute and empty pictures remain untouched', () {
      for (final pic in [
        'http://EXAMPLE.test/a.jpg',
        'https://EXAMPLE.test:443/a.jpg',
        'data:image/png;base64,AA',
      ]) {
        expect(resolveVodPic(pic, baseUri), pic);
      }
      expect(resolveVodPic('', baseUri), '');
    });
  });

  group('inline image headers', () {
    test('strip every directive and parse header values', () {
      final parsed = parseImageUrl(
        'https://cdn.test/a b.jpg@Headers={"X-Key":"a b"}@Cookie=id=a; key=c@Referer=https://origin.test/watch?a=1&b=2@User-Agent=TV Box/1.0',
      );
      expect(parsed.url, 'https://cdn.test/a b.jpg');
      expect(parsed.headers['X-Key'], 'a b');
      expect(parsed.headers['Referer'], 'https://origin.test/watch?a=1&b=2');
      expect(parsed.headers['Cookie'], 'id=a; key=c');
      expect(parsed.headers['User-Agent'], 'TV Box/1.0');
    });
    test('empty or malformed headers never leak into the clean URL', () {
      expect(
        parseImageUrl('https://cdn.test/a.jpg@Headers=not-json').url,
        'https://cdn.test/a.jpg',
      );
      expect(parseImageUrl('https://cdn.test/a.jpg').headers, isEmpty);
    });
  });

  group('HTTP API cover resolution', () {
    final json = jsonEncode({
      'list': [
        {
          'vod_id': '1',
          'vod_name': 'A',
          'vod_pic': 'img/a.jpg@Referer=https://origin.test/x',
        },
      ],
    });
    final xml =
        '<rss><list id="1"><name>A</name><pic>/upload/a.jpg@Cookie=id=a b</pic></list></rss>';
    for (final (type, body, expected) in [
      (
        1,
        json,
        'https://cdn.test/redirected/img/a.jpg@Referer=https://origin.test/x',
      ),
      (0, xml, 'https://cdn.test/upload/a.jpg@Cookie=id=a b'),
    ]) {
      test('type $type resolves against final response URI', () async {
        final site = Site(
          key: 's',
          name: 'S',
          type: type,
          api: 'https://origin.test/catalog/api?pg=1',
        );
        final call = HttpApiRequestBuilder(site: site)
            .build(HttpApiAction.home);
        final client = HttpApiClient(
          client: _FinalUriClient(
            utf8.encode(body),
            Uri.parse('https://cdn.test/redirected/api'),
          ),
        );
        addTearDown(client.close);
        final result = await client.execute(call, siteKey: 's');
        expect(result.list.single.vodPic, expected);
      });
    }
    for (final type in [3, 4]) {
      test('type $type leaves picture untouched', () async {
        final call = HttpApiCall(
          method: 'GET',
          uri: Uri.parse('https://origin.test/api'),
          headers: const {},
          siteType: type,
        );
        final client = HttpApiClient(
          client: MockClient((_) async => http.Response(json, 200)),
        );
        addTearDown(client.close);
        final result = await client.execute(call, siteKey: 's');
        expect(
          result.list.single.vodPic,
          'img/a.jpg@Referer=https://origin.test/x',
        );
      });
    }
  });

  testWidgets('PosterImage gives NetworkImage clean URI and merged headers', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ImageHeaderScope(
          rules: [
            HeaderRule(
              host: 'cdn.test',
              header: HeaderMap({
                'rEfErEr': 'https://configured.test/header-rule',
                'X-Global': 'yes',
              }),
            ),
          ],
          child: const SizedBox(
            width: 120,
            height: 180,
            child: PosterImage(
              url: 'https://cdn.test/a.jpg@Cookie=id=a b; key=c@Referer=https://origin.test/watch',
            ),
          ),
        ),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    final provider = image.image as NetworkImage;
    expect(provider.url, 'https://cdn.test/a.jpg');
    expect(provider.headers?['Cookie'], 'id=a b; key=c');
    expect(
      provider.headers!.entries
          .singleWhere((entry) => entry.key.toLowerCase() == 'referer')
          .value,
      'https://configured.test/header-rule',
    );
    expect(provider.headers?['X-Global'], 'yes');
  });

  test('Vod description strips HTML, normalizes spaces, and trims lines', () {
    final vod = Vod.fromJson({
      'vod_id': '1',
      'vod_name': 'A',
      'vod_content': ' <p>甲&nbsp;&nbsp;乙</p>\r\n   丙　丁   ',
    })!;
    expect(vod.vodContent, '甲  乙\n\n丙 丁');
    expect(
      Vod.fromJson({
        'vod_id': '1',
        'vod_name': 'A',
        'vod_content': '&nbsp;   ',
      })!.vodContent,
      isNull,
    );
  });

  test(
    'invalid numeric entities become replacement characters in every VOD',
    () async {
      final payload = jsonEncode({
        'list': [
          {
            'vod_id': 'surrogate',
            'vod_name': 'Surrogate',
            'vod_content': 'before&#xD800;after',
          },
          {
            'vod_id': 'out-of-range',
            'vod_name': 'Out of range',
            'vod_content': 'before&#x110000;after&#x1F642;',
          },
        ],
      });
      final site = Site(
        key: 'description-site',
        name: 'Descriptions',
        type: 4,
        api: 'https://example.test/api',
      );
      final call = HttpApiRequestBuilder(site: site).build(HttpApiAction.home);
      final client = HttpApiClient(
        client: MockClient((_) async => http.Response(payload, 200)),
      );
      addTearDown(client.close);

      final result = await client.execute(call, siteKey: site.key);

      expect(result.list.map((vod) => vod.vodContent).toList(), [
        'before\uFFFDafter',
        'before\uFFFDafter🙂',
      ]);
    },
  );
}
