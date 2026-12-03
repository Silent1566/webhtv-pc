# 详情点击入口响应性 Implementation Plan

**Goal:** 从历史/Home查看详情的点击开始覆盖诊断，并消除来源上下文缓存命中前的完整JSON读取/解析。
**Spec:** 用户“开始吧”承接上一条建议，优先1+2；不改UI/来源规则，日志刷盘仅量化，仍需用户实机复验未响应。
**Topology:** Hybrid，现有 playbackContextFor(String) / DetailPage / detailLoadTrace 接口是稳定seam。Lead-Core拥有storage.dart/AppState/新source_context_cache_test；detail-entry-trace child仅UI入口及新trace/test，无重叠文件。

## Constraints
- 保留原来源优先、当前站点/配置不被原来源覆盖、错误回退/取消/迟到隔离、配置删除更新及安卓执行版本失效。
- 不改布局/copy/播放行为，不自动提交/推送，不访问真实站源或用户数据。
- Flutter由Lead独占串行执行；使用puro webhtv，TEMP/TMP工作区；仅处理本工作区输出实例，保留beta。
- Session未记录子代理allowlist，子任务继承路由。

## Task 1 — Lead-Core source context cache (run1/3)
- [x] RED：同一来源重复contextFor缓存命中不得decode整个json；使用sqlite自定义json哨兵/受控fixture验证实际消费者，保留更新/删除控制。
- [x] storage增加只读轻量来源版本检查（不读json/blob）；AppState先验证版本再复用既有context；冷构建复用同一次record而非再查询、再解析。
- [x] 真实配置变更/名称传输身份改变、旧origin回退、删除/同毫秒更新/本地源合并/安卓执行变化仍重建或返回null，测试风险相关控制。

## Task 2 — detail-entry-trace child (run3/3; Lead acceptance passed)
Files bounded to newservices/detail_entry_trace.dart, ui/history_entry_detail.dart, ui/history_cross_source.dart, ui/browse_pages.dart, two newtests.
- [x] RED：入口context读取计数一点击1次；trace从lookup之前到route首帧、关联detail run/取消与no-sample。
- [x] GREEN：一次lookup复用，固定stage+summary，覆盖click→context→route→初次frame窗口，所有timers/callbacks可结束，禁止每帧log/无限采样。
- [x] 保持既有DetailLoadTrace字段/统计，不断言总未响应已修复。

## Task 3 — Acceptance / delivery (review1/3; regression2/3; build/smoke1/3)
- [x] Lead代跑所有child RED/GREEN，review完整本轮delta，独立检查两组criteria。
- [x] 临时隔离LogService量化批量flush耗时/事件循环延迟与样本量，仅记录本机fixture。
- [x] 相关串行回归、全量analyze、diff check；构建release/payload/hash/隔离smoke。
- [x] 中文交付记录具体减少的工作和剩余未响应归因边界，不要求计划审批。

Final evidence: docs/superpowers/evidence/2026-12-01-detail-entry-responsiveness.md. 32 disjoint test files/354 passing tests; analyzer/diff/release/payload/smoke accepted. Cold context parsing remains synchronous; actual Windows unresponsiveness requires user capture.
