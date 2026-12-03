# 原来源准备与详情长帧分解 Implementation Plan

**Goal:** 用户15:35第二次详情totalSpan5548.3ms/build86.7ms/raster11.6ms；避免再将长帧只归因build，消除可复现的准备错误Router，并补同帧诊断。
**Topology:** Hybrid：Lead-Core处理AppState来源准备/服务阶段；detail-frame-breakdown子任务仅改detail_load_trace.dart及其测试。接口不相互依赖。
**Constraints:** 不改布局；保留请求取消、来源headers/cache隔离、安全复核和已有Python专项失效；不操作beta、真实站源/数据；实际APP需用户复验。

## Task 1 — 来源准备 Lead-Core（run 1/3）
- [x] 新建source_context_readiness_test.dart，临时两个CSP binding计数，通过真实loadDetail与resolvePlayback服务覆盖，证明当前Router不得被准备；RED后仅实际service.router预检。
- [x] _waitForPythonSite接收私有service可选参数，所有已有service调用点传入该service；历史线路补齐同样修正。原来源直连仅准备所需站点，按目标config/Router发布，不复用当前同key注册。
- [x] 新增runtime_preflight_start/end及runtime_materialize_start/end阶段（保留原runtime_resolve阶段），只增固定数量日志；source context start字段与preparedBefore可区分缓存复用。
- [x] 用定向测试覆盖cache复核前命中、当前与原来源不串、direct Python/JS与取消。

## Task 2 — 同一最长帧统计（子任务run 1/3）
Boundary detail_load_trace.dart/detail_load_trace_test.dart，保留旧字段，只增最长total帧号和同帧vsync/build/queue/raster/total。合成vsync主导与queue主导样本RED/GREEN。

## Task 3 — 验收交付（review run1/3；acceptance run2/3；build/smoke run1/3）
- [x] Lead独立读完整delta，串行相关回归与完整analyze，diff检查。
- [x] 精确路径检查/仅终止当前dev1占用实例后构建Release；核对app.so/payload/hash；隔离smoke。
- [x] 记录用户两次独立启动数据与归因边界；不宣称5.5s实机空档已修好。

Final evidence: docs/superpowers/evidence/2026-12-01-source-readiness-frame-breakdown.md. 25 suites / 294 tests passed; analyzer/diff/build/smoke/payload verified. Actual 5.548s freeze remains attribution boundary, not a proven fixed symptom.
