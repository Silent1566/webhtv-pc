# Desktop Subtitle Source Parity Design

> Follow-up decision: the user now requires tokenless sources default ON and visible multi-subtitle / MPV-secondary management. `../plans/2026-12-14-subtitle-management.md` supersedes the default-OFF decisions below; other provider security and MPV/MDK boundaries remain.

## Goal
Bring the six missing Android online subtitle sources to WebHTV-PC and make repeated MPV subtitle selection reuse the loaded track without reloading the video.

## Scope
- Add SubtitleDB, Gestdown, Subtis, SubDL, OpenSubtitles, and SubSource as adapters of the existing `SubtitleProvider` contract.
- Reuse `SubtitleAssetStore` for downloads and archives; provider adapters must validate remote URLs and preserve per-source failure isolation. Every adapter receives an optional client and cache directory, including adapters whose current endpoint returns direct text files.
- Add persisted source switches and local API-key fields. All six new sources are off by default. SubtitleDB, Gestdown, and Subtis need no key; SubDL, OpenSubtitles, and SubSource require a user-provided key.
- When a selected subtitle file has already been loaded in the current MPV media session, switch to its `sid` instead of fetching/writing/sub-adding it again. This must not reopen the video. Non-MPV/MDK playback retains its existing selection flow.
- Add settings controls following the existing subtitle settings page patterns; the existing search dialog already groups candidates by provider and reports disabled/failed sources.

## Decisions and constraints
- The Android implementation at `/home/maple/Workspace/webhtv/dev1/webhtv/app/src/main/java/com/fongmi/android/tv/api/SubtitleServiceSource.java` and `SubtitleServiceSetting.java` is the protocol reference.
- Keep settings backward-compatible: missing source fields deserialize to disabled/empty, empty keys never produce requests, and OpenSubtitles/SubSource header credentials require printable ASCII.
- Never include user API keys or key-bearing request URLs in logs or surfaced errors.
- Bound the in-memory MPV loaded-track cache to the current media session and clear its reusable entries when opening a different media item.
- No new packages or Android repository edits.

## Verification
- Unit tests cover all six provider request/response mappings, authentication, invalid hosts, ZIP/direct resolution, disabled-by-default settings, and secret redaction.
- Controller policy tests cover reuse of a loaded track and a cache miss that performs a normal add; existing MDK/track tests remain green.
- Run the focused subtitle test group, targeted player-controller tests, and `flutter analyze` for changed Dart files.
- No live service availability claim; provider tests use local mock responses.
