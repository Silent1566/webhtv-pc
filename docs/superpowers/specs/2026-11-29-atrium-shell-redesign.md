# Atrium-inspired desktop shell redesign

## User-approved direction
User: “开始完善吧，包括顶部区域也是，参考风格重新设计都可以”. This follows the recommended bottom-centered floating navigation with gentle current-icon magnification, all eight labels visible, redesigned top controls, no Dock in independent PlayerPage. The user delegated visual decisions; no further aesthetic approval round. This is a scoped shell layout/system update, not a whole-product identity replacement.

## Settled design and product boundaries
- Keep existing deep-indigo/day palette, amber selection, Chinese labels, user config wallpaper/logo priority and borderless material. Borrow Atrium continuity/precision, not code/assets or strong refraction/white rims/shadows.
- Remove production left rail. Bottom-centered floating dock contains the same ordered eight destinations: 首页 / 点播 / 直播 / 搜索 / 最近观看 / 收藏 / 追剧 / 设置. Settings has a little additional spacing, not a divider or hidden menu. All labels are persistent and current destination/update badge remain readable.
- Dock has stable item layout/hit boxes. Only hovered or keyboard-focused icon scales to1.15 and moves up3 logical px; no sibling push or label scaling. Enter/Space activate; arrow keys traverse when focused; Tab and semantics remain real buttons with selected/current state. Animations use AppMotion.fast/ease; disableAnimations/accessibleNavigation removes motion. No perpetual animation. Keep target >=48px.
- Dock is always visible on eight shell pages. It occupies one bounded material region, radius28 for its horizontal floating form, no decoration borders/elevation/rim/sheen. Use one existing GlassSurface filter at most, no item filters. Adapt to long label/text scaling/compact width with horizontal scroll if all eight cannot fit; keep clear scroll affordance and never silently omit a destination.
- Dock bottom gap16; shell reserves96px bottom content clearance, with no left rail offset. Background still reaches the whole window; page content and final rows/actions cannot be covered. Keep existing page top-inset/underlap64px contract, startup notifications and search/settings state transitions. Independent pushed PlayerPage/detail routes do not acquire a Dock.
- Header is a floating, inset, rounded control band within the existing64px shell strip. Left: user logo/current page title. Configuration and station controls retain exact current text semantics and callbacks; push remains independent and usable without a site. Long names ellipsize with full Tooltip. Right: push, actual diagnostic/error state, version if room. No invented status or feature. At compact widths prioritize actionable controls over title/version, never overflow or drop config/site/push accessibility.
- Restyle native desktop caption to recede into shared backdrop, with a clean right-side window command group. Preserve native window command behavior, drag/doubleclick/rightclick, F6 focus, fullscreen hide, Navigator identity and existing measured48px caption height/layout contract, with native command targets48×48px. Do not merge chrome across Navigator in this iteration or create a duplicate draggable overlay covering buttons.
- Keep all previous origin-panel work, active site anchor GlobalKey, duplicate/focus guards, configuration switcher, playback and diagnostics unchanged. Replace obsolete NavigationRail test assumptions with real ShellDock/accessibility/layout tests, not by hiding an offstage legacy rail or deleting functional assertions.

## Frozen interfaces before dispatch
### apps/desktop-flutter/lib/ui/shell_dock.dart
~~~dart
const double kShellDockBottomGap = 16;
const double kShellDockContentClearance = 96;
class ShellDock extends StatefulWidget {
  const ShellDock({super.key, required this.selectedIndex,
    required this.onDestinationSelected, this.updateCount = 0});
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final int updateCount;
  static const List<String> labels = ['首页','点播','直播','搜索','最近观看','收藏','追剧','设置'];
}
~~~
Implement component only; no AppState/ShellSection imports or navigation routing. Stable keys shell-dock and shell-dock-item-<index> for real item roots; semantic labels/selected states. Dock component receives finite max width from integration.

### apps/desktop-flutter/lib/ui/shell_header.dart
~~~dart
class ShellHeader extends StatelessWidget {
 const ShellHeader({super.key, required this.brandMark, required this.title,
  required this.backdrop, required this.onOpenConfig,
  required this.onOpenSitePicker, required this.sitePickerButtonKey,
  required this.onOpenPush, required this.canSelectSite, required this.version,
  this.configName, this.siteName, this.webHomeLoadError, this.diagnosticsSummary});
 final Widget brandMark;
 final String title;
 final GlassTopBarBackdrop backdrop;
 final VoidCallback onOpenConfig, onOpenSitePicker, onOpenPush;
 final GlobalKey sitePickerButtonKey;
 final bool canSelectSite;
 final String version;
 final String? configName, siteName, webHomeLoadError, diagnosticsSummary;
}
~~~
Header is presentation+callbacks only, no AppState import. Keep current config/station TextButton.icon types and exact visible strings (导入配置 / 配置：<name>, 选择站点 / 站点：<name>), tooltip strings, station GlobalKey on actual button, topbar-push and webhome-load-error keys. Header wraps one real GlassTopBar(floating:true) for compatibility with current locator/material semantics. Add optional bool floating=false to GlassTopBar only; default callers/material/top constants unaffected. Floating mode owns inset rounded bounded GlassSurface and control theme; keep64px outer size. Null/blank logo handled by existing _BrandMark passed from app.

### apps/desktop-flutter/lib/ui/app.dart integration
Export shell_dock.dart and shell_header.dart for test import convenience; keep ShellSection order. Replace _TopBar with ShellHeader mapping existing state, _BrandMark and ShellDock.labels[_section.index]. Remove production AppSideBar and its old class (no hidden legacy widget). Add bottom dock aligned center via Positioned bottom16 with horizontal>=16 inset; preserve header-hit Listener. Content extends full width and has96px reserved bottom clearance (not arbitrary page-by-page padding). Existing origin key/state/callbacks remain intact. All entry callbacks move unchanged to onDestinationSelected int→ShellSection mapping. No new prefs or automatic hiding.

## Execution topology, baseline and capture gate
Fan-out: dock component, header+caption, shell integration/visuals, and mechanical existing-test migration have disjoint file boundaries. Frozen interfaces above settle cross-worker seams. Integration child captures actual Before first, including caption/header/navigation, dark/light1280×800 and compact1024×640 (plus small480-wide stress where feasible), then sends BEFORE_READY to Lead. Dock/header/integration production edits wait for that gate; workers may write tests and inspect while waiting. Core/interface ready messages release integration compilation once components exist. Shared Flutter commands serialize through existing .local/atrium-test-tmp/flutter-tests.lock and use absolute disk-backed task temps .local/atrium-shell-temp/<task>, LD_LIBRARY_PATH existing .local/linux-build/sysroot/usr/lib/x86_64-linux-gnu; --no-pub --concurrency=1.

Earlier work is uncommitted and must be preserved. Pre-shell app.dart/desktop_window_frame.dart and prior uncommitted patch are saved under .local/atrium-shell-before; review shell delta against those snapshots, not blindly against git HEAD. No commit/push, no cleanup of unrelated build directories or /tmp. Baseline shell tests are running in Lead job bash-1697959d7f2a49fc, log .local/atrium-shell-evidence/lead/baseline.log.

## Acceptance
1. New layout is visibly bottom-navigation + floating header/caption, no production rail; all8 routes, config/site/push/user branding/diagnostics retained.
2. Matched actual shell Before/After in dark/light1280×800/1024×640 with title/window controls; after hover/focus, long names, no config, badge and large text/stress width. Readable Chinese fonts, no screenshot repainting.
3. Navigation hover transform does not move hit boxes/content; keyboard, badge, reduced motion, all routes and last-row reachability covered. Native frame commands/fullscreen/focus unchanged, site origin uses actual moved control.
4. Existing affected unit/widget/integration test SOURCES migrated coherently; relevant Flutter suites and all changed-file analysis/format pass, no weakening business assertions. Do not claim live integration_test/Windows performance without actual run.
5. Lead independently reviews final diff, tests and Before/After images, routes every concrete defect, updates DESIGN.md and relevant token sidecar only as scoped shell system change. No decoder/service/core change.
