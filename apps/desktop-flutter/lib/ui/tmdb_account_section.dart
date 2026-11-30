import 'package:flutter/material.dart';

import '../services/external_url.dart';
import '../services/tmdb_account_service.dart';
import 'settings_layout.dart';
import 'tokens.dart';

class TmdbAccountSection extends StatefulWidget {
  const TmdbAccountSection({
    super.key,
    required this.account,
    this.credentialChanges,
    this.openExternalUrl = ExternalUrl.open,
  });

  final TmdbAccountService account;
  final Listenable? credentialChanges;
  final Future<ExternalUrlOpenResult> Function(String url) openExternalUrl;

  @override
  State<TmdbAccountSection> createState() => _TmdbAccountSectionState();
}

class _TmdbAccountSectionState extends State<TmdbAccountSection> {
  bool _busy = false;
  bool _disconnecting = false;
  int _generation = 0;
  String? _error;
  final _errorFocus = FocusNode();

  @override
  void dispose() {
    _errorFocus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TmdbAccountSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.account, widget.account)) {
      _generation++;
      _busy = false;
      _disconnecting = false;
      _error = null;
    }
  }

  bool _current(int generation, TmdbAccountService account) =>
      mounted &&
      generation == _generation &&
      identical(widget.account, account);

  Future<void> _run(
    Future<void> Function(int generation, TmdbAccountService account) action, {
    bool disconnecting = false,
  }) async {
    final account = widget.account;
    if (_busy || account.busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _disconnecting = disconnecting;
      _error = null;
    });
    try {
      await action(generation, account);
    } catch (_) {
      if (_current(generation, account)) {
        account.cancelAuthorization();
        setState(() => _error = 'TMDB 账号操作失败，请稍后重试。');
      }
    } finally {
      if (_current(generation, account)) {
        setState(() {
          _busy = false;
          _disconnecting = false;
        });
      }
    }
  }

  Future<void> _openBrowser(
    Uri url,
    int generation,
    TmdbAccountService account,
  ) async {
    bool opened;
    try {
      opened = (await widget.openExternalUrl(url.toString())).ok;
    } catch (_) {
      opened = false;
    }
    if (!_current(generation, account) || account.authorizationUrl != url) {
      return;
    }
    if (!opened) {
      account.cancelAuthorization();
      setState(() {
        _error = '无法打开系统浏览器，连接已取消。请检查默认浏览器后重试。';
      });
    }
  }

  Future<void> _connect() => _run((generation, account) async {
    final url = await account.beginAuthorization();
    if (url != null && _current(generation, account)) {
      await _openBrowser(url, generation, account);
    }
  });

  Future<void> _reopen() => _run((generation, account) async {
    final url = account.authorizationUrl;
    if (url != null) await _openBrowser(url, generation, account);
  });

  Future<void> _complete() => _run((_, account) async {
    await account.completeAuthorization();
  });

  Future<void> _disconnect() => _run((_, account) async {
    await account.disconnect();
  }, disconnecting: true);

  void _cancel() {
    _generation++;
    setState(() {
      _busy = false;
      _disconnecting = false;
      _error = null;
    });
    widget.account.cancelAuthorization();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.account, widget.credentialChanges]),
    builder: (context, _) {
      final account = widget.account;
      final theme = Theme.of(context);
      final busy = _busy || account.busy;
      final pending = account.hasPendingAuthorization;
      final error = _error ?? account.error;
      return FocusTraversalGroup(
        child: SettingsSection(
          title: 'TMDB 账号',
          description: '用于电影与剧集账户推荐；与应用 API 凭据分开，账号连接仅保存在本机。',
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                account.isConnected
                    ? '已连接 TMDB 账号 · ${account.accountId}'
                    : pending
                    ? '等待浏览器授权'
                    : '未连接 TMDB 账号',
                key: const ValueKey('tmdb-account-status'),
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (!account.isConnected && !account.canAuthorize) ...[
              const SizedBox(height: AppSpace.sm),
              Text(
                '请先保存应用 API Read Access Token 并启用 TMDB，再连接账号。API Key 仍可用于本周趋势，无需连接账号。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (pending) ...[
              const SizedBox(height: AppSpace.sm),
              Text(
                '请在系统浏览器确认授权，然后回到这里点击“完成连接”。',
                style: theme.textTheme.bodyMedium,
              ),
            ],
            if (busy) ...[
              const SizedBox(height: AppSpace.md),
              const LinearProgressIndicator(),
              const SizedBox(height: AppSpace.sm),
              Text(
                _disconnecting ? '正在断开连接…' : '正在处理 TMDB 账号连接…',
                style: theme.textTheme.bodyMedium,
              ),
            ],
            const SizedBox(height: AppSpace.md),
            SettingsActions(
              children: [
                if (account.isConnected)
                  OutlinedButton(
                    key: const ValueKey('tmdb-account-disconnect'),
                    onPressed: busy ? null : _disconnect,
                    child: const Text('断开连接'),
                  )
                else if (pending) ...[
                  FilledButton(
                    key: const ValueKey('tmdb-account-complete'),
                    onPressed: busy ? null : _complete,
                    child: const Text('完成连接'),
                  ),
                  OutlinedButton(
                    key: const ValueKey('tmdb-account-reopen'),
                    onPressed: busy ? null : _reopen,
                    child: const Text('重新打开浏览器'),
                  ),
                ] else
                  FilledButton(
                    key: const ValueKey('tmdb-account-connect'),
                    onPressed: busy || !account.canAuthorize ? null : _connect,
                    child: const Text('连接 TMDB 账号'),
                  ),
                if (!account.isConnected &&
                    (pending || (busy && !_disconnecting)))
                  TextButton(
                    key: const ValueKey('tmdb-account-cancel'),
                    onPressed: _cancel,
                    child: const Text('取消连接'),
                  ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: AppSpace.sm),
              Semantics(
                key: const ValueKey('tmdb-account-error'),
                liveRegion: true,
                child: SelectableText(
                  error,
                  focusNode: _errorFocus,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}
