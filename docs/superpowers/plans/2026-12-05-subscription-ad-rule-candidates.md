# 订阅广告规则候选导入（Android parity）

## 决策与验收
- 用户确认采用安卓版策略：自动收集候选，用户选择导入（默认关闭）、导入并启用、忽略；不直接自动启用。
- 保持当前配置 ads/hlsRules 和总开关的现有行为。收集 ads 与 rules；不是添加远程规则订阅系统，也不改 AI 通路。
- 安卓只读参考：/home/maple/Workspace/webhtv/dev1/webhtv。
- 识别依据：InterfaceAdRuleAnalyzer.java:27–185；状态流转：ImportedAdRuleCandidateStore.java:34–155；触发：VodConfig.java:267。
- Android rules.exclude 是广告匹配，rules.regex 是正片保护，hosts 是清单适用域而不是广告主机。绝不可反向或放宽范围。
- 保守跳过脚本、嗅探、无广告信号、非法/危险正则、无法安全映射的整段清单表达式；不可因丢弃失效 host/protection 而扩大过滤范围。
- 相同内容跨来源去重；保存来源名与 URL hash（不保存 URL 查询参数或凭据），保留 imported/ignored 状态。
- imported 条目的对应库规则删除后，下次看到候选可恢复 pending，参考安卓；普通刷新不得覆盖用户编辑或启用状态。
- 不新增依赖，不改现有过滤引擎、不改 Android、不动工作区原有 build_android_execution/build_exec。

## 执行拓扑
Fan-out：接口先在本文冻结，A/B/C 三组写边界不重叠，复审时补充独立 D 备份组；Lead 只负责本文、审查、验收。
已有 worktree：wt/dev3，基线 ca431af。会话模型列表没有 Session allowlist；实现任务与只读审查统一显式 route deepseek-official/gpt-6-astra。

## 冻结的内部接口
新文件 lib/core/imported_ad_rule_candidates.dart，使用现有 AdRuleLibraryStore/LogService，不改变其外部签名。

- const String importedAdRuleCandidatesFileName = 'imported_ad_rule_candidates.json';
- List<ImportedAdRuleCandidate> analyzeInterfaceAdRules({required Map<String, Object?> config, required String sourceName, required String sourceUrl}); 输入 config.toJson()。
- ImportedAdRuleCandidate 的公开只读字段：String id, fingerprint, name, sourceConfigName, sourceConfigUrlHash, sourceRuleName, sourceType, riskLevel, status; List<String> hosts, regex, exclude, reasons; double confidence; int firstSeenAt, lastSeenAt, seenCount。
- status 是 pending/imported/ignored；riskLevel 是 low/medium；sourceType 是 ads/rules。
- ImportedAdRuleCandidateStore({required String path, LogService? log}) 同步载入，读失败保护原文件。
- List<ImportedAdRuleCandidate> get entries; List<ImportedAdRuleCandidate> get pending; String? get loadError; bool get writable;
- bool merge(List<ImportedAdRuleCandidate> incoming, {required AdRuleLibraryStore library}); 合并、原子保存并保留已有状态，成功/无变化返回 true；失败 false。
- int importCandidates(Iterable<String> ids, {required AdRuleLibraryStore library, bool enabled = false}); 仅 pending；写库成功才能标 imported；按内容去重，已存在条目不覆盖，返回成功处理数。
- int ignoreCandidates(Iterable<String> ids); 只处理 pending，返回成功数。
- String? backupAndStartOver(); 对齐现有规则库损坏恢复方式。
- 导入的 AdRuleEntry 使用 kAdRuleSourceImported，稳定 id；ads 候选映射 ads；对于 rules，candidate.regex 原样保存 Android rules.exclude（广告匹配），映射到 PC segmentUrlRegex；candidate.exclude 原样保存 Android rules.regex（正片保护），映射到 PC excludeUrlRegex；hosts 只映射 playlistHostSuffixes，绝不可放进 ads 或 PC hostSuffixes。拒绝无法安全映射或丢弃保护条件的规则。保留候选来源名到名称。
- AppState 公开 ImportedAdRuleCandidateStore get importedAdRuleCandidates，初始化/重载与用户数据清除路径均覆盖。
- AdRuleLibraryPage 增加可选 ImportedAdRuleCandidateStore? candidateStore；现有调用保持兼容。AdBlockPage 传 state.importedAdRuleCandidates。退出页面后既有 state.adRulesChanged() 保持。

## 任务书 A：规则分析与存储
Boundary: apps/desktop-flutter/lib/core/imported_ad_rule_candidates.dart；apps/desktop-flutter/test/imported_ad_rule_candidates_test.dart。必要时仅可调整 apps/desktop-flutter/lib/core/ad_rule_library.dart 的内部实现（不得改公开接口），先向 Lead 报告理由。
源码指针：lib/core/ad_rule_library.dart:223,279,467；lib/core/ad_rules.dart:44,134,226；Android InterfaceAdRuleAnalyzer.java:27，ImportedAdRuleCandidateStore.java:34。
验收：标准 ads/rules；双向语义；正片保护；无安全范围时跳过；危险规则拒绝；重复/跨源去重；ignored 持久；默认关闭/显式启用；删除后恢复候选；用户库不被覆盖；损坏/写失败不宣告成功。
证据：测试先红后绿命令与数量，修改 diff 摘要，未覆盖/兼容限制。

## 任务书 B：AppState 生命周期
Boundary: apps/desktop-flutter/lib/state/app_state.dart；apps/desktop-flutter/test/imported_ad_rule_candidates_state_test.dart。
源码指针：app_state.dart:550,902,3473,3483,4862,5616,5817,5973,6230,6849,6980,7085；test/phase10_last_config_test.dart:1；test/ad_block_attribution_test.dart:1。
验收：导入/切换/刷新/恢复成功路径统一收集，包含非当前配置刷新；配置失败不收集；不阻塞现有加载、不改变 inline 播放行为；关闭总开关仍可收集；清除用户数据同步清除候选；错误日志不含订阅凭据；无配置测试无需真实外网。
证据：测试先红后绿、覆盖路径、回归测试命令；若任一成功路径漏掉必须指出并修复。

## 任务书 C：候选管理 UI
Boundary: apps/desktop-flutter/lib/ui/ad_rule_library_page.dart；apps/desktop-flutter/lib/ui/ad_block_page.dart；apps/desktop-flutter/test/imported_ad_rule_candidates_page_test.dart；可新增 apps/desktop-flutter/lib/ui/imported_ad_rule_candidates_dialog.dart。
源码指针：ad_rule_library_page.dart:38,57；ad_block_page.dart:136；test/ad_rule_library_test.dart:1；现有 tokens/settings_layout。
验收：在既有规则库中追加候选入口，显示 pending 数量；显示规则名/来源/依据/风险/内容；批量勾选，导入默认关闭、导入并启用、忽略；已有库不可写或候选存储损坏时禁止伪成功并有可恢复提示；空态/全选/取消/结果反馈；保留现有布局、色彩、开关与预览。
证据：widget 测试红绿与新增操作的截图（浅/深色、1024x640 和宽桌面）；纯新增界面无需 before，但若更改既有布局必须同场景 before/after。可用 Flutter widget 截图，不依赖浏览器。

## 任务书 D：沿用现有备份格式打包候选状态
Boundary（复审扩展，run 2/3，累计文件上限 4）：apps/desktop-flutter/lib/services/backup_service.dart；apps/desktop-flutter/test/phase9_backup_test.dart；apps/desktop-flutter/lib/core/backup_manifest.dart；apps/desktop-flutter/test/backup_input_validation_test.dart。
复审证据：backup_manifest.dart:34–40 的 backupRestorableFiles 未列出三个去广告数据成员，导致未在清单声明的候选/规则库/统计载荷可能被消费。补入三个可恢复成员并用既有循环测试证明未声明载荷全部拒绝；保持成员可选、旧备份兼容。
源码指针：backup_service.dart:110–127（auxiliary 文件导出），250–283（显式白名单与载荷校验）；app_state.dart:4835–4847（由任务 B 接入 restoreBackup）；phase9_backup_test.dart:388–389（备份成员测试）。候选磁盘文件 imported_ad_rule_candidates.json；新增备份成员名 ad-rule-candidates.json；公开常量 adRuleCandidatesBackupFile。
验收：仅在磁盘候选文件存在时打包；白名单显式列出；恢复载荷必须是 JSON 对象且 entries 为列表；拒绝无效载荷，旧备份缺少成员仍能恢复；导出的备份声明并包含候选成员。不得改 AppState 或候选存储模块。
required evidence: 先红后绿测试命令/计数、兼容性证据及 diff 摘要。已在岗的任务 B 负责人另负责使用上述常量接入恢复。

## 限额（所有任务共用）
- attempts: 每任务最多 3 runs，单任务累计，不重置。
- files edited: A 最多 3；B 最多 2；C 最多 4；D 最多 4，单任务累计。
- commands/tests: 各任务不限数量；不轮询，不 sleep，不改边界外文件，不提交。
- 每轮配额：无额外配额，无 banking。

## 验证与交付
SDK: /home/maple/.dsh/worktrees/webhtv-pc-d700b86c/dev3/.tools/flutter/bin/flutter（Dart 同 bin 目录）。所有测试 workdir apps/desktop-flutter。
1. 各任务先写失败测试，再最小实现；允许其他任务尚未落地时有明确依赖编译失败，避免轮询。
2. Lead 阅读全部最终 diff 与截图；对实际规则执行保护、去重、生命周期和 UI 选择做独立检查。
3. 运行新测试和 ad_rule_library、ad_rules_safety、ad_block_pipeline、ad_block_page、attribution、配置刷新相关现有测试；变更文件 flutter analyze --no-pub；git diff --check。
4. 所有发现风险必须退回修复或经用户明确范围决定；不能只在总结里记下后交付。
5. 不自动 commit；最终说明功能入口、验证结果、保守跳过边界。

## 审查记录
- A（run 2/3，验收通过）：首轮修复了不正确的字符串插值、多规则 ID 冲突、扁平指纹字段边界碰撞、忽略已有 HLS 附加限制的错误去重，并加入导入前重新校验；次轮修复部分写入后重试覆盖用户编辑及 URL/case/port 等价广告主机去重。全部问题由 A 在其边界修复及补测，Lead 已查最终实现并独立测试通过。
- B（run 2/3，验收通过）：导入/激活/刷新/桥接/恢复/重置路径已覆盖；复审发现旧刷新响应可能在数据交换后写入候选，新增 post-await、catch 与 batch epoch/database guards，并以 8 个 loopback 受控场景覆盖 304、相同内容、仓库子加载及无效响应在 reset/restore 期间的迟到情况。8 个行为测试先红后绿；Lead 已查最终 guards 并独立测试通过。
- C（run 2/3，验收通过）：Lead 独立运行候选 widget + 原规则库 + 去广告页面，共 51 测试通过；4 张 light/dark 1024×640 和 1440×900 截图已查，无布局溢出。为附加弹窗，采用 After-only；截图保存到 .local/validation-artifacts/ad-rule-candidates/。
- D（run 2/3，验收通过）：复审补齐可消费成员的 manifest 完整性检查；Lead 独立运行 phase9_backup + backup_input_validation，共 80 测试通过。
- 独立只读审查（run 1/1）：三项具体问题（重试覆盖、过期刷新、等价主机去重）已回到 A/B；没有以总结记录替代修复。
- Lead 最终验收（run 1/3）：16 个测试文件共 294 测试通过；12 个变更 Dart 文件 flutter analyze --no-pub 为 No issues found；git diff --check 通过。没有未路由的已知缺陷；没有新增依赖、引擎改动或 Android 写入，保留原有未跟踪构建目录，未提交。

### Lead 最终验证命令
从 apps/desktop-flutter 运行：
```sh
../../.tools/flutter/bin/flutter test --no-pub --concurrency=1 --reporter expanded test/imported_ad_rule_candidates_test.dart test/imported_ad_rule_candidates_page_test.dart test/ad_rules_safety_test.dart test/ad_block_pipeline_test.dart test/ad_rule_library_test.dart test/ad_block_page_test.dart test/ad_block_attribution_test.dart test/ad_block_stats_test.dart test/ad_block_notice_test.dart
# 134 passed; /tmp/lead-candidate-ad-final.txt
../../.tools/flutter/bin/flutter test --no-pub --concurrency=1 --reporter expanded test/imported_ad_rule_candidates_state_test.dart test/config_record_edit_refresh_test.dart test/config_startup_refresh_test.dart test/config_source_restore_test.dart test/phase10_last_config_test.dart test/phase9_backup_test.dart test/backup_input_validation_test.dart
# 160 passed; /tmp/lead-candidate-lifecycle-final.txt
../../.tools/flutter/bin/flutter analyze --no-pub lib/core/imported_ad_rule_candidates.dart lib/core/backup_manifest.dart lib/services/backup_service.dart lib/state/app_state.dart lib/ui/ad_block_page.dart lib/ui/ad_rule_library_page.dart lib/ui/imported_ad_rule_candidates_dialog.dart test/imported_ad_rule_candidates_test.dart test/imported_ad_rule_candidates_state_test.dart test/imported_ad_rule_candidates_page_test.dart test/phase9_backup_test.dart test/backup_input_validation_test.dart
# No issues found; /tmp/lead-candidate-analyze-final.txt
git diff --check
```

## 后续：本地规则库批量管理

- 用户要求：规则库中的已导入规则支持批量操作。L1，沿用本地源的批量管理交互，Lead 直接执行（run 1/3）。本次范围为 `ad_rule_library.dart`、`ad_rule_library_page.dart`、新增 `ad_rule_library_batch_test.dart`，以及本记录；保留之前的候选功能。
- 行为：默认不选中；进入批量模式后逐条勾选或全选全部规则，支持批量启用、停用、二次确认删除与完成退出。普通模式的单条操作不变，不改变广告过滤总开关或订阅内联规则。
- 数据安全：批量存储只做一次原子提交；未知 ID、空选择、只读库拒绝修改；重复 ID 去重；未选规则和内容字段不变；失败保留整库与选择，可重试。
- 验收：12 个新增测试；先验证批量入口缺失失败，再实现；17 文件相关回归共 306 项通过（`/tmp/ad-rule-batch-regression.txt`）。最终样式修正后规则库、批量操作及候选 UI 的 59 项子集再通过（`/tmp/ad-rule-batch-post-lint.txt`，不与 306 叠加）；14 个变更 Dart 文件静态检查无问题（`/tmp/ad-rule-batch-analyze-final.txt`）。
- 视觉：59 条规则，light/dark，942×661 与 1440×900；证据位于 `.local/validation-artifacts/ad-rule-batch/`。原始 Before 保留透明底；`before-normal-composited-*` 仅把该原图合成到与 After 相同的默认应用背景，并未改动布局；After 由带背景的 widget fixture 直接采集。已核对前后布局与批量模式，无溢出。
- 审查处理：测试滚动定位曾将控件移到 AppBar 下，改为居中定位；透明背景造成截图黑底，改用现有默认背景采集；静态检查要求的 if 花括号已修复并复验。无未处理的已知缺陷；没有新增依赖、打包或提交。

## 后续：统计页返回与共享底部菜单

- 用户反馈：去广告统计页无法返回，也没有底部菜单。L1，Lead 直接执行（run 1/3）；范围为 `ad_block_stats_page.dart`、新增 `ad_block_stats_navigation_test.dart` 和本记录。
- 根因及决策：统计页独立 push 后使用裸 Scaffold，没有 AppBar，也没有接入 ShellNavigationPage。复用现有 SettingsRouteScaffold 与 ShellNavigationPage，不新增导航协议或独立菜单；返回上一页，底部菜单可弹出子页面并切换既有 AppShell，保留宿主状态。
- 布局风险及处理：实测 942×661 满 Top 排行榜导致固定 Column 溢出；改用 CustomScrollView + 惰性 SliverList，说明/排行/筛选/记录整体滚动。操作栏保持固定，并按共享 dock inset 留白，菜单不覆盖重新读取或清空统计。
- 验收：先由真实统计入口证明返回按钮缺失；新增 8 个导航测试覆盖 light/dark、1268×728/942×661、空记录/8 条记录满排行、滚动到最后一条、返回链、切换主页面、操作按钮命中和清空确认。最终 9 文件 111 项回归全部通过，2 个变更 Dart 文件静态检查无问题；日志为 `.local/validation-artifacts/ad-stats-navigation/{regression,analyze}.log`。
- 视觉：同主题/尺寸/默认背景的 Before/After，以及有记录的 After 均位于 `.local/validation-artifacts/ad-stats-navigation/`，已检查无溢出或操作遮挡。验证为 widget 测试与截图，未做打包应用实机 E2E；无未处理的已知缺陷，没有新增依赖、打包或提交。

## 后续：本地广告规则库风格统一

- 用户要求：统一截图页面风格，顶部菜单区域不铺独立底色。L1，Lead 直接执行（run 1/3）；范围为 ad_rule_library_page.dart、ad_rule_library_batch_test.dart 和本记录。
- 决策：保持原有顶栏高度、正文布局及全部操作；AppBar 显式透明，无色调叠加、阴影或滚动后染色；规则卡片复用 SettingsGlassCard，不另造材质、不逐行实时模糊，不修改全局设置页骨架。
- 验收：2 个明暗样式测试先验证默认实色顶栏失败；修复后同时验证实际透明 Material、共享卡片及滚动偏移大于零时顶栏仍透明。加入 1268×740 截图场景；5 文件 75 项相关回归通过，2 文件静态分析无问题。
- 视觉：59 条规则，942×661、1268×740、1440×900，light/dark，普通/全选/滚动三状态同场景前后截图，位于 .local/validation-artifacts/ad-rule-batch/style-{before,after}-*.png；日志为 style-{red,focused,regression,analyze}.log。已核对正常页及小窗批量/滚动截图，顶栏与底景连续、无覆盖溢出。
- 审查处理：设计上下文 CLI 遇非法指令退出，改为直接读取 PRODUCT.md / DESIGN.md 和共享组件；未依赖 CLI 结果。无未处理的已知缺陷；验证限于 widget 测试与截图，未打包、未提交。

## 交付前审查：候选数据失败回滚

- 核心与 UI 各完成一次只读审查；UI 无阻塞问题。核心发现候选文件缺少恢复前快照与失败回滚，会在后续统计写入失败时遗失原始候选状态。
- 修复 run 1/3：在 ai_integration.dart 捕获和恢复名单加入 importedAdRuleCandidatesFileName；有原文件则恢复字节，无原文件则清理新建文件。正常恢复旧备份时缺候选则保留本地的语义不变。
- 两项真实 AppState 故障注入回归修复前均失败，修复后通过。Lead 独立执行专用回滚、phase9 备份、候选状态三文件共 60 项通过，验证字节、状态、内存视图与恢复快照清理。
- 全量验证使用干净源码副本，避免本地历史截图和忽略目录临时测试污染；构建目录与临时产物不入库。
- 最终交付前完整验证：干净源码副本 Flutter 11,539 项通过、56 项既有条件跳过（28m10s）；全量 dart analyze --fatal-infos 无问题；Python 契约 199 项完成、33 项按平台条件跳过，Phase 0 契约通过。日志位于 .local/validation-artifacts/beta-delivery/。

## PR #168 Windows CI 修复

- 首轮 Desktop CI 47512916846：Linux、Windows 0/1/3 与试验性 E2E 成功；Windows 2 仅有一个失败，events.json 记录候选损坏数据恢复测试的 tearDown 第 114 行抛 PathAccessException / errno 32，而不是业务断言失败。
- 单点修复 run 1/3：候选状态测试复用既有 support/temp_dirs.dart 的 deleteTempDirBestEffort，dispose 之后以仓库标准处理 Windows 临时文件占用；不修改产品代码、断言、用例数量与 CI 门禁。
- 本地三文件回归再次 60 项通过；修改文件静态分析、格式和 diff check 均通过。Windows 的最终结果由后续 PR 完整流水线验证。
