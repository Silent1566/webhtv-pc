# 启动与首次详情响应性：修复及验收记录（2026-11-30）

## 用户决策与范围

- 启动落点是 Home；最后使用的站点只恢复选中身份，不自动请求其 home/category。
- 用户实际进入点播、详情、播放或搜索时才等待相应站点准备；Home 不得隐式遍历站源做运行时预检。
- Home 使用持久化历史/追番数据和元数据服务补字段，不为首页补简介而访问历史站点。
- 不改界面布局，不改实际详情/播放的来源身份、取消、迟到响应隔离。

## 原始证据与归因边界

用户 18:11:39 启动日志记录 interactive=356ms。首进详情 run=1 的 first_detail_frame=2154ms，runtime_resolve 区间约 741ms，callMs=1011ms；帧统计 samples=92、slowFrames=7、longFrames=5、maxBuildMs=182.7、maxRasterMs=10.2、maxTotalMs=228.9。Home 扫描当时继续执行，首轮候选 19，耗时 13335ms，之后又排 120 候选。

上述是现场 Before 日志，不是本轮代码的 After 性能实测。异步 runtime 等待不等同于 UI 同步阻塞；帧统计不能将每个慢帧直接归给某个后台任务。本轮确认并移除的是可以由确定性测试捕获的跨页面工作和重建路径，未宣称真实 JVM 详情的 182.7ms 峰值已经降至某个数字。

## 实现与回归信号

- AppState.siteItems 改为纯投影，顶栏用 hasVisibleSite；全站预检仅由站点选择器/健康页等显式需求触发。启动配置恢复不再调用旧 _loadInitialHome；进入点播才按需加载。
- HomeHeroSession 移除历史和追番元数据的 source 回调，避免 historyVod/followingVod → _waitForPythonSite 引起旧站点准备及共享 AppState 通知。原夹具两条历史产生 2 次 source 调用，新回归要求 0。
- AppShell/HomePage 通过 ModalRoute.isCurrentOf 订阅覆盖/返回变化，覆盖期间不因无关后台状态 setState；返回恢复刷新。
- HomeHeroSession.setPageVisible：覆盖时作废图片检查/编码和元数据代次，隐藏投影不得重启扫描；attach 重置可见性；返回时安排新帧，清理取消的 match/key，允许元数据重试。已完成缓存和候选顺序保留。已有底层异步请求不保证被硬中断，但迟到结果不得提交为当前元数据。
- 审查发现首次站点选择器快照陈旧：route 监听 AppState，dialog 在 didUpdateWidget 更新映射，保留本地排序、筛选、模式与屏蔽变化。
- 审查发现首次搜索漏掉 preparing 站点：搜索候选包含准备中站点，在各 worker 的取消/超时范围内仅准备该站点；确认不可用后才计入 skippedUnsupported 并调整 totalSites。仅打开搜索页面不启动全配置扫描。

## RED / GREEN 与审查账本

- 冷启动请求/纯投影测试：旧代码请求了 home 并产生 2 次通知；修改后通过。
- 隐藏 Shell/Home dirty 断言、Home 历史源调用、隐藏扫描、重新挂载和取消元数据恢复均经历 RED→GREEN。额外发现隐藏投影重启、挂载不恢复、取消 future 污染返回三项，均在交付前修复。
- picker-live-fix：实现执行 1/3 次；修改前两个 widget 测试 disabled 实际 false/预期 true，修改后 2 项 readiness + 7 项管理测试通过。
- startup-detail-review：只读审查 2/3 次。第一轮发现搜索和选择器两个 P2，已分别修复；第二轮复审确认闭环，无新确认 P1/P2。Lead 独立读取 diff 并执行下述验收。
- Session 未记录子代理模型 allowlist；显式 provider/model 由列举结果选用，不将其称作已授权。
- 一次过大的并发回归批次发生超时并取消，残留 dev1 tester 按完整 package_config 路径与已终止父 PID 确认后清理；该批不作为通过证据。beta/dev2 实例未处理。最终采用 concurrency=1 分组运行。

## 最终验收命令与结果

统一在 apps/desktop-flutter 使用 Puro webhtv 环境：Flutter 3.47.5 / Dart 3.13.4；现场 PUB_CACHE 环境变量未显式设置。

1. 搜索/选择器组 9 个文件：search_lazy_readiness、search_inflight_cancellation、phase2_search、search_paging_state、search_thread、source_swap_quick_search、site_picker_readiness、site_picker_manage、site_picker_origin。
   flutter test --no-pub --concurrency=1 ... --reporter expanded：111 项通过，exit=0。
2. Home/启动组 11 个文件：home_hero_session_performance、home_hero_session、home_hero_session_navigation、home_hero_session_image_cache、home_resume_metadata、home_following_metadata、home_metadata_detail_return、home_page、home_tmdb_session、home_diagnostics、phase2_startup_home。
   同命令：81 项通过，exit=0。
3. 当前站点/详情/恢复组 13 个文件：startup_runtime_responsiveness、site_items_cache、current_site_readiness、playback_site_override、phase2_last_site、detail_load_trace、phase3_detail_race、recommendation_back_navigation、detail_shell_navigation、android_managed_environment_startup、android_pc_config_execution_startup、config_startup_refresh、site_health_layout。
   同命令：97 项通过，exit=0。

合计 33 个测试文件、289 项通过；不是整个仓库全部测试的声明。最终日志在忽略目录 .local/detail-perf/{search-picker-final,home-final,detail-startup-final}.log。

全目录 flutter analyze --no-pub --fatal-infos：No issues found，exit=0；git diff --check：exit=0。

## Windows Release

通过 scripts/flutter_build_windows.ps1 -Mode release -FlutterBat <Puro webhtv Flutter launcher> -FlutterArgs --no-pub 构建；进程 TEMP/TMP 指向 dev1/.local/tmp-nuget。最终 build exit=0（约 162.5s）。120s stall 快照是构建监测，不是失败。webview_windows 的 CMake CMP0175 开发警告仍存在，构建成功。

- 产物：apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe
- 本次 Dart runtime：同目录 data/app.so，21709704 bytes，2026-11-30 22:34:15 +08:00
- SHA-256：1314D6DEDD0A898AA0488140406580C0FB38239A9ACC9A91990219D64D217C6D
- 上一轮 app.so SHA-256 为 5901FD41BA6275D4E7E6023339E745081EEA9F830B9738E9F9CCC02E17D03BA6，已确认不同。
- Python/JS/JVM sidecar、sqlite3.dll、WebView2Loader.dll、flutter_assets 均存在。
- scripts/smoke_windows.ps1 在工作区独立 APPDATA/LOCALAPPDATA profile 下通过，exit=0，startup=342ms；profile 和该 dev1 进程已清理。此数字不是用户 205 站点配置的 After 对比。

## 交接边界

用户应退出旧版，再启动上面的 dev1 Release 产物，在同一真实作品上复验首次点击详情。关注 run=1 的 first_detail_frame、maxBuildMs/maxRasterMs/longFrames，并确认详情覆盖期间 Home 不继续新候选扫描。本轮助手未访问真实站源重放，也未关闭 beta 进程；真实卡顿是否完全消失尚待实际日志验证。未提交、未推送。


## 22:57 后续修正：启动配置更新仍间接请求旧站点

用户 22:39/22:40 的两次启动日志没有 detail-perf，因此不能比较详情峰值。第二次存在站点 home/category 请求，源码确认另有可触发该行为的路径：_refreshConfigInBackground 在生效配置内容变更且 _userStillOnStartupHome 时调用 _reloadActiveConfigContent，后者无条件 loadHome；未记录用户操作时间，不能断定那次请求一定由此分支产生。

新增真实回环服务回归：落库生效旧配置、重新 bootstrap、后台拉到新配置时不请求站点 home/category；用户随后明确 loadHome 才分别请求一次。修复前 homeResult 实际为 SiteResult、预期 null（RED）；修复后请求计数为零（GREEN）。_reloadActiveConfigContent 新增私有 reloadSiteHome 参数、默认 true；后台刷新只在 homeResult 已存在或 contentPhase=loading 时保留重载。显式激活/刷新既有行为不变，已加载站点更新后 homeResult 仍就绪。仅调整 app_state.dart、config_startup_refresh_test.dart 和本记录。

验证：配置刷新、启动首页和最近站点三个套件共 26 项通过；强化已加载站点断言后配置刷新 12 项再通过；全项目 analyze --fatal-infos 无问题；diff --check=0。此后未重跑此前全部 289 项，不将先前通过冒充本次全量回归。

新 Release 已替换上面的 22:34 产物：data/app.so 时间 2026-11-30 22:57:03 +08:00，21709704 bytes；SHA256 F30E802679E00CC69485ACA07768A0701E790935D296AA5E688D84FA7923A5FD。构建 exit=0，payload check通过，隔离 profile smoke exit=0、startup=312ms；进程及临时 profile已清理。日志 .local/detail-perf/refresh-{red,green,final,analyze-final,build-final,smoke-final}.log。保留原有第三方 CMake CMP0175 开发警告，未影响构建/烟测。

版本核验发现当前常驻 beta 进程仍是 17:32 启动的旧版（app.so为15:33），但两次用户日志中的新进程已退出，无法由常驻进程推断那些日志来自哪个产物。没有关闭或替换 beta。最新可执行文件路径仍为 dev1/apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe；运行时应退出旧版本避免共用用户数据目录。


## 23:29 首次详情复测与 runtime preflight 失效调查（进行中）

新增现场样本是三次独立启动，不得把跨进程时间拼成单次操作。详情样本 run=1：runtime_ready=882ms、runtime_resolve_start=934ms、runtime_resolve_end=2454ms（区间1520ms）、source_return=3732ms（callMs1277）、first_detail_frame=3849ms，maxBuild101.7ms/maxRaster8.8ms/longFrames3。与18:11样本相比 build峰值少81.0ms、长帧少2，但详情首帧反而慢1695ms；单次样本和缓存状态不同，不能宣称因果A/B或总体改善。

只读审计 runtime-preflight-audit run1 确认：setProvisioningSiteKeys 改集合会递增全路由 preparationEpoch，即使当前 JVM key 不在变化集合内，也作废 preparedAvailability。Python 发布亦影响统一 runtimeRevision，真实配置/文件变更仍需失效。无关直连注册已是单站失效，不是本轮应改对象。每次 availability 新 worker会重建检查缓存并处理payload；Java命令snapshot已有probe缓存，因此不能声称每次重跑java-version。真实日志未给出失效事件，故不能把1520ms全部归于provisioning。

本轮冻结边界：先仅优化provisioning状态对缓存的失效范围，保留SiteService二次安全复核和全局真实文件/配置/运行时失效。执行brief provisioning-cache-fix run1（上限3），仅写spider_router.dart与startup_runtime_responsiveness_test.dart。验收信号：准备demo JVM后，无关other开始/结束安装时ALL isolate entryFor计数应为0，并保留同一runtime对象；同站状态变化必须重新准备；配置/JAR/显式运行时失效测试必须继续通过。Lead未同时运行Flutter，最终结果待回报后独立核验。


## 2026-12-01 02:00 本轮最终验收：provisioning与分组补检

### 已落实的改动

- provisioning-cache-fix run1/3已交回；Lead读取diff并独立运行。setProvisioningSiteKeys按对称差站点key作废prepared/runtime/sidecar/command，并推进单站revision；不再因无关key变化递增全路由epoch。同站变化、真实文件、配置、传输及运行时失效仍生效。
- RED：无关other结束provisioning时ALL isolate entryFor检查为2，要求0；GREEN：无关other开始/结束均0，已有当前JVM runtime对象保持；无关变化发生在准备过程中，保留原有1次检查，不重跑、不丢结果。
- Lead扩大验收发现此前pure siteItems留下的导入摘要缺口：CSP settle/直连后到达仅失效不调度扫描，两个widget卡在可用数。补_importedSiteAvailabilityConfig显式导入owner、direct发布/完成及CSP收尾触发异步刷新；既有flight期间的真实变化通过bool合并补检。自定义notice不作为readiness owner或抑制条件，防止提示文本遮住状态刷新。getter不恢复副作用，冷Home无该import owner。
- 只读复审run2/3指出自动安装逐站settle可以串行触发全配置扫描；Lead新增观测直连entry读取计数测试，RED初始1变2，GREEN轮内不增加、收尾一次。run3/3指出按需_currentCspGroup也需覆盖；通过实际selectSite/loadHome入口和分组materialize夹具复现逐站计数2/3/4，修复后组内不增加、组末一次。每项真实文件失效保留，_prepareCurrentCsp删去已由group completion执行的重复文件通知；取消安全复核不变。两个P2均在交付前Lead-Core修复而非留在风险清单。

### 最终验证（此源码状态）

使用puro -e webhtv flutter test --no-pub --concurrency=1 ... --reporter expanded串行运行：
- 站源/runtime/详情/配置/恢复组15文件137项通过（包含CSP source14、CSP progress25）；日志.local/detail-perf/provisioning-final-runtime.log。
- Home组11文件81项通过；日志provisioning-final-home.log。
- 搜索/选择器组9文件111项通过；日志provisioning-final-search-picker.log。
- 合计35文件329项通过；不是全仓全部测试。最终flutter analyze --no-pub --fatal-infos无问题，日志provisioning-final-analyze.log；diff --check=0。静态分析中发现的新fixture map null-aware提示已修。
- 复审次数：runtime-preflight-audit最终run3/3已结束，未编辑/跑测试。末项按需分组问题由Lead自行修复、READ差异并以RED→GREEN及全组回归接受，不伪称子代理报告自动通过。此前失败/超时批次不计入最终通过数。

### 新产物（覆盖22:57版本）

- Release build exit=0，耗时约127.1s；Puro Flutter3.47.5/Dart3.13.4，PUB_CACHE无显式环境覆盖，构建TEMP/TMP为dev1/.local/tmp-nuget。
- data/app.so：2026-12-01 02:00:33 +08:00，21709704 bytes，SHA256 9281104C1FCAB635B0494FE64125192D16620DA6D53479E55FF5E92E5A543BC6。
- 旧SHA256 F30E802679E00CC69485ACA07768A0701E790935D296AA5E688D84FA7923A5FD已确认不同；启动器exe未因纯Dart变更重新链接不是版本判据。
- sidecar(Python/JS/JVM)、sqlite3.dll、WebView2Loader.dll、flutter_assets完整。
- 隔离APPDATA/LOCALAPPDATA profile smoke exit=0、startup=278ms；仅证明隔离包启动，不代表真实205站点配置After性能。临时profile和该dev1进程已清理；其他工作区进程未停止。
- 产物仍是dev1/apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe，日志provisioning-final-{build,smoke}.log。保留第三方webview_windows CMP0175开发警告，构建/烟测通过，未修改依赖以掩盖警告。

### 结论边界

本轮证实并消除的是“无关provisioning状态导致重复JAR准备”以及“导入/按需分组逐站触发全配置补检”的机制。未重放真实热播影视请求，不能将1520ms完整归因于此，也不能宣布101.7ms build长帧已消失。首次准备、JVM启动和站源网络调用本身仍可能等待，真实配置/文件/运行时变化必须继续使旧结果失效。用户需退出旧版、启动新app.so对应的dev1包，以同一作品的detail-perf核验runtime_ready、runtime_resolve、first_detail_frame及maxBuild/longFrames。未提交、未推送。


## 2026-12-01 合并 beta 与 PR 集成验收

- 优化提交 c5104e5；origin/beta 9bc84df 合入 dev1（4d7aca2），保留 MDK/HLS、窗口和详情布局改动，无冲突。合并后全量静态分析通过，42 个相关测试文件 425 项通过（其中包含 beta MDK/窗口/详情回归），并非全仓测试声明。
- 只读合并审查找到下一帧点播回调持有同 key 旧 Site 的竞态；5289c5c 重新读取当前实例，实际同 key 地址替换夹具修复前停在 loading，修复后21项启动/配置/选择器测试通过。
- 已推送并创建中文 PR #155（dev1 → beta）：https://github.com/Silent1566/webhtv-pc/pull/155 。未执行PR合并、未强推、未修改beta工作区。
- CI 全量测试发现 phase10_last_config 旧断言仍要求Home自动加载站点；a30d19a 按用户明确的新契约更新，保留桥接错误/恢复逻辑检查，并验证显式进入点播能加载回落站点。完整该文件与启动用例17项通过。
- 原 Windows native-assets 失败控制台只有build_hooks包装错误。ad49f19增加失败时有界hook日志输出与隐藏目录artifact，未吞错。新run46558302506/job142338998877归档后确定sqlite3原生DLL下载SHA不匹配：实际7adff4339a0cd561d36cc678e2a9ce7a46dade55465181af38627fca7e266a34，包内要求2bf39f2aadafdc59a90b260f582a8fccebc5b89eb94175fdbaa9148c1e1f084d。没有保存下载体，不能断定具体HTTP响应内容或供应端成因。
- CI修正采用显式有界校验下载/预种hook缓存，不换包/不改SQLite链接语义/不放松SHA：从已解析sqlite3包读取版本、releaseTag及原哈希，确认hook缓存契约，最多3次下载、每次≤120秒，临时文件校验后原子发布；真实hook再次重验。Windows CI和Release都在pub get之后、build之前准备。
- sqlite-native-fix执行run1/3；新脚本18项loopback/离线/损坏/超时/失败测试Lead独立通过；真实资产1709056 bytes、SHA与原包精确一致。Lead在当前app执行Offline预种，再把HTTP/HTTPS/ALL_PROXY指向127.0.0.1:1直接运行真实sqlite3 hook，status success并引用预种的bundled资产，证明无网络缓存复用且未编辑依赖包。审查ci-native-diagnosis最终run3/3只读未发现完整性回归。
- HEAD a30d19a本地含MDK的Windows Release构建成功；mdk/fvp/ffmpeg/libass等payload检查和隔离profile烟测通过，临时profile及dev1进程已清理。该构建仍不证明真实站源长帧已消失。
- 实时CI结果以PR最新head检查为准，旧失败/取消run不视为成功；最新SQLite修正提交之后继续监听，不提前宣称全部全绿。详细日志在忽略目录.local/integration-beta。
