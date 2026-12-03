# 原来源准备与详情长帧分解：证据账本

## 新现场证据（独立两次启动）
用户15:35:13与15:35:33两次启动，startup446/346ms。同作品/站点首次详情分别 first_detail_frame2416/6785ms；runtime_ready517/4233ms，runtime_resolve770/1408ms，callMs986/1001ms。帧maxBuild89.8/86.7ms，maxRaster7.9/11.6ms，maxTotal306.3/5548.3ms，longFrames2/3。两次不是同进程热/冷对比，不外推因果。最新run的实际同一Router安全复核仅2ms，说明不再有当前配置+历史配置两个JVM Router重复检查。

现场dev1 Release data/app.so仍为上一轮 `01460F88DC2CD12C57EF29489E528453260C1E2F9A0E7387507BF6308042FC46`。Python更新落在runtime_resolve区间不能证明该区间仅由Python作废；当前代码保留上一轮scoped失效。

Flutter3.47.5 SDK platform_dispatcher.dart:2235–2258：build=buildFinish-buildStart；raster=rasterFinish-rasterStart；vsyncOverhead=buildStart-vsyncStart；totalSpan=rasterFinish-vsyncStart。独立max不能相减得到同一帧等待，5.548秒不能单靠build86.7ms解释。

## 计划与分工
Lead-Core修正AppState准备使用实际service.router，并增preflight/materialization固定阶段日志；子任务detail-frame-breakdown run1/3，仅detail_load_trace.dart及对应test；新增同一最长total帧分解，无layout变化。独立审查source-preflight-review run1/3完成，无确认缺陷；实际5548.3ms归因仍未证实。

## RED/GREEN
1. `source_context_readiness_test.dart`临时两个CSP binding和缺失host，不打真实站源：真实loadDetail(serviceOverride)路径RED观测activeReads1 originalReads1；GREEN active0 original1。resolvePlayback同样RED错误准备当前router，GREEN只准备实际服务。
2. 扩展direct py/js原来源注册，RED目标router映射均null；GREEN按目标config单站materialize并发布到目标router，当前同key映射不变。
3. source trace记录`site_prepare_start routerScope=active|source preparedBefore=`；`runtime_preflight_start/end`和`runtime_materialize_start/end`分拆原runtime_resolve，preflight_start补preparedBefore。同样经过stage RED（移除新阶段回调后断言缺元素），恢复后通过。
4. trace子任务RED5缺字段失败、GREEN7/7。合成最长frame5500+30+8.3+10=5548.3ms，与其他frame独立build86.7/raster11.6峰值不同；另queue5100ms样本、窗口过滤、batch去重、0时长、无样本。新增worstFrameNumber/VsyncMs/BuildMs/RasterQueueMs/RasterMs/TotalMs均属于同一最长total帧；无样本编号none，timingStatus保持unavailable。
5. 首次定向组30项通过；direct+trace+Python组合26项通过。扩大回归发现一条startup_runtime_responsiveness严格两阶段旧断言，更新6阶段序列，安全/取消断言不删。

日志：.local/perf-followup/source-frame-{red,green}.log、source-{red,direct-red,direct-green,controls}.log、runtime-stages-red.log。

## 最终验收
全目录analyze --no-pub --fatal-infos无问题（exit0）。首轮扩大131pass2fail：一条严格旧阶段序列（已更新），另一dispose-unpack在2.8秒fixture等待窗未完成且清理锁文件；未改阈值，切workspace TEMP/TMP串行startup_runtime/current_readiness两套28项通过。最终来源/runtime/history15文件208项通过；搜索/选择器/Home/导航8文件58项通过；与startup/current2文件28项合计25文件294项，全部exit0，非全仓全部测试。Release构建exit0，178.1秒；仅关闭完整路径为dev1 Release的PID43052输出占用实例，未操作beta。产物、隔离smoke与运行库核验均通过。

## 复验结论（2026-12-01 16:40/16:41）
用户新日志证明两点：
1. source context准备路径确实被触发：`site_prepare_start routerScope=source preparedBefore=false`；首次等待至`runtime_ready=917ms`（其中site prepare从43ms到917ms，约874ms），后面`runtime_preflight_start preparedBefore=true`→end仅4ms、`runtime_materialize`为0ms。第二次对应site prepare约601ms、安全复核2ms，runtime materialize0ms。可见历史来源实际router准备结果被真实详情调用复用。
2. 本次未再观察到5.548秒总跨度；两次独立帧汇总最长帧分别145.9ms与92.1ms，后者同一帧vsync3.6/build81.7/queue0.1/raster6.8。旧现场各build/raster/maxTotal独立峰值没有同帧分解，因此不声称前后严格可比或用户卡顿已全部消除。剩余首个详情帧2.208秒/1.530秒，其中实际预检等待和站源服务调用仍有数百毫秒至约1秒。

## 边界
本轮修复可复现的错误Router准备；没有证据把这等同于现场5.548秒卡死根因。新增诊断用于下一次确定长帧卡在vsync、build、rasterQueue或raster，及runtime_resolve究竟preflight还是materialization。未读取真实用户数据/请求站源；未提交推送。

## 实机复验字段解释
- site_prepare_start.routerScope=source表示原来源独立Router；preparedBefore给出准备前是否已有可用性快照。
- runtime_preflight_start/end是调用前安全复核，preparedBefore=true表示该服务Router已有结果；runtime_materialize_start/end是runtimeFor对象取得/构造。外层runtime_resolve保留。
- stage=frames中worstFrameNumber及worstVsyncMs/worstBuildMs/worstRasterQueueMs/worstRasterMs/worstTotalMs全部属于最长total那一帧，不可再把maxBuild与maxRaster相减外推。
- 若worstVsync很大，应调查UI isolate调度延迟/同步工作；若worstRasterQueue很大，应调查光栅线程/引擎队列；这些只是下一轮分流标准，尚未证明现场原因。

## 最终交付产物
- 路径：apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe。
- Dart业务data/app.so：21906312 bytes，2026-12-01T16:29:05.4565484+08:00；SHA256 `6E3596CE0D85B8024737217B32057ED82EFB356D4584DE3B4AE06699BF3B73C6`，已不同于15:24产物。
- 构建日志source-build.log；既有webview_windows CMP0175开发警告未变，不影响exit0；120秒快照为gen_snapshot执行中，最终成功。
- Payload：app.so、flutter_assets、Flutter/SQLite/WebView2/libmpv/MDK与三种sidecar均存在；libmpv pin哈希核对通过。
- source-smoke.log：独立临时APPDATA/LOCALAPPDATA，exit0，startup367ms；精确dev1进程退出等待与profile清理通过，未访问真实站源；该数字不是209站点实机性能对比。
- 证据日志source-final-runtime.log（208）、source-readiness-recheck.log（28）、source-final-projection.log（58）、source-analyze.log（No issues found）、source-artifact.json。
- 所有改动未提交/未推送；保留此前Python专项失效改动。Beta PID30940保持运行。
