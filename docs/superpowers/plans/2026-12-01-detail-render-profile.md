# 详情仍更卡：测量优先

## 目标与范围
用户22:58新版本复测：首次详情run1到内容3136ms，来源准备1277ms、站源调用1662ms；click来源lookup2ms，首build118.6ms，内容更新峰值build118.5ms。没有样本内12.5秒vsync停顿不代表整体更流畅。启动1119ms/interactive1133ms也比上一个样本619/630ms大，但不是同条件A/B，不据此定量归因。

本轮L2-Clear诊断，只允许隔离profiling harness和证据记录，不继续生产改动。Topology Hybrid：Lead核对cold等待与相同机器样本/差异，detail-render-profile子任务最多2个新诊断文件，Lead执行profile。核心接口/布局不变。

## 反馈回路（run1/3）
- [x] 真实Windows PROFILE DetailPage固定viewport/theme与fixture，Navigator route首shell、来源content、warmreentry。关真实站源和metadata网络。
- [x] standardTimeline builds/layouts/CPU，比较emptybaseline和3–5次detail；largeJSON留.local，仅输出top10结论，不叠加nestedinclusive耗时。
- [x] 若fixture无法复现118ms则记录差距，不说已确认根因，改走实际CPU捕获而不猜修。

## 判别假设（取得profile后再按证据排序）
- UI构建/布局热点：samefixture首次shell+content trace中某些widgets/layout占主要CPU；cold service已绕过仍存在长帧。
- API/运行时等候：UIbaseline流畅而cold用户日志主要prepare/call区间；降低等待不代表消除build。
- 无关state通知反复重建：重建数量与状态更新一致，在no-opstateupdate控制里出现额外work；profile回路验证，不直接缓存全UI。

## 验收
- [x] 归因结论必须对应实际测量和可重复命令；没有通过失败信号不进行生产更改。
- [x] 禁用profiling诊断不改application产物，不提交推送；与所有旧uncommittedfixes隔离。
- [x] 最终交付测量结论/明确风险与下一动作，不每轮产物猜改后让用户复验。

## 现场工具事实
SDK flutter_tools commands/test.dart:434强制debug，不能用fluttertest --profile冒充真实Profile。采用puro -e webhtv flutter drive --profile -d windows --no-dds --no-pub --driver=test_driver/integration_test.dart --target=integration_test/.local/detail_render_profile_test.dart，仓库标准driver仅integrationDriver适配。Profile产物在Profile目录，执行前后核对已交付Release hash不变。

## 运行计数
run1：nativeprofile compiled，baselinefinder未挂载（无有效metrics）。run2：路由已挂载，诊断fakeAppState未初始化tmdb/database依赖（无有效metrics）。run3/3回原child补测试依赖，范围2diagnostic文件，production edits0。既有ReleaseSHA2566C59EAB0D7A891D93106DF080D8301A4148E100AEB0835A793A4949707EAC400。

## R6数据质量拒收与任务级接手
第三次子任务运行得到36个Profile窗口，但保留每窗口约3万项完整CPU functions表，使raw达到1167270159bytes，超子任务96MiB reader且与后续GC/allocations干扰相关。已确认获取函数表在trace外、保留windows中，故不能把热control的GC归因生产。子任务3run已结束，最后数据质量未通过，Lead按R8仅接手本profile任务的诊断收尾（不继承到后续L2、不修改生产）。关闭每窗口CPU snapshot获取/保留，保持同fixture/viewport/标准Timeline采样再复核frame time；结果不用于发布新包。

## Completion / handoff
成功取得36真实WindowsProfile窗口并完成一次task-scopedretention-free诊断复验；结果表明内容渲染预算超标（暖28.75/57.76ms），但真实首shell118ms未复现，函数根因证据不足。完整证据/限制：docs/superpowers/evidence/2026-12-01-detail-render-profile.md。生产修改0、新用户Release0，不将测量结果称性能修复。
