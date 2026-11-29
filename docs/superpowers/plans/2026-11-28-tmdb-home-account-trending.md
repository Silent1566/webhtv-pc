# TMDB Home Account and Trending Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Add independent mixed movie/TV TMDB account and weekly-trending homepage rows without changing detail recommendations.

**Architecture:** Hybrid. Lead freezes the account deep module and home provider interface; two inherited-route children implement disjoint feed and settings adapters. Lead owns app/home integration and final acceptance.

**Tech Stack:** Flutter/Dart, existing http/crypto/path, injectable MockClient, local profile file; no new dependencies.

**Spec:** `docs/superpowers/specs/2026-11-28-tmdb-home-account-trending-design.md`

## Global Constraints

- Only homepage TMDB recommendation source changes; detail dependencies remain unchanged.
- Two independent rows; account hidden while disconnected; weekly trends do not require history or user login.
- Accept movie/tv, reject person/invalid IDs/adult; use typed identity for deduplication.
- User token stays local and official-host-only; no settings/export/sync/log/cache-key token leakage.
- Browser approval then explicit Complete button; no auth polling or loopback server.
- Reuse DESIGN.md and existing SettingsSection/Card controls; no theme changes, no commits.

## Frozen interface (Lead core)

```dart
enum TmdbHomeRecommendationKind { account, trending }
abstract interface class TmdbHomeRecommendationProvider {
  Future<RecommendationPage> load({
    required TmdbHomeRecommendationKind kind,
    int offset = 0, int pageSize = 12, Set<String> blockedTitles = const {},
  });
  void close();
}
// TmdbAccountService: constructor config callback, optional http.Client,
// sessionFile, clock; ChangeNotifier; getters accountId, cacheIdentity,
// isConnected, busy, error, hasPendingAuthorization, authorizationUrl, canAuthorize.
// load(), beginAuthorization() -> Future<Uri?>, completeAuthorization() -> Future<bool>,
// cancelAuthorization(), disconnect() -> Future<void>,
// recommendations(TmdbMediaType type, {int page=1}) -> Future<Map<String,Object?>>.
```

### Task 1: Lead account core and provider interface (run 1)

Files: create `lib/services/tmdb_account_service.dart`, `lib/core/tmdb_home_recommendation.dart`, `test/tmdb_account_service_test.dart`; integrate owner only in `lib/state/app_state.dart`.

- [x] Write failing tests for key-only authorization refusal, app/user token separation, official-host routing, pending expiration, persistence/clear, unauthorized invalidation and late completion after logout.
- [x] Run `flutter test test/tmdb_account_service_test.dart --reporter compact`, retain red evidence.
- [x] Implement minimal account module and local file handling; preserve generic safe error messages.
- [x] Re-run test; record green; expose owned AppState.tmdbAccount and lifecycle hooks.

### Task 2: Feed adapter child (accepted run 2/3)

Boundary: `lib/services/tmdb_home_recommendation_service.dart`, `lib/services/tmdb_service.dart`, `test/tmdb_home_recommendation_service_test.dart`, `test/tmdb_trending_service_test.dart` (at most 4 files). Consumes frozen interface/account module and current TmdbItem parsing (`lib/core/tmdb_identity.dart:98`). Produces TmdbHomeRecommendationService implementing provider, constructor required TmdbService service and TmdbAccountService account.

- [x] Add red mixed-media trending tests and account movie/tv merge tests; exercise actual parsing through injected HTTP.
- [x] Add TmdbService.trending({int page=1, TmdbCancellationToken? cancel}) -> Future<Map<String,Object?>> using existing public request/cache/route infrastructure and query page.
- [x] Implement provider: row-scoped memory cache/cursors, typed dedup, filters, partial failures, account cacheIdentity isolation, nextOffset/hasMore/retryable semantics.
- [x] Verify empty/repeated/filtered pages stop safely, one failed media kind can retry without skipping, close and account changes reject late pages.
- [x] Report red/green commands, diff scope and no secret leakage; do not edit app/home/UI/core files.

### Task 3: Settings adapter child (accepted run 2/3)

Boundary: `lib/ui/config_pages.dart`, `lib/ui/tmdb_account_section.dart`, `test/tmdb_account_section_test.dart` (at most 3 files). Source: TmdbSettingsPage at config_pages.dart:638 and credential form :1029-1053; ExternalUrl.open at services/external_url.dart:25. Consumes AppState.tmdbAccount and frozen account getters/methods.

- [x] Add red widget tests for missing Read Token explanation, begin/complete/cancel, connected/logout, disabled busy controls and safe errors.
- [x] Implement additive section using local theme and accessibility/keyboard labels; read saved application credentials, do not auto-save unsaved form input or alter the app token field semantics.
- [x] Wire section into existing settings page; open only returned official authorization URL through ExternalUrl.open; browser launch failures cancel pending flow safely.
- [x] Run widget tests and record evidence; additive UI needs no regression-risk restyle captures, provide an After screenshot if reliable test capture is available.

### Task 4: Lead homepage integration and acceptance (complete)

Files: `lib/core/home_feed.dart`, `lib/state/home_hero_session.dart`, `lib/ui/home_page.dart`, `lib/state/app_state.dart`, related homepage tests. Preserve shared detail loaders.

- [x] Add red feed/session/navigation tests: disconnected cold-start trends, connected account+trending rows, both media types, separate paging/loading/errors, account logout clears old row, history-independent network starts.
- [x] Add HomeRailKind.trendingTmdb and optional tmdbTrending input to buildHomeFeed; title account row accurately; empty rows hidden, existing cross-row claim rules preserved.
- [x] Add dedicated home provider owned by AppState and session row lifecycle; account changes invalidate only account data; keep douban history flow unchanged.
- [x] Route HomePage paging/feedback/nav for both TMDB rows; no new dead-end navigation.
- [x] Read complete final diff, run targeted core/provider/settings/home/backup/detail tests, flutter analyze touched files, git diff --check.
- [x] Update plan/evidence and reference authentication nuance; report unresolved live-user authentication test limitations honestly, without claiming unperformed real-account tests.

## Acceptance record

- Lead reviewed final production diffs and child evidence; no open findings remain.
- Full serial run: 32 files / 454 tests, exit 0 (`.local/tmdb-final-acceptance.log`).
- Final late-paging guard: additional RED/GREEN, 44 affected regressions, exit 0 (`.local/tmdb-final-lifecycle-acceptance.log`).
- All 26 touched Dart files analyzed clean; final two touched files re-analyzed after the guard.
- After capture: `.local/tmdb-home-account-trending-after.png`, 1000x900 dark fixture with repository CJK/icon fonts; no restyle or reliable Before requirement for additive rows.
- Details, routed findings and live-account limitations: `docs/superpowers/evidence/tmdb-home-account-trending/README.md`.
