import 'meta_pipeline.dart';
import 'meta_source.dart';
import 'tmdb_media.dart';

List<TmdbVideo> selectRelatedVideos(
  MetaFieldRule rule, {
  List<TmdbVideo> douban = const [],
  List<TmdbVideo> tmdb = const [],
  List<TmdbVideo> mdblist = const [],
}) {
  final seen = <String>{};
  final result = <TmdbVideo>[];
  for (final source in rule.order) {
    final videos = switch (source) {
      MetaSourceKind.douban => douban,
      MetaSourceKind.tmdb => tmdb,
      MetaSourceKind.mdblist => mdblist,
      _ => const <TmdbVideo>[],
    };
    result.addAll(videos.where((video) => seen.add(video.identity)));
    if (rule.mode == MetaFieldMode.priority && result.isNotEmpty) break;
  }
  return result;
}
