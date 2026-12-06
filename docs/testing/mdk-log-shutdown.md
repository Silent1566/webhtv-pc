# Linux MDK global-log shutdown fix

## Scope and status

The runner fix targets the playback-after-exit SIGABRT observed on base commit
`a03193bb` with fvp 0.40.0. Linux profile software-rendering regressions now pass
without a debugger or preload library. No Flutter engine, Fcitx, package cache,
decoder order, cache policy or seek policy is changed. This is stability work,
not a playback-performance improvement or a universal concurrency guarantee.

The separate Flutter implicit-view/Fcitx candidate remains unaccepted as a
compiled runtime repair; see [linux-shutdown.md](linux-shutdown.md). Those
warnings still occur in the real-input runs described below.

## Cause and smallest repair

After normal playback and Dart player disposal, the old runner exits with
SIGABRT. A diagnostic GDB stack identifies the raster thread entering Dart
through fvp's process-global `MdkCallbacksRegisterPort` log forwarding lambda
before `mmap failed: 22 (Invalid argument)` and abort. Player disposal removes
its own nonzero native callback port, not the global log port.

`linux/runner/my_application.cc` now connects an ordinary (not after) GTK
window `destroy` handler from `mdk_log_shutdown.h`. GTK emits this signal at
the cleanup stage, before the container's class handler destroys its child
FlView. The handler disconnects itself and calls the existing loaded fvp export
`MdkCallbacksUnregisterPort(0)` exactly once. That export replaces MDK's global
native-to-Dart log handler with the native default. This does not silence the
remaining native shutdown diagnostics.

The hook is intentionally not on a cancelable `delete-event` or every close
request, and not on individual player disposal. Existing player diagnostics are
unchanged. Source placement and GTK callback-order tests cover canceled close
and single-window destruction; no end-to-end assertion proves newly emitted
logs reach the Dart diagnostic ring after player reopen.

Acceptance is restricted to the existing one-window/one-engine process path:
`my_application_new` uses `G_APPLICATION_NON_UNIQUE` and its local-command-line
handler activates one view. A speculative last-window-count guard was backed out
in review: fvp captures an engine-specific Dart port, so counting surviving
windows does not establish log-port ownership. Independently surviving Flutter
engines would require a separately scoped ownership design, not this hook.

No new runtime library is loaded: the runner already links fvp and the build
resolves its exported callback symbol. The pinned fvp export is an explicit
build dependency; an incompatible package upgrade must fail linkage rather
than silently skip cleanup. Linux native-log unregister does not document an
in-flight-post drain, so the observed red/green does not prove every possible
concurrent teardown race is eliminated.

## Independent local red/green

[Opt-in reproduction instructions](../../apps/desktop-flutter/tool/linux_shutdown/PLAYBACK.md)
use the six-second `packages/test-fixtures/media/sample.mp4`, isolated HOME/XDG,
Xvfb and D-Bus, and no media resolver or account. All native app runs below use
profile AOT and software rendering; no debugger/interposer participates.

| Case | Process result | Required stages | mmap EINVAL |
|---|---:|---|---:|
| Baseline idle | 0 | mount, close | 0 |
| Baseline playback | -6 (SIGABRT) | all complete | 1 |
| Fixed idle | 0 | mount, close | 0 |
| Fixed playback 1 | 0 | all complete | 0 |
| Fixed playback 2 | 0 | all complete | 0 |
| Fixed playback 3 | 0 | all complete | 0 |

Each playback case renders and advances, cancels a close request and continues
advancing, seeks, unmounts and awaits disposal, then creates a second player
and repeats playback/seek/disposal before actual window close. Result acceptance
requires exact ordered stages plus exit 0 and no timeout. The runner binary
changes between baseline and fixed; AOT, fvp, Flutter engine and fixture hashes
match. Thus neither a different Dart probe nor an altered decoder explains
the result. The implicit-view warning remains in both baseline and fixed runs.

## Frozen real-input verification

The same frozen private input snapshot was verified unchanged before/after
each run. The original single-window fix probe completed:

- Library-only scenarios and disposal, exit 0, no timeout or mmap EINVAL.
  Empty-favorites scroll/search phases are explicitly not applicable.
- Playback warmup and all three measured playback/seek iterations, all phases
  successful; disposal complete, exit 0, no timeout or mmap EINVAL.
- Both runs still emit two GLib-GObject criticals and one implicit-view warning.

This closes the earlier control's incomplete-workload gap: its third resolver
iteration timed out, whereas the final fixed run completed all three. These
runs do not establish improved seek or presentation performance.

## Final source and regression checks

Lead independently verified the restored native test and strict result gates:
9 Python unittest cases passed with no skips, including 2 real GTK signal-order
cases. The profile build succeeded, probe analysis reported no issues, and all
65 focused MDK player/seek/network-rate unit tests passed. New-file and tracked
diff whitespace checks passed.

After backing out the speculative window-count guard, final production source
hashes match the successful frozen real-input build, and the rebuilt runner
binary matches the accepted local single-window runner. Experimental guard-run
results are retained privately but are not counted as evidence for this fix.

## Earlier distinct observation

An earlier GDB-only control stopped before closing in `libmdk.so.0` under
`player_texture_populate`, with SIGSEGV. It never reached the detachment
breakpoint and is not counted as evidence for or against successful detachment.
The later non-debugger local and full real-input runs did not reproduce that
failure. It remains a separately scoped diagnostic observation, not a fixed
texture bug or evidence of a normal-run crash rate. If it recurs without GDB,
capture and investigate that raster/texture path independently.

## Evidence and privacy

Raw logs, input snapshots and old/new bundles stay under the ignored private
root `.superpowers/sdd/2026-12-06-real-media-performance/private/playback-shutdown/`.
`local-regression/` retains per-run stages, exit status, fixture and binary hashes;
`fixed-real/` retains real-input receipts, Dart/source manifest and the separate
native-source hash manifest. The existing real-input source manifest covers
Dart/package inputs, so native hashes are recorded explicitly instead of
implying it already covered the runner. No URLs, tokens or private media metadata
are copied into this document.
