# 手动站点体检完整能力 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: subagent-driven-development。按本计划的任务Boundary执行并给出测试证据；Lead拥有唯一最终验收。

**Goal:** 补齐手动体检核心链、模式设置、最近报告、复检及可逆结果管理。
**Architecture:** 现有SiteSelfCheck调度器增加配置与阶段；runtime只加可选诊断capability；独立SiteCheckStore保存私密白名单报告；现有Panel接入已冻结接口。核心与存储一个紧耦合任务，界面在其public接口交接并冻结后执行；允许核心验收修复与UI在不重叠文件内并行，Lead最终合并验收diff/测试/UI，不多头修改。
**Tech Stack:** Flutter3.47.5/Dart3.13.4，Puro，现有HTTP/IPC与flutter_test，无新增依赖。
**Spec:** docs/superpowers/specs/2026-12-01-manual-site-check-parity.md

## Global Constraints
- 完整范围、安全/超时/进程与持久化约束见spec，不能改SiteRuntime外部contract。
- quick保持兼容；full detail/search，play默认off；无实际解析/嗅探/媒体播放。
- 当前dev2已是linked worktree，不创建新workspace，不触碰LAN同步改动，不提交/push/git清理。
- 测试/构建用puro -e webhtv flutter；每站hard deadline30s、并发1–2、每批最多100；UI不能为等价上游参数牺牲上述保护。

## Task 1 Core + report persistence（run 3/3，已验收）
Boundary: services/site_self_check.dart、cancellable_probe_runtime.dart、site_service.dart、spider_router.dart、sidecar_runtime.dart、spider_proxy_session.dart（只own-session gate）、spider_process.dart（仅必要request cancel），新site_self_check_store.dart；相关site_self_check/probe/新store/diagnostic测试。最多14文件。不得改UI/AppState/原始sourcehost/其他docs。
Consumes: RequestCancellation、当前SiteRuntime/HTTP/IPC/session contracts。
Produces: spec冻结SiteCheckOptions/Scope/Mode、report和store接口。继承constructor和现有测试fake兼容性。
- [ ] 先写full/quick/stage/search及merge旧结果的failing tests并运行确认功能缺失，记录日志。
- [ ] 实现最小阶段流程：对普通leaf最多一条详情，真实play分型，search独立；给未支持/目录/parse/jx准确结果，不启动parser。
- [ ] 加可选诊断cancel接口与health-before-write generation检查；host/proxy权属优先于覆盖率，无法安全调用时显式skip。
- [ ] 写store测试：config scope、跨scope不泄漏、旧报告合并、clear、损坏、atomic fail、全输出不含secret/URL，red后实现bounded whitelist store。
- [ ] 跑service/probe/store定向green及format/analyze；交接所有真实public签名与run count，不提交。

## Task 2 UI integration（run 3/3，已验收）
Boundary: ui/site_self_check_panel.dart、ui/diagnostics_pages.dart、test/site_self_check_panel_test.dart、test/site_self_check_visual_test.dart及最多2个新panel widget/test helper文件。最多6文件。
Consumes: spec冻结store/options/checker接口；state.paths.dataDir、siteListScopeKey、blockedSiteKeys、setSiteBlocked。
- [ ] 从原fixture生成相同theme/viewport/scenario before图（在任何UI改动前），缺可执行截图如实说明。
- [ ] 先增widget交互failing tests：full/quick/keyword/playoff设置、scope筛选、reload/clear报告、单站复检保留其余、blocked恢复与dead bulk确认，观察RED。
- [ ] 实现现有桌面风格控件/阶段与结果卡；async hydrate/generation不覆盖用户编辑、scope切换不串报告；rows不泄漏URL。
- [ ] 单站复查、dead批量屏蔽、已屏蔽恢复必须只在用户手动操作/确认后调用既有state callback；不修改AppState/源文件。
- [ ] green widget/相关health tests，原相同截图After及新增full阶段截图；在紧凑宽度和深浅主题验证无overflow。

## Task 3 Lead acceptance（run 0/3）
- [ ] 读每个最终diff对照全部spec（含reference差异不能声称100%等同），遇遗漏先re-dispatch，不把已知缺陷写summary就交付。
- [ ] 独立跑定向服务/store/UI/取消与健康历史回归，dart analyze、同场景视觉对比；必要完整flutter test/Windows release并核对app.so与运行库。
- [ ] 更新README手动体检准确边界/本报告状态，给用户完成/覆盖/仍按安全约束跳过的情况与测试证据。保留无关工作区修改。
