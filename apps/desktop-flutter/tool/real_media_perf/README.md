# Real media native probe (explicit opt-in)

This tool mounts **production** HistoryPage, FavoritesPage, BrowsePage and, when
resolution succeeds, PlayerPage on a real AppState backed by a fresh private copy.
It is **not** a full-shell/startup benchmark, an integration_test mock, a standalone
mpv benchmark, or a video-FPS measurement. Production code is unchanged.

## Run serially from repository root

Verify the fixed snapshot and available local Flutter/profile artifacts. Never
run against an original profile. With the repository toolchain:

    PYTHONDONTWRITEBYTECODE=1 python3 apps/desktop-flutter/tool/real_media_perf/test_support.py
    .tools/flutter/bin/dart apps/desktop-flutter/tool/real_media_perf/seek_test.dart
    .tools/flutter/bin/dart format --output=none --set-exit-if-changed apps/desktop-flutter/tool/real_media_perf
    (cd apps/desktop-flutter && ../../.tools/flutter/bin/flutter analyze --no-pub tool/real_media_perf)
    PYTHONDONTWRITEBYTECODE=1 python3 apps/desktop-flutter/tool/real_media_perf/run.py --opt-in --build
    PYTHONDONTWRITEBYTECODE=1 python3 apps/desktop-flutter/tool/real_media_perf/run.py --opt-in --run run-NEW
    PYTHONDONTWRITEBYTECODE=1 python3 apps/desktop-flutter/tool/real_media_perf/report.py run-NEW

Use an unused alphanumeric/hyphen run label. The runner refuses to reuse a profile.
Set `PROBE_LIBRARY_ONLY=1` before the run command to measure the three library
pages without opening a player. Do not run two probes or rebuild during a run.
If the native app aborts or times out, the runner prints its receipt and exits
nonzero; run the report command separately if raw data exists.
Build uses the repository SDK, --profile, --no-pub and existing sysroot, parallelism=2.
Private `builds/<build>/` stores the build command, log and source hash manifest;
`build-provenance.json` in each run links that manifest to the exact executable
and libapp.so hashes. Mismatched bundles or changed Dart inputs are rejected.
No dependency installation or engine rebuilding. Source-generated plugin files are
saved in memory and restored to the exact pre-build bytes if regenerated differently.

## Isolation

Snapshot: .superpowers/sdd/2026-12-06-real-media-performance/private/snapshot.
Raw files and sanitized summaries both stay under the same root /private/probe.
Set PROBE_PLAYBACK_ONLY=1 to repeat only the first eligible history candidate,
skipping the library and Browse phases. Use a new label for every invocation.
Every run gets fresh HOME, XDG roots, TMPDIR, its own Xvfb display (never :0), and a
private DBus without service activation, so host keyring access cannot occur.
The running copy disables sync server/push/receive/realtime, empties WebDAV,
disables following and update auto-check, removes unused TMDB account settings,
and empties remembered Android connection records. Android execution bindings
remain to identify and reject dependent samples; no ADB executable is on probe PATH.
Do not interpret copied settings disabling as production optimization.

Private files are mode 0600 and directories 0700. Runtime stdout/stderr, raw native
properties and screenshots can contain media identities. Never publish them.
The publication helper accepts only numeric values and enumerated status strings.

## Method and interpretation

- Native AOT verifies kProfileMode=true and asserts=false. The exact startup
  viewport/devicePixelRatio is recorded. Dark production theme is fixed.
- Software Mesa is requested by LIBGL_ALWAYS_SOFTWARE; Impeller backend and mapped
  driver libraries must be checked in runtime evidence. The runner argument
  --enable-software-rendering is a Dart argument on the standard Linux runner,
  **not proof** of a Skia software backend. No claim of hardware GPU is made.
- History, Favorites and Browse each run 2 warmups + 7 measured iterations in one
  process. Browse counts the production listing chosen by selectedTypeId: the
  current category when selected; otherwise the home listing.
  Each scene remounts, but memory/image/network caches are deliberately warm;
  this is not 9 independent cold-process samples. Mount observation includes 1.5s
  settling; playback also waits for position progress. The separately recorded
  action-to-Dart-endOfFrame interval is a proxy, not first paint or presentation.
- Scroll uses the actual largest vertical ScrollPosition.animateTo for 1.4s,
  capped to actual extent, records before/after offsets. This is animated
  production scrolling, not synthesized pointer gesture latency.
- Search+clear observation invokes the real TextField onChanged and includes
  700/300ms settling. Its separate Dart endOfFrame proxies are not search latency;
  input/IME, raster and presentation are not measured by those proxies.
- Decoded poster count counts real PosterImage subtrees containing a RenderImage
  with non-null ui.Image. It is not a unique URL or request success count.
  Built poster widgets can include offscreen/cache entries, not just visible cards.
- Browse calls real AppState.selectSite/loadHome and mounts production BrowsePage.
  Executable/Android-dependent source types are classified unavailable, not mocked.
- The rerun selects only the first real history candidate with retained source
  context (sample-01; up to three were explored in the earlier run). Types 0/1/4
  only; Android-bound entries rejected. No synthetic/local media substitute.
- Each candidate has a 90s outer bound (timeout aborts the whole application
  workflow; there is no uncontrolled fallback to another concurrently resolving
  sample). Resolver has 25s timeout, initial progress wait is bounded.
- Viable candidate: one warmup, three measured runs; each continuous observation
  lasts at least 20.5s with screenshots outside the window. Progress requires
  at least 10s of position advancement. Seek uses the actual PlayerProgressSlider
  callbacks to jump +30s, only when at least 10s remain after the target. Recovery
  requires two increasing raw position samples within ±3s of the target, at least
  20s ahead of pre-seek, in the 8s window. Recovery is timed to the second sample.
  Buffering time integrates the initial engine state and in-window transitions.
  Unknown initial state yields null. Error strings stay in raw evidence; fixed
  category counts do not establish either harmlessness or playback failure.
  A position advance is a **progress proxy**, never a first-presented-frame claim.
  Player discovery observes the original playback setting via real Video or
  MdkVideo widgets; no backend is forced. MDK first-render notifications are
  counted when observed, but late subscription can miss them and they do not
  attest to display presentation. Width/height come from real player state.
- Native property queries are capability probes; empty/missing values mean
  unavailable. Raw properties do not by themselves validate decoder drop metrics.
- FrameTiming asynchronous batches are assigned by vsyncStart timestamps against
  phase start/end, never delivery time. Pooled build/raster/totalSpan stats include
  count, nearest-rank p50/p95/max, >16670us count (60Hz reference, not a guarantee).
  Pools include only result=ok measured phases; raw and per-phase data retain
  warmups, N/A and failures with their result counts.
  Cross-boundary frames are assigned to their start phase. Final 2s drain excluded.
- Resource samples are /proc application PID only, with starttime identity,
  monotonic_ns timestamps, 0.5s target interval. CPU: one core=100%. RSS is resident
  process memory. Owned child CPU/RSS is unavailable, not silently included.
  Whole-run resources include bootstrap and drain; not phase-attributed.
- Normal AppState dispose and window close are attempted. Teardown warnings and
  nonzero exits are retained even if scene measurements completed. Runner timeout
  is 600s and kills only owned process groups. No forced-success exit or suppression.

## Acceptance evidence

Keep every attempted run, including loader failures. Save build command/log,
binary and libapp.so hashes, snapshot hash equality, source/original/generated
manifest comparisons, raw phases/frames/events/media, resources, private captures,
and sanitized numeric report. A successful build alone is not measurement acceptance.
Unavailable Browse/playback and shutdown failures must remain visible in handoff.
