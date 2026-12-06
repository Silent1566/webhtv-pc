# Native HIG validation and rejected optimization — 2026-12-05

This follow-up to the [library baseline](library-quality-baseline-2026-12-05.md)
checks the real Linux application and whether a debug-only caption optimization
helps native AOT execution. It does not change the approved design or production
caption implementation. The evidence belongs to the existing uncommitted HIG
working tree, not to base commit `cc682e11907f` alone.

## Actual desktop startup

Rebuilt `lib/main.dart` with Flutter 3.47.5 / Dart 3.13.4 using
`flutter build linux --release --no-pub --dart-define=APP_VERSION=0.1.0`.
Started the resulting `build/linux/x64/release/bundle/webhtv_pc` with isolated
HOME/XDG directories in Xvfb, under a private D-Bus session. Build and normal
application exit both returned 0. The mapped `WebHTV PC` window was 1290×810,
dark theme, 1× display scale.

After acknowledging the usage notice, exercised Browse, History, Favorites,
Settings and Followed Shows. The first, third and fifth have no imported data;
History has no playback records. Settings opened the preferences page. The Lead
inspected native captures of Browse/History and Favorites/Settings: readable
Chinese, no visible clipping or overflow. This is a fresh-profile empty-state
check; populated library coverage comes from the exact widget goldens, not from
a claim that a real remote media library was exercised.

Host: Ubuntu 25.10 / Linux x86-64, Xvfb and software OpenGL/Impeller. Not a
Windows, hardware-GPU, native file-picker, playback or IME certification.
Shutdown diagnostics were independently traced to two external interfaces:

- The tested GTK/GLib and host Fcitx 5.1.4-2 environment logs a
  NULL-instance signal-disconnect critical during input-context teardown.
  Follow-up on 2026-12-06 verified that the provisioned GTK/GLib runtime paths
  resolve to the same host binaries; the original path-based suggestion of
  mixed library versions was not established. A minimal GTK-only reproduction
  instead locates a signal-owner lifetime issue after widget unrealize.
  `G_DEBUG=fatal-criticals` stops in the host `im-fcitx5.so` path. A process-only
  simple-input-method control removes these criticals, but disabling native
  CJK IME is not a product fix.
- The pinned Flutter engine independently calls its view-removal path with
  implicit `view_id=0` during disposal; the embedder rejects that operation.
  The exact loaded binary was checked by hash, stack and breakpoint arguments.

Normal close exits 0, but that is not clean-shutdown acceptance. No SDK, host
package, production lifecycle or input-method setting has been changed. The
user explicitly selected option 1: complete this HIG optimization pass with
both findings accepted as external platform limitations, keeping native
Chinese IME and the pinned SDK. This closes the scope decision; neither fault
is claimed to be fixed. Platform repair remains outside this completed pass.

On 2026-12-06 the user reopened platform repair as a separate task and selected
maintenance of minimal, version-locked Linux runtime patches. See
[Linux shutdown repair](linux-shutdown.md) for the new evidence and current
acceptance state; the historical HIG acceptance above is unchanged.

## Caption lifetime experiment: rejected

The current helper reuses a `TextPainter` for unique strings within one call.
A throwaway candidate instead constructs and disposes one painter per distinct
string, with the same styles, context, constraints, ellipsis and per-call
deduplication. No persistent cache and no proxy-glyph shortcut were tested.

Flutter `text_painter.dart:781–789` captures a stack trace during reused-painter
invalidation only inside debug assertions. Native AOT testing is necessary to
avoid optimizing that testing overhead instead of application work.

| Width / text scale | Debug current → candidate median (ms) | Profile AOT current → candidate median (ms) | AOT improvement |
| --- | ---: | ---: | ---: |
| 160 px / 1× | 208.712 → 158.185 | 172.345 → 174.514 | −1.26% |
| 160 px / 2× | 228.152 → 174.397 | 182.731 → 176.732 | +3.28% |
| 200 px / 1× | 214.359 → 159.368 | 176.257 → 179.699 | −1.95% |
| 200 px / 2× | 278.861 → 231.379 | 210.221 → 207.291 | +1.39% |

Each arm measures the same 5,000 unique titles and 24 repeating subtitles,
with fresh per-call maps. Debug retains 2 warmups and 7 measurements per arm;
profile retains 3 warmups and 9 measurements, alternating the order of the arms.
The profile app explicitly records assertions disabled and profile mode. These
are wall-clock operation timings on a shared VM, not frame/GPU times. The AOT
probe ran after the other native app exited. Do not subtract these figures from
the earlier whole-page measurements: build modes and setups differ.

**Decision:** retain the current helper. The candidate only has a substantial
debug gain; AOT improvements are small and inconsistent. It still shapes every
unique title, so neither version eliminates the genuine large-N first-scan
cost. A persistent cache would add ownership, invalidation and memory costs
without removing that first scan. An unmeasured cache or simplified glyph
height is not part of this change.

### Equivalence and independent checks

- 1,014 debug comparisons, including 54 against actual `RenderParagraph` height.
  Covered nonlinear text scaling, zero/narrow/infinite widths, bold/spacing/
  line-height overrides, direction, locale, fallback, difficult strings and
  subtitle presence. Newly loading a font changed height from 31 to 29; the
  candidate matched the fresh reference.
- 20,000 per-caption AOT comparisons over the four configurations, no failures.
  Aggregate current/candidate extents matched exactly.
- The first diagnostic test run did not account for deliberate malformed
  UTF-16 input. The corrected harness asserted exactly 195 expected matching
  `ArgumentError`s and forwarded unrelated errors; later runs passed. The
  timed dataset contains no malformed strings.
- Lead independently reran the diagnostic plus the 24-image visual fixture and
  affected HIG card, poster and common-accessibility tests: **90 tests passed**.
  Recomputed AOT medians/min/max/p95 from raw observations. All 24 golden hashes
  and all 533 production Dart fingerprints remain unchanged in this follow-up.

## Upstream read-only check

A follow-up fetched exact upstream source rather than treating search summaries
as upgrade advice. Both Fcitx GTK 5.1.4 and current `master` still call
`g_clear_signal_handler(..., oldwidget)` before returning for a null replacement
client window (`gtk3/fcitximcontext.cpp:498` / `:504` in the fetched revisions).
Current Flutter `main` still invokes view removal during `fl_view` disposal
(`engine/src/flutter/shell/platform/linux/fl_view.cc:638`). A nearby multi-engine
EGL disposal issue is not proof of a fix for this implicit-view error. These
limited excerpts do **not** establish that any upgrade is safe or resolves the
observed faults; no replacement artifact has been recommended or installed.

Sources: [Fcitx 5.1.4](https://github.com/fcitx/fcitx5-gtk/blob/5.1.4/gtk3/fcitximcontext.cpp),
[Fcitx master](https://github.com/fcitx/fcitx5-gtk/blob/master/gtk3/fcitximcontext.cpp),
[Flutter fl_view](https://github.com/flutter/flutter/blob/main/engine/src/flutter/shell/platform/linux/fl_view.cc).
The branch links move; local debugger evidence remains the authoritative record
for the tested binary.

## Local evidence and reproducibility

Ignored local evidence root: `.superpowers/sdd/2026-12-05-hig-runtime/`.

- `native-before/build.log`, `runtime.log`, `library-history.png`,
  `favorites-settings.png`: real release build, window/navigation and captures.
- `native-before/close-gdb.log` and `teardown-diagnosis.md`: independent input-
  method control, shutdown stacks, loaded-library provenance and `view_id=0`.
  The exact engine source object was absent from the shallow SDK checkout;
  binary-level evidence corroborates the locally inspected source paths.
- `caption-probe/{debug.json,profile.json,profile.log,report.md}`: raw/warmup
  observations, mode/version/font/dataset provenance, equality and command proof.
- `lead-regression.log`: the independent 90-test run.
- `caption-probe/source/caption_probe{_test,_metrics,_profile}.dart`: archived
  throwaway sources, removed from the shipping test tree after validation.
  To reproduce the experiment, copy these three files back to
  `apps/desktop-flutter/tool/library_quality/`, then use the commands in the
  local probe report with fresh output paths and the pinned build environment.
  They are diagnostic experiments, not a new maintained production entrypoint.

Use the [library-quality runbook](library-quality.md) for the maintained visual
and page-performance fixtures. No golden was regenerated for this round.
