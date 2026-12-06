# MDK playback shutdown regression (Linux)

This regression is separate from the GTK/Fcitx test in [README.md](README.md).
It uses the production MDK adapter and texture widget with the repository's
six-second local video. No media account, real URL or user profile is needed.
It is opt-in, Linux profile-only and is not a performance benchmark.

## Build

From the repository root, using the normal pinned Flutter/MDK build setup:

```bash
# Optional on this provisioned development checkout:
# source .local/linux-build/environment.sh
(cd apps/desktop-flutter && ../../.tools/flutter/bin/flutter build linux \
  --profile --no-pub --target tool/linux_shutdown/playback_probe.dart)
```

The target replaces the profile bundle; preserve a bundle you need before
building. It does not replace the release bundle or install the application.
Do not run a different Flutter build against this bundle during a test.

## Run

Run each mode into a **new** output directory (core dumps are disabled):

```bash
python3 -B apps/desktop-flutter/tool/linux_shutdown/playback_run.py \
  --opt-in --bundle apps/desktop-flutter/build/linux/x64/profile/bundle \
  --output-dir /absolute/path/to/new-idle-results --mode idle
python3 -B apps/desktop-flutter/tool/linux_shutdown/playback_run.py \
  --opt-in --bundle apps/desktop-flutter/build/linux/x64/profile/bundle \
  --output-dir /absolute/path/to/new-playback-results --mode playback
```

The harness creates isolated HOME/XDG directories, its own Xvfb and a minimal
D-Bus session with no service activation. It drops inherited display, session,
preload and media/profile environment variables and forces software rendering.
It does not modify the host IME or use a debugger. `--library-dir` optionally
selects one existing runtime library directory; it does not install anything.
On this development checkout the existing directory is
`.local/linux-build/sysroot/usr/lib/x86_64-linux-gnu`.

Outputs are private (directories 0700, files 0600): `runtime.log`,
`stages.json`, `result.json`, and session logs. The result records the actual
app return code, timeout status and binary/fixture hashes. Keep raw logs private.
Missing dependencies/startup failure are errors, never successful skips.

## Acceptance

- Idle: mount a window, close it, and exit 0.
- Playback: create a player, render video and advance position, cancel a close
  request and continue advancing, seek, unmount and await disposal. Create a
  second player in the same window and repeat playback/seek/disposal, then
  actually close the window and exit 0.
- The Python command fails on a signal, timeout, missing or reordered stage,
  or playback failure even if the process exits 0. A completion marker alone
  is not successful shutdown.
- The existing GTK/Fcitx criticals and Flutter implicit-view warning are **not**
  suppressed or declared fixed by this test.

The native signal-order and Python result-gate tests are in `playback_tests.py`.
They do not start the Flutter application. To include the native GTK cases:

```bash
# This provisioned checkout may first need:
# source .local/linux-build/environment.sh
MDK_SHUTDOWN_NATIVE_TESTS=1 python3 -B \
  apps/desktop-flutter/tool/linux_shutdown/playback_tests.py -v
```

Follow its reported dependency skips instead of treating a skipped GTK check
as integration acceptance.

See [the diagnosis and acceptance record](../../../../docs/testing/mdk-log-shutdown.md)
for red/green evidence and the scope of the production fix.
