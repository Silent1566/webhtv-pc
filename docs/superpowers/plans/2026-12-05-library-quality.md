# Large-library measurement and visual baseline

## Decision record
- User chose large media-library performance measurement + visual regression baselines after the two accepted HIG rounds. L2-Clear, Fan-out with three disjoint tasks; no product/UI decision pending.
- Preserve current production behavior and all uncommitted prior work. Test/tool/docs-only; no caches, runtime hooks, dependency changes, CI rewrites, real DB/user data, or commit/push. Existing build_android_execution and build_exec are unrelated.
- Headless Linux Flutter3.47.5/Dart3.13.4 measurements are widget-harness elapsed time, not release/native GPU frame timing. No absolute FPS/jank certification. Full quantitative runs are Lead-only, serial, after worker activity stops.
- Freeze public test/tool seams below. Runtime environment: real NotoSansCJK-Regular.ttc SHA256 b76b0433203017ca80401b2ee0dd69350349871c4b19d504c34dbdd80541690a, app-pinned Flutter revision6a19cca56475dbfba1478ee68d7bd0c2ef891da1 / engine af7e796e161ae0bb1ff0758c71a7105418bd9ded. Missing/wrong visual prerequisites fail, not silently use substitute glyphs.

## Frozen interfaces
Run from apps/desktop-flutter; explicit opt-in fixtures live outside test/ to avoid altering ordinary Windows test runs.
- Performance: tool/library_quality/library_performance_test.dart; dart-defines LIBRARY_BENCH_SAMPLES (default7,1..100), LIBRARY_BENCH_WARMUP (default2,0..100), LIBRARY_BENCH_OUTPUT (optional JSON path; fail on existing file). Output schema includes environment, actual item counts, per-scenario raw microseconds, median/p95/min/max, and measurement boundaries. Default creates no authored output file.
- Visual: tool/library_quality/library_visual_baseline_test.dart; exact matchesGoldenFile against tool/library_quality/goldens/linux/. Use only standard --update-goldens for intentional update. Strict local visual environment manifest at tool/library_quality/visual_environment.json. Optional process env LIBRARY_CJK_FONT supplies same pinned font bytes at another path.
- Runner: scripts/check_library_quality.sh [benchmark|visual|update-visual|all], default all. FLUTTER_BIN optional explicit executable; otherwise repo .tools/flutter/bin/flutter. No downloads/installs. LIBRARY_QUALITY_OUTPUT_DIR optional benchmark destination (new path); LIBRARY_BENCH_SAMPLES/WARMUP env map to fixture defines; LIBRARY_CJK_FONT forwarded unchanged. Only update-visual permits baseline update; all means benchmark then visual (serial).

## Tasks and boundaries
### performance — run1/3 accepted
Writes only new tool/library_quality/library_performance_test.dart, performance-specific helpers under tool/library_quality/performance_*.dart (at most3 source files total), and .superpowers/sdd/2026-12-05-library-quality/performance/ (at most4 authored evidence files).
Measure actual Browse/History/Favorites page work and direct posterCaptionExtent at100/1000/5000 captions. Prebuild deterministic fixtures, no network/poster decoding. Verify actual page counts (avoid hidden history100 cap). Separate first build, scroll, resize, scale changes, and history search; assert behavior/virtualization, then report elapsed samples honestly. No production or shared-fixture writes. Worker runs one-sample smoke, not publishable quantitative full runs.
### visual — run3/3 accepted (runs1/2 interrupted before authoring)
Writes only new tool/library_quality/library_visual_baseline_test.dart, visual_*.dart helper and visual_environment.json (at most4 source/manifest files), 24 PNG baselines under goldens/linux/, and at most4 authored evidence files in the visual evidence dir.
24 scenarios: three pages × [wide1280x900/1×/normal dark+light; narrow640x900/1×/normal dark+light; narrow640x900/2×/normal dark+light; narrow640x900/2×/highContrast dark+light], DPR1. Real CJK, opaque background, deterministic dataset/time/no network, actual Dock/tail contract. Exact comparison; verify ordinary run twice doesn't rewrite goldens and intentional mismatch fails. New current-state baseline, not historical Before.
### runner-docs — run1/3 accepted through real visual and benchmark runs
Writes only scripts/check_library_quality.sh, scripts/test_library_quality_runner.sh, docs/testing/library-quality.md, and at most4 authored evidence files in runner evidence dir (source/docs cap3).
Wrapper implements frozen interfaces and preserves nonzero test exit; explicit mode validation, cwd safety/paths with spaces, no implicit baseline creation, document environment prep/manual baseline review and honest performance scope. Mock SDK negative/argument tests in isolated self-cleaned fixture. No workflow/dependency changes.

## Independent read-only review — run1/3 complete
Read new performance/visual fixtures, runner/tests/docs and their direct production interfaces; no source writes or Flutter/test processes. At most1authored report under .superpowers/sdd/2026-12-05-library-quality/reviewer/. Check false-green goldens, exact environment/fonts, accurate timing boundaries/counts, runner failure propagation and scope. Lead retains single acceptance authority.

## Lead acceptance — run1/3 passed
- Independently inspect final diffs and exact environment; ordinary tests remain unaffected.
- Review representative current-state captures; confirm24baselines dimensions/opaque pixels and SHA unchanged after comparison.
- Independently prove wrong/missing font and altered golden fail without modifying production or accepting the mismatch.
- Run measured benchmark twice serially with7samples/2warmups, retaining JSON/logs; report raw spread and cold vs warm boundaries. Any concrete production concern is routed for scope before shipping, not silently noted as fixed.
- Check all new-source analyzer/format, runner self-tests, and risk-relevant existing card/accessibility regressions.
- Save report and reproduction commands; Linux-only golden/platform and absence of native Windows/GPU certification remain explicit.

### Outcome

- Lead verified two serial benchmark runs (51 × 7 measured observations and 51 × 2 warmups each), independently checked all distributions and actual item counts, and published the [snapshot](../../testing/library-quality-baseline-2026-12-05.md).
- Two independent ordinary visual passes (25 standalone cases; 89 cases in the joint regression run) preserved all 24 baseline hashes. Missing font, wrong font, and an isolated one-pixel mismatch failed as intended. Image dimensions and opacity were checked for all 24 cases.
- Format/analyze, runner self-test and the 533 production Dart fingerprints passed. The synthetic size-dependent caption cost is a native-profiling lead, not a diagnosed production regression or an optimization in this scope. No newly introduced defect found.
- Local proof: `.superpowers/sdd/2026-12-05-library-quality/lead-review.md`, `reviewer/report.md`, runner/fixture logs and raw JSON in that directory.

## Common limits
Per brief: at most3runs total, no banking; commands/read/test runs unlimited within boundary; source/evidence caps above accumulate across runs, normal runner/cache outputs and unmodified fixture-owned auto-cleaned temp files excluded. No child delegates. Children own complete scope, report ready|hand_back|blocked|failed with paths, commands/results and concrete limitations. Lead owns plan, acceptance report and aggregate summary.
