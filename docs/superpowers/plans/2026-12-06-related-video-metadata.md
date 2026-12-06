# Related-video metadata sources

## Request and scope

Add 相关视频 to the existing metadata-source settings and connect it to title details. Enable Douban and TMDB by default, in that order. Preserve the current related-video rows and browser-open/copy behavior.

- Default mode: aggregate, matching the request for both sources to be checked.
- Existing settings without a videos entry receive the new default; explicitly disabling both remains disabled after restart.
- Only Douban and TMDB advertise video support. IMDb, Bangumi, Wikidata and crawler metadata do not advertise unsupported video adapters.
- Douban resolves the same title identity as other metadata and uses a stable public trailer page. Do not persist signed MP4 URLs.
- Source priority, aggregation and order follow the existing settings semantics; a provider failure does not remove other results. Turning off 外部元数据兜底 suppresses Douban without overriding the TMDB selection, as described by the existing settings subtitle.
- Single-episode views keep episode-specific TMDB videos and honor its selection. Do not put title-level Douban trailers into an episode.
- Additive UI only: no layout/style redesign.

## Execution topology: Hybrid

Lead freezes and tests the shared contract, then three disjoint integration tasks run in parallel. No automatic commit or branch change.

### Shared core (Lead)

- Add MetaField.videos and its capability/default/empty-order rules in core/meta_pipeline.dart.
- Add safe Douban parsing and stable links in core/tmdb_media.dart, preserving existing TMDB constructors and YouTube behavior.
- core/related_videos.dart: selectRelatedVideos(rule, {douban, tmdb}) deduplicates identities without re-ranking across source groups.
- Verify legacy preference migration, all-disabled round trip, default/reversed order, priority fallback, malformed identifiers and unsafe covers.

### Task book

All application paths below are relative to apps/desktop-flutter. Each implementation brief has at most three attempts total; command and test runs are unlimited within its boundary.

| Owner | Run count | Write boundary | Acceptance |
| --- | --- | --- | --- |
| douban-videos | 2/3 | lib/services/external_meta_service.dart; test/douban_related_videos_service_test.dart | doubanVideos(MetaQuery, {MetaIdentity? pinned}); strict title matching; disable/cache generation guards; malformed/duplicate/failed response tests |
| site-detail-videos | 3/3 (run 1 clean hand_back) | lib/ui/browse_pages.dart; lib/state/tmdb_state.dart; lib/state/app_state.dart; at most two related tests | Site-only and TMDB-enriched details; order and selection; late-response safety; provider request gating; route injection |
| tmdb-detail-videos | 1/3 | lib/ui/tmdb_detail_page.dart; lib/ui/tmdb_episode_detail.dart; at most two related tests | Optional externalMeta dependency; identity-only detail; isolated providers; recursive route injection; episode selection |
| Lead | n/a | Shared core and tests; test/meta_sources_page_test.dart; lib/ui/following_calendar_page.dart; this plan | Settings interaction/persistence; calendar dependency propagation; final integration review and regression |

## Verification and acceptance

1. Baseline: meta_pipeline, meta_sources_page, external_metadata_photos_comments, tmdb_video_unframed tests: 29 passed.
2. Shared contract RED: missing MetaField.videos, fromDoubanJson and selector API. GREEN: related_videos, meta_pipeline and tmdb_video_unframed: 21 passed.
3. Settings behavior: real pointer drag changes source order; both can be unchecked; saved preferences keep an empty selection. The drag test requires intermediate pointer frames for Flutter's reorder gesture.
4. Final acceptance: inspect all diffs and call sites, run new service/detail tests plus relevant existing metadata, identity, preferences, video and calendar regressions; scoped static analysis and diff whitespace checks.
5. Visual gate: existing layout and styling are unchanged; this adds a row through the existing metadata settings renderer and data through existing video rows. Existing video layout and keyboard regressions remain in the test set.

## Decisions and routed risks

- Full source independence is required: lacking a TMDB match must not hide Douban trailers.
- Identity-only TMDB details previously loaded no videos; the detail task owns its regression and repair.
- Existing metadata query/identity machinery remains authoritative; do not introduce a second matching policy.
- Review found site priority mode still issued unnecessary downstream video requests. A clean hand_back froze a bounded seam: TmdbState exposes current-generation video settlement and optional independent-video deferral; the owning detail page releases fallback only when the preceding provider settles empty. AppState supplies current-rule policy. Default standalone state behavior, embedded title data and aggregate parallelism stay unchanged. This technical change follows the existing settings semantics and needs no new product choice.
- The current session records no child-model allowlist; child routing uses normal inheritance, not an asserted authorization policy.

## Handoff status

Accepted on the settled diff. Douban cache isolation passed 62 independent provider/service tests; standalone detail, episode, calendar, and settings acceptance passed 99 tests. Site priority and cache review risks were fixed and verified: independent requests wait for first-source settlement in priority mode, settings changes reject stale video responses, and unrelated rules or another title’s pin do not interrupt pending Douban requests. The global fallback switch only suppresses Douban; TMDB still follows its own checkbox.

Final Lead run: 20 targeted Flutter suites, 398 passed and 2 pre-existing calendar skips (baseline assertion and opt-in screenshot fixture). All 17 changed or new Dart files passed scoped analysis; tracked diff and new text whitespace checks passed. The app was not packaged. Test commands share the Flutter build directory and use `flock /tmp/webhtv-related-video-flutter.lock`; serializing verification resolved the initial asset-copy collision.

Delivery verification on `dev1`: the full suite exposed a stale crawler field assertion and an existing cancellation-fixture shutdown race. The assertion now treats videos as unsupported by the crawler. The fixture drains in-flight handlers at shutdown and distinguishes expected teardown disconnects from active failures; the deterministic regression and negative controls passed independent acceptance. With the CI-required libmpv dependency present, the complete Linux Flutter suite passed 11,698 tests with 55 skips, and `dart analyze --fatal-infos` reported no issues. No generated screenshots are part of the delivery.
