import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/subtitle_provider.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_providers/provider.dart';
import 'package:webhtv_pc/services/subtitle_providers/subtis_provider.dart';

http.Response _json(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

const _query = SubtitleQuery(
  title: '剧集 / A&B',
  siteKey: 'site',
  vodId: 'vod',
  episodeName: '',
);

final _settings = SubtitleSettings(subtisEnabled: true);

const _titles = {
  'results': [
    {'type': 'series', 'slug': 'wrong'},
    {'type': 'movie', 'slug': ''},
    {'type': 'movie', 'slug': 'film 1'},
    {'type': 'movie', 'slug': 'film 2'},
  ],
};

Map<String, Object> _subtitle(String url, [String name = '片名.ASS']) => {
  'subtitle': {'subtitle_link': url, 'subtitle_file_name': name},
};

void main() {
  test('按单段标题搜索，取首个电影 slug，选中后下载字幕', () async {
    final dir = await Directory.systemTemp.createTemp('subtis_test_');
    addTearDown(() => dir.delete(recursive: true));
    final requests = <Uri>[];
    final redirects = <bool>[];
    final provider = SubtisSubtitleProvider(
      cacheDir: dir.path,
      client: MockClient((request) async {
        requests.add(request.url);
        redirects.add(request.followRedirects);
        if (requests.length == 1) return _json(_titles);
        if (requests.length == 2) {
          return _json({
            'results': [_subtitle('subtitle/link/abc')],
          });
        }
        return http.Response('subtitle', 200);
      }),
    );
    final candidate = (await provider.search(_query, _settings)).single;
    expect(requests, [
      Uri.https(
        'api.subt.is',
        '/v1/titles/search',
      ).replace(pathSegments: ['v1', 'titles', 'search', _query.title]),
      Uri.parse('https://api.subt.is/v1/subtitles/movie/film%201'),
    ]);
    expect(candidate.providerId, 'subtis');
    expect(candidate.title, '片名.ASS');
    expect(candidate.language, isEmpty);
    expect(candidate.format, 'ass');
    expect(candidate.requiresResolve, isTrue);
    expect(candidate.url, 'https://api.subt.is/v1/subtitle/link/abc');
    final asset = await provider.resolve(candidate, _query, _settings);
    expect(requests.last.toString(), candidate.url);
    expect(redirects, [false, false, false]);
    expect(asset.format, 'ass');
    expect(await File(asset.path).readAsString(), 'subtitle');
  });

  test('忽略无效链接和格式，resolve 再次验证来源', () async {
    final requests = <Uri>[];
    final provider = SubtisSubtitleProvider(
      client: MockClient((request) async {
        requests.add(request.url);
        if (requests.length == 1) return _json(_titles);
        return _json({
          'results': [
            null,
            {},
            _subtitle('http://api.subt.is/v1/subtitle/link/id'),
            _subtitle('//other.test/v1/subtitle/link/id'),
            _subtitle('/v1/other/id'),
            _subtitle('/v1/subtitle/link/%FF'),
            _subtitle('https://api.subt.is:8080/v1/subtitle/link/id'),
            _subtitle('/v1/subtitle/link/id', 'file.exe'),
            _subtitle('/v1/subtitle/link/ok.vtt', 'file'),
          ],
        });
      }),
    );
    expect((await provider.search(_query, _settings)).single.format, 'vtt');
    const forged = SubtitleCandidate(
      providerId: 'subtis',
      assetId: 'x',
      title: 'x.srt',
      format: 'srt',
      language: '',
      url: 'https://other.test/v1/subtitle/link/id',
    );
    await expectLater(
      provider.resolve(forged, _query, _settings),
      throwsA(
        isA<SubtitleProviderException>().having(
          (e) => e.reason,
          'reason',
          'invalid_url',
        ),
      ),
    );
    expect(requests, hasLength(2));
  });

  test('关闭时零请求，无电影或任一步 404 时返回空结果', () async {
    for (final responses in [
      [http.Response('', 404)],
      [_json(_titles), http.Response('', 404)],
      [
        _json({
          'results': [
            {'type': 'series', 'slug': 'tv'},
          ],
        }),
      ],
      [
        _json(_titles),
        _json({'results': []}),
      ],
    ]) {
      final provider = SubtisSubtitleProvider(
        client: MockClient((_) async => responses.removeAt(0)),
      );
      expect(
        await provider.search(_query, SubtitleSettings(subtisEnabled: false)),
        isEmpty,
      );
      expect(await provider.search(_query, _settings), isEmpty);
      expect(responses, isEmpty);
    }
  });

  test('网络、状态码及 JSON 错误只返回固定原因码', () async {
    for (final (response, reason) in [
      (null, 'network'),
      (http.Response('', 503), 'http_error'),
      (http.Response('bad', 200), 'invalid_response'),
      (_json([]), 'invalid_response'),
    ]) {
      var first = true;
      final provider = SubtisSubtitleProvider(
        client: MockClient((request) async {
          if (first) {
            first = false;
            return _json(_titles);
          }
          if (response == null) {
            throw http.ClientException('failed', request.url);
          }
          return response;
        }),
      );
      await expectLater(
        provider.search(_query, _settings),
        throwsA(
          isA<SubtitleProviderException>().having(
            (e) => e.toString(),
            'reason',
            reason,
          ),
        ),
      );
    }
  });
}
