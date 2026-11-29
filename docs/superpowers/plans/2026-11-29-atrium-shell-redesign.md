# Atrium Shell Dock and Header Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: subagent-driven-development; Lead owns integrated acceptance. Checkbox tasks are run-count tracked in the ledger.

**Goal:** Redesign desktop shell chrome as bottom-centered floating dock plus cohesive header/caption while preserving existing workflows.
**Architecture:** Four disjoint implementation tasks consume the fixed interfaces in the approved spec. Integration captures actual Before and releases the production-edit gate. Native fixture/test runs are serialized, implementation writes remain parallel. No shared active write boundaries.
**Tech Stack:** Flutter3.47.5/Dart3.13.4, existing GlassSurface/AppMotion/window_manager, no dependency.
**Spec:** docs/superpowers/specs/2026-11-29-atrium-shell-redesign.md

## Global Constraints
- User delegated shell visual design, not functionality changes. Preserve all8 destinations, current business callbacks, source logo/wallpaper, previous origin panels and borderless palette.
- No production NavigationRail/offstage legacy controls. Native frame/keyboard/fullscreen semantics unchanged. Keep64px header contract,96px bottom clearance.
- All Flutter/Dart commands use absolute disk TMPDIR/TMP/TEMP, existing local mpv LD_LIBRARY_PATH, shared flock lock and tests --no-pub --concurrency=1. Do not use /tmp, install packages or modify SDK.
- Wait for BEFORE_READY before production edits, and component file-ready before integration test compilation. No polling; notify Lead with gates/findings.
- No commits/pushes. Previous uncommitted work and unrelated build dirs are not disposable. At most3 runs per task, accumulated across continuations.

## Task 1: Bottom floating dock component (run 1/3)
Boundary: new apps/desktop-flutter/lib/ui/shell_dock.dart and test/shell_dock_test.dart; .local/atrium-shell-evidence/dock and task-1-report.md in task ledger dir.
Pointers: app.dart:1893 current8 destinations; ui/tokens.dart:82 motion; ui/glass_surface.dart; ui/app_motion.dart:7 reducedMotionOf.
Consumes/produces exact ShellDock and constants in spec; no app imports. UI edits require craft-floor read. Before gate required.
- [x] Write failing tests for ordered8 destinations/selected state/badge, actual key targets, callback/keyboard and pointer hover; observe RED.
- [x] Implement stable geometry with single bounded floating surface, labels persistent, active/focus icon1.15/up3px feedback only; text-scale/compact scroll behavior and reduced-motion path.
- [x] Run GREEN, actual hover/focus bounds assertions, semantics, format/analyze; notify FILE_READY immediately when frozen interface usable; report evidence.

## Task 2: Floating header and native caption restyle (run 1/3)
Boundary: new lib/ui/shell_header.dart; lib/ui/glass_chrome.dart (GlassTopBar floating flag/branch only, leave shared underlap/motion unchanged); lib/ui/desktop_window_frame.dart; new test/shell_header_test.dart; existing test/desktop_window_frame_test.dart. Paths under apps/desktop-flutter. .local/atrium-shell-evidence/header and task-2-report.md.
Pointers: app.dart:1735 existing _TopBar; glass_chrome.dart:45 GlassTopBar; desktop_window_frame.dart:163 _buildCaption; desktop_window_frame_test.dart:83 commands and :115 drag.
Consumes/produces exact ShellHeader props and GlassTopBar(floating:false default) contract; no AppState. Frame public interface unchanged.
- [x] Write RED header tests for new page/brand hierarchy, stable actual station anchor, config/site/push callbacks/text/disabled/error/diagnostics, long names/480 width/text scaling. Preserve native-frame behavioral tests.
- [x] After BEFORE_READY implement floating inset header and quieter native caption/window-command group. No merge across Navigator, no command/body geometry change.
- [x] Notify FILE_READY; verify theme/contrast/hover/keyboard and no remount/fullscreen/drag/F6 regressions, GREEN + format/analyze and relevant actual rendered captures.

## Task 3: Shell integration and actual visual evidence (run 1/3)
Boundary: lib/ui/app.dart; new test/shell_dock_layout_test.dart, test/shell_redesign_visual_test.dart. Paths under apps/desktop-flutter. .local/atrium-shell-evidence/integration and task-3-report.md. Existing tests read/run only.
Pointers: app.dart:1416 row layout, :1510 topbar, :1735 old header, :1893 rail; existing test/site_picker_origin_visual_test.dart fixture/font; desktop_window_frame.dart.
Consumes frozen dock/header APIs; export both from app.dart, remove legacy classes after integration. Keep all prior origin route/guards and callbacks. Main responsibility is full-width content+96px clearance with64px top underlap untouched.
- [x] FIRST create capture fixture using actual AppShell+DesktopWindowFrame, deterministic local data and fonts. Capture BEFORE dark/light1280×800 and1024×640, write metadata, send BEFORE_READY before any production edit. Do not silently recreate old UI after changing source.
- [x] Write RED layout/keyboard/navigation/footer-reachability tests then consume file-ready dock/header interfaces. Replace left rail with positioned dock and floating header; preserve notice/boundary/following/search/settings state, actual station GlobalKey and player route separation.
- [x] Verify all8 entry callbacks, no left offset, no last-row obstruction, root/dialog/native frame stable, site origin geometry and reduced motion. Capture matching AFTER plus hover/compact/long-name/empty/large-text states. Format/analyze and report any out-of-boundary test migration need to Lead.

## Task 4: Existing navigation contract test migration (run 1/3)
Boundary: only17 existing Dart test/integration files listed in the task brief (exact list from source rg); no production/new worker tests. .local/atrium-shell-evidence/migration and task-4-report.md.
Consumes ShellDock exported by app.dart, selectedIndex/int callback and labels. GlassTopBar remains discoverable64px. Caption tests owned Task2, new integration tests owned Task3.
- [x] Read existing contracts and replace obsolete AppSideBar/NavigationRail/76px-left assumptions with meaningful dock ordering/bottom geometry/keyboard/badge/no-occlusion assertions. Keep standalone synthetic settings fixture consistent; do not delete behavioral asserts or add skips.
- [x] Tests can be prepared while production waits; no mutation before Lead baseline result/gate. After FILE_READY compile/run affected suites, fix every in-boundary callsite/type, including integration_test sources. Source analyze integration tests without claiming native integration run.
- [x] Report before/after test counts, any real production issue with failing evidence, full edited-file list and final analyze/format. No production fix by this task.

## Task 5: Lead acceptance (run0)
- [x] Independently inspect complete shell delta against saved pre-redesign source and previous uncommitted patch; keep prior player/origin work.
- [x] Run all changed/new component/shell/affected regressions plus prior224-risk relevant tests as appropriate; analyze/format changed files. No known finding deferred.
- [x] Inspect actual paired root captures and hover/focus/stress states. Independent read-only finish review on settled source and required captures.
- [x] Merge shell layout/material/motion rules into DESIGN.md and scoped .impeccable/design.json if actual token structure requires it; archive selected images/verification with provenance. Deliver paths/test evidence and native/GPU limits, no build/commit unless requested.
