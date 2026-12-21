import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/webdav_sync.dart';
import '../state/webdav_sync_state.dart';
import '../services/webdav_transport.dart';
import 'common.dart';
import 'settings_layout.dart';
import 'tokens.dart';

class WebDavSettingsPage extends StatelessWidget {
  const WebDavSettingsPage(this.state, {super.key, this.wallpaperUrl});
  final WebDavSyncState state;
  final String? wallpaperUrl;
  @override
  Widget build(BuildContext context) => SettingsRouteScaffold(
    title: const Text('WebDAV 同步'),
    wallpaperUrl: wallpaperUrl,
    body: ListView(
      padding: formPagePadding(context),
      children: [WebDavSyncSection(state: state)],
    ),
  );
}

class WebDavSyncSection extends StatefulWidget {
  const WebDavSyncSection({super.key, required this.state});
  final WebDavSyncState state;
  static const autoSaveDelay = Duration(milliseconds: 600);
  @override
  State<WebDavSyncSection> createState() => _WebDavSyncSectionState();
}

class _WebDavSyncSectionState extends State<WebDavSyncSection> {
  final _endpoint = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _encryptionPassphrase = TextEditingController();
  bool _anonymous = false;
  bool _allowInsecureHttp = false;
  bool _identityEdited = false;
  WebDavSyncSelection _selection = const WebDavSyncSelection();
  WebDavProtocolMode _protocolMode = WebDavProtocolMode.v2Plain;
  final _endpointFocus = FocusNode();
  final _usernameFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _passphraseFocus = FocusNode();
  late _DraftWriter _writer;
  bool _syncing = false;
  bool _clearing = false;
  int _revision = -1;
  WebDavSyncState get state => widget.state;
  bool get _locked =>
      (state.busy && !state.saving) || _clearing || state.pendingClear;

  @override
  void initState() {
    super.initState();
    _attach();
    _endpointFocus.addListener(_endpointFocusChanged);
    _usernameFocus.addListener(_usernameFocusChanged);
    _passwordFocus.addListener(_passwordFocusChanged);
    _passphraseFocus.addListener(_passphraseFocusChanged);
  }

  void _attach() {
    _writer = _DraftWriter.attach(state, _changed);
    _readConfiguration();
    state.addListener(_changed);
    if (!state.loaded) unawaited(state.load());
  }

  void _readConfiguration() {
    _revision = state.configurationRevision;
    _endpoint.text = state.configuration.endpointUrl;
    _username.text = state.configuration.username;
    _anonymous = state.configuration.anonymous;
    _allowInsecureHttp = state.configuration.allowInsecureHttp;
    _identityEdited = false;
    _selection = state.configuration.selection;
    _protocolMode = state.configuration.protocolMode;
    _password.clear();
    _encryptionPassphrase.clear();
    final draft = _writer.pending;
    if (draft != null) {
      _endpoint.text = draft.endpoint;
      _username.text = draft.username;
      _password.text = draft.password;
      _anonymous = draft.anonymous;
      _allowInsecureHttp = draft.allowHttp;
      _selection = draft.selection;
      _protocolMode = draft.protocolMode;
      _encryptionPassphrase.text = draft.encryptionPassphrase;
      _identityEdited = true;
    }
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (!_writer.dirty &&
          !_writer.writing &&
          _revision != state.configurationRevision) {
        if (_writer.appliedRevision == state.configurationRevision) {
          _revision = state.configurationRevision;
          _identityEdited = false;
          _clearAppliedPassword();
        } else {
          _readConfiguration();
        }
      }
    });
  }

  void _clearAppliedPassword({bool explicit = false}) {
    if ((explicit || !_passwordFocus.hasFocus) &&
        _writer.applied?.password == _password.text) {
      _password.clear();
    }
  }

  void _flushOnBlur(FocusNode focus) {
    if (!focus.hasFocus) {
      if (_writer.dirty) unawaited(_writer.flush());
      _clearAppliedPassword();
    }
  }

  void _endpointFocusChanged() => _flushOnBlur(_endpointFocus);
  void _usernameFocusChanged() => _flushOnBlur(_usernameFocus);
  void _passwordFocusChanged() => _flushOnBlur(_passwordFocus);
  void _passphraseFocusChanged() => _flushOnBlur(_passphraseFocus);

  @override
  void didUpdateWidget(covariant WebDavSyncSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.state, state)) return;
    oldWidget.state.removeListener(_changed);
    _writer.detach();
    _syncing = false;
    _clearing = false;
    _attach();
  }

  @override
  void dispose() {
    state.removeListener(_changed);
    _writer.detach();
    _endpointFocus.removeListener(_endpointFocusChanged);
    _usernameFocus.removeListener(_usernameFocusChanged);
    _passwordFocus.removeListener(_passwordFocusChanged);
    for (final focus in [
      _endpointFocus,
      _usernameFocus,
      _passwordFocus,
      _passphraseFocus,
    ]) {
      focus.dispose();
    }
    _endpoint.dispose();
    _username.dispose();
    _password.dispose();
    _encryptionPassphrase.dispose();
    super.dispose();
  }

  void _edited(String _, {bool immediate = false}) {
    _writer.edit(
      _ConfigurationDraft(
        endpoint: _endpoint.text,
        username: _username.text,
        password: _password.text,
        anonymous: _anonymous,
        allowHttp: _allowInsecureHttp,
        selection: _selection,
        protocolMode: _protocolMode,
        encryptionPassphrase: _encryptionPassphrase.text,
      ),
      immediate: immediate,
    );
  }

  void _editedIdentity(String value) {
    _identityEdited = true;
    _allowInsecureHttp = false;
    _password.clear();
    _edited(value);
  }

  Future<void> _sync() async {
    if (_syncing) return;
    final writer = _writer;
    setState(() => _syncing = true);
    try {
      if (await writer.flush(retry: true) &&
          mounted &&
          identical(writer, _writer)) {
        _clearAppliedPassword(explicit: true);
        await writer.state.syncNow();
      }
    } finally {
      if (mounted && identical(writer, _writer)) {
        setState(() => _syncing = false);
      }
    }
  }

  Future<void> _auto(bool enabled) async {
    final writer = _writer;
    if (!enabled) {
      await writer.disableAuto();
    } else if (await writer.flush(retry: true)) {
      if (mounted && identical(writer, _writer)) {
        await writer.state.setAutoEnabled(true);
      }
    }
  }

  Future<void> _clear() async {
    final writer = _writer;
    setState(() => _clearing = true);
    await writer.clear();
    if (mounted && identical(writer, _writer)) {
      setState(() {
        _clearing = false;
        _readConfiguration();
      });
    }
  }

  Widget _scopeOption({
    required String key,
    required String title,
    required String description,
    required bool selected,
    required WebDavSyncSelection Function(bool) update,
    bool disabled = false,
  }) => CheckboxListTile(
    key: ValueKey('webdav-scope-$key'),
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(title),
    subtitle: Text(description),
    value: selected,
    onChanged: _locked || disabled
        ? null
        : (value) => setState(() {
            _selection = update(value ?? false);
            _edited('', immediate: true);
          }),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SettingsSection(
      title: 'WebHTV-PC 多设备同步',
      description: _protocolMode.isV3
          ? 'PC 不上传本机播放地址和登录凭据。更新进度时保留 Android 原有的播放地址和其他字段。'
          : '选择这台 PC 的同步范围，手动与自动共用。密码、登录态不参与同步；不上传播放地址，单集ID不可逆摘要。PC v2 使用独立于 Android 的数据集。',
      children: [
        DropdownButtonFormField<WebDavProtocolMode>(
          key: const ValueKey('webdav-protocol-mode'),
          initialValue: _protocolMode,
          decoration: const InputDecoration(labelText: '同步协议与云端数据集'),
          items: [
            for (final mode in WebDavProtocolMode.values)
              DropdownMenuItem(value: mode, child: Text(mode.label)),
          ],
          onChanged: _locked
              ? null
              : (mode) {
                  if (mode == null) return;
                  setState(() {
                    if (mode.isV3 &&
                        !_protocolMode.isV3 &&
                        _endpoint.text.endsWith(
                          '/${HttpWebDavTransport.defaultFileName}',
                        )) {
                      _endpoint.text = _endpoint.text.substring(
                        0,
                        _endpoint.text.length -
                            HttpWebDavTransport.defaultFileName.length,
                      );
                    }
                    _protocolMode = mode;
                    if (mode.isV3) {
                      _selection = _selection.copyWith(preferences: false);
                    }
                    _edited('', immediate: true);
                  });
                },
        ),
        if (_protocolMode.isV3) ...[
          const SizedBox(height: AppSpace.sm),
          DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.sm),
              child: Text(
                'v3 不会迁移或删除 PC v2 数据。各设备请选择相同协议和目录。明文模式下，服务端可读取同步内容。',
                key: const ValueKey('webdav-v3-dataset-warning'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onTertiaryContainer,
                ),
              ),
            ),
          ),
        ],
        if (_protocolMode.isEncrypted) ...[
          const SizedBox(height: AppSpace.md),
          TextField(
            key: const ValueKey('webdav-encryption-passphrase'),
            controller: _encryptionPassphrase,
            focusNode: _passphraseFocus,
            enabled: !_locked,
            onSubmitted: (_) => unawaited(_writer.flush()),
            onChanged: _edited,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'v3 加密口令',
              hintText: state.encryptionPassphraseConfigured
                  ? '已保存 v3 加密口令；留空保留'
                  : state.encryptionPassphraseStatusKnown
                  ? '首次使用请输入 v3 加密口令（PC 应用密码不代替此口令）'
                  : '留空可保留已保存口令；首次使用需输入 v3 加密口令',
              helperText: '各设备必须使用相同口令；丢失后无法恢复云端内容。口令仅存于系统安全存储。',
              helperMaxLines: 3,
            ),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        TextField(
          key: const ValueKey('webdav-endpoint'),
          controller: _endpoint,
          focusNode: _endpointFocus,
          onSubmitted: (_) => unawaited(_writer.flush()),
          enabled: !_locked,
          onChanged: _editedIdentity,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: _protocolMode.isV3
                ? 'WebDAV 目录（推荐 HTTPS）'
                : 'WebDAV 文件地址或目录（推荐 HTTPS）',
            hintText: 'https://cloud.example/dav/',
            helperText: _protocolMode.isV3
                ? 'PC 与 Android 选择相同 v3 模式和地址；明文 v3 与加密 v3 使用独立数据集。'
                : '两台 PC 填写同一地址；目录以 / 结尾，自动使用 webhtv-pc-sync-v1.json。',
            helperMaxLines: 3,
          ),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          key: const ValueKey('webdav-username'),
          controller: _username,
          focusNode: _usernameFocus,
          onSubmitted: (_) => unawaited(_writer.flush()),
          enabled: !_locked && !_anonymous,
          onChanged: _editedIdentity,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '账号'),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          key: const ValueKey('webdav-password'),
          controller: _password,
          focusNode: _passwordFocus,
          onSubmitted: (_) => unawaited(_writer.flush()),
          enabled: !_locked && !_anonymous,
          onChanged: _edited,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: '应用密码',
            hintText: state.credentialsConfigured && !_identityEdited
                ? '已安全保存；同一地址与账号可留空保留'
                : '输入 WebDAV 应用密码',
            helperText: '密码仅进入系统安全存储，不回显；更换地址或账号必须重新输入。',
            helperMaxLines: 3,
          ),
        ),
        CheckboxListTile(
          key: const ValueKey('webdav-anonymous'),
          contentPadding: EdgeInsets.zero,
          title: const Text('明确使用匿名访问（不发送账号密码）'),
          value: _anonymous,
          onChanged: _locked
              ? null
              : (value) => setState(() {
                  _anonymous = value ?? false;
                  _password.clear();
                  _allowInsecureHttp = false;
                  _identityEdited = true;
                  _edited('', immediate: true);
                }),
        ),
        CheckboxListTile(
          key: const ValueKey('webdav-allow-http'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('允许不安全 HTTP（仅当前保存地址与账号）'),
          subtitle: const Text(
            '默认关闭，优先使用 HTTPS。HTTP 会明文传输账号、密码与同步内容；不自动降级或跳转。',
          ),
          value: _allowInsecureHttp,
          onChanged: _locked
              ? null
              : (value) => setState(() {
                  _allowInsecureHttp = value ?? false;
                  _edited('', immediate: true);
                }),
        ),
        const SizedBox(height: AppSpace.md),
        Text('同步范围', style: theme.textTheme.titleSmall),
        const SizedBox(height: AppSpace.xs),
        Text(
          '修改自动生效，不会自动开启同步。未选项保留云端数据，也不应用远端修改。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        _scopeOption(
          key: 'history',
          title: '观看进度',
          description: _protocolMode.isV3
              ? '更新已匹配的剧集进度；仅明确清空来源时同步整源删除'
              : '观看历史与进度，含删除记录',
          selected: _selection.history,
          update: (value) => _selection.copyWith(history: value),
        ),
        _scopeOption(
          key: 'favorites',
          title: '收藏',
          description: _protocolMode.isV3
              ? '仅同步来源明确的点播收藏，不同步收藏删除'
              : '收藏列表，含删除记录',
          selected: _selection.favorites,
          update: (value) => _selection.copyWith(favorites: value),
        ),
        _scopeOption(
          key: 'subscriptions',
          title: '订阅地址',
          description: '仅地址和名称，不传源缓存',
          selected: _selection.subscriptions,
          update: (value) => _selection.copyWith(subscriptions: value),
        ),
        _scopeOption(
          key: 'preferences',
          title: _protocolMode.isV3 ? '安全偏好（仅 PC v2）' : '安全偏好',
          description: _protocolMode.isV3
              ? 'Android v3 不同步偏好设置'
              : '仅弹幕显示、字号、透明度',
          selected: _selection.preferences,
          update: (value) => _selection.copyWith(preferences: value),
          disabled: _locked || _protocolMode.isV3,
        ),
        if (!_selection.any)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Text(
              '至少选择一项才能同步。全不选会自动停止同步，云端数据保留。',
              key: const ValueKey('webdav-no-selection'),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: AppSpace.md),
        if (state.busy)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Semantics(
              liveRegion: true,
              child: Text(
                state.saving ? '正在访问系统凭据存储，请留意系统解锁窗口…' : '正在处理 WebDAV 同步…',
                key: const ValueKey('webdav-busy'),
              ),
            ),
          ),
        if (_writer.error != null || state.lastError != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _writer.error ?? state.lastError!,
                key: const ValueKey('webdav-error'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ),
        if (!_writer.dirty && state.lastNotice != null)
          SettingsGlassCard(
            child: ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(
                state.lastNotice!,
                key: const ValueKey('webdav-notice'),
              ),
            ),
          ),
        SettingsActions(
          children: [
            FilledButton.icon(
              key: const ValueKey('webdav-sync-now'),
              onPressed: _locked || _syncing || !_selection.any ? null : _sync,
              icon: const Icon(Icons.sync),
              label: Text(_syncing ? '同步中…' : '立即同步'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('webdav-clear'),
              onPressed:
                  _clearing ||
                      (state.busy && !state.saving) ||
                      (!state.canClearCredentials &&
                          !_writer.dirty &&
                          !_writer.writing)
                  ? null
                  : _clear,
              icon: const Icon(Icons.key_off_outlined),
              label: Text(state.pendingClear ? '重试清除凭据' : '清除凭据'),
            ),
          ],
        ),
        if (_writer.dirty)
          const Padding(
            padding: EdgeInsets.only(top: AppSpace.sm),
            child: Text('正在应用编辑内容；输入完整后自动生效。立即同步会先应用最新修改。'),
          ),
        const SizedBox(height: AppSpace.lg),
        SwitchListTile(
          key: const ValueKey('webdav-auto'),
          contentPadding: EdgeInsets.zero,
          title: const Text('前台自动同步'),
          subtitle: const Text(
            '默认关闭。开启后仅在应用前台每 15 分钟同步；启动或回到前台最多补一次，间隔至少 60 秒。失败不立即重试。',
          ),
          value: state.configuration.autoEnabled,
          onChanged:
              _locked ||
                  _syncing ||
                  (!state.configuration.autoEnabled && !_selection.any)
              ? null
              : _auto,
        ),
        if (Platform.isLinux)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpace.sm),
            child: Text('Linux 每次启动后：点击立即同步解锁后恢复自动。系统凭据不会在后台主动解锁。'),
          ),
      ],
    );
  }
}

class _ConfigurationDraft {
  const _ConfigurationDraft({
    required this.endpoint,
    required this.username,
    required this.password,
    required this.anonymous,
    required this.allowHttp,
    required this.selection,
    required this.protocolMode,
    required this.encryptionPassphrase,
  });

  final String endpoint;
  final String username;
  final String password;
  final bool anonymous;
  final bool allowHttp;
  final WebDavSyncSelection selection;
  final WebDavProtocolMode protocolMode;
  final String encryptionPassphrase;

  _ConfigurationDraft withoutPassphrase() => _ConfigurationDraft(
    endpoint: endpoint,
    username: username,
    password: password,
    anonymous: anonymous,
    allowHttp: allowHttp,
    selection: selection,
    protocolMode: protocolMode,
    encryptionPassphrase: '',
  );

  String get normalizedEndpoint => HttpWebDavTransport.credentialEndpoint(
    HttpWebDavTransport.normalizeEndpoint(
      endpoint,
      allowInsecureHttp: true,
      collection: protocolMode.isV3,
    ).toString(),
  );

  bool sameIdentity(_ConfigurationDraft other) =>
      normalizedEndpoint == other.normalizedEndpoint &&
      username.trim() == other.username.trim() &&
      anonymous == other.anonymous;

  void validate(WebDavSyncState state) {
    final url = normalizedEndpoint;
    final configuration = state.configuration;
    final same =
        url == configuration.credentialEndpoint &&
        (anonymous ? '' : username.trim()) == configuration.username &&
        anonymous == configuration.anonymous;
    if (url.startsWith('http:') && !allowHttp && !same) {
      throw const WebDavSyncException('HTTPS_WEBDAV_URL_REQUIRED');
    }
    if (!anonymous &&
        (username.trim().isEmpty ||
            (password.isEmpty && !(same && state.credentialsConfigured)))) {
      throw const WebDavSyncException('USERNAME_AND_PASSWORD_REQUIRED');
    }
    if (username.contains(':') ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(username + password)) {
      throw const WebDavSyncException('INVALID_WEBDAV_CREDENTIALS');
    }
    if (protocolMode.isEncrypted &&
        encryptionPassphrase.isNotEmpty &&
        (encryptionPassphrase.trim().isEmpty ||
            encryptionPassphrase.length > 1024)) {
      throw const WebDavSyncException('INVALID_WEBDAV_PASSPHRASE');
    }
  }
}

// The queue outlives the widget only to finish its final draft on navigation.
class _DraftWriter {
  _DraftWriter._(this.state, this.onChanged);
  static _DraftWriter attach(WebDavSyncState state, VoidCallback onChanged) {
    final previous = _owners[state];
    if (previous != null &&
        previous.onChanged == null &&
        (previous.dirty ||
            previous.writing ||
            previous._clearing ||
            previous._disableAuto)) {
      previous.onChanged = onChanged;
      return previous;
    }
    final writer = _DraftWriter._(state, onChanged);
    _owners[state] = writer;
    return writer;
  }

  static final _owners = Expando<_DraftWriter>();
  final WebDavSyncState state;
  VoidCallback? onChanged;
  _ConfigurationDraft? _pending;
  _ConfigurationDraft? applied;
  int? appliedRevision;
  _ConfigurationDraft? _failed;
  Future<bool>? _flight;
  Timer? _timer;
  bool _clearing = false;
  bool _disableAuto = false;
  String? error;
  _ConfigurationDraft? get pending => _pending;
  bool get dirty => _pending != null;
  bool get writing => _flight != null;

  void edit(_ConfigurationDraft draft, {required bool immediate}) {
    _pending = draft;
    error = null;
    state.setConfigurationEditing(true);
    _timer?.cancel();
    if (immediate) {
      unawaited(flush());
    } else {
      _timer = Timer(WebDavSyncSection.autoSaveDelay, () => unawaited(flush()));
    }
    onChanged?.call();
  }

  Future<bool> flush({bool retry = false}) async {
    _timer?.cancel();
    if (_clearing) return false;
    if (retry && _flight == null) _failed = null;
    if (_flight != null) return _flight!;
    if (_pending == null) return !state.configurationEditing;
    final flight = Future<bool>.microtask(_drain);
    _flight = flight;
    try {
      return await flight;
    } finally {
      _flight = null;
      onChanged?.call();
    }
  }

  Future<bool> _drain() async {
    while (_pending != null && !_clearing) {
      final draft = _pending!;
      if (identical(draft, _failed)) return false;
      try {
        draft.validate(state);
      } catch (failure) {
        state.reportConfigurationError(failure);
        error = state.lastError;
        _failed = draft;
        return false;
      }
      final previous = applied;
      final retainedPassword =
          previous != null &&
          draft.sameIdentity(previous) &&
          draft.password == previous.password;
      final saved = await state.saveConfiguration(
        endpointUrl: draft.endpoint,
        username: draft.username,
        password: retainedPassword ? '' : draft.password,
        anonymous: draft.anonymous,
        allowInsecureHttp: draft.allowHttp,
        selection: draft.selection,
        protocolMode: draft.protocolMode,
        encryptionPassphrase: draft.encryptionPassphrase,
      );
      if (_clearing) return false;
      if (!saved) {
        _failed = draft;
        if (identical(_pending, draft)) return false;
        continue;
      }
      applied = draft.withoutPassphrase();
      appliedRevision = state.configurationRevision;
      if (identical(_pending, draft)) {
        _pending = null;
        error = null;
        if (!_disableAuto && identical(_owners[state], this)) {
          state.setConfigurationEditing(false);
        }
      }
    }
    return !_clearing && !state.configurationEditing;
  }

  Future<void> disableAuto() async {
    _disableAuto = true;
    state.setConfigurationEditing(true);
    await flush();
    final draftError = dirty ? error ?? state.lastError : null;
    if (await state.setAutoEnabled(false)) {
      error = draftError;
      _disableAuto = false;
      if (!dirty && !_clearing && identical(_owners[state], this)) {
        state.setConfigurationEditing(false);
      }
    }
    onChanged?.call();
  }

  Future<void> clear() async {
    _clearing = true;
    _timer?.cancel();
    _pending = null;
    _failed = null;
    error = null;
    state.setConfigurationEditing(true);
    await _flight;
    await state.clearCredentials();
    applied = null;
    appliedRevision = null;
    _clearing = false;
    if (identical(_owners[state], this)) state.setConfigurationEditing(false);
  }

  void detach() {
    onChanged = null;
    _timer?.cancel();
    if (!_clearing && dirty) unawaited(flush());
  }
}
