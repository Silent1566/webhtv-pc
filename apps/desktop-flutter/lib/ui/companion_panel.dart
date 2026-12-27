import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../services/companion/client.dart';
import '../services/companion/session.dart';
import '../services/companion/preferences.dart';
import 'theme.dart';

part 'companion_room_avatar.dart';
part 'companion_room_chat.dart';
part 'companion_room_dock.dart';

/// Fetching personas does not authorize sharing playback. Only Start does.
class CompanionPanel extends StatefulWidget {
  const CompanionPanel({
    super.key,
    required this.session,
    required this.onClose,
  });

  final CompanionSession session;
  final VoidCallback onClose;

  @override
  State<CompanionPanel> createState() => _CompanionPanelState();
}

class _CompanionPanelState extends State<CompanionPanel> {
  final _address = TextEditingController(text: CompanionClient.defaultAddress);
  final _token = TextEditingController();
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _prefs = CompanionPreferences.instance;
  List<Persona> _people = const [];
  Persona? _selected;
  String? _error;
  bool _loading = false;
  bool _shareDanmaku = false;
  CompanionSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _session.onUpdate = _refresh;
    _input.addListener(() => _session.setTyping(_input.text.isNotEmpty));
    _address.text = _prefs.address;
    _token.text = _prefs.token;
    _selected = _prefs.defaultPersona;
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _session.onUpdate = null;
    _session.setTyping(false);
    _inputFocus.dispose();
    _address.dispose();
    _token.dispose();
    _input.dispose();
    super.dispose();
  }

  void _resetPeople(String _) {
    _prefs.updateAddress(_address.text);
    _prefs.updateToken(_token.text);
    setState(() {
      _people = const [];
      _shareDanmaku = false;
      _selected = null;
      _error = null;
    });
  }

  Future<void> _load() async {
    if (_loading) return;
    _resetPeople('');
    setState(() => _loading = true);
    try {
      final client = CompanionClient(_address.text, _token.text);
      final people = await client.personas();
      if (!mounted) return;
      _people = people;
      _selected =
          people.where((p) => p.id == _prefs.defaultPersona?.id).firstOrNull ??
          people.firstOrNull;
      if (people.isEmpty) _error = '请先在影伴中创建角色。';
    } catch (_) {
      _error = '未能获取角色，请检查本机服务、数字环回地址与令牌。';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _start() async {
    final persona = _selected;
    if (persona == null || _loading || _session.active) return;
    // Consume consent on each attempt, including failed or interrupted starts.
    final share = _shareDanmaku;
    _shareDanmaku = false;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _session.start(
        CompanionClient(_address.text, _token.text),
        persona.id,
        shareDanmaku: share,
      );
    } catch (_) {
      _error = '未能连接影伴，请检查本机地址与令牌。';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    final text = _input.text;
    if (await _session.ask(text) && mounted && _input.text == text) {
      _input.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error ?? _session.error;
    return Theme(
      data: Theme.of(context).brightness == Brightness.dark
          ? Theme.of(context)
          : buildAppTheme(Brightness.dark),
      child: _RoomDock(
        burstSerial: _session.burstSerial,
        burstText: _session.connected ? _session.burstText : '',
        spoilerGuard: _session.spoilerGuard,
        toggleGuard: _session.connected && !_session.busy
            ? () => _session.setSpoilerGuard(!_session.spoilerGuard)
            : null,
        title: _session.active ? _selected?.name ?? '影伴' : '影伴陪看',
        status: !_session.active
            ? ''
            : !_session.connected
            ? '同步中'
            : _session.shareDanmaku
            ? '陪看中 · 已分享弹幕'
            : '陪看中',
        portrait: _Portrait(_selected, size: 40, mood: _mood(_session)),
        onClose: widget.onClose,
        stop: !_session.active
            ? null
            : () {
                _input.clear();
                unawaited(_session.stop());
              },
        body: _session.active
            ? Column(children: _conversation())
            : _setup(error),
      ),
    );
  }

  Widget _setup(String? error) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(error, style: const TextStyle(color: Color(0xffffb8b4))),
        ),
      const Text('开始后与所选角色分享片名、剧集、进度及已播字幕（最近 120 秒内最多 30 条）。本机按字幕变化采样，仅作临时上下文。'),
      const SizedBox(height: 8),
      const Text('提问或画面明显变化时会分享压缩的视频关键帧，不截取桌面或音频。暂停和回退须由你确认。'),
      const SizedBox(height: 20),
      TextField(
        controller: _address,
        enabled: !_loading,
        onChanged: _resetPeople,
        decoration: const InputDecoration(labelText: '影伴地址（仅数字环回）'),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _token,
        enabled: !_loading,
        onChanged: _resetPeople,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: const InputDecoration(labelText: '访问令牌（选填，仅本次使用）'),
      ),
      const SizedBox(height: 16),
      OutlinedButton.icon(
        onPressed: _loading ? null : _load,
        icon: const Icon(Icons.people_outline),
        label: const Text('获取角色'),
      ),
      if (_loading) const LinearProgressIndicator(),
      if (_people.isNotEmpty) ...[
        const SizedBox(height: 8),
        DropdownButtonFormField<Persona>(
          initialValue: _selected,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '陪看角色'),
          items: [
            for (final person in _people)
              DropdownMenuItem(
                value: person,
                child: Text(person.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _loading
              ? null
              : (person) {
                  setState(() {
                    _selected = person;
                    _shareDanmaku = false;
                  });
                  _prefs.updateDefaultPersona(person);
                },
        ),
        const SizedBox(height: 12),
        CheckboxListTile(
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          value: _shareDanmaku,
          onChanged: _loading
              ? null
              : (value) => setState(() => _shareDanmaku = value ?? false),
          title: const Text('本次分享匹配弹幕'),
          subtitle: const Text(
            '仅分享本集已播最近 15 秒内的匿名短句（最多 12 条），只作参考。可能发给已配置的文字模型和已授权的视觉模型。',
          ),
        ),
        FilledButton(
          onPressed: _loading || _selected == null ? null : _start,
          child: const Text('开始陪看'),
        ),
      ],
    ],
  );

  List<Widget> _conversation() {
    final enabled = _session.connected && !_session.busy;
    return [
      Expanded(
        child: _ChatFeed(
          _session,
          _selected,
          _session.suggestion == null
              ? null
              : _suggestion(_session.suggestion!),
          onQuote: (id) {
            _session.selectQuote(id);
            _inputFocus.requestFocus();
          },
        ),
      ),
      if (_session.quoteText case final quote?)
        Padding(
          key: const Key('companion-quote-preview'),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '引用：${quote.replaceAllMapped(_strong, (m) => m[1]!)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xffdee1ff),
                    fontSize: 13,
                  ),
                ),
              ),
              IconButton(
                tooltip: '取消引用',
                onPressed: _session.busy
                    ? null
                    : () => _session.selectQuote(null),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
        child: TextField(
          controller: _input,
          focusNode: _inputFocus,
          textInputAction: TextInputAction.send,
          onSubmitted: enabled ? (_) => unawaited(_send()) : null,
          decoration: InputDecoration(
            hintText: '问问刚才的剧情',
            suffixIcon: IconButton(
              tooltip: '发送',
              onPressed: enabled ? _send : null,
              icon: const Icon(Icons.send_outlined),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _suggestion(CompanionSuggestion item) {
    final ms = item.rewindMs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(item.reason),
        Wrap(
          children: [
            TextButton(onPressed: _session.dismiss, child: const Text('忽略')),
            FilledButton.tonal(
              onPressed: () => _session.confirm(item),
              child: Text(ms == null ? '确认暂停' : '确认回退 ${ms / 1000} 秒'),
            ),
          ],
        ),
      ],
    );
  }
}
