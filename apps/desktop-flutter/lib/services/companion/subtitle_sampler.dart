import 'dart:typed_data';

/// Filters bottom-strip Gray8 frames before local subtitle OCR.
///
/// A frame is eligible when it contains a sparse bright glyph, and it is
/// either the first eligible frame or visibly different from the last frame
/// accepted for OCR. Playback positions are kept at least 1200 ms apart.
class SubtitleSampler {
  static const int _minimumIntervalMs = 1200;
  static const int _minimumWidth = 320;
  static const int _maximumWidth = 1280;
  static const int _minimumHeight = 24;
  static const int _maximumHeight = 288;
  static const int _minimumChangedPixelsDivisor = 500;
  static const int _brightThreshold = 180;
  static const int _darkThreshold = 150;

  Uint8List? _lastAccepted;
  int _lastWidth = 0;
  int _lastHeight = 0;
  int? _lastPositionMs;

  /// Returns true when [gray] contains a new OCR-worthy subtitle frame.
  ///
  /// The supplied buffer is retained by reference after acceptance; callers
  /// should provide a fresh frame buffer for each sample.
  bool accept(int width, Uint8List gray, int positionMs) {
    if (width < _minimumWidth || width > _maximumWidth || gray.isEmpty ||
        gray.length % width != 0) {
      return false;
    }
    final height = gray.length ~/ width;
    if (height < _minimumHeight || height > _maximumHeight) return false;

    final previousPosition = _lastPositionMs;
    if (previousPosition != null && positionMs < previousPosition) {
      reset();
    } else if (previousPosition != null &&
        positionMs - previousPosition < _minimumIntervalMs) {
      return false;
    }

    final pixelCount = gray.length;
    var brightPixels = 0;
    var changedPixels = 0;
    final previous = _lastAccepted;
    final comparable = previous != null && width == _lastWidth &&
        height == _lastHeight && previous.length == pixelCount;
    for (var i = 0; i < pixelCount; i++) {
      final value = gray[i];
      if (value >= _brightThreshold) brightPixels++;
      if (comparable) {
        final oldValue = previous[i];
        if ((oldValue < _darkThreshold && value >= _brightThreshold) ||
            (oldValue >= _brightThreshold && value < _darkThreshold)) {
          changedPixels++;
        }
      }
    }

    // Uniform light/dark planes are not useful OCR frames. Sparse white text
    // remains eligible, including on the very first sample.
    if (brightPixels < (pixelCount + _minimumChangedPixelsDivisor - 1) ~/
            _minimumChangedPixelsDivisor ||
        brightPixels * 2 > pixelCount) {
      return false;
    }
    if (comparable && changedPixels * _minimumChangedPixelsDivisor < pixelCount) {
      return false;
    }

    _lastAccepted = gray;
    _lastWidth = width;
    _lastHeight = height;
    _lastPositionMs = positionMs;
    return true;
  }

  /// Clears image and playback cadence history.
  void reset() {
    _lastAccepted = null;
    _lastWidth = 0;
    _lastHeight = 0;
    _lastPositionMs = null;
  }
}