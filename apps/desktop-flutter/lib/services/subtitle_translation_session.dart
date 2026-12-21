/// Playback-scoped translation. Closing UI never owns or stops this session.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/audio_ai/srt_cues.dart';
import '../core/subtitle.dart' show maxSubtitleBytes;
import '../core/subtitle_translation.dart';
import 'subtitle_translation_service.dart';
import 'subtitle_translation_settings_store.dart';

enum SubtitleTranslationPhase {
  idle,
  translatingTrack,
  realtime,
  ready,
  failed,
}

class SubtitleTranslationSession extends ChangeNotifier {
  SubtitleTranslationSession({
    SubtitleTranslationService? service,
    this.settingsStore,
    this.liveBudget = const Duration(milliseconds: 2500),
  }) : _service = service ?? SubtitleTranslationService();
  final SubtitleTranslationService _service;
  final Duration liveBudget;
  SubtitleTranslationSettingsStore? settingsStore;
  final ValueNotifier<String> _caption = ValueNotifier('');
  ValueListenable<String> get caption => _caption;
  SubtitleTranslationPhase get phase => _phase;
  SubtitleTranslationPhase _phase = SubtitleTranslationPhase.idle;
  bool get running =>
      _phase == SubtitleTranslationPhase.translatingTrack ||
      _phase == SubtitleTranslationPhase.realtime;
  double get progress => _progress;
  double _progress = 0;
  String? get error => _error;
  String? _error;
  String get recipient => _activeService?.recipient ?? '';
  String get targetLanguage => _language;
  String _language = 'zh-CN';
  Map<int, String>? get translations => _translations;
  Map<int, String>? _translations;
  SrtDocument? _document, _sourceDocument;
  SubtitleTranslationServiceConfig? _activeService;
  bool Function() _isCurrent = () => false;
  SubtitleTranslationCancellation? _runToken, _cueToken;
  Timer? _cueTimer;
  int _generation = 0,
      _requestGeneration = 0,
      _positionMs = 0,
      _exportSerial = 0;
  String? _lastCue;
  bool _disposed = false;

  bool matchesDocument(SrtDocument document) =>
      identical(_sourceDocument, document);
  bool _current(int generation) =>
      !_disposed && generation == _generation && _isCurrent();
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void updatePosition(int positionMs) {
    if (_disposed) return;
    _positionMs = positionMs;
    if (_phase != SubtitleTranslationPhase.idle && !_isCurrent()) {
      stop();
      return;
    }
    if (_phase == SubtitleTranslationPhase.realtime) _advance();
  }

  void _begin(
    SrtDocument document,
    SubtitleTranslationServiceConfig service,
    String language,
    bool Function() isCurrent,
  ) {
    _reset(notify: false);
    _sourceDocument = document;
    _document = SrtDocument(
      source: document.source,
      cues: List.unmodifiable(document.cues),
    );
    _activeService = service;
    _language = language;
    _isCurrent = isCurrent;
  }

  Future<void> translateTrack({
    required SrtDocument document,
    required SubtitleTranslationServiceConfig service,
    required String targetLanguage,
    required bool Function() isCurrent,
  }) async {
    if (_disposed || !isCurrent()) return;
    _begin(document, service, targetLanguage, isCurrent);
    final generation = _generation;
    final token = _runToken = SubtitleTranslationCancellation();
    _phase = SubtitleTranslationPhase.translatingTrack;
    _notify();
    try {
      final texts = await _service.translateDocument(
        document: _document!,
        service: service,
        targetLanguage: targetLanguage,
        cancellation: token,
        isCurrent: () => _current(generation),
        onProgress: (value) {
          if (_current(generation)) {
            _progress = value;
            _notify();
          }
        },
      );
      if (!_current(generation) || token.isCancelled) return;
      _translations = texts;
      _progress = 1;
      _phase = SubtitleTranslationPhase.ready;
      _notify();
    } catch (error) {
      if (!_current(generation)) return;
      _translations = null;
      _phase = SubtitleTranslationPhase.failed;
      _error = error is SubtitleTranslationException
          ? error.message
          : const SubtitleTranslationException(
              SubtitleTranslationFailure.network,
            ).message;
      _notify();
    }
  }

  void startRealtime({
    required SrtDocument document,
    required SubtitleTranslationServiceConfig service,
    required String targetLanguage,
    required bool Function() isCurrent,
  }) {
    if (_disposed || !isCurrent()) return;
    _begin(document, service, targetLanguage, isCurrent);
    _phase = SubtitleTranslationPhase.realtime;
    _notify();
    _advance();
  }

  void _advance() {
    final generation = _generation;
    if (!_current(generation)) {
      stop();
      return;
    }
    final cue = _document?.cueAt(_positionMs);
    final key = cue == null
        ? null
        : '${cue.index}:${cue.startMs}:${cue.endMs}:${cue.text}';
    if (key == _lastCue) return;
    _lastCue = key;
    _requestGeneration++;
    _cueToken?.cancel();
    _cueTimer?.cancel();
    _caption.value = '';
    if (cue == null || cue.text.trim().isEmpty) {
      _notify();
      return;
    }
    final requestGeneration = _requestGeneration;
    final token = _cueToken = SubtitleTranslationCancellation();
    unawaited(_translateCue(cue, token, generation, requestGeneration));
  }

  Future<void> _translateCue(
    SrtCue cue,
    SubtitleTranslationCancellation token,
    int generation,
    int requestGeneration,
  ) async {
    bool valid() =>
        _current(generation) &&
        requestGeneration == _requestGeneration &&
        _phase == SubtitleTranslationPhase.realtime &&
        _positionMs >= cue.startMs &&
        _positionMs < cue.endMs;
    final timer = _cueTimer = Timer(liveBudget, () {
      if (!valid()) return;
      token.cancel();
      _caption.value = '';
      _error = '当前句翻译超时；下一句会继续，不会转发到其他服务';
      _notify();
    });
    try {
      final result = await _service.translateCues(
        cues: [cue],
        service: _activeService!,
        targetLanguage: _language,
        cancellation: token,
        isCurrent: valid,
      );
      if (!valid() || token.isCancelled) return;
      _caption.value = result[cue.index] ?? '';
      _error = null;
      _notify();
    } catch (error) {
      if (!valid() || token.isCancelled) return;
      _caption.value = '';
      _error = error is SubtitleTranslationException
          ? error.message
          : const SubtitleTranslationException(
              SubtitleTranslationFailure.network,
            ).message;
      _notify();
    } finally {
      timer.cancel();
    }
  }

  Map<int, String> _result(
    SrtDocument document,
    bool Function() isCurrent,
    int generation,
  ) {
    if (!_current(generation) ||
        !isCurrent() ||
        !matchesDocument(document) ||
        _translations == null) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.stale,
      );
    }
    return _translations!;
  }

  String _render(
    SrtDocument document,
    String format,
    String Function(Map<int, String>) renderTranslated,
    bool Function() isCurrent,
    int generation,
  ) {
    if (!const {'srt', 'vtt', 'ass', 'ssa'}.contains(format.toLowerCase())) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.exportFailed,
      );
    }
    final text = renderTranslated(_result(document, isCurrent, generation));
    _result(document, isCurrent, generation);
    if (text.trim().isEmpty || utf8.encode(text).length > maxSubtitleBytes) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.exportFailed,
      );
    }
    return text;
  }

  Future<void> apply({
    required SrtDocument document,
    required String format,
    required String Function(Map<int, String>) renderTranslated,
    required bool Function() isCurrent,
    required Future<void> Function(String text, String format) onApply,
  }) async {
    final generation = _generation;
    final text = _render(
      document,
      format,
      renderTranslated,
      isCurrent,
      generation,
    );
    _result(document, isCurrent, generation);
    try {
      await onApply(text, format.toLowerCase());
    } catch (_) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.applyFailed,
      );
    }
    // A successful callback may deliberately replace this track and stop us.
    // The caller owns the final identity check before selecting its new track.
  }

  Future<void> export({
    required SrtDocument document,
    required String path,
    required String format,
    required String Function(Map<int, String>) renderTranslated,
    required bool Function() isCurrent,
    bool overwrite = false,
  }) async {
    final generation = _generation;
    final text = _render(
      document,
      format,
      renderTranslated,
      isCurrent,
      generation,
    );
    final extension = p.extension(path).toLowerCase();
    final filename = p.basename(path);
    if (!p.isAbsolute(path) ||
        filename != 'subtitle-translated.$format' ||
        filename.contains('/') ||
        filename.contains(r'\') ||
        !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(filename) ||
        (extension.isNotEmpty && extension != '.${format.toLowerCase()}')) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.exportFailed,
      );
    }
    final target = File(
      extension.isEmpty ? '$path.${format.toLowerCase()}' : path,
    );
    final temporary = File(
      p.join(
        target.parent.path,
        '.subtitle-translated-$pid-${DateTime.now().microsecondsSinceEpoch}-${++_exportSerial}.part',
      ),
    );
    try {
      final type = await FileSystemEntity.type(target.path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.exportFailed,
        );
      }
      if (type == FileSystemEntityType.file && !overwrite) {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.exportFailed,
        );
      }
      _result(document, isCurrent, generation);
      await temporary.writeAsString(text, flush: true);
      _result(document, isCurrent, generation);
      // Identity and publication share one synchronous turn: stop/track changes
      // cannot interleave between the last guard and the atomic replacement.
      final finalType = FileSystemEntity.typeSync(
        target.path,
        followLinks: false,
      );
      if (finalType == FileSystemEntityType.link ||
          finalType == FileSystemEntityType.directory ||
          (!overwrite && finalType != FileSystemEntityType.notFound)) {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.exportFailed,
        );
      }
      temporary.renameSync(target.path);
    } on SubtitleTranslationException {
      rethrow;
    } catch (_) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.exportFailed,
      );
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {}
    }
  }

  void _reset({bool notify = true}) {
    _generation++;
    _requestGeneration++;
    _runToken?.cancel();
    _cueToken?.cancel();
    _cueTimer?.cancel();
    _runToken = null;
    _cueToken = null;
    _cueTimer = null;
    _caption.value = '';
    _phase = SubtitleTranslationPhase.idle;
    _progress = 0;
    _translations = null;
    _error = null;
    _document = null;
    _sourceDocument = null;
    _activeService = null;
    _isCurrent = () => false;
    _lastCue = null;
    _service.clearCache();
    if (notify) _notify();
  }

  void stop() {
    if (!_disposed) _reset();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _reset(notify: false);
    _disposed = true;
    _caption.dispose();
    _service.dispose();
    super.dispose();
  }
}
