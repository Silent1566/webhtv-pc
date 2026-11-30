import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'detail_recommendation.dart';

enum TmdbHomeRecommendationKind { account, personal, trendingTv, trending }

String tmdbHomePersonalIdentity(List<RecommendationSeed> seeds) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          for (final seed in seeds)
            [
              recommendationTitleKey(seed.title),
              seed.year,
              seed.mediaType?.name,
              seed.tmdbId,
              seed.isAudio,
              seed.isShortDrama,
            ],
        ]),
      ),
    )
    .toString();

abstract interface class TmdbHomeRecommendationProvider {
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  });
  void close();
}
