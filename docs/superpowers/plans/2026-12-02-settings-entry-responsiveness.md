# 设置入口响应性能：有证据的局部优化

## 目标与已定约束
用户提供16:15:59至16:16:25的真实日志，并报告最后点击设置时等待。首shell89ms、firstframebuild80.7ms、内容最长build71.4ms仍为长帧；日志缺设置点击timestamp，不将16:16:18Pythonready认作设置阻塞。启动Home、站点按需准备、运行时/配置安全失效、布局/分类/即时保存保持不变。

## 已确认可复現问题
diagnostics_pages.dart:213–710在每build先构造六个类别，再在741只选择一个；隐藏sites摘要通过savedConfigs调用同步SQLite SELECT*、siteHealth读取健康投影、shellRuntimeInstalled通过UnidbgRuntime.isInstalledSync检查最多18个jar存在/大小。preferences默认初进设置也付这些成本，注释“只当前类别挂树”不能阻止dart eager construction。

## 拓扑与任务书
L2-Clear，Hybrid/单UI生产任务与独立诊断任务。不变共享契约SettingsCategory/SettingsCategoriesBody/Category keys，整体没有模块责任迁移。Lead保存Before、跑所有Flutter/test/Profile命令、验收diff/图片/量化并交付。
- 子任务A设置惰性构建：仅diagnostics_pages.dart与一新test/settings_category_lazy_work_test.dart（最多2files），tests-only建立真实getter/同步FS读取计数RED→Lead-run→改按当前category延迟构建。隐藏类别不得评估getter/IO；选中类别不能缓存旧data、刷新save摘要即时准确；categoryscroll/focus/layoutkey不变。
- 子任务B原生Profile/设置测量：只integration_test/.local/settings_entry_profile_test.dart与.local/perf-followup/settings-entry-* diagnostics（最多3 authored files），参考既有profile harness/runtime isolation，真实SettingsPage+realbootstrapAppState，fixture setup在测量外，至少首次和3warm，directentry+detailreturn一种选定基线，普通frame参数关闭build/layout插桩/no重复CPUfunctions大表；记录实际viewport/theme/FrameTiming,targetid,click/route/shell wallms、categorysummarygetter counts. SameBefore/After截图可靠时序；注意不拿mockprobe latency比作真实用户wall。提供standarddrive Profile命令，Flutterchild0。

## 验收门禁
- [x] 核对日志与设定事实；保存现production当前hash/Before。
- [x] getter/FS/SQLite非可见类别计数实际RED，相关现有分类行为所有key保持。
- [x] Before NativeProfile与图片冻结，然后放行生产写；不使用debugtest做profiling。
- [x] 最小lazycategory实现，隐藏probe0，selectedcategory仍刷新/每selectedstate有效；fullsettingsregression。
- [x] 同fixtureAfter NativeProfile对照、visual Before/After（同viewport/theme），完整analysis和出包diff检查。
- [x] 有量化收益/真实scoped完成才构建Release，hash/media-runtime+isolatedstartup；用户实际设置耗时未知边界明确。

## 限制/轮次
每子任务最多3runs cumulative，所有reads/commands在boundary内不限、生产files≤2、diagnosticfiles≤3、Flutter/test/build0childruns。Lead只在稳定checkpoint运行Flutter，no并行testlane；生产child活动文件Lead不编辑。新共享接口/产品决策hand_back立即；不改其他module或用户data，不提交推送。run0/3。
## 最终结果

单生产UI文件改为当前category延迟构建，原界面/分类/回调保持。31个回归文件318pass+3skip，全量analyze/diff通过；nativeProfile7个targetFrame精确匹配，暖设置build11.577→5.231ms，noop11.251→1.779ms，2对截图byte-identical。新Release 522DB7FD1D74B37AF53516145684B5B90BE527A418DC23C8B514882152BCBBD1，native详情→设置和运行库/隔离smoke通过。用户未记录真实settingsclick延迟归因与detail长帧范围仍明确保留，不声明全应用不卡。
