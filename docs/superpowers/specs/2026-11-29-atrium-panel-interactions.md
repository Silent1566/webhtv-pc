# Atrium-inspired panel interactions

## Approved scope
The user approved starting the first iteration after the reference assessment. Refine existing station selection and player episode, queue, speed and subtitle-track interactions. Preserve the deep-indigo/amber identity, borderless surfaces, content density and all playback/business behavior. This is refinement, not a new visual world.

## Interaction contract
- Capture the invoking control rectangle in root-Navigator overlay coordinates before presenting a panel. Missing, detached or not-laid-out anchors return null and use the current safe fallback.
- Large station/episode/queue dialogs retain readable dimensions and responsive layout. They animate from the trigger direction without moving or scaling the underlying video, or turning the episode grid into a tiny menu.
- The subtitle-track panel uses a bounded, scrollable popover near its invoking control, flipped/clamped to safe viewport bounds. A toast/non-button invocation uses the existing bottom sheet fallback. Other subtitle workflows are unchanged.
- Speed stays an anchored menu. Selected/disabled states, keyboard activation and consistent fast feedback remain clear. Rates and playback commands are unchanged.
- Origin-aware panels enter with AppMotion.base (200 ms), leave with AppMotion.fast (120 ms), using AppMotion.ease. The existing native speed menu uses AppMotion.fast (120 ms) in both directions: Flutter 3.47.5 PopupMenuRoute ignores AnimationStyle.reverseDuration, and preserving native keyboard/selection behavior takes precedence over adding a custom route. Reduced motion removes spatial movement and route delay. No persistent animation, bouncing lists, or new dependency.
- Preserve native modal behavior: captured inherited theme, root Navigator, outside-dismiss, Escape/back, closed-loop focus traversal, return values and restoration of focus to the initiating control. Rapid repeated activation must not create duplicate routes.
- Resize, view/keyboard insets, long lists, large text, absent anchors and detached anchors remain safe. Dispose transient controllers; all functionality is available without hover.

## Frozen shared interface
File: apps/desktop-flutter/lib/ui/origin_panel.dart

~~~dart
Rect? panelOriginRect(BuildContext context, GlobalKey anchorKey);

class OriginDialogRoute<T> extends DialogRoute<T> {
  OriginDialogRoute({
    required BuildContext context,
    required WidgetBuilder builder,
    Rect? origin,
    CapturedThemes? themes,
    Color? barrierColor,
    bool barrierDismissible = true,
    String? barrierLabel,
    RouteSettings? settings,
    TraversalEdgeBehavior traversalEdgeBehavior = TraversalEdgeBehavior.closedLoop,
    bool? requestFocus,
  });
}

Future<T?> showOriginGlassPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Rect? origin,
  double maxWidth = 480,
  bool blurBackdrop = false,
  Color? barrierColor,
});
~~~

OriginDialogRoute is a real DialogRoute subtype for existing theme/modal compatibility. It animates only the route page subtree, with stable final dimensions and unchanged builder widget types. panelOriginRect uses the root Navigator overlay and rejects invalid geometry. showOriginGlassPanel owns one bounded Dialog/GlassPane/transparent Material frame; its builder supplies ordinary content, not another Dialog. Prefer below a top trigger and above a bottom trigger, flipping/clamping within current safe bounds. Respect captured local theme, DialogTheme barrier overrides and explicit barrierColor (highest priority); default to existing glassBarrierColor.

## Material and behavior constraints
Use existing GlassSurface/GlassPane/tokens. Video overlays must set blurBackdrop:false: no BackdropFilter/ImageFiltered on video. No new colors, elevation, decorative borders/rim/sheen, per-item blur or animation of underlying player geometry. Preserve keys and widget types locked by tests, station filtering/sorting/blocking, episode preview versus playback, selected flag/index, queue behavior, primary/secondary subtitle and offset logic, persistence and error text. No core/service/network changes. Copy no Atrium code or assets.

## Acceptance
1. Real station, player episode/queue and subtitle-track triggers use the interface; non-button paths retain safe fallback.
2. Tests cover real placement/viewport bounds, open-close-reopen, dismiss/return values, keyboard/focus restoration, inherited theme/root Navigator, reduced motion and no duplicate routes.
3. Existing affected tests stay green; no playback or video-sampling regression.
4. Same-scenario Before/After images for station, episode and subtitle in dark/light themes, with compact viewport checks. If reliable Before is unavailable, supply After and explain why.
5. Changed Dart analyzes cleanly. Lead reviews the complete diff, reruns risk-relevant tests and inspects captures.

## Sources
- Atrium official README and docs/DESIGN.md: https://github.com/wynter-yaxley/atrium-desktop
- Local PRODUCT.md, DESIGN.md Glass section and apps/desktop-flutter/lib/ui/app_motion.dart.

## Environment and decisions
- Existing isolated worktree: wt/dev3, base 0eb172a64a2a80457461caf2e2f85a0f7463e1b9.
- Flutter: .local/linux-build/flutter/bin/flutter (3.47.5), Dart 3.13.4.
- /tmp tmpfs was full. All Flutter/Dart commands must export TMPDIR/TMP/TEMP to an absolute directory under .local/atrium-test-tmp on disk.
- Do not delete DSH snapshots, pre-existing build_android_execution/build_exec or unrelated files; no commits/pushes.
