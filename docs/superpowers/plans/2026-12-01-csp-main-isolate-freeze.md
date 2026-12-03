# CSP 主线程阻塞修复与冻结归因计划

**Goal:** 用户19:43样本worstVsync12495.5ms/total12552.5ms，定时器延迟约12.9秒；修复实际可复现的CSP后台流程调用线程文件扫描/完整性及JAR检查阻塞，不再围绕82ms build猜改。
**Topology:** Hybrid：Lead冻结CspJvmBinding async lookup/existing keys seam与AppState startup扫描；CSP module子任务处理同一probe/cache/intake链内I/O offload。
**Settled constraints:** 保留来源隔离/手动覆盖/配置代际与取消、哈希严格校验/原子写入/组内进度/当前站点优先；不改UI，未请求提交推送；真实站源由用户复验。

## Evidence
- 正常PythonEnvironment.refresh+Router.prepareAvailability各1.5s worker控：elapsed1532,ticks76,maxgap22ms；真实worker Process.runSync1.5s：maxgap37ms。不是worker等待必然UI卡死。
- actual CspJarProbe.materialize注入entryFor1500ms：timerDelay1552ms/ticks4，RED<750失败，caller isolate标记相同，1请求/1entry。这证明生产seam会starveUI，但不证明用户目录耗时12.5秒。

## Lead core task (run1/3)
- [x] async binding seam：lookupInBackground(siteKey)返回(directory,entry)，existingSiteKeysInBackground(keys)返回已安装集合，仅worker同步扫描。
- [x] startup CSP候选cheap filter后await existing keys，await后保持current()代际检查，组内选择规则不改。
- [x] bulk扫描事件循环/isolate identity测试，当前site/config变更/安装组回归。

## CSP module child (final run3/3, Lead accepted)
Boundary services/csp_jar_probe.dart, jar_intake.dart, 新csp probe responsiveness test及最多两relatedtest。
- [x] materialize入口目录/record/entry检查必须后台，消除known RED；缓存验证/hash/ZIP-DEX inspect也后台。
- [x] 进度、网络客户端/sharedflight/cache仍归caller，闭包不得捕获unsendableclient。保留integrity验证、手动覆盖/源身份、缓存损坏恢复、原子commit与文件revision通知主isolate。
- [x] 先RED→GREEN，worker身份/heartbeat；不要重构同步API worker consumers；现有probe/dex/cache/install/组进度回归。

## Lead acceptance / capture (review2/3, acceptance2/3, build/smoke1/3)
- [x] 独立diff review所有criteria，执行risk相关回归与analyze。
- [x] 若仍无法归因真实12.5秒停顿，明确需要UI线程栈，不能说“全修好”；优先实际用户日志与worker后计时。
- [x] Windows release/payload/hash/isolate smoke；只处理dev1输出，不动beta。

## Lead冻结的追加提交seam（clean hand_back后，rework run2/3）
JarIntake.install和writeProbe可选`Future<bool> Function()? stillCurrent`默认null。callback只在owner的私有per-target commit排序内执行；IO重工作/网络/staging在锁外，staging独立。false不碰live入口或metadata，错误仍按现有路径；CSP自带superseded标记映射skip，不改JarInstallResult形状/默认显式覆盖。writeProbe同样使用目标commit排序，不能手动完成后又由auto覆盖记录。
Race test实际RED：控制auto source.copy于inspection后，完成真实manualOverride安装再放行；旧代码manual index被自动覆盖。

## 提交边界加深（run2内，壳装配新增证据）
仅初始install和record guard不足以保护其间壳入口/payload/转译/intake更新。选定additive owner-only afterCommit hook于install与writeProbe，defaultnull，整个target修改由同一private commit排序；hook不重入同target安装/record API，错误回caller处理，不加public锁helper。writeProbe hook负责既有manifest补全，避免核心导入模块推断CSP职责。先用shell-copy barrier与同时manual install证明旧代码覆盖，再冻结签名/执行。

## 最终提交seam裁定（替代未实现的install afterCommit方案）
以同一private target队列暴露owner-only withAutomaticCommit<T>(targetDir,{stillCurrent,commit})，false返回null。壳/payload文件先独立staging（锁外），再guard+live替换/装配（锁内）；手动导入可在staging完成。writeProbe仅可选afterCommit hook收纳现有manifest补全，default不变，不能重入同target API。install不加afterCommit。该方案比长copy持锁更符合既定当前站点/用户导入行为；前方案未写入代码，无重复实现。

Final settled contract and full task/review ledger: docs/superpowers/evidence/2026-12-01-csp-main-isolate-freeze.md. 36 disjoint files/375 passing tests+1conditional skip; full analysis/diff/Release/payload/smoke verified. No code commits or push. Actual local12.5s freeze not thread-profiled; source-confirmed caller starvation eliminated by controlled tests, field acceptance remains user replay.
