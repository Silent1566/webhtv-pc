# Atrium Panel Interactions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development for execution with Lead acceptance. Tasks use checkbox steps.

**Goal:** Connect existing station and player panels to their invoking controls with consistent, accessible low-cost motion.
**Architecture:** Fan-out across three disjoint boundaries after freezing origin_panel.dart signatures in the spec. The shared route worker owns mechanics; shell/player workers own adapters and their tests. Callers may write concurrently but run integration tests only after the shared file is ready. Lead owns documentation and final acceptance.
**Tech Stack:** Flutter 3.47.5 / Dart 3.13.4; existing material, GlassPane, AppMotion; no new dependency.
**Spec:** docs/superpowers/specs/2026-11-29-atrium-panel-interactions.md

## Global Constraints
- Preserve native focus/modal semantics, business callbacks, locked keys/widget types, borderless material and current palette.
- No live video blur, no core/service changes, no copied Atrium source/assets, no commits/pushes.
- Export TMPDIR/TMP/TEMP to the absolute worktree .local/atrium-test-tmp directory for every Flutter/Dart test/analyze/format command; tests use --no-pub --concurrency=1.
- Baseline/diff checks precede acceptance. Each implementation task has at most 3 runs total, no banking.

## Task 1: Shared origin route and bounded popover (run 1/3)
**Boundary:** Create lib/ui/origin_panel.dart and test/origin_panel_test.dart under apps/desktop-flutter. May add test/origin_panel_visual_test.dart and .local/atrium-evidence/core artifacts; no other production/test edits.
**Pointers:** ui/glass_dialog.dart:328, ui/player_overlay.dart:34, ui/app_motion.dart:7, ui/tokens.dart:82, Flutter material/dialog.dart:267 and :1821.
**Consumes/produces:** Implement the exact three public declarations in the Spec. Callers depend on these signatures, DialogRoute inheritance and root-overlay coordinates; do not change them unilaterally.
- [x] Write behavior tests first for null/detached anchors, root-relative geometry, modal return values and theme, bounds/flip/resize, focus/Escape and reduced motion. Run and record expected RED before implementation.
- [x] Implement only route/page motion and bounded popover mechanics, reusing existing material. Avoid animating/rebuilding underlying routes. Honor viewInsets/safe area and oversized content. Native DialogRoute lifecycle handles cancellation and reverse interruption.
- [x] Verify GREEN, format/analyze changed files, inspect captures or report implementation evidence, and notify Lead when shared file exists for downstream tests.
**Required evidence:** focused RED/GREEN log paths, test counts/commands, changed-file list and diff summary, route/focus/placement cases, screenshots if produced.

## Task 2: Shell station picker adapter (run 1/3)
**Boundary:** apps/desktop-flutter/lib/ui/app.dart; test/site_picker_origin_test.dart; test/site_picker_origin_visual_test.dart; .local/atrium-evidence/station artifacts. Existing site-picker tests may be read/run but not edited without hand_back.
**Pointers:** app.dart:1165 (_openSitePicker), :1496, :1714 (_TopBar), :1983 (SitePickerDialog); test/glass_picker_rollout_test.dart:562; test/site_picker_manage_test.dart:1.
**Consumes:** frozen panelOriginRect and OriginDialogRoute declarations. TopBar passes a stable GlobalKey owned by AppShell state, attached to the actual station TextButton. Banner invocations do not fabricate a button origin.
- [x] Capture a same-scenario Before using an isolated deterministic shell fixture, preserving native themes/fonts. Test focus/current station and native modal compatibility.
- [x] Write and run failing adapter tests, then replace only the station DialogRoute with OriginDialogRoute, preserving captured themes/barrier/traversal and all callbacks. Guard repeated opens and release guard in finally. No changes to configuration-switcher behavior.
- [x] Test keyboard opening/dismiss, focus return, quick reopen, unavailable state, narrow viewport/large text and station filtering/sorting/blocking regressions. Capture dark/light After at the same size, and run relevant tests/analyze after Task 1 is ready.
**Required evidence:** Before/After paths with viewport/theme, RED/GREEN logs, actual shell adapter checks, existing picker regression results and diff summary.

## Task 3: Player episode/subtitle/speed adapters (run 1/3)
**Boundary:** apps/desktop-flutter/lib/ui/player_page.dart, player_subtitle_menu.dart, player_overlay.dart; test/player_origin_interactions_test.dart, test/player_origin_visual_test.dart; .local/atrium-evidence/player artifacts. Do not edit episode/queue/core/controller implementations or existing tests; hand_back if required.
**Pointers:** player_page.dart:6153, :6430, :6475, :6645; player_subtitle_menu.dart:153; player_overlay.dart:34 and :87; test/support/player_page_harness.dart; test/full_glass_player_test.dart:1; test/player_queue_test.dart:1.
**Consumes:** frozen origin-panel declarations. Stable GlobalKeys identify actual episode/queue and subtitle controls, in root-overlay coordinates. Subtitle button path explicitly opts into anchored popover; toast/non-button path keeps sheet fallback. Keep _showSubtitleMenu zero-argument fallback usable and preserve exact tooltips.
- [x] Capture actual-player fixture Before for episode and subtitle, dark/light. Write behavior tests and record expected RED before production edits.
- [x] Route episode and queue dialogs through OriginDialogRoute, preserving Dialog/keys, preview-only line chips and flag/index callbacks. Prevent duplicate open routes. Wire subtitle button to bounded showOriginGlassPanel, leaving callback branches, offset state and secondary-subtitle logic untouched.
- [x] Keep PlayerGlassDropdown public API and anchored menu semantics; use existing AppMotion timing/reduced-motion for speed menu. Do not change rates/current selected state/disabled behavior. No added blur filters.
- [x] Verify native keyboard focus/dismiss/reopen, underlying playback bounds, no extra playback commands, subtitle/queue semantics, narrow and large-text bounds. Capture same-scenario After and run focused existing player regressions/analyze after Task 1 is ready.
**Required evidence:** RED/GREEN commands/logs/counts; actual-player Before/After paths and viewport/theme; no-filter/video geometry proof; existing regressions and diff summary.

## Lead acceptance and hand-off (run 0)
- [x] Review each final diff against Scope, Interfaces and Acceptance; re-dispatch discovered defects inside original boundaries.
- [x] Run combined new tests and affected picker/player/motion/glass regressions with disk-backed temp storage, plus analyze changed files.
- [x] Inspect paired images in matching dark/light scenarios, including compact and enlarged text checks; reject overflow or unreadable/floating effects.
- [x] Update DESIGN.md with actual interaction rules, record routed risks and delivery state. No build/package/commit unless requested.
