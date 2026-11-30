import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('account changes reach app listeners without changing application credentials', () async {
    final dir = Directory.systemTemp.createTempSync('tmdb-account-owner-');
    final account = TmdbAccountService(
      config: () => const TmdbConfig(accessToken: 'application-read-token'),
      client: MockClient(
        (r) async => http.Response('{"request_token":"request-value"}', 200),
      ),
    );
    final state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': dir.path,
          'data': dir.path,
          'cache': dir.path,
          'state': dir.path,
        },
      ),
      tmdbAccount: account,
      warmAutoRoutes: false,
      externalPlayerDetector: () => [],
    );
    addTearDown(() {
      state.dispose();
      dir.deleteSync(recursive: true);
    });
    var changes = 0;
    state.addListener(() => changes++);
    expect(identical(state.tmdbAccount, account), isTrue);
    await account.beginAuthorization();
    expect(changes, greaterThan(0));
    expect(state.tmdbConfig.accessToken, isEmpty);
    expect(state.tmdbConfig.apiKey, isEmpty);
    account.cancelAuthorization();
    expect(state.tmdbAccount.isConnected, isFalse);
  });
}
