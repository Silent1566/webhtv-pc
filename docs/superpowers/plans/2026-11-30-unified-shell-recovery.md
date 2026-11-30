# Unified Shell and Recovery Notifications Implementation Plan

> **For agentic workers:** Use checkbox steps with bounded red/green checks. The lead owns AppShell and integration; independently assigned render/test boundaries are listed in the task book.

**Goal:** Unify normal-window shell chrome and move abnormal-exit notices to the existing in-app bottom-right notification host without losing recovery actions.

**Architecture:** AppShell owns the fixed chrome/content boundary and the one-shot projection of the pending session into ToastHost. Existing pages use their normal viewports; static backdrop art may still extend behind the shared actions. The optional recovery action strip belongs only to the Recent History page, independent of the toast lifetime.

**Tech Stack:** Flutter desktop, existing AppState/SessionRecoveryStore and ToastHost, Windows through Puro.

**Spec:** The user's selections B (notify about every detected abnormal exit) and A (always show the action row in normal/maximized windows), the same integrated chrome used by VOD, and the preserved controls and palette in [DESIGN.md](../../../DESIGN.md).

## Global Constraints

- No notification center, new dependency, persisted preference, automatic playback, or new auto-hide rule. Leave window commands, player fullscreen, Dock behavior, and the other startup warnings untouched.
- Every abnormal-exit marker detected by the existing store yields one in-app notice after the usage gate. An available playback context gets Continue; an available crash log gets a non-terminal View Log action; Ignore explicitly acknowledges recovery. Closing, timeout, and queue eviction only hide the card. Recent History retains Continue for any pending playable marker, even without a database item.
- Use stock error-notice lifetime and queue size. Do not describe the time since session open as the time of the crash or include URLs/credentials in notice text.
- No unrelated changes to existing worktree edits, source resolution, diagnostic log encoding, or playback/history persistence.

## Task 1: Lead core — shared root boundary and recovery projection

**Files:** `app.dart`, `library_pages.dart`, `toast.dart` (action data seam only), DESIGN.md. Paths are under apps/desktop-flutter/lib/ui unless stated otherwise.

- [x] Keep the shell action row in its integrated style for all destinations. Reserve the shared 64px inset once before optional startup warnings and a clipped page body; remove page-level root-underlap opt-ins. Keep static wallpaper and hero painting behind the actions and base, and preserve the Dock overlay/96px end clearance.
- [x] Publish an optional HistoryPage recoveryActions widget. Supply actionable buttons in the history page, not an app-wide banner. Reuse the existing resume-history call and crash-log dialog.
- [x] Project a pending SessionMarker to the existing toast host only once, with a finite timer; discard obsolete projections on explicit state changes. Freeze toast interfaces: AppToastAction.dismissOnPressed defaults to true, ToastCenter.show/showToast/AppToast.secondaryActions defaults to an empty List<AppToastAction>.
- [x] Retain existing behavior for a single generic toast action; no action must acknowledge a stale marker. Run the layout and notification integration tests below.

## Task 2: Toast action rendering and isolated coverage

**Files:** lib/ui/toast.dart after the lead freezes its API, test/toast_host_test.dart.

- [x] Test that secondary actions are keyboard/mouse reachable at narrow width and large text, that a non-dismissing action remains visible, and that default actions still close without calling onDismiss. Reuse existing toast fixtures.
- [x] Render the primary and secondary actions as a wrapping control group; preserve keys, timer, shape, stack, and existing error/info use cases. Run test/toast_host_test.dart.

## Task 3: Fixed shell regression and evidence

**Files:** test/shell_underlap_test.dart, test/glass_shell_test.dart, test/config_source_status_ui_test.dart as needed.

- [x] Replace obsolete root underlap expectations with the stable header/scroll boundary and no dedicated glass surface on any shell destination. Keep wallpaper layout, tail reachability, hit testing, and independent shared-glass sampling coverage.
- [x] Verify the same desktop viewport/theme with decode/no-decode and scrolled content; collect synchronized before/after evidence without writing tracked PNGs.

## Task 4: Recovery projection and notice layout coverage

**Files:** test/startup_notice_layout_test.dart, test/phase9_privacy_recovery_test.dart, lib/ui/recovery_banner.dart removal if unused.

- [x] Mount a real ToastHost around the fixture. Test markers with/without playback and logs, one notification across navigation/state changes, non-terminal log viewing, explicit Ignore, and history recovery after timeout or eviction. Preserve storage/config/bridge banner coverage.
- [x] Capture the same home/browse/recovery scenario before/after at desktop and small-window text scale. Remove only obsolete RecoveryBanner-specific widget tests once replacement behavior is asserted.

## Lead Acceptance

- [x] Run the focused Flutter test suite and dart analyze with Puro. Sequence test/build so native assets are not simultaneously opened. Review all diffs, captured panels, and docs; never start the user's application.
- [x] Build Windows Release and confirm the new data/app.so and executable in the workspace Release directory, then hand off.

## Acceptance record

- Lead acceptance: 207 targeted Flutter tests passed, 5 skipped; Dart analysis found no issues.
- Review closed real-window issues: notice focus (Alt+N), narrow-window Dock overlap, and the recovery card temporarily yielding to its crash-log dialog.
- Before/after and compact fixtures: `.local/unified-shell-recovery/`. Windows Release exited 0; `data/app.so` and runner runtime are present. No application was launched.
