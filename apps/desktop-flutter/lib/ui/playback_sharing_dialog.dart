import 'package:flutter/material.dart';

import '../services/companion_mcp/playback_mcp_server.dart';

/// Only the player owns the listener. Closing this dialog hides its credential.
class PlaybackSharingDialog extends StatefulWidget {
  const PlaybackSharingDialog({super.key, required this.server});

  final PlaybackMcpServer server;

  @override
  State<PlaybackSharingDialog> createState() => _PlaybackSharingDialogState();
}

class _PlaybackSharingDialogState extends State<PlaybackSharingDialog> {
  bool _busy = false;
  bool _showToken = false;
  String? _error;

  Future<void> _toggle() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _showToken = false;
      _error = null;
    });
    final server = widget.server;
    try {
      if (server.isRunning) {
        await server.stop();
      } else {
        await server.start();
      }
    } catch (_) {
      _error = '无法更改共享状态，请检查本机网络后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    final active = server.isRunning;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('本机只读 MCP'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(active ? '正在共享 · 仅本机' : '未开启 · 不监听端口', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
              const Text('仅向持有本次令牌的本机客户端提供片名、集数、播放状态、进度、总长和近 120 秒已播完的字幕（最多 30 条）。不提供画面、文件或播放控制。'),
              const SizedBox(height: 10),
              const Text('与影伴聊天无关。关闭此窗口不会停止共享；退出播放器自动关闭。再次开启需重新配置地址和令牌。'),
              if (active && !_busy) ...[
                const Divider(height: 24),
                const Text('Streamable HTTP 地址'),
                SelectableText(server.endpoint.toString()),
                Row(children: [
                  const Expanded(child: Text('Authorization 请求头')),
                  IconButton(
                    tooltip: _showToken ? '隐藏令牌' : '显示令牌',
                    onPressed: () => setState(() => _showToken = !_showToken),
                    icon: Icon(_showToken ? Icons.visibility_off : Icons.visibility),
                  ),
                ]),
                if (_showToken)
                  SelectableText('Bearer ${server.token}')
                else
                  const Text('Bearer ••••••••'),
              ],
              if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('返回播放器')),
          FilledButton(onPressed: _busy ? null : _toggle, child: Text(_busy ? '处理中…' : active ? '关闭只读共享' : '开启只读共享')),
        ],
      ),
    );
  }
}
