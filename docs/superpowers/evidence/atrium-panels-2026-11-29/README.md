# Atrium-inspired panel interaction evidence

Specification: [2026-11-29-atrium-panel-interactions.md](../../specs/2026-11-29-atrium-panel-interactions.md).

These are actual software-rendered Flutter AppShell/PlayerPage fixtures (RepaintBoundary → PNG), not mockups. Device pixel ratio 1; deterministic local station/episode data, real CJK/Material fonts. No source network calls or real film playback is claimed. The player fixture uses a mock media engine and a black video surface. The real OSD clock was not frozen; clock digits can differ between player pairs.

| Scenario | Before / After | Viewport / text scale | Intended difference |
|---|---|---|---|
| Station dark | station-dark-before.png / station-dark-after.png | 1280×900 / 1.0 | Stable layout and material identical; entrance/exit direction and lifecycle changed |
| Station light | station-light-before.png / station-light-after.png | 1280×900 / 1.0 | Same as dark; settled PNG pair byte-identical |
| Station entrance dark at 80ms | station-dark-enter80-before.png / station-dark-enter80-after.png | 1280×900 / 1.0 | Directional motion toward invoking control; same final panel dimensions |
| Subtitle dark | subtitle-dark-before.png / subtitle-dark-after.png | 1280×800 / 1.0 | Bottom sheet becomes bounded popup next to actual subtitle control |
| Subtitle light compact | subtitle-light-compact-before.png / subtitle-light-compact-after.png | 1024×640 / 1.3 | Same anchored popup, safe bounds and enlarged text |
| Episode light compact | episode-light-compact-before.png / episode-light-compact-after.png | 1024×640 / 1.3 | Large readable grid preserved; origin-aware route and lifecycle only |

Additional matched entrance-at-80ms station images, compact station 600×420/text1.4, other player dark/light pairs and RED/GREEN logs are in task-local .local/atrium-evidence/{core,station,player}. The committed selection here is copied, not generated from a recreated interface or altered screenshots. Historical captures were not overwritten.

## Verification method

Behavior coverage includes captured root-overlay anchor geometry, root Navigator/local themes/custom barriers, Tab/Enter/Escape/Space, focus loop/return and no focus theft, reduced motion, window/inset changes, long subtitle pointer scrolling, duplicate callbacks during open/reverse, selection/queue/subtitle callbacks and underlying video bounds/no filter.

Tests use disk-backed TMPDIR/TMP/TEMP under .local/atrium-test-tmp and a shared flock for this 4GiB host; native tests load the existing local mpv dependency path. Baseline: 44/44 focused tests passed. Final integrated verification is recorded in the lead delivery review, not inferred from these PNGs.

Windows compositor/GPU performance, native WebHome window integration and production media decoding were not exercised by these software-rendered fixture captures.
