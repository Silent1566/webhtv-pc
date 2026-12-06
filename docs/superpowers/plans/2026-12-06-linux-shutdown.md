# Linux shutdown repair — 2026-12-06

## Scope and decisions

- User explicitly reopens Linux shutdown diagnostics as an independent follow-up. Prior HIG acceptance is historical, not proof these faults are fixed.
- Initial L2-Clear investigation used Hybrid topology: two isolated evidence/prototype tasks; Lead owns integration and acceptance. Re-triaged to L2-Governed after evidence showed the smallest verified Flutter candidate requires maintaining a custom engine artifact, not runner code. Scope question round 1 settled with explicit user approval to maintain project-owned minimal Linux runtime patches in isolated builds. No shared SDK/system replacement or release activation before native acceptance.
- Build feasibility check: current filesystem has about 14 GiB available; `gclient`/`gn` and the complete engine toolchain are absent. Full custom-engine acceptance needs an isolated adequately provisioned build environment, not a promise of immediate local completion.
- Preserve native Chinese IME, approved HIG work, application data and clean resource teardown. No log suppression, forced exit, process-global IME changes, or unverified broad SDK upgrades. No commits/push requested.
- Shared SDK and host dependencies are read-only during investigation. Children use isolated prototype directories. No shared Flutter builds while investigating.

## Task book

| Task | Owner / write scope | Run count | Status / acceptance |
| --- | --- | --- | --- |
| Baseline and integration inventory | Lead / this plan and `.superpowers/sdd/linux-shutdown/lead/` | 1/3 | Captured source/golden/engine fingerprints and existing diff; no pre-existing changes reverted. |
| Implicit-view teardown | engine-shutdown / `.superpowers/sdd/linux-shutdown/engine/` | 1/3 | Clean hand_back: real engine red; five-line internal guard with extracted-function regression. No supported runner-only fix. Lead reproduced original exit 4 / candidate exit 0 with documented build environment; this is not a rebuilt engine. |
| Fcitx teardown | fcitx-shutdown / `.superpowers/sdd/linux-shutdown/fcitx/` | 1/3 diagnosis + 2/3 continuation | Diagnosis hand_back accepted; durable GTK-only regression ready and independently accepted. Lead rerun from `/tmp`: original late-fatal exit 133, timing/lifetime controls and real pinyin/reattachment exit 0. Not patched FlView acceptance. |
| Linux engine patch | engine-shutdown / `scripts/linux/` | 2/3 | Candidate delivered. Exact apply, identical source regressions red=4/green=0, real Flutter/GTK header syntax passed on Lead rerun; upstream gtests and compiled engine pending. |
| Isolated engine builder | runtime-builder / builder script, lock, Python tests | 2/3 | Candidate accepted after fixing review P2: authority is pinned DEPS, not `.gclient_entries`; Lead verified 38 tests and real 71 direct + 10 nested pins. No native build/manifest. |
| Read-only cross-review | runtime-review | 1/3 | Completed: no confirmed patch defect; dependency-lock P2 fixed by warm builder run 2 and independently accepted by Lead. Upstream C++ APIs checked but gtests not compiled. |
| Independent acceptance | Lead | 2/3 | Candidate source/tooling accepted. Final Python suite: 237 tests, 204 passed/33 skipped; 565 baseline hashes unchanged. Upstream native tests/build and full-plugin release acceptance remain blocked by provisioning. |

## Source evidence

- `docs/testing/hig-runtime-validation-2026-12-05.md`: prior native run and accepted scope limitation.
- `.superpowers/sdd/2026-12-05-hig-runtime/native-before/teardown-diagnosis.md`: old exact stacks and binary provenance, to be verified in current reproductions.
- `apps/desktop-flutter/linux/runner/my_application.cc:37`: application creates a standard implicit view.
- `.local/linux-build/environment.sh`: local build sysroot is also inserted into runtime library paths.
- `.superpowers/sdd/linux-shutdown/lead/before.json`, `before.diff`, `before-status.txt`: current source and artifact baseline.

## Approved implementation plan (scope round 1 settled)

**Settled:** user selected project-maintained minimal Linux runtime patches. Keep native Chinese input, pinned engine revision and isolated builds.
**Assumed:** fix both defects in one engine patch if early GTK detachment preserves realization/focus semantics; do not separately package Fcitx without evidence it is necessary.
**Ruled out:** private-ABI runner hacks, generic early engine disposal, log suppression, force-exit and global SDK/system library replacement.
**Completion:** native upstream tests, real rebuilt release with plugins, actual Fcitx input and clean close must pass. A source patch/build kit alone is not a finished runtime repair.

Fan-out implementation uses three disjoint interfaces:

1. **Engine patch** (engine-shutdown, run 2/3): create `scripts/linux/patches/flutter-linux-shutdown.patch`, rooted at the Flutter repository. Source targets: `engine/src/flutter/shell/platform/linux/{fl_engine.cc,fl_view.cc,fl_engine_test.cc,fl_view_test.cc}`. Guard implicit removal preserving renderable/GTask semantics. Detach only the owning text-input client before inherited unrealize; preserve/restore input attachment on re-realize as lifecycle requires. Add upstream regression tests. Extracted-source tests remain labelled until full engine tests run. Optional durable source-seam test: `scripts/linux/test_flutter_shutdown_patch.py`. Shared SDK stays read-only.
2. **Isolated build entry** (runtime-builder, run 1/3): create `scripts/prepare_flutter_engine_linux.py`, `scripts/flutter-engine-linux.lock.json`, `tests/test_prepare_flutter_engine_linux.py`. Consume that exact patch path, framework revision `6a19cca56475dbfba1478ee68d7bd0c2ef891da1`, engine revision `af7e796e161ae0bb1ff0758c71a7105418bd9ded`, and original source hashes captured by Lead. Require a separately provisioned complete source checkout; check before mutation; never automatically synchronize huge dependencies or change `.tools/flutter`. Provide check/apply/build stages with mismatch, low-resource, already-applied, dirty-source and failed-build tests. Use pinned official GN/Ninja targets. Emit successful provenance only after build/tests, never from dry-run. No release-workflow activation.
3. **Native IME regression** (fcitx-shutdown, run 2/3): promote GTK-only red/green lifetime harness and real private Fcitx/pinyin composition to `apps/desktop-flutter/tool/linux_shutdown/`. Verify original late detach fails; early detach, retained-owner and unrealize/re-realize behavior; real composition after reattach. Use host Fcitx, private display/session/profile, no forced teardown reset. Accept explicit external tool paths/output directories and leave existing app/IME untouched. No bundled Fcitx module.

Lead independently reviews diffs, runs automated/native tests, verifies application/UI/SDK fingerprints, and writes `docs/testing/linux-shutdown.md`. A full custom engine build is currently blocked by missing toolchain and limited resources; tooling must fail closed instead of an unbounded fetch. With a matching artifact, use official local-engine flags in a copied app workspace for full-plugin native acceptance before release activation.

## Acceptance gate

A successful fix must exercise real close paths and show both exact shutdown diagnostics absent without filtering. Normal exit code alone is insufficient. Validate Chinese IME composition/commit and subsequent teardown with the Fcitx module still loaded; disclose any real-desktop/Wayland limits. Rebuild the actual app after changes and verify cleanup, startup/navigation, and risk-relevant tests. Any known defect must be fixed or explicitly scoped before acceptance; a report from a child is not acceptance.

## Review log

- Initial repository status contains prior HIG edits and unrelated untracked build directories; no changes are authorized to those directories.
- Fcitx investigation reproduced the criticals in a minimal GTK harness with both runtime environments; detaching before widget destruction removes them. Lead independently resolved and hashed `libgtk-3`, `libgdk-3`, `libglib-2.0` and `libgobject-2.0`: all provisioned `.so.0` paths resolve to the same host binaries. The old path-only “mixed runtime” diagnosis is not established and must be corrected in the final report. No production fix is accepted yet.
- Provider discovery returned `deepseek-official/gpt-6-astra` without a Session allowlist footer. Explicit same-route investigative children are used; no claim of enforced per-task model routing.
- Independent review confirmed one P2: stale dependency HEAD plus stale generated inventory could pass. Builder run 2 now derives all 71 direct Linux Git pins from locked DEPS and 10 Vulkan pins from the verified parent manifest; stale/dirty/missing and unsupported inputs fail closed. Lead independently compared actual upstream manifests and reran all 38 builder tests.
- Lead final suite: 237 Python tests, 204 passed/33 skipped. All 565 original fingerprints remain unchanged, including the live release engine. Candidate patch/source-seam/GTK IME evidence passes; it is not a repaired shipping runtime.
- Native acceptance is still blocked: no complete provisioned checkout or adequate local build resources. No new engine library or success provenance is shipped. Follow the isolated-host handoff in `docs/testing/linux-shutdown.md`; no release activation before full-plugin native close and Chinese IME verification.
