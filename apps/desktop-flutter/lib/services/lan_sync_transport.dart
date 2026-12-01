import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../core/app_error.dart';

/// Direct, per-session TLS transport for Android's LAN pairing contract.
class LanSyncTransport {
  LanSyncTransport({this.timeout = const Duration(seconds: 12)})
    : _testTlsPort = null;
  LanSyncTransport.forTesting({
    required int tlsPort,
    this.timeout = const Duration(seconds: 12),
  }) : _testTlsPort = tlsPort;
  static const int firstHttpPort = 9978;
  static const int lastHttpPort = 9998;
  final Duration timeout;
  final int? _testTlsPort;
  final Map<String, _Pairing> _sessions = {};
  final Map<String, int> _pairingEpochs = {};
  final Map<String, Set<_ActiveRequest>> _activeClients = {};
  bool _closed = false;

  Uri controlUri(String deviceBase) {
    final source = Uri.tryParse(deviceBase);
    if (source == null ||
        source.scheme != 'http' ||
        source.host.isEmpty ||
        source.userInfo.isNotEmpty ||
        (source.hasPort &&
            (source.port < firstHttpPort || source.port > lastHttpPort)) ||
        (source.path.isNotEmpty && source.path != '/') ||
        source.hasQuery ||
        source.hasFragment) {
      throw _rejected('无效的安卓局域网地址');
    }
    final httpPort = source.hasPort ? source.port : firstHttpPort;
    return Uri(
      scheme: 'https',
      host: source.host,
      port: _testTlsPort ?? httpPort + 1000,
    );
  }

  Future<String> probeFingerprint(String deviceBase) async {
    final target = controlUri(deviceBase);
    SecureSocket? socket;
    try {
      socket = await SecureSocket.connect(
        target.host,
        target.port,
        context: SecurityContext(withTrustedRoots: false),
        onBadCertificate: (_) => true,
        timeout: timeout,
      );
      final certificate = socket.peerCertificate;
      if (certificate == null) {
        throw const SocketException('Missing peer certificate');
      }
      return sha256.convert(certificate.der).toString();
    } catch (_) {
      throw _rejected('无法建立安卓安全 TLS 连接；请确认 APK 支持局域网安全配对');
    } finally {
      socket?.destroy();
    }
  }

  Future<void> pair({
    required String deviceBase,
    required String targetUuid,
    required String deviceUuid,
    required String fingerprint,
    required String code,
  }) async {
    if (targetUuid.isEmpty ||
        deviceUuid.isEmpty ||
        !RegExp(r'^[0-9]{8}$').hasMatch(code)) {
      throw _rejected('配对失败：设备标识或 8 位配对码无效');
    }
    final pin = _normalizeFingerprint(fingerprint);
    if (pin == null) throw _rejected('配对失败：证书指纹格式无效');
    if (_closed) throw _rejected('安全同步会话已关闭');
    revoke(targetUuid);
    final epoch = _pairingEpochs[targetUuid]!;
    final target = controlUri(deviceBase);
    final discoveryOrigin = _discoveryOrigin(deviceBase);
    final info = await _request(
      target: target,
      fingerprint: pin,
      method: 'GET',
      path: '/lan/info',
      headers: const {},
      body: const [],
      targetUuid: targetUuid,
      epoch: epoch,
    );
    String infoUuid;
    try {
      infoUuid = utf8.decode(info.body, allowMalformed: false);
    } catch (_) {
      throw _rejected('配对失败：安卓设备标识格式无效');
    }
    if (info.status != HttpStatus.ok || infoUuid != targetUuid) {
      throw _rejected('配对失败：安全连接上的安卓设备标识不匹配');
    }
    if (_closed || _pairingEpochs[targetUuid] != epoch) {
      throw _rejected('安全配对已取消');
    }
    final exchange = await _request(
      target: target,
      fingerprint: pin,
      method: 'POST',
      path: '/lan/pair',
      headers: {
        HttpHeaders.contentTypeHeader: 'text/plain',
        HttpHeaders.contentLengthHeader: '8',
        'X-WebHTV-Device': deviceUuid,
      },
      body: ascii.encode(code),
      maxResponseBytes: 43,
      targetUuid: targetUuid,
      epoch: epoch,
    );
    String credential;
    try {
      credential = ascii.decode(exchange.body, allowInvalid: false);
    } catch (_) {
      throw _rejected('配对失败：APK 配对响应格式无效');
    }
    if (exchange.status != HttpStatus.ok ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(credential)) {
      throw _rejected('配对失败：APK 拒绝配对，请核对屏幕验证码并重试');
    }
    if (_closed || _pairingEpochs[targetUuid] != epoch) {
      throw _rejected('安全配对已取消');
    }
    _sessions[targetUuid]?.clear();
    _sessions[targetUuid] = _Pairing(
      origin: _origin(target),
      discoveryOrigin: discoveryOrigin,
      fingerprint: pin,
      credential: credential,
      deviceUuid: deviceUuid,
      epoch: epoch,
    );
  }

  bool isPaired({required String deviceBase, required String targetUuid}) {
    final session = _sessions[targetUuid];
    if (session == null) return false;
    try {
      return !_closed &&
          session.origin == _origin(controlUri(deviceBase)) &&
          session.discoveryOrigin == _discoveryOrigin(deviceBase);
    } catch (_) {
      return false;
    }
  }

  String? targetUuidFor(String deviceBase) {
    final target = controlUri(deviceBase);
    final matches = _sessions.entries.where(
      (entry) =>
          entry.value.origin == _origin(target) &&
          entry.value.discoveryOrigin == _discoveryOrigin(deviceBase),
    );
    return matches.length == 1 ? matches.single.key : null;
  }

  Future<LanSyncResponse> sendAction({
    required String deviceBase,
    required String targetUuid,
    required String type,
    required String mode,
    required String form,
  }) async {
    final session = _sessions[targetUuid];
    final target = controlUri(deviceBase);
    if (mode != '1' || (type != 'history' && type != 'keep')) {
      throw _rejected('安全发送阶段仅支持手动历史和收藏');
    }
    if (_closed ||
        session == null ||
        session.origin != _origin(target) ||
        session.discoveryOrigin != _discoveryOrigin(deviceBase)) {
      throw _rejected('安全发送前请先核对设备屏幕并重新配对');
    }
    final body = utf8.encode(form);
    return _request(
      target: target,
      fingerprint: session.fingerprint,
      method: 'POST',
      path: '/action?do=sync&mode=$mode&type=$type',
      headers: {
        'X-WebHTV-Device': session.deviceUuid,
        'X-WebHTV-Credential': session.credential,
        HttpHeaders.hostHeader: target.authority,
        HttpHeaders.acceptHeader: 'text/plain',
        HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
        HttpHeaders.contentLengthHeader: body.length.toString(),
      },
      body: body,
      targetUuid: targetUuid,
      epoch: session.epoch,
    );
  }

  void revoke(String targetUuid) {
    _pairingEpochs[targetUuid] = (_pairingEpochs[targetUuid] ?? 0) + 1;
    _sessions.remove(targetUuid)?.clear();
    _abortActive(targetUuid);
  }

  void close() {
    _closed = true;
    _pairingEpochs.clear();
    for (final clients in _activeClients.values) {
      for (final client in clients) {
        client.abort();
      }
    }
    _activeClients.clear();
    for (final session in _sessions.values) {
      session.clear();
    }
    _sessions.clear();
  }

  Future<LanSyncResponse> _request({
    required Uri target,
    required String fingerprint,
    required String method,
    required String path,
    required Map<String, String> headers,
    required List<int> body,
    required String targetUuid,
    required int epoch,
    int maxResponseBytes = 65536,
  }) async {
    final context = SecurityContext(withTrustedRoots: false);
    final client = HttpOverrides.runWithHttpOverrides(
      () => HttpClient(context: context),
      _DirectHttpOverrides(),
    );
    final active = _ActiveRequest(client);
    _activeClients
        .putIfAbsent(targetUuid, () => <_ActiveRequest>{})
        .add(active);
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = timeout;
    client.idleTimeout = timeout;
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      _ensureRequestCurrent(targetUuid, epoch);
      if (proxyHost != null ||
          proxyPort != null ||
          uri.host != target.host ||
          uri.port != target.port) {
        throw _rejected('安全连接目标无效');
      }
      final task = await Socket.startConnect(target.host, target.port);
      active.connecting = task;
      if (active.aborted) {
        task.cancel();
        throw _rejected('安全操作已取消');
      }
      final connection = () async {
        final raw = await task.socket;
        active.socket = raw;
        if (active.aborted) {
          raw.destroy();
          throw _rejected('安全操作已取消');
        }
        _ensureRequestCurrent(targetUuid, epoch);
        final secure = await SecureSocket.secure(
          raw,
          host: target.host,
          context: context,
          onBadCertificate: (cert) =>
              sha256.convert(cert.der).toString() == fingerprint,
        );
        active.socket = secure;
        if (active.aborted) {
          secure.destroy();
          throw _rejected('安全操作已取消');
        }
        _ensureRequestCurrent(targetUuid, epoch);
        final certificate = secure.peerCertificate;
        if (certificate == null ||
            sha256.convert(certificate.der).toString() != fingerprint) {
          secure.destroy();
          throw _rejected('安全连接指纹不匹配');
        }
        return secure;
      }();
      return ConnectionTask.fromSocket(connection, active.abort);
    };
    client.badCertificateCallback = (certificate, host, port) =>
        host.toLowerCase() == target.host.toLowerCase() &&
        port == target.port &&
        sha256.convert(certificate.der).toString() == fingerprint;
    try {
      return await (() async {
        _ensureRequestCurrent(targetUuid, epoch);
        final queryAt = path.indexOf('?');
        final endpoint = target.replace(
          path: queryAt < 0 ? path : path.substring(0, queryAt),
          query: queryAt < 0 ? null : path.substring(queryAt + 1),
        );
        final request = await Future.any<HttpClientRequest>([
          client.openUrl(method, endpoint),
          active.cancelled.future.then<HttpClientRequest>(
            (_) => throw _rejected('安全操作已取消'),
          ),
        ]).timeout(timeout);
        _ensureRequestCurrent(targetUuid, epoch);
        request.followRedirects = false;
        request.maxRedirects = 0;
        _ensureRequestCurrent(targetUuid, epoch);
        headers.forEach(request.headers.set);
        if (body.isNotEmpty) request.add(body);
        _ensureRequestCurrent(targetUuid, epoch);
        final response = await request.close().timeout(timeout);
        final bytes = <int>[];
        await for (final chunk in response.timeout(timeout)) {
          if (bytes.length + chunk.length > maxResponseBytes) {
            throw _rejected('安卓安全端点响应过大');
          }
          bytes.addAll(chunk);
        }
        if (response.isRedirect) throw _rejected('安卓安全端点拒绝重定向');
        return LanSyncResponse(response.statusCode, bytes);
      })().timeout(timeout);
    } on AppError {
      rethrow;
    } catch (error) {
      throw _rejected(
        error is TimeoutException
            ? '安卓安全连接超时，请确认设备仍在运行'
            : '安卓安全连接失败；请确认 APK 支持局域网配对并重新核对指纹',
      );
    } finally {
      active.abort();
      final clients = _activeClients[targetUuid];
      clients?.remove(active);
      if (clients?.isEmpty ?? false) _activeClients.remove(targetUuid);
    }
  }

  void _ensureRequestCurrent(String targetUuid, int epoch) {
    if (_closed || _pairingEpochs[targetUuid] != epoch) {
      throw _rejected('安全操作已取消');
    }
  }

  void _abortActive(String targetUuid) {
    final clients = _activeClients.remove(targetUuid);
    if (clients == null) return;
    for (final client in clients) {
      client.abort();
    }
  }

  String _discoveryOrigin(String deviceBase) {
    final source = Uri.parse(deviceBase);
    return '${source.host.toLowerCase()}:${source.hasPort ? source.port : firstHttpPort}';
  }

  String _origin(Uri uri) =>
      '${uri.scheme}://${uri.host.toLowerCase()}:${uri.port}';
  String? _normalizeFingerprint(String value) {
    final compact = value.replaceAll(':', '').replaceAll('-', '').toLowerCase();
    return RegExp(r'^[0-9a-f]{64}$').hasMatch(compact) ? compact : null;
  }

  AppError _rejected(String message) =>
      AppError(AppErrorKind.syncPeerError, message, retryable: false);
}

class _ActiveRequest {
  _ActiveRequest(this.client);
  final HttpClient client;
  final Completer<void> cancelled = Completer<void>();
  ConnectionTask<Socket>? connecting;
  Socket? socket;
  bool aborted = false;
  void abort() {
    if (aborted) return;
    aborted = true;
    connecting?.cancel();
    socket?.destroy();
    client.close(force: true);
    cancelled.complete();
  }
}

class _DirectHttpOverrides extends HttpOverrides {
  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) =>
      'DIRECT';
}

class _Pairing {
  _Pairing({
    required this.origin,
    required this.discoveryOrigin,
    required this.fingerprint,
    required this.credential,
    required this.deviceUuid,
    required this.epoch,
  });
  final String origin;
  final String discoveryOrigin;
  String fingerprint;
  String credential;
  final String deviceUuid;
  final int epoch;
  void clear() {
    credential = '';
    fingerprint = '';
  }
}

class LanSyncResponse {
  const LanSyncResponse(this.status, this.body);
  final int status;
  final List<int> body;
}
