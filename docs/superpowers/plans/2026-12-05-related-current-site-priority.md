# Current-site priority for related and recommendation details

## Goal
Route related works and every recommendation entry through the current selected crawler site first, except that a navigation site is not quick-searched. Preserve the existing navigation-detail fallback when no result matches or search fails.

## Files and responsibilities
- apps/desktop-flutter/lib/ui/browse_pages.dart: route person works and detail recommendation callbacks through the current selected site.
- apps/desktop-flutter/lib/core/recommendation_target.dart: bypass quick search for a selected navigation site while retaining current identity/title fallback rules.
- apps/desktop-flutter/test/detail_recommendations_test.dart: change the real person-to-work workflow assertion to require a selected-site search.
- apps/desktop-flutter/test/recommendation_target_test.dart: verify navigation sites are not searched and resolve to the existing fallback.

## Steps
1. Update the existing person-work widget regression and add the navigation-site resolver case; run both tests to confirm they fail for the current behavior.
2. Route person works and detail recommendation taps through the shared selected-site route; skip the search when Site.indexs == 1.
3. Run the focused Flutter tests and formatter/analyzer as needed; inspect the final diff.

## Acceptance
- A person-page work tap searches the currently selected ordinary site once before opening the fallback/real result.
- Personalized and other related/recommendation paths use the same selected-site rule.
- A navigation site is never quick-searched; it keeps the existing navigation fallback.
- Title-only recommendations now also quick-search an ordinary selected site; only misses/errors retain the existing title/info fallback. No fabricated TMDB/playable identity.

## Entry audit delta and execution topology

Read-only entry audit (run 1) found additional calendar/person-work, identity-less recommendation, and legacy AI search paths. Requirements remain settled; use Hybrid topology: Lead freezes resolver/routing, then independent home and legacy AI adapters (run 1 each).

- All recommendation items, including title-only items, attempt the selected ordinary crawler site first; identity-less misses retain title/info fallback, without fabricated identity.
- Shared openRecommendationDetail now accepts optional onTitleFallback and pins siteOverride to the searched site.
- Source detail recommendations must not inherit a historical sourceContext when opening a match from selectedSite. Parent back/restoration behavior remains intact.
- Fix calendar and source episode person-work callbacks; prefer item callbacks for title-only shared recommendation and external-person work cards.
- Home adapter owns home_page.dart and two home recommendation tests. Legacy AI adapter owns only AppState.searchRecommendation and its focused tests. No overlapping write boundaries.
- Red evidence: initial person-work test recorded no quick search; navigation resolver test recorded an unwanted navigation search; title-only resolver test recorded no selected-site search.
- Acceptance adds selected-site versus detail-site mismatch, title-only hit/miss, calendar person-work, home recommendation and AI paths, plus navigation exception and existing fallback/cancellation invariants.

## Acceptance result
- Completed: shared resolver/detail/calendar routing; home adapter accepted on run 1/3; legacy AI adapter accepted on run 2/3; independent review accepted on run 1/3.
- Lead regression verification: 281 tests passed across 15 test files, including person works, title-only recommendations, selected-site mismatch, navigation exclusion, home/AI/calendar paths, back navigation and cancellation.
- Final scoped Flutter analysis: all 15 changed Dart files analyzed with no issues.
- Formatting: changed recommendation code is clean; unrelated baseline formatting in AppState and browse_pages was preserved. `git diff --check` passes.
- Resolved during acceptance: calendar test cleanup now pops the explicit detail route; removed an unused import; reverted unrelated formatter-only drift and its resulting analyzer notice.
- Independent read-only review found no actionable defects. Lead acceptance found no remaining unresolved defects; visual captures are not required for these logic-only changes.
- Pre-publication full suite: 11,990 tests passed, 59 existing conditional skips; `dart analyze --fatal-infos` passed for the complete Flutter app. Local tests used the existing libmpv library via `LD_LIBRARY_PATH`.
- Full-suite follow-up repaired two stale fixtures in `full_glass_content_test.dart` and `site_related_videos_test.dart` (each accepted on run 1/3): current-site quick search is now asserted while original layout and external metadata propagation checks remain intact.
- Generated screenshot differences are excluded from the commit. Publication and CI status are recorded in the associated pull request.
