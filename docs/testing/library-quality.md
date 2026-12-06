# Library quality: measurements and visual baselines

These opt-in fixtures capture the current HIG-refined library UI without changing
production behavior or the ordinary `test/` suite. The interface contract is
[`2026-12-05-library-quality.md`](../superpowers/plans/2026-12-05-library-quality.md).
They are not native Windows certification or a release-performance gate.
See the [initial two-run benchmark snapshot](library-quality-baseline-2026-12-05.md).

## Prepare the environment separately

The runner does not install packages, download a toolchain, resolve pub
dependencies, rewrite CI, or repair a missing environment. Use an already
provisioned SDK, Flutter engine cache, resolved app dependencies
(`apps/desktop-flutter/.dart_tool/package_config.json`), and native libraries.
Its Flutter invocations use `--no-pub --concurrency=1`. A first-use SDK may itself
need initialization/downloads: do that separately, not during measurement.

The existing `.github/workflows/desktop-ci.yml` Linux dependency setup is a
reference, not a new workflow requirement. It provisions Flutter 3.47.5,
`flutter pub get`, native GTK/MPV libraries, and `fonts-noto-cjk` (alongside
packaging/build dependencies). Those preparation steps may need administrator
access/network and are outside this runner and this test-only change. Do not
blindly run the full packaging pipeline just to compare goldens.

### Reproducible Linux visual pins

The fixture-owned `apps/desktop-flutter/tool/library_quality/visual_environment.json`
is the strict local manifest. Missing/wrong prerequisites fail, including in
update mode; do not edit pins merely to make a failing comparison pass.

| Component | Required value |
| --- | --- |
| Host renderer | Linux headless Flutter test; DPR 1 |
| Flutter / Dart | 3.47.5 / 3.13.4 |
| Framework revision | `6a19cca56475dbfba1478ee68d7bd0c2ef891da1` |
| Engine revision | `af7e796e161ae0bb1ff0758c71a7105418bd9ded` |
| CJK font | Real `NotoSansCJK-Regular.ttc` |
| Font SHA256 | `b76b0433203017ca80401b2ee0dd69350349871c4b19d504c34dbdd80541690a` |

Both fixtures verify the font bytes. Supply `LIBRARY_CJK_FONT` with an absolute
path to those exact bytes if the default
(`/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc`) is unavailable. It
is a process environment variable, not a
dart-define; the runner forwards it unchanged. Relative font paths are therefore
interpreted by the fixture from `apps/desktop-flutter`, not the caller directory.
Do not use Ahem, a system fallback, a synthetic font, or a similarly named font
with a different hash. Check the provisioned font with `sha256sum`.

Native `libmpv.so.2` and its transitive dependencies must be loadable even though
the fixtures do not play real media. This workspace has a provisioned MPV closure
under `.local/libmpv-full/usr/lib/x86_64-linux-gnu`. The runner leaves
`LD_LIBRARY_PATH` untouched; explicitly set it when needed. A loader error is an
environment failure, not a benchmark result. These checks do not need a packaged
Windows app or actual video playback.

## Run from any working directory

Set `REPO` to the absolute checkout path (spaces are supported):

```bash
REPO="/absolute/path/to/webhtv-pc"
export LD_LIBRARY_PATH="$REPO/.local/libmpv-full/usr/lib/x86_64-linux-gnu"
export LIBRARY_CJK_FONT="/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"

bash "$REPO/scripts/check_library_quality.sh" visual
bash "$REPO/scripts/check_library_quality.sh" benchmark
bash "$REPO/scripts/check_library_quality.sh" all
# Omitting the mode also runs all.
```

`all` runs the benchmark first, waits for it to finish successfully, and then
compares visuals. A benchmark failure stops `all` before visual execution. SDK
nonzero exit codes propagate unchanged. Invalid modes, extra arguments, invalid
numeric settings and runner preflight errors return 2. There is no arbitrary
Flutter argument passthrough: only `update-visual` adds `--update-goldens`.

By default the executable is `$REPO/.tools/flutter/bin/flutter` (equivalent to
`../../.tools/flutter/bin/flutter` from the app). To use a prepared alternative:

```bash
FLUTTER_BIN="/path with spaces/flutter/bin/flutter" \
  bash "$REPO/scripts/check_library_quality.sh" visual
```

`FLUTTER_BIN` is a single executable path/name, never a command plus flags. A
relative executable path resolves from the caller directory; a bare name uses
`PATH`. It does not waive the visual SDK pins. Invoke the runner by its actual
checkout path rather than by a symlink located outside the checkout.

## Benchmark outputs and sampling

The runner invokes
`tool/library_quality/library_performance_test.dart`, mapping these environment
variables to the same-named dart-defines:

| Variable | Default | Runner safety bound |
| --- | --- | --- |
| `LIBRARY_BENCH_SAMPLES` | 7 | Integer 1–100 |
| `LIBRARY_BENCH_WARMUP` | 2 | Integer 0–100 |

Empty strings, signs, fractions, leading zeros and out-of-range values fail
before the SDK starts. These limits prevent accidental runaway execution;
they are not product-performance thresholds. Visual-only modes ignore benchmark
settings and do not allocate benchmark output directories.

The runner reserves a unique directory under the git-ignored
`apps/desktop-flutter/build/library_quality/run.XXXXXXXX/` and passes
`--dart-define=LIBRARY_BENCH_OUTPUT=<directory>/benchmark.json`. It prints that
path before launching Flutter. Unlike direct fixture invocation without an
output define, the runner intentionally retains a JSON artifact.

For an explicit destination, its parent must already exist and the destination
must not exist at all, even if empty. Files, directories and dangling symlinks
are refused; nothing is deleted or reused. Relative paths resolve from the caller
directory. A failed run can leave an empty directory or partial artifacts: the
runner never cleans any output, and a retry must use a new destination.

```bash
# /absolute/path/to/evidence already exists; full-run-01 does not.
LIBRARY_QUALITY_OUTPUT_DIR="/absolute/path/to/evidence/full-run-01" \
LIBRARY_BENCH_SAMPLES=7 LIBRARY_BENCH_WARMUP=2 \
  bash "$REPO/scripts/check_library_quality.sh" benchmark

# Wiring smoke only, not reportable quantitative sampling:
LIBRARY_BENCH_SAMPLES=1 LIBRARY_BENCH_WARMUP=0 \
  bash "$REPO/scripts/check_library_quality.sh" benchmark
```

### Interpretation and provenance

The fixture covers actual Browse, History and Favorites page work and direct
`posterCaptionExtent` calculations at 100/1000/5000 captions. Fixture preparation
is deterministic and excludes network/poster decoding; actual counts and
virtualization/behavior assertions matter. The in-memory History fixture
returns all N records despite the page's default request limit of 100; this
stresses grouping/rendering without measuring or changing production storage.
The fixture separates first build, scroll, resize, text-scale change and
History search. Refer to the JSON measurement boundaries for what each
stopwatch includes and for separate setup/settle measurements. First build
means mount-cold, not process-cold: it uses an existing process and font/JIT
caches. Warmup observations are separate from the measured summary.

Retain environment metadata, actual item counts, raw microsecond samples and
median/p95/min/max together. Do not report only the best run. For small sample
counts a p95 is a tail order statistic, not a precise long-run latency estimate;
inspect raw spread and repeatability. Record revision **and dirty-tree state**,
SDK/engine, host/CPU, sample/warmup counts, relevant environment, command, and
other host activity alongside results. The accepted baseline is based on current
uncommitted HIG changes, not a historical before/after improvement claim.

Full runs use 7 samples and 2 warmups, repeated twice in separate destinations,
**serially and exclusively after other worker/test activity stops**. The runner
serializes its own fixtures, not independent shell invocations or other apps.
Do not run benchmark processes in parallel, including alongside visual
capture, builds or analyzer jobs. Coordinate exclusivity externally. Warmup is
not proof of a warm production cache, and one-sample smoke is not a baseline.

These are debug widget-harness wall-clock elapsed measurements, not
profile/release frame timings, true GPU raster/frame timings, FPS/jank
certification, real database throughput or native Windows evidence. Scheduling,
GC, software rendering and host load affect them. Like
`tool/style_spike_perf/glass_raster_bench_test.dart`, report only what the harness
actually measures. No arbitrary absolute performance threshold is enforced.
Native Windows/profile/release GPU measurement requires a separately scoped
real-device experiment; do not relabel this JSON as such evidence.

## Visual scenario matrix: 24 exact Linux baselines

Run `tool/library_quality/library_visual_baseline_test.dart` through `visual`.
Goldens live under `tool/library_quality/goldens/linux/`, outside ordinary test
discovery. For **each** of Browse, History and Favorites, capture this matrix:

| Viewport (logical px) | Text scale | Contrast | Themes | Cases/page |
| --- | --- | --- | --- | --- |
| 1280 × 900 | 1× | Normal | Dark, light | 2 |
| 640 × 900 | 1× | Normal | Dark, light | 2 |
| 640 × 900 | 2× | Normal | Dark, light | 2 |
| 640 × 900 | 2× | High contrast | Dark, light | 2 |

Total: 3 pages × 8 cases = 24. DPR is always 1; 2× is **text scale**, not DPR.
The fixtures use an opaque background, real CJK glyphs, deterministic data/time,
no network, and actual Dock/tail layout. Comparisons are exact, with no tolerated
pixel-difference percentage and no silent baseline creation. These are additive
current-state Linux baselines, not old historical Before images or a guarantee
of identical rasterization on Windows/macOS.

### Intentional update and review

1. Reproduce the failure with `visual` in the pinned environment. Inspect
   expected/actual/diff artifacts and decide whether the UI change is intended.
   Missing fonts/SDK pins must be repaired, not blessed as a new baseline.
2. Only after an intentional UI change is approved, run:
   `bash "$REPO/scripts/check_library_quality.sh" update-visual`.
   This is the sole runner mode enabling standard `--update-goldens`.
3. Review all changed images at their declared viewport/theme. Check CJK glyphs,
   long captions, text scaling, high contrast, card clipping, Dock and tail
   spacing. Keep reviewed before/after captures for a regression-risk UI change.
   For this initial baseline, note that no reliable historical Before exists.
4. Confirm the expected 24 images, opaque pixels and dimensions. Run `visual`
   twice and compare SHA256 manifests before/after: normal comparisons must not
   rewrite goldens. A mismatch must fail rather than update automatically.
5. Review the image diff and associated source change together. Never bulk
   accept goldens merely because a test failed. Do not update the manifest to
   accommodate an accidental environment drift.

## Runner self-test (no real Flutter)

```bash
bash -n "$REPO/scripts/check_library_quality.sh"
bash -n "$REPO/scripts/test_library_quality_runner.sh"
bash "$REPO/scripts/test_library_quality_runner.sh"
```

The test copies the unchanged runner into an isolated `mktemp` repository with
spaces and a mocked SDK. It checks mode/order/argument behavior, output safety,
font forwarding, validation and preservation of SDK failures without concurrent
Flutter work. Its EXIT trap verifies the absolute harness-owned temporary root
before removing it. It never consumes or deletes a user-supplied directory.
Mock success validates orchestration only; full fixture acceptance, golden review
and quantitative measurements remain separate checks.
