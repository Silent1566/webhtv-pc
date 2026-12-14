import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/subtitle_provider.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_providers/provider.dart';
import 'package:webhtv_pc/services/subtitle_providers/subdl_provider.dart';

http.Response _json(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

const _query = SubtitleQuery(
  title: '剧集 / A&B',
  siteKey: 'site',
  vodId: 'vod',
  episodeName: '',
);

const _key = 'fixture&value';
final _settings = SubtitleSettings(subdlEnabled: true, subdlToken: _key);

void main() {
  test('剧集请求带密钥和季集，候选按发布名和语言映射，选中才解包', () async {
    const episode = SubtitleQuery(
      title: '剧集 & 电影',
      siteKey: 'a',
      vodId: 'b',
      episodeName: '3',
      season: 2,
      episode: 3,
    );
    final dir = await Directory.systemTemp.createTemp('subdl_test_');
    addTearDown(() => dir.delete(recursive: true));
    final requests = <http.Request>[];
    final provider = SubdlSubtitleProvider(
      apiKey: _key,
      cacheDir: dir.path,
      client: MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) {
          return _json({
            'status': true,
            'subtitles': [
              {
                'url': '/subtitle/1.zip',
                'release_name': '剧集.S02E03',
                'name': 'show.srt',
                'language': 'English',
              },
              {
                'url': 'subtitle/2.zip',
                'name': 'next.ass',
                'language': 'zh-Hant',
              },
              {'url': 'https://dl.subdl.com/3.ZIP'},
            ],
          });
        }
        final bytes = utf8.encode('字幕');
        final archive = Archive()
          ..addFile(ArchiveFile('nested/file.vtt', bytes.length, bytes));
        return http.Response.bytes(ZipEncoder().encode(archive), 200);
      }),
    );
    final items = await provider.search(episode, _settings);
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url.origin, 'https://api.subdl.com');
    expect(request.url.path, '/api/v1/subtitles');
    expect(request.url.queryParameters, {
      'api_key': _key,
      'client': 'custom_integration',
      'subs_per_page': '30',
      'film_name': episode.title,
      'type': 'tv',
      'season_number': '2',
      'episode_number': '3',
    });
    expect(items.map((e) => e.title), ['剧集.S02E03', 'next.ass', '3.ZIP']);
    expect(items.map((e) => e.language), ['English', 'zh-Hant', '']);
    expect(items[1].format, 'ass');
    final selected = items.first;
    expect(selected.providerId, 'subdl');
    expect(selected.url, 'https://dl.subdl.com/subtitle/1.zip');
    expect(selected.requiresResolve, isTrue);
    expect(encodeSubtitleCandidate(selected), isNot(contains(_key)));
    final asset = await provider.resolve(selected, episode, _settings);
    expect(requests.last.url.toString(), selected.url);
    expect(requests.map((r) => r.followRedirects), [false, false]);
    expect(requests.last.headers.toString(), isNot(contains(_key)));
    expect(asset.format, 'vtt');
    expect(await File(asset.path).readAsString(), '字幕');
  });

  test('电影查询不带季集，非法来源与非 zip 文件不会下载', () async {
    final requests = <Uri>[];
    final provider = SubdlSubtitleProvider(
      apiKey: _key,
      client: MockClient((request) async {
        requests.add(request.url);
        return _json({
          'status': 'true',
          'subtitles': [
            null,
            {},
            for (final url in [
              '//bad.test/a.zip',
              'https://dl.subdl.com.bad.test/a.zip',
              'http://dl.subdl.com/a.zip',
              'https://dl.subdl.com:8443/a.zip',
              '/a.srt?name=foo.zip',
              '/%FF.zip',
              '/a.zip?api_key=${Uri.encodeQueryComponent(_key)}',
              '/a.zip?token=${Uri.encodeQueryComponent(_key)}',
              'https://user@dl.subdl.com/a.zip',
            ])
              {'url': url},
          ],
        });
      }),
    );
    expect(await provider.search(_query, _settings), isEmpty);
    expect(
      requests.single.queryParameters.keys,
      unorderedEquals(['api_key', 'client', 'subs_per_page', 'film_name']),
    );
    const forged = SubtitleCandidate(
      providerId: 'subdl',
      assetId: 'x',
      title: 'x.srt',
      format: 'srt',
      language: '',
      url: 'https://bad.test/x.zip',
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
    expect(requests, hasLength(1));
  });

  test('关闭、无 key 时零请求，空列表正常返回', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return _json({'status': true, 'subtitles': []});
    });
    final provider = SubdlSubtitleProvider(apiKey: _key, client: client);
    expect(await provider.search(_query, SubtitleSettings()), isEmpty);
    expect(
      await SubdlSubtitleProvider(
        apiKey: ' ',
        client: client,
      ).search(_query, _settings),
      isEmpty,
    );
    expect(calls, 0);
    expect(await provider.search(_query, _settings), isEmpty);
    expect(calls, 1);
  });

  test('请求、状态和响应失败不回显密钥、URL 或服务器错误', () async {
    for (final (response, reason) in [
      (null, 'network'),
      (http.Response(_key, 401), 'http_error'),
      (http.Response(_key, 200), 'invalid_response'),
      (_json([]), 'invalid_response'),
      (_json({'status': false, 'error': _key}), 'invalid_response'),
    ]) {
      final provider = SubdlSubtitleProvider(
        apiKey: _key,
        client: MockClient((request) async {
          if (response == null) throw http.ClientException(_key, request.url);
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

  test('拒绝搜索和下载重定向，不转发密钥', () async {
    final dir = await Directory.systemTemp.createTemp('subdl_redirect_test_');
    addTearDown(() => dir.delete(recursive: true));
    final requests = <http.Request>[];
    final provider = SubdlSubtitleProvider(
      apiKey: _key,
      cacheDir: dir.path,
      client: MockClient((request) async {
        requests.add(request);
        if (requests.length == 2) {
          return _json({
            'status': true,
            'subtitles': [
              {'url': '/subtitle/2.zip'},
            ],
          });
        }
        return http.Response(
          _key,
          302,
          headers: {'location': 'https://other.test/redirect'},
        );
      }),
    );
    await expectLater(
      provider.search(_query, _settings),
      throwsA(
        isA<SubtitleProviderException>().having(
          (e) => e.toString(),
          'reason',
          'http_error',
        ),
      ),
    );
    final candidate = (await provider.search(_query, _settings)).single;
    await expectLater(
      provider.resolve(candidate, _query, _settings),
      throwsA(
        isA<SubtitleProviderException>().having(
          (e) => e.toString(),
          'reason',
          'download_failed',
        ),
      ),
    );
    expect(requests.map((request) => request.url.host), [
      'api.subdl.com',
      'api.subdl.com',
      'dl.subdl.com',
    ]);
    expect(requests.map((request) => request.followRedirects), [
      false,
      false,
      false,
    ]);
    expect(requests.last.url.hasQuery, isFalse);
  });
}
