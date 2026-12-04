# wobuhui666/TV 对照与借鉴清单

- **性质**：配置/选源/季集、播放/跳过/预加载、多设备同步/时移/诊断的静态源码对照研究（只做分析，不改产品代码）。
- **固定基线**：
  - 本地仓库（`webhtv-pc`）：`a1a2ea98f31e38b8de73586999122070e119f26e`
  - 上游仓库（[wobuhui666/TV](https://github.com/wobuhui666/TV/tree/e780dc9507b38fd58929d4cbe40cf28d5ad2252b)）：`e780dc9507b38fd58929d4cbe40cf28d5ad2252b`（分支 `ui/apple-tv-redesign`）
- **许可协议与借鉴边界**：上游 [`LICENSE.md:1-5`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/LICENSE.md#L1-L5) 为 **GPLv3**（第三方组件另有各自许可）。直接复制或衍生分发须审查 GPLv3 及第三方许可条款；本文仅提议**协议契约、状态机、负例测试与安全边界**的借鉴，不搬运上游源码。
- **方法与局限**：
  - 本报告完全基于静态源码阅读、本地正则/文件检索完成，**未安装依赖、未运行构建或测试套件、未启动真实站源或外部服务**。
  - 现有性能基线（`docs/superpowers/evidence/2026-12-03-real-source-followup.md:5-22`）已将初始首帧（98.7–138.8ms）与 `runtime_ready` / `source callMs` 耗时分离，**不宣称借鉴上游即可解决当前卡顿**。
- **桌面迁移边界**（`PRODUCT.md:9-42, 78-84`、`README.md:57-69`）：
  - PC 端坚持桌面键鼠交互、配置/Spider 兼容、独立进程隔离、不内置资源或爬虫。
  - 上游为 Android TV / 手机双端架构（Exo/Media3 + MPV + Android `Activity`/`WindowManager` + `DexClassLoader`）；PC 端使用 **MPV（media_kit 嵌入渲染）+ MDK**，不提供 Exo/IJK 及 Android 原生窗口托管，不可照搬。

---

## 1. 总体判断与优先级汇总

| 优先级 | 主题 | 本地现状 | 上游核心增量 | 估算改动面 | 风险 |
|---|---|---|---|---|---|
| **P1** | 社区跳过（Skip）客户端防护与负例测试 | **部分**：已有三源并行、7 类片段位、LRU 缓存、`SkipPlan` 去重与手动优先 | 429 `Retry-After` 主机退避、分级 TTL、响应体上限、负例单测矩阵（TheIntroDB 字段校验需先核官方协议） | **小** | 低（须保留本地 7 类分段映射） |
| **P1–P2** | 下一集预加载 Seek 冷却与防抢占守卫 | **部分**：已有 `early`/`ending` 分批、速率余量、时长校验与 `seekTarget` 瞬时暂停 | Seek 后冷却窗口（上游参数 3s）与防超时任务立即抢占门控，缓解单连接/易 429 源拖动抢占 | **小–中** | 低（桌面参数需独立评估与实测） |
| **P2** | 综艺/日期集/发行版本（`airDate` + `variant` + `isApiSafe`） | **部分**：已有基础季集、大小/画质/字幕组聚合与 `_parts` 隔离 | `airDate` 与 `variant`（会员/加更/纯享/花絮）一等坐标分轨、`isApiSafe` 外部坐标守卫、无标签 `01/02` 禁跨源匹配 | **中** | 中（需防正则误伤带年份剧名，兼容 `episode_manual_match`） |
| **P2** | WebDAV 多设备条件同步（ETag CAS + Journal） | **局部等价于 LAN**：本地备份是 ZIP 换库；LAN 已有 LWW 与墓碑，但缺异步云端 CAS | 强制 HTTPS/禁 URL 凭据/不跟重定向、强 ETag `If-Match` + `MOVE Overwrite: F` 原子首次创建、先写 `journal` 再联网 | **中** | 中（严禁凭据入普通备份/日志/广播；部分服务缺强 ETag 需拒绝） |
| **P2** | 直播移动时间窗时移（`TimeshiftWindow`） | **部分**：`live_catchup.dart` 仅覆盖基于 EPG 起止时间的静态回看 URL 拼接 | 零基控制轴与 Provider Epoch 映射、单飞可取消 + 256KB 上限、失败回滚 `epochOffset` 且不中断当前直播流 | **中** | 中（连续拖拽未取消旧请求易错乱） |
| **P2–P3** | 跨源同集「混季保守不猜」与「分辨率消歧（可选）」 | **保守安全**：`playback_line_match.dart` 遇多候选直接 `skipped`；`navigation_source_quality` 有混季守卫 | 将「混季禁补 S01」负例下沉到跨线路匹配；同 `edition` 仅分辨率差异自动择优作为待产品确认的可选策略 | **中** | 中（未经产品确认自动选高分辨率可能改变用户预期） |
| **P3** | 搜索取消的「跨批次全局并发槽位上限」 | **已有完善取消**：已有 `runId` 丢弃、`RequestCancellation` 与 IPC `$/cancelRequest` 强杀 | `BoundedSearchBatch` 跨批次全局共享槽位预算，防连续取消重搜时慢源短暂堆积（需慢请求 fixture 实测证实收益） | **中** | 低–中（慢源长期占槽可能短暂降并发） |
| **P3** | 诊断归档配额与 LAN 短时鉴权边界 | **已有核心**：`LogService` 已有写前脱敏与目录导出，`site_self_check_store` 仅存摘要 | 固定配额打包（<=3MB / <=3 份）、符号链接逃逸校验；若开放 LAN 下载则强校验私网 IP（不信代理头）+ 10m TTL | **小** | 低（不信任 `X-Forwarded-For`） |
| **P3–P4** | Syncplay 协议级“一起看”播放时钟同步 | **无**：本地检索未见 Syncplay 实现 | CRLF JSON 帧、STARTTLS 强制不降级、`Gate` 防缓冲重对齐、`EchoGuard` 2500ms 防回声、`>=2.5s` seek 与 `0.97x/1.03x` 调速 | **中–大** | 中（严禁硬编码公共服务或存明文密码；不同片源剪辑会漂移） |
| **P4** | Spider `action` 桌面声明式交互 / 追更账号协调器 | **预留/局部**：`SpiderMethod.action` 已预留；追更仅有本地+TMDB 与公开 Bangumi 查询 | 声明式 JSON 驱动的安全表单交互（不移植 Android 窗口托管）；Bangumi/Trakt 账号同步的 `FAILED` 隔离重试与 401 快照保留 | **中–大** | 中（`action` 非标格式需严格 Schema 校验） |
| **待证 / 不建议** | MPV VO 降级 / Exo PCM 字幕 / 外部字幕守卫 | **差异/已有**：PC 用 `media_kit` 嵌入渲染；已有 `WindowsAudioCapture` 与 ZIP 32MB/64MB 守卫 | Android `gpu-next->gpu` 未验证桌面嵌入渲染可移植性；Exo `BaseAudioProcessor` 不可搬到 PC MPV/MDK；ZIP 守卫本地已具备 | **N/A** | 高（误套 Exo PCM 或盲目切 `vo` 会破坏同步或黑屏） |

---

## 2. 分域详细对照与证据

### 2.1 选源、季集身份与 Spider 扩展域

#### （1）综艺 / 日期集 / 发行版本（`airDate` + `variant` + `isApiSafe`）与无标签占位隔离
- **上游**：[`EpisodeLabel.java:14-105`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/source/EpisodeLabel.java#L14-L105)、[`EpisodeLabelParser.java:40-44, 87-110, 194-201`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/source/EpisodeLabelParser.java#L40-L44)、[`EpisodeNavigator.java:29-38, 137-217`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/source/EpisodeNavigator.java#L29-L38)、[`docs/episode-matching.md:7-39`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/docs/episode-matching.md#L7-L39)。
  - 将 `airDate`（ISO 日期，屏蔽目录路径日期以免误认）、`variant`（`member` 会员版、`extra` 加更版、`pure` 纯享版、`behind` 幕后/未播/花絮）、`issue`（第 N 期）与 `isSpecial`/`isPreview`/`ambiguous` 拆为独立语义字段；通过 `isApiSafe()` 拦截带 `part`、`preview`、`airDate`、`variant` 或非 S00 特别篇的条目直接映射为 TMDB/Logvar 单集坐标；无标签生成的 `01, 02…` 仅允许同 URL 匹配。
- **本地**：`apps/desktop-flutter/lib/core/episode_aggregation.dart:8-17, 171-184, 322-400`、`apps/desktop-flutter/lib/core/playback_line_match.dart:49-94`、`apps/desktop-flutter/lib/core/tmdb_title.dart:55-64`。
  - 已具备基础季集解析、文件大小/画质/字幕组版本聚合与 `_parts`（上下篇）隔离，但本次检索未见 `airDate` 作为一等身份坐标的提取与轨道推进，也未见对综艺 `variant` 的独立分轨与 `isApiSafe` 外部请求拦截。
- **真正差量与建议**：在共享季集身份层评估扩展 `airDate` + `variant` 结构化字段及 `isApiSafe` 守卫，防止综艺多版本在自动换线/上下集导航/弹幕与社区跳过请求中串轨或误绑 TMDB 单集（估算改动面中，需兼容 `episode_manual_match.dart`）。

#### （2）跨源同集切换的「混季保守不猜」与「分辨率唯一消歧（可选策略）」
- **上游**：[`SmartSourceSelector.java:71-152`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/source/SmartSourceSelector.java#L71-L152)。
  - `findEpisode` 在同集命中多个版本且分数相同时不按列表下标兜底；作为可选策略支持「去除分辨率标签后的 `edition` 完全一致且各候选具备明确无冲突分辨率标签时自动选最高分辨率」，否则返回 `null` 交由用户选择；`implicitEpisodeSeason` 在目录存在任何显式季号标签时，禁止对裸集号脑补第一季。
- **本地**：`apps/desktop-flutter/lib/core/playback_line_match.dart:66-93`、`apps/desktop-flutter/lib/core/navigation_source_quality.dart:43-55`、`apps/desktop-flutter/lib/core/episode_aggregation.dart:260-287`。
  - `playback_line_match.dart:88-92` 遇到多条同集号候选直接 `skipped` 放弃恢复（保守安全）；`navigation_source_quality.dart:50-55` 已实现 `canInferMissingSeason` 守卫，但尚未下沉为跨线路/跨站集号匹配的负例约束。
- **真正差量与建议**：将「混季无可靠证据保守不猜」下沉为跨线路/跨站负例单测；「同 `edition` 仅分辨率差异自动择优」作为待产品确认的可选策略候选。

#### （3）搜索取消的「跨批次全局并发槽位预算」
- **上游**：[`BoundedSearchBatch.java:16-146`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/model/BoundedSearchBatch.java#L16-L146)、[`ViewModelSearchRunner.java:17-46`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/model/ViewModelSearchRunner.java#L17-L46)。
  - 使用全局共享的固定 6 槽位并发预算，旧批次被取消时仍在阻塞中的 Spider 线程继续占用槽位直到返回，防止连续重搜时后台残留请求堆积。
- **本地**：`apps/desktop-flutter/lib/state/app_state.dart:7740, 7897-7945, 7947-7970`、`apps/desktop-flutter/lib/state/search_state.dart:87-140`、`apps/desktop-flutter/lib/services/spider_process.dart:1131`。
  - 已具备 `SearchBatchOutcome.cancelled`、`runId` 代际防晚到投递、`RequestCancellation` 及 IPC `$/cancelRequest` 宽限强杀兜底；但 `app_state.dart:7906-7909` 按每次搜索独立生成 `worker()`。
- **真正差量与建议**：列为**候选增强**，需先通过慢请求连续取消重搜 fixture 实测证实收益，再决定是否在调度层引入跨批次全局槽位上限。

#### （4）Spider `action` 扩展交互协议（桌面声明式受限子集）
- **上游**：[`docs/SPIDER.md:301-314`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/docs/SPIDER.md#L301-L314)、[`SourceActionUi.kt:27-140`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/ui/dialog/SourceActionUi.kt#L27-L140)。
- **本地**：`packages/spider-abi/schema/manifest.schema.json:16`、`apps/desktop-flutter/lib/core/ipc_protocol.dart:52, 267` 已预留 `SpiderMethod.action`，但 `spider_router.dart` 未见路由实现与表单 UI。
- **桌面迁移边界**：上游 `SourceActionUi` 通过 `Activity`/`WindowManager` 托管 Android 原生弹窗，不适用于 PC 进程隔离架构（`PRODUCT.md:83`）。若需支持登录/Token 刷新站源，应基于 `SpiderMethod.action` 设计**声明式 JSON 数据契约驱动**的安全桌面表单，不移植窗口托管模式。

---

### 2.2 播放、社区跳过、预加载与字幕域

#### （1）社区跳过（Skip）的客户端防护与负例测试矩阵
- **上游**：[`CommunitySkipApi.java:31-227`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/skip/CommunitySkipApi.java#L31-L227)、[`CommunitySkipParser.java:19-160`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/skip/CommunitySkipParser.java#L19-L160)、[`CommunitySkipParserTest.java:30-93`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/test/java/com/fongmi/android/tv/player/skip/CommunitySkipParserTest.java#L30-L93)。
  - 上游客户端采用 429 `Retry-After`（30s–300s）主机退避、分级 TTL（有结果 6h / 确定空结果 5m / 失败 30s）、`512 * 1024` 字节响应体上限；对 TheIntroDB 传 `merge_unknown=false` 并校验 `tvdb_id`/`group_duration_ms`；测试覆盖「缺字段 vs 显式 `null`」「低置信度 `<0.7` 拒绝」「重叠段双双丢弃」等负例。
- **本地**：`apps/desktop-flutter/lib/services/intro_skip/registry.dart:18-179`、`theintrodb_provider.dart:44-89`、`apps/desktop-flutter/lib/core/skip_plan.dart:19-120, 340-434`。
  - 本地已支持三源并行、**7 类片段位**（高于上游 2 类）、LRU 缓存（容量 128）与手动优先；但本次检索未见 TTL 过期、429 退避与响应体字节上限（`HttpApiClient` 默认 16MB 仅用于通用 API，`lookupIntroSkip` 默认 `http.Client()`）。
- **真正差量与建议（P1）**：在 `registry.dart` 补充可配置的 429 退避、TTL 与响应体上限，并将 `CommunitySkipParserTest` 负例矩阵移植到 `test/intro_skip_providers_test.dart`（须保留本地 7 类片段映射）。TheIntroDB 的 `merge_unknown`/`group_duration_ms` 校验需先核对官方协议后再决定是否收紧（另一客户端的严格拒绝不等于规范）。

#### （2）下一集预加载的 Seek 冷却与防抢占守卫
- **上游**：[`PreloadCoordinator.java:15-95`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/exo/PreloadCoordinator.java#L15-L95)、[`PreloadBudget.java:4-75`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/exo/PreloadBudget.java#L4-L75)。
  - 采用其自身参数：`SEEK_COOLDOWN_MS = 3_000`（seek 冷却窗口）、`MIN_FREE_BYTES = 128 MiB` 磁盘余量、低内存守卫，以及单任务防超时抢占。
- **本地**：`apps/desktop-flutter/lib/core/episode_preload.dart:7-116`、`apps/desktop-flutter/lib/ui/player_episode_preload.dart:83-109`、`apps/desktop-flutter/lib/core/mpv_start_option.dart:13-16`。
  - 本地已有 `early`/`ending` 分批、速率余量（`15000 * speed`）、`preloadedStartFits` 时长校验及 `seekTarget != null` 瞬时暂停，但未见 seek 结束后的冷却窗口。
- **真正差量与建议（P1–P2）**：结合 `mpv_start_option.dart:13-16` 注释所述的单连接/429 源码风险背景，在 `episode_preload.dart` 增加纯判定层 `seekCooldownUntil` 时间戳门控，后续通过桌面 fixture 测量实际收益（参数独立评估，不必照搬 3s/128MiB）。

#### （3）架构差异与未验证可移植项（防误搬）
- **MPV 视频输出（VO）恢复（待证，低优先级）**：上游 [`MpvVideoOutputRecovery.java:6-44`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/mpv/MpvVideoOutputRecovery.java#L6-L44) 针对 Android surface 的 `gpu-next`→`gpu` 降级状态机；PC 端通过 `media_kit` 的 `VideoController`（`player_controller.dart:223`、`mdk_video.dart:7`）走嵌入纹理/render API 输出，**未验证可移植性**，未核实插件实际输出模式前不建议照搬切换 `vo`。
- **Exo/Android PCM 与 PC 独立音频链路**：上游 [`PcmTapAudioProcessor.java:12-56`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/ai/subtitle/PcmTapAudioProcessor.java#L12-L56) 强依赖 Exo `BaseAudioProcessor`；本地已独立实现 `WindowsAudioCapture` + `MediaPcmReadScheduler`（`windows_audio_capture.dart:21-60`），不可将 Exo 路径套用到 PC MPV/MDK。
- **外部字幕安全边界**：本地 `subtitle_asset_store.dart:35-177` 已具备 ZIP 路径穿越、单条目 32MB/总量 64MB、无字幕显式失败守卫；上游 [`SubtitleArchive.java:7-20`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/utils/SubtitleArchive.java#L7-L20) 仅提供后缀白名单（RAR/JNI 未全面比较）。

---

### 2.3 多设备同步、直播时移、追更与诊断域

#### （1）核心等价性澄清（不夸大）
- **本地备份 ≠ WebDAV 逐记录同步**：`backup_service.dart:84-165`（本地 ZIP 打包）与 `app_state.dart:4730-4781`（原子换库恢复）无云端传输或逐记录合并；在 `apps/desktop-flutter/lib` 检索 `webdav|云备份|cloudbackup` 无命中。
- **局域网同步已有 LWW 与墓碑**：`android_sync.dart:438-469`、`realtime_sync.dart:1445-1540`、`sync_state.dart:2091-2127` 已实现 `updatedAt` LWW 与 `deletedAtByMatchKey` 防复活墓碑，`lan_sync_transport.dart:70-119` 走局域网 TLS 指纹直连；缺的是异步云端条件 CAS 与持久化 `journal`。
- **播放时钟同步为纯缺口**：在 `lib/{core,services,state}` 及 `test` 检索 `Syncplay|syncplay|一起看` 无功能实现命中。

#### （2）WebDAV 多设备条件同步（ETag CAS + 原子首次创建 + 持久化 Journal）
- **上游**：[`docs/webdav-sync.md:3-24`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/docs/webdav-sync.md#L3-L24)、[`WebDavTransport.java:27-141`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/sync/WebDavTransport.java#L27-L141)、[`SyncCoordinator.java:46-65`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/sync/SyncCoordinator.java#L46-L65)、[`WebDavSyncStore.java:119-147`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/sync/WebDavSyncStore.java#L119-L147)、[`SyncMergerTest.java:22-110`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/test/java/com/fongmi/android/tv/sync/SyncMergerTest.java#L22-L110)。
- **增量与安全边界（P2）**：强制 HTTPS、禁止 URL 凭据、不跟随重定向；使用强 ETag `If-Match`（兼容裸 ETag、拒绝弱 ETag）与临时文件 `MOVE Overwrite: F` 原子首次创建；先写本地 `journal` 再执行网络 I/O；事务内逐行指纹比对保护播放中并发写入；凭据严禁写入同步文档、普通备份、日志或广播。

#### （3）直播移动时间窗时移（`TimeshiftWindow` + 可取消 Resolver）
- **上游**：[`TimeshiftWindow.java:6-32`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/TimeshiftWindow.java#L6-L32)、[`TimeshiftRequest.java:19-102`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/TimeshiftRequest.java#L19-L102)、[`TimeshiftPlayback.java:170-246`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/player/TimeshiftPlayback.java#L170-L246)。
- **本地**：`apps/desktop-flutter/lib/core/live_catchup.dart:13-57, 135-176` 仅覆盖基于 EPG 起止时间的静态回看 URL 拼接。
- **增量与建议（P2）**：若需支持动态时移源，可借鉴零基控制轴与 Provider Epoch 双向换算（`seekTime >= duration` 返回 `0` 回直播边缘）、单飞可取消 + 256KB 响应体硬上限、解析失败或 `hasMsg` 时回滚 `epochOffset` 且不中断当前直播流。

#### （4）诊断归档配额与局域网短时鉴权边界
- **上游**：[`DiagnosticShareArchive.java:12-102`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/diagnostics/DiagnosticShareArchive.java#L12-L102)、[`DiagnosticDownloadGrant.java:9-40`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/diagnostics/DiagnosticDownloadGrant.java#L9-L40)、[`DiagnosticManager.java:109-150`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/diagnostics/DiagnosticManager.java#L109-L150)。
- **本地**：`log_service.dart:186-225, 283-334` 与 `playback_diagnostics.dart:8-11, 286-306` 已实现写前脱敏与目录导出。
- **增量与建议（P3）**：为诊断导出补充 3MB 上限、最多 3 份配额与符号链接逃逸校验；若开放局域网扫码下载，须强制回环/私网 IP 校验（不信任代理头）+ 10 分钟 TTL + 常量时间 token 比对。

#### （5）Syncplay“一起看”与多源账号追更协调器（中–大成本，按产品需求立项）
- **Syncplay 一起看**：[`SyncplaySynchronizer.java:20-68`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/syncplay/SyncplaySynchronizer.java#L20-L68)、[`SyncplayEchoGuard.java:4-45`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/syncplay/SyncplayEchoGuard.java#L4-L45)。填补桌面实时时钟同步空白；严禁硬编码公共服务器或明文保存密码，仅公布归一化片名/时长。
- **追更账号协调器**：[`CalendarFollowCoordinator.kt:9-76, 104-154`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/calendar/CalendarFollowCoordinator.kt#L9-L76)、[`AccountCalendarLoader.kt:44-119`](https://github.com/wobuhui666/TV/blob/e780dc9507b38fd58929d4cbe40cf28d5ad2252b/app/src/main/java/com/fongmi/android/tv/calendar/AccountCalendarLoader.kt#L44-L119)。本地已有基于站点+TMDB 的追更日历与公开 Bangumi 查询（`following_service.dart`、`bangumi_service.dart`）；仅当产品明确引入 Bangumi/Trakt 账号同步时，可借鉴其单目标 `FAILED` 隔离重试与 401 快照保留机制。

---

## 3. 确认本地已有（不再重复借鉴）
- **导航后台选源与完整度优选**：`navigation_playback_target.dart` + `navigation_source_quality.dart` + `navigation_playback_state.dart`。
- **同列表多版本聚合与上下集版本延续**：`episode_aggregation.dart` + `episode_manual_match.dart`。
- **IPC 搜索请求取消与晚到丢弃**：`ipc_protocol.dart`（`$/cancelRequest`）+ `spider_process.dart` + `search_state.dart`（`runId`）。
- **PC 实时语音字幕音频捕获**：`WindowsAudioCapture` + `MediaPcmReadScheduler` + `SherpaSpeechEngine`。
- **外部字幕 ZIP 安全守卫**：`subtitle_asset_store.dart`（路径穿越、32MB/64MB 上限、编码探测）。
- **局域网同步 LWW 与删除标记**：`android_sync.dart` + `realtime_sync.dart` + `sync_state.dart`。
