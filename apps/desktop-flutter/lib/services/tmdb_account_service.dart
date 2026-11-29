// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/tmdb_config.dart';
import '../core/tmdb_identity.dart';

class TmdbAccountException implements Exception {
  const TmdbAccountException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class TmdbAccountService extends ChangeNotifier {
  TmdbAccountService({
    required TmdbConfig Function() config,
    http.Client? client,
    File? sessionFile,
    DateTime Function()? clock,
    Duration timeout = const Duration(seconds: 12),
  }) : _config = config,
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _sessionFile = sessionFile,
       _clock = clock ?? DateTime.now,
       _timeout = timeout;
  final TmdbConfig Function() _config;
  final http.Client _client;
  final bool _ownsClient;
  final File? _sessionFile;
  final DateTime Function() _clock;
  final Duration _timeout;
  _AccountSession? _session;
  _PendingAuthorization? _pending;
  bool _busy = false, _disposed = false, _loaded = false;
  int _generation = 0;
  String? _error;
  bool get isConnected => _session != null;
  String? get accountId => _session?.accountId;
  bool get busy => _busy;
  String? get error => _error;
  bool get canAuthorize =>
      _config().enabled && _validToken(_config().accessToken);
  bool get hasPendingAuthorization => _pending != null;
  String? get cacheIdentity {
    final session = _session;
    if (session == null) return null;
    return [
      session.accountId,
      sha256.convert(utf8.encode(session.token)).toString(),
    ].join(':');
  }

  Uri? get authorizationUrl {
    final pending = _pending;
    if (pending == null) return null;
    return Uri.https('www.themoviedb.org', '/auth/access', {
      'request_token': pending.token,
    });
  }

  Future<void> load() async {
    if (_loaded || _disposed) return;
    _loaded = true;
    try {
      final file = _sessionFile;
      if (file != null && file.existsSync()) {
        _session = _AccountSession.parse(jsonDecode(file.readAsStringSync()));
        _generation++;
        _notify();
      }
    } catch (_) {
      _session = null;
    }
  }

  Future<Uri?> beginAuthorization() async {
    if (_disposed || _busy) return null;
    _loaded = true;
    if (!canAuthorize) {
      _error = '请先保存 TMDB API Read Access Token，再连接账号。API Key 仍可用于本周趋势。';
      _notify();
      return null;
    }
    final appToken = _config().accessToken.trim();
    final generation = ++_generation;
    _busy = true;
    _error = null;
    _pending = null;
    _notify();
    try {
      final body = await _request(
        'POST',
        '/4/auth/request_token',
        token: appToken,
        body: const {},
      );
      if (!_current(generation) || _config().accessToken.trim() != appToken) {
        return null;
      }
      final token = body['request_token'];
      if (token is! String || !_validToken(token)) {
        throw const TmdbAccountException('TMDB 未返回有效授权请求，请重试。');
      }
      final expiry =
          DateTime.tryParse(body['expires_at']?.toString() ?? '') ??
          _clock().add(const Duration(minutes: 15));
      _pending = _PendingAuthorization(token.trim(), appToken, expiry);
      return authorizationUrl;
    } catch (error) {
      if (_current(generation)) _error = _safeMessage(error);
      return null;
    } finally {
      if (_current(generation)) {
        _busy = false;
        _notify();
      }
    }
  }

  Future<bool> completeAuthorization() async {
    if (_disposed || _busy) return false;
    final pending = _pending;
    if (pending == null) return false;
    if (!pending.expiresAt.isAfter(_clock())) {
      cancelAuthorization();
      _error = '授权请求已过期，请重新连接 TMDB。';
      _notify();
      return false;
    }
    if (!canAuthorize ||
        _config().accessToken.trim() != pending.applicationToken) {
      cancelAuthorization();
      _error = '应用凭据已变化，请重新发起 TMDB 账号连接。';
      _notify();
      return false;
    }
    final generation = _generation;
    _busy = true;
    _error = null;
    _notify();
    try {
      final body = await _request(
        'POST',
        '/4/auth/access_token',
        token: pending.applicationToken,
        body: {'request_token': pending.token},
      );
      if (!_current(generation) ||
          _config().accessToken.trim() != pending.applicationToken) {
        return false;
      }
      final session = _AccountSession.parse(body);
      if (session == null) {
        throw const TmdbAccountException('TMDB 未返回完整账号身份，请先在浏览器授权后重试。');
      }
      if (!_persist(session)) {
        _session = null;
        _pending = null;
        _busy = false;
        _generation++;
        _error = _persist(null)
            ? '无法保存本机账号连接，当前连接已取消，请检查配置目录后重试。'
            : '账号连接已取消，但本机旧记录清除失败，请检查配置目录后重试。';
        _notify();
        return false;
      }
      _session = session;
      _pending = null;
      _busy = false;
      _generation++;
      _notify();
      return true;
    } catch (error) {
      if (_current(generation)) _error = _safeMessage(error);
      return false;
    } finally {
      if (_current(generation)) {
        _busy = false;
        _notify();
      }
    }
  }

  void cancelAuthorization() {
    if (_disposed) return;
    _generation++;
    _pending = null;
    _busy = false;
    _error = null;
    _notify();
  }

  Future<void> disconnect() async {
    if (_disposed) return;
    _loaded = true;
    final session = _session;
    final generation = ++_generation;
    _session = null;
    _pending = null;
    _busy = false;
    _error = _persist(null) ? null : '连接已断开，但本机记录删除失败，请检查配置目录。';
    _notify();
    if (session == null) return;
    try {
      await _request(
        'DELETE',
        '/4/auth/access_token',
        token: session.token,
        body: {'access_token': session.token},
      );
    } catch (_) {
      if (_current(generation) && _error == null) {
        _error = '已在本机退出；远端授权未撤销，可在 TMDB 账号设置中移除授权。';
        _notify();
      }
    }
  }

  Future<Map<String, Object?>> recommendations(
    TmdbMediaType type, {
    int page = 1,
  }) async {
    final session = _session;
    if (_disposed || session == null || !_config().enabled) {
      throw const TmdbAccountException('请先连接 TMDB 账号。');
    }
    final generation = _generation;
    try {
      final body = await _request(
        'GET',
        '/4/account/${session.accountId}/${type.name}/recommendations',
        token: session.token,
        query: {
          'page': page.clamp(1, 500).toString(),
          'language': _config().language,
        },
      );
      if (!_current(generation)) {
        throw const TmdbAccountException('账号连接已变化，请重试。');
      }
      return body;
    } on TmdbAccountException catch (error) {
      if (_current(generation) &&
          (error.statusCode == 401 || error.statusCode == 403)) {
        _generation++;
        _session = null;
        _pending = null;
        _busy = false;
        _persist(null);
        _error = 'TMDB 账号授权已失效，请重新连接。';
        _notify();
      }
      rethrow;
    }
  }

  Future<Map<String, Object?>> _request(
    String method,
    String path, {
    required String token,
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    if (!_validToken(token)) {
      throw const TmdbAccountException('TMDB 凭据无效，请重新配置。');
    }
    final request = http.Request(
      method,
      Uri.https('api.themoviedb.org', path, query),
    )..followRedirects = false;
    request.headers.addAll({
      'Authorization': 'Bearer ${token.trim()}',
      'accept': 'application/json',
    });
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    try {
      final stream = await _client.send(request).timeout(_timeout);
      final response = await http.Response.fromStream(stream).timeout(_timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw TmdbAccountException(
          'TMDB 账号请求失败（HTTP ${response.statusCode}），请重试或重新连接。',
          statusCode: response.statusCode,
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map || decoded['success'] == false) {
        throw const TmdbAccountException('TMDB 授权尚未完成或请求未成功，请在浏览器确认授权后重试。');
      }
      return decoded.cast<String, Object?>();
    } on TmdbAccountException {
      rethrow;
    } on TimeoutException {
      throw const TmdbAccountException('TMDB 账号请求超时，请稍后重试。');
    } catch (_) {
      throw const TmdbAccountException('无法连接 TMDB 账号服务，请检查网络后重试。');
    }
  }

  bool _persist(_AccountSession? session) {
    final file = _sessionFile;
    if (file == null) return true;
    final temp = File('${file.path}.tmp');
    try {
      if (session == null) {
        if (file.existsSync()) file.deleteSync();
        if (temp.existsSync()) temp.deleteSync();
      } else {
        file.parent.createSync(recursive: true);
        temp.writeAsStringSync(
          jsonEncode({
            'account_id': session.accountId,
            'access_token': session.token,
          }),
          flush: true,
        );
        temp.renameSync(file.path);
      }
      return true;
    } catch (_) {
      try {
        if (temp.existsSync()) temp.deleteSync();
      } catch (_) {}
      return false;
    }
  }

  bool _current(int generation) => !_disposed && _generation == generation;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static bool _validToken(String token) =>
      token.trim().isNotEmpty && !RegExp(r'[\r\n]').hasMatch(token);
  static String _safeMessage(Object error) =>
      error is TmdbAccountException ? error.message : 'TMDB 账号连接失败，请稍后重试。';
  @override
  void dispose() {
    _disposed = true;
    _generation++;
    if (_ownsClient) _client.close();
    super.dispose();
  }
}

class _AccountSession {
  const _AccountSession(this.accountId, this.token);
  final String accountId, token;
  static _AccountSession? parse(Object? value) {
    if (value is! Map) return null;
    final id = value['account_id'], token = value['access_token'];
    if (id is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id.trim()) ||
        token is! String ||
        !TmdbAccountService._validToken(token)) {
      return null;
    }
    return _AccountSession(id.trim(), token.trim());
  }
}

class _PendingAuthorization {
  const _PendingAuthorization(
    this.token,
    this.applicationToken,
    this.expiresAt,
  );
  final String token, applicationToken;
  final DateTime expiresAt;
}
