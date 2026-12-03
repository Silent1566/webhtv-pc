# 详情点击入口响应性：最终验收证据

## 需求、决策与归因边界
用户确认两次都是最新包复测，第二次点详情曾短暂无响应。既有DetailLoadTrace从详情页首shell后才开始采样，不能用92.1ms窗口最大帧排除点击前的停顿。本轮优先覆盖历史/Home“查看详情”的点击到首shell，并减少来源解析重复工作；不改布局/copy/来源选择、当前selectSite等待或取消规则，不提交推送。

采用Hybrid：Lead-Core修改storage/AppState/新source_context_cache_test；detail-entry-trace子任务仅入口UI、新trace及两测试共6文件。源文件精确前轮基线在.local/perf-followup/entry-baseline/；保留之前未提交的Python和来源Router优化。Session未记录子代理allowlist，各子任务继承路由。

## 来源缓存：真实RED→GREEN
- 真实AppState.playbackContextFor夹具为209站点+约1MB额外payload。SQL view允许固定版本列查询，但SELECT json抛异常，不改变已缓存配置语义。旧代码仍读完整payload导致缓存命中返回null（entry-cache-red.log）；新代码3次返回同一context（entry-cache-green.log、entry-cache-final.log）。
- 固定版本投影不含json/repository_entries；签名包含id/name/origin/updated_at/content_hash/站点数/type/source/device/transport，并含local/injected合并签名和Android execution epoch。冷构建只读取同一个record一次，不再调用configForSourceKey二次取完整记录。冷解析仍同步，不声称已全面后台化。
- 验证同毫秒内容更新、改名、迁移来源、传输变更、删除、legacy local origin回退、bridge不串；只更新markConfigChecked不误失效。新3测试通过；本地源合并与Android overlay原有控制另行复跑，含日志共4文件42项通过。
- entry-cache-review run1/3独立审查，无确认缺陷。

## 点击诊断与单次解析
- 真实openHistoryDetail路径RED为一次详情动作调用2次playbackContextFor，期望1；见entry-click-red.log。修正为同次动作复用一次上下文，保留原来源、history/resume seed与当前路由守卫。
- 新scope为detail-entry-perf；entry串起click/lookup/route/first_build/first_shell/detail_run/summary。lookupMs是同步来源查找；clickToFirstBuildMs、routeToFirstBuildMs、routeToFirstShellMs覆盖点击至首shell；firstBuildFrameMs是首build对应整帧的引擎build耗时，并非某个widget自耗时。run关联既有detail-perf。
- 100ms单次loop probe仅运行至首shell或5秒截止，然后最多1秒等batched FrameTiming；每entry最多9行，不逐帧写日志。maxLoopDelayMs与loopStatus如实报告observed/partial/lower_bound/unavailable；无帧不报告smooth，所有timer/listener收口幂等。worst分项来自同一帧。
- 新9项服务+8项实际路由共17项通过（entry-final-tests.log、entry-final17.log）。包括点击前blocking lookup、取消/回退、每次entry→run独立、账号/普通目录预置旧run仍run=none、不新增detail load、callback/timer清理。

## 审查与失败处置账本
- detail-entry-trace总run3/3、6文件、子代理Flutter执行0，由Lead代跑。run1的3项route失败为HTTP180s timeout timer收尾；run2等待真实zone Completer时挂起，Lead取消未进展批次，不计通过。
- run3将response Completer从tester.runAsync真实区域移到widget fake-async区域，完成response+pump后验证真实detail Future完成计数，不再await悬空Future、不pump3分钟、不改产品timeout。单例GREEN后完整17项GREEN。独立entry-trace-review run2/3确认P2收尾/P3实际特殊页和reentry覆盖闭环。
- 6处brace、1unused import及2raw SQLite deprecated close已修，全量analyze重跑无问题。
- 首轮runtime/Home17文件203通过2时限失败：真实Node启动超过5秒、late result未在1.5秒夹具窗口完成。未改阈值，完整current_site_readiness单独21项通过，实际Node1466ms/late189ms；其余16文件最终184项通过。首轮不作全绿证据。
- detail-entry-final-review run1/3对精确完整delta最终只读审查，无新增确认缺陷。Lead独立读diff并执行下列验收。

## 日志刷盘测量：保留实现
真实LogService、隔离临时目录，每模式8批*170行：append中位1.708ms/最大11.556ms，eventLoop最大18.221ms；rotate中位5.586ms/最大6.111ms，eventLoop最大6.219ms。log-flush-probe.log。本受控夹具未复现数秒停顿，不能排除真实磁盘繁忙；本轮不猜改logger，保留顺序/轮转/退出语义。

## 最终验收
Puro webhtv Flutter3.47.5/Dart3.13.4，工作区TEMP/TMP，所有Flutter test --no-pub --concurrency=1串行。
- 历史/cache/Android执行/日志15文件149项：entry-acceptance-history.log。
- runtime/Home/search/picker16文件184项：entry-acceptance-runtime-home-final.log。
- current_site_readiness1文件21项：entry-readiness-recheck.log。
三组文件不重叠，32文件354项通过；新入口17项已包含，不另加计。不是全仓全部测试声明。
完整flutter analyze --no-pub --fatal-infos：No issues found（entry-analyze-final.log）；git diff --check通过。

## Windows Release交付
- scripts/flutter_build_windows.ps1 -Mode release -FlutterBat <Puro webhtv launcher> -FlutterArgs --no-pub；TEMP/TMP为dev1/.local/tmp-nuget。exit0，175.6秒，日志entry-final-build.log。120秒快照为gen_snapshot在执行，最终成功。既有webview_windows CMP0175开发警告未变。
- apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe；data/app.so 21922696 bytes，2026-12-01T18:49:36.3051563+08:00。
- SHA256：7BAD6CB84B8B265A134D338708BBC13E4D758046A8D651FADAFB7B1D75294DAA，已不同于16:29产物6E3596CE...。
- Flutter assets/SQLite/WebView2/libmpv/MDK/Python-JS-JVM sidecar核对齐全，libmpv pin完整性通过（entry-libmpv.log）。
- smoke_windows.ps1使用独立临时APPDATA/LOCALAPPDATA，exit0、startup362ms（entry-smoke.log）；该数字仅是隔离启动，不是209站点实机详情性能。退出等待和profile清理通过。
- beta PID30940保留，未关闭/替换；本轮构建前无dev1实例占用。不提交、不推送，改动留dev1。

## 下一次实机复验
保留同次点击的完整detail-entry-perf与detail-perf。用entry→run关联lookupMs、clickToFirstBuildMs、maxLoopDelayMs、firstBuildFrameMs和原runtime分段；系统Windows未响应与Dart帧是不同观测对象。本轮实机未复现/测得用户短暂未响应，不宣称全部解决。
