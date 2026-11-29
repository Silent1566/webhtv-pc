# Shared Dock for browsing detail routes

## Approved scope
User approved making bottomnavigation available from film/source details, TMDB details and person/browsing detail routes. CurrentDock has accepted .42/.58 material, fullheightoverlay, scroll-tail96, auto-hide2s/800ms and dualzone150ms/24px wake; preserve these exact behaviors. Root shellheader is NOT added todetails. PlayerPage and modal/imageviewer/confirmation routes staywithoutmainDock. Settingswidthdiscussion is separate/notimplementedhere.

## Architecture and ownership
Reuse one shared session/controller owned by a small ShellNavigationHost ABOVE the root Navigator in WebHtvApp.builder. A binding from mounted AppShell supplies selectedindex/updatecount and originaldestinationcallback, plus exactregisteredrootRoute/Navigator and cleanup callback. Each eligible Page owns a lightweight ShellNavigationPage view inside its native route. This is one shared navigation state with one visible Dock percurrentroute, NOT a global overlay drawn above Navigator, NOT eightseparatedetailnavcontrollers and NOT masscallsite changes.

Host exists onlyduringappsession, no globalstaticregistry/Expando/singleton/service/AppStatepersistednavigation. Native route/overlay identity preserved; toast/windowsframe orderunchanged. AppShell publicconstructor unchanged. Productionroot useshost; standaloneAppShell without rootHost stillrendersexistingDock usinglocalbindingfallback so existingtests/embeddingkeepworking, but independentlymounteddetailwithoutboundroot remainsunchanged(noinventedrootnav). Newsharedroute tests useactualrootHost+AppShell so supportedcontext is explicit.

## Frozen seam
New file apps/desktop-flutter/lib/ui/shell_navigation.dart exports ONLY these presentation-level publicwidgets/methods (privatecontrollerimplementation free):
~~~dart
class ShellNavigationHost extends StatefulWidget {
 const ShellNavigationHost({super.key, required this.child});
 final Widget child;
}
class ShellNavigationBinding extends StatefulWidget {
 const ShellNavigationBinding({super.key, required this.selectedIndex,
  required this.updateCount, required this.onDestinationSelected,
  required this.onReturnToRoot, required this.child});
 final int selectedIndex, updateCount;
 final ValueChanged<int> onDestinationSelected;
 final VoidCallback onReturnToRoot;
 final Widget child;
}
class ShellNavigationDock extends StatelessWidget {
 const ShellNavigationDock({super.key});
}
class ShellNavigationPage extends StatelessWidget {
 const ShellNavigationPage({super.key, required this.child});
 final Widget child;
 static double bottomInsetOf(BuildContext context);
}
~~~
Host exposes inheritedsession aboveNavigator; binding captures native rootModalRoute/Navigator in its own descendantcontext andregisters/unregistersowner safely (no notify/buildreentry/disposedcallback). ShellNavigationDock wraps exactlyexistingShellDockAutoHide(child:ShellDock) with currentbinding values andsamecallback. In hostcontextit usesonlysharedsession; bindingcanfallbacklocally tokeepmainstandalonefixture behavior. No needpubliccontroller/debughooks/timingknobs. Coremayaddonlyprivateclasses, not newAppState/module responsibilities.

ShellNavigationPage returns childbyte/layout-equivalent whennoactiveboundhost; bounddetail uses full-boundsStack child+Positioned.fill sharedDock. It does notaddtopinset orcopyShellHeader. Its bottomInsetOf returns96foractiveboundrootelse0, and changes notifycorrectly acrossbindingmount/dispose/theme/state. Page adaptersaddthisONLYtoscrollcontentend, notviewportheight/paddingaroundwholeScaffold; wrapperitselfmayalsoinheritShellDockInsetsfordescendantcontentbut don'tdoublecount. RootdialogsoutsidePage scopeandPlayerPage noadapter meanszeroDock/tail. Binding shouldavoidmomentaryduplicatevisibleDock ontransition; sourceunderlyingroutesretainstatebutoffstage routeDocksdon'tpaint/respond. Do notmarkeveryModalRoute noncurrent asnewglobalrenderabovebarrier.

## Navigation semantics
Click anyDockentry fromaneligible detailmustunwindpushedbrowsingstack toexactregisteredAppShellRoute andthenrunexistingdestinationhandler. Do NOTmerelysetunderlyingsection; no new duplicateAppShell. Samecurrentsectionclickfromdetailalso returnsroot. Rootselectedindex andfollowingbadge reflectrealAppShell state. Keeprootsearchpendingkeyword reset/settingsreentrycategory logic/_enterBrowse exactlyexistingcode. Rapidactivation mustnotperformduplicateunwinds orcallafterrootdisposal. Onreturntoroot cancel/clear detailstate viaAppState.clearDetail onlyforintentionalDockexit frombrowsingstack; normalback preservescurrentexistingdetailreturn/selection behavior. Route-lateasyncresultmustnotreopenpage/overwriteclearedstate afterDockexit. Registeredrootrouteidentity not route.isFirst because app maystartnested/hasstartuphistory; no unconditionalpopUntilfirst. For actual Episode rootNavigator pushes over a nested binding, privately preserve a finite chain of native containing-route/Navigator anchors and reveal them outer-to-inner before selecting the registered inner root. Reject saved commands covered by ancestor modals; respect native pop veto and ownership/disposal after each await.

Use native Navigator pushes/pops+existingpopcleanup, not removeRoute handwaving or replacingnavigationstack. ExistingDetailPage explicitlyclearsDetail onback, disposecancelslisteners/toasts; Dockrootexitneedsown cleanupwithoutrewiringdetailbusiness. No newrouteobserver ifnotneeded,nosourcecallsitebroadmigration. If a guard/veto/pendingasyncpremisepreventssafepop, reporthand_backinterface; neverinfiniteunboundedretry.

## Eligible adapters (complete bounded set)
1. DetailPage in browse_pages.dart (normal Scaffold branch). AccountAction/folderearlyreturn branches keepoldresponsibility, notforceDockonto login/webview/filebrowser.
2. TmdbDetailPage in tmdb_detail_page.dart.
3. TmdbPersonPage in tmdb_detail_view.dart (notallstatelessTmdbDetailView nestedcomponents).
4. _EpisodeDetailsPage in tmdb_episode_detail.dart, usedfrombothsourceandTMDBdetails.
WrapactualpageScaffold/outershortcuts atappropriatepoint once, no constructorchange/importAppState intoTMDBpages. Add exactpermainverticalscrollend96viaShellNavigationPage.bottomInsetOf(context); keepbackbuttons/title/filter/episodeaction/callbacks/unplayablepureTMDB semantics andPopScopeescape/cancelunchanged. Personlinks/lastworks/ratings/paginationfooterwhereapplicable stayreachable. No detailsAppBar.top64 global injection. Singlepagewithfailed/loadingview stillcanwakeDock ifboundroot, while itsback remainsworking.

## Verification and evidence
- ActualrootsharedHost+AppShell → normalDetail → TMDB/person/episode nesting. Wake bynewdualzonegeometry, realpointer/Tab, notdirectprivatecontroller. Navigateall8entries inclsameactiveindex; finalvisibleactualtargetpageandnoobscuringdetail; rootNavigatoridentity/selectedbadge/statepreserved. BackonelevelbeforeDockexitworks.
- PlayerPage pushedfromdetail displays0mainDock; underlyingoffstageDockpassivesensorcannotcaptureinput/paintaboveplayer. Dialog/confirmation/imageviewer above detail must remain modal: no Dock view may be inserted above its barrier, receive hit/focus or execute saved navigation callbacks while covered. The underlying route-local Dock may stay mounted behind the native barrier to preserve existing state/geometry; absence of a mounted widget is not the isolation criterion. Closing restores the original detail/controller/scroll.
- Asyncpendingdetailload thenDockexit, lateloadfinishesno stale detailreappearance;rootcontrollerdetach/dispose;themechange;rapidmulti-activation;rootnonfirst/nestedNavigatorwhencheap. No nativeplatformworkunlessrealneeded.
- Fullheight/bottom96scrolltail onlyonbounddetail, standaloneTMDB/person/episode unchanged0; lastactionscrollabovedockclick;reducedmotion/keyboard/resize/dualzoneexistingtestsremain.
- ActualBefore/After sourceDetail andperson/TMDB dark/light1280x800 atsamefixture,showexistingAppBar+contentDockvisible/hidden; Player/modalnegativeevidence canbeassertions ratherthanscreenshots. If no reliableBefore fromsource captureavailable, Afterplusclearfreshnessnote allowed; preferBefore beforeadapterproductionedits. Existingrootcapturesimmutable.

## Execution topology
Fan-out3disjointtasks with frozenhighlevelwidgetseam:
A core host/binding/root integration +unit/root navigationtests (app.dart,shell_navigation.dart,newtests).
B foureligiblepageadapter+tail productionfiles andnewadaptertests.
C route/actualroot regression andvisualfixtures/newtestsonly,can captureBefore before B modifiespages; owns2existingraw-playernegativefixtures ifnecessary. Coreandadapterswait C BEFORE_READY forproduction UI edits, canwriteRED/inspectfirst; core FILE_READY unlocksadaptertestcompilation. SharedFluttertestjobsserialize.
All previousuncommittedchangesretained,8source snapshots .local/detail-dock-before. No releases/build/commit/push. AllSDKcommandsabsolute .local/linux-build/flutter/bin,diskTMPDIR/TMP/TEMP.local/detail-dock-temp/task,LD_LIBRARY_PATHexisting .local/linux-build/sysroot/usr/lib/x86_64-linux-gnu,flock.local/atrium-test-tmp/flutter-tests.lock,--no-pub--concurrency=1,GLASS_SHELL_WRITE_CAPTURES=0. Neveroldhistoricaloutputs/captureflags. Atmost3runsperbrief,read/testcommandsunlimited,boundedartifacts. No newdependency,settingswidth/unrelatedfeatureoutofscope.

## Acceptance
1. DetailswakeDock andnavigateactualrootdestination; no duplicatecontroller/state/draggableheader orrootstack reset.
2. Playerandmodalsremainisolated, gesture/focus/nativeback safe;allpriortrueoverlay/autohide behaviorpreserved.
3. Complete4adaptercoverage+tail tests andstandalone0, loading/errorpaths; no sourceidentity/episodebehaviorchanges.
4. Leadfullfinaldiff againstpresnapshot,newsource+testreview, independentrelevanttests/analyzeformat, realBefore/Afterandfreshreadonlyreview;everyfindingfixed/routedbeforehandoff.
