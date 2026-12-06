# Apple HIG follow-up

## Decision record
Settled: user approved continuing the recommended next steps: remaining card text scaling, native validation, player keyboard flow and dynamic-background contrast. Preserve navigation, identity, mouse/keyboard conventions and business behavior.
Assumed: existing card one-line title/subtitle semantics and 2:3 poster geometry remain; actual scaler changes height/scroll extent rather than column density or callbacks. No whole-app rebrand.
Ruled out: claiming Windows native verification from this Linux host; dependency/native bridges/player protocol/state changes without separate scope.
Completion: actual nonlinear and1x/1.5x/2x text growth verified, final diffs and Before/After reviewed, regressions/analyzer pass; all verified defects either fixed/retested inside scope or explicitly scoped by user.

## Topology and limits
Fan-out: one coupled card implementation child, independent player-operation audit, independent materials/native-availability audit. No overlap with ongoing writes; prior HIG changes remain intact. Lead owns docs and acceptance. Explicit child route deepseek-official/gpt-6-astra; no Session allowlist recorded.

## Task cards — run1/3 accepted
Boundary: browse_pages.dart,library_pages.dart, optional new module-local poster_caption_metrics.dart; at most3 dedicated card tests. Total source/test files cap6 accumulated. Existing APIs/callbacks/keys/density/ratio remain. RED baseline with realCJK also proves existing history toolbar640px overflow18px@1x/250px@2x; scoped adaptive toolbar reflow in library_pages.dart approved, preserving control order,wide1x layout,actions and live search-input state. Do not edit layout_scale.dart or prior accepted search/glass/common/settings.
- [x] Reproduce capped text and existing narrow-toolbar overflow (cards/red.log).
- [x] Replace clamps with measured caption sizing, grow rows, retain1x appearance and2:3 images.
- [x] Verify real CJK/nonlinear scaling,640/1024/1440,light/dark,actions/scroll and relevant callers.
- [x] Supply complete diff/report and usable real-CJK After captures; original transparent/fallback-font Before is retained for layout diagnostics only, not a pixel baseline. Lead independently reran 105 passing tests and inspected 640px 1×/2× captures. Evidence cap14 accumulated files including/tmp (10PNG+4logs/reports), no overwrite to evade cap.

## Task player audit + confirmed fixes — run2/3 accepted

Lead reproduced2passed/4failed across3defects (lead-player-red.log): in-page F10 does not transfer focus and Down leaks to volume; accessibleNavigation idle controls hidden; rate Escape focus lost. Existing DESIGN.md:535,539,904-906 settles behavior; no new product decision. Continued same child with implementation boundary player_page.dart,player_context_menu.dart,player_overlay.dart,optional player_menu_popup.dart and at most3 dedicated tests including existing probe. Total source/test cap7; total deliberately written files cap16 accumulated across audit+fix (evidence cap9,PNG cap4, including manual temporary artifacts). Existing test-harness temporary data cleaned by its normal teardown and ordinary runner outputs are excluded from this point; prior run2 automatic fixture file count is unknown under the original broad wording. No native bridge/playback/state changes. Must preserve3sec pointer timeout and keyboard/assistive retention, support hierarchical menu navigation/actions and Escape focus return, prove live accessibility flag changes. Reviewer-only production restriction below applies to original audit, superseded only by this scoped delta.
Read-only production boundary: player UI/keyboard routing and relevant tests; evidence only under follow-up/player. No production edits or changes to existing tests. Optional new verification-only test test/hig_followup_player_probe_test.dart is allowed; it counts toward the6 accumulated evidence-file cap including temporary probes. stdout for logs.
- [x] Verify keyboard traversal, hierarchical menu isolation, rate-menu restoration, and editable/modal focus protection.
- [x] Verify ordinary 3-second idle and live accessible-navigation changes, preserving controls during keyboard use.
- [x] Repair all four reproduced defects: context-menu focus/shortcut leak, accessible-navigation idle hide, rate trigger focus loss, and sheet indicator contrast.

## Task materials/native audit — run1/3 accepted
Read-only production boundary: theme,GlassSurface,player controls and existing material/capture tests. New verification fixture under follow-up/materials or/tmp or optional test/hig_followup_material_probe_test.dart; no production or existing-test edits. At most9 evidence files accumulated including temporary probes (PNG cap5,nonPNG cap4) after confirmed actual-sheet-indicator counterexample; extra Before capture allowed without overwriting existing4PNG.
- [x] Verify representative actual material controls; Lead replayed 32 indicator cases and 128 shell-label cases.
- [x] Trace pinned Windows engine to app high-contrast path; Windows OS settings, IME, Narrator, and live video remain unverified here.
- [x] Retain immutable RED measurements and matched 3200×720 sheet captures. Actual indicator after paint ≥3.104:1, with unchanged geometry; bare-material stress limits are not general product failures.

## Native Windows acceptance checklist (not executed on this Linux host)
- [ ] Use a build from this revision on Windows; record OS/build, monitor resolution, display scaling, app theme and accessibility text-size settings.
- [ ] Exercise100%/150%/200% display scaling separately from Windows text size; verify card text/toolbar at narrow and wide window widths without clipping or inaccessible actions.
- [ ] Toggle Windows high contrast while the app is open; verify actual MediaQuery propagation, opaque glass fallback and unchanged focused input/selection. Source inspection alone is insufficient.
- [ ] Use a physical Chinese IME during live window resize and search loading/cancel; verify composing text and active input connection.
- [ ] Keyboard-only search/open/play/seek/volume/rate/episode/subtitle/menu/back; verify shortcuts do not leak through editable/modal contexts and dismiss returns focus. Test native popup window as well as in-page/fullscreen menu.
- [ ] Enable Windows Narrator; inspect reading order, names/roles/states, menu actions and idle control availability. Do not substitute injected accessibleNavigation for this step.
- [ ] Check bright/dark/saturated active video for readable controls and visible focus; record failures separately from component compositor results.

## Independent read-only review — run1/3
- [x] Read-only reviewer found no concrete defect in scope; independently ran 36 focused and 72 menu/material tests, plus clean scoped analysis. Large-library profiling and native Windows remain distinct limits.

## Lead acceptance — run1/3 passed on Linux
- [x] Review the final diffs, CJK card After captures with unreliable-Before note, and matched indicator captures limited to the 32×4 paint region.
- [x] Route and verify fixes for reproduced findings; preserve first-round contracts.
- [x] Independently run 36 test files: 585 passed, 5 optional capture skips; 24 changed/new Dart files format/analyze clean.
- [x] Update DESIGN.md and acceptance evidence; hand off the unchecked native Windows checklist above.
