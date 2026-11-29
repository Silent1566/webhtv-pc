# Home Recommendation V2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Restore anonymous TMDB personal recommendations, show account empty states, split ordered TV/movie trends and reuse detail AI below Douban.

**Architecture:** Hybrid. Lead freezes mode/state/seed interfaces; feed and AI adapters are disjoint children. Lead owns homepage projection, navigation, ordering, evidence and acceptance.

**Tech Stack:** Flutter/Dart with existing http/crypto/path and existing AI integration; no new packages.

**Spec:** `docs/superpowers/specs/2026-11-29-home-recommendations-v2-design.md`

## Global Constraints

- No Douban network, realtime, recovery, login, theme or detail AI behavior changes.
- No live AI paid calls or private credential output; native account diagnosis uses status/counts only.
- Serialize Flutter native-asset tests. Do not mutate active child files; no commits/pushes.
- Preserve eight upstream scan batches, typed IDs, rejection of people/adult, partial failures and cache isolation.

### Task 1: Lead core seam (run 1)

Files: core/tmdb_home_recommendation.dart, state/tmdb_home_recommendation_state.dart, state/app_state.dart, test/home_recommendation_v2_state_test.dart.

```dart
enum TmdbHomeRecommendationKind { account, personal, trendingTv, trending }
String tmdbHomePersonalIdentity(List<RecommendationSeed> seeds);
// AppState.homeTmdbRecommendationSeeds -> List<RecommendationSeed>
// State constructor: existing parameters + optional history and diagnostic callbacks.
// State.recommendationKind -> account when connected, otherwise personal.
// Row.hasLoaded -> distinguish true empty result from not-yet-loaded.
```

- [x] Capture existing 1000x900 dark fixture before source changes; save Before artifact.
- [x] RED: unconnected personal with history, connected account and empty loaded state, login/logout rejects stale personal/account, history changes do not reload account/trends.
- [x] Implement core selection/hash/loaded state and safe mode/page diagnostics; GREEN tests; freeze interfaces.

### Task 2: TMDB adapter (child accepted run 1/3)

Boundary: services/tmdb_home_recommendation_service.dart, services/tmdb_service.dart, test/tmdb_home_recommendation_service_test.dart, test/tmdb_trending_service_test.dart (at most 4 files).

Consumes core personal/history/TV kinds; constructor extends {required service, required account, DateTime Function()? clock, List<RecommendationSeed> Function()? history, Directory? cacheDirectory}.

- [x] RED/GREEN personal via original service and type-specific trending GETs.
- [x] TmdbService.trending({int page=1,TmdbCancellationToken? cancel,TmdbMediaType? mediaType}) retains null all/week; TV/movie cache keys distinct.
- [x] personal returns legacy implementation/cursors using latest four seeds; preserve standalone operation lifetime/cache, no Douban lease coupling.
- [x] TV/movie kinds independently fetch correct endpoints, type filter and cursors; keep all isolation/close/scan-budget tests; report exact evidence.

### Task 3: Home AI adapter (child run 0/3)

Boundary: ui/ai_content/home_ai_recommendation_section.dart, test/home_ai_recommendation_section_test.dart (at most 2 files).

Produces HomeAiRecommendationSection({required AppState state, ValueChanged<TmdbItem>? onOpenItem, ValueChanged<String>? onSearchTitle}). Consumes existing AiRecommendationSection and existing AI integration/cache policy.

- [x] RED/GREEN readiness transition, fresh/stale cache, one refresh per meaningful input, progress-only updates no calls, cancellation/error preserves cached cards, watched/feedback and both navigation callbacks.
- [x] Reuse detail section with empty seed and safe hashed semantic key; do not edit shared AI module or homepage. Hand back if a core/shared interface must change.

### Task 4: Lead UI integration/acceptance (accepted)

Files: core/home_feed.dart, state/home_hero_session.dart, ui/home_page.dart, related mode/feed/navigation/widget tests and documentation.

- [x] Wire history/cache callbacks only after adapter constructor lands; project selected recommendation and two ordered trends, without clearing Douban on login changes.
- [x] Empty account header/notice visible after real empty load; errors/loading distinct and safe.
- [x] Insert AI after base/Douban rails; TV then movie trends immediately before existing hot group; use existing click/search paths.
- [x] Before/After same fixture/viewport/theme; independent final diff/spec review, serial risk relevant tests, clean analysis/diff; update task run counts and routed findings.

## Final acceptance

- 41 test files / 565 tests passed, exit 0: `.local/home-v2-final-acceptance.log`.
- Revised core/UI/adapter/test files: No issues found (`.local/home-v2-final-analysis.log`); git diff --check exit 0.
- AI sliver remount risk independently reproduced (expected 1 completion, actual 2) for delayed personal and Douban rows; stable outer sliver keys fixed it, 22 focused tests and final full suite passed.
- Before/After: `.local/home-v2-before.png`, `.local/home-v2-after.png` (same 1000x900 dark fixture; deterministic placeholders, not live poster evidence).
- Delivery/task book: `docs/superpowers/evidence/home-recommendations-v2/README.md`.
