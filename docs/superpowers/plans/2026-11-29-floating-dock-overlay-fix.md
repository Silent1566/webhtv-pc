# True Floating Dock Correction Plan

**Goal:** Correct fixed bottom reservation and overly dense Dock to actual translucent overlay, retaining final-row reachability through scroll tails.
**Spec:** docs/superpowers/specs/2026-11-29-floating-dock-overlay-fix.md
**Topology:** Fan-out3 disjointtasks, frozen ShellDockInsets contract. Lead ownsdocs/finalacceptance. Sourcebaseline11files saved .local/atrium-overlay-before; priorworknotreverted.

## Task 1: Core overlay / material / evidence / geometry migration (run1/3)
Boundary production app.dart, shell_dock.dart, new shell_dock_insets.dart; tests shell_dock_test.dart, shell_dock_layout_test.dart, shell_redesign_visual_test.dart, shell_rail_capacity_test.dart, phase6_history_page_test.dart, config_source_status_ui_test.dart; optionalnew test/shell_dock_overlay_test.dart. All under apps/desktop-flutter. Cap10source/testfiles; report1; artifacts40 under .local/atrium-overlay-evidence/core.
- [x] Capture same rich-art home/grid Before dark/light regular/compact FIRST, with enoughposters crossing would-beDockboundary; actualroot+fonts. No production editsbeforeBeforegate; sendBEFORE_READY.
- [x] REDtests fullviewport/behindDockpaint/noout-ofrecthitstrip, normalalphamaterialandpixel/contrast, lastrow scrolltail expectation. Freeze scopefileAPI exactspec andsendFILE_READYearly.
- [x] Minimalappremovebottomviewportconstraintandwrapcontentscope96; Docknormaltints, noAPI/selectionchange. Geometrytestsassumeendpaddingnotshrink, apppriororigin/header/nativeplayerunchanged.
- [x] Afteradaptersready runcombinednew/affectedcoretests+samefixtureAftermatrix. Site/keyboard/badge/originregressions, sourceanalysis/format; reportactualpaths/counts/coverage/limits. Readerpagefilesownedothers.

## Task 2: Home / browse / history / favorites end-padding (run1/3)
Boundary lib/ui/home_page.dart, browse_pages.dart, library_pages.dart; test/home_dock_tail_test.dart(new), test/shell_underlap_test.dart, test/startup_notice_layout_test.dart. Cap6source/testfiles; report1; artifacts24 under .local/atrium-overlay-evidence/library.
- [x] WriteREDrealpagetail/standalone0tests, waitBEFORE_READY forproduction andscopeFILE_READYforcompile.
- [x] Addscopebottomonlytosliver/gridscrolltailfollowingexactspec; no changemetadata/pagination/heroalgorithm/controlpositions.
- [x] Verifyhome/contentfullheightviacore, lastgrid/pagination/homeraillastrowclickaboveDock, topunderlap/noticespreserved. Standalonenoinset. Legacytestsobsolete96viewportassertionsmigratedwithinboundaryonly. Runaffectedhome/browse/historytests+analyze/formatandreport.

## Task 3: Search / live / following / settings end-padding (run1/3)
Boundary lib/ui/search_page.dart, search_result_view.dart, live_page.dart, following_page.dart, following_calendar_page.dart, diagnostics_pages.dart; new test/shell_secondary_dock_tail_test.dart. Cap7source/testfiles; report1; artifacts24 under .local/atrium-overlay-evidence/secondary.
- [x] REDrealmainverticalscrolltail testsandstandalone0;waitBeforegate/scopeAPIcompile.
- [x] Addscopedendpaddingonlyperpageexistingpaddingcontract. Preservecalendar/list,hotgrid/merged/groupedsearch,independentsource/channel/group/EPG/linepane,settingsbody/categoryrail. No globalMediaQueryshrink orscaffoldbottompadding.
- [x] VerifylastitemsactionsaboveDockandstandalone/playerlivepanels0, noscrollstate/topgeometryregression; runriskrelevantsuites/analyze/format, reportexact coverageandremainingtestgaps, notguess.

## Task 4: Lead acceptance and documentation (run0)
- [x] Readcompletefinaldiffagainst11savedcurrentfilesandallnewscope/tests; prioruncommittedworkpreserved.
- [x] ActualBefore/Afterposter-richpixelreviewagainstuserscreenshot, fullheight/underDock/mattranslucent+readable, nofullwidthopaquefootstrip. Freshreadonlyfinishreview.
- [x] Combinedaffected+priorregressions,allchangedfilesanalyze/format,disktemp/native/sharedlock,capturewritesbounded/legacyhistorysafe.
- [x] UpdateDESIGN/sidecar/surfacebrief toENDclearancenotviewportreservation; archiveapprovedactualimages+honestlimits, no build/commit.
