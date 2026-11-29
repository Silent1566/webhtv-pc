# Shared Detail Dock Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: subagent-driven-development. Follow checkbox tasks; Lead owns acceptance and documentation, children implement exact disjoint boundaries.

**Goal:** Make the same bottom navigation available on eligible browsing details, with real root destination switching and no player/modal leakage.
**Architecture:** A root session Host above Navigator, AppShell binding and route-local Dock views keep route-native stacking. Four detail types adopt one page wrapper and end-only inset. Three disjoint tasks share frozen widget signatures, not global controllers.
**Tech Stack:** Existing Flutter/Dart, ShellDock/ShellDockAutoHide/ShellDockInsets, native Navigator/Inherited state, no dependencies.
**Spec:** docs/superpowers/specs/2026-11-29-shared-detail-dock.md

## Global Constraints
- Exact Host/Binding/Dock/Page seam in spec; no AppState-global UI registry, routecallsite wholesale rewrite or global overlay above modals.
- Preserve prior accepted material/fullheight/endtail/dualzone/pointer/focus/autohide, header/caption/player responsibilities and all detail business callbacks.
- Source snapshots8files .local/detail-dock-before; never reset toHEAD or overwritehistoricalcaptures. NewBefore from actualpages beforeproductionedit is gate.
- SDK .local/linux-build/flutter/bin; diskabsoluteTMPDIR/TMP/TEMP .local/detail-dock-temp/task; nativeLD .local/linux-build/sysroot/usr/lib/x86_64-linux-gnu; sharedflock .local/atrium-test-tmp/flutter-tests.lock; tests--no-pub--concurrency=1; GLASS_SHELL_WRITE_CAPTURES=0.
- At most3runs perbrief cumulative; nohelpers/install/deps/commits/pushes/buildcleanup. Rununit/widget regressions andsourceanalysis; do not claimunrunrealWindowsGPU/decoder.

## Task 1: Shared navigation session and AppShell binding (run1/3)
Files: modify lib/ui/app.dart, create lib/ui/shell_navigation.dart, test/shell_navigation_test.dart, optional test/shell_navigation_root_test.dart under apps/desktop-flutter. Source/testcap4, report1; artifacts24under.local/detail-dock-evidence/core.
Pointers: app.dart:356 rootbuilder, :514 lifecycle, :1480 currentDockcallback; shell_dock_auto_hide.dart:54 route/focushold; shell_dock_insets.dart default0; detailstateclear app_state.
Consumes spec4widgetsignatures, produces usableFILE_READY without publiccontroller/debughooks. Rootconstructor/backwardsstandaloneAppShell preserved.
- [x] RED real host+binding+NativeRoute tests selectedindex/updatecount, attach/detach/rebuild/dispose, standalonefallback/nohostdetail, rootroute notfirst and nested detailstacks.
- [x] WaitBEFORE_READY, then implement Host inheritedsession aboveNavigator andbindingaroundAppShell subtree replacingonlycurrentDockhost withShellNavigationDock; exactrootRoute/Navigator capture. Destinationfromdetail unwinds exactroot, runscleanup thenoldhandler; rapidcommands deduped; no fakeunderlyingonlyswitch.
- [x] Implement ShellNavigationPage boundwrapper+bottomInsetOf active96else0, noheader/nohitstrip/playerdefault. NotifyFILE_READY early; native coveredroute/modal/passivefocus exclusions use existing primitives.
- [x] Verify realtargetall8 andsameindex/detailreturn, rootidentity/state/keyword/settings/badge behavior;cancelled/lateloadclearexit; no disposedcallbacks/builddirtyerrors. Runprior16autohide/rootregressions/analyzeformat. RequiredRED/GREEN logs/diff/lifecyclecases/report.

## Task 2: Eligible detail adapters and scroll tail (run1/3)
Files: lib/ui/browse_pages.dart, tmdb_detail_page.dart, tmdb_detail_view.dart, tmdb_episode_detail.dart; new test/detail_dock_adapters_test.dart. Cap5source/testfiles; report1; artifacts24under.local/detail-dock-evidence/adapters.
Pointers: browse_pages.dart:4091 normalDetailScaffold/:4150 ListView/:2308 close/:2167 dispose; tmdb_detail_page.dart:383Scaffold/:463scroll; tmdb_detail_view.dart:3470personScaffold/:3528ListView; tmdb_episode_detail.dart:611CallbackShortcuts/PopScope/:643scroll.
Consumes ShellNavigationPage andstaticbottomInsetOf exactspec. No constructors/core/services/state/publiccallbacks changes. Wrapeachactualrouteonlyonce, no genericnesteddetailcomponents.
- [x] Preparetests/inspectonly untilBEFORE_READY. WriteRED defaultnohostunchanged0/boundpage96/wakeupall4types/endactionstandalone andloading/errorpaths; waitcoreFILE_READYfornewAPIcompile.
- [x] WrapsourceDetailnormalScaffold (respectaccount/folderearlyreturns), TMDBdetail,person,episode withpageadapter, keepnativeAppBar/back/shortcuts/PopScope. Addbottom96onlyscrollend onboundpages; no viewheightcut or top64.
- [x] Verify realbottomcontentactionatmaxscrollabovedock, doublewrappernone, player/source/episode/unplayableTMDB semantics unchanged; existingdetail/person/episode/back/race testsGREEN/analyzeformat. NotifyADAPTERS_READY whenall4wired, continuefinalverification/report.

## Task 3: Actual root routing/negative cases and visual evidence (run1/3)
Files: new test/detail_shell_navigation_test.dart, test/detail_shell_navigation_visual_test.dart; may modify test/shell_dock_layout_test.dart and test/full_glass_root_test.dart ONLYif concrete integration changes requiremigratedassertions. Cap4source/testfiles (production0),report1; artifacts40under.local/detail-dock-evidence/flow.
Pointers: actualfixtureStationFixture/mountShellRoot in site_picker_origin_visual_test/shell_redesign_visual_test readonly; phase3_detail_page_test andphase4personHTTPfixtures readonly; playerharness readonly.
- [x] FIRSTcaptureactualBefore sourceDetail andpersonorTMDB dark/light1280x800 localdeterministicservice/fonts, existingnativeAppBar androotAppShellunderroute. BEFORE_READY4PNG gate thenallproductionwritersreleased. NewHostAPI notavailableyet soBeforefixturemustnotimportmissingmodule, no recreatedBeforelater.
- [x] AftercoreFILE_READY+ADAPTERS_READY, buildactualrootHost+AppShell case enteringnormalDetail→person/TMDB/episode, dualzonewakepointer/Tab, rootDock8dest andsamecurrententryvisibleactualrootpage afterunwind. Originalbackreturnsonelevel/statepreserved.
- [x] NegativecasesactualpushedPlayer0Dock, nativeDialog/confirmation/photoPopup notclickthrough/nofocusleak, closemodalreturnsdetail; rootnotfirst/nesting/rapidselection/lateasyncclear/disposaltheme. Do not replacecriticalpageswithliteralScaffoldlabels foractualflowproof, smallunitroutefixturesonlyascomplement.
- [x] CapturematchedAfter4PNG+hidden/revealed/compactdetails wherecheap, verifyfullheight/tail/no duplicateheader; runnewtests+coreaffectedregressions/analyzeformat, reportactualtestskips/limits. Sourcehelperimportsnoeditsoutsideboundary. NotifyBEFORE_READY promptly, keepactive throughgatework/finalevidence.

## Task 4: Lead acceptance and docs (run0)
- [x] Readcompletefinal8baselinefiledeltas+newsharedsession andtests, nativeback/asynccleanup/generations/rootrouteidentity/modal/player isolation. Anyknownfindingre-dispatch beforedelivery.
- [x] Independentriskcombinedtests/analyzeformat, actualBeforeAfterdetailimages, freshreadonlyreview andallcriteria checkednotchildreportonly.
- [x] UpdateDESIGN/sidecarbrowsing-detailallowed/player-modalexcluded/tailonlyrules; archivefinalimages/verification withtruthfulnative/GPUlimits. Settingswidthstilloutofscope.
