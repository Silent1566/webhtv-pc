# 导航站播放机制 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Track checked steps and report RED/GREEN evidence.

**Goal:** 实现已定的四模式导航播放与可配置来源范围/排序的独立并行换源会话，默认首个可靠匹配者起播。
**Architecture:** 属性/偏好契约先冻结；独立匹配会话接现有取消、站点搜索/详情和播放能力，不接普通 activeSearch。Hybrid：共享接缝顺序实施，UI 与纯会话测试在契约冻结后可分别派工；不并行改 AppState/browse_pages 等共享文件。
**Tech Stack:** Flutter/Dart，现有 SiteService、RequestCancellation、UiPreferencesStore、SettingsFile、media-kit/MDK。
**Spec:** docs/superpowers/specs/2026-12-02-navigation-playback-design.md（2026-12-02 增量：waitForHigherPriority 默认 false）。

## 当前修订：详情优先（2026-12-03）

最新用户决定覆盖旧起播/回退规则：自动分支先到详情，后台并线、不自动播放；默认“自动匹配”卡片点击后匹配具体季集，手选真实线路只播该线路。去掉强制等待偏好。0 线路只有通用通知，没有中间页/自动搜索。四模式与来源范围/超时保留。旧任务表及下方接口是历史验收记录，不作为新逻辑实现要求。

采用 Lead-Core 完成共享路由、作品发现/精确播放分离、详情线路/点击所有权；独立设置清理子任务只修改六个模型/UI/测试文件。运行账本与实际 RED/GREEN 见 .superpowers/sdd/navigation-diagnosis/detail-first-task.md。禁止改写用户配置/数据、不提交或发布。

## Global Constraints

- waitForHigherPriority 默认 false；关闭时首个通过可靠身份与目标集定位的来源先播，开启才等待更高优先级源终态。
- 请求有界并行，派发与候选展示顺序按用户优先级，健康排序不覆盖它；首次起播后后台继续匹配，不抢播。
- 单源匹配预算默认 5 秒、有效整数 1–60；排队不计时；取消后迟到请求不能改状态/起播。
- 自动只用当前配置 searchable/changeable/可运行/未屏蔽/非 indexs 来源；普通搜索兜底范围为所有可搜索源。
- 仅改任务路径；保护 apps/desktop-flutter/build_android_execution/ 与 build_exec/；不提交、不推送、不删构建产物，不新增依赖。
- 路径均相对 apps/desktop-flutter，除非写明 repo 根。SDK 用 repo .tools/flutter/bin/flutter；测试低并发并把 TMPDIR 指向可写工作区临时目录或 /var/tmp。

## Decision Log

- User: 强制等待独立设置、默认关闭；不用更快返回的低源等待高源（除非开启）。
- Ruling: 设置落在 ui.navigationPlayback，复用 UiPreferencesStore 同步原子共享写盘；不新建设置文件/写盘者。
- Ruling: 默认不改变 Site 直接构造器参数值；从普通 TVBox JSON 导入的 searchable/changeable/quickSearch 采用安卓缺省与 0/1/2 语义，保留 WebHome 等适配器显式默认。避免测试 fake 和显式构造者无关行为变化。
- Ruling: 工程已有隔离 worktree wt/dev3，HEAD 8ed9bd0；无需再创建 worktree。

## Task Ledger

| Task | State | Runs | Scope |
|---|---|---|---|
| T1 基础偏好/属性契约 | accepted | 1/3 | core/navigation_playback.dart, core/protocol.dart, services/ui_preferences_store.dart, test/navigation_playback_settings_test.dart, test/navigation_playback_persistence_test.dart, test/navigation_source_capabilities_test.dart |
| T2 独立匹配会话 | accepted | 2/3 | services/navigation_playback_session.dart，core/navigation_playback_target.dart，tests 对应；共享模型仅协商后增量 |
| T3 入口/播放/搜索接力 | accepted/Lead-Core | review 3/3 | AppState adapter, browse_pages, player_page, search_page；对应目标测试 |
| T4 设置与来源管理 UI | accepted | 3/3 | navigation_playback_settings_page.dart, diagnostics_pages.dart, widget/visual tests；不改其他 UI 业务 |
| T5 终审与验收 | accepted | 1/3 | 只读 review、测试、证据；发现问题回原任务边界修复 |

## T1 基础偏好/属性契约

**Files:** 按 ledger 的 6 文件，不扩写入口/会话。
**Source pointers:** core/protocol.dart:47,501–620；services/ui_preferences_store.dart:237,465,544,761,1158,1413。
**Interface:**
~~~dart
enum NavigationPlaybackMode { legacy, sourceAware, autoPlay, search }
class NavigationSourceSelection {
  const NavigationSourceSelection({bool allSources = true,
    Set<String> selectedSiteKeys = const {}, List<String> prioritySiteKeys = const []});
  bool includes(String key);
  List<String> orderKeys(Iterable<String> availableKeys);
  // copyWith / toJson / fromJson / value equality
}
class NavigationPlaybackSettings {
  const NavigationPlaybackSettings({NavigationPlaybackMode mode = NavigationPlaybackMode.sourceAware,
    int matchTimeoutSeconds = 5, bool waitForHigherPriority = false,
    Map<String, NavigationSourceSelection> byConfig = const {}});
  NavigationSourceSelection forConfig(String scopeKey);
  NavigationPlaybackSettings withConfig(String scopeKey, NavigationSourceSelection selection);
  // copyWith / normalized / toJson / fromJson / value equality
}
// UiPreferencesStore:
NavigationPlaybackSettings get navigationPlayback;
Future<bool> rememberNavigationPlayback(NavigationPlaybackSettings settings);
~~~

- [ ] RED: core settings tests verify absent/malformed JSON defaults, false wait flag, custom empty selection, dedup/order/new-key append, per-config isolation.
- [ ] RED: capability tests call real Site.fromJson for missing, null, 0/1/2, booleans, strings and assert unrelated asFlag still unchanged. Default ordinary JSON must enable 3 capabilities; explicit adapter values must retain semantics.
- [ ] RED: persistence tests bootstrap a real temp settings file, save/load navigation settings, preserve foreign ui and root segments; test failed write does not claim new preference saved and retry succeeds.
- [ ] GREEN: add immutable settings and narrow capability parser (do not change generic asFlag); wire ui subobject read/write/get/remember.
- [ ] Run focused tests and analyzer on edited files once final changes settle. Record RED/GREEN commands and output. No git commit.

## T2 独立匹配会话

**Files:** core/navigation_playback_target.dart, services/navigation_playback_session.dart, test/navigation_playback_session_test.dart, test/navigation_playback_matching_test.dart.
**Consumes:** T1 settings; Site/Vod/VodPlayLine, RequestCancellation; existing TMDB/season/resume pure matching.
**Produces:** one observable session with ordered source states, matched candidates, first-ready/priority-wait selection, single-attempt completion/failure reporting, cancellation, search snapshot. Playback remains caller-owned and background calls never play.

- [ ] Define smallest concrete target/match/result interface before implementation; freeze in this plan and pass exact signature to T3/T4.
- [ ] RED with Completers/controlled timers: A/B simultaneous in-flight; false mode B wins immediately, true mode waits A, A timeout releases B; queued C gets own deadline only on dispatch.
- [ ] RED: filters zero requests outside selection; quick support affects request form not participation; same source details share budget; all sources attempted beyond 12; cancellation discards stale results.
- [ ] RED matching: TMDB or normalized title/year reliable identity, required season/episode, movie main feature, conflicts rejected, ambiguous → fallback.
- [ ] GREEN: implement session and injected cancellable search/detail adapter, never selectedSite/selectedVod/activeSearch, no background play/sniff, first success locks playback outcome.
- [ ] GREEN: failed initial open offers another candidate at most once each; never parallel playback opens, late attempt receipt ignored; candidate list sorted separately from readiness ordering.
- [ ] Focused test + analyze; save evidence and freeze exact interface.

## T3 入口/播放/搜索接力

**Files:** state/navigation_playback_state.dart, state/app_state.dart, ui/browse_pages.dart, ui/player_page.dart, ui/search_page.dart and strictly related tests (split into smaller boundary if needed).
**Source pointers:** browse_pages.dart:1038,1583,3334,3459,3697,5639,5986；app_state.dart:2748,4414,7611,7891；site_service.dart:207,238,585；search_page.dart:56–76。

- [ ] RED: four modes on true navigation card and detailed episode; legacy remains original explicit search, ordinary playable/folder/action unchanged.
- [ ] RED: auto sessions independent of ordinary activeSearch; cancel/change-config/new movie rejects stale output; owned background survives detail→player transition.
- [ ] GREEN: AppState exposes saved settings/selection and task adapter; playback route accepts owned session and reports true playing vs pre-start failure.
- [ ] GREEN: matched sources accessible through existing switch UI; explicit switch re-reads current episode/position; background only adds choices.
- [ ] GREEN: exhausted auto opens SearchPage once with keyword/identity/episode/resume and initial results; expand all searchable sources, quick results not mistaken for full-search completeness; preserve return stack.
- [ ] Run navigation/source swap/history/quick tests and relevant widget tests. Add legacy fixtures explicitly where old tests intentionally test old mode.

## T4 设置与来源管理 UI

**Files:** ui/navigation_playback_settings_page.dart, ui/diagnostics_pages.dart, test/navigation_playback_settings_page_test.dart, test/navigation_playback_visual_test.dart; adapters in T3 not concurrently edited.

- [ ] Read impeccable craft-floor immediately before UI edits; preserve existing SettingsDetailScaffold, sections, wallpaper/theme/token system.
- [ ] RED: reachable from 设置→播放; four modes, timeout valid range and default 5; wait switch default off and persistence; source scope all/custom, 0/1/many selected.
- [ ] RED: source name filtering doesn't drop selection/order; drag handle and up/down keyboard semantics; disabled source reason; restore order vs all scope independent.
- [ ] GREEN: bind to frozen T1/T3 settings interface and show clear consequences of default response-first vs strict waiting; writes fail visibly, no silent fake save.
- [ ] Captures Before/After for modified existing settings surface same viewport/theme; new detail page After-only permitted with note. Cover narrow desktop and dark/light.
- [ ] Focused widgets/visuals and analyze.

## T5 Lead Acceptance

- [ ] Independent final diff check against spec A1–A20 and latest wait setting; untracked before-work artifacts preserved.
- [ ] Run combined focused regression tests with bounded output, then flutter analyze --fatal-infos lib test (or exact established command).
- [ ] Review request evidence confirms quick/normal payload, no scope-out requests, independent cancellation, background never play/sniff; resolve found defects before delivery.
- [ ] Update ledger with runs, evidence and remaining limitations; no merge/commit unless explicitly requested. Final user summary distinguishes code tested vs environment unavailable.

## Recovery Anchor

已在 wt/dev3 实施并验收。保留原有未跟踪目录 build_android_execution/、build_exec/；未提交、合并或发布。
## Frozen T2 Interface (2026-12-02)

core/navigation_playback_target.dart:
- NavigationPlaybackTarget({required Vod vod, TmdbIdentity? identity, int? seasonNumber, int? episodeNumber, ResumeSeed? resumeSeed, int? resumeSeasonNumber, bool isMovie=false}); fields immutable.
- NavigationPlaybackMatch({required Site site, required Vod vod, required List<VodPlayLine> lines, required VodPlayLine line, required int episodeIndex, required String confidence, int? seasonNumber, int? episodeNumber, Map<String, SwapLineRoute> routes = const {}}); key stable by site/vod/line; episode getter.
- NavigationPlaybackMatch? matchNavigationPlayback({required NavigationPlaybackTarget target, required Site site, required Vod vod, required List<VodPlayLine> lines}). Reliable identity gates reuse rateCandidate; season/episode parsed metadata, explicit title/line/episode signals; no raw card-index guessing.

services/navigation_playback_session.dart:
- NavigationSourceMatchResult({List<Vod> searchResults=const[], NavigationPlaybackMatch? match, String? reason}).
- typedef NavigationSourceMatcher = Future<NavigationSourceMatchResult> Function(Site site, NavigationPlaybackTarget target, RequestCancellation cancellation).
- NavigationPlaybackSession({required List<Site> sites, required NavigationPlaybackTarget target, required NavigationPlaybackSettings settings, required NavigationSourceMatcher matcher, int maxConcurrency=20}); extends ChangeNotifier.
- Future<void> start(); List<NavigationSourceState> get sources; List<NavigationPlaybackMatch> get matches; int get completedCount; bool get matchingComplete; bool get hasStartedPlayback; bool get exhausted; bool get cancelled.
- NavigationSourceState.site/stage/result/error; NavigationSourceStage queued/matching/matched/noMatch/failed/timedOut/cancelled.
- NavigationPlaybackAttempt? claimNext(); attempt.id/match; void markPlaying(int attemptId); void markFailed(int attemptId,Object error); void cancel(); dispose() cancels; one active attempt, late receipt no-op.
- Suggested candidate ownership: default response-first by completed ready arrival, strict mode blocks only earlier queued/matching sources. matches display by input priority, independent of readiness order. Once playing no new auto claim; matchingComplete does not mean exhausted while one active attempt exists.

## 验收与交接

- 用户最终规则：四种导航站入口（换源 / 按源设置 / 自动换源 / 直接搜索）；默认按源设置、全部合格源、每源 5 秒；匹配请求并行。等待高优先级默认关闭，排序只影响派发和候选展示；开启后才按优先级等待。已播放后不自动换源。
- 测试：22 个目标回归文件 **268 项通过**（.tools/navigation-final-regression.log）；最后的候选展示及播放器接线增量 **27 项通过**（.tools/navigation-final-ui-delta.log）；严格 `dart analyze --fatal-infos lib test` 无问题（.tools/navigation-full-analyze.log），`git diff --check` 无输出。测试计数有重叠，不累加。
- UI：宽窗口深色 1280×900、窄窗口浅色 600×900 的播放设置入口 Before/After，以及新增详情/错误提示 After，见 .local/navigation-playback-visual/。核对了默认开关、来源勾选与键盘焦点、超时草稿与保存错误、关闭按钮对比度。
- 风险处置：并发起播闸门、切配置及屏蔽来源、迟到结果、原生打开取消/起播超时、快搜结果交接及跨作品/跨季度进度迁移均有回归；旧设置文件的先删后改名已修正并测试失败保留旧值；旧换源套件显式使用 legacy，保留其原断言。
- 验证边界：站源请求用可控测试服务，播放器回执用本地 libmpv 测试基础设施；未做第三方站源实播或 Windows 实机验证。未提交或发布。

### 追加：选项文案与真实来源诊断

- 选项精简为“换源 / 按源设置 / 自动换源 / 直接搜索”，说明改为用户动作；存储枚举与行为不变。
- 只读诊断发现当前设置15秒；三源搜索+详情总耗时2.634 / 8.995 / 1.920秒，均未超过15秒，慢样本会超过默认5秒。缓存38个含片名结果的源均显式changeable0，被自动候选资格排除。诊断S1E1复算亦无可靠源季度信息；不是实际点击载荷复现，也未实播。未改用户设置/数据库或放宽可靠性门禁。
- 新增自动匹配资格/各源终态/汇总日志，修正普通取消日志误称已发布结果被丢弃。独立审查发现的取消搜索命中数及未完成来源计数缺陷均实际RED复现、修复并GREEN验证。
- 更新旧搜索测试：显式0表示禁用；新增缺省可搜索的集成断言。最终扩大回归497项通过，严格dart analyze --fatal-infos lib test无问题，git diff --check无输出。证据.tools/navigation-diagnosis-acceptance-{tests,analyze}.log；详细审查/只读实测边界见.superpowers/sdd/navigation-diagnosis/。未提交或发布。

### 详情优先修订验收（2026-12-03）

- 按用户最新决定实施：自动分支不再显示匹配中间页；导航详情先显示原内容，后台按可靠作品身份并入真实线路。默认“自动匹配”线路保留，点默认集卡定位目标季集，手选外部线路只播该线路；无线路只有通用提示，不自动跳搜索。删除强制等待开关及持久化语义。
- 独立设置子任务2/3及详情风险复核2/3均经 Lead 接受；审查发现的旧配置缓存误路由、待匹配动作阻挡手选点播两缺陷均已实际RED复现并修复/复验。普通UI写盘只清除旧wait键，保留磁盘当前导航偏好。
-352项扩大回归通过，最终116项focused回归通过（重叠不相加）；严格全量lib/test分析无问题，diff/新增文件空白检查通过。对应.tools/navigation-detail-v2-{broad-tests,acceptance-tests,acceptance-analyze}.log。
- 设置Before/After与新增详情默认/手选线路After见.local/navigation-detail-v2/{settings-visual,detail-visual}；宽深1280×900和窄浅600×900已核对。新增默认线路没有可靠既有Before，采用After与行为测试。未重新打包、未第三方实播、未提交发布；测试隔离数据，不改真实用户设置或数据库。
