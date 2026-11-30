import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/services/tmdb_home_recommendation_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';

void main() {
  test('unproductive upstream pages yield after eight batches and can resume without losing the next movie', () async {
    const config = TmdbConfig(
      apiKey: 'fixture',
      apiBase: 'https://api.themoviedb.org/3',
    );
    final pages = <int>[];
    final service = TmdbService(
      config: () => config,
      client: MockClient((request) async {
        final page = int.parse(request.url.queryParameters['page']!);
        pages.add(page);
        return http.Response(
          jsonEncode({
            'page': page,
            'total_pages': 9,
            'results': [
              {
                'id': page,
                'media_type': 'movie',
                'title': 'movie',
                'adult': page <= 8,
              },
            ],
          }),
          200,
        );
      }),
    );
    final account = TmdbAccountService(config: () => config);
    final provider = TmdbHomeRecommendationService(
      service: service,
      account: account,
    );
    addTearDown(() {
      provider.close();
      account.dispose();
      service.close();
    });
    final first = await provider.load(
      kind: TmdbHomeRecommendationKind.trending,
    );
    expect(pages.length, lessThanOrEqualTo(8));
    expect(first.items, isEmpty);
    expect(first.hasMore, isTrue);
    expect(first.endReason, 'scan_budget');
    final second = await provider.load(
      kind: TmdbHomeRecommendationKind.trending,
      offset: first.nextOffset,
    );
    expect(second.items.single.key, 'movie:9');
    expect(second.hasMore, isFalse);
    expect(pages, [1, 2, 3, 4, 5, 6, 7, 8, 9]);
  });
}
