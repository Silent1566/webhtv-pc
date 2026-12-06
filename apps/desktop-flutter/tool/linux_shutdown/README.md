# Linux GTK/Fcitx lifetime regression

The separate local-media MDK playback shutdown test is documented in
[PLAYBACK.md](PLAYBACK.md); it does not require Fcitx/pinyin.

This is a **GTK-only lifecycle test**, not full patched-FlView/WebHTV integration.
It does not build Flutter, edit the engine, install a module, change the host IME,
or claim the implicit-view engine shutdown error is fixed.

## Prerequisites

Linux with a C compiler, pkg-config, GTK 3 development headers/libraries,
Bash 4.2+, coreutils (including timeout/realpath/sha256sum), awk, cmp,
D-Bus tools (dbus-run-session, gdbus), Xvfb, xvfb-run, xauth, fcitx5,
fcitx5-remote, the host Fcitx5 GTK 3 module and the **pinyin** addon.
C.UTF-8 locale and Linux /proc must be available. The tested host versions were
GTK 3.24.50, GLib 2.86.0, Fcitx 5.1.14, GTK frontend 5.1.4 and pinyin 5.1.9.
Install prerequisites through your normal system provisioning, not this script.

## Run from any working directory

Use an absolute checkout path (replace /path/to/checkout):

    bash /path/to/checkout/apps/desktop-flutter/tool/linux_shutdown/run.sh

The runner creates a new private /tmp/webhtv-linux-shutdown.* output directory
and prints its location. No files are deleted. To keep evidence somewhere else:

    bash /path/to/checkout/apps/desktop-flutter/tool/linux_shutdown/run.sh       --output-dir /existing/parent/new-results-directory

The parent must exist and the output directory **must not exist**, to prevent
clobbering evidence or following user-provided runtime/profile symlinks.
Paths with spaces are supported for the output and checkout source files;
compiler flags returned by pkg-config follow its ordinary whitespace-separated
format (a development sysroot with spaces in its flags is not supported).

If build prerequisites are already provisioned by this repository, opt in:

    bash /path/to/checkout/apps/desktop-flutter/tool/linux_shutdown/run.sh --repo-env

This resolves .local/linux-build/environment.sh relative to the actual checkout;
there is no user-specific checkout path in the harness. Alternatively pass
--env /absolute/path/to/trusted/build-environment.sh. Sourcing an environment
script executes that trusted script; inspect it first. It affects compilation
only. The runtime starts with env -i and the host /usr/bin:/bin PATH, without
LD_LIBRARY_PATH, inherited IM overrides, display or session-bus addresses.
The script never rewrites the environment file or the SDK.

On nonstandard multiarch layouts use --host-cache /path/to/installed/immodules.cache.
Supply the actual installed GTK 3 cache, **not** a private patched-module cache.
It must select exactly one fcitx entry whose existing module is im-fcitx5.so.
The running probe verifies that exact resolved shared object is mapped in
/proc/self/maps. Cache, module, executable and source hashes are retained.

## What the regression asserts

| Probe | Expected exit | Assertion |
|---|---:|---|
| late-normal | 0 | Existing host bug emits both NULL-instance and signal-disconnect criticals |
| late-fatal | 133 | Same host late detach traps with G_DEBUG=fatal-criticals |
| early | 0 | Detach NULL before widget destruction; no added focus-out/reset |
| retained | 0 | Same early detach while destroyed widget has an extra retained reference |
| cycle | 0 | Detach before unrealize, realize/map, attach a **new** GdkWindow, then detach/close |
| ime | 0 | Real private daemon/pinyin input, nonempty preedit, commit/reset, active-preedit close |
| ime-cycle | 0 | Same IM context and input **after** unrealize/re-realize + reattach |

A successful script exit is 0 and prints PASS only after **all** checks pass.
Missing compiler/addon/module/display/bus, timeouts, mismatched expected red,
and an unexpected already-fixed host are failures, never skipped PASS.
In particular, this diagnostic suite currently expects the known host Fcitx
bug. If a future distribution fixes it, investigate/update the red expectation;
its failure does not prove that the new host is broken. Fatal diagnostics are
only enabled for these standalone probes; no product warning suppression exists.

The host module remains unchanged throughout. GTK creates/destroys its actual
native window; holding a GdkWindow reference does not preserve widget user_data.
The cycle control checks old window destruction and a distinct live replacement.
Each green detaches twice safely and releases the IM context after destruction.

## Genuine Pinyin vs fake commits

Keys use real X11 keymap hardware codes and go through
 gtk_im_context_filter_keypress into the actual Fcitx module/private daemon.
No Chinese commit callback is synthesized. Each round types nihao + space,
checks committed **你好**, types ni and checks nonempty preedit, then calls the
same explicit reset in baseline and cycle. This Fcitx implementation commits
pending ni during reset, yielding **你好ni** and empty reset preedit.
Both runs execute two rounds; the cycle changes only detach/unrealize/realize/
reattach between rounds. Their round summaries must match exactly.
After round 2, ni creates fresh nonempty preedit and teardown detaches without
extra focus_out or reset. Commit text is checked again after context disposal,
so an extra close-time commit also fails the test.

FCITX_SYNC_MODE=1 is intentional for deterministic comparison. This does not
cover asynchronous filtering, physical key delivery, candidate UI/selection,
Wayland, FlView's no-window inherited-window semantics, focus handoff among
views, Dart editable widgets, or WebHTV/application engine shutdown. Those need
separate patched-engine/native/application acceptance tests. No plugin/AOT hooks
or optional runtime bundle hacks are included.

## Isolation and evidence

A new private HOME, XDG profile/runtime, session D-Bus and Xvfb are used.
The daemon is a foreground child (no --replace and no connection to the user's
bus); the exit trap kills/waits only that child PID. xvfb-run and dbus-run-session
own their private X server/bus cleanup. No existing app, display or IME is touched.
Fcitx/DBus can autoactivate private portal services; their daemon/session log noise
is retained separately, not misattributed to the GTK probe. Every green probe's
own log is rejected if it contains WARNING or CRITICAL.

Evidence includes build.log (compiled with -Wall -Wextra -Werror), sha256.txt,
results.log (actual/expected exits), session.log, xvfb.log, daemon.log, each probe's
log and matching ime.rounds / ime-cycle.rounds. On failure inspect the named log;
the directory and private profile remain for diagnosis. No software is downloaded,
installed or globally configured. Core dumps are disabled in this runner.
