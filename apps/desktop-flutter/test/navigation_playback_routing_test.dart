import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/navigation_playback.dart';

void main() {
  test('source-aware navigation sources resolve to search', () {
    expect(
      effectiveNavigationPlaybackMode(
        NavigationPlaybackMode.sourceAware,
        isNavigationSource: true,
      ),
      NavigationPlaybackMode.search,
    );
  });

  test('non-navigation sources retain every explicit mode', () {
    for (final mode in NavigationPlaybackMode.values) {
      expect(
        effectiveNavigationPlaybackMode(mode, isNavigationSource: false),
        mode,
      );
    }
  });

  test('explicit automatic manual and search modes are not remapped', () {
    for (final mode in [
      NavigationPlaybackMode.autoPlay,
      NavigationPlaybackMode.legacy,
      NavigationPlaybackMode.search,
    ]) {
      expect(
        effectiveNavigationPlaybackMode(mode, isNavigationSource: true),
        mode,
      );
    }
  });
}
