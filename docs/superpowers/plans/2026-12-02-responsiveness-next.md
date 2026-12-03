# Responsiveness Next Implementation Plan

> **For agentic workers:** Use subagent-driven-development task-by-task. The Lead owns tests/builds/acceptance; standing dispatcher limits override skill defaults.

**Goal:** Reduce verified redundant detail rendering/metadata work and Home cache work, and correct EPG cache validity without changing visible behavior.
**Architecture:** Fan-out across four disjoint write scopes: full native diagnostic harness; detail UI/TMDB projections; Home image export/cache transaction; EPG cache pipeline. Every production scope is frozen until the Lead verifies its RED and relevant Before baseline. No broad AppState event-contract redesign.
**Tech Stack:** Flutter 3.47.5 / Dart 3.13.4, Windows x64, Puro environment webhtv.
**Spec:** docs/superpowers/evidence/2026-12-02-responsiveness-followup-audit.md:17-40 plus current user request to begin optimization; prior audit restrictions applied to that read-only task only.

## Global Constraints
- Preserve accumulated uncommitted work on dev1 HEAD 78b97747db849ca79519c1c6638885fe52d6a59b; no reset, commit, push, or dependency changes.
- Preserve layout, copy, colors, typography, sorting/grouping, history/continue-play, ratings null safety and immutable snapshot, source identity, overrides, error toast, favorites/followings, settings, visibility/cancellation semantics.
- Do not read/write user credentials/config/database or start real remote site traffic. Use isolated local fixtures. Preserve beta process and all other worktree outputs.
- Only Lead runs Flutter test/analyze/drive/build, serially, using puro -e webhtv; TEMP/TMP point to .local/tmp-nuget for native builds. Children may inspect/run non-Flutter checks only.
- Windows Profile means flutter drive --profile -d windows, not flutter test. Record actual viewport/DPR/theme/mode/workload; use same fixture Before/After and an uninstrumented control. Never retain per-window CPU function tables.
- No approval requests; settled reversible scope executes directly. Open out-of-boundary decisions are reported to Lead.
- Attempts per brief: at most 3 runs total, cumulative; phase-gate continuations within one run are not new dispatches. Child test/build commands: 0 total. Other read-only/non-Flutter verification commands: unlimited. No child subagents.

## Task 1: Native full-detail feedback loop (diagnostic only)
**Goal:** Produce a repeatable full-UI Windows Profile Before/After loop covering real AppShell/Home history-to-DetailPage entry, real TMDB/external metadata images/credits/comments/recommendations, source content completion and unrelated notifications.
**Pointers:** integration_test/.local/detail_render_profile_test.dart:49-56,306-350,445-475,587-633; integration_test/.local/settings_entry_profile_test.dart; lib/ui/app.dart; lib/ui/browse_pages.dart:1631-1648,2028-2085,2202-2215,4091-4514; test/support/detail_test_seams.dart.
**Boundary:** Writes only integration_test/.local/detail_full_ui_profile_test.dart and .local/perf-followup/summarize-detail-full-ui.mjs plus own report .superpowers/sdd/2026-12-02-responsiveness-next/task-1-report.md. Read-only access to desktop lib/test/integration_test and referenced project docs; no other file edits. All paths beginning lib/test/integration_test are under apps/desktop-flutter.
**Limits:** attempts: at most 3 runs, cumulative; edited files: at most 3, cumulative; Flutter commands: 0, cumulative; other commands/test checks: unlimited; no per-cycle quota.
**Constraints:** Reuse proven driver/report/capture patterns; real AppShell and DetailPage, real isolated AppState/TMDB services where possible; deterministic local HTTP/fixtures and no external network; honest gaps where seams substitute runtime/bootstrap; no production hooks. Hold production edits until Before is complete. Native timing per-frame and bounded exclusive Timeline aggregation; no sums of inclusive nested times; CPU snapshots off or a single bounded aggregate capture after control windows. Restore timers/views/profiler flags and dispose clients/state/server. Use 30/120 episodes and metadata-rich workload; first plus three warmed entries. Include content arrival, semantically equal map replacement, genuine metadata change, unrelated state notifications, selected-theme change, and scrolling to metadata sections. Save same-scenario screenshots at top and lower sections. Native stdout stays bounded.
**Acceptance:** Compile/run native Profile successfully; real controls visible; actual native frame IDs/timings and before screenshots emitted; no diagnostic-induced huge memory retention; meaningful counters or exclusive hotspots for the proposed detail change. If 103-121ms real-site shell cannot be reproduced, report mismatch, never claim all real lag explained. Frozen diagnostic source before Lead runs. After run summarizes same windows and instrumentation overhead.
**Evidence:** source diff, fixture isolation/coverage checklist, exact driver command, bounded raw JSON path/schema/window count/screenshots, supported-vs-not-reproduced verdict. Lead executes native jobs.
- [x] Prepare/freeze harness, Lead verifies native Before, freeze fixture, later run same After and review.

## Task 2: Detail projection/metadata reuse
**Goal:** Lock redundant conversion/full rebuild/resolve behavior in real-page tests, then apply the smallest complete module-local fix supported by Before evidence.
**Pointers:** lib/ui/browse_pages.dart:1631-1648,2028-2085,2202-2262,4091-4514; lib/state/tmdb_state.dart:354-369; lib/ui/detail_episode_projection.dart; test/source_detail_meta_test.dart; test/detail_header_rating_lifecycle_test.dart; test/detail_build_work_test.dart.
**Boundary:** Write lib/ui/browse_pages.dart, lib/state/tmdb_state.dart, optionally new lib/ui/detail_metadata_projection.dart, new test/detail_metadata_reuse_test.dart and test/detail_notification_work_test.dart, and own task-2-report.md. Read-only desktop lib/test/integration_test + referenced docs, maximum two dependency layers. No AppState/service contract changes or diagnostic fixture edits.
**Limits:** attempts: at most 3 runs, cumulative; edited files: at most 6, cumulative; Flutter commands: 0, cumulative; other commands: unlimited; no per-cycle quota.
**Constraints:** Phase 1 test-only, then stop/freeze and report before implementation. Lead supplies actual RED/native Before and implementation gate via send_message. Preserve current ratings null-safe loop and Map.unmodifiable snapshot. Reuse depends on semantic values including map key-order equivalence, nested values, numeric types/list order, actual TMDB identity/item/detail/episodes, image/backdrop bases and runtime fallback, Vod source/query fields, pipeline/overrides and ownership. Same-value replacements must not clear/re-resolve external fields; genuine changes must refresh; no ID-only/hashCode-only/global-expensive JSON key. Stable snapshot must not alias caller-mutable collections. Filter irrelevant notifications only when all UI dependency coverage is explicit and regression-proven; if this needs a cross-module notification contract, hand_back rather than broaden. Preserve progress/history/follow/favorite/errors/settings/identity/source updates and hidden-player return catch-up.
**Acceptance:** real RED proves redundant work, GREEN proves reuse/no transient 36-to-12-to-36 withdrawal for equivalent inputs; changes in nested values/types/identity/config/overrides/source refresh; late results and navigation safe; missing metadata still renders without AOT null crash. Native full-UI same-fixture After reduces verified work without screenshot/behavior regression. No wholesale footer/sliver redesign in this task.
**Evidence:** RED test paths/assertions (Lead-run), final scoped diff, dependency/invalidation inventory, GREEN/risk-relevant test list, report states remaining unproven full-frame cause. Report preparation separately from completed implementation.
- [x] Freeze failing tests, Lead RED/Before gate, implement, freeze, Lead independent acceptance.

## Task 3: Home export/cache responsiveness
**Goal:** Measure and eliminate duplicate overlapping PNG export and move demonstrated byte/hash/JSON/file transaction work off the caller without moving ui.Image to workers.
**Pointers:** lib/ui/home_hero_startup_image.dart:14-48; lib/state/home_hero_session.dart:2014-2015; lib/services/home_hero_startup_cache.dart:151-230,361-378; test/home_hero_startup_cache_test.dart; test/home_hero_session_image_cache_test.dart; test/home_hero_session_performance_test.dart.
**Boundary:** Write lib/ui/home_hero_startup_image.dart, lib/services/home_hero_startup_cache.dart, lib/state/home_hero_session.dart, new test/home_hero_cache_work_test.dart, and own task-3-report.md. Read-only desktop lib/test + project docs, maximum two dependency layers. No search_suggest_service changes, no new broad image cache subsystem.
**Limits:** attempts: at most 3 runs, cumulative; edited files: at most 5, cumulative; Flutter commands: 0, cumulative; other commands: unlimited; no per-cycle quota.
**Constraints:** Phase 1 tests/measurement preparation only; freeze for Lead RED/Before. Count actual encoder/toByteData/provider/export rather than infer duplicate decode/network; key URL plus canonical headers and clear/scope generation, bounded successful result retention, failure/timeout retry and independent waiter cancellation. Preserve encoded byte immutability and timeout/dispose cleanup. Profile/test byte/hash/index/commit separately; ui.Image and native codec remain appropriate owner-side. Preserve shared-root writer ordering, generation discard, safe-path/symlink guards, decoder evidence/limits, exact schema/read compatibility, last-valid index on failure, atomic publication and prune/clear. No unrelated cache TTL or background policy changes.
**Acceptance:** actual overlap RED then one shared export GREEN; changed headers/scope/image identity refresh, timed-out/failed work retriable, clear/dispose drops results. Responsiveness loop proves off-caller expensive byte/commit work and unchanged load/clear/save final ordering. Existing cache safety tests retain coverage and pass. If native export cost dominates and bytes work is not material, report measured boundary rather than invent benefit.
**Evidence:** counts and before/after wall/caller-loop/native-vs-worker timing with mode/workload, source diff, concurrency/failure/symlink regression list, source hash/bytes invariant, no actual-image-layout change.
- [x] Freeze RED/measurement fixtures, Lead gate, implement, freeze, Lead acceptance.

## Task 4: EPG cache correctness
**Goal:** Ensure gzip/raw cached EPG loads follow the same decode/parse pipeline and invalid refresh never publishes bad content over a valid cache.
**Pointers:** lib/services/epg_service.dart:103-138,224-240; test/phase3_epg_test.dart; lib/core/epg.dart.
**Boundary:** Write lib/services/epg_service.dart, new test/epg_cache_consistency_test.dart, and own task-4-report.md; read-only related desktop lib/test + docs, maximum two dependency layers.
**Limits:** attempts: at most 3 runs, cumulative; edited files: at most 3, cumulative; Flutter commands: 0, cumulative; other commands: unlimited; no per-cycle quota.
**Constraints:** First freeze regression tests for Lead RED; do not edit production until gate. Validate/decompress/parse before cache publication; legacy bad cached content must not cause perpetual parse failure, but preserve explicit error/force refresh semantics and last valid cache on failed refresh. Keep caller-specific live channel mapping and cache bytes reporting; EPG remains optional, never blocks playback. Do not add cooldown/new retry policy/settings or fetch fan-in in this correctness fix.
**Acceptance:** gzip first fetch and second cache hit both valid; malformed fresh response not cached; preexisting malformed cache recovered by valid source; invalid force refresh preserves valid file and exposes expected failure; clear/TTL/date/HTTP/local/GBK and channel mapping regressions pass.
**Evidence:** actual RED/GREEN tests (Lead-run), bounded final diff and cache bytes before/after, no claim that EPG explains detail jank.
- [x] Freeze RED, Lead gate, implement/freeze, Lead independent cache/optional-playback regression acceptance.

## Lead Acceptance and Delivery
- [x] Snapshot baseline source and Release fingerprint; verify existing relevant tests before production gates.
- [x] Read each task delta against baseline, check each acceptance criterion, route every confirmed defect back within run cap.
- [x] Run serial full-UI native same-fixture After/control and batched Before/After screenshot comparison; record mismatch limits.
- [x] Run risk-relevant detail/history/ratings/source/Home/cache/EPG/settings/startup regression suites and full analyze; check diff whitespace and boundary inventory.
- [x] Build Windows Release only after accepted changes, verify app.so matches final-source build, playback libraries and isolated actual-binary navigation smoke. Never stop beta.
- [x] Record accepted gains, routed risks, remaining real-site measurements and artifact fingerprint in evidence document; no commit/push.

## Decisions / Run Ledger Anchor
Settled: existing behavior/layout preserved; test-first measured implementation; isolated synthetic data only; build/artifact verification belongs to Lead.
Assumed: current fixed local rich-metadata fixture is a controlled improvement test, not a substitute for user real-site latency.
Ruled out: another runtime-cache rewrite, eager footer re-layout, EPG retry-policy expansion, user-config mutation, Debug timing labelled Profile.
Completion: each accepted task has independent diff + real RED/GREEN + risk verification; performance claims cite controls and bounds; build from final verified source.

## Final acceptance
2026-12-03 Lead accepted: scopekept,confirmedreviewfindingsclosed,46detail/80Home/54EPG(+29optional)and44risk427pass1Linuxskip,fullanalyze0issues,all10nativepixelsidentical,finalRelease5050FD6D… andisolatedactualbinarynavigationPASS. Nativebenefitslocalfixtureonly; user103–121msshellnotreproduced. No commit/push. Fullfacts/evidenceinthepaired evidence document and task ledger.
