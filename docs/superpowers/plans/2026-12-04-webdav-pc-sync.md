# WebHTV-PC WebDAV 同步 Implementation Plan

> **For agentic workers:** use subagent-driven-development; dispatcher briefs are the task contracts. No commits unless requested.

**Goal:** WebHTV-PC 多设备观看进度与收藏同步，手动按钮 + 可选自动开关（默认关闭）。
**Architecture:** 独立 PC 文档 + HTTPS 条件写入 + 持久化 journal + SQLite 乐观并发回写。三个不重叠写边界并行，Lead统一验收。
**Tech Stack:** Flutter/Dart, sqlite3, dart:io HTTP, flutter_secure_storage（不可用明确失败，不降级明文）。
**Spec:** 本文件已定范围与契约及本轮用户确认；不依赖上游安卓格式。

## 已定范围与契约
- 用户已定：仅WebHTV-PC互通；手动+可选自动，自动默认关闭。
- 默认自动策略：应用前台15分钟周期；启动/回前台最多补一次且60秒节流；失败不立即循环；关开关、退出、换配置后停止旧任务。无后台常驻服务。
- PC文件名 `webhtv-pc-sync-v1.json`；固定格式标识及版本；拒绝安卓/配置/未知文档，不覆盖。
- 仅观看进度、收藏、删除墓碑；不上传站源配置、WebDAV账号密码、请求头或播放器设置。
- 历史必须来源隔离，不能复用缺sourceKey的Android matchKey合并全部来源。云端来源使用稳定摘要，只有本机可靠映射的来源可落库，其余保留远端与日志不误删。
- journal和凭据绑定endpoint+account+本地profile；修改服务器不得携带旧墓碑或旧密码；坏journal明确失败，不当空文件。
- settings.json顶层独立webdav段，不放会被SyncState重写的sync子段。凭据不进设置、普通备份、日志。
- 保持调用接口 WebDavSyncCoordinator.sync({required store,required journalStore,required remote,int? nowMs})，允许新增可选isCancelled回调；StorageWebDavSyncStore(AppDatabase)；FileWebDavSyncJournalStore(File)；结果.after.history/.favorites有length。
- transport接口 WebDavRemote.get()/put(document,fetched)，conflict返回false；HttpWebDavTransport({required endpointUrl,required username,required password,...})、normalizeEndpoint(String)、close()不变。内部模型由Task1调整，调用者不猜字段。

## Task 1: PC模型与日志/SQLite（data最终run3/3；HTTP/集成最终run2/3）
Boundary: core/webdav_sync.dart, services/webdav_sync_service.dart, services/storage.dart, test/webdav_sync_test.dart + 新webdav_store_test.dart/webdav_engine_test.dart/webdav_journal_test.dart。
- [x] RED: 两source同site/vod不互盖；原始主键删除；回写期新进度/删除保留；坏journal阻止联网；首次空设备不删远端。
- [x] GREEN: PC专用模型、严格编解码、确定性合并、重试不改删除时间、事务精确落库与元数据保留。
- [x] VERIFY: 域测试+phase5_sync_storage_test.dart/phase5_android_sync_test.dart。

## Task 2: HTTPS/CAS传输（data最终run3/3；HTTP/集成最终run2/3）
Boundary: services/webdav_transport.dart + 新test/webdav_transport_test.dart；不能改Task1模型/测试。
- [x] RED: 不跟重定向/不泄凭据；URL/弱ETag/坏文档拒绝；412/409；首次竞争；慢流/超限中断。
- [x] GREEN: 总预算、资源释放、收发大小上限、安全临时创建/校验/MOVE F；永不无条件覆盖目标。
- [x] VERIFY: 回环/注入HTTP测试，不用真实账户。

## Task 3: 凭据/自动调度/设置入口（data最终run3/3；HTTP/集成最终run2/3）
Boundary: state/webdav_sync_state.dart, state/app_state.dart, services/settings_file.dart, ui/app.dart, ui/config_pages.dart, 新ui/webdav_sync_section.dart/测试，pubspec.yaml/lock，generated plugin文件、必要桌面CI打包依赖。
- [x] RED: 默认零自动请求；手动；开关/前台/周期/节流；单飞；关闭/退出取消晚到；跨host不借密码与日志；保存失败；与LAN设置互不覆盖。
- [x] GREEN: 系统安全存储/清除，地址账户隔离，AppState启动/dispose，设置入口与历史收藏刷新。
- [x] VERIFY: 新state/credential/widget测试+既有同步UI，依赖获取及Linux构建检查，明确Windows未验证。

## Lead acceptance（run 1/1）
- [x] 读全部最终diff，逐条验收。
- [x] 运行新WebDAV/SQLite/既有同步回归/analyze，检查依赖、构建及diff。
- [x] 新增UI沿用样式，不重排；After截图检查（新增UI无Before要求）。
- [x] 文档说明文件地址、两PC相同文件、默认自动关闭/前台周期、错误提示、安卓不兼容、keyring失败处理。

## 执行约定
每brief最多3 runs；命令和测试不限；文件数按brief。保留已有episode/skip改动；禁止reset/clean/commit/共享tmp清理。Flutter用根.tools/flutter/bin/flutter；每任务独立.tmp-test；日志落.local只输出尾部。报告status+diff+RED/GREEN和测试证据；接口外变更hand_back。

## 接口冻结记录
- HTTP任务已确认：transport.cancel()真正中止网络，close()同时取消；取消码统一SYNC_CANCELLED。
- Coordinator.isCancelled在网络await后和SQLite apply前检查；取消不报成功，不结算旧指纹，保留已写journal。
- 自动开关、dispose、配置/账户/数据库变更提升代际并取消旧transport；新的配置不接收旧任务错误。
- Task3 Boundary增补：ui/diagnostics_pages.dart 仅加独立WebDAV导航；tests/test_ci_apt_budget.py仅同步新增libsecret依赖，保留原有Acquire和5min预算断言。仓库文件cap26，run1/3。
## Linux 自动同步钥匙串策略（用户已确认）
- 用户已选择「先采用安全的会话解锁方式」：Linux 版每次重启后先由用户手动点一次「立即同步」（或重新保存凭据）在内存中解锁，之后本会话自动同步复用内存凭据。
- 自动同步路径在未解锁前绝不调用插件 `read()`，避免突然弹出系统解锁框及 TOCTOU 竞态；不降级明文，不引入额外原生 FFI 绑定。
- UI 明确提示「点击立即同步解锁后恢复自动」。Windows 不受此限制。
## 来源与单集身份（依据本机 Android 现行标准）
- `PlaybackRecord.java:50-60`：远端 `episodeId` 是 `SHA256(episodeUrl)`，原始签名播放地址绝不出端。PC WebDAV 同步同一隐私机制；摘要在已为64位SHA时保持幂等，避免跨设备“摘要二次哈希”产生重复身份。
- `PlaybackConfigIdentity.keyForUrl` 以配置地址作稳定来源身份；PC 云文档仅放配置来源摘要并通过本机 config 映射，保留source-scoped删除墓碑与deletedAt单调语义。
- PC已有 `phase7_resume_target_match_test.dart:117-140` 覆盖与安卓相同的 episode URL SHA-256 在本地续播匹配；保持该兼容语义。

## Lead 验收记录（2026-12-04）

### 执行与问题路由
- Data：run1基础实现；run2摘要修订被停止后clean hand_back（不记失败）；run3恢复重复拼接并完成raw→hash→raw去重及来源墓碑，90项域回归。run3后Lead新增空单集地址文档/journal往返RED，定位decode拒空；按R8仅修该校验一行，原始URL仍拒绝。
- HTTP：run1返回14项；Lead追加pending openUrl取消探针失败，run2以abortSignal竞速连接等待并中止晚到请求；Lead复验16正式项+1探针全部通过。
- Integration：run1因外部core编译失败hand_back（不记失败）；run2修系统凭据删除失败后无法重试的缺陷，持久化pendingClear/备用停用标记并提供重试入口。
- 早期共享文件编辑期间的编译失败不作为最终证据；旧phase5测试的SIGTERM来自工具时限，改背景执行完整复跑通过。
- 本机缺libsecret开发文件：仅将发行版包解压到现有.local/linux-build/sysroot，未sudo/系统安装；真实Linux Release构建通过，最后一行兼容性修复后再重建。

### 验证凭证
- `.local/webdav-lead/final-regression.log`：首次组合240项通过（修空地址前）。
- `.local/webdav-lead/final-data-regression.log`：空地址修复后137项通过。
- `.local/webdav-lead/analyze-final2.log`：16个相关文件dart analyze --fatal-infos无问题；`.local/webdav-lead/format-final.log` 11文件0改动。
- `.local/webdav-lead/ci-budget-final.log`：7项通过；`linux-packaging-final2.log`：81项，OK，1跳过。
- `.local/webdav-integration/webdav-{dark,light}-after.png`：同场景1000×980新增UI，Lead已查看；只加新页面/入口，不重排旧UI，无可靠Before且新增项不要求Before。
- 最终全集重跑 `.local/webdav-lead/final-combined.log`：241项通过，exit0；最终Release `.local/webdav-lead/linux-build-final.log`：Built build/linux/x64/release/bundle/webhtv_pc，exit0。

### 明确未验证
真实WebDAV厂商账户、系统keyring交互式弹框；Windows/macOS原生运行。没有复制上游GPL实现代码，仅借鉴协议思想与边界。未提交git commit。
### 最终结论
通过Lead验收；任务仅改工作区，未提交。使用文档 `docs/webdav-pc-sync.md`。已注意并处理：原始单集URL泄漏、摘要/原URL重复身份、空单集往返失败、连接建立阶段取消不及时、清除凭据失败无法重试、Linux开发依赖缺失。无未路由的已知缺陷。
