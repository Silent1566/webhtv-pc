# MDK Playback Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development. Steps use checkbox syntax.

**Goal:** Add a real selectable MDK core without regressing existing MPV playback.

**Architecture:** Reuse media-kit PlatformPlayer as the playback seam and keep MDK-specific state translation in one adapter. Lead freezes preference and texture interfaces, then dispatches three disjoint downstream tasks and owns controller/page integration and acceptance.

**Tech Stack:** Flutter 3.47.5 / Dart 3.13.4, media_kit 1.2.6, fvp 0.40.0, official pinned MDK SDK.

**Spec:** docs/superpowers/specs/2026-11-29-mdk-playback-core-design.md

## Global Constraints
- MPV remains default; stable playbackCore=mpv|mdk; invalid/old values fall back to MPV.
- Core selection applies after reopening the player, not an in-place surprise replacement.
- Windows first; Linux build compatibility preserved; no untested platform claims.
- Preserve existing proxy/headers/history/OSD/danmaku/window/queue flows. No custom runner playback subsystem or video_player rewrite.
- MPV-only options must be explicitly unsupported on MDK, with persisted values retained for switching back.
- Pin fvp 0.40.0 and native SDK URL/SHA-256; no floating nightly acquisition in release builds.
- Existing Material/shared glass/borderless styling, no real-time video BackdropFilter.
- At most 3 runs per delegated brief; no commits, pushes, nested delegation or out-of-boundary edits. Reads/test runs unlimited inside scope.

### Task 0: Lead preference and texture seam
Files: core/player_core.dart, core/player_options.dart, services/texture_playback_backend.dart, test/player_core_options_test.dart.
Produces the exact interfaces in Spec.
- [ ] Write RED tests with existing serialization API: expect(PlayerOptions.fromJson({'playbackCore':'mdk'}).toJson()['playbackCore'], 'mdk'); old/invalid maps expect 'mpv'; copyWith(cache:false) and normalized preserve 'mdk'; MDK preferences differ from MPV.
- [ ] Run flutter test --no-pub test/player_core_options_test.dart and confirm missing-core assertions fail.
- [ ] Implement PlayerCore and all PlayerOptions value-semantic paths; write the texture interface verbatim from Spec.
- [ ] Add typed copy/equality tests, rerun RED if required and GREEN with phase7_settings_mapping_test.dart.

### Task 1: MDK adapter and texture renderer
Files: create services/mdk_player.dart, ui/mdk_video.dart, test/mdk_player_test.dart, test/mdk_video_test.dart, test/mdk_native_playback_test.dart; optional internal files only under services/mdk/ and test/support/mdk/.
Consumes: PlayerOptions and TexturePlaybackBackend. Produces: MdkPlatformPlayer and MdkVideo signatures from Spec.
- [ ] Load TDD; examine official archive's player/events/texture APIs. Write minimal behavior tests at the real adapter seam before implementation. A fake may replace only the slow native boundary, not adapter behavior.
- [ ] Run RED tests and retain concrete failure output.
- [ ] Implement lazy FVP construction, per-open generation/cancellation, state+stream translation, prepare(Media.start), per-open headers reset, hardware/software decoder selection, seek/stop/play/pause/rate/volume/tracks/metadata/subtitle text/offset/screenshot, safe idempotent disposal.
- [ ] Implement overlay-compatible MdkVideo using texture/size listenables and supplied fit/aspect/subtitle configuration; no independent gestures or control UI.
- [ ] Run GREEN tests, native fixture test if dependencies available, and targeted analysis; report exact commands/evidence and any SDK-dependent gap.

### Task 2: Playback settings core selection
Files: modify ui/settings_detail_pages.dart; create test/player_core_settings_test.dart; optional modify test/advanced_settings_switch_test.dart and test/phase8_settings_entries_test.dart only for necessary behavioral contracts.
Consumes: PlayerOptions.playbackCore and PlayerCore values. Produces: persistent core picker key settings-player-core-menu, reopen timing text, MPV capability gating.
- [ ] Capture Before only if altering existing visual styling; load impeccable craft floor just before UI edit.
- [ ] Write RED widget tests that choose MDK, verify real UiPreferencesStore reload and retained unrelated/MPV-only values; verify MPV-only controls are disabled/marked and re-enabled on switch-back.
- [ ] Add an incumbent-style ListTile/PopupMenuButton core selector above hardware decoding. Show MPV and MDK descriptions and reopening timing, not a fake success indicator. Disable/mark MPV-only sound/HDR/cache fields without clearing preference values.
- [ ] Run GREEN and relevant settings regressions, capture After at 1024x640 dark/light and verify no overflow and usable keyboard focus.

### Task 3: Reproducible native SDK deployment
Files: scripts/mdk-sdk.lock.json; scripts/prepare_mdk_sdk.ps1; scripts/prepare_mdk_sdk.sh; apps/desktop-flutter/windows/mdk_sdk_config.cmake; apps/desktop-flutter/linux/mdk_sdk_config.cmake; existing windows/CMakeLists.txt and linux/CMakeLists.txt; docs/mdk-runtime.md; tests/mdk_sdk_preparation_test.py (or existing script-test language). Optional workflow/script files only if required and approved by Lead via hand_back.
Consumes: official fvp 0.40.0 cmake/deps.cmake FVP_DEPS_URL/FVP_DEPS_ARCHIVE/FVP_DEPS_SHA256. Produces: immutable hash-checked SDK cache and build-time configuration wired before Flutter plugin loading.
- [ ] Verify official immutable archives/version and Flutter licensing initialization, downloading only trusted SDK artifacts.
- [ ] Test preparation with controlled local archives: valid cache accepted, checksum mismatch rejected, failed download does not replace good artifact, timeout and atomic install behavior.
- [ ] Implement pin/cache/prep and CMake setup following repository native dependency preparation patterns, not patching the shared pub cache.
- [ ] Prepare Windows SDK in .local, verify SHA and DLL inventory; validate CMake variables and Linux script syntax/tested behavior. Document licenses and remaining platform limitations.

### Task 4: Lead integration and acceptance
Files: pubspec.yaml/pubspec.lock and generated plugin registrants where Flutter requires; ui/player_controller.dart, ui/player_page.dart, ui/player_menu_sections.dart if necessary; focused controller/page/core tests; README.md and lead design evidence.
Consumes the accepted output of Tasks 1-3.
- [ ] Add exact fvp dependency and pub get before adapter test runs, coordinating build/shared-cache use.
- [ ] Write RED tests that selected MDK reaches the adapter while MPV remains unchanged, that page replacement retains current core, and unsupported operations do not advertise success.
- [ ] Wire factory/core selection, nullable MPV video-controller path, texture rendering, subtitle/audio offsets, active-core capabilities and gesture subscription via PlayerController.player. Preserve native MPV start-option and disposal paths.
- [ ] Review each child diff against its criteria; route every discovered defect back to its owner with concrete evidence.
- [ ] Run final analysis, selected controller/proxy/tracks/navigation/volume/page/settings regressions, real MDK native MP4/HLS/header/clock/seek/first-frame/error/disposal tests and Windows release build. Verify deployed dependencies.
- [ ] Read final diff and evidence; update README core/deployment facts; leave changes uncommitted for user review and hand off outcome plus honest limitations.
