# 按源设置导航入口分流续接验收计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development.

**Goal:** 按源设置遇到真实导航源时由用户搜索选源，不再隐式自动匹配起播。
**Architecture:** 复用已存在的 effectiveNavigationPlaybackMode(mode, {required bool isNavigationSource}) 作为冻结分流接口。列表、详情与兼容页分别适配，搜索继续使用 SearchRoutePage 和既有目标模型。
**Tech Stack:** Flutter / Dart，flutter_test。
**Spec:** docs/superpowers/specs/2026-12-02-navigation-playback-design.md，开头最新规则第 15–16 行优先于历史正文。

## Global Constraints
- sourceAware + 真实 indexs=1 → 搜索；原源 changeable 不参与入口判断。
- 普通播放源、目录、功能/账号条目保持既有行为。
- 显式详情选集转搜索保留身份、季度、集数和适用续播信息；手选真实外部线路照常播放。
- 无原站身份的推荐回退不借用当前浏览站；autoPlay 的后台找源与点击播放不变。
- 不改序列化模式名、默认值、用户真实配置、订阅或已完成的搜索/换源 UI 优化。
- 当前工作区已有大量未提交改动：就地续接，禁止重置、清理、提交、打包和启动真实播放器。

## Task 1: 冻结共享分流规则（Lead）
- [x] 读取 lib/core/navigation_playback.dart:8 和 test/navigation_playback_routing_test.dart。
- [x] 运行 routing/settings/persistence 三组测试：30 项通过。

## Task 2: 主入口与详情适配验收
**Boundary:** apps/desktop-flutter/lib/ui/browse_pages.dart；test/navigation_playback_flow_test.dart；test/detail_recommendations_test.dart；test/navigation_playback_failure_test.dart；test/nav_source_detail_ui_test.dart（测试路径前缀同为 apps/desktop-flutter/）。
**Consumes:** 冻结的 effectiveNavigationPlaybackMode；NavigationPlaybackTarget；SearchRoutePage。
- [x] 核对列表、详情主动作、选集卡片及手选外部线路。
- [x] 现有生产实现未证实缺陷，不重复修复；新增列表 sourceAware 搜索分流行为回归。
- [x] 格式化边界内文件并消除展开旧 if 后出现的花括号规范提示；Lead 独立核对变化无行为改动，回归与静态分析通过。

## Task 3: 兼容入口与设置语义验收
**Boundary:** apps/desktop-flutter/lib/ui/navigation_playback_page.dart；lib/ui/navigation_playback_settings_page.dart；test/source_aware_navigation_adapter_test.dart；test/navigation_playback_settings_page_test.dart（其余路径前缀同为 apps/desktop-flutter/）。
**Consumes:** 同一冻结分流接口和既有搜索外壳；不得改动核心接口或主入口。
- [x] 核对显式原站、当前站回退、无原站合成推荐及非影片排除。
- [x] 验证设置说明明确导航源搜索、普通播放源详情，不再暗示 changeable 决定入口。
- [x] 现有测试已覆盖该路径，无语义修复；格式化适配页，Lead 独立跑 65 项适配/设置/核心分流测试通过。

## Task 4: Lead 最终验收
- [x] 读取两路最终差异并逐条验收；主入口 run 2/3 收敛，兼容入口 run 1/3 通过；格式化与规范提示均退回原任务修正后复验。
- [x] 整理规格中历史描述，明确最新段为权威规则，旧 changeable 入口判定与默认值仅为历史。
- [x] 冻结文件状态后执行 14 文件组合回归：310 passed；11 项 scoped analyze 无问题；format 0 changed；git diff --check 通过。
- [x] 独立只读复核 run 1/3：Standards 0 项发现，Spec 0 项发现，独立运行 41 项测试通过；Lead 接受。

## Delivery / Evidence
- 主回归：`/tmp/source-aware-final-combined-r6.log`，14 个测试文件、310 项通过，exit 0。
- 静态检查：`/tmp/source-aware-final-analyze-r6.log`，11 项无问题；format 0 changed；`git diff --check` 通过。
- 独立复核：`/tmp/source-aware-routing-review-tests.log`（18）、`/tmp/source-aware-routing-review-flow.log`（6）、`/tmp/source-aware-routing-review-settings.log`（17），全部 exit 0；与主回归重叠，不累加为唯一用例数。
- 发现并闭环：4 文件格式问题及展开旧 early-return 后的规范提示已修正；首轮误列不存在测试路径已纠正，完整组合重跑通过。未遗留已知代码缺陷。
- 边界：没有新增布局变化；未重新打包、发布、提交、修改真实用户配置或验证第三方实源/原生解码。个别组合路径仅静态核对，不把 mock/widget 验证当作实播成功。
