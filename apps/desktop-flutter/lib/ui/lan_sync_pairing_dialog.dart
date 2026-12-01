import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class LanSyncPairingDialog extends StatefulWidget {
  const LanSyncPairingDialog({
    super.key,
    required this.targetName,
    required this.probeFingerprint,
    required this.pair,
    this.onCancel,
  });
  final String targetName;
  final Future<String> Function() probeFingerprint;
  final Future<void> Function(String fingerprint, String code) pair;
  final VoidCallback? onCancel;
  @override
  State<LanSyncPairingDialog> createState() => _LanSyncPairingDialogState();
}

class _LanSyncPairingDialogState extends State<LanSyncPairingDialog> {
  final _code = TextEditingController();
  String? _fingerprint;
  String? _error;
  bool _confirmed = false;
  bool _busy = false;
  int _probeGeneration = 0;
  bool _cancelled = false;
  bool _succeeded = false;
  bool get _validCode => RegExp(r'^[0-9]{8}$').hasMatch(_code.text);

  @override
  void initState() {
    super.initState();
    _probe();
  }

  @override
  void dispose() {
    _probeGeneration++;
    if (!_succeeded) _cancel();
    _code.dispose();
    super.dispose();
  }

  Future<void> _probe() async {
    final generation = ++_probeGeneration;
    setState(() {
      _busy = true;
      _error = null;
      _fingerprint = null;
      _confirmed = false;
    });
    try {
      final fingerprint = await widget.probeFingerprint();
      if (!mounted || generation != _probeGeneration) return;
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fingerprint)) {
        throw StateError('Invalid fingerprint');
      }
      setState(() {
        _fingerprint = fingerprint.toLowerCase();
        _busy = false;
      });
    } catch (_) {
      if (!mounted || generation != _probeGeneration) return;
      setState(() {
        _error = '无法仅通过 TLS 探测安卓证书；不会发送配对码或同步数据';
        _busy = false;
      });
    }
  }

  Future<void> _pair() async {
    final fingerprint = _fingerprint;
    if (fingerprint == null || !_confirmed || !_validCode || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.pair(fingerprint, _code.text);
      if (!mounted || _cancelled) return;
      _succeeded = true;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted || _cancelled) return;
      setState(() {
        _busy = false;
        _error = '配对失败。请检查 APK 屏幕验证码、局域网授权和指纹后重试';
      });
    }
  }

  void _cancel() {
    if (_cancelled || _succeeded) return;
    _cancelled = true;
    _probeGeneration++;
    widget.onCancel?.call();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop && !_succeeded) _cancel();
    },
    child: AlertDialog(
      key: const ValueKey('lan-sync-pairing-dialog'),
      scrollable: true,
      title: Text('安全配对 · ${widget.targetName}'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('仅手动安全发送历史与收藏；PC 重启后需重新核对并配对。不会开启安全接收或能力协商。'),
            const SizedBox(height: 16),
            if (_busy && _fingerprint == null) const LinearProgressIndicator(),
            if (_fingerprint case final fingerprint?) ...[
              const Text('完整 APK 证书 SHA-256 指纹（请与 APK 屏幕逐字核对）'),
              const SizedBox(height: 8),
              SelectableText(
                fingerprint,
                key: const ValueKey('lan-sync-fingerprint'),
              ),
              CheckboxListTile(
                key: const ValueKey('lan-sync-confirm'),
                contentPadding: EdgeInsets.zero,
                value: _confirmed,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _confirmed = value == true),
                title: const Text('我已与 APK 屏幕核对完整指纹'),
              ),
              TextField(
                key: const ValueKey('lan-sync-code'),
                controller: _code,
                keyboardType: TextInputType.number,
                maxLength: 8,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'APK 显示的 8 位一次性配对码',
                ),
              ),
            ],
            if (_error case final error?) ...[
              Text(error, key: const ValueKey('lan-sync-pair-error')),
              if (_fingerprint == null)
                TextButton(
                  key: const ValueKey('lan-sync-retry-probe'),
                  onPressed: _busy ? null : _probe,
                  child: const Text('重新探测 TLS 指纹'),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('lan-sync-cancel'),
          onPressed: () {
            _cancel();
            Navigator.of(context).pop(false);
          },
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('lan-sync-pair'),
          onPressed: _fingerprint != null && _confirmed && _validCode && !_busy
              ? _pair
              : null,
          child: Text(_busy && _fingerprint != null ? '正在配对…' : '配对'),
        ),
      ],
    ),
  );
}
