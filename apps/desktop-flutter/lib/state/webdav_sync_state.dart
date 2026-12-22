import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import '../core/webdav_sync.dart';
import '../core/webdav_v3_master.dart';
import '../services/webdav_v3_sync_service.dart';
import '../core/sync_coordinator.dart';
import '../core/webdav_crypto.dart';
import '../services/settings_file.dart';
import '../services/storage.dart';
import '../services/log_service.dart';
import '../services/webdav_sync_service.dart';
import '../services/webdav_transport.dart';

class WebDavCredentials {
  const WebDavCredentials({
    required this.username,
    required this.password,
    this.encryptionPassphrase = '',
  });
  final String username;
  final String password;
  final String encryptionPassphrase;
}

abstract interface class WebDavCredentialStore {
  Future<WebDavCredentials?> read({
    required String scope,
    bool interactive = true,
  });
  Future<void> write(WebDavCredentials credentials, {required String scope});
  Future<void> clear({required String scope});
}

class SystemWebDavCredentialStore implements WebDavCredentialStore {
  SystemWebDavCredentialStore({
    FlutterSecureStorage? storage,
    this._preflight,
    this.preflightTimeout = const Duration(seconds: 7),
  }) : _storage = storage ?? const FlutterSecureStorage();
  final Duration preflightTimeout;
  final Future<void> Function(bool interactive)? _preflight;
  Future<void> _check(bool interactive) =>
      (_preflight?.call(interactive) ?? _checkLinux()).timeout(
        preflightTimeout,
      );
  final FlutterSecureStorage _storage;
  static String keyForScope(String scope) => 'webhtv.webdav.v2.$scope';

  Future<void> _checkLinux() async {
    if (!Platform.isLinux) return;
    if (Platform.environment['SECRET_BACKEND'] == 'file') {
      throw const WebDavSyncException('CREDENTIAL_STORE_UNAVAILABLE');
    }
    Future<String> call(List<String> args) async {
      final result = await Process.run('gdbus', [
        'call',
        '--session',
        '--timeout',
        '2',
        ...args,
      ]).timeout(const Duration(seconds: 2));
      if (result.exitCode != 0) {
        throw const WebDavSyncException('CREDENTIAL_STORE_UNAVAILABLE');
      }
      return result.stdout.toString();
    }

    final owner = await call([
      '--dest',
      'org.freedesktop.DBus',
      '--object-path',
      '/org/freedesktop/DBus',
      '--method',
      'org.freedesktop.DBus.NameHasOwner',
      'org.freedesktop.secrets',
    ]);
    if (!owner.contains('true')) {
      throw const WebDavSyncException('CREDENTIAL_STORE_UNAVAILABLE');
    }
  }

  @override
  Future<WebDavCredentials?> read({
    required String scope,
    bool interactive = true,
  }) async {
    if (Platform.isLinux && !interactive) {
      throw const WebDavSyncException('CREDENTIAL_STORE_LOCKED');
    }
    await _check(interactive);
    final raw = await _storage.read(
      key: keyForScope(scope),
      mOptions: MacOsOptions(
        authenticationUIBehavior: interactive ? 'allow' : 'fail',
      ),
    );
    if (raw == null) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map ||
        decoded['username'] is! String ||
        decoded['password'] is! String) {
      throw const WebDavSyncException('CREDENTIAL_STORE_INVALID');
    }
    return WebDavCredentials(
      username: decoded['username'] as String,
      password: decoded['password'] as String,
      encryptionPassphrase: decoded['encryptionPassphrase'] is String
          ? decoded['encryptionPassphrase'] as String
          : '',
    );
  }

  @override
  Future<void> write(
    WebDavCredentials credentials, {
    required String scope,
  }) async {
    await _check(true);
    await _storage.write(
      key: keyForScope(scope),
      value: jsonEncode({
        'username': credentials.username,
        'password': credentials.password,
        'encryptionPassphrase': credentials.encryptionPassphrase,
      }),
    );
  }

  @override
  Future<void> clear({required String scope}) async {
    await _check(true);
    await _storage.delete(key: keyForScope(scope));
  }
}

class WebDavSyncConfiguration {
  const WebDavSyncConfiguration({
    this.endpointUrl = '',
    this.username = '',
    this.anonymous = false,
    this.allowInsecureHttp = false,
    this.autoEnabled = false,
    this.credentialsSaved = false,
    this.pendingClear = false,
    this.selection = const WebDavSyncSelection(),
    this.protocolMode = WebDavProtocolMode.v2Plain,
  });
  final String endpointUrl;
  String get credentialEndpoint =>
      HttpWebDavTransport.credentialEndpoint(endpointUrl);
  final String username;
  final bool anonymous;
  final bool allowInsecureHttp;
  bool get protocolAllowed =>
      !endpointUrl.startsWith('http:') || allowInsecureHttp;
  final bool autoEnabled;
  final bool credentialsSaved;
  final bool pendingClear;
  final WebDavSyncSelection selection;
  final WebDavProtocolMode protocolMode;
  Map<String, Object?> toJson() => {
    'endpointUrl': endpointUrl,
    'username': username,
    'anonymous': anonymous,
    'allowInsecureHttp': allowInsecureHttp,
    'autoEnabled': autoEnabled,
    'credentialsSaved': credentialsSaved,
    'pendingClear': pendingClear,
    'selection': selection.toJson(),
    'protocolMode': protocolMode.name,
  };
  factory WebDavSyncConfiguration.fromJson(Object? raw) {
    if (raw is! Map) return const WebDavSyncConfiguration();
    final selection = WebDavSyncSelection.fromJson(raw['selection']);
    final mode =
        WebDavProtocolMode.values
            .where((value) => value.name == raw['protocolMode'])
            .firstOrNull ??
        WebDavProtocolMode.v2Plain;
    final endpoint = raw['endpointUrl'];
    if (endpoint is! String || endpoint.isEmpty) {
      return WebDavSyncConfiguration(selection: selection, protocolMode: mode);
    }
    final allowHttp = raw['allowInsecureHttp'] == true;
    final normalized = HttpWebDavTransport.normalizeEndpoint(
      endpoint,
      allowInsecureHttp: true,
      collection: mode.isV3,
    );
    return WebDavSyncConfiguration(
      allowInsecureHttp: allowHttp,
      endpointUrl: normalized.toString(),
      username: raw['username'] is String ? raw['username'] as String : '',
      anonymous: raw['anonymous'] == true && raw['pendingClear'] != true,
      autoEnabled:
          raw['autoEnabled'] == true &&
          raw['pendingClear'] != true &&
          (normalized.scheme == 'https' || allowHttp),
      credentialsSaved:
          raw['credentialsSaved'] == true && raw['pendingClear'] != true,
      pendingClear: raw['pendingClear'] == true,
      selection: mode.isV3 ? selection.copyWith(preferences: false) : selection,
      protocolMode: mode,
    );
  }
  WebDavSyncConfiguration withAuto(bool enabled) => WebDavSyncConfiguration(
    endpointUrl: endpointUrl,
    username: username,
    anonymous: anonymous,
    allowInsecureHttp: allowInsecureHttp,
    autoEnabled: enabled && protocolAllowed,
    credentialsSaved: credentialsSaved,
    pendingClear: pendingClear,
    selection: selection,
    protocolMode: protocolMode,
  );
  WebDavSyncConfiguration awaitingClear() => WebDavSyncConfiguration(
    endpointUrl: endpointUrl,
    username: username,
    pendingClear: true,
    selection: selection,
    protocolMode: protocolMode,
  );
}

typedef WebDavScheduler = VoidCallback Function(
  Duration interval,
  VoidCallback tick,
);
typedef WebDavTransportFactory = HttpWebDavTransport Function(
  String endpoint,
  String username,
  String password,
);
VoidCallback _realSchedule(Duration interval, VoidCallback tick) {
  final timer = Timer.periodic(interval, (_) => tick());
  return timer.cancel;
}

class WebDavSyncState extends ChangeNotifier {
  WebDavSyncState({
    required this.settingsPath,
    required this.journalFile,
    required this._database,
    WebDavCredentialStore? credentialStore,
    WebDavScheduler? scheduler,
    DateTime Function()? clock,
    this._transportFactory,
    this._preferencesStore,
    this._onSynced,
    String? profileId,
    this.log,
  }) : _credentialStore = credentialStore ?? SystemWebDavCredentialStore(),
       _scheduler = scheduler ?? _realSchedule,
       _clock = clock ?? DateTime.now,
       profileId =
           profileId ?? p.normalize(File(settingsPath).absolute.parent.path);
  static const autoInterval = Duration(minutes: 15);
  static const foregroundThrottle = Duration(seconds: 60);
  final String settingsPath;
  final File journalFile;
  final String profileId;
  final AppDatabase? Function() _database;
  final WebDavCredentialStore _credentialStore;
  final WebDavScheduler _scheduler;
  final DateTime Function() _clock;
  final WebDavTransportFactory? _transportFactory;
  final LogService? log;
  String _phase = 'idle';
  String get currentPhase => _phase;
  final WebDavPreferencesStore? Function()? _preferencesStore;
  final VoidCallback? _onSynced;
  WebDavSyncConfiguration _configuration = const WebDavSyncConfiguration();
  WebDavSyncConfiguration get configuration => _configuration;
  bool _loaded = false;
  bool get loaded => _loaded;
  bool _busy = false;
  bool get busy => _busy;
  bool _saving = false;
  bool get saving => _saving;
  bool _disposed = false;
  bool _foreground = false;
  bool get foreground => _foreground;
  int _generation = 0;
  int _configurationRevision = 0;
  int get configurationRevision => _configurationRevision;
  String? _lastError;
  String? get lastError => _lastError;
  String? _credentialStoreError;
  String? get credentialStoreError => _credentialStoreError;
  String? _lastNotice;
  String? get lastNotice => _lastNotice;
  DateTime? _lastSyncedAt;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? _lastSummary;
  String? get lastSummary => _lastSummary;
  bool get credentialsConfigured => _configuration.credentialsSaved;
  bool get encryptionPassphraseStatusKnown => _credentialsScope == currentScope;
  bool get encryptionPassphraseConfigured =>
      encryptionPassphraseStatusKnown &&
      (_credentials?.encryptionPassphrase.isNotEmpty ?? false);
  bool get pendingClear => _configuration.pendingClear;
  bool get canClearCredentials =>
      pendingClear || credentialsConfigured || _configuration.anonymous;
  static const _clearIncomplete =
      '凭据清除未完成，已停止同步。请恢复系统凭据存储或设置目录权限后点击“重试清除凭据”；无需重新输入密码。';
  File _clearMarker(String scope) =>
      File(p.join(journalFile.parent.path, 'webdav-clear-$scope.pending'));
  DateTime? _lastAttemptAt;
  VoidCallback? _stopTimer;
  HttpWebDavTransport? _transport;
  WebDavCredentials? _credentials;
  String? _credentialsScope;
  String scopeFor(WebDavSyncConfiguration configuration) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            configuration.credentialEndpoint,
            configuration.username,
            profileId,
          ]),
        ),
      )
      .toString();
  String get currentScope => scopeFor(_configuration);
  File get currentJournalFile =>
      File(p.join(journalFile.parent.path, configurationJournalFileName));
  String get configurationJournalFileName => _configuration.protocolMode.isV3
      ? 'webdav-$currentScope-${_configuration.protocolMode.name}-$_journalEpoch.json'
      : 'webdav-$currentScope-$_journalEpoch.json';
  String _journalEpoch = 'initial';
  bool get hasSelectedData => _configuration.selection.any;
  static const _noSelection = '至少选择一项同步范围。全不选时不会联网。';
  bool _configurationEditing = false;
  bool get configurationEditing => _configurationEditing;

  void reportConfigurationError(Object error) {
    if (_disposed) return;
    _lastNotice = null;
    _recordError(error, phase: 'validate');
    _notify();
  }

  void setConfigurationEditing(bool editing) {
    if (_disposed || _configurationEditing == editing) return;
    _configurationEditing = editing;
    if (editing && !_saving) cancel();
    _restartTimer();
    _notify();
  }

  bool _httpRevoked = false;
  bool get _protocolAllowed => _configuration.protocolAllowed && !_httpRevoked;
  bool get canSync =>
      loaded &&
      !configurationEditing &&
      hasSelectedData &&
      !pendingClear &&
      _protocolAllowed &&
      _configuration.endpointUrl.isNotEmpty &&
      (_configuration.protocolMode.isEncrypted
          ? credentialsConfigured
          : (_configuration.anonymous || credentialsConfigured));

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load({bool force = false}) async {
    if (_disposed || (_loaded && !force)) return;
    if (force) cancel();
    _lastError = null;
    _phase = 'load';
    final epochFile = File('${journalFile.path}.epoch');
    try {
      if (epochFile.existsSync()) {
        final savedEpoch = epochFile.readAsStringSync().trim();
        if (!RegExp(r'^\d+$').hasMatch(savedEpoch)) {
          throw const FormatException('Invalid WebDAV journal epoch');
        }
        _journalEpoch = savedEpoch;
      }
    } catch (error) {
      _recordError(error, code: 'JOURNAL_READ_FAILED', phase: 'load');
      _configuration = const WebDavSyncConfiguration();
      _loaded = true;
      _configurationRevision++;
      _restartTimer();
      _notify();
      return;
    }
    _credentials = null;
    _credentialsScope = null;
    try {
      Object? root;
      try {
        final file = File(settingsPath);
        root = file.existsSync()
            ? jsonDecode(file.readAsStringSync())
            : <String, Object?>{};
        if (root is! Map) throw const FormatException();
      } catch (error) {
        _recordError(error, code: 'SETTINGS_READ_FAILED', phase: 'load');
        _configuration = const WebDavSyncConfiguration();
        _loaded = true;
        _configurationRevision++;
        _restartTimer();
        _notify();
        return;
      }
      _configuration = WebDavSyncConfiguration.fromJson(root['webdav']);
      if (_clearMarker(currentScope).existsSync() || pendingClear) {
        _configuration = _configuration.awaitingClear();
        _recordError(
          const WebDavSyncException('CREDENTIAL_CLEAR_PENDING'),
          phase: 'load',
        );
      } else {
        _lastError = null;
      }
    } catch (error) {
      _configuration = const WebDavSyncConfiguration();
      _recordError(error, phase: 'load');
    }
    _loaded = true;
    _configurationRevision++;
    _restartTimer();
    _notify();
  }

  bool _persist(WebDavSyncConfiguration next) => writeSettingsSectionSync(
    path: settingsPath,
    writer: SettingsWriter.webdavSync,
    mutate: (root) {
      root['webdav'] = next.toJson();
      return true;
    },
  ).ok;

  static const credentialOperationTimeout = Duration(seconds: 30);
  Future<void>? _pendingCredentialOperation;

  Future<T> _withCredentialStore<T>(Future<T> Function() action) async {
    if (_pendingCredentialOperation != null) {
      throw const WebDavSyncException('CREDENTIAL_STORE_BUSY');
    }
    final operation = Future<T>.sync(action);
    final settled = operation.then<void>((_) {}, onError: (Object _) {});
    _pendingCredentialOperation = settled;
    unawaited(
      settled.then((_) {
        if (identical(_pendingCredentialOperation, settled)) {
          _pendingCredentialOperation = null;
        }
      }),
    );
    // Timing out a platform call cannot cancel the OS write. Keep it serialized
    // until it settles so a late reply cannot overwrite a retry's credentials.
    return operation.timeout(
      credentialOperationTimeout,
      onTimeout: () =>
          throw const WebDavSyncException('CREDENTIAL_STORE_TIMEOUT'),
    );
  }

  Future<bool> saveConfiguration({
    required String endpointUrl,
    String username = '',
    String password = '',
    bool anonymous = false,
    bool? allowInsecureHttp,
    WebDavSyncSelection? selection,
    WebDavProtocolMode? protocolMode,
    String encryptionPassphrase = '',
  }) async {
    if (_disposed || _busy) return false;
    if (pendingClear) {
      _recordError(
        const WebDavSyncException('CREDENTIAL_CLEAR_PENDING'),
        phase: 'save',
      );
      _notify();
      return false;
    }
    if (allowInsecureHttp == false &&
        _configuration.endpointUrl.startsWith('http:')) {
      cancel();
      _httpRevoked = true;
    }
    _busy = true;
    _saving = true;
    _lastError = null;
    _lastNotice = null;
    _notify();
    final generation = _generation;
    _phase = 'save';
    try {
      if (_pendingCredentialOperation != null) {
        throw const WebDavSyncException('CREDENTIAL_STORE_BUSY');
      }
      final nextMode = protocolMode ?? _configuration.protocolMode;
      final endpoint = HttpWebDavTransport.normalizeEndpoint(
        endpointUrl,
        allowInsecureHttp: true,
        collection: nextMode.isV3,
      ).toString();
      final user = anonymous ? '' : username.trim();
      final same =
          HttpWebDavTransport.credentialEndpoint(endpoint) ==
              _configuration.credentialEndpoint &&
          user == _configuration.username &&
          anonymous == _configuration.anonymous;
      final allowHttp =
          allowInsecureHttp ??
          (same && !_httpRevoked && _configuration.allowInsecureHttp);
      final httpDisabled = endpoint.startsWith('http:') && !allowHttp;
      if (httpDisabled && !(same && allowInsecureHttp == false)) {
        throw const WebDavSyncException('HTTPS_WEBDAV_URL_REQUIRED');
      }
      if (!anonymous &&
          (user.isEmpty ||
              (password.isEmpty && !(same && credentialsConfigured)))) {
        throw const WebDavSyncException('USERNAME_AND_PASSWORD_REQUIRED');
      }
      if (user.contains(':') ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(user + password)) {
        throw const WebDavSyncException('INVALID_WEBDAV_CREDENTIALS');
      }
      if (encryptionPassphrase.codeUnits.length >
              webDavCryptoMaxPassphraseCodeUnits ||
          encryptionPassphrase.trim().isEmpty &&
              encryptionPassphrase.isNotEmpty) {
        throw const WebDavSyncException('INVALID_WEBDAV_PASSPHRASE');
      }
      final requestedSelection = selection ?? _configuration.selection;
      final nextSelection = nextMode.isV3
          ? requestedSelection.copyWith(preferences: false)
          : requestedSelection;
      final next = WebDavSyncConfiguration(
        selection: nextSelection,
        endpointUrl: endpoint,
        username: user,
        anonymous: anonymous,
        credentialsSaved: !anonymous || nextMode.isEncrypted,
        allowInsecureHttp: allowHttp,
        protocolMode: nextMode,
        autoEnabled:
            same &&
            !httpDisabled &&
            _configuration.autoEnabled &&
            nextSelection.any,
      );
      final scope = scopeFor(next);
      var passphraseToSave = encryptionPassphrase;
      WebDavCredentials? existingCredentials = _credentialsScope == scope
          ? _credentials
          : null;
      if (existingCredentials == null &&
          (passphraseToSave.isNotEmpty ||
              nextMode.isEncrypted && password.isEmpty)) {
        existingCredentials = await _withCredentialStore(
          () => _credentialStore.read(scope: scope),
        );
      }
      if (nextMode.isEncrypted &&
          (passphraseToSave.isEmpty &&
              (existingCredentials?.encryptionPassphrase ?? '').isEmpty)) {
        throw const WebDavSyncException('WEBDAV_PASSPHRASE_REQUIRED');
      }
      if (nextMode.isEncrypted) {
        final checkedPassphrase = passphraseToSave.isEmpty
            ? existingCredentials!.encryptionPassphrase
            : passphraseToSave;
        if (checkedPassphrase.trim().isEmpty ||
            checkedPassphrase.length > webDavCryptoMaxPassphraseCodeUnits) {
          throw const WebDavSyncException('INVALID_WEBDAV_PASSPHRASE');
        }
      }
      if ((!anonymous && password.isNotEmpty) || passphraseToSave.isNotEmpty) {
        final passwordToSave = anonymous
            ? ''
            : password.isNotEmpty
            ? password
            : existingCredentials?.password ?? '';
        if (!anonymous && passwordToSave.isEmpty) {
          throw const WebDavSyncException('USERNAME_AND_PASSWORD_REQUIRED');
        }
        try {
          _phase = 'credential_write';
          await _withCredentialStore(
            () => _credentialStore.write(
              WebDavCredentials(
                username: user,
                password: passwordToSave,
                encryptionPassphrase: passphraseToSave.isEmpty
                    ? existingCredentials?.encryptionPassphrase ?? ''
                    : passphraseToSave,
              ),
              scope: scope,
            ),
          );
        } on WebDavSyncException catch (error) {
          if (error.code == 'CREDENTIAL_STORE_TIMEOUT' &&
              _credentialsScope == scope) {
            _credentials = null;
            _credentialsScope = null;
          }
          rethrow;
        } catch (error) {
          _recordError(error, code: 'CREDENTIAL_STORE_UNAVAILABLE');
          _credentialStoreError = _lastError;
          return false;
        }
      }
      if (_disposed || generation != _generation) return false;
      _phase = 'save';
      if (!_persist(next)) {
        throw WebDavSyncException(
          _httpRevoked
              ? 'HTTP_REVOCATION_WRITE_FAILED'
              : 'SETTINGS_WRITE_FAILED',
        );
      }
      cancel();
      _configuration = next;
      _httpRevoked = false;
      _credentials =
          (!anonymous && password.isNotEmpty) || passphraseToSave.isNotEmpty
          ? WebDavCredentials(
              username: user,
              password: password.isNotEmpty
                  ? password
                  : existingCredentials?.password ?? '',
              encryptionPassphrase: passphraseToSave.isNotEmpty
                  ? passphraseToSave
                  : existingCredentials?.encryptionPassphrase ?? '',
            )
          : (!anonymous && same && _credentialsScope == scope
                ? _credentials
                : null);
      _credentialsScope = _credentials == null ? null : scope;
      _credentialStoreError = null;
      _configurationRevision++;
      _loaded = true;
      _lastNotice = !next.protocolAllowed
          ? 'WebDAV 配置已保存。不安全 HTTP 授权已关闭，已停止同步；请改用 HTTPS 或明确重新勾选允许。'
          : next.selection.any
          ? 'WebDAV 配置已保存。手动与自动同步使用相同的已选范围。'
          : 'WebDAV 配置已保存。未选择同步范围，已停止同步；云端数据保留。';
      _restartTimer();
      return true;
    } catch (error) {
      _recordError(error);
      if (error is WebDavSyncException &&
          error.code.startsWith('CREDENTIAL_STORE')) {
        _credentialStoreError = _lastError;
      }
      return false;
    } finally {
      _saving = false;
      _busy = false;
      _notify();
    }
  }

  Future<bool> clearCredentials() async {
    if (_disposed || _busy || !canClearCredentials) return false;
    _busy = true;
    _saving = true;
    _lastError = null;
    _lastNotice = null;
    cancel();
    final generation = _generation;
    _phase = 'credential_clear';
    final scope = currentScope;
    final marker = _clearMarker(scope);
    _credentials = null;
    _credentialsScope = null;
    _configuration = _configuration.awaitingClear();
    _configurationRevision++;
    _notify();
    var intentSaved = _persist(_configuration);
    if (!intentSaved) {
      try {
        marker.parent.createSync(recursive: true);
        marker.writeAsStringSync('true', flush: true);
        intentSaved = true;
      } catch (_) {}
    }
    try {
      await _withCredentialStore(() => _credentialStore.clear(scope: scope));
      if (_disposed || generation != _generation) return false;
      final cleared = WebDavSyncConfiguration(
        endpointUrl: _configuration.endpointUrl,
        username: _configuration.username,
        selection: _configuration.selection,
      );
      if (!_persist(cleared)) {
        throw const WebDavSyncException('SETTINGS_WRITE_FAILED');
      }
      if (marker.existsSync()) marker.deleteSync();
      _configuration = cleared;
      _configurationRevision++;
      _credentialStoreError = null;
      _lastNotice = '凭据已清除，自动同步已关闭；重新输入账号和应用密码后才能同步。';
      return true;
    } catch (error) {
      if (_disposed || generation != _generation) return false;
      _recordError(
        error,
        code: intentSaved
            ? 'CREDENTIAL_CLEAR_PENDING'
            : 'CREDENTIAL_CLEAR_NOT_PERSISTED',
      );
      return false;
    } finally {
      _saving = false;
      _busy = false;
      _notify();
    }
  }

  Future<bool> setAutoEnabled(bool enabled) async {
    if (_disposed || _saving) return false;
    if (!enabled) cancel();
    if (enabled && !canSync) {
      _recordError(
        WebDavSyncException(
          configurationEditing
              ? 'CONFIGURATION_EDIT_PENDING'
              : !hasSelectedData
              ? 'NO_SELECTION'
              : !_protocolAllowed
              ? 'HTTPS_WEBDAV_URL_REQUIRED'
              : 'CREDENTIALS_REQUIRED',
        ),
        phase: 'validate',
      );
      _notify();
      return false;
    }
    final next = _configuration.withAuto(enabled);
    if (!_persist(next)) {
      _recordError(
        const WebDavSyncException('SETTINGS_WRITE_FAILED'),
        phase: 'auto',
      );
      _notify();
      return false;
    }
    _configuration = next;
    _lastError = null;
    _restartTimer();
    _notify();
    if (enabled) unawaited(_autoSync());
    return true;
  }

  void setForeground(bool foreground) {
    if (_disposed) return;
    final changed = foreground != _foreground;
    _foreground = foreground;
    // A system keyring prompt can take focus while saving local settings.
    if (!foreground && !_saving) cancel();
    _restartTimer();
    if (foreground && changed) unawaited(_autoSync());
  }

  void _restartTimer() {
    _stopTimer?.call();
    _stopTimer = null;
    if (!_disposed &&
        _loaded &&
        _foreground &&
        _configuration.autoEnabled &&
        canSync) {
      _stopTimer = _scheduler(autoInterval, () => unawaited(_autoSync()));
    }
  }

  Future<void> _autoSync() async {
    if (_disposed ||
        !_foreground ||
        !_configuration.autoEnabled ||
        !canSync ||
        _busy) {
      return;
    }
    final previous = _lastAttemptAt;
    if (previous != null &&
        _clock().difference(previous) < foregroundThrottle) {
      return;
    }
    await syncNow(automatic: true);
  }

  Future<void> syncNow({bool automatic = false}) async {
    if (_disposed || _busy) return;
    if (!_loaded) await load();
    if (_disposed || _busy) return;
    if (!canSync) {
      _recordError(
        WebDavSyncException(
          configurationEditing
              ? 'CONFIGURATION_EDIT_PENDING'
              : !hasSelectedData
              ? 'NO_SELECTION'
              : !_protocolAllowed
              ? 'HTTPS_WEBDAV_URL_REQUIRED'
              : 'CREDENTIALS_REQUIRED',
        ),
        phase: 'validate',
      );
      _notify();
      return;
    }
    _busy = true;
    _phase = 'validate';
    final generation = _generation;
    final database = _database();
    final selection = _configuration.selection;
    bool cancelled() =>
        _disposed ||
        generation != _generation ||
        !identical(database, _database()) ||
        (automatic && (!_foreground || !_configuration.autoEnabled));
    _lastAttemptAt = _clock();
    _lastError = null;
    _lastNotice = null;
    _notify();
    HttpWebDavTransport? transport;
    try {
      if (database == null) {
        throw const WebDavSyncException('DATABASE_UNAVAILABLE');
      }
      final scope = currentScope;
      WebDavCredentials? credentials;
      final needsSecureCredentials =
          !_configuration.anonymous || _configuration.protocolMode.isEncrypted;
      if (needsSecureCredentials) {
        _phase = 'credential_read';
        try {
          credentials = _credentialsScope == scope
              ? _credentials
              : await _withCredentialStore(
                  () => _credentialStore.read(
                    scope: scope,
                    interactive: !automatic,
                  ),
                );
        } catch (error) {
          if (error is WebDavSyncException) {
            rethrow;
          }
          _recordError(error, code: 'CREDENTIAL_STORE_UNAVAILABLE');
          _credentialStoreError = _lastError;
          return;
        }
        if (credentials == null ||
            credentials.username != _configuration.username ||
            (_configuration.protocolMode.isEncrypted &&
                credentials.encryptionPassphrase.isEmpty)) {
          throw const WebDavSyncException('CREDENTIALS_REQUIRED');
        }
      }
      if (cancelled()) return;
      _credentials = credentials;
      _credentialsScope = scope;
      _phase = 'transport';
      if (_configuration.protocolMode.isV3) {
        transport = HttpWebDavTransport(
          endpointUrl: _configuration.endpointUrl,
          username: _configuration.anonymous ? '' : credentials?.username ?? '',
          password: _configuration.anonymous ? '' : credentials?.password ?? '',
          allowInsecureHttp: _configuration.allowInsecureHttp,
          v3Encrypted: _configuration.protocolMode.isEncrypted,
        );
      } else {
        transport =
            _transportFactory?.call(
              _configuration.endpointUrl,
              credentials?.username ?? '',
              credentials?.password ?? '',
            ) ??
            HttpWebDavTransport(
              endpointUrl: _configuration.endpointUrl,
              username: credentials?.username ?? '',
              password: credentials?.password ?? '',
              allowInsecureHttp: _configuration.allowInsecureHttp,
            );
      }
      _transport = transport;
      final (
        result,
        skippedHistory,
        skippedFavorites,
        skippedSubscriptions,
        skippedRemote,
      ) = await SyncCoordinator.serialize(() async {
        final store = StorageWebDavSyncStore(
          database,
          selection: selection,
          isCancelled: cancelled,
          preferencesStore: _preferencesStore?.call(),
        );
        if (_configuration.protocolMode.isV3) {
          final v3 = await WebDavV3SyncCoordinator.sync(
            store: store,
            journalFile: currentJournalFile,
            remote: transport! as WebDavV3Remote,
            encrypted: _configuration.protocolMode.isEncrypted,
            passphrase: credentials?.encryptionPassphrase,
            selection: selection,
            isCancelled: cancelled,
            onPhase: (phase) => _phase = phase,
          );
          return (
            v3.applied,
            v3.skippedHistory,
            v3.skippedFavorites,
            v3.skippedSubscriptions,
            v3.skippedRemote,
          );
        }
        final v2 = await WebDavSyncCoordinator.sync(
          store: store,
          selection: selection,
          journalStore: FileWebDavSyncJournalStore(currentJournalFile),
          remote: transport!,
          nowMs: _clock().millisecondsSinceEpoch,
          isCancelled: cancelled,
          onPhase: (phase) => _phase = phase,
        );
        return (v2, 0, 0, 0, 0);
      });
      if (cancelled()) return;
      _lastSyncedAt = _clock();
      final counts = <String>[
        if (selection.history) '观看进度 ${result.after.history.length} 条',
        if (selection.favorites) '收藏 ${result.after.favorites.length} 条',
        if (selection.subscriptions)
          '订阅 ${result.after.subscriptions.length} 条',
        if (selection.preferences)
          result.after.preferences == null
              ? '安全偏好暂无数据'
              : (result.settledKeys.contains('p')
                    ? '安全偏好已同步'
                    : '安全偏好保留本地修改（待下轮同步）'),
      ];
      if (_configuration.protocolMode.isV3) {
        final skipped = [
          if (skippedHistory > 0) '跳过历史 $skippedHistory 条',
          if (skippedFavorites > 0) '跳过收藏 $skippedFavorites 条',
          if (skippedSubscriptions > 0) '跳过订阅 $skippedSubscriptions 条',
          if (skippedRemote > 0) '保留不可映射远端记录 $skippedRemote 条',
          if (selection.subscriptions && result.after.skippedSubscriptions > 0)
            '本机另有 ${result.after.skippedSubscriptions} 条不支持安全同步的订阅未上传',
        ];
        _lastSummary =
            '同步完成：${counts.join('，')}${skipped.isEmpty ? '' : '；${skipped.join('，')}'}';
      } else {
        final skippedNotice =
            selection.subscriptions && result.after.skippedSubscriptions > 0
            ? '；${result.after.skippedSubscriptions} 条不支持安全同步已跳过，请在本机添加。'
            : '';
        _lastSummary = '同步完成：${counts.join('，')}$skippedNotice';
      }
      _lastNotice = _lastSummary;
      _credentialStoreError = null;
      _onSynced?.call();
    } catch (error) {
      if (!cancelled() &&
          !(error is WebDavSyncException && error.code == 'SYNC_CANCELLED')) {
        _recordError(error);
        if (error is WebDavSyncException &&
            error.code.startsWith('CREDENTIAL')) {
          _credentialStoreError = _lastError;
        }
      }
    } finally {
      transport?.close();
      if (identical(_transport, transport)) _transport = null;
      _busy = false;
      _notify();
    }
  }

  void cancel() {
    _generation++;
    _transport?.cancel();
    _stopTimer?.call();
    _stopTimer = null;
  }

  void prepareForDatabaseChange() {
    cancel();
    _credentials = null;
    _credentialsScope = null;
    _lastAttemptAt = null;
    _journalEpoch = DateTime.now().microsecondsSinceEpoch.toString();
    final epochFile = File('${journalFile.path}.epoch');
    epochFile.parent.createSync(recursive: true);
    epochFile.writeAsStringSync(_journalEpoch, flush: true);
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    _credentials = null;
    super.dispose();
  }

  void _recordError(Object error, {String? phase, String? code}) {
    _lastError = safeError(error, phase: phase ?? _phase, code: code);
    try {
      log?.warning(_lastError!, scope: 'webdav');
    } catch (_) {}
  }

  static String safeError(
    Object error, {
    String phase = 'unknown',
    String? code,
  }) {
    final transport = error is WebDavTransportException ? error : null;
    final errno =
        transport?.osErrorCode ??
        (error is SocketException
            ? error.osError?.errorCode
            : error is FileSystemException
            ? error.osError?.errorCode
            : null);
    var category =
        code ??
        (error is WebDavSyncException
            ? error.code
            : error is TlsException
            ? 'TLS_HANDSHAKE_FAILED'
            : error is SocketException
            ? 'CONNECTION_FAILED'
            : 'UNEXPECTED_ERROR');
    final message = _errorMessage(category);
    if (message == null) category = 'UNEXPECTED_ERROR';
    final details = <String>[
      'code=$category',
      'phase=${_safePhase(phase)}',
      if (transport != null &&
          const ['GET', 'PUT', 'MOVE', 'DELETE'].contains(transport.method))
        'method=${transport.method}',
      if (transport != null &&
          const [
            'connect',
            'request',
            'response',
            'decode',
            'verify',
          ].contains(transport.stage))
        'stage=${transport.stage}',
      if (transport?.statusCode != null) 'status=${transport!.statusCode}',
      if (transport?.statusCode == null &&
          RegExp(r'^HTTP_[1-5][0-9]{2}$').hasMatch(category))
        'status=${category.substring(5)}',
      if (errno != null) 'errno=$errno',
      'type=${error.runtimeType}',
    ];
    return '${message ?? 'WebDAV 出现未知错误，请复制诊断信息以便定位；不会假定为网络故障。'}\n${details.join(' · ')}';
  }

  static String _safePhase(String phase) =>
      const [
        'idle',
        'load',
        'save',
        'auto',
        'validate',
        'credential_read',
        'credential_write',
        'credential_clear',
        'transport',
        'snapshot',
        'journal_read',
        'journal_write',
        'fetch',
        'merge',
        'upload',
        'apply',
        'settle',
        'database_change',
      ].contains(phase)
      ? phase
      : 'unknown';

  static String? _errorMessage(String code) {
    if (RegExp(r'^HTTP_[1-5][0-9]{2}$').hasMatch(code)) {
      return switch (code) {
        'HTTP_401' => '身份验证失败，请检查账号与应用密码。',
        'HTTP_403' => '服务器拒绝授权，请检查账号的目录读写权限。',
        'HTTP_404' => '服务器找不到请求路径，请检查 WebDAV 目录及文件地址。',
        'HTTP_405' => '服务器不允许此请求方法，请检查 WebDAV 支持及目录写入权限。',
        'HTTP_301' ||
        'HTTP_302' ||
        'HTTP_303' ||
        'HTTP_307' ||
        'HTTP_308' => '服务器返回重定向。为保护凭据已停止，请填写最终地址；不会自动降级或跳转。',
        _ => '服务器请求失败，请根据 HTTP 状态检查 WebDAV 服务。',
      };
    }
    return switch (code) {
      'INVALID_WEBDAV_URL' ||
      'URL_CREDENTIALS_NOT_ALLOWED' ||
      'URL_QUERY_NOT_ALLOWED' ||
      'URL_FRAGMENT_NOT_ALLOWED' => '请填写有效 WebDAV 地址，不能包含账号密码、查询参数或片段。',
      'HTTPS_WEBDAV_URL_REQUIRED' =>
        '请优先使用 HTTPS；HTTP 必须明确勾选“允许不安全 HTTP”，未授权时不会同步。',
      'NO_SELECTION' => _noSelection,
      'CONFIGURATION_EDIT_PENDING' => '正在应用编辑内容，暂不使用旧配置同步。请补全输入；点击立即同步可重试应用。',
      'USERNAME_AND_PASSWORD_REQUIRED' ||
      'CREDENTIALS_REQUIRED' => '请重新输入账号和应用密码，或明确选择匿名访问。更换地址或账号不会沿用旧密码。',
      'INVALID_WEBDAV_CREDENTIALS' => '账号不能包含冒号，账号与密码不能包含换行或控制字符。',
      'CREDENTIAL_STORE_LOCKED' =>
        '点击立即同步解锁后恢复自动。Linux 每次启动后需手动解锁一次，自动同步不会弹出解锁窗口。',
      'CREDENTIAL_STORE_TIMEOUT' =>
        '等待系统凭据存储超时。请检查系统解锁窗口，解锁后重试；本次操作未完成，不会改存明文。',
      'CREDENTIAL_STORE_BUSY' => '系统凭据存储仍在处理上次请求。请先完成或取消系统解锁，再重试；不会重复写入凭据。',
      'CREDENTIAL_STORE_UNAVAILABLE' ||
      'CREDENTIAL_STORE_INVALID' => '系统凭据存储不可用，请解锁或启用系统密钥环后重试。为保护账号，不会改存明文。',
      'CREDENTIAL_CLEAR_PENDING' => _clearIncomplete,
      'CREDENTIAL_CLEAR_NOT_PERSISTED' =>
        '凭据清除未完成，设置与本地停用标记均无法保存，系统凭据也可能尚未删除。仅本会话已停止同步；请修复权限并重试，重启前不要视为已清除。',
      'SETTINGS_READ_FAILED' => '设置读取失败，已停止同步。请检查设置文件格式与读取权限。',
      'HTTP_REVOCATION_WRITE_FAILED' =>
        'HTTP 授权关闭未能保存；本会话已停止同步。请修复设置目录权限并重试，重启前不要视为已关闭。',
      'SETTINGS_WRITE_FAILED' => '设置保存失败，请检查设置目录权限后重试。',
      'DATABASE_UNAVAILABLE' => '本地数据库不可用，无法同步。请检查数据目录权限。',
      'JOURNAL_INVALID' => '本地同步记录损坏，已停止同步；请保留数据并联系支持，不会将它当空记录上传。',
      'JOURNAL_READ_FAILED' ||
      'JOURNAL_WRITE_FAILED' => '本地同步记录读写失败，请检查数据目录权限后重试。',
      'DNS_LOOKUP_FAILED' => 'DNS 域名解析失败，请检查服务器域名与 DNS 设置。',
      'CONNECTION_REFUSED' => '服务器拒绝连接，请确认服务已启动且端口正确。',
      'NETWORK_UNREACHABLE' => '网络不可达，请检查网络连接与路由。',
      'TLS_PROTOCOL_MISMATCH' =>
        'TLS 协议不匹配，服务器可能仅支持明文 HTTP。请确认服务协议；使用 HTTP 必须明确勾选允许，不会自动降级。',
      'TLS_CERTIFICATE_FAILED' => 'TLS 证书校验失败，请检查证书有效期、信任链与域名；不会关闭证书验证。',
      'TLS_HANDSHAKE_FAILED' =>
        'TLS 握手失败：服务器可能只支持 HTTP，或证书/协议不匹配。请确认协议；HTTP 需显式勾选允许，不会自动降级。',
      'CONNECTION_FAILED' => '连接服务器失败，请检查地址、端口与网络。',
      'NETWORK_IO_FAILED' => '网络传输中断，请检查连接后重试。',
      'SERVER_NO_STRONG_ETAG' => '服务器未提供可用的强 ETag，无法安全同步；请使用支持条件请求的 WebDAV 服务。',
      'WEBDAV_TIMEOUT' => 'WebDAV 请求超时，请稍后重试；自动同步不会立即循环重试。',
      'SYNC_CANCELLED' => 'WebDAV 同步已取消。',
      'REMOTE_CHANGED_RETRY' => '其他设备正在更新同步文件，请稍后重试。',
      'WEBDAV_DOC_TOO_LARGE' => '同步文件超过大小限制，已停止处理。',
      'WEBDAV_INVALID_RESPONSE' => '同步文件无效或格式不兼容，仅支持 WebHTV-PC 专用文件；不会覆盖该文件。',
      'WEBDAV_TEMP_VERIFICATION_FAILED' => '远端临时文件校验失败，已终止更新以保护现有同步文件。',
      'CROSS_ORIGIN_REQUEST_REJECTED' ||
      'INVALID_TEST_ENDPOINT_OVERRIDE' => '请求目标不符合安全策略，已停止同步。',
      _ => null,
    };
  }
}
