/// PC 侧同步客户端（`docs/phase5/design/02` §3.2）。
///
/// 方向与 `sync_server.dart` 相反：这里是 **PC 当调用方**，向安卓的
/// `/action?do=sync` 手动安全推送历史/收藏。生产路径拒绝设置/备份发送。
///
/// ## `mode` 语义（源码实证，`design/02` §3.2）
///
/// `mode` 从**被请求方**视角定义：
/// - PC **推送**给安卓 → `mode=1`（“你接收我发的”）；
/// - PC **拉取**安卓数据 → `mode=2` + `device=<PC 的 Device JSON>`；
/// - 双向 → `mode=0` + `device=<PC 的 Device JSON>`。
///
/// 写错方向会静默失效，因此这里集中构造路径（[buildSyncActionPath]），
/// 由测试锁定（`design/03` §3.4 用例 1）。
///
/// ## 两条必须校验的前置条件（P5）
///
/// 1. `type=history` 时 `config` 必须含**非空 `configKey`（桥接源）或非空
///    `url`（本地导入的老形态）**：安卓的 `syncHistory` 首行就是
///    `if (config.getUrl() == null) return;` —— 静默无操作但返回 200，
///    不校验就会把“什么都没写”报成成功；带 `configKey` 时安卓走
///    `pushScopedHistory`，按 cid 直接写库、根本不读 `url`；
/// 2. 请求必须打到 PC 视角的**可达地址**，并显式设置 `Host` 头，
///    与 T4 桥接同一约定（`design/01` §4）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/android_bridge.dart';
import '../core/android_sync.dart';
import '../core/app_error.dart';
import '../core/protocol.dart';
import 'lan_sync_transport.dart';
import 'log_service.dart';

/// 一次推送的结果。
class SyncPushResult {
  const SyncPushResult({
    required this.statusCode,
    required this.body,
    required this.type,
    required this.mode,
    required this.itemCount,
    this.stats,
  });

  final int statusCode;

  /// 对端响应正文（PC 服务端会回 `OK applied=… skipped=… failed=…`）。
  final String body;

  final String type;
  final String mode;

  /// 本次发送的条目数。
  final int itemCount;

  /// 从响应正文解析出的明细（对端没给明细时为 `null`）。
  final SyncMergeStats? stats;

  /// 对端是否自报明细不闭合（`applied+skipped+failed != total`）。
  bool get isInconsistent => body.contains('INCONSISTENT');

  String describe() =>
      'push type=$type mode=$mode items=$itemCount status=$statusCode'
      '${stats == null ? '' : ' ${stats!.describe()}'}';

  @override
  String toString() => describe();
}

/// 向安卓推送与拉取的客户端。
class SyncClient {
  SyncClient({
    required this.log,
    LanSyncTransport? secureTransport,
    this.timeout = const Duration(seconds: 30),
  }) : _testClient = null,
       _secureTransport = secureTransport ?? LanSyncTransport();

  /// Explicit legacy protocol-test seam; never used by production composition.
  @visibleForTesting
  SyncClient.forTesting({
    required this.log,
    required http.Client client,
    this.timeout = const Duration(seconds: 30),
  }) : _testClient = client,
       _secureTransport = LanSyncTransport();

  final http.Client? _testClient;
  final LanSyncTransport _secureTransport;
  final LogService log;

  /// 推送超时（`design/02` §4.3 对齐服务端的 30 s）。
  final Duration timeout;

  void close() {
    _testClient?.close();
    _secureTransport.close();
  }

  Future<String> probeFingerprint(String deviceBase) =>
      _secureTransport.probeFingerprint(deviceBase);

  Future<void> pair({
    required String deviceBase,
    required String targetUuid,
    required String deviceUuid,
    required String fingerprint,
    required String code,
  }) => _secureTransport.pair(
    deviceBase: deviceBase,
    targetUuid: targetUuid,
    deviceUuid: deviceUuid,
    fingerprint: fingerprint,
    code: code,
  );

  bool isPaired({required String deviceBase, required String targetUuid}) =>
      _secureTransport.isPaired(deviceBase: deviceBase, targetUuid: targetUuid);

  void revokePairing(String targetUuid) => _secureTransport.revoke(targetUuid);

  /// 把本地历史推给安卓（`design/02` §3.5）。
  ///
  /// [configJson] 必须是含非空 `url` 的 JSON 对象——见库注释第 1 条。
  Future<SyncPushResult> pushHistory({
    required String deviceBase,
    required String configJson,
    required List<SyncHistoryItem> items,
    SyncOptions options = SyncOptions.pcDefault,
  }) async {
    final configKey = requireTargetConfig(configJson, deviceBase);
    final targets = items.map((item) => item.toAndroidJson()).toList();
    return _post(
      deviceBase: deviceBase,
      type: 'history',
      mode: '1',
      form: {
        'config': configJson,
        // 方案 B §3.5：带标识时安卓按 cid 直接写库，既不 Config.find
        // （凭空建出一个「桥接源」）也不 VodConfig.load（切走当前源）。
        if (configKey.isNotEmpty) 'configKey': configKey,
        'targets': jsonEncode(targets),
        'options': options.jsonText,
      },
      itemCount: targets.length,
    );
  }

  /// 把本地收藏推给安卓（`type=keep`）。
  Future<SyncPushResult> pushKeep({
    required String deviceBase,
    required List<SyncFavoriteItem> items,
    SyncOptions options = SyncOptions.pcDefault,
    String configsJson = '[]',
  }) async {
    final targets = items.map((item) => item.toAndroidJson()).toList();
    return _post(
      deviceBase: deviceBase,
      type: 'keep',
      mode: '1',
      form: {
        'targets': jsonEncode(targets),
        'configs': configsJson,
        'options': options.jsonText,
      },
      itemCount: targets.length,
    );
  }

  /// Stage 1 deliberately refuses settings and backup without serializing data.
  Future<SyncPushResult> pushBackup({
    required String deviceBase,
    required Map<String, Object?> backup,
    SyncOptions options = SyncOptions.pcDefault,
  }) async {
    throw AppError(
      AppErrorKind.syncPeerError,
      '当前安全发送阶段不支持同步设置或备份；请通过 APK 局域网配对发送历史与收藏',
      statusCode: 403,
      retryable: false,
    );
  }

  /// 请求安卓把它的数据推给 PC（`mode=2` + `device`，`design/02` §3.2）。
  ///
  /// 这是"便利路径"：PC 的常规接收方式是自己的服务端被动接收推送。
  Future<SyncPushResult> requestPull({
    required String deviceBase,
    required String type,
    required String pcDeviceJson,
  }) async {
    return _post(
      deviceBase: deviceBase,
      type: type,
      mode: '2',
      // `mode=2` 时安卓**不会**应用请求体载荷，因此载荷给空占位即可。
      form: {'device': pcDeviceJson},
      itemCount: 0,
      requirePayload: false,
    );
  }

  // ------------------------------------------------------------------ 内部

  /// 校验 [configJson] 能否定位安卓上的一条配置，返回它的 configKey。
  ///
  /// 返回空串表示「老形态：只有 url」，调用方不发 configKey 字段；返回非空表示
  /// 「按源标识写库」，此时 url 完全不参与校验——桥接源的 url 天然就是网关地址
  /// （见 [_rejectGatewayUrl] 的缺陷说明），拿它做校验只会把正常推送拦下来。
  String requireTargetConfig(String configJson, String deviceBase) {
    Object? decoded;
    try {
      decoded = jsonDecode(configJson);
    } on FormatException {
      throw AppError(
        AppErrorKind.syncPayloadInvalid,
        '同步配置不是合法 JSON',
        detail: 'config',
      );
    }
    final map = asMap(decoded);
    final configKey = (asString(map['configKey']) ?? '').trim();
    if (configKey.isNotEmpty) return configKey;
    final url = (asString(map['url']) ?? '').trim();
    if (url.isEmpty) {
      throw AppError(
        AppErrorKind.syncPayloadInvalid,
        '推送历史前必须选择与安卓当前一致的配置（config.url 为空时'
        '安卓会静默忽略全部记录，却仍返回成功）',
        detail: 'config.url',
      );
    }
    _rejectGatewayUrl(url, deviceBase);
    return '';
  }

  /// 拒绝把**安卓网关自己的地址**当成 `config.url`（防回归，方案 B §4.3）。
  ///
  /// 缺陷原样（用户可见现象「反而给安卓版新增了一个桥接源」）：PC 曾把桥接
  /// 记录的 `origin`（网关地址）当 `config.url` 发过去，安卓
  /// `Action.syncHistory` → `Config.find(Config.objectFrom(config))` 查不到
  /// 该 url 就 `Config.create(type, url)` → **`.insert()`**，于是安卓库里凭空
  /// 多出一行「桥接源」，还会顺带切走安卓当前激活源。
  ///
  /// 现在推送一律带 `configKey`，安卓按标识写库、根本不读 url；这层断言是给
  /// 「老安卓 + 万一又拼错载荷」留的兜底：宁可明确报错，也不能静默污染用户
  /// 设备上的配置列表。
  void _rejectGatewayUrl(String url, String deviceBase) {
    final target = Uri.tryParse(url);
    if (target == null || target.host.isEmpty) return;
    final String deviceHostPort;
    try {
      deviceHostPort = hostPortOf(deviceBase);
    } on AppError {
      return;
    }
    final urlHostPort =
        '${target.host}:${target.hasPort ? target.port : androidDefaultPort}';
    if (urlHostPort != deviceHostPort) return;
    throw AppError(
      AppErrorKind.syncPayloadInvalid,
      '推送历史时 config.url 不能是安卓网关地址（那会让安卓凭空多出一个'
      '「桥接源」）；请改为该源自己的订阅地址',
      detail: 'config.url=${redactUrl(url)}',
    );
  }

  Future<SyncPushResult> _post({
    required String deviceBase,
    required String type,
    required String mode,
    required Map<String, String> form,
    required int itemCount,
    bool requirePayload = true,
  }) async {
    final base = normalizeBase(deviceBase);
    final path = buildSyncActionPath(mode: mode, type: type);
    final uri = Uri.parse('$base$path');
    final hostPort = hostPortOf(base);

    final int statusCode;
    final String body;
    try {
      if (_testClient != null) {
        final response = await _testClient
            .post(
              uri,
              headers: {
                'Host': hostPort,
                'Accept': 'text/plain',
                'Content-Type': 'application/x-www-form-urlencoded',
              },
              body: _encodeForm(form),
            )
            .timeout(timeout);
        statusCode = response.statusCode;
        body = utf8.decode(response.bodyBytes, allowMalformed: true);
      } else {
        final targetUuid = _secureTransport.targetUuidFor(base);
        if (targetUuid == null) {
          throw AppError(
            AppErrorKind.syncPeerError,
            '安全发送前请先核对 APK 屏幕指纹并配对；应用重启后需重新配对',
            retryable: false,
          );
        }
        final response = await _secureTransport
            .sendAction(
              deviceBase: base,
              targetUuid: targetUuid,
              type: type,
              mode: mode,
              form: _encodeForm(form),
            )
            .timeout(timeout);
        statusCode = response.status;
        body = utf8.decode(response.body, allowMalformed: true);
      }
    } on AppError {
      rethrow;
    } on TimeoutException catch (error) {
      throw AppError(
        AppErrorKind.syncPeerUnreachable,
        '同步超时（${timeout.inSeconds}s），对端未响应',
        detail: hostPort,
        retryable: true,
        cause: error,
      );
    } on SocketException catch (error) {
      throw AppError(
        AppErrorKind.syncPeerUnreachable,
        '无法连接对端设备：${error.osError?.message ?? '连接失败'}',
        detail: hostPort,
        retryable: true,
        cause: error,
      );
    } catch (error) {
      throw AppError(
        AppErrorKind.syncPeerUnreachable,
        '无法连接对端设备：${error.runtimeType}',
        detail: hostPort,
        retryable: true,
        cause: error,
      );
    }

    if (statusCode == 403) {
      // The secure APK gates LAN writes independently from the legacy local API.
      throw AppError(
        AppErrorKind.syncLocalWriteRejected,
        '安卓拒绝敏感写入：请打开 APK「增强功能 → 局域网控制授权」，'
        '启用「开启局域网控制接收」和「允许配对设备改设置、传文件、同步和推 APK」（允许敏感操作）；'
        '若配对凭据已撤销，请重新核对屏幕指纹并配对（403${body.isEmpty ? '' : '：$body'}）',
        detail: hostPort,
        statusCode: 403,
      );
    }
    if (statusCode < 200 || statusCode >= 300) {
      // 4xx/5xx 不得静默、不得折叠成"连不上"（`design/02` §6 的 `syncPeerError`）。
      throw AppError(
        AppErrorKind.syncPeerError,
        '对端返回 HTTP $statusCode'
        '${body.trim().isEmpty ? '' : '：${body.trim()}'}',
        detail: hostPort,
        statusCode: statusCode,
        retryable: statusCode >= 500,
      );
    }

    final result = SyncPushResult(
      statusCode: statusCode,
      body: body,
      type: type,
      mode: mode,
      itemCount: itemCount,
      stats: parseStats(body),
    );
    log.info(
      '${requirePayload ? '推送' : '请求拉取'}完成 ${result.describe()}',
      scope: 'sync',
    );
    return result;
  }

  String _encodeForm(Map<String, String> form) => form.entries
      .map(
        (entry) =>
            '${Uri.encodeQueryComponent(entry.key)}='
            '${Uri.encodeQueryComponent(entry.value)}',
      )
      .join('&');
}

/// 从对端响应正文里解析 `applied=… skipped=… failed=… total=…`。
///
/// 对端没给明细（例如把 PC 当成老版本安卓）时返回 `null`，而不是伪造 0。
SyncMergeStats? parseStats(String body) {
  int? pick(String key) {
    final match = RegExp('$key=(\\d+)').firstMatch(body);
    final text = match?.group(1);
    return text == null ? null : int.tryParse(text);
  }

  final applied = pick('applied');
  final skipped = pick('skipped');
  final failed = pick('failed');
  final total = pick('total');
  if (applied == null || skipped == null || failed == null || total == null) {
    return null;
  }
  return SyncMergeStats(
    applied: applied,
    skipped: skipped,
    failed: failed,
    total: total,
  );
}
