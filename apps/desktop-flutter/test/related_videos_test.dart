import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/related_videos.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';

const _tmdb = TmdbVideo(
  id: 'video',
  key: 'official_trailer',
  site: 'YouTube',
  name: 'Official trailer',
  type: 'Trailer',
);

void main() {
  test('legacy settings default to Douban plus TMDB; empty order persists', () {
    final pipeline = MetaPipeline.fromJson({
      'photos': {
        'order': ['tmdb'],
      },
    });
    expect(pipeline.modeOf(MetaField.videos), MetaFieldMode.aggregate);
    expect(pipeline.orderOf(MetaField.videos), [
      MetaSourceKind.douban,
      MetaSourceKind.tmdb,
    ]);
    expect(
      MetaPipeline.supports(MetaSourceKind.bangumi, MetaField.videos),
      false,
    );
    expect(
      MetaPipeline.supports(MetaSourceKind.wikidata, MetaField.videos),
      false,
    );
    final disabled = pipeline
        .toggleSource(MetaField.videos, MetaSourceKind.douban)
        .toggleSource(MetaField.videos, MetaSourceKind.tmdb);
    expect(
      MetaPipeline.fromJson(disabled.toJson()).orderOf(MetaField.videos),
      isEmpty,
    );
    expect(
      disabled.withSourceFallbackAdded().orderOf(MetaField.videos),
      isEmpty,
    );
  });

  test('Douban uses a stable watch page, not an expiring playback URL', () {
    final video = TmdbVideo.fromDoubanJson({
      'id': '316984',
      'title': '中国大陆预告片 (中文字幕)',
      'type_name': '预告片',
      'cover_url':
          'https://img2.doubanio.com/img/trailer/medium/2910924291.jpg',
      'video_url': 'https://vt3.doubanio.com/temporary.mp4',
    }, isTv: false)!;
    expect(video.displayType, '预告');
    expect(video.scopeLabel, '电影');
    expect(video.watchUrl, 'https://movie.douban.com/trailer/316984/');
    expect(
      video.thumbnailUrl,
      'https://img2.doubanio.com/img/trailer/medium/2910924291.jpg',
    );
    expect(_tmdb.watchUrl, 'https://www.youtube.com/watch?v=official_trailer');
    expect(
      TmdbVideo.fromDoubanJson({'id': '../123', 'title': 'bad'}, isTv: true),
      isNull,
    );
    final unsafeCover = TmdbVideo.fromDoubanJson({
      'id': 123,
      'title': '片段',
      'type_name': '片段',
      'cover_url': 'https://doubanio.com.evil.test/thumbnail',
    }, isTv: true)!;
    expect(unsafeCover.thumbnailUrl, isEmpty);
    expect(unsafeCover.scopeLabel, '剧集');
    expect(unsafeCover.displayType, '片段');
  });

  test('selection follows priority or aggregate order and deduplicates', () {
    final douban = TmdbVideo.fromDoubanJson({
      'id': 123,
      'title': '中文预告',
    }, isTv: true)!;
    final rule = MetaPipeline.defaults.ruleOf(MetaField.videos);
    expect(selectRelatedVideos(rule, douban: [douban, douban], tmdb: [_tmdb]), [
      douban,
      _tmdb,
    ]);
    final reversed = rule.copyWith(
      order: [MetaSourceKind.tmdb, MetaSourceKind.douban],
    );
    expect(selectRelatedVideos(reversed, douban: [douban], tmdb: [_tmdb]), [
      _tmdb,
      douban,
    ]);
    final priority = rule.copyWith(mode: MetaFieldMode.priority);
    expect(selectRelatedVideos(priority, douban: [douban], tmdb: [_tmdb]), [
      douban,
    ]);
    expect(selectRelatedVideos(priority, tmdb: [_tmdb]), [_tmdb]);
    expect(
      selectRelatedVideos(
        rule.copyWith(order: []),
        douban: [douban],
        tmdb: [_tmdb],
      ),
      isEmpty,
    );
  });
}
