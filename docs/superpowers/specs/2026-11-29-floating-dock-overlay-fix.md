# True floating dock correction

## User evidence and root cause
User screenshot035f914ebad6d3454adab7adc401575017261608b341c02207b3003a70738cdd shows home poster content clipped at a full-width boundary above Dock, while user expects a floating semitransparent menu. Lead confirmed app.dart Positioned.fill(bottom:kShellDockContentClearance) shrinks ALL page viewports by96px; ShellDock uses dense .62/.74 tint so it samples mostly background instead of posters. Previous empty-home acceptance failed to expose this. This user screenshot supersedes previous shell clearance approval.

## Settled correction
- Main pages occupy full shell viewport down to bottom; remove fixed96px reservation from app.dart only. Dock stays a Stack overlay bottom16,80high, natural width/current8routes and mildiconmotion unchanged. No bottom-wide backdrop scrim/material/opaque strip. Pointer events outside boundedDock go to content.
- Preserve ability to reach last content: add96px to the END of each relevant scrolling content region, NOT Padding/SafeArea around page, NOT MediaQuery viewport shrink. At ordinary/mid scroll content paints behind Dock; at max scroll last actionable row/footer can reach above it. Short pages/empty states remain fullheight. No hidden data/lastitem/callback changes.
- New shared app-local inset contract is inherited only by shell CONTENT subtree, never rootNavigator/player/dialog. Standalone page defaults0. Readers add end-padding only; keep64topunderlap/notices/header/nativecaption unchanged.
- Dock reuses one clipped GlassSurface, normal tint .42dark/.58light from existing AppGlass rather than dense. Content visibly contributes color/detail under blurred surface, readableink >=4.5:1 in representative bright/dark syntheticbusy fixtures. No refraction/panel rim/decorative panel shadow/peritemblur/video sampler. Technical readability exception: a tight functional per-glyph halo/outline for Dock labels/icons may use existing theme surface/ink colors, following Atrium glass typography prior art; it must not create glow, a lifted panel or destination backplates. Verify raster ink against adjacent contour >=4.5 on broad white/black and moderate busy backgrounds while preserving normal panel alpha. If measuredcontrast needs localink adjustment, useexistingtheme ink/semanticcolors; don't makeDockopaqueagain. Preserve actualhitboxes/selection/focus/badge/motion/keyboard.
- Do not auto-hide, resizeDock, addsettings or changeheader. Retain all previous source/origin/player/safety fixes. New screenshots MUST include seededposter rails/grid under and aroundDock, not only emptyhome/background. Syntheticcoloredart is labeledtestmaterial; don't invent externalfilm assets.

## Frozen shared interface
File apps/desktop-flutter/lib/ui/shell_dock_insets.dart:
~~~dart
class ShellDockInsets extends InheritedWidget {
 const ShellDockInsets({super.key, required this.bottom, required super.child});
 final double bottom;
 static double bottomOf(BuildContext context);
 @override bool updateShouldNotify(ShellDockInsets oldWidget);
}
double shellDockBottomInsetOf(BuildContext context);
~~~
Defaults0 when scopeabsent; negative/nonfinite input rejected/clampedaccordingexistingassertstyle. AppShell passes kShellDockContentClearance=96 to scope aroundcontentLayoutBuilder. No universalrenderobject or scrollcontroller mutation. Keep constant name as scrolling END clearance (not viewport reservation) to minimizechanges. Dock API/header/frame unchanged. Components/readerimports independent.

## Page end-inset coverage
- Home: finalSliverToBoxAdapter existing32px tail becomes32+scopebottom; heroheight uses fullconstraints. Seedhistoryart/rails to prove behindDockmid-scrollandlastrowreachable.
- Browse: add tailsliver aftergrid/paginationfooter; no doublecountgridpadding. Empty shortstate not96px viewportcut.
- History/favorites: GridView.bottompadding existing+scope, topunderlapunchanged.
- Following list and calendar: relevant mainverticalscroll endpadding +scope. Compactcalendar/list remainsreachable, independentcalendarroute noScope0.
- Search: bothhotlandinggrid and merged/groupedresults scrolling endpadding; suggestions are transient and notDocktail; preserve searchfilters/scope/callbacks.
- Live: each independent shell source/channel/group/line/EPGvertical scroll endpadding +scope, standalone/playerlivepanels0.
- Settings: category bodyandverticalcategorynav scrolltail +scope. No wholecolumnheightdeduction.

## Execution / evidence
Fan-out3 tasks: coreoverlay/material/newscope+fixture+testmigration, home/browse/library tails, following/search/live/settings tails. ExactscopeAPI frozen. Children may write inparallel withdisjointfiles. Core capturesBeforeposter-richscene BEFORE productionedit, sendsBEFORE_READY; othersmaytest/inspectfirst. SubsequentAfter sameviewport/theme/data/scroll state. Source snapshots already under .local/atrium-overlay-before, currentuserimage asacceptancereference.
AllFlutter/Dartcommands explicit .local/linux-build/flutter/bin SDK,diskabsoluteTMPDIR/TMP/TEMP .local/atrium-overlay-temp/<task>, nativeLD_LIBRARY_PATHexisting .local/linux-build/sysroot/usr/lib/x86_64-linux-gnu,sharedflock .local/atrium-test-tmp/flutter-tests.lock,--no-pub--concurrency=1. GLASS_SHELL_WRITE_CAPTURES=0; neveroldhistoricaltestwrites. glass_surface output safetyalreadyfixed; runonlysafeisolatedoverrideifnecessary. Noinstall/commit/push/cleaningunrelated. Max3runsperbrief.

## Acceptance
1. Fullheight shellcontent extendsbehindDockat midscroll withart; no fullwidthbottomcutoff; header48caption64strip unaffected.
2. Lastactionablecontent in home/browse/history/favorites/followingcalendar/search/live/settings can scroll aboveDock andclick, standalonepagesnotpadded. Cleargeometry+pointertest, not onlyconstants.
3. Before/After dark/light sameposter-richscene regular1280x800+compact1024x640 and darkbusy/brightbusy Docksampling. Representative label/icon ink versus its actual adjacent functional contour must reach4.5; report raw ink-versus-panel failures separately on extreme backgrounds rather than claiming those ratios pass. Raster samples and visual evidence jointly validate readability, not a universal WCAG certification. Panel contribution/transparency must remain measurable; alphaaloneisnotsufficient.
4. Existingdock/origin/native/playerbehavior+scrollnotices regressionspass; migrateoldviewportreservationassertions into trueoverlayandendtailasserts. Noweakeningfunctionalcoverage.
5. Lead independentdiff/actualpixel/art/scrolltests+completechanged-fileanalyze/format; freshindependentfinishreview incorporatinguserimage. Everyfindingfixed/routed, docssupersedeold96pxviewportinstruction. No claimrealWindowsGPU/decodedvideo.
