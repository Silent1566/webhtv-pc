# Navigation Source Quality Implementation Plan

> **For agentic workers:** follow the dispatcher Hybrid topology and TDD; implementation tasks use independent acceptance.

**Goal:** replace user timeout control with bounded reliable source collection and episode completeness priority.
**Architecture:** Lead froze settings/target/quality interfaces, delegated the orthogonal settings adapter, and implemented the coupled session/state/detail chain. Quality is pure; session alone owns accepted candidates, quota and cancellation.
**Tech Stack:** Dart/Flutter desktop, existing request cancellation and atomic UI preferences.
**Spec:** ../specs/2026-12-03-navigation-source-quality-design.md

## Global Constraints

- Initial implementation preserved preexisting dirty work and performed no commits, pushes, build/install or user-data changes.
- Delivery follow-up: the user explicitly authorized commit/push, merging the latest beta into the work branch, a Chinese PR targeting beta, and repair of related CI failures. Preserve local artifacts and user data; do not force-push or merge the PR directly.
- Existing source eligibility and exact episode identity checks remain unchanged.
- Each delegated brief has at most 3 runs total; commands/test runs unlimited within scope.
- Baseline: .local/navigation-quality-v3/baseline.

## Task 1: Freeze model and pure quality seam (Lead-Core, run 1/3)

Files: lib/core/navigation_playback.dart, lib/core/navigation_playback_target.dart, new lib/core/navigation_source_quality.dart; settings and quality tests (apps/desktop-flutter-relative).

- [x] RED settings migration test: the legacy seconds value is ignored, new defaults persist as 3/true/80, and saved JSON no longer carries the removed timeout key.
- [x] Immutable normalized model (1–20 count, 1–100 percent), immutable expected counts snapshot, and pure completeness + metadata functions.
- [x] RED/GREEN: 3/10=.3, 8/10=.8, duplicate episode numbers, ancillary clips, one best single line, unknown season/movie, exact quality boundary.
- [x] RED/GREEN metadata: TMDB last-aired metadata takes precedence, complete known air dates derive count, incomplete/unknown falls back to seasonal total.

## Task 2: Session and detail chain (Lead-Core, run 1/3)

Files: lib/services/navigation_playback_session.dart, lib/state/navigation_playback_state.dart, lib/ui/browse_pages.dart; session/state/flow tests.

- [x] RED: exactly three accepted sources cancel in-flight/queued work; empty result does not take a slot; one site key counts only once.
- [x] RED/GREEN: below-threshold work is hidden; once exhausted, best completeness backups fill remaining slots in stable tie order.
- [x] Quota stop remains normal completion and distinct from user cancellation; late responses are ignored; retain bounded dispatch and per-source 15-second internal deadline.
- [x] Wait for the existing detail future before background collection; use owned same-work metadata where ready (up to three seconds before falling back without a count).
- [x] Default-card playback waits for a qualifying exact episode or for collection exhaustion, then chooses the best backup; hand-selected lines bypass the preference.
- [x] Verify config/route ownership, disposal, empty toast, unknown-season, ordinary source and manual intent cancellation.

## Task 3: Settings adapter (delegated, nav-quality-settings run 1/3)

Files: lib/ui/navigation_playback_settings_page.dart, lib/services/ui_preferences_store.dart; settings-page, persistence and visual tests.

- [x] Wide-dark and narrow-light Before captures from the saved fixture baseline.
- [x] Actual RED: stale peer ordinary writes retained removed keys; save-error path retained old key (5 passing/3 expected failing) before sanitization.
- [x] Replace the timeout control with bounded source count, independent completeness toggle and threshold; preserve source-scope, focus, drafts/errors, save-failure retry and current-disk peer updates.
- [x] Focused widget/persistence/visual suite: 37 passed (27 widget +8 persistence +2 paired viewport/theme visual scenarios), exit 0.
- [x] Wide-dark (1280×900) and narrow-light (600×900) paired same-scenario After captures reviewed; the narrow page remains scrollable, no overflow.

## Task 4: Lead acceptance (initial feature Lead 1/3; read-only reviewer 1/3)

- [x] Independent reviewer examined core delta and reported no confirmed production finding. Reviewer saw then-pending flow scroll failures; Lead corrected the fixture context and reran the full flow suite successfully.
- [x] Lead inspected scoped diffs and pre-change snapshots, including quota, quality, manual playback, metadata ownership, timeout removal and persistence migration.
- [x] Focused scoring/matching/session tests plus the risk-focused 26-file regression set: **372 tests passed**, exit 0, .tools/navigation-quality-v3-broad-tests-final.log.
- [x] Strict complete desktop source/test static analysis: dart analyze --fatal-infos lib test → **No issues found**, .tools/navigation-quality-v3-acceptance-analyze-final.log.
- [x] git diff --check and explicit trailing-whitespace scans on new source/spec/plan files pass.
- [x] No unresolved review defect. No release build, package install, Windows run, third-party playback, commit, user-settings/database modification or external handoff performed.

## Follow-up: target-episode season gate (Lead 1/3; reviewer 2/3 accepted)

- [x] Live log proves three sources returned reliable work candidates but all failed exact target-set matching (25 other misses and one timeout); the source cap and a single slow source are not the immediate cause.
- [x] Existing same-title, redacted feed replay reproduced the relevant shape: numbered episode labels with no season signals; strict S1E1 matcher returned no match. The replay predates this live scan; its providers are not claimed to be the same keys from that scan.
- [x] User approved a narrow exception: infer season only when reliable work metadata establishes exactly one positive regular season. Explicit source conflict, multiple/unknown season and unproven progress remain rejected.
- [x] Actual RED/GREEN exact matching, unknown-/multi-season rejection, explicit conflict, source completeness, no-progress-migration, and detail default-card flow where feeds omit season labels.
- [x] Initial focused matching/quality/session/detail suite: 77 passed, exit 0, .tools/navigation-unique-season-core-flow.log.
- [x] Progress RED caught an inferred destination accepting a known S1 seed; require new source explicit season before migration.
- [x] Review P1: last-aired-only or a filtered per-season count is not season inventory proof. New immutable knownRegularSeasonNumbers comes only from raw TMDB detail.seasons, including 0/unknown-count regular seasons; absent inventory remains absent.
- [x] Source-wide explicit conflict regression: [01, S02E02] cannot infer the missing first episode as S1; fallback is disabled if any explicit episode season contradicts the sole target season.
- [x] Current matching/quality/detail subset: 63 passed, exit0, .tools/navigation-season-conflict-green.log; risk suite restarted on this final delta.
- [x] Final navigation/player/source-swap suite after inventory/progress/conflict safeguards: **293 passed**, exit0, .tools/navigation-seasonal-acceptance-final2-tests.log.
- [x] Full strict analyzer after inventory/progress/conflict safeguards: **No issues found**, exit0, .tools/navigation-seasonal-acceptance-final2-analyze.log.
- [x] Independent follow-up re-review accepted: raw detail.seasons inventory includes zero/unknown-count seasons, last-air-only cannot prove a single season; destination-season progress and mixed-line-season guards intact. Reviewer independently passed63 matching/quality/detail tests without code edits. No remaining in-scope finding.
## Delivery follow-up: beta PR

- [x] User authorized commit/push, merge latest beta into the work branch, a Chinese PR targeting beta, and repair of related CI failures; no direct PR merge or force push.
- [x] Read-only delivery review found no verified source defect; generated build_exec/build_android_execution directories are excluded by explicit staging and path checks.
- [x] Full contract RED found five collection-for AppPaths override maps not accepted by the documented four-key isolation gate. Replaced only those maps with explicit keys, preserving values/assertions: 11 path tests and the complete 199-test contract suite passed (33 platform/environment skips), exit0.
- [x] Formal detail tests reproduced stale swap-only assertions; updated to the approved default automatic line, click-only playback and retained legacy/manual behavior. Stronger tests then exposed a real missing-default-line render condition when external lines were empty. Lead reproduced RED and removed only that extra condition; source analyzer is clean.
- [x] Executed the complete formal Flutter inventory (749 files): main partition 747 files reported 10733 passed / 53 configured skips / 10 failures; two complete detail files independently passed 45. All ten main failures were obsolete default-mode assertions in three files: preserved the manual-navigation suite by explicitly selecting legacy mode (12 passed), and verified click-only default-line/background-search semantics in the other two files (27 passed). No formal tests omitted; ignored local audit files remain untouched.
- [x] Lead accepted final detail diff and 1280×800 dark After screenshot for the additive default line (no reliable Before), independently ran both full detail files (45 passed) and strict lib/test analysis (No issues found). Test-generated changes to 19 preexisting tracked screenshot fixtures restored without committing them.
- [x] Final Lead rerun of every modified test file: 317 passed, exit0 (.tools/navigation-delivery-scoped-tests.log); strict lib/test analysis No issues found and all 11 path-isolation tests passed.
- [x] Feature commit 9c98f57; merged latest origin/beta (35bdfba) without conflicts into b1f2813. Existing beta long-review/backdrop changes preserved; no workflow changes or generated artifacts in the PR delta.
- [x] Merged-tree Lead acceptance: 418 regression tests passed / 1 configured skip; strict lib/test analysis No issues found; all 199 contract tests passed with 33 configured skips, exit0. Logs: .tools/navigation-merged-tests.log, .tools/navigation-merged-analyze.log, .tools/navigation-merged-contract-tests.log.
- [ ] Push Chinese PR targeting beta and accept related Windows/Linux CI results; no direct PR merge or release.

## Verification commands

From apps/desktop-flutter: TMPDIR=/var/tmp LD_LIBRARY_PATH="$PWD/../../.local/libmpv-full/usr/lib/x86_64-linux-gnu" ../../.tools/flutter/bin/flutter test --no-pub --concurrency=1 --reporter=expanded <focused paths>; ../../.tools/flutter/bin/dart analyze --fatal-infos lib test.

Regression log paths are session-scoped local evidence. The latest **293-test** suite supersedes the earlier follow-up 77/288/289-test runs and includes the reviewer’s overlapping63-test subset; do not add these counts. Initial 372-test feature suite predates the follow-up. No user-data writes, network probes against the three reported current sources, build/package install, commit or Windows/native-player validation performed for this repair.
