import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/anime4k.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/voice_enhancement.dart';
import 'package:webhtv_pc/ui/player_context_menu.dart';
import 'package:webhtv_pc/ui/player_enhancement_menu.dart';

void main() {
  const voiceIds = [
    'voice_enhancement_off',
    'voice_enhancement_light',
    'voice_enhancement_standard',
    'voice_enhancement_cinemaDialogue',
  ];
  const animeIds = [
    'anime4k_off',
    'anime4k_performance',
    'anime4k_balanced',
    'anime4k_highQuality',
  ];

  List<PlayerMenuItem> build(PlayerOptions options) =>
      buildPlayerEnhancementMenuItems(
        options: options,
        enabled: true,
        onVoiceChanged: (_) {},
        onAnime4kChanged: (_) {},
      );

  Iterable<String> selectedIds(PlayerMenuItem parent) =>
      parent.children.where((item) => item.selected).map((item) => item.id);

  test('returns two groups with stable IDs and preset labels', () {
    final items = build(const PlayerOptions.defaults());
    expect(items.map((item) => item.id), ['voice_enhancement', 'anime4k']);
    expect(items.map((item) => item.label), ['人声增强', 'Anime4K 实时超分']);
    expect(items[0].children.map((item) => item.id), voiceIds);
    expect(items[1].children.map((item) => item.id), animeIds);
    expect(
      items[0].children.map((item) => item.label),
      VoiceEnhancementPreset.values.map((preset) => preset.label),
    );
    expect(
      items[1].children.map((item) => item.label),
      Anime4kPreset.values.map((preset) => preset.label),
    );
  });

  test('marks exactly each active child and only non-off parents', () {
    for (final (index, preset) in VoiceEnhancementPreset.values.indexed) {
      final items = build(
        const PlayerOptions.defaults().copyWith(voiceEnhancement: preset),
      );
      expect(selectedIds(items[0]), [voiceIds[index]]);
      expect(items[0].selected, preset != VoiceEnhancementPreset.off);
      expect(selectedIds(items[1]), ['anime4k_off']);
      expect(items[1].selected, isFalse);
    }
    for (final (index, preset) in Anime4kPreset.values.indexed) {
      final items = build(
        const PlayerOptions.defaults().copyWith(anime4k: preset),
      );
      expect(selectedIds(items[0]), ['voice_enhancement_off']);
      expect(items[0].selected, isFalse);
      expect(selectedIds(items[1]), [animeIds[index]]);
      expect(items[1].selected, preset != Anime4kPreset.off);
    }
  });

  test('each enabled leaf invokes only the matching preset callback', () {
    final voiceChoices = <VoiceEnhancementPreset>[];
    final animeChoices = <Anime4kPreset>[];
    final items = buildPlayerEnhancementMenuItems(
      options: const PlayerOptions.defaults(),
      enabled: true,
      onVoiceChanged: voiceChoices.add,
      onAnime4kChanged: animeChoices.add,
    );
    expect(voiceChoices, isEmpty);
    expect(animeChoices, isEmpty);
    for (final parent in items) {
      expect(parent.enabled, isTrue);
      expect(parent.onSelect, isNull);
      for (final child in parent.children) {
        expect(child.enabled, isTrue);
        expect(child.children, isEmpty);
        child.onSelect!();
      }
      if (parent == items.first) expect(animeChoices, isEmpty);
    }
    expect(voiceChoices, VoiceEnhancementPreset.values);
    expect(animeChoices, Anime4kPreset.values);
  });

  test('disables both groups and suppresses every callback', () {
    final items = buildPlayerEnhancementMenuItems(
      options: const PlayerOptions.defaults().copyWith(
        voiceEnhancement: VoiceEnhancementPreset.standard,
        anime4k: Anime4kPreset.balanced,
      ),
      enabled: false,
      onVoiceChanged: (_) => fail('Called disabled voice choice'),
      onAnime4kChanged: (_) => fail('Called disabled Anime4K choice'),
    );
    for (final parent in items) {
      expect(parent.enabled, isFalse);
      expect(parent.selected, isFalse);
      expect(parent.onSelect, isNull);
      for (final child in parent.children) {
        expect(child.enabled, isFalse);
        expect(child.onSelect, isNull);
      }
    }
    expect(selectedIds(items[0]), ['voice_enhancement_standard']);
    expect(selectedIds(items[1]), ['anime4k_balanced']);
  });
}
