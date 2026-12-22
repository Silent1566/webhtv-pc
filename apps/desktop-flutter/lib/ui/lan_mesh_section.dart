import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/lan_mesh.dart';
import '../core/lan_mesh_module_policy.dart';
import '../state/app_state.dart';
import '../state/lan_mesh_daemon.dart';
import '../state/lan_mesh_sync.dart';
import 'glass_dialog.dart';
import 'qr_code_view.dart';
import 'settings_layout.dart';
import 'tokens.dart';

/// A one-shot entry point: opening it never connects or persists an invite.
class LanMeshSection extends StatefulWidget {
  const LanMeshSection({
    super.key,
    required this.state,
    required this.synchronize,
    required this.cancel,
    this.mesh,
  });

  final AppState state;
  final Future<MeshResult> Function({
    required String host,
    required int port,
    required Uint8List secret,
    required Set<MeshModule> modules,
    required bool Function() isCurrent,
  })
  synchronize;
  final VoidCallback cancel;
  final LanMeshSync? mesh;

  @override
  State<LanMeshSection> createState() => _LanMeshSectionState();
}

class _LanMeshSectionState extends State<LanMeshSection> {
  _LanMeshRun? _run;
  DialogRoute<void>? _dialogRoute;
  LanMeshDaemon? get _daemon => widget.mesh?.daemon;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_stateChanged);
    _daemon?.addListener(_meshChanged);
  }

  @override
  void didUpdateWidget(covariant LanMeshSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.mesh?.daemon, widget.mesh?.daemon)) {
      oldWidget.mesh?.daemon?.removeListener(_meshChanged);
      _daemon?.addListener(_meshChanged);
    }
    if (!identical(oldWidget.state, widget.state)) {
      oldWidget.state.removeListener(_stateChanged);
      widget.state.addListener(_stateChanged);
      _invalidate();
      _dismissOwnRoute();
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_stateChanged);
    _daemon?.removeListener(_meshChanged);
    _invalidate();
    _dismissOwnRoute();
    super.dispose();
  }

  void _stateChanged() {
    if (!mounted) return;
    if (widget.state.incognito) _invalidate();
    setState(() {});
  }

  void _meshChanged() {
    if (mounted) setState(() {});
  }

  void _invalidate() {
    _run?.invalidate();
    _run = null;
  }

  void _dismissOwnRoute() {
    final route = _dialogRoute;
    _dialogRoute = null;
    if (route == null) return;
    // Revoke synchronously, then remove only this dialog after the tree unlocks.
    // A new route may already be above it; Navigator.pop would remove that page.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = route.navigator;
      if (navigator != null && navigator.mounted && route.isActive) {
        navigator.removeRoute(route);
      }
    });
  }

  Future<void> _open() async {
    if (widget.state.incognito || _dialogRoute != null) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    late final _LanMeshDialogRoute route;
    route = _LanMeshDialogRoute(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: glassBarrierColor(context),
      onCovered: () {
        if (identical(_dialogRoute, route)) {
          _invalidate();
          _dismissOwnRoute();
        }
      },
      builder: (_) => _LanMeshDialog(
        state: widget.state,
        synchronize: widget.synchronize,
        cancel: widget.cancel,
        onRunStarted: (run) {
          if (!mounted || !identical(_dialogRoute, route)) {
            run.invalidate();
          } else {
            _run = run;
          }
        },
      ),
    );
    _dialogRoute = route;
    try {
      await navigator.push(route);
    } finally {
      if (identical(_dialogRoute, route)) {
        _dialogRoute = null;
        _invalidate();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final disabled = widget.state.incognito;
    return SettingsSection(
      title: '安卓网格同步',
      description: '持久共享组默认关闭；发现与同步仅在你启用后运行。',
      children: [
        Text(
          disabled
              ? '隐身模式下禁用：不会读取或同步播放历史、点播收藏。'
              : '仅支持当前已加载、可共享的公开订阅配置，不传配置内容。与原局域网同步独立，无法安全映射的来源和记录会跳过。',
        ),
        const SizedBox(height: AppSpace.sm),
        if (_daemon != null && !disabled) ...[
          LanMeshGroupControls(daemon: _daemon!),
          const SizedBox(height: AppSpace.sm),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const ValueKey('lan-mesh-open'),
            onPressed: disabled ? null : _open,
            icon: const Icon(Icons.hub_outlined),
            label: Text(disabled ? '隐身模式下禁用' : '打开本次同步'),
          ),
        ),
      ],
    );
  }
}

/// Persistent group controls. Invitation material is created only on demand
/// and is cleared when hidden, covered by another route, or backgrounded.
class LanMeshGroupControls extends StatefulWidget {
  const LanMeshGroupControls({super.key, required this.daemon});
  final LanMeshDaemon daemon;

  @override
  State<LanMeshGroupControls> createState() => _LanMeshGroupControlsState();
}

class _LanMeshGroupControlsState extends State<LanMeshGroupControls>
    with WidgetsBindingObserver {
  final TextEditingController _groupName = TextEditingController();
  final TextEditingController _joinKey = TextEditingController();
  final TextEditingController _host = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '9978');
  Animation<double>? _secondaryAnimation;
  String? _inviteQrData;
  bool _busy = false, _showSensitiveModules = false;
  Map<MeshModule, int> _staged = const <MeshModule, int>{};

  LanMeshDaemon get daemon => widget.daemon;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    daemon.addListener(_changed);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      await daemon.restore();
      final staged = await daemon.stagingCounts();
      if (mounted) setState(() => _staged = staged);
    } catch (_) {
      // The controller reports safe health text; never surface OS keyring errors.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _secondaryAnimation?.removeStatusListener(_onCoverChanged);
    _secondaryAnimation = ModalRoute.of(context)?.secondaryAnimation;
    _secondaryAnimation?.addStatusListener(_onCoverChanged);
  }

  void _onCoverChanged(AnimationStatus status) {
    if (status == AnimationStatus.forward) _clearTransient();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _clearTransient();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _clearTransient() {
    if (_inviteQrData == null && _joinKey.text.isEmpty) return;
    if (mounted) setState(() => _inviteQrData = null);
    _joinKey.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _secondaryAnimation?.removeStatusListener(_onCoverChanged);
    daemon.removeListener(_changed);
    _inviteQrData = null;
    _joinKey.clear();
    _groupName.dispose();
    _joinKey.dispose();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final groupId = daemon.groupId;
    return Card(
      key: const ValueKey('lan-mesh-persistent-controls'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('持久共享组', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpace.sm),
            if (groupId == null) ..._buildGroupEntry(),
            if (groupId != null) ..._buildGroupActive(groupId),
            if (_staged.values.any((count) => count > 0)) ...[
              const Divider(),
              Text('隔离候选数据：${_staged.values.fold<int>(0, (sum, count) => sum + count)} 项；尚未启用或信任。'),
              TextButton.icon(
                key: const ValueKey('lan-mesh-clear-staging'),
                onPressed: _busy ? null : _clearStaged,
                icon: const Icon(Icons.delete_outline),
                label: const Text('清除隔离候选'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _buildGroupEntry() => <Widget>[
    TextField(
      key: const ValueKey('lan-mesh-group-name'),
      controller: _groupName,
      maxLength: 64,
      decoration: const InputDecoration(labelText: '共享组名称'),
    ),
    Row(
      children: [
        Expanded(
          child: FilledButton.tonal(
            key: const ValueKey('lan-mesh-group-create'),
            onPressed: _busy ? null : () => _run(() => daemon.createGroup(_groupName.text)),
            child: const Text('创建新组'),
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: OutlinedButton(
            key: const ValueKey('lan-mesh-group-join'),
            onPressed: _busy ? null : _join,
            child: const Text('加入邀请组'),
          ),
        ),
      ],
    ),
    TextField(
      key: const ValueKey('lan-mesh-join-key'),
      controller: _joinKey,
      obscureText: true,
      maxLength: 43,
      decoration: const InputDecoration(labelText: '邀请密钥（仅本地处理）'),
    ),
  ];

  List<Widget> _buildGroupActive(String groupId) => <Widget>[
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(daemon.groupName ?? '共享组'),
      subtitle: Text('组标识 ${groupId.substring(0, 8)}…'),
    ),
    SwitchListTile(
      key: const ValueKey('lan-mesh-enable'),
      contentPadding: EdgeInsets.zero,
      title: const Text('启用局域网发现与同步'),
      value: daemon.enabled,
      onChanged: _busy ? null : (value) => _save(enabled: value),
    ),
    SwitchListTile(
      key: const ValueKey('lan-mesh-management-enable'),
      contentPadding: EdgeInsets.zero,
      title: const Text('启用浏览器管理（局域网）'),
      subtitle: const Text('管理端口独立；需输入仅显示在本机的临时访问码。'),
      value: daemon.managementEnabled,
      onChanged: _busy ? null : (value) => _save(managementEnabled: value),
    ),
    if (daemon.managementCode case final code? when daemon.managementEnabled)
      SelectableText('本机管理临时访问码（不在网址或二维码中）：$code', key: const ValueKey('lan-mesh-management-code')),
    if (daemon.managementUrl case final url? when daemon.managementEnabled) ...[
      SelectableText(url, key: const ValueKey('lan-mesh-management-url')),
      Center(child: QrCodeView(key: const ValueKey('lan-mesh-manage-qr'), data: url, size: 180)),
    ],
    const Divider(),
    Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: const ValueKey('lan-mesh-module-expansion'),
        onPressed: () => setState(() => _showSensitiveModules = !_showSensitiveModules),
        icon: Icon(_showSensitiveModules ? Icons.expand_less : Icons.tune),
        label: Text(_showSensitiveModules ? '收起模块设置' : '配置同步模块'),
      ),
    ),
    if (_showSensitiveModules) ...[
      for (final descriptor in meshModuleDescriptors.values)
        CheckboxListTile(
          key: ValueKey('lan-mesh-persistent-module-${descriptor.module.name}'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(descriptor.label),
          subtitle: Text(
            descriptor.support == MeshModuleSupport.pending
                ? '待实现，当前不会发送'
                : descriptor.support == MeshModuleSupport.unsupported
                ? '桌面不支持'
                : descriptor.sensitive
                ? '仅在本机明确启用后才加入同步'
                : descriptor.desktopProjection,
          ),
          value: daemon.modules.contains(descriptor.module),
          onChanged: descriptor.support == MeshModuleSupport.pending || descriptor.support == MeshModuleSupport.unsupported || _busy
              ? null
              : (value) {
                  final modules = Set<MeshModule>.of(daemon.modules);
                  if (value == true) {
                    modules.add(descriptor.module);
                  } else {
                    modules.remove(descriptor.module);
                  }
                  _save(modules: modules, allowSensitive: descriptor.sensitive && value == true);
                },
        ),
    ],
    ...[
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const ValueKey('lan-mesh-show-invite'),
          onPressed: _inviteQrData == null ? _showInvite : _hideInvite,
          icon: Icon(_inviteQrData == null ? Icons.qr_code_2 : Icons.visibility_off_outlined),
          label: Text(_inviteQrData == null ? '按需显示共享邀请二维码' : '隐藏共享邀请二维码'),
        ),
      ),
      if (_inviteQrData case final invite?) ...[
        Center(child: QrCodeView(key: const ValueKey('lan-mesh-invite-qr'), data: invite, size: 220)),
        SelectableText(invite, key: const ValueKey('lan-mesh-invite-payload')),
        TextButton(key: const ValueKey('lan-mesh-hide-invite'), onPressed: _hideInvite, child: const Text('隐藏并清除邀请')),
      ],
    ],
    const Divider(),
    Text('已保存对端', style: Theme.of(context).textTheme.titleSmall),
    for (final peer in daemon.peers)
      ListTile(
        key: ValueKey('lan-mesh-peer-${peer.key}'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text('${peer.host}:${peer.port}'),
        subtitle: Text(peer.actorId.isEmpty ? '尚未认证 · ${peer.source}' : '已认证对端 · ${peer.actorId.substring(0, 8)}…'),
        trailing: IconButton(
          key: ValueKey('lan-mesh-remove-peer-${peer.key}'),
          tooltip: '移除对端',
          onPressed: () => _run(() => daemon.removePeer(peer.host, peer.port)),
          icon: const Icon(Icons.remove_circle_outline),
        ),
      ),
    for (final candidate in daemon.candidates)
      ListTile(
        key: ValueKey('lan-mesh-candidate-${candidate.key}'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text('${candidate.host}:${candidate.port}'),
        subtitle: Text('发现建议 · ${candidate.source} · 未认证'),
        trailing: TextButton(
          onPressed: () => _run(() async {
            daemon.addPeer(candidate.host, candidate.port, source: candidate.source);
          }),
          child: const Text('保存'),
        ),
      ),
    Row(
      children: [
        Expanded(child: TextField(key: const ValueKey('lan-mesh-peer-host'), controller: _host, decoration: const InputDecoration(labelText: '手动对端私有 IP'))),
        const SizedBox(width: AppSpace.sm),
        SizedBox(width: 100, child: TextField(key: const ValueKey('lan-mesh-peer-port'), controller: _port, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '端口'))),
        IconButton(key: const ValueKey('lan-mesh-add-peer'), tooltip: '保存对端', onPressed: _addPeer, icon: const Icon(Icons.add)),
      ],
    ),
    if (daemon.healthError case final health?) Text(health, key: const ValueKey('lan-mesh-health')),
    if (daemon.lastSyncAt case final last?) Text('最近同步 ${last.toLocal()}', key: const ValueKey('lan-mesh-last-sync')),
    Wrap(
      spacing: AppSpace.sm,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('lan-mesh-sync-now'),
          onPressed: daemon.enabled && !_busy ? () => _run(daemon.syncNow) : null,
          icon: const Icon(Icons.sync),
          label: const Text('立即同步'),
        ),
        TextButton.icon(
          key: const ValueKey('lan-mesh-rotate'),
          onPressed: _busy ? null : () => _confirmGroupChange(rotate: true),
          icon: const Icon(Icons.key),
          label: const Text('轮换邀请密钥'),
        ),
        TextButton.icon(
          key: const ValueKey('lan-mesh-leave'),
          onPressed: _busy ? null : () => _confirmGroupChange(rotate: false),
          icon: const Icon(Icons.logout),
          label: const Text('退出共享组'),
        ),
      ],
    ),
  ];

  Future<void> _save({bool? enabled, bool? managementEnabled, Set<MeshModule>? modules, bool allowSensitive = false}) => _run(() => daemon.save(
    enabled: enabled ?? daemon.enabled,
    managementEnabled: managementEnabled ?? daemon.managementEnabled,
    modules: modules ?? daemon.modules,
    allowSensitive: allowSensitive,
  ));

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        final safe = error is MeshException ? error.message : '无法完成此局域网操作。';
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(safe)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _join() async {
    final key = _joinKey.text.trim();
    await _run(() => daemon.joinGroup(key, _groupName.text));
    _joinKey.clear();
  }

  Future<void> _showInvite() async {
    try {
      final invite = await daemon.invite();
      if (!mounted) return;
      final payload = Uri(
        scheme: 'webhtv-mesh',
        host: 'join',
        queryParameters: <String, String>{
          'v': '1',
          'n': invite['groupName']! as String,
          'g': invite['inviteKey']! as String,
        },
      ).toString();
      setState(() => _inviteQrData = payload);
    } catch (_) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('无法创建本次邀请二维码。')));
    }
  }

  void _hideInvite() {
    setState(() => _inviteQrData = null);
  }

  Future<void> _addPeer() async {
    final port = int.tryParse(_port.text.trim());
    if (port == null) return;
    await _run(() async {
      daemon.addPeer(_host.text.trim(), port);
      _host.clear();
    });
  }

  Future<void> _confirmGroupChange({required bool rotate}) async {
    _clearTransient();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(rotate ? '轮换共享组密钥？' : '退出共享组？'),
        content: Text(rotate ? '旧邀请将失效，旧组网络服务会停止。' : '本机组密钥与隔离候选会被清除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(rotate ? '轮换' : '退出')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(rotate ? daemon.rotateGroup : daemon.leaveGroup);
  }

  Future<void> _clearStaged() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除隔离候选数据？'),
        content: const Text('这些数据未导入或激活；清除后不可恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清除')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await daemon.clearStaging();
      final staged = await daemon.stagingCounts();
      if (mounted) setState(() => _staged = staged);
    });
  }
}

/// A mounted settings page can navigate without disposing its section. Do not
/// let a sync stay alive underneath another route in that case.
class _LanMeshDialogRoute extends DialogRoute<void> {
  _LanMeshDialogRoute({
    required super.context,
    required super.builder,
    required super.themes,
    required super.barrierColor,
    required this.onCovered,
  });

  final VoidCallback onCovered;

  @override
  void didChangeNext(Route<dynamic>? nextRoute) {
    super.didChangeNext(nextRoute);
    if (nextRoute != null) onCovered();
  }
}

class _LanMeshRun {
  _LanMeshRun(this._cancel);
  final VoidCallback _cancel;
  bool current = true;

  void invalidate() {
    if (!current) return;
    current = false;
    // Revocation must precede the callback even if its implementation throws.
    try {
      _cancel();
    } catch (_) {
      // Internal failures and their private fields must not reach UI/logs.
    }
  }

  void finish() => current = false;
}

class _LanMeshDialog extends StatefulWidget {
  const _LanMeshDialog({
    required this.state,
    required this.synchronize,
    required this.cancel,
    required this.onRunStarted,
  });

  final AppState state;
  final Future<MeshResult> Function({
    required String host,
    required int port,
    required Uint8List secret,
    required Set<MeshModule> modules,
    required bool Function() isCurrent,
  })
  synchronize;
  final VoidCallback cancel;
  final ValueChanged<_LanMeshRun> onRunStarted;

  @override
  State<_LanMeshDialog> createState() => _LanMeshDialogState();
}

class _LanMeshDialogState extends State<_LanMeshDialog> {
  final _address = TextEditingController();
  final _inviteKey = TextEditingController();
  bool _history = false;
  bool _keep = false;
  bool _moreModules = false;
  final Set<MeshModule> _modules = {};
  bool _busy = false;
  bool _closed = false;
  String? _message;
  String? _error;
  _LanMeshRun? _run;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_stateChanged);
  }

  void _stateChanged() {
    if (!mounted) return;
    if (widget.state.incognito) {
      _stop(clearSecret: true);
      _message = '隐身模式已停止本次同步；已导入的内容无法撤销。';
      _error = null;
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.state.removeListener(_stateChanged);
    _closed = true;
    _stop();
    _address.dispose();
    _inviteKey.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !_busy && !_closed && !widget.state.incognito && _modules.isNotEmpty;

  void _stop({bool clearSecret = false}) {
    _run?.invalidate();
    _run = null;
    _busy = false;
    // Never notify inactive EditableText elements during route/tree disposal.
    // Its controller is disposed there; active form cancellations clear it now.
    if (clearSecret) _inviteKey.clear();
  }

  void _close() {
    _closed = true;
    _stop(clearSecret: true);
    if (mounted) Navigator.of(context).pop();
  }

  void _cancelInPlace() {
    _stop(clearSecret: true);
    setState(() {
      _message = '已停止本次同步。已导入的内容无法撤销。';
      _error = null;
    });
  }

  void _clearFeedback(String _) => setState(() {
    _error = null;
    _message = null;
  });

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        _closed = true;
        _stop();
      }
    },
    child: FocusTraversalGroup(
      child: GlassAlertDialog(
        key: const ValueKey('lan-mesh-dialog'),
        title: Row(
          children: [
            const Expanded(child: Text('本次安卓网格同步')),
            const SizedBox(width: AppSpace.sm),
            IconButton(
              key: const ValueKey('lan-mesh-close'),
              tooltip: _busy ? '关闭并停止本次同步' : '关闭',
              onPressed: _close,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        scrollable: true,
        constraints: const BoxConstraints(maxWidth: 560),
        content: _content(context),
        actions: [
          TextButton(
            key: const ValueKey('lan-mesh-cancel'),
            onPressed: _busy ? _cancelInPlace : _close,
            child: Text(_busy ? '取消同步' : '取消'),
          ),
          FilledButton(
            key: const ValueKey('lan-mesh-sync'),
            onPressed: _canSubmit ? _submit : null,
            child: Text(_busy ? '正在同步…' : '同步'),
          ),
        ],
      ),
    ),
  );

  Widget _content(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = _busy || widget.state.incognito;
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: glassSecondaryInk(context),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '仅本次同步：当前源的安全公开订阅地址和所选记录会共享。'
          '只同步来源明确的播放历史和点播收藏，旧收藏可能跳过。',
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          '只接受当前已加载、可共享的公开订阅配置，不传配置内容、凭据、脚本或登录态。'
          '服务只支持匹配的当前源，无法安全映射的来源和记录会跳过。',
          style: secondary,
        ),
        const SizedBox(height: AppSpace.lg),
        TextField(
          key: const ValueKey('lan-mesh-address'),
          controller: _address,
          enabled: !disabled,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: _clearFeedback,
          decoration: const InputDecoration(
            labelText: '安卓私网 IP:端口',
            hintText: '例如 192.168.1.20:9978',
            helperText: '仅私网字面 IP；不接受域名、URI 或公网地址。',
            helperMaxLines: 3,
          ),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          key: const ValueKey('lan-mesh-key'),
          controller: _inviteKey,
          enabled: !disabled,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          maxLength: 43,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          keyboardType: TextInputType.visiblePassword,
          onChanged: _clearFeedback,
          decoration: const InputDecoration(
            labelText: '43 位安卓邀请密钥',
            hintText: '仅粘贴安卓显示的邀请密钥',
            helperText: '密钥遮挡且不保存；点击同步后立即清空输入。',
            helperMaxLines: 3,
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        CheckboxListTile(
          key: const ValueKey('lan-mesh-history'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          visualDensity: VisualDensity.compact,
          value: _history,
          onChanged: disabled
              ? null
              : (value) => setState(() {
                  _history = value == true;
                  if (_history) { _modules.add(MeshModule.history); } else { _modules.remove(MeshModule.history); }
                }),
          title: const Text('播放历史'),
        ),
        CheckboxListTile(
          key: const ValueKey('lan-mesh-keep'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          visualDensity: VisualDensity.compact,
          value: _keep,
          onChanged: disabled
              ? null
              : (value) => setState(() {
                  _keep = value == true;
                  if (_keep) { _modules.add(MeshModule.keep); } else { _modules.remove(MeshModule.keep); }
                }),
          title: const Text('点播收藏'),
        ),
        const SizedBox(height: AppSpace.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('lan-mesh-more-modules'),
            onPressed: disabled ? null : () => setState(() => _moreModules = !_moreModules),
            icon: const Icon(Icons.tune),
            label: Text(_moreModules ? '收起更多同步模块' : '选择更多同步模块'),
          ),
        ),
        if (_moreModules) ...[
          const Divider(height: AppSpace.md),
          for (final descriptor in meshModuleDescriptors.values)
            if (descriptor.module != MeshModule.history && descriptor.module != MeshModule.keep)
              CheckboxListTile(
                key: ValueKey('lan-mesh-module-${descriptor.module.name}'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _modules.contains(descriptor.module),
                onChanged: descriptor.support == MeshModuleSupport.unsupported || descriptor.support == MeshModuleSupport.pending
                    ? null
                    : (value) => setState(() {
                        if (value == true) { _modules.add(descriptor.module); } else { _modules.remove(descriptor.module); }
                      }),
                title: Text(descriptor.label),
                subtitle: Text(
                  descriptor.support == MeshModuleSupport.pending
                      ? '待实现：${descriptor.desktopProjection}'
                      : descriptor.support == MeshModuleSupport.optIn
                      ? '可选：${descriptor.desktopProjection}'
                      : descriptor.desktopProjection,
                ),
              ),
        ],
        const SizedBox(height: AppSpace.sm),
        Text(
          '仅增量合并，不会跨端删除。发送方向使用临时端口，离开即关闭。'
          '取消可在本机合并前阻止落库，合并后只能停止对端回拉和监听，不能撤销已导入内容。',
          style: secondary,
        ),
        if (widget.state.incognito) ...[
          const SizedBox(height: AppSpace.sm),
          const Text('隐身模式下不可同步。'),
        ],
        if (_busy) ...[
          const SizedBox(height: AppSpace.md),
          Semantics(liveRegion: true, child: const Text('正在进行本次同步，可随时取消。')),
        ],
        if (_message case final message?) ...[
          const SizedBox(height: AppSpace.md),
          Semantics(
            liveRegion: true,
            child: Text(message, key: const ValueKey('lan-mesh-message')),
          ),
        ],
        if (_error case final error?) ...[
          const SizedBox(height: AppSpace.md),
          Semantics(
            liveRegion: true,
            child: Text(error, key: const ValueKey('lan-mesh-error')),
          ),
        ],
      ],
    );
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final endpoint = _parseAddress(_address.text);
    if (endpoint == null) {
      setState(() => _error = '请输入安卓私网 IP:端口；不接受域名、URI、公网或回环地址。');
      return;
    }
    final Uint8List secret;
    try {
      secret = parseMeshInviteKey(_inviteKey.text.trim());
    } catch (_) {
      setState(() => _error = '请输入有效的 43 位安卓邀请密钥。');
      return;
    }
    final modules = <MeshModule>{..._modules};
    final run = _LanMeshRun(widget.cancel);
    _run = run;
    widget.onRunStarted(run);
    _inviteKey.clear();
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    bool isCurrent() =>
        mounted &&
        !_closed &&
        !widget.state.incognito &&
        identical(_run, run) &&
        run.current;
    try {
      if (!isCurrent()) return;
      final result = await widget.synchronize(
        host: endpoint.host,
        port: endpoint.port,
        secret: secret,
        modules: Set.unmodifiable(modules),
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return;
      run.finish();
      setState(() {
        _busy = false;
        _message = _describe(result);
      });
    } catch (_) {
      if (!isCurrent()) return;
      run.finish();
      setState(() {
        _busy = false;
        _error = '同步未完成。请检查安卓端、当前源、地址和密钥，重新粘贴密钥后重试。';
      });
    } finally {
      secret.fillRange(0, secret.length, 0);
      if (identical(_run, run)) _run = null;
    }
  }

  String _describe(MeshResult result) {
    final fetched = result.fetched ? '对端已读取索引，不代表已导入。' : '对端未确认读取索引。';
    return '本机接收：${result.received} 条；跳过：${result.skipped} 条；向对端提供：${result.offered} 条。$fetched';
  }

}

class _MeshEndpoint {
  const _MeshEndpoint(this.host, this.port);
  final String host;
  final int port;
}

_MeshEndpoint? _parseAddress(String raw) {
  final value = raw.trim();
  if (value.isEmpty ||
      value.length > 128 ||
      value.contains(RegExp(r'[\s/\\@#?%]'))) {
    return null;
  }
  String host;
  String portText;
  if (value.startsWith('[')) {
    final end = value.indexOf(']');
    if (end <= 1 || end + 1 >= value.length || value[end + 1] != ':') {
      return null;
    }
    host = value.substring(1, end);
    portText = value.substring(end + 2);
  } else {
    final colon = value.lastIndexOf(':');
    if (colon <= 0 || colon != value.indexOf(':')) return null;
    host = value.substring(0, colon);
    portText = value.substring(colon + 1);
  }
  if (!RegExp(r'^[0-9]{1,5}$').hasMatch(portText)) return null;
  final port = int.tryParse(portText);
  if (port == null || port < 1 || port > 65535) return null;
  final address = InternetAddress.tryParse(host);
  if (address == null) return null;
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    if (address.address != host) return null;
    final a = bytes[0], b = bytes[1];
    if (!(a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168))) {
      return null;
    }
  } else if (bytes.length != 16 || (bytes[0] & 0xfe) != 0xfc) {
    // Only RFC 4193 ULA; reject global/link-local/loopback and mapped IPv4.
    return null;
  }
  return _MeshEndpoint(host, port);
}
