import 'dart:isolate';

import 'package:flutter/material.dart';

import '../core/subtitle_text_track.dart';
import '../services/subtitle_service.dart';
import '../state/app_state.dart';
import 'player_controller.dart';
import 'subtitle_content_sheet.dart';
import 'subtitle_translation.dart';
import 'tokens.dart';

bool _supported(SubtitleDocument? doc) =>
    doc != null && const {'srt', 'vtt', 'ssa', 'ass'}.contains(doc.format);

SubtitleTextTrack? _parse(SubtitleDocument doc) {
  try {
    return SubtitleTextTrack.parse(doc.text, doc.format);
  } on FormatException {
    return null;
  }
}

Future<SubtitleTextTrack?> _read(SubtitleDocument doc) async {
  if (doc.text.length > SubtitleTextTrack.maxBytes) return null;
  if (doc.text.length < 16384) return _parse(doc);
  return Isolate.run(() => _parse(doc));
}

/// Holds only the currently selected tracks. An old panel must not affect a
/// later selection, even if the user switches back to the same MPV track.
class PlayerSubtitleTools {
  final translation = SubtitleTranslationSession();
  int _generation = 0;
  SubtitleDocument? _primary, _secondary;
  Future<SubtitleTextTrack?>? _mainText, _secondaryText;

  bool available(PlayerController player) =>
      _supported(player.selectedSubtitleDocument) ||
      _supported(player.secondarySubtitleDocument);

  void update(PlayerController player, int offsetMs) {
    final primary = player.selectedSubtitleDocument;
    final secondary = player.secondarySubtitleDocument;
    if (!identical(_primary, primary) || !identical(_secondary, secondary)) {
      clear();
      _primary = primary;
      _secondary = secondary;
    }
    translation.updatePosition(player.position.inMilliseconds - offsetMs);
  }

  void clear() {
    _generation++;
    _primary = _secondary = null;
    _mainText = _secondaryText = null;
    translation.stop();
  }

  void dispose() {
    _generation++;
    translation.dispose();
  }

  Future<void> show(
    BuildContext context, {
    required bool translate,
    required AppState state,
    required PlayerController player,
    required ValueNotifier<Duration> position,
    required int offsetMs,
    required ValueChanged<Duration> onSeek,
    required ValueChanged<String> onError,
  }) async {
    update(player, offsetMs);
    final generation = _generation;
    final primary = _primary, secondary = _secondary;
    bool current() =>
        context.mounted &&
        generation == _generation &&
        identical(primary, player.selectedSubtitleDocument) &&
        identical(secondary, player.secondarySubtitleDocument);
    final main = _supported(primary)
        ? await (_mainText ??= _read(primary!))
        : null;
    if (!context.mounted || !current()) return;
    final other = _supported(secondary) && (!translate || !_supported(primary))
        ? await (_secondaryText ??= _read(secondary!))
        : null;
    if (!context.mounted || !current()) return;
    final track = main ?? other;
    if (track == null) {
      onError('无法读取当前外挂字幕，请使用 4 MiB 以内的 SRT、ASS、SSA 或 VTT 字幕');
      return;
    }
    if (translate) {
      await showSubtitleTranslationSheet(
        context,
        state: state,
        session: translation,
        document: track.document,
        format: main == null ? secondary!.format : primary!.format,
        renderTranslated: track.renderTranslated,
        isCurrent: current,
        onApply: (text, format) async {
          if (!current() ||
              player.subtitleBusy ||
              !await player.applyTranslatedSubtitle(text, format)) {
            throw StateError('无法挂载译轨');
          }
        },
      );
      return;
    }
    position.value = player.position;
    await showSubtitleContentSheet(
      context,
      primary: main?.document,
      secondary: other?.document,
      positionListenable: position,
      durationMs: player.duration.inMilliseconds,
      timeOffsetMs: offsetMs,
      onSeek: (target) {
        if (current()) onSeek(target);
      },
    );
  }

  Widget caption() => IgnorePointer(
    child: ValueListenableBuilder<String>(
      valueListenable: translation.caption,
      builder: (context, value, _) {
        if (value.isEmpty) return const SizedBox.shrink();
        return Center(
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: Colors.black87,
              borderRadius: AppRadius.smAll,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.md,
                vertical: AppSpace.xs,
              ),
              child: Text(
                value,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(color: Colors.white),
              ),
            ),
          ),
        );
      },
    ),
  );
}
