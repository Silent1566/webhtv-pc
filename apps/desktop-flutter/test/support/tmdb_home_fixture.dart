import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/detail_recommendation.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_home_recommendation.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/state/detail_recommendation_state.dart';

TmdbAccountService fixtureTmdbAccount(Directory directory) {
  final file = File([directory.path, 'fixture_tmdb_account.json'].join('/'));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    jsonEncode({
      'account_id': 'fixture-account',
      'access_token': 'fixture-user-token',
    }),
  );
  final account = TmdbAccountService(
    config: () => const TmdbConfig(apiKey: 'fixture'),
    sessionFile: file,
    client: MockClient((_) async => http.Response('{"success":true}', 200)),
  );
  unawaited(account.load());
  return account;
}

class FixtureTmdbHomeProvider implements TmdbHomeRecommendationProvider {
  FixtureTmdbHomeProvider(DetailRecommendationDependencies dependencies)
    : _loaders = dependencies.loaders;
  final Map<RecommendationRow, RecommendationLoader> _loaders;
  bool _closed = false;
  @override
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0,
    int pageSize = 12,
    Set<String> blockedTitles = const {},
  }) async {
    if ((kind != TmdbHomeRecommendationKind.account && kind != TmdbHomeRecommendationKind.personal) || _closed) {
      return const RecommendationPage();
    }
    final loader = _loaders[RecommendationRow.tmdb];
    if (loader == null) return const RecommendationPage();
    return loader(
      RecommendationRequest(
        current: const RecommendationSeed(title: 'fixture'),
        offset: offset,
        pageSize: pageSize,
        blockedTitles: blockedTitles,
      ),
    );
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
  }
}
