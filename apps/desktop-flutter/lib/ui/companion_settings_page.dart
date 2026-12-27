import 'package:flutter/material.dart';

import '../services/companion/client.dart';
import '../services/companion/preferences.dart';
import '../state/app_state.dart';
import 'settings_layout.dart';

/// Opens the standalone Companion settings route from any desktop entry point.
Future<void> openCompanionSettingsPage(BuildContext context, AppState state) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => CompanionSettingsPage(state: state)),
  );
}

class CompanionSettingsPage extends StatefulWidget {
  const CompanionSettingsPage({super.key, required this.state});
  final AppState state;

  @override
  State<CompanionSettingsPage> createState() => _CompanionSettingsPageState();
}

class _CompanionSettingsPageState extends State<CompanionSettingsPage> {
  final _address = TextEditingController();
  final _token = TextEditingController();
  final _prefs = CompanionPreferences.instance;
  List<Persona> _people = const [];
  Persona? _selected;
  String? _status;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _address.text = _prefs.address;
    _token.text = _prefs.token;
    _selected = _prefs.defaultPersona;
  }

  @override
  void dispose() {
    _address.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    if (_busy) return;
    final address = _address.text.trim();
    final token = _token.text;
    setState(() { _busy = true; _status = null; _error = null; });
    try {
      final people = await CompanionClient(address, token).personas();
      if (!mounted) return;
      _prefs.updateAddress(address);
      _prefs.updateToken(token);
      setState(() {
        _people = people;
        _selected = people.where((p) => p.id == _prefs.defaultPersona?.id).firstOrNull ?? people.firstOrNull;
        _status = people.isEmpty ? '连接成功，但还没有角色。' : '连接成功，已获取角色。';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '连接失败，请确认本机服务、数字环回地址与令牌。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _saveRole(Persona? person) {
    setState(() => _selected = person);
    _prefs.updateDefaultPersona(person);
  }

  @override
  Widget build(BuildContext context) => SettingsDetailScaffold(
    title: '影伴陪看',
    wallpaperUrl: widget.state.config?.wallpaper,
    description: '地址、令牌和默认角色仅在本次运行中保留。测试连接不会分享播放内容。',
    children: [
      SettingsSection(
        title: '本机连接',
        children: [
          TextField(
            key: const ValueKey('companion-settings-address'),
            controller: _address,
            enabled: !_busy,
            onChanged: (_) => setState(() { _status = null; _error = null; }),
            decoration: const InputDecoration(labelText: '数字环回地址', hintText: '例如 http://127.0.0.1:8765'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('companion-settings-token'),
            controller: _token,
            enabled: !_busy,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            onChanged: (_) => setState(() { _status = null; _error = null; }),
            decoration: const InputDecoration(labelText: '本次令牌（仅会话内）'),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('companion-settings-test-connection'),
            onPressed: _busy ? null : _testConnection,
            icon: const Icon(Icons.wifi_tethering_outlined),
            label: const Text('测试连接并获取角色'),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_status != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_status!)),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ],
      ),
      if (_people.isNotEmpty) SettingsSection(
        title: '默认角色',
        children: [
          DropdownButtonFormField<Persona>(
            key: const ValueKey('companion-settings-default-persona'),
            initialValue: _selected,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '默认陪看角色'),
            items: [for (final person in _people) DropdownMenuItem(value: person, child: Text(person.name))],
            onChanged: _busy ? null : _saveRole,
          ),
          const SizedBox(height: 8),
          const Text('选择只影响播放器预填，不会开始陪看或创建会话。'),
        ],
      ),
      const SettingsSection(
        title: '播放时的分享范围',
        children: [
          Text('在播放器中确认分享范围并点击「开始陪看」后，才会向影伴分享播放内容。'),
          SizedBox(height: 8),
          Text('如需让其他本机客户端读取播放信息，请在播放画面右键 → AI 陪看 → 本机只读 MCP 单独开启。仅共享片名、集数、播放状态、进度、总长和最近 120 秒内已播完的字幕（最多 30 条），不提供画面、文件或播放控制。'),
        ],
      ),
    ],
  );
}
