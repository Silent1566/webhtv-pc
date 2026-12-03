# 19:43点详情冻结：CSP主线程阻塞修复与最终验收

## 现场证据与因果边界
用户19:43:00.467点击详情，lookup2ms，页壳147ms；19:43:00.981配置刷新最后日志后，到19:43:13.398恢复。entry原定首shell后2秒的frame timeout在elapsed12929ms才执行，runtime_ready12783ms、准备区间12706ms。最终同一frame60：vsync12495.5ms/build53.2ms/queue0/raster3.7ms/total12552.5ms；首内容14614ms。
这证明发生了约12.5秒UI调度空档，而不是普通118ms build。Python-ready在恢复后不能单独作因果证据，回调也可能被一并延迟。没有该次CPU/native/UI线程栈，所以不能宣称CSP已解释所有实机停顿。
事发产物data/app.so为19:38的67623692EB6C6A1B...；前轮首屏线路2→1优化未解决此事件，因此本轮停止周边build猜改，集中修复可由实际CSP路径复现的caller饥饿。

## Triage、计划、任务账本
L2-Clear/Hybrid。Lead-Core冻结CspJvmBinding异步lookup/bulk discovery和AppState启动扫描、提交guard接口；csp-fs-worker仅CSPprobe/intake/新响应性测试3文件，最终run3/3，子代理Flutter执行0。Lead代跑并独立验收。前轮所有未提交改动保留；精确本轮baseline在.local/perf-followup/csp-freeze-baseline/。
只读freeze-runtime-audit/freeze-startup-audit各run1、无编辑测试；core review run1、cache review run1续核、target commit review run2最终闭环，均只读。Session未记录子代理allowlist，子任务继承路由。没有申请审批、goal、提交或推送。

## 实际可达的阻塞链
配置刷新装配后unawaited CSP自动安装，Timer.zero只让出一次调用栈，随后的缺失站点扫描binding.entryFor依旧在调用isolate。legacy目录递归listSync不受文件数量上限保护。CspJarProbe.materialize/unpackSelected站内入口/记录/缓存描述、staged读取/hash、ZIP-DEX检查/安装前检查、转译共享缓存前处理也曾在调用isolate执行；站间yield不保护站内。
正常PythonEnvironment操作与Router.prepareAvailability的核心工作已在worker，发布Python只设置缓存；冷classifySite仍可有同步Java探测，但未证实详情完成预检后回落。stderr同步写盘在宿主启动以后，本事件大段空档发生在该JVM启动前。LogService稍后sync flush仍是独立native wait候选；此前本机小夹具未复现秒级停顿。本轮不把未归因候选称为确认根因。

## 可重复反馈：真实生产seam RED→GREEN
所有夹具仅临时目录、Mock HTTP、受控慢I/O，不用真实用户数据/站源。
- 实际CspJarProbe.materialize入口entryFor1500ms：RED callerTimer1552ms/ticks4，调用isolate相同；GREEN最后core中timer24ms/maxgap38ms，工作仍1500ms且位于worker。
- 启动bulk discovery1500ms：GREEN callerTimer0–2ms，总工作1503–1526ms；来源隔离/手动覆盖控制验证同旧binding解析规则。
- 实际选中缓存blob严格SHA读取：RED timer1535ms/ticks0，初次worker遗漏预描述阶段仍1543ms；最终GREEN15ms/maxgap25ms。保留同size/mtime损坏时强制重取，不以路径缓存代替哈希。
- JarIntake.install ZIP静态检查：RED timer1506ms/ticks0，最终GREEN0ms/maxgap20ms；拒绝不可安装内容语义保留。
- 实际materialize安装后DEX共享cache hash：有效RED期间maxgap1533ms（初始turn20ms），最终GREEN0ms/maxgap31ms。注入翻译callback仍owner，默认翻译重工作worker，revision由owner发布。
日志：freeze-sync-entry-red.log、freeze-csp-io-red3.log、freeze-dex-prelude-red3.log、freeze-csp-run3-core.log、freeze-heartbeat-accepted.log。
对照：真实Python.refresh+JVMworker各1500ms并行，elapsed1532ms/maxgap22ms；worker Process.runSync真实1500ms,maxgap37ms；main1200ms同步阳性timer1202ms。末次在不同负载下nativeworker最大gap518ms也低于750ms门禁，但不声称每轮为0。对照说明长后台等待与caller冻结是不同对象。

## 最终架构与保留语义
- CspJvmBinding.lookupInBackground/existingSiteKeysInBackground用值绑定（root/source map）在worker扫描，旧sync API保留给worker消费者。AppState先cheap候选过滤，再await已安装keys，await后current/run/config/dispose检查保留。
- 文件/记录发现与读取、准确hash、selected-group描述、payload/ZIP/DEX检查、安装initial inspection/digest、默认转译重工作放worker。网络客户端/进度回调/共享flight/active holds仍owner，不把unsendable client或owner closure传入worker。
- 短cache-root事务只保护读/验证/hold/发布/释放，网络/无关下载不持该锁。Windows根键规范化/大小写一致，index发布不丢更新，deferred delete保最后live hold，legacy缓存零网络迁移后最终释放才删除。
- 安装/探测写共享private per-target提交排序；独立.install/.assembly staging在锁外。自动stillCurrent defaultnull保显式覆盖合同；withAutomaticCommit guard失败返回null映射skippedInstalled。guard和commit callbacks只在owner，不重入同target队列。完整shell live入口/payload/转译/intake装配在一致提交内；writeProbe optional afterCommit收现有manifest补全，未传不改变旧调用。
- 首次worker preparation只读返回alignment/upgrade intents；实际修复在owner target队列guard后，worker重新读取current intake/manifest再写，changed标记owner release前发布。所有initial/postacquire路径同样保护。
- 成功写probe记录后，afterCommit无论成功/抛错都在finally通知owner revision；错误仍传播、队列释放，后续同target提交可运行。

## 审查发现与处置（没有已知未路由确认缺陷）
1. 首批core89pass/1skip/1fail：legacy暂存迁移后旧文件未删；退回原child run2修hold/deferred delete，旧测试零请求迁移GREEN。
2. 初始自动install到commit窗口、以及后续shell assembly窗口可覆盖manual：真实copy barrier完成manual再放行auto，旧代码index被覆盖RED。run2改unique staging/共享target guard；两类race保护bytes/manifest/intake/probe完整性，GREEN。
3. Target独立review P1：prepare worker内alignLaunchClassName可在manual完成后回写旧manifest，revision重试事后不能撤销。确定性worker-local snapshot用SendPort/释放marker，无owner closure跨isolate；早期fixture过早拦截/缺写代理误GREEN已解释并不计修复。恢复真实writeAsStringSync后旧manual class被com.github覆盖RED（freeze-manifest-snapshot-red2.log），run3只读intent/guarded mutation修正GREEN。
4. Target review P2：hookthrow成功record写后漏revision。实际RED revision未推进（freeze-run3-review-red.log）；run3 finally通知修正，record/错误/后续targetwrite断言GREEN。
5. Async core旧tests硬等Timer.zero后要求worker已结束：改await受控started barrier，保调用前sitesReads0。shell discovery旧observer观察pure注入callback（现在owner），改真实binding.entryFor标记worker，另断言purecallback owner，不减少真实FS隔离覆盖。
6. Shell fixture在35*80ms猜测窗口未完成后清理导致锁文件/回调未完成；affected分支改等既有unpackSettled完成（30秒测试安全界），保disposed/switch不重载断言、产品deadline不变。一次global idle teardown引入fakeasync挂起已撤回并取消，不算通过。
7. 最终5处静态brace/null断言由Lead在child3runs终止后局部清理，不改逻辑或放宽lint。缓存review无确认问题；target复审P1/P2closed、无范围内残余defect。证据限制仍是实际12.5秒事件未采UI线程栈。

## 最终验收
Puro webhtv Flutter3.47.5/Dart3.13.4，工作区TEMP/TMP，Flutter tests --no-pub --concurrency=1串行。
- Core5文件94项通过、1既有条件skip（freeze-csp-run3-core.log）。
- 安全13文件149项通过（freeze-csp-safety-final.log）。
- 应用18文件132项通过（freeze-app-regression.log）。
三组文件不重叠，共36文件375项通过+1条件skip；不是全仓所有测试。最终纯清理后3文件heartbeat/review13项再验通过，不另计。完整flutter analyze --no-pub --fatal-infos：No issues found（freeze-analyze-accepted.log）；git diff--check通过。

## Windows Release
- scripts/flutter_build_windows.ps1 -Mode release -FlutterBat <Puro webhtv flutter.bat> -FlutterArgs --no-pub；TEMP/TMP为dev1/.local/tmp-nuget。exit0、262.8秒；120秒快照为gen_snapshot仍执行，最终成功；既有webview_windows CMP0175开发警告不影响构建。
- 路径 apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe。
- Dart业务data/app.so 21971848 bytes，2026-12-01T22:38:39.3651797+08:00；SHA256 6C59EAB0D7A891D93106DF080D8301A4148E100AEB0835A793A4949707EAC400（不同于19:38旧版67623692...）。
- Flutter assets/SQLite/WebView2/libmpv/MDK/三种sidecar payload齐全；libmpv pin哈希核对通过。freeze-final-artifact.json/freeze-final-libmpv.log。
- smoke_windows.ps1独立临时APPDATA/LOCALAPPDATA，exit0，startup434ms（仅隔离启动，不代表209站点真实详情速度）。退出等待/目录清理通过，freeze-final-smoke.log。
- 仅beta PID30940仍运行，未关闭/替换；dev1无输出占用。改动留dev1，未提交/推送。无UI布局变化，视觉Before/After不适用。

## 实机交接
本版消除的是实际生产seam测试复现的主线程目录扫描/哈希/JAR检查阻塞，保留必要安全检查，并非以跳过站点准备提速。用户运行核验过的新dev1 Release，保留同次detail-entry-perf/detail-perf/spider/config，比较runtime_ready区间、定时器summary实际时间和同帧worstVsyncMs/total。若仍出现秒级空档，优先捕获当时UI线程栈，不再继续周边build猜改。没有证据宣称原12.5秒事件已实机完全修复。
