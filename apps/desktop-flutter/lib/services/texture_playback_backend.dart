import 'dart:ui' show Size;

import 'package:flutter/foundation.dart' show ValueListenable;

import '../core/player_options.dart';

abstract interface class TexturePlaybackBackend {
  ValueListenable<int?> get textureId;
  ValueListenable<Size?> get videoSize;

  Future<void> applyOptions(PlayerOptions options);
  Future<void> setSubtitleOffset(int milliseconds);
  Future<void> setAudioOffset(int milliseconds);
}
