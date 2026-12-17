# 首页续播目标重绑：Implementation Plan 与验收记录

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans for follow-up execution. This record describes the current Lead-Core change and its acceptance checkpoints; it is not a release declaration.

**Goal:** 首页大推荐位的“继续播放”不得将旧网盘集入口解析成另一部作品。

**Architecture:** 仅对 `atvp_resume:` 历史条目，在解析前读取其原来源当前详情，唯一确认所点剧集并传递当前入口、播放 flag、分集下标和线路。生效源与原配置续播共用重绑逻辑；普通历史及 `atvp_detail:` 目录的既有预取行为保持不变。

**Tech Stack:** Dart / Flutter，既有 AppState / PlaybackLines / PlaybackRequest；运行命令使用 `puro -e webhtv`。

**Spec:** 本轮用户反馈“首页大推荐位点击继续播放按钮进去是另一部剧”；`docs/phase11/design/02-home-feed-contract.md:134`，`apps/desktop-flutter/lib/core/history_view.dart:140` 的历史 URL/线路不命中时不猜目标的既有原则。

## Global Constraints

- 不更改站源协议、历史库 schema、首页视觉或轮播节奏；不清理用户的历史数据。
- 继续沿记录自己的配置与站点解析；跨配置续播不得切换全局配置。
- 缺失、歧义或无法确认的当前目标不得静默回退旧入口或第一集。
- 本机真实站源复测由用户启动已核验的 dev2 产物执行；不关闭其他工作区实例。

## Decision log

- Settled：续播使用当前详情中已唯一确认的剧集入口；保存的进度和作品身份保留。
- Evidence：旧集入口 `1@26601@0@2` 与后续详情播放入口 `1@28750@0@2` 的历史集名相同；日志分别对应错误 AVI（4803200ms）与 Blossom 第 3 集 MKV（2730388ms）。
- Ruled out：仅调整轮播下标、继续盲传历史入口或直接猜第一集；这些不处理当前入口失配。历史恢复既有多线路匹配规则优先用 URL 且歧义拒绝（`apps/desktop-flutter/lib/core/history_view.dart:103-121`）。
- Completion：入口与唯一剧集相符，同源/跨源链路及取消安全通过，差异复查完成，Windows Release 和 app.so 已核验。

## Task book

### 1. 锁定回归（直接执行，第 1 轮）

- [x] `test/playback_entry_feedback_test.dart` 通过真实续播函数证明修复前不取当前线路、仍解析旧入口。
- [x] 两条核心用例先失败，再通过；新增重复同名集的拒绝猜测覆盖。
- [x] `test/history_local_source_test.dart` 通过真实首页跨源入口和 HTTP 请求检查当前目标传给原来源。

### 2. 目标重绑（Lead-Core，直接执行第 1 轮）

- [x] `lib/core/protocol.dart:947`：识别合成续播条目，不把它误识别为目录。
- [x] `lib/ui/playback_resume.dart:37`：共享当前入口解析与安全拒绝；将结果带进 PlayerPage。
- [x] `lib/ui/history_cross_source.dart:176`：原配置解析复用同一逻辑。

### 3. Lead acceptance（独立 review run 3/3）

- [x] 5 个相关套件的本轮检查点为 82 项通过，退出码 0；改动 5 文件静态分析 No issues found。
- [x] 独立只读审查：第 1 轮工具语法失败；第 2 轮发现 1 项严重、3 项重要、2 项次要；第 3 轮逐项核对最终七文件 diff，结论 **ready**，无剩余 Critical/Important/Minor。
- [x] 旧数值 ID 对应不同集名：新增真实续播回归先失败；现要求已知集名与 URL 同时一致，否则在原 flag 下按唯一集名重绑，找不到即拒绝。
- [x] 隐藏站点与名称冲突：`playLinesForRecord` 改为使用严格 key 的 `siteInActiveSource`；回归先观察请求错误 `/wrong`，修复后为 `/hidden`。
- [x] 删除单线路 flag 不匹配时的同名集越线分支；回归先误解析 `9@99999@0@2`，修复后停止。
- [x] 跨源测试改为实际点击 `home-hero-primary`，经 HTTP 详情/播放并进入真实 `PlayerPage`，核对目标、进度、raw playbackFlag、lines、sourceKey 与 activeSourceKey。
- [x] 原来源重绑失败即提示并停止，不将过期数字入口送入当前源回退详情；补超时/无线路/取消/空地址诊断，不记录入口或凭据。
- [x] 对齐去空白后的入口与选中线路；历史集名缺失时使用本次精确命中的当前集名。补同/多线路重复 URL、同名歧义、空白地址、超时迟到、离页取消回归。
- [x] 扩展 7 个套件的最终风险回归 147 项全部通过，退出码 0；7 个 Dart 文件静态分析 No issues found。之后仅清理测试提示并加强路由断言，入口套件重新验证 22 项通过。
- [x] 独立审查最终裁定与 Lead 验收。

### 4. Windows delivery（build run 2，修订后交付）

- [x] `puro -e webhtv flutter build windows --release` 退出码 0。
- [x] `data/app.so` 包含本轮重绑错误文案（UTF-16LE），并非仅检查启动器时间。
- [x] 核对 Flutter / WebView2 / mpv / SQLite 运行库及 Python 打包 archive CRC 和 python.exe。
- [x] 审查修订后重新构建退出码 0；app.so 同时包含新增重绑诊断标记和错误文案，摘要已更新。

## Re-run commands

在 `apps/desktop-flutter` 执行：

```powershell
puro -e webhtv flutter test --no-pub test/playback_entry_feedback_test.dart test/history_local_source_test.dart test/phase6_history_original_source_test.dart test/multi_folder_protocol_test.dart test/phase6_detail_resume_test.dart test/player_history_lines_test.dart test/phase5_folder_episodes_test.dart
puro -e webhtv flutter analyze --no-pub lib/core/protocol.dart lib/state/app_state.dart lib/ui/playback_resume.dart lib/ui/history_cross_source.dart test/playback_entry_feedback_test.dart test/history_local_source_test.dart test/player_history_lines_test.dart
```

构建进程将 TEMP / TMP 指向当前工作区 `.local/tmp-nuget` 后执行 Windows Release 构建；完整交付目录为 `apps/desktop-flutter/build/windows/x64/runner/Release`。

## Final acceptance and delivery

- `data/app.so` SHA-256：`8724947d50e5af75bc569b17cfec8336304891a629b411f16cc605a9e7f5ce53`。
- 核验 app.so 中诊断标记 `event=bridge_resume_rebind`（UTF-8）和失败提示（UTF-16LE）；Python archive 摘要与 manifest 一致，CRC 正常且内含 python.exe。
- 最终 7 套相关套件 147 项通过；后续测试-only 的 route 断言与缺集名用例由入口套件 22 项通过再次覆盖，最终分析 No issues found。
- Windows Release `flutter build windows --release --no-pub` 退出码 0。用户需运行 dev2 完整 Release 目录以验证真实站点，不要替换 beta 实例。
- 外部真实站点播放尚未由 Lead 端到端复测；如果用户运行后仍异常，提供脱敏的 `bridge_resume_rebind` 和 `[playback]` 日志以继续定位。
- 独立审查路由：deepseek-official/max；本 Session 未记录模型路由 allowlist。
- 构建中的 webview_windows CMP0175 CMake 开发警告未阻止构建；不是本轮新增。
- 测试/构建触及的 generated plugin 文件无实际内容差异；预先存在的 `%SystemDrive%/` 未追踪目录保持原状。
- 本机正在运行的播放器来自 beta 目录，未关闭或替换；dev2 构建不会自动更新该实例。
