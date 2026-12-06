# HIG runtime validation and evidence-led optimization

## Decision record

- User objective: modify, launch and verify, then continue justified optimization until the overall pass is complete. No commit/push or user-data mutation is requested.
- Preserve the settled HIG design, default density, 2:3 posters, real/nonlinear text scaling, fallback fonts and accessibility behavior. Optimize only a measured path; no speculative UI redesign.
- The preceding two-run snapshot establishes a large-N caption measurement cost, not native release latency. All claims must state platform/build mode. Native Linux proof does not certify Windows.

## Execution and acceptance

1. **native-launch — runs 1–2/3 completed; external teardown findings accepted by user.** Rebuild and launch the current real Linux application in isolated display/data paths. Capture actual application UI, navigate core pages and record runtime errors/liveness. Evidence-only boundary, no source/config/SDK writes. Exclusive SDK/build window.
2. **caption-probe — run 2/3 completed; production candidate rejected on AOT evidence.** Diagnose `posterCaptionExtent` and propose the smallest fully equivalent optimization. Read SDK contracts and stage at most three throwaway `tool/library_quality/caption_probe*` files plus four evidence files (expanded for debug/profile proof). Do not run SDK tests until the native worker relinquishes it. Preserve actual text/font/layout inputs; bounded memory and complete invalidation are mandatory for any cache.
3. **Implementation — run 0/3, not needed.** The candidate did not show stable AOT benefit. Keep the current production helper; no speculative cache or dependency/lifecycle change. Archived throwaway experiment sources outside the shipping test tree.
4. **Lead acceptance — run 1/3 passed within user-selected HIG scope.** Current release build/start/navigation checked, 90 independent tests passed, 24 exact visual baselines unchanged, and AOT raw statistics independently verified. The user explicitly accepts the two external Linux teardown limitations, not a claim that they were fixed.

## Caption experiment decision

The fresh-TextPainter-per-string candidate preserved all 20,000 per-caption profile checks, but its four 5,000-record AOT median improvements were −1.26%, +3.28%, −1.95%, +1.39% (negative means slower). It only won substantially in assertion-enabled debug mode, where the reused-painter invalidation captures stack traces. Reject the production refactor: no robust AOT benefit, no cross-build cache, no direct-Paragraph rewrite. Preserve real text/fallback correctness. Raw proof is under `.superpowers/sdd/2026-12-05-hig-runtime/caption-probe/`.

## Runtime finding and routed follow-up

The current release build and navigation passed, but normal window close logged GLib-GObject NULL-instance / signal-disconnect criticals and an implicit-view removal error. Lead did not accept this merely because exit was 0. `native-launch` completed read-only diagnosis in run 2/3 with six cumulative evidence files, after the AOT benchmark window finished. Run 2 independently located host Fcitx teardown and pinned Flutter implicit-view removal; the child returned a clean hand_back, no out-of-boundary mutation. Exact engine binary hashes, stack and view_id=0 breakpoint corroborate the findings. The user replied `1`, explicitly choosing completion of this HIG pass with the two named external limitations accepted. Keep native Chinese IME and the pinned SDK; do not expand into platform repair. No hidden waiver or dependency change.

## Final hand-off state

The user resolved the previous blocker by selecting option 1: finish this HIG optimization pass and record Fcitx/GTK teardown plus Flutter implicit-view removal as accepted external limitations. Overall acceptance is complete within that scope; it is not Windows certification or clean Linux shutdown certification. Final status verification preserved all 533 production Dart and 24 golden fingerprints, confirmed the existing 90-test receipt and `git diff --check`, and confirmed rejected diagnostic sources are archived outside the shipping test tree. No unchanged measurements were rerun, and no commit or push was made.

## Proof and stop criteria

Pre-change fingerprints: `.superpowers/sdd/2026-12-05-hig-runtime/preflight.json`. Existing performance evidence: `.superpowers/sdd/2026-12-05-library-quality/lead-benchmark-{1,2}/benchmark.json`. Preserve all earlier uncommitted HIG work and unrelated build directories.

End the optimization pass when current application launch/navigation works, the measured hotspot is improved or documented as requiring a separately scoped approach, all risk-relevant regressions pass, and no remaining concrete defect is identified. Do not introduce speculative changes just to continue the loop.
