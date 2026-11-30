import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/tmdb_account_service.dart';

void main() {
  final now = DateTime.utc(2026, 11, 28, 12);
  const config = TmdbConfig(
    accessToken: 'application-read-token',
    apiBase: 'https://proxy.invalid/3',
  );
  http.Response json(Map<String, Object?> value, [int status = 200]) =>
      http.Response(jsonEncode(value), status);
  http.Response authorized(http.Request r) {
    if (r.url.path == '/4/auth/request_token') {
      return json({
        'request_token': 'request-value',
        'expires_at': '2026-11-28T12:15:00Z',
      });
    }
    if (r.method == 'DELETE') return json({'success': true});
    return json({
      'account_id': 'account-a',
      'access_token': 'user-access-token',
      'success': true,
    });
  }

  test(
    'API-key-only configuration cannot create a current user session',
    () async {
      var calls = 0;
      final account = TmdbAccountService(
        config: () => const TmdbConfig(apiKey: 'application-key'),
        clock: () => now,
        client: MockClient((r) async {
          calls++;
          return authorized(r);
        }),
      );
      addTearDown(account.dispose);
      expect(await account.beginAuthorization(), isNull);
      expect(account.isConnected, isFalse);
      expect(account.canAuthorize, isFalse);
      expect(account.error, contains('Read Access Token'));
      expect(calls, 0);
    },
  );
  test('browser flow separates application and user tokens and ignores configured proxies', () async {
    final requests = <http.Request>[];
    final account = TmdbAccountService(
      config: () => config,
      clock: () => now,
      client: MockClient((r) async {
        requests.add(r);
        if (r.url.path.endsWith('/tv/recommendations')) {
          return json({'results': [], 'page': 1, 'total_pages': 1});
        }
        return authorized(r);
      }),
    );
    addTearDown(account.dispose);
    final uri = await account.beginAuthorization();
    expect(uri?.host, 'www.themoviedb.org');
    expect(uri?.queryParameters['request_token'], 'request-value');
    expect(account.isConnected, isFalse);
    expect(await account.completeAuthorization(), isTrue);
    expect(account.accountId, 'account-a');
    await account.recommendations(TmdbMediaType.tv);
    expect(requests.every((r) => r.url.host == 'api.themoviedb.org'), isTrue);
    expect(
      requests[0].headers['authorization'],
      'Bearer application-read-token',
    );
    expect(
      requests[1].headers['authorization'],
      'Bearer application-read-token',
    );
    expect(jsonDecode(requests[1].body), {'request_token': 'request-value'});
    expect(requests.last.headers['authorization'], 'Bearer user-access-token');
    expect(requests.last.url.path, '/4/account/account-a/tv/recommendations');
    expect(account.cacheIdentity, isNot(contains('user-access-token')));
    expect(account.toString(), isNot(contains('user-access-token')));
  });
  test('expired pending request cannot exchange a token', () async {
    var clock = now;
    var calls = 0;
    final account = TmdbAccountService(
      config: () => config,
      clock: () => clock,
      client: MockClient((r) async {
        calls++;
        return authorized(r);
      }),
    );
    addTearDown(account.dispose);
    await account.beginAuthorization();
    clock = now.add(const Duration(minutes: 16));
    expect(await account.completeAuthorization(), isFalse);
    expect(account.hasPendingAuthorization, isFalse);
    expect(account.error, contains('过期'));
    expect(calls, 1);
  });
  test(
    'changing application credentials invalidates a pending exchange',
    () async {
      var current = config;
      var exchanges = 0;
      final account = TmdbAccountService(
        config: () => current,
        clock: () => now,
        client: MockClient((r) async {
          if (r.url.path == '/4/auth/access_token') exchanges++;
          return authorized(r);
        }),
      );
      addTearDown(account.dispose);
      await account.beginAuthorization();
      current = const TmdbConfig(accessToken: 'other-application-token');
      expect(await account.completeAuthorization(), isFalse);
      expect(account.isConnected, isFalse);
      expect(exchanges, 0);
    },
  );
  test('malformed exchange does not persist an incomplete identity', () async {
    final account = TmdbAccountService(
      config: () => config,
      clock: () => now,
      client: MockClient(
        (r) async => r.url.path.endsWith('/request_token')
            ? authorized(r)
            : json({'success': true, 'access_token': 'user-access-token'}),
      ),
    );
    addTearDown(account.dispose);
    await account.beginAuthorization();
    expect(await account.completeAuthorization(), isFalse);
    expect(account.isConnected, isFalse);
    expect(account.error, isNot(contains('user-access-token')));
  });
  test('user session survives restart only in its dedicated file and logout removes it', () async {
    final dir = await Directory.systemTemp.createTemp('tmdb-account-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File([dir.path, 'tmdb_account.json'].join('/'));
    final account = TmdbAccountService(
      config: () => config,
      clock: () => now,
      sessionFile: file,
      client: MockClient((r) async => authorized(r)),
    );
    await account.beginAuthorization();
    expect(await account.completeAuthorization(), isTrue);
    expect(file.existsSync(), isTrue);
    expect(config.toJson().values, isNot(contains('user-access-token')));
    account.dispose();
    final restored = TmdbAccountService(
      config: () => config,
      clock: () => now,
      sessionFile: file,
      client: MockClient((r) async => authorized(r)),
    );
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.accountId, 'account-a');
    await restored.disconnect();
    expect(restored.isConnected, isFalse);
    expect(file.existsSync(), isFalse);
  });
  test(
    'bad session file does not block startup or create an account',
    () async {
      final dir = await Directory.systemTemp.createTemp('tmdb-account-test-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File([dir.path, 'tmdb_account.json'].join('/'))
        ..writeAsStringSync('{not-json');
      final account = TmdbAccountService(
        config: () => config,
        sessionFile: file,
      );
      addTearDown(account.dispose);
      await account.load();
      expect(account.isConnected, isFalse);
    },
  );
  test(
    '401 clears current identity and keeps errors free of server secrets',
    () async {
      final account = TmdbAccountService(
        config: () => config,
        clock: () => now,
        client: MockClient(
          (r) async => r.url.path.endsWith('/recommendations')
              ? json({
                  'status_message': 'user-access-token application-read-token',
                }, 401)
              : authorized(r),
        ),
      );
      addTearDown(account.dispose);
      await account.beginAuthorization();
      await account.completeAuthorization();
      await expectLater(
        account.recommendations(TmdbMediaType.movie),
        throwsA(isA<TmdbAccountException>()),
      );
      expect(account.isConnected, isFalse);
      expect(account.error, isNot(contains('user-access-token')));
      expect(account.error, isNot(contains('application-read-token')));
    },
  );
  test(
    'offline remote revocation does not keep local session connected',
    () async {
      final account = TmdbAccountService(
        config: () => config,
        clock: () => now,
        client: MockClient((r) async {
          if (r.method == 'DELETE') throw const SocketException('offline');
          return authorized(r);
        }),
      );
      addTearDown(account.dispose);
      await account.beginAuthorization();
      await account.completeAuthorization();
      await account.disconnect();
      expect(account.isConnected, isFalse);
      expect(account.error, isNot(contains('user-access-token')));
    },
  );
  test(
    'exchange completing after logout cannot recreate the user session',
    () async {
      final exchange = Completer<http.Response>();
      final started = Completer<void>();
      final account = TmdbAccountService(
        config: () => config,
        clock: () => now,
        client: MockClient((r) async {
          if (r.url.path == '/4/auth/access_token' && r.method == 'POST') {
            started.complete();
            return exchange.future;
          }
          return authorized(r);
        }),
      );
      addTearDown(account.dispose);
      await account.beginAuthorization();
      final completing = account.completeAuthorization();
      await started.future;
      await account.disconnect();
      exchange.complete(
        json({'account_id': 'account-a', 'access_token': 'user-access-token'}),
      );
      expect(await completing, isFalse);
      expect(account.isConnected, isFalse);
      expect(account.busy, isFalse);
    },
  );
  test('a failed replacement-session save clears the previous account instead of leaving it connected', () async {
    final dir = Directory.systemTemp.createTempSync('tmdb-account-write-fail-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File([dir.path, 'tmdb_account.json'].join('/'));
    var replacing = false;
    final account = TmdbAccountService(
      config: () => config,
      clock: () => now,
      sessionFile: file,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/request_token')) {
          return authorized(request);
        }
        return json({
          'account_id': replacing ? 'account-b' : 'account-a',
          'access_token': replacing
              ? 'user-access-token-b'
              : 'user-access-token-a',
        });
      }),
    );
    addTearDown(account.dispose);
    await account.beginAuthorization();
    expect(await account.completeAuthorization(), isTrue);
    expect(account.accountId, 'account-a');
    file.deleteSync();
    Directory(file.path).createSync();
    replacing = true;
    await account.beginAuthorization();
    expect(await account.completeAuthorization(), isFalse);
    expect(account.isConnected, isFalse);
    expect(account.accountId, isNull);
    expect(account.hasPendingAuthorization, isFalse);
    expect(account.error, isNot(contains('user-access-token-b')));
  });
}
