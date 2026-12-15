# Android Subtitle Source Parity and MPV Track Reuse Implementation Plan

> Follow-up: see `2026-12-14-subtitle-management.md`. Its user-confirmed tokenless default-ON and multi-subtitle / secondary track requirements supersede the default-OFF decisions in this historical plan.

> **For agentic workers:** Use the repository's existing `SubtitleProvider` seam and follow the per-task boundaries below. Steps use checkbox syntax.

**Goal:** Add the six Android subtitle sources to PC and reuse an already-loaded external subtitle track in MPV without reopening the video.

**Architecture:** Each source is an independent `SubtitleProvider` adapter and uses the existing search/resolve pipeline. Persisted switches/keys gate requests; the existing asset store downloads and safely extracts selected files. A small controller-owned MPV source-to-track cache uses `NativePlayer`'s `sid` property only within the current media session; MDK behavior is unchanged.

**Tech Stack:** Dart, Flutter, `package:http`, existing `archive`/`crypto` asset store, `media_kit` `NativePlayer`.

**Spec:** `docs/superpowers/specs/2026-12-14-subtitle-source-parity-design.md`.

## Global Constraints
- All six new sources default to disabled; absent fields in old settings files remain disabled.
- SubDL, OpenSubtitles, and SubSource require user-supplied keys; no credentials are embedded in source code or test fixtures. OpenSubtitles and SubSource header keys must be printable ASCII.
- Keep API keys and key-bearing request URLs out of logs and surfaced error text.
- Keep all video playback and track switching on the existing player; do not reopen media for subtitle changes.
- Do not change MDK selection behavior, add dependencies, or edit the Android reference repository.
- New subtitle downloads must go through `SubtitleAssetStore`; accept only HTTPS links from the expected provider host(s).

## File Map
- `apps/desktop-flutter/lib/core/subtitle_settings.dart`: new opt-in fields and enabled-source getters.
- `apps/desktop-flutter/lib/core/subtitle_provider.dart`: source display labels.
- `apps/desktop-flutter/lib/services/subtitle_providers/provider.dart`: shared provider-safe error type.
- `apps/desktop-flutter/lib/services/subtitle_providers/registry.dart`: construct configured new adapters.
- `apps/desktop-flutter/lib/services/subtitle_providers/{subtitle_db,gestdown,subtis,subdl,opensubtitles,subsource}_provider.dart`: one network adapter per provider.
- `apps/desktop-flutter/lib/ui/subtitle_settings_page.dart`: switches and protected key entry fields.
- `apps/desktop-flutter/lib/core/mpv_subtitle_track_cache.dart`: pure source-to-MPV-track reuse policy.
- `apps/desktop-flutter/lib/ui/player_controller.dart`: use cached MPV `sid` when available and isolate cache lifetime to the current media.
- `apps/desktop-flutter/test/subtitle_settings_sources_test.dart` and `test/subtitle_api_key_validation_test.dart`: settings/default/round-trip/source-gating/ASCII-header-key tests.
- `apps/desktop-flutter/test/subtitle_{db,gestdown,subtis,subdl,opensubtitles,subsource}_provider_test.dart`: provider contract tests.
- `apps/desktop-flutter/test/mpv_subtitle_track_cache_test.dart` and `player_controller` tests: cache and playback behavior.

---

### Task 1: Freeze settings and provider seam (lead)
**Files:** modify `core/subtitle_settings.dart`, `core/subtitle_provider.dart`, `services/subtitle_providers/provider.dart`, `services/subtitle_providers/registry.dart`, `test/subtitle_settings_sources_test.dart`; create `test/subtitle_api_key_validation_test.dart`.
**Interfaces:** Add `subtitleDbEnabled`, `gestdownEnabled`, `subtisEnabled`, `subdlEnabled`, `openSubtitlesEnabled`, `subSourceEnabled`; add `subdlToken`, `openSubtitlesToken`, `subSourceToken`; expose `hasSubtitleDb`, `hasGestdown`, `hasSubtis`, `hasSubdl`, `hasOpenSubtitles`, `hasSubSource`. Add `SubtitleProviderException(reason)` in `services/subtitle_providers/provider.dart`; it contains only a fixed reason code. Adapter constructors are: `SubtitleDbProvider({http.Client? client, String cacheDir = ''})`, `GestdownSubtitleProvider({http.Client? client, String cacheDir = ''})`, `SubtisSubtitleProvider({http.Client? client, String cacheDir = ''})`, `SubdlSubtitleProvider({required String apiKey, http.Client? client, String cacheDir = ''})`, `OpenSubtitlesProvider({required String apiKey, http.Client? client, String cacheDir = ''})`, and `SubSourceSubtitleProvider({required String apiKey, http.Client? client, String cacheDir = ''})`.
- [x] Write settings tests for disabled defaults, JSON round-trip, `copyWith`, provider gating, disabled-source IDs, and credential redaction.
- [x] Run the settings test: new settings cases failed first with missing fields/getters; credential redaction then failed specifically on `api_key` before the sanitizer change.
- [x] Add settings fields and provider labels; extend safe-error redaction to key-like query values without echoing exception URLs.
- [x] Construct only enabled/credential-ready adapters in `buildSubtitleProviders`; registry gating test is written and awaits adapter files for compilation.
- [ ] Re-run settings and source registry tests after all provider files land.

### Task 2: Implement SubtitleDB and Gestdown adapters (subagent)
**Files:** create `services/subtitle_providers/subtitle_db_provider.dart`, `services/subtitle_providers/gestdown_provider.dart`; create `test/subtitle_db_provider_test.dart` and `test/subtitle_gestdown_provider_test.dart`.
**References:** Android `SubtitleServiceSource.java:141-164` (SubtitleDB), `:166-215` (Gestdown); local contract `services/subtitle_providers/provider.dart:10-35`; asset validation/download `services/subtitle_asset_store.dart:72-113`.
**Interfaces:** Use `SubtitleDbProvider({http.Client? client, String cacheDir = ''})` and `GestdownSubtitleProvider({http.Client? client, String cacheDir = ''})`. SubtitleDB uses title/season/episode and the `/v1/by-title` API; Gestdown searches only valid episodic queries and returns English SRT. Both map candidates to `SubtitleCandidate`, reject non-HTTPS/off-host URLs, and safely resolve selected downloads.
- [ ] Write mocked search/resolve tests first, including episodic parameters, empty/not-found responses, invalid hosts, and no-key behavior.
- [ ] Run the two new tests and confirm the expected missing-adapter failure.
- [ ] Implement both adapters using the frozen constructor/interface and existing `SubtitleAssetStore`.
- [ ] Re-run both tests; include command output and changed-file list in the report.

### Task 3: Implement Subtis and SubDL adapters (subagent)
**Files:** create `services/subtitle_providers/subtis_provider.dart`, `services/subtitle_providers/subdl_provider.dart`; create `test/subtitle_subtis_provider_test.dart` and `test/subtitle_subdl_provider_test.dart`.
**References:** Android `SubtitleServiceSource.java:117-139` (SubDL), `:217-240` (Subtis); local provider and asset-store references listed in Task 2.
**Interfaces:** Use `SubtisSubtitleProvider({http.Client? client, String cacheDir = ''})` and `SubdlSubtitleProvider({required String apiKey, http.Client? client, String cacheDir = ''})`. Subtis does title → movie slug → subtitle link lookup; SubDL uses the configured API key, title/episode parameters, and the validated `dl.subdl.com` ZIP host.
- [ ] Write mocked lookup, result mapping, key/header/query, archive resolution, invalid-host, and unavailable-response tests.
- [ ] Run the two new tests and confirm the expected missing-adapter failure.
- [ ] Implement both adapters with safe errors and archive resolution through `SubtitleAssetStore`.
- [ ] Re-run both tests; include command output and changed-file list in the report.

### Task 4: Implement OpenSubtitles and SubSource adapters (subagent)
**Files:** create `services/subtitle_providers/opensubtitles_provider.dart`, `services/subtitle_providers/subsource_provider.dart`; create `test/subtitle_opensubtitles_provider_test.dart` and `test/subtitle_subsource_provider_test.dart`.
**References:** Android `SubtitleServiceSource.java:242-290` (OpenSubtitles), `:292-333` (SubSource); local provider and asset-store references listed in Task 2.
**Interfaces:** Use `OpenSubtitlesProvider({required String apiKey, http.Client? client, String cacheDir = ''})` and `SubSourceSubtitleProvider({required String apiKey, http.Client? client, String cacheDir = ''})`. OpenSubtitles search uses `Api-Key` plus app `User-Agent`, then resolves `file_id` via POST `/download`; SubSource uses `X-API-Key`, title lookup, season filtering, and validated same-host ZIP download.
- [ ] Write mocked auth, request-shape, episode-filter, resolve/download, invalid-host, and secret-redaction tests.
- [ ] Run the two new tests and confirm the expected missing-adapter failure.
- [ ] Implement both adapters with safe errors and archive resolution through `SubtitleAssetStore`.
- [ ] Re-run both tests; include command output and changed-file list in the report.

### Task 5: Add source settings controls (lead)
**Files:** modify `ui/subtitle_settings_page.dart`, `test/subtitle_settings_page_test.dart`.
**Interfaces:** Bind the six source switches and three key fields to the Task 1 `SubtitleSettings` field names. Preserve existing auto-match, source-count, and immediate-save behavior.
- [x] Add widget tests that enable SubtitleDB and SubDL, verify persistence, masked key input, and no credential text in status/save feedback.
- [x] Run the widget tests first; new keys failed with missing controls and the 1280×720 scroll test failed to locate the missing sections.
- [x] Add six opt-in controls and obscured key fields using existing `SettingsSection`/`SwitchListTile` patterns.
- [x] Run `flutter test test/subtitle_settings_page_test.dart`: 7/7 passed including all source sections at 1280×720.
- [x] Capture additive settings in both light and dark themes at 560×720; visually reviewed top and keyless/bottom sections. Captures are ignored local evidence under `.local/subtitle-source-parity/after/`.

### Task 6: Reuse loaded MPV subtitle tracks (lead)
**Files:** create `core/mpv_subtitle_track_cache.dart`, `test/mpv_subtitle_track_cache_test.dart`, `test/player_subtitle_reuse_test.dart`; modify `ui/player_controller.dart`, `ui/player_page.dart`, and `test/phase9_player_controller_lifecycle_test.dart`.
**Interfaces:** `MpvSubtitleTrackCache.trackFor(sourceUrl) -> String?`, `remember(sourceUrl, mpvTrackId)`, `clear()`. Cache only real numeric/string track IDs, keyed by normalized source URL, and clear on a media-open boundary. For `NativePlayer`, selection of a cached file writes `sid` and updates selection state without loading the subtitle again; cache misses use the existing `setSubtitleTrack` path. MDK and non-native player behavior stays unchanged.
- [ ] Write pure cache tests for exact identity, normalization, invalid IDs, and media-session clear.
- [ ] Write a controller test proving cached MPV selection does not call subtitle loader/sub-add path and cache miss uses the existing path.
- [ ] Run tests and confirm failures before implementation.
- [ ] Implement cache lookup/recording around the existing NativePlayer `sid` property; do not call `open`, `stop`, or `setMediaItem` during subtitle selection.
- [ ] Run new tests plus `player_controller_test.dart`, `player_tracks_test.dart`, and `subtitle_flow_test.dart`.

### Task 7: Integrated acceptance (lead)
- [ ] Run all new provider tests, `subtitle_settings_sources_test.dart`, `subtitle_settings_page_test.dart`, and all existing subtitle tests.
- [ ] Run `flutter analyze` for changed files and inspect `git diff --check` plus the complete diff.
- [ ] Verify the working diff contains no Android reference repository edits or unrelated untracked artifacts.
- [ ] Report live-source availability as unverified; do not claim a real-service test.
