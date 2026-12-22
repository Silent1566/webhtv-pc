/// Local translation services; editing here never changes the global AI config.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/ai_config.dart';
import '../core/subtitle_translation.dart';
import '../services/subtitle_translation_settings_store.dart';
import 'glass_dialog.dart';
import 'tokens.dart';

Future<void> showSubtitleTranslationSettings(
  BuildContext context, {
  required SubtitleTranslationSettingsStore store,
  required AiConfig global,
}) => showGlassDialog<void>(
  context: context,
  barrierColor: Theme.of(context).colorScheme.surface.withValues(alpha: .98),
  builder: (_) =>
      SubtitleTranslationSettingsDialog(store: store, global: global),
);

class SubtitleTranslationSettingsDialog extends StatefulWidget {
  const SubtitleTranslationSettingsDialog({
    super.key,
    required this.store,
    required this.global,
  });
  final SubtitleTranslationSettingsStore store;
  final AiConfig global;
  @override
  State<SubtitleTranslationSettingsDialog> createState() =>
      _SubtitleTranslationSettingsDialogState();
}

class _SubtitleTranslationSettingsDialogState
    extends State<SubtitleTranslationSettingsDialog> {
  late SubtitleTranslationSettings _settings;
  bool _saving = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _settings = widget.store.settings;
  }

  Future<void> _save(SubtitleTranslationSettings next) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.store.save(next);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (saved) {
        _settings = next;
      } else {
        _error = widget.store.error;
      }
    });
  }

  Future<void> _edit([SubtitleTranslationServiceConfig? initial]) async {
    final copy = initial?.id == 'current-ai'
        ? initial!.copyWith(
            id: 'service-${DateTime.now().microsecondsSinceEpoch}',
            name: 'AI 翻译（独立副本）',
          )
        : initial;
    final config = await showGlassDialog<SubtitleTranslationServiceConfig>(
      context: context,
      barrierColor: Theme.of(context).colorScheme.surface
          .withValues(alpha: .98),
      builder: (_) => SubtitleTranslationServiceDialog(initial: copy),
    );
    if (!mounted || config == null) return;
    await _save(
      _settings.copyWith(
        selectedServiceId: config.id,
        services: [
          for (final service in _settings.services)
            if (service.id != config.id) service,
          config,
        ],
      ),
    );
  }

  Future<void> _remove(SubtitleTranslationServiceConfig service) => _save(
    _settings.copyWith(
      selectedServiceId: _settings.selectedServiceId == service.id
          ? ''
          : _settings.selectedServiceId,
      services: _settings.services.where((s) => s.id != service.id).toList(),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final available = _settings.available(widget.global);
    return GlassAlertDialog(
      blurBackdrop: false,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 640),
      title: const Text('翻译服务'),
      content: SizedBox(
        width: 592,
        height: math.min(MediaQuery.sizeOf(context).height * .55, 440),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '只会向你选中的一个服务发送字幕。公共服务无需密钥，但仍会收到文字；失败不会切换接收方。',
                style: TextStyle(color: glassSecondaryInk(context)),
              ),
              const SizedBox(height: AppSpace.sm),
              const Text(
                '配置与密钥仅保存在本机独立明文文件，不修改全局 AI 设置。当前 AI 配置可只读沿用，也可复制后单独管理。',
              ),
              const SizedBox(height: AppSpace.lg),
              for (final service in available) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _settings.selectedServiceId == service.id
                        ? Icons.check_circle
                        : Icons.circle_outlined,
                  ),
                  title: Text(
                    service.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${service.protocol.label} · ${service.endpointUri?.host ?? '未配置地址'}${service.isReady ? '' : ' · 需配置'}',
                  ),
                  onTap: !_saving
                      ? () => _save(
                          _settings.copyWith(selectedServiceId: service.id),
                        )
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: service.id == 'current-ai'
                            ? '复制为独立翻译服务'
                            : '编辑服务',
                        onPressed: !_saving ? () => _edit(service) : null,
                        icon: Icon(
                          service.id == 'current-ai'
                              ? Icons.copy
                              : Icons.edit_outlined,
                        ),
                      ),
                      if (_settings.services.any((s) => s.id == service.id))
                        IconButton(
                          tooltip: '删除本地配置',
                          onPressed: !_saving ? () => _remove(service) : null,
                          icon: const Icon(Icons.delete_outline),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.sm),
                  child: Text(_error!),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: !_saving ? () => Navigator.of(context).pop() : null,
          child: const Text('完成'),
        ),
        FilledButton.icon(
          key: const ValueKey('subtitle-translation-add-service'),
          onPressed: !_saving ? () => _edit() : null,
          icon: const Icon(Icons.add),
          label: const Text('添加服务'),
        ),
      ],
    );
  }
}

class SubtitleTranslationServiceDialog extends StatefulWidget {
  const SubtitleTranslationServiceDialog({super.key, this.initial});
  final SubtitleTranslationServiceConfig? initial;
  @override
  State<SubtitleTranslationServiceDialog> createState() =>
      _SubtitleTranslationServiceDialogState();
}

class _SubtitleTranslationServiceDialogState
    extends State<SubtitleTranslationServiceDialog> {
  late final TextEditingController _name, _endpoint, _key, _model;
  late final String _id;
  late SubtitleTranslationProtocol _protocol;
  bool _reveal = false;
  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _id = initial?.id ?? 'custom-${DateTime.now().microsecondsSinceEpoch}';
    _protocol = initial?.protocol ?? SubtitleTranslationProtocol.custom;
    _name = TextEditingController(text: initial?.name ?? '');
    _endpoint = TextEditingController(text: initial?.endpoint ?? '');
    _key = TextEditingController(text: initial?.apiKey ?? '');
    _model = TextEditingController(text: initial?.model ?? '');
  }

  SubtitleTranslationServiceConfig get _draft =>
      SubtitleTranslationServiceConfig(
        id: _id,
        name: _name.text.trim(),
        protocol: _protocol,
        endpoint: _endpoint.text.trim(),
        apiKey: _key.text.trim(),
        model: _model.text.trim(),
        userAgent: widget.initial?.userAgent ?? '',
      );
  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ai = _protocol.aiProtocol != null;
    final public =
        _protocol == SubtitleTranslationProtocol.googleGtx ||
        _protocol == SubtitleTranslationProtocol.myMemory;
    return GlassAlertDialog(
      blurBackdrop: false,
      scrollable: true,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 620),
      title: Text(widget.initial == null ? '添加翻译服务' : '编辑翻译服务'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('subtitle-translation-service-name'),
            controller: _name,
            autofocus: true,
            decoration: const InputDecoration(labelText: '服务名称'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: AppSpace.md),
          DropdownButtonFormField<SubtitleTranslationProtocol>(
            key: const ValueKey('subtitle-translation-service-protocol'),
            initialValue: _protocol,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '协议'),
            items: [
              for (final protocol in SubtitleTranslationProtocol.values)
                DropdownMenuItem(
                  value: protocol,
                  child: Text(protocol.label, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _protocol = value);
            },
          ),
          const SizedBox(height: AppSpace.md),
          TextField(
            key: const ValueKey('subtitle-translation-service-endpoint'),
            controller: _endpoint,
            decoration: InputDecoration(
              labelText: '服务地址',
              helperText: _protocol == SubtitleTranslationProtocol.custom
                  ? '必填；公网 HTTPS，本机或局域网 IP 可用 HTTP'
                  : '留空使用该协议的默认地址',
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (!public) ...[
            const SizedBox(height: AppSpace.md),
            TextField(
              key: const ValueKey('subtitle-translation-service-key'),
              controller: _key,
              obscureText: !_reveal,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: _protocol == SubtitleTranslationProtocol.custom
                    ? 'API Key（可选）'
                    : 'API Key',
                suffixIcon: IconButton(
                  tooltip: _reveal ? '隐藏凭据' : '显示凭据',
                  onPressed: () => setState(() => _reveal = !_reveal),
                  icon: Icon(_reveal ? Icons.visibility_off : Icons.visibility),
                ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
          if (ai || _protocol == SubtitleTranslationProtocol.custom) ...[
            const SizedBox(height: AppSpace.md),
            TextField(
              key: const ValueKey('subtitle-translation-service-model'),
              controller: _model,
              decoration: InputDecoration(
                labelText: '模型',
                helperText: ai
                    ? '留空使用默认：${_draft.effectiveModel}'
                    : '按服务需要填写，可留空',
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
          const SizedBox(height: AppSpace.md),
          Text(
            _protocol == SubtitleTranslationProtocol.custom
                ? '自定义接口使用 POST /v1/translate，请求与响应均为带 id / text 的 segments。'
                : '只使用该服务，不会自动切换到其他服务。',
          ),
          if (_draft.validationError != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.sm),
              child: Text(
                _draft.validationError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('subtitle-translation-service-save'),
          onPressed: _draft.isReady
              ? () => Navigator.of(context).pop(_draft)
              : null,
          child: const Text('保存服务'),
        ),
      ],
    );
  }
}
