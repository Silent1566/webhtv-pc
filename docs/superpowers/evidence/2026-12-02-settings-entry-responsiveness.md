# 设置入口等待：性能回路与验收记录

## 当前真实日志能确认的内容
12月2日16:15:59启动startup423ms、interactive430ms；16:16:05.420711点击详情，lookup2ms、firstbuild8ms、firstshell89ms。详情entry summary首build80.7ms、最长首frame total91.8ms；详细加载框架内容update最长build71.4ms/total88ms。这些仍是可感知长帧。
站源准备runtime_ready694ms，安全preflight2ms/materialize0ms，站源detail call1868ms，点击至first_detail_frame约2748ms。此日志对应成功打开详情，不重新出现前轮原生首frame崩溃。
设置点击的时间点和设置首frame均未记录。末尾16:16:18Pythonready、16:16:25home sessioncache_save只有各自eventtimestamp，不证明设置点击被Python或cachewrite阻塞。

## 代码事实与廉价可证伪假设
diagnostics_pages.dart:219/321/399/416/521/617按顺序先构造全部六分类；703contents Map装这些Widget，741只将当前分类放进渲染树。非可见类未挂树不等于其constructor arguments/summary未评估。
隐藏sites类的_configSummary调用AppState.savedConfigs:5981→Storage.listConfigs:1432同步SELECT*，_healthSummary:1007读取siteHealth和siteItems；_runtimeDependenciesSummary:835读取Pythonstatus及shellRuntimeInstalled:10762→UnidbgRuntime.isInstalledSync:279同步exists/length最多18个jar。普通settings入口默认preferences，这些读取不属于当前展示业务。
ShellNavigationBinding:167-213从detail入口先maybePop再clearDetail then app _selectDestination。clearDetail同步notify但不查外runtime；旧settingsdirectentry不是detail→settings全root路由成本，测量需声明路径。

## 调度和写入范围
L2-Clear。单UI实现子任务settings-category-lazy-work（run1/3、最多2files）：diagnostics_pages.dart和新settings_category_lazy_work_test.dart；先tests-only actualgetter/IO计数RED。诊断子任务settings-entry-profile（run1/3、最多3authoredfiles）只新nativeProfile harness/summary，配套temp数据和PNG在.local/perf-followup。Lead独占所有Flutter/test/build/profile命令与最终验收、文档，无并行Flutterlane。
生产基线已保存.local/perf-followup/settings-entry-baseline/diagnostics_pages.dart（73,150 bytes），当前Release business hash5DEBBF23C435F19B38AB2A1E0963A4DB78CF33F48949A99580C23E6E0743DB1C。保留现有所有未提交detail/CSP/缓存安全改动，不重置、不提交推送。Session无modelallowlist记录，子任务继承路由。

## 验收门禁
tests通过真实SettingsPage观察非可见runtime/config/health读取为0；选中sites仍显示刷新后状态，当前分类即时save/值更新/scroll/focus旧行为保持。Profile Before生产冻结→After同fixture/真实mode/viewport/theme，截图可靠same scenario；scope excludesactualnetwork/background时明确限制。量化/行为/visualGate未满足不构建用户新包。

## 待验证
目前仍不能定量解释用户最后一次settings等待。先确认隐藏类别开销能被严格移除，再以实际首frame参数判断是否还存在routepop、fullAppState通知或后台任务占UI的剩余瓶颈。

## fixture前置纠正
初次newtest未编译：缺pumpSettingsSettled helper import（正确support/settings_row_navigation.dart），不算真实RED。已回原child run2/3只修newtesthelper；production untouched。Profile初次staticcheckpoint发现startup_arguments import路径/backslashliteral/usageboundarymarker前提，尚未运行native；已允许只diagnosticharness纠正，output driver环境FLUTTER_TEST_OUTPUTS_DIR由Lead既有实测确认不重复查。待两file稳定后串行actualRED/Profilebaseline，不把compile失败当性能结论。

## 冻结基线执行
Profile夹具最终SHA9E97931A01A6C8CC32E79A112D007C6563977AAAA53B49245702607345FDD014，fixedactualShellNavigationBinding/AppShell settingsdock，首入+3warm+3noopframe，CPUexports0、build/layoutflagsOFF。Lead在tmp-nuget子目录隔离APPDATA/LOCALAPPDATA并设置Python禁准备、absoluteFLUTTER_TEST_OUTPUTS_DIR，Before nativeProfile运行中。productionSHA D8C7126...、已交付Release SHA5DEBBF23...在运行前核验不变。
新lazytest缺helper已按native源码修正，finaltestSHA BC863FD649CA6AF5680A55D86DE64798675363FBA3C27C14A5F8F3173C929528。等待Profile完成后串行实际RED，前compile failure不算behaviorRED。

## 真实隐藏读取RED与Profile run1
category-red2编译通过并在initialpreferences实际失败：savedConfigs/siteHealth/shellRuntimeInstalled/tmdbConfig/syncState/appUpdateIdentity各1读取，而当前类别期望非所属读取0；actualSQL+runtimeFS getter委托走真路径。该RED已交原child，production仍冻结。
Profile run1成功编译117.7s并启动native，但拍两PNG后返回Home tap指针未hitdock，SettingsPage未离场导致expectnone actual1，无measurementJSON。原因属于测量输入门禁，不是可接受Before性能数据；已返诊断child run2只修dock实际唤起/hitTestable，保证相同场景重跑，不改prod或把warning静音。

## 完整BeforeGate与放行
Profile run2实际成功exit0（settings-entry-baseline-profile-final.log），7个真实targetframe窗口、每window1pump/ID精确匹配、build/layoutflagsOff，无CPU表。1280x720DPR1dark：firstentry build13.767ms/click25.505ms；三warm build11.577/30.081/7.701ms median11.577ms、click28.905/48.228/26.029ms median28.905；noopbuild11.251/10.581/13.680ms median11.251ms。每个entry和noop都会savedConfigs/siteHealth/shellRuntimeInstalled1读取。这里只量build/普通时序，不因raster0/1us就称GPU无开销，raw限制明确。两个可靠BeforePNG已保存，站点摘要无activeconfig属于fixedfixture非真实站源。
有效RED与Before已齐，Lead放原productionchild同run2/3writelane，当前类别延迟construct；scope2files，selectedsites现有同步契约不搬公共责任、data仍fresh、UI保持。After同harness只stage参数改变。

## 独立Before复核
settings-entry-profile子任务只读核对最终成功日志和全部7targetframe/截图，确认均onepump且flagsOff，summarygetter直接delegate；真实native1264x681与effective test1280x720/DPR1/dark分列，PNG为后者。raster0/1us只作原始记录，不支持GPU/raster提速或屏幕present时延结论。directsettingroute场景排除rootstartup、实际站源/后台配置更新及detail-return，不能用此基线全解释用户设置按钮等待。
Lead已接受Before，原productionchild同run2/3正在实现selectedcategorylazy；harness冻结SHA3686FE13...不动，After仅stage改变。

## run2实现冻结与GREEN首验
production SHA0F6F66737366C10EC20E4F049AB78DE40624022E5AAC97BE56C4E7FFB304C291，6localWidgetbuilders+WidgetFunctionMap，仅调用当前category；tmdb/sync取值搬到connections内部，无persistedwidgetcache。Lead按精确baseline做normalizedexpectedtransform核验所有body args未变、summary/layouthelper尾部字节同。新测试初验已过prefs隐读0、theme刷新隐读0、selectedsites各1且初始SQL/FSsummary正确。test308期望notify后累计2但actualsites各6/hiddenconn+update0，正在原child最后run3仅test检查frame/通知假设，不能冻selectedUI或削弱hiddenzero。
独立settings-lazy-review已确认最小diff并限读helper/AppState通知，尚不作为性能结论；同冻结harnessAfterProfile测量运行，Release仍旧5DEB...不改。

## After Gate和最终测试解释
同冻结harness仅stage=after；7windows各1engineframe、flagsOff、fixture/surface/scenario完全匹配。暖buildmedian11.577→5.231ms（54.8%减少），warmclicktodraw28.905→23.177ms（19.8%减少）；noopbuild11.251→1.779ms（84.2%减少）。first13.767→12.702ms，不声明冷首开已大幅加速。每一个prefentry/noop hiddenconfigs/health/runtime读取1→0。两个PNG逐字节完全相同，738elements/355render仍相同，减少的是不可见类别计算，不删当前控件。
最终newtest actualnotify1/hostbuild1而selectedevaluations5，frame stamps随50ms的settle递增；selectedtrioequalandincrease/actualSQL+FS变更summary、hidden0都过。独立source review确认layout/body args/公共contract无改，source/hash固定；maintenance只验证summary key和选择时读取、connections当前默认值，不能称所有分类变更刷新均由新用例穷举。原31文件设置/导航/启动回归318项pass+3skip。仅test构造器initializing-formal lint修正待最终focused+analyze，生产无逻辑变更。
准备最终原生UI验证沿既有隔离driver复用2diagnostic文件：.local/perf-followup/settings-entry-native/run.py、navigate.ps1，real Home→Live→Home→Detail twice→Settings from Detail→Home，检查偏好和调整搜索线程控件实际可见。该原生验收只有After，不拿UIA轮询时间当engine/presentation或用户真实末次点击时延。

## 最终原生验证与自动化时序边界
Releasebuild114.5秒exit0，新data/app.so522DB7FD1D74B37AF53516145684B5B90BE527A418DC23C8B514882152BCBBD1，22,021,000bytes，当前settings源码hash0F6F667...与ProfileGate一致；browse_pages此前首frame崩溃修复仍按最终070E9E...hash不变。
隔离nativeQA首次验证script字符串replace因$'token展开导致语法失败（不是appbug），Lead修callbackliteral并以PowerShellparser确认后重跑，无生产再修改。第二次UIA invokedsettings通过两次detail→settings/控件→returnhome，UIAInvoke本身2057ms，整个可见控件查询确认3127.9ms；这不是engine/screen时延。第三次仅settingsbutton用已验证ownedwindow普通mousePostMessage，input投递3ms、firstPreferences语义773ms后被查询、searchcontrol又391ms后查询，总1172.1ms，支持UIA带来约2秒额外调用开销，但不能据此准确推断screen actualpresentation。因此最终结论只交付范围内hiddenreads/perf修正，不承诺用户最后长等待已全部消失。
最终native本地mouseclickQA result .local/perf-followup/settings-entry-native/runs/after-522DB7FD1D74-vxbwfbv2/result.json，程序未提前退出、UIexit0、settingspreferences/search控件与returnhome均验，playback请求0，cleanupclosedwindow。所有数据/代理/站源只loopbacksyntheticprofile，未触碰beta进程和用户数据。11runtimepayload齐全、libmpv锁定指纹已过；隔离startupsmoke和finaldiff输出待记录。

## 最终交付验收

本轮交付已通过。设置页只调用当前分类的构建函数，其他分类的配置/站点健康/运行库摘要不会在偏好页首开或无关通知时执行。当前选中分类仍按状态重新构建，没有保存过期Widget。

| 受控 Windows Profile 指标 | 优化前 | 优化后 |
|---|---:|---:|
| 三次预热后设置首帧 build 中位数 | 11.577 ms | 5.231 ms |
| 点击到首次 Settings 绘制中位数 | 28.905 ms | 23.177 ms |
| 无关通知后 build 中位数 | 11.251 ms | 1.779 ms |

两个场景分别有3个warm样本，firstcoldbuild13.767→12.702ms，不能以warm收益宣称首次冷开都大幅提升。7个窗口的隐藏config/health/runtime读取均1→0。偏好和站点分类的两对PNG逐字节一致，实际设置控件数量不变；逻辑1280x720/DPR1dark，原生窗口1264x681单列。

31个文件318项通过、3项跳过。测试微小initializingformal风格修正后focusedcase再次通过，fullanalyzeNoissues。代码review未发现确认缺陷；发现的测试计数前提已用实际notify/hostbuild/frames证据纠正，所有hiddenzero、selectedsites真实DB/FS变化/显示值硬断言保留。maintenance字段当前值变更未由新case穷举，不能越范围声明。

最终data/app.so SHA256：

distributionHash=522DB7FD1D74B37AF53516145684B5B90BE527A418DC23C8B514882152BCBBD1

运行11项文件/目录齐全，libmpv锁定指纹匹配，隔离启动通过且配置目录清理。详情→设置真实native输入显示偏好和搜索控件、返回首页成功；不把UIA语义查询耗时当引擎/屏幕显示时延。此前详情AOT首frame判空修复SHA070E9E...保持不变。没有变更用户配置/安全失效、不提交/推送。

未完成归因的范围：用户真实16:16settings点击未记录，无严格真实配置设置click前后栈/帧因果；该Profile排除detail-return、rootstartup、活跃站源和后台配置更新。真实详情仍存在80.7/71.4msbuild长帧，不能宣布全应用无卡顿，下一步需在真实路径捕获对应帧。

原始对照和native复验见.local/perf-followup/settings-entry-comparison.json与settings-entry-native/runs/after-522DB7FD1D74-vxbwfbv2/result.json。Session未记录子任务模型允许列表，子任务沿用会话默认路由。
