/// Translation sheet for an already-decoded track; playback owns its session.
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/audio_ai/srt_cues.dart';
import '../core/subtitle_translation.dart';
import '../services/subtitle_translation_session.dart';
import '../services/subtitle_translation_settings_store.dart';
import '../state/app_state.dart';
import 'glass_dialog.dart';
import 'glass_widgets.dart';
import 'subtitle_translation_settings.dart';
import 'tokens.dart';
export '../services/subtitle_translation_session.dart';

Future<void> showSubtitleTranslationSheet(
  BuildContext context, {
  required AppState state,
  required SubtitleTranslationSession session,
  required SrtDocument document,
  required String format,
  required String Function(Map<int, String>) renderTranslated,
  required bool Function() isCurrent,
  required Future<void> Function(String text, String format) onApply,
}) async {
  if (!isCurrent()) return;
  final store = session.settingsStore ??= SubtitleTranslationSettingsStore(
    path: p.join(state.paths.configDir, 'subtitle-translation.json'),
  );
  await store.load();
  if (!context.mounted || !isCurrent()) return;
  await showGlassSheet<void>(
    context: context,
    builder: (_) => SubtitleTranslationSheet(
      state: state,
      session: session,
      store: store,
      document: document,
      format: format,
      renderTranslated: renderTranslated,
      isCurrent: isCurrent,
      onApply: onApply,
    ),
  );
}

class SubtitleTranslationSheet extends StatefulWidget {
  const SubtitleTranslationSheet({
    super.key,
    required this.state,
    required this.session,
    required this.store,
    required this.document,
    required this.format,
    required this.renderTranslated,
    required this.isCurrent,
    required this.onApply,
    this.pickExportPath,
  });
  final AppState state;
  final SubtitleTranslationSession session;
  final SubtitleTranslationSettingsStore store;
  final SrtDocument document;
  final String format;
  final String Function(Map<int, String>) renderTranslated;
  final bool Function() isCurrent;
  final Future<void> Function(String text, String format) onApply;
  final Future<String?> Function(String format)? pickExportPath;
  @override
  State<SubtitleTranslationSheet> createState() =>
      _SubtitleTranslationSheetState();
}

class _SubtitleTranslationSheetState extends State<SubtitleTranslationSheet> {
  late SubtitleTranslationSettings _settings;
  bool _consent = false, _busy = false, _saving = false;
  String? _message;
  SubtitleTranslationSession get session => widget.session;
  List<SubtitleTranslationServiceConfig> get _services =>
      _settings.available(widget.state.aiConfig);
  SubtitleTranslationServiceConfig? get _selected {
    for (final service in _services) {
      if (service.id == _settings.selectedServiceId) return service;
    }
    return null;
  }

  bool get _active =>
      session.running && session.matchesDocument(widget.document);
  bool get _hasResult =>
      session.translations != null && session.matchesDocument(widget.document);
  bool get _canStart =>
      !_busy &&
      !_saving &&
      !_active &&
      _consent &&
      _selected?.isReady == true &&
      widget.isCurrent();
  @override
  void initState() {
    super.initState();
    _settings = widget.store.settings;
    session.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    session.removeListener(_changed);
    super.dispose();
  }

  Future<void> _change(SubtitleTranslationSettings settings) async {
    if (session.phase != SubtitleTranslationPhase.idle) session.stop();
    setState(() {
      _settings = settings;
      _consent = false;
      _saving = true;
      _message = null;
    });
    final saved = await widget.store.save(settings);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!saved) _message = widget.store.error;
    });
  }

  Future<void> _manage() async {
    final before = widget.store.settings;
    await showSubtitleTranslationSettings(
      context,
      store: widget.store,
      global: widget.state.aiConfig,
    );
    if (!mounted) return;
    if (!identical(before, widget.store.settings) &&
        session.phase != SubtitleTranslationPhase.idle) {
      session.stop();
    }
    setState(() {
      _settings = widget.store.settings;
      _consent = false;
      _message = widget.store.error;
    });
  }

  void _start(bool realtime) {
    if (!_canStart) return;
    setState(() => _message = null);
    if (realtime) {
      session.startRealtime(
        document: widget.document,
        service: _selected!,
        targetLanguage: _settings.targetLanguage,
        isCurrent: widget.isCurrent,
      );
    } else {
      session.translateTrack(
        document: widget.document,
        service: _selected!,
        targetLanguage: _settings.targetLanguage,
        isCurrent: widget.isCurrent,
      );
    }
  }

  Future<void> _apply() async {
    if (!_hasResult || _busy || !widget.isCurrent()) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await session.apply(
        document: widget.document,
        format: widget.format,
        renderTranslated: widget.renderTranslated,
        isCurrent: widget.isCurrent,
        onApply: widget.onApply,
      );
      // onApply may replace this track and stop the old session: that is success.
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _message = _safeError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() async {
    if (!_hasResult || _busy || !widget.isCurrent()) return;
    final result = session.translations;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final format = widget.format.toLowerCase();
      final directory =
          await (widget.pickExportPath?.call(format) ??
              FilePicker.getDirectoryPath(dialogTitle: '选择译轨导出目录'));
      if (directory == null) return;
      final path = p.join(directory, 'subtitle-translated.$format');
      if (!widget.isCurrent() ||
          !identical(result, session.translations) ||
          !session.matchesDocument(widget.document)) {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.stale,
        );
      }
      final existing = File(path);
      final overwrite = await existing.exists();
      if (overwrite) {
        if (!mounted || !widget.isCurrent()) {
          throw const SubtitleTranslationException(
            SubtitleTranslationFailure.stale,
          );
        }
        final confirmed = await showGlassDialog<bool>(
          context: context,
          barrierColor: Theme.of(context).colorScheme.surface
              .withValues(alpha: .98),
          builder: (dialogContext) => GlassAlertDialog(
            blurBackdrop: false,
            title: const Text('覆盖现有译轨？'),
            content: const Text('同名文件已存在。仅在当前字幕仍有效时才会写入。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('覆盖'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
      }
      if (!mounted ||
          !widget.isCurrent() ||
          !identical(result, session.translations)) {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.stale,
        );
      }
      await session.export(
        document: widget.document,
        path: path,
        format: format,
        renderTranslated: widget.renderTranslated,
        isCurrent: widget.isCurrent,
        overwrite: overwrite,
      );
      if (mounted) setState(() => _message = '译轨已导出');
    } catch (error) {
      if (mounted) setState(() => _message = _safeError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _safeError(Object error) => error is SubtitleTranslationException
      ? error.message
      : const SubtitleTranslationException(
          SubtitleTranslationFailure.exportFailed,
        ).message;

  Widget _selectors() {
    final enabled = !_active && !_busy && !_saving;
    final service = DropdownButtonFormField<String>(
      key: const ValueKey('subtitle-translation-service'),
      initialValue: _selected?.id,
      isExpanded: true,
      decoration: const InputDecoration(labelText: '翻译服务'),
      hint: const Text('请选择接收方'),
      items: [
        for (final service in _services)
          DropdownMenuItem(
            value: service.id,
            child: Text(service.name, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: enabled
          ? (id) {
              if (id != null) {
                _change(_settings.copyWith(selectedServiceId: id));
              }
            }
          : null,
    );
    final language = DropdownButtonFormField<String>(
      key: const ValueKey('subtitle-translation-language'),
      initialValue: _settings.targetLanguage,
      isExpanded: true,
      decoration: const InputDecoration(labelText: '目标语言'),
      items: [
        for (final entry in subtitleTranslationLanguages.entries)
          DropdownMenuItem(
            value: entry.key,
            child: Text(entry.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: enabled
          ? (value) {
              if (value != null) {
                _change(_settings.copyWith(targetLanguage: value));
              }
            }
          : null,
    );
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 520
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 2, child: service),
                const SizedBox(width: AppSpace.md),
                Expanded(child: language),
              ],
            )
          : Column(
              children: [
                service,
                const SizedBox(height: AppSpace.md),
                language,
              ],
            ),
    );
  }

  Widget _status() {
    if (!widget.isCurrent()) return const Text('字幕已切换或播放已结束，请关闭面板后重新选择字幕。');
    if (!session.matchesDocument(widget.document)) {
      return const Text('等待你主动开始。');
    }
    final status = switch (session.phase) {
      SubtitleTranslationPhase.idle => '等待你主动开始。',
      SubtitleTranslationPhase.translatingTrack =>
        '整轨翻译中 · ${(session.progress * 100).round()}%',
      SubtitleTranslationPhase.realtime => '逐句翻译已开启 · 关闭面板后继续',
      SubtitleTranslationPhase.ready =>
        '整轨翻译完成 · ${session.translations!.length} 条对白',
      SubtitleTranslationPhase.failed => '翻译未完成，没有生成或挂载半成品译轨',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(status, style: Theme.of(context).textTheme.titleMedium),
        ),
        if (session.recipient.isNotEmpty) ...[
          const SizedBox(height: AppSpace.xs),
          Text('本次接收方：${session.recipient}'),
        ],
        if (session.phase == SubtitleTranslationPhase.translatingTrack) ...[
          const SizedBox(height: AppSpace.md),
          LinearProgressIndicator(value: session.progress),
        ],
        if (session.phase == SubtitleTranslationPhase.realtime) ...[
          const SizedBox(height: AppSpace.md),
          ValueListenableBuilder<String>(
            valueListenable: session.caption,
            builder: (_, caption, _) => Text(
              caption.isEmpty ? '等待当前或下一句对白…' : caption,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
        if (_hasResult) ...[
          const SizedBox(height: AppSpace.sm),
          Text('译轨保留原时间轴与 ${widget.format.toUpperCase()} 格式，可挂载或导出。'),
        ],
        if (session.error != null) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            session.error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), size = MediaQuery.sizeOf(context);
    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: FocusTraversalGroup(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: math.min(size.width, 760),
              height: math.min(size.height * .9, 680),
              child: GlassPane(
                blurBackdrop: false,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppRadius.lg),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpace.lg,
                            AppSpace.sm,
                            AppSpace.sm,
                            AppSpace.sm,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '字幕翻译',
                                  style: theme.textTheme.titleLarge,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey(
                                  'subtitle-translation-close',
                                ),
                                tooltip: '关闭面板（Esc），翻译继续',
                                onPressed: () => Navigator.of(context).pop(),
                                icon: const Icon(Icons.close),
                              ),
                            ],
                          ),
                        ),
                        const Divider(height: 1),
                        Expanded(
                          child: SingleChildScrollView(
                            child: Padding(
                              padding: const EdgeInsets.all(AppSpace.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    '仅翻译已解码的文字字幕，不重新下载字幕，不处理音频或位图。',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: glassSecondaryInk(context),
                                    ),
                                  ),
                                  const SizedBox(height: AppSpace.lg),
                                  _selectors(),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      key: const ValueKey(
                                        'subtitle-translation-settings',
                                      ),
                                      onPressed: !_active && !_busy && !_saving
                                          ? _manage
                                          : null,
                                      icon: const Icon(Icons.settings_outlined),
                                      label: const Text('管理翻译服务'),
                                    ),
                                  ),
                                  const SizedBox(height: AppSpace.sm),
                                  Text(
                                    _selected == null
                                        ? '尚未选择服务，不会发送字幕。'
                                        : '接收方：${_selected!.recipient}',
                                  ),
                                  if (_selected?.validationError != null)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: AppSpace.sm,
                                      ),
                                      child: Text(
                                        _selected!.validationError!,
                                        style: TextStyle(
                                          color: theme.colorScheme.error,
                                        ),
                                      ),
                                    ),
                                  CheckboxListTile(
                                    key: const ValueKey(
                                      'subtitle-translation-consent',
                                    ),
                                    contentPadding: EdgeInsets.zero,
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    value: _consent,
                                    onChanged: !_active && !_busy && !_saving
                                        ? (value) => setState(
                                            () => _consent = value ?? false,
                                          )
                                        : null,
                                    title: const Text('我同意将字幕文字发送给上面所选服务'),
                                    subtitle: Text(
                                      '整轨发送全部非空对白；逐句只发送播放到的对白。不会自动使用其他服务。',
                                      style: TextStyle(
                                        color: glassSecondaryInk(context),
                                      ),
                                    ),
                                  ),
                                  const Divider(height: AppSpace.xl),
                                  _status(),
                                  if (widget.store.error != null) ...[
                                    const SizedBox(height: AppSpace.sm),
                                    Text(widget.store.error!),
                                  ],
                                  if (_saving)
                                    const Padding(
                                      padding: EdgeInsets.only(
                                        top: AppSpace.sm,
                                      ),
                                      child: Text('正在保存翻译设置…'),
                                    ),
                                  if (_message != null)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: AppSpace.sm,
                                      ),
                                      child: Semantics(
                                        liveRegion: true,
                                        child: Text(_message!),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        Padding(
                          padding: const EdgeInsets.all(AppSpace.lg),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Wrap(
                              spacing: AppSpace.sm,
                              runSpacing: AppSpace.sm,
                              children: [
                                if (!_active) ...[
                                  FilledButton(
                                    key: const ValueKey(
                                      'subtitle-translation-track-start',
                                    ),
                                    onPressed: _canStart
                                        ? () => _start(false)
                                        : null,
                                    child: const Text('翻译整轨'),
                                  ),
                                  OutlinedButton(
                                    key: const ValueKey(
                                      'subtitle-translation-realtime-start',
                                    ),
                                    onPressed: _canStart
                                        ? () => _start(true)
                                        : null,
                                    child: const Text('开启逐句翻译'),
                                  ),
                                ],
                                if (_active)
                                  TextButton.icon(
                                    key: const ValueKey(
                                      'subtitle-translation-stop',
                                    ),
                                    onPressed: session.stop,
                                    icon: const Icon(Icons.stop),
                                    label: const Text('停止翻译'),
                                  ),
                                if (_hasResult) ...[
                                  OutlinedButton.icon(
                                    key: const ValueKey(
                                      'subtitle-translation-apply',
                                    ),
                                    onPressed: !_busy && widget.isCurrent()
                                        ? _apply
                                        : null,
                                    icon: const Icon(Icons.subtitles_outlined),
                                    label: const Text('挂载译轨'),
                                  ),
                                  OutlinedButton.icon(
                                    key: const ValueKey(
                                      'subtitle-translation-export',
                                    ),
                                    onPressed: !_busy && widget.isCurrent()
                                        ? _export
                                        : null,
                                    icon: const Icon(Icons.save_alt),
                                    label: const Text('导出译轨'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
