# Apple HIG Refinement Implementation Plan

> For agentic workers: use subagent-driven-development within the dispatcher boundaries below. Lead owns acceptance.

**Goal:** Improve readability, accessibility and adaptive desktop interaction without replacing WebHTV PC's navigation or business workflows.
**Architecture:** Parallel changes to glass preferences, search and settings retain existing public interfaces. The user also approved scaling shared search posters and fixing two long-text primitives in a separate write boundary. Theme and documentation remain Lead-owned.
**Tech Stack:** Flutter 3.47.5 / Dart 3.13.4, widget/semantics tests and real-font PNG captures.
**Spec:** PRODUCT.md; DESIGN.md; user decisions below; Apple HIG Accessibility, Layout, Materials, Search Fields, Keyboards.

## Settled / Assumed / Ruled out / Completion
- Settled: user chose implementation preserving existing design; subsequently explicitly allowed necessary palette and visual adjustments. Preserve business workflows and navigation.
- Assumed: prioritize shared accessibility and the primary search/settings paths rather than redesigning every page. Existing desktop conventions govern controls.
- Ruled out: replacing Dock/navigation, new settings persistence or native platform bridges, player/protocol/state changes, dependency upgrades, decorative borders and branding replacement.
- Complete: concrete defects reproduced then fixed; relevant tests and analysis pass; same-scenario Before/After evidence reviewed in light/dark, narrow/large-text states; Lead independently verifies every acceptance criterion.

## Global Constraints
- Windows-first desktop, mouse and keyboard; do not apply iOS-only minimum sizes or iOS navigation indiscriminately.
- Keep existing keys, imports/public interfaces and callbacks compatible. No changes to playback, source protocols or persistence.
- Preserve borderless default styling; keyboard focus and accessibility affordances are functional, not decorative.
- Use MediaQuery/platform preferences actually exposed by Flutter. Do not pretend reduced motion is reduced transparency.
- Worktree wt/dev3 is already isolated. Preserve pre-existing untracked build_android_execution/ and build_exec/ directories. No commits, resets, cleanup, package upgrades or edits to historical evidence.
- Reproduce regression first; use smallest complete change. Do not clamp text scale to hide overflows.
- Evidence root: .superpowers/sdd/2026-12-05-apple-hig-refinement/<task>/; sources remain under their boundaries.
- Attempts: at most 3 runs per task, accumulated for this brief. Commands/read-only inspections/tests: unlimited. No per-cycle quota or banking.

## Task 1: Glass high-contrast adaptation — accepted, run 1/3
**Boundary:** lib/ui/glass_surface.dart and glass_chrome.dart under apps/desktop-flutter; dedicated test/hig_glass_accessibility_test.dart; at most 5 source/test files total, only existing glass-specific tests may fill the remaining slots. Evidence: at most 12 files in glass/.
**Pointers:** glass_surface.dart:128-165; glass_surface_test.dart:63-88,219-293; DESIGN.md:387 onward.
**Acceptance:** ordinary light/dark rendering unchanged; highContrast produces a legible opaque surface without backdrop blur/saturation or decorative rim/sheen even with explicit artistic overrides; no altered child geometry/semantics; preference updates rebuild; reduced motion and accessibleNavigation are not misrepresented as transparency flags. Inspect glass_chrome.dart for paths bypassing GlassSurface and fix only if needed for coherent in-boundary fallback.
- [x] Add focused failing tests for contrast preference and live update; capture Before with readable real fonts.
- [x] Implement minimal policy at shared glass seam, retaining constructors and normal defaults.
- [x] Run targeted and existing glass regression tests with a fresh evidence directory; capture After in matching themes, viewport, content.
- [x] Report status, exact paths/commands/results and contrast/material evidence.

## Task 2: Search adaptive layout — accepted, run 1/3
**Boundary (user-approved extension):** apps/desktop-flutter/lib/ui/search_page.dart, lib/ui/search_result_view.dart, lib/core/hot_rank_layout.dart and only necessary lib/ui/source_swap_sheet.dart adapter; plus at most 5 search/poster/hot_rank/source_swap-specific tests. At most 9 source/test files total accumulated across runs. Evidence: at most 36 evidence files total (PNG cap24 and logs/reports cap16, each accumulated; total cap also applies), including temporary evidence paths. Existing search/16PNG+5 logs and /tmp/11logs are retained; remaining RED/GREEN output goes to stdout, with at most2 planned history PNGs. Expanded during review to cover populated-history and IME/inline-scope regressions. Do not edit state, services, theme or settings/glass modules.
**Pointers:** search_page.dart:634-709,818-909,976; test/phase3_search_page_test.dart; test/p0_6b_search_capture_test.dart.
**Acceptance:** maintain input, scope, submit/cancel, hot categories/shuffle, suggestions and result behavior; no clipping/overflow at 640x720,1024x768,1440x900 and textScale 1.0/1.5/2.0; larger text grows/reflows instead of shrinking; logical keyboard order and clear field/controls labels; preserve existing keys and Dock underlap. User explicitly included the pre-existing PosterCard 1x caption clamp in scope. Remove it and reserve measured/scaled caption space in popular grid, result wall and source-swap views; retain constructor/callback/key compatibility and normal-scale density. Pure Dart core remains Flutter-free; any new data parameter is optional/backward compatible. Test actual text growth, long title/subtitle fit, minimum viewport scrollability and source-swap regressions. Core layout contract changes beyond compatible optional inputs still require hand-back.
- [x] Reproduce fixed-height header/tool row overflow with seeded offline fixtures and regression tests; capture Before.
- [x] Implement adaptive toolbar/header and adequate usable hot-content area, without new dependencies or altered data logic.
- [x] Exercise mouse submission, Enter, scope/cancel, suggestion click and category/shuffle; run existing search UI regressions.
- [x] Capture matching After and report any intentionally retained layout constraint with evidence.

## Task 3: Settings accessible controls — accepted, run 1/3
**Boundary:** apps/desktop-flutter/lib/ui/settings_layout.dart plus at most 4 settings-specific test files (dedicated test/hig_settings_accessibility_test.dart preferred). Evidence: at most 36 files in settings/, accumulated across runs: at most 30 PNGs (12 invalid harness captures explicitly excluded; valid Before/After required), and at most 6 logs/reports. Inspect one correctly backed, real-font smoke Before before generating the remaining matrix. Do not edit shared theme/glass or individual settings business pages.
**Pointers:** settings_layout.dart:100-170,242-508; existing settings/dropdown/menu tests; DESIGN.md keyboard-focus and borderless rules.
**Acceptance:** SettingsNavRow exposes a coherent actionable label/role and visible keyboard focus; SettingsDropdown preserves value/items/onChanged API and disabled items, exposes selected/expanded/disabled semantics, supports keyboard open/traverse/activate/Escape and returns focus correctly; no clipping at narrow widths and scale 2.0; normal visuals remain consistent and focus affordance is functional not decoration. Verify real defects before changing already-correct behavior.
- [x] Add focused semantics/keyboard/large-text regression tests; capture representative Before.
- [x] Make narrow fixes inside shared settings controls; retain keys, callbacks and menu contracts.
- [x] Run existing settings/menu regressions; capture same-state After including keyboard focus.
- [x] Report exact evidence and no out-of-boundary mutation.

## Task 4 — Shared long-label layouts — accepted, run 1/3
User approved adding common.dart TagChip and EmptyState overflow handling after 640×720/2× long-group tests reproduced it. Owner: hig-common. Boundary: common.dart plus at most 2 common-only tests (3 source/test files accumulated); evidence common/ at most 10 files (6 PNGs,4 logs/reports). Attempts at most3 runs accumulated; commands/reads/tests unlimited, no per-cycle quota. Preserve APIs/callbacks/semantics and normal geometry; no clamping. Reproduce then fix long labels and bounded empty-state content; all actions remain reachable, finite/unbounded constraints safe. Matched real-font Before/After required; scoped analyzer and shared-caller regression required.

## Lead Acceptance — accepted, run 1/3
- [x] Inspect final diffs and each required evidence capture, independently rerun combined risk-relevant tests and analyzer.
- [x] Check shared palette contrast against opaque surfaces; adjust only on demonstrated deficit, otherwise retain current palette.
- [x] Route all review defects to owning child; no shipping a merely documented defect.
- [x] Update DESIGN.md with actual implemented accessibility contracts and this task's verification limitations.
- [x] Deliver concise changes, test results and evidence paths; no unrequested commit or push.

**Final verification:** Lead combined19-file suite394 passed+4 capture-only skipped; scoped14-item analyzerNo issues; git diff --check clean. Three Important search review findings (inline scope width, populated-history reachability, live input/IME preservation) fixed and independently reverified. PNG evidence is widget-level; prior search font fallback and reconstructed settings baseline limitations retained in evidence ledger. Full verdict: `.superpowers/sdd/2026-12-05-apple-hig-refinement/lead-review.md`.

## Routing Decision
list_subagent_models returned deepseek-official then deepseek-official/gpt-6-astra, without a Session allowlist footer. Use that same explicit route for all implementation tasks; no claim of Session authorization.
