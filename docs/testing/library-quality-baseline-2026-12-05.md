# Large-library benchmark snapshot — 2026-12-05

Two fresh Flutter test processes on the same Linux x86-64 VM, run serially at
17:34–17:41 UTC after other fixture work ended. Host: QEMU Virtual CPU, 10 logical
CPUs, kernel 6.17.0-41-generic. Flutter 3.47.5 / Dart 3.13.4 with the SDK and
font bytes pinned in the [runbook](library-quality.md#prepare-the-environment-separately).
This is the HIG-refined working tree based on `cc682e11907f`, not a measurement
of that commit by itself or a before/after comparison.

Each run has 51 scenarios (39 actual page paths, 12 isolated caption calls),
7 measured observations and 2 warmups per scenario. Figures below are elapsed
**debug widget-harness** milliseconds, shown as **run 1 / run 2**. The stopwatch
excludes setup and settle; JSON keeps these separately. First mount means a
fresh widget tree, not a cold process. The widget harness reports
`ThemeData.platform == TargetPlatform.android`; it is not a native desktop
session. With 7 samples, nearest-rank p95 equals the maximum for that run;
the last column shows both min–max ranges.

## Actual library pages

| Page | Operation | 100 median | 1,000 median | 5,000 median | 5,000 min–max |
| --- | --- | ---: | ---: | ---: | ---: |
| Browse | First mount | 115.3 / 115.1 | 107.4 / 116.1 | 425.7 / 382.7 | 361.4–827.4 / 366.2–411.7 |
| Browse | Scroll | 64.7 / 60.0 | 34.9 / 46.3 | 28.0 / 35.3 | 21.4–39.7 / 20.4–39.3 |
| Browse | Resize | 42.4 / 41.8 | 86.9 / 110.7 | 437.5 / 352.0 | 372.1–480.0 / 336.5–369.9 |
| Browse | Text scale | 43.6 / 49.6 | 96.3 / 93.8 | 353.0 / 381.7 | 342.1–386.2 / 344.4–689.2 |
| History | First mount | 243.0 / 210.8 | 243.1 / 210.6 | 709.2 / 732.6 | 689.3–1058.5 / 706.5–781.8 |
| History | Scroll | 149.9 / 139.8 | 135.0 / 103.1 | 128.6 / 128.4 | 105.8–162.6 / 94.9–158.8 |
| History | Resize | 84.3 / 58.4 | 124.7 / 111.6 | 390.5 / 456.8 | 372.8–447.3 / 383.6–542.0 |
| History | Text scale | 74.6 / 69.8 | 137.0 / 130.7 | 440.6 / 429.1 | 413.0–515.0 / 408.4–596.9 |
| History | Search | 62.6 / 53.3 | 125.6 / 88.0 | 195.1 / 242.0 | 145.9–261.9 / 174.7–302.0 |
| Favorites | First mount | 97.5 / 59.6 | 135.5 / 147.4 | 540.3 / 603.7 | 465.6–614.0 / 566.4–651.1 |
| Favorites | Scroll | 79.3 / 67.1 | 67.3 / 63.3 | 78.5 / 104.6 | 70.6–116.4 / 94.2–172.2 |
| Favorites | Resize | 47.1 / 31.9 | 94.8 / 89.4 | 390.7 / 474.9 | 368.8–426.6 / 400.2–555.6 |
| Favorites | Text scale | 55.1 / 48.5 | 113.3 / 130.1 | 440.1 / 481.2 | 370.4–517.9 / 441.0–564.5 |

## Isolated `posterCaptionExtent`

| Caption width | Text scale | 100 median | 1,000 median | 5,000 median | 5,000 min–max |
| --- | --- | ---: | ---: | ---: | ---: |
| 160px | 1× | 3.1 / 2.3 | 66.2 / 67.6 | 341.6 / 442.3 | 279.0–413.6 / 394.5–477.0 |
| 160px | 2× | 3.6 / 3.3 | 75.1 / 68.9 | 353.7 / 435.5 | 316.7–368.2 / 397.4–481.3 |
| 200px | 1× | 3.2 / 2.9 | 58.7 / 71.1 | 331.1 / 452.3 | 293.3–342.8 / 368.0–549.7 |
| 200px | 2× | 4.5 / 3.5 | 54.5 / 69.9 | 376.2 / 448.6 | 297.8–394.8 / 398.9–513.8 |

## Interpretation

- Each page exposed the requested 100 / 1,000 / 5,000 grid items. Across both
  runs the largest number of simultaneously mounted cards was 32. History
  search used 100 / 1,000 / 5,000 inputs and returned 10 / 100 / 500 matches.
  The fixture bypasses the normal recent-History 100-item cap and replaces
  storage search with an in-memory filter; this does not measure SQL or the
  normal History data-source limit.
- Mount, resize, and text-scale changes get more expensive at 5,000 records,
  while the jump-and-pump scroll medians do not show uniform scaling with list
  size. The isolated caption path in both runs grew from single-digit
  milliseconds to roughly 330–452 ms at 5,000 records. It traverses all
  captions and shapes each distinct title/subtitle per call; lazy card
  mounting does not avoid that work. The fixture uses one unique title per
  record; actual results will vary with content.
- The repeatable scaling signal makes caption work the first candidate to
  profile in a native release-like build with realistic large libraries and
  CJK text. These separate timings do not constitute a causal breakdown of
  page time, a frame budget, an FPS measurement, or a Windows/GPU result. No
  optimization, timing threshold, or production change was made in this round.

## Native follow-up

The [native validation and AOT experiment](hig-runtime-validation-2026-12-05.md)
compared a fresh-painter alternative against this implementation. Its debug
gains did not translate to a stable AOT improvement, so the production helper
was retained. The debug snapshot above remains valid as a historical result,
not an estimate of native release latency.

## Reproduce and inspect

Run `benchmark` twice serially as described in the
[runbook](library-quality.md#benchmark-outputs-and-sampling). The raw reports
from this checkout are retained locally (ignored by Git) beneath
`.superpowers/sdd/2026-12-05-library-quality/`:

- `lead-benchmark-1/benchmark.json` and `lead-benchmark-2/benchmark.json`
  (dataset hashes, environment, raw operation/setup/settle observations,
  warmups, and min/median/p95/max for every scenario).
- `lead-benchmark-1.log` and `lead-benchmark-2.log` (2 passing Flutter tests in
  each process).
- `lead-golden-sha256.txt`, `lead-visual-runner.log`, and
  `lead-visual-card-tests.log` (the independent visual acceptance evidence).
