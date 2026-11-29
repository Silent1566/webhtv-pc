# Detail Playback Labels Implementation Plan

> **For agentic workers:** Execute inline with executing-plans. This is a tightly coupled Lead-Core change; steps use checkbox tracking and no implementation is delegated.

**Goal:** Make the detail hero button describe its actual playback target using safe scraped information for series, variety shows, and movies.

**Architecture:** Keep raw history matching and resume-position resolution unchanged. A pure text policy receives the resolved target and an optional card built through the existing owned-TMDB/episode-mapping path. The UI adapter resolves metadata by the original source index, not rendered order.

**Tech Stack:** Dart, Flutter, flutter_test, existing TMDB source payloads.

**Spec:** The Design Decisions section in this file.

## Global Constraints
- Never change VodEpisode.name, VodEpisode.url, history identities, selected playback index, or resume thresholds.
- Never add metadata network requests to construct a button label.
- Keep the existing multi-record progress picker and partially-loaded-detail label.
- Reuse EpisodeManualMatch.isVariety, sourceEpisodeNumber/sourceSeasonNumber, and existing episode card construction.
- Do not upgrade dependencies, modify global temporary-directory settings, or commit unrelated changes.

## Design Decisions
- Series: continue/play + episode unit + real scraped title. Example: 继续播放 · 第18集 · 命运交汇. Keep an explicit season above season 1. Numeric source names normalize; nonnumeric source names remain the fallback when scraping is absent.
- Variety: use 期 instead of 集; a valid 1900–2099 date identifier (YYYYMMDD, separated numeric dates, or 中文年月日) becomes YYYY-MM-DD期, with single-digit month/day padded. Keep standardized content-part information, including 上篇/下篇, from the existing version parser. Example: 继续播放 · 2026-11-28期（下篇） · 主题晚会.
- Movies: 播放正片 without a valid matched resume position; otherwise 继续播放. Do not repeat a film title or display a fake episode/file name.
- Unknown media: do not infer a movie from file count. Keep explicit episode signals; use 立即播放 when there is no reliable episodic signal.
- Empty/placeholder scraped titles do not produce duplicated episode units or dates. No matched history retains first-episode/first-period wording when appropriate; a known non-first available target must not be called the first episode.
- Metadata must belong to the current work. Apply mapping/season safety before selecting the original target index. A hidden target or unavailable metadata falls back to source information instead of borrowing another season's title.
- No visual layout/styling change is planned; only button copy changes.

## Task 1: Lock the user-visible behavior with failing tests
**Files:** Create apps/desktop-flutter/test/detail_play_label_test.dart.
**Inputs:** AppState.seedDetailForTest, TmdbState.loadForVod, and sourceVod from tmdb_source_state_test.dart:116.
- [x] Build isolated real AppState/database fixtures; disable external metadata/log timers with detail_test_seams.dart.
- [x] Seed original history names/URLs and assert button text, including these literal cases:
~~~dart
Finder heroText(String text) => find.descendant(
  of: find.byKey(const ValueKey('detail-hero-play')),
  matching: find.text(text),
);
// Each expectation belongs to its corresponding seeded widget scenario.
expect(heroText('继续播放 · 第18集 · 命运交汇'), findsOneWidget);
expect(heroText('继续播放 · 第2季第18集 · 命运交汇'), findsOneWidget);
expect(heroText('继续播放 · 第18期 · 命运交汇'), findsOneWidget);
expect(heroText('继续播放 · 2026-11-28期（下篇） · 主题晚会'), findsOneWidget);
expect(heroText('播放正片'), findsOneWidget);
expect(heroText('继续播放'), findsOneWidget);
~~~
- [x] Run: flutter test --no-pub test/detail_play_label_test.dart --reporter expanded. The old implementation must fail on raw 18, scraped titles, variety units, and movie copy.

## Task 2: Add the pure text policy and the safe UI adapter
**Files:** Create apps/desktop-flutter/lib/core/detail_play_label.dart; modify apps/desktop-flutter/lib/ui/browse_pages.dart hero-label methods and apps/desktop-flutter/lib/core/episode_aggregation.dart contentPart wrapper.
**Interfaces:**
~~~dart
enum DetailPlayKind { series, variety, movie, unknown }
String detailPlayLabel({
  required HistoryResumeTarget target,
  required Duration? resumePosition,
  required DetailPlayKind kind,
  TmdbEpisodeCard? card,
  String contentPart = '',
});
~~~
- [x] Implement the Design Decisions as a pure formatter. Strip only the card's existing E-number prefix; discard placeholder/date-only titles. Derive numbers with the existing source parser, never from a display-list index.
- [x] Resolve kind from owned TMDB identity/genres, falling back to explicit source type fields and episode-name signals. Movie identity wins over episodic hints.
- [x] In the UI adapter, locate the line and original source episode from the HistoryResumeTarget. Reuse _renderEpisodes, sourceEpisodeIndices, episodeCardsForEpisodes, and _aiEpisodeCard for confirmed bindings. Expose EpisodeAggregation.contentPart(String) as a read-only wrapper of its existing parser in episode_aggregation.dart. Pass the corresponding card and normalized part to the pure policy.
- [x] Keep _resumePositionOf and _playFromHero calls unchanged. Retain pushEpisodeLabel as a source-name fallback.
- [x] The integration terminates in this exact interface:
~~~dart
return detailPlayLabel(
  target: displayTarget,
  resumePosition: resume,
  kind: kind,
  card: card,
  contentPart: partLabel,
);
~~~
- [x] Rerun the failing tests until green. Verify stale metadata, late metadata arrival, placeholder titles, movie completion, and real click-target identity.

## Task 3: Lead acceptance and binary handoff
- [x] Inspect the complete final diff; remove formatter-only edits outside changed ranges.
- [x] Run the new suite plus phase6_detail_resume, detail_history_refresh, detail_cross_site_progress, phase6_resume_playback, phase6_history_entry_order, and TMDB episode metadata/source-index tests.
- [x] Analyze the modified Dart files and check git diff --check.
- [x] Build Windows Release under project-local TEMP/TMP, as verified in the preceding build task.
- [x] Verify Release/webhtv_pc.exe, data/app.so, DLLs, assets, and runtime bundle. Report the label rules, verification results, and artifact path without claiming an app launch was tested.

## Lead Acceptance Record
- Topology: Lead-Core, implementation run 1/3; final Release build run 2/3.
- Red/green evidence: the original 10 scene cases failed before implementation; the classic-year and Chinese-date cases failed before the date-policy correction.
- Final verification: 387 relevant tests passed in .local/detail-play-label-all-final.log; changed Dart files analyzed with no issues in .local/detail-play-label-analysis-final.log.
- Final Release: exit 0, 102.5 seconds, .local/detail-play-label-release-final.log. Executable, AOT library, plugin DLLs, assets, and Python runtime files verified present and nonempty.
- Review findings routed and fixed: generic genre labels no longer imply a TV series; 1900s and Chinese/separated dates normalize safely; filtered-source-index and manual-binding scenarios retain the original playback URL and resume position.
- Pure copy/logic change: no styling/layout edits; narrow-window long-title widget verification passed.
- Existing beta application remained running and was not modified or terminated. The new binary is under dev2/apps/desktop-flutter/build/windows/x64/runner/Release.
- No scoped defects remain unhandled. Existing dev2 worktree and uncommitted changes are preserved; no merge, push, commit, or cleanup was requested or performed.

## Compact-button Refinement
- User feedback: putting the full episode title on the primary action makes its width unpredictable.
- The primary action now contains only action + trustworthy episode/period/date identity. Full scraped/source names remain in a native Tooltip, and the existing card/detail views remain unchanged.
- Movies retain 播放正片/继续播放. Unknown files without a trustworthy unit use the action alone; no episode number is invented. Compact 上/中/下 markers omit 篇; the Tooltip retains the full normalized marker.
- detailPlayLabel adds the optional includeTitle flag (default true). _heroPlayCopy captures metadata once and supplies compact label + full Tooltip copy. The FilledButton key and click handler remain unchanged.
- Scope: label policy, hero UI adapter, scene tests, the existing bridged-history assertion, and this plan only. No platform-document drift repair or theme/metric change.
- Visual evidence: .local/compact-play-before.png and .local/compact-play-after.png use the same work/episode, 1000×700 viewport, dark application theme, and native CJK font fixture.

### Compact Refinement Acceptance
- Direct L1 implementation run 1/3; five source/test/document files touched for this refinement.
- Main button captured at 166×48 versus the full-label baseline's 286×48 (same scenario, viewport, dark application theme, CJK and Material Icons fonts). The playback icon and button styling are unchanged.
- 388 relevant regressions passed (.local/compact-play-regression.log); 130 focused confirmation tests passed (.local/compact-play-confirm.log). Final changed-file analysis reports no issues; mechanical UI detector returned no findings.
- The capture-only missing icon font was corrected and both images regenerated. The temporary full-label baseline switch was restored byte-for-byte before confirmation and build.
- Release build run 1/3 succeeded (exit 0, 115.4 seconds), .local/compact-play-release.log. Executable, AOT code, DLLs, assets, and runtime bundle verified present and nonempty.
- Full names remain available through native Tooltip. Original name/URL, history matching, progress selection, and click target are unchanged. No scoped defects remain unhandled.
- Existing beta application was preserved; final delivery remains the complete dev2 Release bundle. No worktree integration or global configuration change was performed.
