# 详情build重复工作与入口采样边界

## 用户19:06/19:07现场（均最新18:49包）
第一个进程entry1 lookup1ms、firstBuild17ms、shell131ms，entry统计samples0/frame_timeout；实际run1 first_detail_frame2265ms、maxBuild117.5ms；entry2 warm lookup0、firstBuild13、shell206ms，runtime_ready只2ms等待、站源122ms、首内容帧439ms，maxBuild162ms（同帧total181.1）。第二个进程entry1 lookup3ms、firstBuild9、shell141，首build对应engine frame48 build130.3ms；来源准备1656ms，run1随后superseded，无完成详情帧，不能当完整成功样本。entry2 warm lookup0、shell179ms、准备2ms/站源109ms、首内容369ms，maxBuild137.6ms。

能确认来源lookup/cache复核已不占数百毫秒；warm内容快但仍有UI build长帧。entry0sample不代表流畅，loopStatus=lower_bound也不是完整事件循环采样。没有证据说Windows未响应已消失。

## L1局部修正与RED/GREEN
1. 新detail_build_work_test使用真实DetailPage、临时AppState、Mock HTTP，只在SchedulerPhase.persistentCallbacks内计数playLinesOf；旧生产首次build实际2次，期望1，RED detail-build-red.log。_buildDetail已经计算lines，随后_noLineTmdbMode再次解析同一vod；改为复用lines.isEmpty，保留_navSourceMode与TMDB hasMatch判定。_currentVod与_buildDetail vod选择条件相同；旧getter确认没有其他引用后移除。GREEN。
2. Flutter SDK scheduler/binding.dart:277–282明确release约1秒批量FrameTiming，不是硬1秒上界。旧frameDrainDeadline1秒会与回调竞争；延迟1100ms合成batch RED在帧回调前已finish。改为2秒有界余量，不增加loop probe或log；缺样本/timeout仍诚实unavailable。delayed batch与bounded2秒清理均GREEN。不能宣称保证所有设备都收到帧批次。
3. 初次测试编译问题/生产predicate拼写问题已在本轮执行中修正，不计通过；GREEN19项（parser1+trace10+route8）。测试正常首build前的source配置/历史/导航行为未改，无layout/copy修改。

## 最终验收
最终12文件120项串行回归通过，完整analyze无问题；早期unused getter与冗余!提示已清理，非降级规则。Windows Release构建exit0，185秒，隔离smoke与运行库核对通过。git diff--check通过。精确基线 .local/perf-followup/build-work-baseline/。本轮L1直接执行，不派子任务。日志路径detail-build-{red,batch-green}.log、detail-entry-batch-red.log。

## 边界
重复解析减少是确定的工作量减少，不是证明137–162ms都来自解析；无帧级函数profile，剩余真实UI自耗时仍待定位。19:07 superseded说明结果被作废，没操作时间不归因自动导航。未提交/推送，不操作beta。

## 交付产物
- apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe。data/app.so 21922696 bytes，2026-12-01T19:38:25.8515641+08:00；SHA256 `67623692EB6C6A1BFE4466C6A5C1CC4899D551C96008AD0C7E7CD880A94EF7AB`，已不同于18:49产物。
- 构建使用workspace TEMP/TMP，日志build-work-release.log，185秒exit0；120秒无输出诊断为gen_snapshot运行中，最终成功。既有webview_windows CMP0175开发警告未变。
- Payload核对Flutter assets/SQLite/WebView2/libmpv/MDK和Python/JS/JVM sidecar齐全；libmpv pin完整性核对通过。
- build-work-smoke.log：独立临时APPDATA/LOCALAPPDATA，exit0、startup419ms；退出等待与profile清理通过。不是209站点实机性能比较。beta PID30940保留，未操作；未提交/推送。
- 最终门禁：build-work-final-tests.log 12文件120项通过；build-work-final-analyze.log No issues found；git diff --check通过。
- 本轮没有布局/文案变化，故不要求视觉Before/After；减少重复解析的性能收益未用用户真配置函数profile量化，不宣称Windows未响应已解决。
