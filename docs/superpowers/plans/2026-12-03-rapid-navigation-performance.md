# Rapid navigation performance and resource safety — Implementation Plan

Goal: reduce measured detail initial-frame synchronous work and avoid unnecessary external-metadata withdrawal while rapid Home/Detail/Live/Settings navigation remains resource-safe.
Architecture: Fan-out preparation in three disjoint write scopes (detail core, Home/shell lifecycle, opt-in native diagnostics); phase1 is tests/diagnostics only. Lead verifies RED and nativeBefore, freezes the required seam, then opens production gates on the same children. No shared-file concurrent editing.
Tech: existing Flutter3.47.5/Dart3.13.4 Puro webhtv, Windows. Spec: current user requirement and settled decision record below. No user approval ceremony or commits.

## Settled design and invariants
- Preserve existing layout/copy/playback/source identity/history/favorite/follow/settings and previous cache safety/ratings fixes. No global cache flush or new runtime-cache subsystem.
- User rapidly leaves newly entered functions: verify switch-before-postframe, pending source/TMDB/external-image completion, repeated replacement/pop, tab return. Page-specific work/listeners/timers/images release or detach; shared session data retained; old results cannot update another page or resurrect closed UI.
- Cancellation is bounded and ownership-aware; do not kill AppState/TMDB/service/session singletons just because one route disappears. Native codecs stay owning isolate. No network/user configuration/DB mutation outside isolated synthetic fixtures.
- Source refresh vs same-identity change must be distinguished. Never preserve metadata from a different source/work or suppress genuine nested/config/provider/episode changes.
- Benchmark actual pipeline, not just getter counts; first-build FrameTiming versus postframe/source-runtime time remains distinct. Real-site103ms is an open symptom, not a promise the synthetic fixture reproduces it.

## Execution topology and tasks
Task1 detail-core run0/3: source pointers browse_pages.dart:1612,2040,2235,4154 and helper/detail tests. Phase1 diagnosis + new actual-page work/continuity/late-result tests, no production. Own browse_pages/detail_metadata_projection/tmdb_state only after LeadRED gate.
Task2 shell-lifecycle run0/3: app.dart AppShell, home_page.dart:94,168,194; home_hero_session.dart:280,2089; shell_navigation.dart:115,217. Phase1 rapidnavigation/lifetime tests and exact resource ownership audit. Own those4production files only after Lead gate; no DetailPage edits.
Task3 native-probe run0/3: reuse previous accepted fullUI fixture as read-only prior art; prepare new opt-in fixture/reader for richer synthetic212site/120feed context and rapid route/tab transitions with controlled late completions; no production/SDK commands.
SDK runs: Lead-only serial test/analyze/drive/build lane, TEMP/TMPworkspace-owned. Children zero SDK/app processes. Read-only searches bounded to declared modules/direct dependencies.

## Acceptance steps
- [x] Freeze exact source+app.so baseline and baseline regression subset; unchanged before artifact verified.
- [x] Phase1 children freeze tests/diagnostic; Lead classified three real detail REDs, accepted quick-navigation controls and nativeBefore controls/screenshots.
- [x] Implement minimum evidenced deltas; three-run child freeze followed by task-scoped Lead fixes for measured regression and edge cases; source hashes and independent spec/quality review accepted.
- [x] Quick-switch controls and Profile cleanup verify page ownership, no stale/disposed updates, detached listeners and bounded shared pending work; native total RSS/handles not claimed.
- [x] Same fixture/view/theme Before/After and captures reviewed; flags OFF; temporary cost spans removed; all timing samples retained, no stable gain or real100ms resolution claimed.
- [x] Final47-file risks448passed/1platformskip, fullanalyze/diffcheck0; WindowsRelease1326D586… payload13/source19/AOT proven and actualbinarynavigation passes; beta preserved.

## Decision record
Settled: user requests direct execution; prioritize~100msinitialframe,36→12→36withdrawal,rapid switch safety; keep layout/behavior.
Assumed: preserve completed shared session caches, cancel/detach only route-owned/transient work; reopen only if actual ownership code contradicts it.
Ruled out: globalcachepurge, speculativedefer-everything, suppressrealupdates, realusercredentials/siteaccess, commits/pushes.
Done: eachconfirmeddefectclosedwithRED/GREEN+diffreview,pairednativeevidenceandresourcecriteria,finalbuildverified.