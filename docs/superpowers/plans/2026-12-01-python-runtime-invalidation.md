# Python 发布隔离与 JVM 预检复用 Implementation Plan

> For agentic workers: execute with executing-plans; Lead-Core owns the tightly coupled generation/cache change.

**Goal:** Python 发布不再作废未变化的 JVM 预检与运行时。
**Architecture:** SpiderRouter 按站点运行时依赖检查 Python 版本；通用配置/文件/传输 epoch 保持不变。Python 发布仅清理 Python 相关缓存；仍在途的非 Python worker 可以完成，但不得合并旧 Python 快照。
**Tech Stack:** Flutter 3.47.5 / Dart 3.13.4, Puro webhtv, flutter_test.
**Spec:** 本次继续性能优化；既定契约见 docs/superpowers/evidence/2026-11-30-startup-detail-responsiveness.md:3–8。

## Constraints / decisions
- 不改布局，不访问真实站源或用户数据，不提交推送（本轮未请求）。
- 保留 SiteService.detail 安全复核与取消检查。
- 保留通用 invalidateRuntimes、文件/配置/传输失效。
- 实际帧卡顿根因仍未证实；这里只声明可复现的重复工作减少。
- Session 未记录子代理 allowlist；两个只读审查继承路由。

## Task 1 — Lead-Core scoped Python invalidation (run 1/3)
Files: lib/services/spider_router.dart, lib/services/spider_registry.dart, lib/state/app_state.dart (all under apps/desktop-flutter); new test/python_runtime_scope_test.dart.
- [x] RED: 用临时 CSP ZIP/manifest、缺失 JVM host 与跨 isolate entryFor 文件计数，先 prepare，再在真实 SiteService.detail 的 runtime_resolve_start 发布 Python。期望第二次 entry 检查为 0；现代码预计为 1。
- [x] GREEN: Python-only generation 与按依赖失效；AppState 所有 Python 发布改用专属失效入口；其他失效入口不改。
- [x] Safety: Python 命令更换/缺失与在途快照不污染；JVM 在途 Python 变更不重复；已创建 JVM runtime identity 保留；配置/JAR/transport变化仍重检；真实 AppState.refreshPythonEnvironment 发布路径覆盖。
- [x] Commands: puro -e webhtv flutter test --no-pub --concurrency=1 test/python_runtime_scope_test.dart test/startup_runtime_responsiveness_test.dart test/python_environment_test.dart --reporter expanded.

## Task 2 — Acceptance / delivery (review run 1/3; acceptance run 2/3; build run 1/3; smoke run 2/3)
- [x] Read final diff; independent read-only review; fix confirmed defects before shipping.
- [x] Serial runtime/detail/startup/search regression and full flutter analyze --no-pub --fatal-infos; git diff --check.
- [x] scripts/flutter_build_windows.ps1 release with workspace TEMP/TMP; record exit, app.so hash and payload checks.
- [x] Isolated smoke_windows.ps1, no real data access; record limitations and performance evidence.

Final evidence: docs/superpowers/evidence/2026-12-01-python-runtime-scope.md. 21 files / 225 passing tests; final scope retest15; analyzer clean; build/smoke/payload verified.
