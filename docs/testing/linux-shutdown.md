# Linux shutdown repair

The separate [MDK global-log shutdown fix](mdk-log-shutdown.md) addresses the
playback-after-exit SIGABRT in the application runner. It does not activate or
change the Flutter/Fcitx candidate described here.

## Current acceptance state

The user selected maintenance of minimal, version-locked Linux runtime patches
on 2026-12-06. Investigation is accepted; production runtime repair is **not yet
accepted**. The shipping/shared engine is unchanged and still reproduces both
diagnostics. No UI behavior or HIG golden is intentionally changed.

The candidate consists of one Flutter Linux engine patch plus isolated build
tooling and native input-method regression tests. Lead accepted this candidate
source/tooling package after independent review and regression testing. Review
found a dependency-lock validation flaw; it was corrected and independently
retested before this acceptance. No compiled-runtime acceptance is implied. It does not
replace host Fcitx, disable Chinese input, filter logs, force process exit or
activate a release workflow.

## Verified roots

### Implicit Flutter view

Pinned framework: `6a19cca56475dbfba1478ee68d7bd0c2ef891da1`.
Pinned engine: `af7e796e161ae0bb1ff0758c71a7105418bd9ded`.

The Linux implicit view disposes with `view_id=0`. Linux removes its renderable
and calls the embedder view-removal API, which forbids removal of the implicit
view. A standalone native harness against the real unchanged release engine
reproduces the error and verifies that both the view and engine finalize. Exit
code 0 therefore does not establish clean shutdown. Replacing the runner with
an explicit-view constructor fails because this pinned public API cannot start
its new engine.

The minimal candidate skips the invalid embedder operation, after native
renderable cleanup, and completes its GTask. Lead independently verified the
same extracted-function regression: original exit 4, candidate exit 0. Explicit
view success/error and cancellation behavior remain covered. This is a real
GLib plus mocked-embedder seam test, **not a compiled patched engine**.

### Fcitx input context

A GTK-only harness reproduces the two NULL-instance/signal-disconnect criticals
using host Fcitx 5.1.4. Provisioned GTK/GDK/GLib/GObject paths and hashes match the
host libraries: switching runtime search paths does not fix this defect.
Fcitx re-reads its signal owner from GdkWindow user data after GTK has cleared
it during destruction/unrealize. Detaching the input client before unrealize
avoids the invalid lookup without changing reset/focus behavior.

A separately patched Fcitx module was validated as a diagnostic prototype.
Real private pinyin composed `你好`, delivered preedit, and preserved the
existing reset commit of pending `ni`. The preferred integration is correct
Flutter pre-unrealize detachment, so no custom Fcitx module is shipped.

## Version-locked engine patch

The candidate lives in [`scripts/linux/patches/flutter-linux-shutdown.patch`](../../scripts/linux/patches/flutter-linux-shutdown.patch).
It guards implicit view removal and detaches only the owning `GtkIMContext`
before inherited `FlView` unrealize. It preserves the logical owner and
reattaches on realize only if the same view still owns input. Explicit view
operations and cancellation still use their existing path.

A public GTK `unrealize` signal observer in the native probe (unchanged
engine) found `window=1 destroyed=0 owner=1` immediately before the original
diagnostics, then observed both view and engine finalize. This validates where
the detachment must occur, not that a rebuilt engine is clean. Local log:
.superpowers/sdd/linux-shutdown/lead/flview-timing.FoB2CYIq/combined.log.

From the project root, with GTK 3/GLib development headers and C++ tooling:

```bash
python3 scripts/linux/test_flutter_shutdown_patch.py --flutter-source /path/to/pinned/flutter
```

The source regression copies the four patch targets to temporary directories.
Lead verified exact application; both original extracted lifecycle regressions
exit 4 and both candidates exit 0 against the same acceptance criteria. The
new `FlView` vfuncs syntax-check against the real pinned Flutter and GTK
headers. The GLib/GTask and GTK model checks are not the upstream engine
gtest run. Local evidence: `lead/final-patch-regression.log`.

## Accepted native input-method regression

The durable GTK-only regression is in
[`tool/linux_shutdown`](../../apps/desktop-flutter/tool/linux_shutdown/README.md).
From any directory on a host with GTK 3 development files, Fcitx 5/pinyin and
Xvfb/D-Bus tooling:

```bash
checkout=/absolute/path/to/checkout
bash "$checkout/apps/desktop-flutter/tool/linux_shutdown/run.sh" \
  --output-dir /absolute/path/to/new-evidence-directory
```

On the development machine only, append `--repo-env` to source its existing
`.local/linux-build/environment.sh` for compiler/headers. This option does not
select runtime libraries: probes run with a clean environment and the installed
host Fcitx module. The output directory must be new. Missing prerequisites and
timeouts are failures, never skipped passes.

Lead independently executed the runner from `/tmp` and reviewed its source:

| Check | Actual exit |
| --- | ---: |
| Original late detach (both target diagnostics) | 0 |
| Original late detach with fatal-criticals | 133 |
| Detach only before destroy | 0 |
| Detach then destroy with retained widget | 0 |
| Unrealize/re-realize and reattach | 0 |
| Actual pinyin baseline and reattached input | 0 / 0 |

Both pinyin runs produced two identical `你好ni` commit/reset rounds, nonempty
preedit and empty reset preedit. The cycle run confirmed a new client window and
closed with pending `ni`, without extra teardown focus-out/reset. Compiler
`-Wall -Wextra -Werror`, shell syntax and `git diff --check` passed. Local Lead
evidence: `.superpowers/sdd/linux-shutdown/lead/native-ime-acceptance/`.

## Build and release gate

The workstation has about 14 GiB free on its persistent filesystem, about
2.6 GiB available RAM and no complete gclient/GN engine toolchain. No full
engine sync/build has been attempted. The builder’s conservative preflight
asks for 80 GiB free (configurable down to 40 GiB) and 16 GiB available RAM
**after** provisioning; these are project safety margins, not Flutter’s
published hardware requirements. Ordinary GitHub-hosted release runners have
not been qualified for this build, and no workflow has been changed.

### Dependency-lock review and correction

Review found that stale Git dependencies could pass if their stale revisions
matched `.gclient_entries`. The corrected builder derives required Git pins
from the fixed framework commit’s `DEPS`, checks its SHA-256, then checks
each actual dependency checkout and tracked cleanliness. Generated provisioning
records are not the version authority. Declared nested manifests are read only
after their parent revision is verified and must match its committed bytes.

Lead independently matched **71 direct Git pins** and all **10 nested Vulkan
pins** to their authoritative manifests. The latter uses relative paths and
`git_dependencies = 'SYNC'` at [the pinned Vulkan commit](https://chromium.googlesource.com/vulkan-deps/+/a9e2ca3b57aba86a22a2df1b84bf12f8cc98806e/DEPS).
Unknown syntax, missing/mismatched dependencies and recursion deeper than
one declared child level fail closed. This resolver supports this pinned
standard Linux x64 checkout, not arbitrary gclient configurations.

The builder records manifest hashes in successful provenance. These Git
checks are **not** cryptographic verification of all CIPD packages or prebuilt
tools; those remain provisioned prerequisites checked for required markers.
No complete provisioned dependency tree has been validated on this host.

### Handoff to a provisioned Linux x64 build host

1. Provision a **separate writable** Flutter checkout at the framework revision
   above, following the [pinned upstream engine setup guide](https://github.com/flutter/flutter/blob/6a19cca56475dbfba1478ee68d7bd0c2ef891da1/docs/engine/contributing/Setting-up-the-Engine-development-environment.md).
   Use its `engine/scripts/standard.gclient` and `gclient sync` there, never
   in `.tools/flutter`. The builder does not provision or download dependencies.
2. From this project root (Python 3.10+), with that checkout already provisioned:

   ```bash
   checkout=/absolute/path/to/separate/flutter
   python3 scripts/prepare_flutter_engine_linux.py check --checkout "$checkout"
   python3 scripts/prepare_flutter_engine_linux.py apply --checkout "$checkout"
   python3 scripts/prepare_flutter_engine_linux.py build --checkout "$checkout"
   ```

   `check` is read-only, `apply` accepts only the pinned patch, and `build`
   requires that patch and fresh `host_debug_unopt`/`host_release` output
   directories. No failed or dry run produces `engine/src/out/linux-shutdown-provenance.json`.
   Collect the manifest and command logs, including native `flutter_linux_unittests`
   and hashes of the resulting release engine and AOT inputs.
3. With a successful manifest, use a pinned Flutter tool and a **copied** app
   workspace to avoid overwriting the live bundle or shared SDK. From that
   copied app directory, build the candidate with the official local engine
   options (not yet executed in this environment):

   ```bash
   "$checkout/bin/flutter" build linux --release \
     --local-engine-src-path="$checkout/engine/src" \
     --local-engine=host_release --local-engine-host=host_release
   ```

   Confirm the candidate bundle’s engine hash matches the manifest. Do not
   swap in the library alone or change the normal release workflow. The
   matching AOT assets and full plugin registration are part of acceptance.

### Required native acceptance

Use equivalent private Xvfb/D-Bus, fresh profiles and the actual host Fcitx
module for both original and candidate release bundles. Preserve raw logs
and check the exact diagnostics rather than treating exit 0 alone as success.
Test startup/navigation and actual app text-field preedit, commit/reset,
post-reattach input where applicable, active-composition close and ordinary
window close. Verify normal cleanup, no new diagnostics or missing plugins.
Run relevant app and HIG regressions on the candidate. **Do not activate the
custom runtime until this gate passes.**

GTK-only test success is not full FlView acceptance. Xvfb/X11 software-rendered
checks do not certify physical desktop behavior, Wayland, GPU playback or all
input-method versions.

## Repository regression receipt

Lead ran the same Python discovery command used by desktop CI:

```bash
python3 -B -m unittest discover -s tests -p 'test_*.py'
```

After the dependency-lock correction, the final run completed with **237
tests: 204 passed, 33 skipped** (144.153 s, exit 0). The builder-specific
suite independently passed **38 tests**, including the formerly accepted
stale dependency and stale generated record, missing/dirty dependencies,
nested manifest verification and unsupported semantics. No native build
success manifest was generated. Local receipts: `lead/builder-tests-run2.log`
and `lead/python-ci-tests-final.log`.

All 565 baseline fingerprints (including production Dart, runner, HIG goldens,
SDK engine and release artifacts) remained unchanged. Historical Flutter/HIG
test receipts are not reported as newly rerun here.

## Task and evidence records

- [Task book](../superpowers/plans/2026-12-06-linux-shutdown.md)
- [Previous HIG acceptance](hig-runtime-validation-2026-12-05.md)
- Local engine investigation: `.superpowers/sdd/linux-shutdown/engine/report.md`
- Local input-method investigation: `.superpowers/sdd/linux-shutdown/fcitx/report.md`
- Lead baseline and tests: `.superpowers/sdd/linux-shutdown/lead/`

The `.superpowers` paths are local diagnostic artifacts, not a promise that
those files are included in a clone or release. The durable scripts and commands
above are the handoff. Keep the original runtime until the required native
engine and full-plugin application acceptance is completed.
