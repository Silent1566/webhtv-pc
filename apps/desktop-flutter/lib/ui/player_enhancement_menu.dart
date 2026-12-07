import 'package:flutter/foundation.dart';

import '../core/anime4k.dart';
import '../core/player_options.dart';
import '../core/voice_enhancement.dart';
import 'player_context_menu.dart';

List<PlayerMenuItem> buildPlayerEnhancementMenuItems({
  required PlayerOptions options,
  required bool enabled,
  required ValueChanged<VoiceEnhancementPreset> onVoiceChanged,
  required ValueChanged<Anime4kPreset> onAnime4kChanged,
}) => [
  PlayerMenuItem(
    id: 'voice_enhancement',
    label: '人声增强',
    enabled: enabled,
    selected: enabled && options.voiceEnhancement != VoiceEnhancementPreset.off,
    children: [
      for (final preset in VoiceEnhancementPreset.values)
        PlayerMenuItem(
          id: 'voice_enhancement_${preset.id}',
          label: preset.label,
          enabled: enabled,
          selected: options.voiceEnhancement == preset,
          onSelect: enabled ? () => onVoiceChanged(preset) : null,
        ),
    ],
  ),
  PlayerMenuItem(
    id: 'anime4k',
    label: 'Anime4K 实时超分',
    enabled: enabled,
    selected: enabled && options.anime4k != Anime4kPreset.off,
    children: [
      for (final preset in Anime4kPreset.values)
        PlayerMenuItem(
          id: 'anime4k_${preset.id}',
          label: preset.label,
          enabled: enabled,
          selected: options.anime4k == preset,
          onSelect: enabled ? () => onAnime4kChanged(preset) : null,
        ),
    ],
  ),
];
