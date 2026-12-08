# Media specification badges

## Decision record
- Approved: detail pages label metadata-only claims as 来源标注; playback uses available measured resolution/codecs/channels first.
- Excluded: probing additional streams, network calls for badges, persistent spec caches, automatic HDR/Atmos verification.
- Existing worktree: wt/dev3. Preserve untracked build_android_execution/, build_exec/ and marcomovie-assessment.md.
- Acceptance: unknowns stay hidden, measured groups suppress conflicting source groups, no stale badges across playback changes, no new dependencies.

## Topology and task book
Hybrid: Lead implements and freezes the shared pure rules and additive widget. Two children then adapt detail and playback in disjoint files. Lead owns final review and regression verification.

### 1. Shared seam (Lead, run 1)
- Add lib/core/media_spec.dart: MediaSpecKind, MediaSpecBadge, parseSourceMediaSpecs, mediaSpecFilename, measuredMediaSpecs. No Flutter or I/O dependencies.
- Add lib/ui/media_spec_badges.dart: additive wrapping labels, explicit provenance, existing FollowingBadge/theme tokens; measured groups replace matching source groups.
- Add test/media_spec_test.dart and test/media_spec_badges_test.dart. Run red then green with ../../.tools/flutter/bin/flutter test --no-pub --reporter expanded.
- Source resolution/codecs/dynamic range/audio/channels use bounded explicit tokens, deduplicated per family; URL parsing reads only filename, not hostname/query/fragment. Real dimensions display exact width×height, not guessed quality tiers.
- Measured inputs: width, height, videoCodec, audioCodec, channels. No HDR/DV/Atmos inference from codec/pixel format. Null and invalid values produce no badge.

### 2. Detail adapter (child, run 2/3)
- Boundary: lib/ui/browse_pages.dart; dedicated new detail media spec tests only.
- Selected line/episode names and filename plus source title/remarks; metadata claims remain marked 来源标注. No original video fetch, no lineup-wide verification claim.
- Reuse existing detail fixture seams. Verify source-only labels, unknown/empty behavior, line/episode updates and no added player-resolution calls.

### 3. Playback adapter (child, run 2/3)
- Boundary: lib/ui/player_page.dart, lib/ui/player_controller.dart; dedicated new playback media spec tests only.
- Reuse observed active media parameters; source fallback explicitly separate from measured values. No probing or persistence.
- Gate/reset measured data across source/episode/open/error transitions; test actual overrides source and no previous-session residue. Include only current valid track data, not invented defaults.

### 4. Acceptance (Lead, run 2)
- Read every final diff, run focused unit/widget tests plus nearby detail/player regressions, analyze changed files and git diff --check.
- Inspect additive widget captures at desktop and narrow widths in light/dark themes. Additive UI does not require Before captures; capture After as evidence.
- Route every found defect to its owner and rerun affected checks before delivery. No commits unless requested.

## Evidence and review log
- Baseline: detail_play_label_test.dart: 32 passed before implementation.
- Core test-first evidence: media_spec_test.dart first failed on the stubs; 2 new precedence/URL assertions failed before their targeted fixes.
- Core verification: flutter test test/media_spec_test.dart test/media_spec_badges_test.dart — 13 passed; flutter analyze on four seam files — no issues.
- Core implementation freezes into API signatures in source files; source claims prefer first descriptive input before fallback remarks; URLs must be reduced locally to a safe filename.
- Detail run 1: +33 additive production lines; 10 new tests. Lead independently reviewed selected/raw episode mapping, projected indices and external-source remarks guard; removed one unrelated formatting hunk through owner.
- Lead independent detail/core verification: 73 passed across media_spec, media_spec_badges, detail_media_spec, detail_play_label, detail_history_refresh, history_detail_entry_performance. Log /tmp/webhtv-media-spec-lead-detail.log.
- Lead inspected actual detail After captures at 1200×900 and 640×900: source label legible, no new overflow, layout controls preserved. Files /tmp/webhtv-media-spec-detail-after-{1200,640}.png.
- Environment issue routed/resolved: native regression needs LD_LIBRARY_PATH=$PWD/../../.local/libmpv-full/usr/lib/x86_64-linux-gnu from app directory; provisioned library exists, re-run passed.
- Detail run 2 accepted by Lead: guarded raw source title fallback added after remarks; no original-source title/remarks leak to external lines. 12 focused tests and combined final regression passed.
- Player run 1 review fixed filename-vs-line precedence, raw w/h fallback, snapshot-only generation gating without altering OSD state, and unambiguous single-auto-track codecs.
- Native mpv smoke uses local synthetic media under /tmp; revealed auto-selected sole audio track with current parameters was omitted from measured codecs. Routed/fixed: allow only unambiguous current sole-track metadata, never an arbitrary multi-track choice. Native smoke independently passed 1/1 after fix. Headless fixture needs vid=auto and video-controller initialization completion; no product probing added.
- Lead inspected refreshed player After captures at 1280×720 and 440×720, with MaterialIcons loaded: source HDR/Atmos and current exact dimensions/codecs/channels clearly separated, controls preserved.
- Final safety review resolved multi-track ambiguity handling: ambiguous codec does not suppress already-known active dimensions/channels; explicit disabled tracks remain hidden. Owner supplied focused tests; Lead re-read final getter and independently reran regressions.
- Final Lead acceptance run 1: 228 tests passed (/tmp/webhtv-media-spec-lead-final-tests.log), real-native MPV smoke 1 passed (/tmp/webhtv-media-spec-native-smoke-final.log), all 9 changed code/test files analyzer-clean (/tmp/webhtv-media-spec-lead-final-analyze.log), git diff --check clean.
- Read-only independent review media-spec-review run 1/3: 34 dedicated tests passed; one P2 defect, original-source title claims leak into external player lines (player_page.dart:6577–6578; request retains original name at browse_pages.dart:4775/4781, route map at :4789). Lead verified and routed to player-specs run 2 for active lineRoutes guard plus direct/switch regressions. No other actionable findings. No Session model allowlist recorded (Unlisted); explicit review route deepseek-official/gpt-6-astra.
- Playback run 2 accepted: active lineRoutes guard excludes both original vodName/title fallbacks for external lines. Two test-first regressions reproduced original claim leakage and now pass, covering direct external playback and switching from the original line. External AAC, Dolby Vision and HEVC source tags remain.
- Final Lead verdict: accepted after run 2. 328 targeted regressions passed (/tmp/webhtv-media-spec-lead-final-r2-tests.log); real MPV smoke 1 passed (/tmp/webhtv-media-spec-native-smoke-final-r2.log); all 9 changed code/test files analyzer-clean (/tmp/webhtv-media-spec-lead-final-r2-analyze.log); git diff --check clean. Rework changes only source filtering and tests, so earlier accepted captures still apply. No unresolved review finding; no commits.
