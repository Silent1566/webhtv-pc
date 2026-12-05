import 'package:flutter/material.dart';

import '../core/navigation_playback.dart';
import '../core/navigation_playback_target.dart';
import '../core/protocol.dart';
import '../core/spider_account.dart';
import '../state/app_state.dart';
import 'browse_pages.dart';
import 'search_page.dart';

/// Compatibility entry; matching now belongs to the ordinary detail page.
class NavigationPlaybackPage extends StatelessWidget {
  const NavigationPlaybackPage({
    super.key,
    required this.state,
    required this.target,
    this.originSite,
  });

  final AppState state;
  final NavigationPlaybackTarget target;
  final Site? originSite;

  @override
  Widget build(BuildContext context) {
    final origin =
        originSite ??
        (target.vod.vodId.trim().isNotEmpty ? state.selectedSite : null);
    final mode = effectiveNavigationPlaybackMode(
      state.navigationPlaybackSettings.mode,
      isNavigationSource:
          origin?.indexs == 1 &&
          !target.vod.isFolder &&
          target.vod.vodTag != 'action' &&
          SpiderAccountAction.fromVod(target.vod) == null,
    );
    return mode == NavigationPlaybackMode.search
        ? SearchRoutePage(
            child: SearchPage(
              state: state,
              initialKeyword: target.vod.vodName,
              navigationTarget: target,
              identityHint: target.identity,
              resumeSeed: target.resumeSeed,
            ),
          )
        : DetailPage(
            state: state,
            vod: target.vod,
            siteOverride: originSite,
            navigationTarget: target,
          );
  }
}
