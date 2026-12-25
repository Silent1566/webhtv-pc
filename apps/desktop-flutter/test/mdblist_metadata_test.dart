import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/related_videos.dart';
import 'package:webhtv_pc/core/source_meta_resolver.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/services/mdblist_service.dart';

final vod = Vod(vodId: 'a', vodName: '源标题');
const movie = TmdbMediaType.movie;
const m = MetaSourceKind.mdblist;
const query = MetaQuery(title: '源标题');
const body = {
  'title': '大白鲨', 'original_title': 'Jaws', 'score': 86,
  'description': ' 海边故事 ', 'runtime': 124, 'released': '1975-06-20',
  'country': 'us', 'spoken_language': 'en', 'language': 'en',
  'genres': ['惊悚', {'name': '冒险'}, '惊悚', null],
  'poster': 'https://image.tmdb.org/p.jpg', 'backdrop': 'https://image.tmdb.org/b.jpg',
  'status': 'released', 'trailer': 'https://youtube.com/watch?v=WKuZJjPSLXQ',
  'streams': [{'id': 9, 'name': 'fuboTV'}],
};

void main() {
  late MdblistService api;
  late ExternalMetaService service;
  final requests = <Uri>[];
  var key = 'k';
  Object response = body;
  setUp(() {
    key = 'k';
    requests.clear();
    response = body;
    api = MdblistService(language: () => 'zh-CN', client: MockClient((r) async {
      requests.add(r.url);
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    }));
    service = ExternalMetaService(mdblist: api, mdblistApiKey: () => key);
    addTearDown(api.close);
    addTearDown(service.close);
  });
  test('评分和逐字段解析共用本地化响应，保留作品身份与已有资料', () async {
    final id = MetaIdentity.of(MetaSourceKind.tmdb, movie, 578);
    const base = TmdbDetailData(tmdbId: 578, mediaType: movie, title: 'TMDB', genres: ['冒险'], status: 'Released');
    final rules = MetaPipeline.fromJson({
      'genres': {'mode':'aggregate','order':['tmdb','mdblist']},
      'rating': {'order': []},
    });
    final ratings = api.fetch(apiKey:key, tmdbId:578, mediaType: movie);
    final fields = await service.resolveFields(query, source:vod, pipeline:rules, tmdb:base, tmdbIdentity:id);
    expect((await ratings).mdblist, '8.6');
    expect(fields.primary?.identity,id);
    final data = SourceMetaResolver.resolve(pipeline:rules, source:vod, tmdb:base, providers:fields.providers);
    expect(data.title,'TMDB');
    expect(data.originalTitle, 'Jaws');
    expect(data.overview,'海边故事');
    expect(data.genres,['冒险','惊悚']);
    expect(data.languages,['en']);
    expect(data.countries,['US']);
    expect(data.releaseDate,'1975-06-20');
    expect(data.posterUrl,body['poster']);
    expect(data.posterUrls,[body['poster']]);
    expect(data.backdropUrls,[body['backdrop']]);
    expect(data.runtime,124);
    expect(data.status,'Released');
    expect(data.rating,0);
    expect(data.tmdbId,578);
    expect(data.photoUrls,isEmpty);
    final trailers = await api.videos(apiKey:key, tmdbId:578, mediaType:movie);
    final rule = MetaPipeline.fromJson({'videos':{'order':['mdblist','tmdb']}}).ruleOf(MetaField.videos);
    expect(selectRelatedVideos(rule,mdblist:trailers,tmdb:trailers).single.key,'WKuZJjPSLXQ');
    expect(requests.single.queryParameters['lang'],'zh-CN');
    expect(requests.single.path,'/tmdb/movie/578');
  });
  test('仅 IMDb 身份可取剧集字段，不误用其他来源的数字 ID', () async {
    response = {'title':'Series','year':2024,'seasons':3,'episodes':30,'status':'ended','poster':'file:///tmp/x','trailer':'https://notyoutube.com/watch?v=WKuZJjPSLXQ','description':{},'country':null};
    const q = MetaQuery(title:'Series',isTv:true,imdbId:'tt12345');
    final fields = await service.resolveFields(q,source:vod,pipeline:MetaPipeline.defaults);
    expect(fields.primary,isNull);
    final data = SourceMetaResolver.resolve(pipeline:MetaPipeline.defaults,source:vod,providers:fields.providers);
    expect(data.title,'Series');
    expect(data.releaseDate,'2024');
    expect(data.overview,isNull);
    expect(data.posterUrl,isNull);
    expect(data.tmdbId,0);
    expect(data.seasonCount,3);
    expect(data.episodeCount,30);
    expect(data.status,'ended');
    expect(await api.videos(apiKey:key,imdbId:q.imdbId,mediaType:TmdbMediaType.tv),isEmpty);
    expect(requests.single.path,'/imdb/show/tt12345');
  });
  test('无身份、无 Key 或高优先级已有值均不发请求，切换 Key 不串用', () async {
    final id = MetaIdentity.of(MetaSourceKind.tmdb,movie,578);
    await service.resolveFields(query,source:vod,pipeline:MetaPipeline.defaults);
    key = '';
    await service.resolveFields(query,source:vod,pipeline:MetaPipeline.defaults,tmdbIdentity:id);
    key = 'one';
    final rules = MetaPipeline.fromJson({
      for(final f in MetaField.values.where(MetaPipeline.supportsSource))
        f.key:{'order':f == MetaField.title ? ['source','mdblist'] : []},
    });
    await service.resolveFields(query,source:vod,pipeline:rules,tmdbIdentity:id);
    expect(requests,isEmpty);
    for(final k in ['one','one','two']) {
      key=k;
      await service.resolveFields(query,source:vod,pipeline:MetaPipeline.defaults,tmdbIdentity:id);
    }
    expect(requests,hasLength(2));
  });
}
