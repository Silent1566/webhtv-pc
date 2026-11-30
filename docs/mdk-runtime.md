# MDK playback runtime (FVP 0.40.0) — pinned SDK, deployment and license facts

This document records why the repository pins one MDK SDK release, how the
archive is prepared and verified, what the build deploys, and which license and
runtime facts are verifiable from primary sources. It covers the native side of
the MDK playback core only; the Dart adapter/controller work is described
elsewhere.

## 1. Why a pin is required

`fvp` 0.40.0 builds its native plugin against libmdk, which it downloads during
CMake configuration. Its own default is a moving target:

- `cmake/deps.cmake:288-292` (package `fvp` 0.40.0) resolves the base URL
  `https://sourceforge.net/projects/mdk-sdk/files/nightly` and appends the
  platform package name, so every clean build directory fetches whatever the
  nightly directory currently holds.
- The archive is extracted into the plugin's own source directory
  (`_fvp_prepare_mdk_sdk`, `CMAKE_CURRENT_SOURCE_DIR`), and any cached copy is
  reused only when its stamp matches.

fvp 0.40.0 does accept immutable, hash-checked inputs, and that is the seam used
here:

| CMake input | Use in fvp 0.40.0 |
| --- | --- |
| `FVP_DEPS_URL` | Base URL; fvp appends the platform archive name |
| `FVP_DEPS_SHA256` | Expected SHA-256; a mismatch is a hard configure error |
| `FVP_DEPS_LATEST` | Ignored by fvp whenever `FVP_DEPS_SHA256` is set |

`FVP_DEPS_ARCHIVE` is *not* read by fvp 0.40.0's `cmake/deps.cmake`; the archive
name is fixed by the macro (`mdk-sdk-windows-x64.7z` on Windows x64,
`mdk-sdk-linux-x64.tar.xz` on Linux x64). The pin therefore has to stage the
official archive under exactly that name.

## 2. Pinned release

| Field | Value |
| --- | --- |
| SDK | `mdk-sdk` (`wang-bin/mdk-sdk`) |
| Version | **0.39.0** |
| Release tag | `v0.39.0` (`https://github.com/wang-bin/mdk-sdk/releases/tag/v0.39.0`) |
| Tag commit | `3c3a03646ca2c51a8969bcea9f81cbecce0770df` |
| Windows x64 asset | `mdk-sdk-windows-x64-vs2026.7z` — 14,505,229 bytes, SHA-256 `e492fd45f3a6828e44f75ce665708c9040abaa60602605437b71c95c714808e3` |
| Linux x64 asset | `mdk-sdk-linux-x64.tar.xz` — 10,074,280 bytes, SHA-256 `0394c7443060f29bb420aa0ec8b278ec5ef61d3e84d1d3877c41c967c614980a` |
| Version proof | `include/mdk/c/global.h` in both archives: `MDK_MAJOR 0`, `MDK_MINOR 39`, `MDK_MICRO 0` |

Why 0.39.0 and not a newer nightly or 0.40.x: fvp 0.40.0 declares the native
dependency range `~> 0.39.0` for its Apple platforms
(`darwin/fvp.podspec:28`, `ios/fvp.podspec:28`, `macos/fvp.podspec:28`), i.e.
`>= 0.39.0, < 0.40.0`. 0.39.0 is the exact official release inside the range the
plugin itself declares, so the Windows/Linux SDK now matches the version the
other platforms already use.

Identity of the downloaded bytes was checked, not assumed:

- the release page lists both assets (expanded asset list of `v0.39.0`), and the
  page-reported sizes (13.8 MB / 9.61 MB) match the downloaded byte counts;
- both downloads were hashed locally (`Get-FileHash -Algorithm SHA256`), which is
  the hash written into `scripts/mdk-sdk.lock.json` and enforced at build time;
- the Windows archive's asset name contains a toolchain suffix
  (`...-x64-vs2026.7z`, built with VS2026 per the SDK README) that fvp does not
  expect, so the prepare script stores it as `mdk-sdk-windows-x64.7z`. The stored
  file is byte-identical to the release asset; only the local name is canonical
  for fvp.

## 3. Prepared cache

`scripts/mdk-sdk.lock.json` is the single source of truth. `scripts/prepare_mdk_sdk.ps1`
(Windows) and `scripts/prepare_mdk_sdk.sh` (Linux) materialise it:

```
.local/mdk-sdk/
  mdk-sdk-windows-x64.7z            # or mdk-sdk-linux-x64.tar.xz — fvp's expected name
  manifest-windows-x64.json         # verified record: url, sha256, size, runtime files
  manifest-linux-x64.json
  extracted/windows-x64/        # mdk-sdk/ content, verified and version-checked
  extracted/linux-x64/
```

Properties:

- the archive is downloaded with `curl` under `--max-time` plus
  `--speed-limit/--speed-time`, so a stalled peer fails fast instead of hanging;
- a partial download is only renamed into the cache after its size and SHA-256
  match the pin, and an integrity mismatch aborts instead of retrying blindly;
- extraction happens in a temporary directory and is swapped in atomically, with
  the previous good tree renamed aside and restored on failure — a failed run
  never destroys the last good cache;
- `-ValidateOnly` / `--validate-only` re-checks archive hash, extraction marker,
  stamp and `MDK_VERSION` without touching the network, which is what CI and the
  CMake step use;
- `-Offline` / `--offline` never downloads.

The per-platform `manifest-<platform>.json` written next to the cache is the
deployment inventory: every deployed runtime file with its size and SHA-256.

Requirements: the Windows script needs PowerShell 7, the Linux script needs
`bash`, `curl`, `tar`, `sha256sum` and `python3` (the repository's Linux build
already requires `python3` for `prepare_python_runtime_linux.py`).

## 4. Build wiring

`apps/desktop-flutter/windows/mdk_sdk_config.cmake` and
`apps/desktop-flutter/linux/mdk_sdk_config.cmake` are included from the two
project `CMakeLists.txt` files **before** `include(flutter/generated_plugins.cmake)`,
which is where `add_subdirectory(.../fvp/...)` happens. fvp reads
`FVP_DEPS_URL`/`FVP_DEPS_SHA256` when its own CMakeLists is processed, so the
order matters.

At configure time the config file:

1. reads the pin from `scripts/mdk-sdk.lock.json` (`string(JSON)`, CMake >= 3.19);
2. rejects non-x64 targets, because fvp would otherwise pick a different,
   unpinned package name;
3. fails when the prepared archive is missing, when its SHA-256/size differ from
   the pin, or when the extracted tree's `MDK_MAJOR/MINOR/MICRO` differ from the
   pinned version;
4. fails when `FVP_DEPS_URL` or `FVP_DEPS_SHA256` were already set to anything
   else, so `-DFVP_DEPS_URL=...` cannot silently reintroduce a floating SDK;
5. sets both as cache variables pointing at the prepared cache
   (`file:///<repo>/.local/mdk-sdk`), which fvp then re-verifies before
   extraction;
6. registers the lock file, the prepare script and the archive as configure
   dependencies.

`WEBHTV_MDK_SDK_CACHE_DIR` and `WEBHTV_MDK_SDK_LOCK_FILE` exist only so a
controlled test or a probe project can point the same checks at a fixture cache;
their defaults are the repository cache and `scripts/mdk-sdk.lock.json`, and the
project `CMakeLists.txt` files never override them.

Consequence: a release build with an unprepared or tampered cache fails at
configure time instead of fetching a nightly SDK, and a normal build performs no
network access at all. fvp still owns the extraction into its package directory
and its runtime deployment rules; nothing in the pub cache is patched.

Preparation commands:

```powershell
pwsh -NoProfile -File scripts/prepare_mdk_sdk.ps1              # windows-x64
pwsh -NoProfile -File scripts/prepare_mdk_sdk.ps1 -ValidateOnly
```

```bash
bash scripts/prepare_mdk_sdk.sh                                # linux-x64
bash scripts/prepare_mdk_sdk.sh --validate-only
```

Build commands for the Lead (run after the prepare step, no full release build
was executed for this task because other workers were editing the app):

```powershell
cd apps/desktop-flutter
flutter build windows --release --dart-define=APP_VERSION=0.0.0-mdk
```

```bash
cd apps/desktop-flutter
flutter build linux --release --dart-define=APP_VERSION=0.0.0-mdk
```

Verification after a build (Windows): `mdk.dll`, `ffmpeg-9.dll`, `libass.dll`,
`mdk-braw.dll`, `mdk-nvjp2k.dll`, `mdk-r3d.dll` next to `webhtv_pc.exe`; the
SHA-256 of each must equal the `manifest-windows-x64.json` entry from the same pinned
archive. On Linux the same set lives in `lib/` (see below).

## 5. What actually gets deployed

The runtime set is decided by the SDK's own `lib/cmake/FindMDK.cmake` (verified
in the pinned archives) and consumed by fvp's platform `CMakeLists.txt`:

| Variable | Windows x64 | Linux x64 |
| --- | --- | --- |
| `MDK_RUNTIME` | `bin/x64/mdk.dll` | `lib/amd64/libmdk.so.0` |
| `MDK_FFMPEG` | `bin/x64/ffmpeg-9.dll` | `lib/amd64/libffmpeg.so.9` |
| `MDK_LIBASS` | `bin/x64/libass.dll` | none (glob finds nothing — system libass) |
| `MDK_PLUGINS` | `mdk-braw.dll`, `mdk-nvjp2k.dll`, `mdk-r3d.dll` (`*mdk-*` glob excludes `.pdb`) | `libmdk-braw.so`, `libmdk-r3d.so` |
| extra | — | `libc++.so.1` (fvp's Linux CMakeLists) |

- Windows: `fvp_bundled_libraries` is assigned `MDK_RUNTIME`, `MDK_PLUGINS`,
  `MDK_FFMPEG`, `MDK_LIBASS`; Flutter appends it to `PLUGIN_BUNDLED_LIBRARIES`,
  and the project `CMakeLists.txt` installs that list into the executable
  directory.
- Linux: same mechanism into `lib/`, with `$ORIGIN` rpath handling set by fvp;
  libass is expected from the system (fvp README: "For linux, system libass can
  be used").

Consequence for packaging: the deployed FFmpeg is the SDK's own
`ffmpeg-9.dll`/`libffmpeg.so.9`, not the media-kit libmpv build; the two player
cores keep separate native assets.

## 6. License and notice facts (exact, no inference)

- `package:fvp` 0.40.0 ships `LICENSE` beginning `BSD-3-Clause License` /
  `Copyright 2022 Wang Bin. All rights reserved.` It is a BSD-3-Clause license
  text; the compiled plugin sources repeat "governed by a BSD-style license".
  This notice is already in the app's Flutter asset bundle through the package
  NOTICES mechanism.
- The pinned SDK archives contain **no LICENSE/NOTICE file** (verified full
  listings of both archives: documentation is `README.md` and
  `doc/Changelog.md`). The SDK's `README.md` ends with exactly:

  > Copyright (c) 2016-2025 WangBin(the author of QtAV) <wbsecg1 at gmail.com>
  > Free for opensource softwares, non-commercial softwares, flutter, QtAV donors and contributors.

  That single sentence is the only license statement shipped inside the archive.
  This document does not claim GPL/LGPL terms, commercial terms, or any
  additional grant beyond that text; obtain terms from the upstream project if a
  distribution decision needs them.
- The bundled FFmpeg runtime (`ffmpeg-9.dll` / `libffmpeg.so.9`) comes from the
  SDK archive; its own license terms are those of that FFmpeg build and are not
  restated here.

## 7. Flutter license key on the direct `package:fvp/mdk.dart` path

The MDK Flutter key is a global libmdk option named `MDK_KEY`. Facts from the
fvp 0.40.0 sources:

- the default key bundled with the plugin is `_kDefaultMdkKey` in
  `lib/src/video_player_mdk.dart:30-36`; a caller may override it with
  `{'global': {'MDK_KEY': '<key>'}}`;
- `MdkVideoPlayerPlatform.registerVideoPlayerPlatformsWith`
  (`lib/src/video_player_mdk.dart:164`) schedules `_setupMdk()` with
  `Future.delayed(Duration.zero, ...)` (`:226-228`);
- `_setupMdk()` (`:234`) applies the global options and then calls
  `Libfvp.setKey(...)` with `_globalOpts['MDK_KEY'] ?? _kDefaultMdkKey`
  (`:285-289`);
- the native side, `lib/src/callbacks.cpp:167`, implements that entry point as
  `mdk::SetGlobalOption("MDK_KEY", key)`, i.e. the key is a process-global libmdk
  option, not a per-player one;
- `lib/fvp.dart:48` `registerWith()` funnels into the same function, and
  fvp declares `dartPluginClass: VideoPlayerRegistrant` for windows, linux,
  elinux and ohos (`pubspec.yaml`), so Flutter's generated registry calls
  `fvp.VideoPlayerRegistrant.registerWith()` at startup — present in this app at
  `apps/desktop-flutter/.dart_tool/flutter_build/dart_plugin_registrant.dart:102`
  (windows) and `:176` (linux).

So the direct `package:fvp/mdk.dart` `Player` path does receive the Flutter key,
but through the plugin's Dart registrant rather than through any code in
`mdk.dart` itself: `mdk.dart` only exports `global.dart`, `media_info.dart` and
`player.dart`, and nothing in them sets `MDK_KEY`. Two consequences worth
keeping in mind:

- because `_setupMdk()` runs from a `Future.delayed(Duration.zero, ...)`
  scheduled during registration, a player constructed synchronously in `main()`
  before that event-loop turn is not guaranteed to observe the key. An app that
  creates MDK players very early should either rely on the registrant having run
  first or set the key explicitly with the exported helper
  (`package:fvp/mdk.dart` → `setGlobalOption('MDK_KEY', <key>)`,
  `lib/src/global.dart`);
- `setGlobalOption` from `mdk.dart` is the supported way to set any global
  option (including `MDK_KEY`) without going through `video_player`
  registration.

Whether a missing/stale key changes runtime behaviour (for example a watermark)
is not asserted here: that behaviour is described upstream in the mdk-sdk wiki,
not in the shipped archive, and was not verified by running the SDK.

## 8. Verification status and limits

- Verified locally (Windows host): archive download, SHA-256/size checks, atomic
  extraction and idempotent re-runs for both pinned platform entries;
  `-ValidateOnly` success and failure paths; CMake configure success, plus
  explicit failures for a missing cache, a corrupted archive, a wrong SDK version
  in the extracted tree, a conflicting `FVP_DEPS_SHA256`, and a 32-bit generator
  platform; `file(DOWNLOAD)` from the `file://` cache URL returns the exact
  pinned bytes (the mechanism fvp uses).
- Verified by inspection only: Linux shell script syntax and behaviour were not
  executed on this host (no bash/WSL available here); its success/failure paths
  are covered by `tests/test_mdk_sdk_preparation.py`, which CI runs on
  `ubuntu-22.04` with `python3 -m unittest discover -s tests -p 'test_*.py'`.
- Not performed here (Lead acceptance): a native Windows/Linux release build and
  real playback. No claim is made that the plugin compiles or plays until that
  build is run.

## 9. MDK seek/prepare contract and reproducible seek verification

The raw FVP API uses MDK's seek defaults, not the policy used by FVP's
video_player adapter. Its default combines KeyFrame, FromStart and InCache;
forward keyframe seek can fail near EOF when no following keyframe exists.
User seeking in this adapter therefore uses FromStart | InCache without
KeyFrame, following fvp 0.40.0 video_player_mdk.dart's default seek policy.
Initial prepare uses FromStart, as in the SDK's C++ Player default.

The SDK callback returns a frame timestamp. Player.position() is relative to
the media's first timestamp (Player.h:704-718). FvpMdkEngine normalizes successful
callback values by MediaInfo.startTime and preserves negative failure values.
A negative result is not a successful landing and is never replaced by the
requested target. The adapter publishes observed position after seeking.

MDK buffered() is a length; media-kit PlayerState.buffer is an absolute end
position. Conversion adds the current position and clamps at known duration.
Before replacing media the engine is stopped and awaited, as required by
Player.h:229-237. Opening suppresses old progress/status callbacks; completed
seeks are checked against the current media and seek sequence.

Reproduction avoids repeating a TS file with resetting timestamps. Generate
45 distinct, continuous two-second segments (90 seconds, H.264 + AAC):

~~~powershell
# Repository root; use -Ffmpeg with a specific ffmpeg.exe if necessary.
.\scripts\generate_mdk_seek_fixture.ps1
cd apps\desktop-flutter
puro -e webhtv flutter test integration_test/mdk_seek_flow_test.dart -d windows --no-pub
~~~

On this machine, set TEMP/TMP to the workspace-local .local/tmp-nuget folder
before Flutter builds to avoid the already-observed NuGet scratch-directory
problem. The test drives a real MDK texture and real range-aware HTTP responses.
It verifies near-end seek, replacement/resume and accurate seek across segments,
reading native engine position rather than trusting a target-only Dart event.

Windows native evidence for this correction: the original adapter requested
88500ms but native position remained 621ms; after the correction native position
was 88821ms after 300ms of playback. The callback clock check used startTime=1400ms:
raw accurate callback 61741ms versus relative native position about 60581ms after
300ms at target 60321ms. Corrected callback was 60341ms. These observations
supersede the earlier synthetic-fixture inference that precise HLS seeking is
unreliable. Linux runtime behavior has not been measured here.

Post-review edge verification: seeking after EOF re-prepares the retained media
(with the original headers/extras/end range), because the SDK has unloaded the
old decoder. Sampling resumes with the new preparation. An exact-duration target
is moved one millisecond inside the half-open media range, then the observed
last-frame timestamp is reported. The Windows fixture showed target=90000ms,
observed=89981ms, completed=true and no failure. Paused seek, EOF replay and the
near-end/resume cases all passed (6 native tests). All successful callback values,
including preparation at zero, are normalized; default engine seek is accurate.
Old events are suppressed during preparation, while a failed preparation still
reports its own error. Unit coverage also exercises seek-vs-newer-seek ownership.

Final EOF ordering verification: the adapter does not issue stop on an EOF status;
the SDK stops naturally. EOF received during an active seek is deferred until the
seek callback, so it cannot unload the decoder and produce a spurious -3 result.
The completed frame is native callback evidence, not a substituted request value.
The real PlayerPage drag-resume callback checks isCompleted before restoring play,
preventing an implicit replay from the beginning after a seek reaches the end.
Preparation cancellation is drained during stopAndWait before another prepare
reuses FVP's single completion slot. A held-HTTP-response concurrency test verifies
that both EOF seek futures complete and the newer target wins. The original
playlist is retained; the temporary seek offset is passed separately to preparation.

## Edited HLS playback and completion

For eligible, proxy-served HLS VOD with removed segments, the first MDK seek
attempt uses playlist time. The displayed position is mapped from observed MPEG-TS video
PTS to the corresponding position in the served playlist. No fixed offset is
inferred from total ad duration, and ambiguous, missing or invalidated timing
evidence falls back to the native clock. Capture uses only bounded prefixes of
segments already fetched by the player; it adds no network requests.

On Windows, recreating the FVP texture can detach the media-status callback even
while the native status has reached End. The position sampler checks the current
native status as well. End is deferred during a seek, and a stale event whose
End flag no longer matches the native status cannot finish a new episode.

Observed on the reported VOD: target 2807529 ms, raw landing 2822381 ms, edited
landing 2806280 ms; final edited position 2851920 ms of 2852040 ms, completed
true. A separate two-episode PlayerPage integration test verifies a successful
E2 open with MDK after E1 finishes, not merely a preload hit.

## Discontinuous HLS resume and replacement rendering

On an eligible discontinuous VOD, a late `prepare -8` can mean the selected
segment uses an earlier packet clock than its declared playlist time. MDK
retries once only when it has an unambiguous measured timestamp for the target
segment, and publishes the landing only after verifying it back in playlist time.
Repeated segment URIs are excluded from timing evidence without invalidating
unique segments.

Releasing a rendered FVP texture retires its native player. The logical MDK
engine keeps its settings and event subscriptions, and the next open uses a
fresh native callback/size state. MDK first-frame diagnostics report a native
rendered-frame event, not a progressing position.

Windows verification: line three resumed at 2775600 ms for a 2775602 ms
request with both hardware and software decoding. The native pixel regression
changes from a black replacement frame to the expected green pixels, and the
real PlayerPage verifies visible E2 pixels after automatic advancement.
