# 手动站点体检完整能力 — Lead 验收记录

## 范围与结果

用户要求补齐OpenDsPlayer参考项目中的手动体检能力。本轮按本仓既有Flutter桌面架构自实现，不复制上游GPL代码。功能实现与指定风险修复已接受，Windows Release已构建；未提交、未发布便携ZIP、未进行真实用户源起播验收。

### 后续日志缺口修正
用户已手动执行快速和全量体检，但旧实现只更新报告/健康统计，没有输出专用批次或阶段日志；不能据“日志未出现”推断用户没有执行。现已在共享应用LogService的INFO级补充`[self-check]`事件：batch_start/site_start/stage_start/stage_error/stage_end/site_end/batch_cancel/batch_end。run关联批次，mode区分快速/全量，phase/status/counts/elapsedMs可核对执行结果；失败仅输出类型、HTTP状态、可重试标志，不输出任意第三方错误正文。跳过原因用固定分类码。URL形态的站点key哈希化，不记录搜索词、片名、剧集目标、播放地址或凭据。读取/恢复旧报告不会伪造已执行事件。日志测试先RED6失败后GREEN6通过，增加错误类型断言也先RED后修复；最终回归116 passed，退出0；全应用analyze为No issues found。Windows重建退出0，app.so为2026-12-01T06:51:14.8601823Z、22,053,768字节，SHA-256=`DE9135693B51AF9A512497641A17F96E2936B6549CB5F44ADA9F90CCCBAC7D93`；13项运行文件齐全，生产日志源文件哈希与本次构建一致。证据位于`.local/site-check-logging/{final-green.log,final-analyze.log,windows-release-proof.json}`；本文下方旧app.so哈希仅对应日志修正前版本。只读用户最近报告确认14:24:58有1站全量报告：home/category/detail/search成功、play跳过、总评成功；该结果没有补写伪造旧日志。

- 默认快速模式保持首页/最多两个内容分类；全量模式补充单条普通详情和独立关键词搜索。
- 首集候选地址检查默认关闭，不运行外部解析器、嗅探/浏览器、播放器或媒体流请求；合理parse/jx只表示待解析。
- 可配置并发1–2、步骤3–30秒、慢速阈值、搜索词和范围；每站总预算30秒、每批100站。
- 最近报告按配置隔离保存，最多100站、UTF-8上限1MiB；不存源配置、凭据、原始错误或播放URL。支持筛选/排序、单站复检、确认清除。
- 内容真实失败才能由用户明确确认后批量屏蔽；可从已屏蔽区恢复，不修改原始源配置或删除Spider文件。

## 安全适配而非逐参数照搬

- 参考项目快速仅首页，本仓保留已有首页+分类行为；不放开到上游HTTP32并发。
- scope描述本机“运行时可用/本地Spider”，不声称联网可用。
- sidecar play探针私有supervisor/session，不抢现有owner；无法提供隔离合同的Cat HTTP play明确跳过。
- 本地调用取消/超时后没有可靠物理退出证明时，同体检实例不再追加本地调用，展示需重建体检窗口；HTTP不受影响。不强杀共享宿主，不宣称跨窗口物理串行。
- 回收/删除能力按本地可逆屏蔽和恢复实现；无永久删除或自动处置站点。

## 独立验证

| 检查 | 实测结果 | 证据（仓库根目录） |
|---|---|---|
| 最终12套体检/取消/报告/界面/健康页定向集成 | 158 passed / 10旧POSIXfixture skipped，exit0 | .local/site-check-lead/final-integration.log |
| 全应用analyze | No issues found，exit0（最终再跑） | .local/site-check-lead/delivery-analyze.log |
| 旧体检文案断言回归 | full_glass_settings 16 passed，exit0 | .local/site-check-lead/retry-full-glass.log |
| 原全套暴露的两处夹具失配修正 | 真实exporter/deny-send/CatVod整文件17 passed，exit0 | .local/site-check-gate/green-two-files.log |
| 最终完整并发套件 | 10,571 passed / 55 skipped，3项未完成，exit1（无断言失败） | .local/site-check-lead/full-suite-final.log |
| 未完成的同步服务套件串行复跑 | 30 passed，exit0 | .local/site-check-lead/final-sync-server-serial.log |
| 最终工作区diff空白检查 | git diff --check通过 | 现场工具输出 |
| Windows Release | exit0，101.7s | .local/site-check-lead/windows-release.log |

**验收边界：**完整并发运行不能记为全绿，即使相应套件串行全部通过。未再反复跑完整套件；本次定向功能验收和构建结果与全量并发边界分别记录。

## Windows构建产物

- 命令：在 apps/desktop-flutter 执行 puro -e webhtv flutter build windows --release；进程TEMP/TMP/NUGET_SCRATCH使用当前dev2/.local/tmp-nuget。
- 构建基线：098dbfb9a631abf969f5b5f7c91e3c4aa9cc4cd9 + 本轮未提交改动；该HEAD含会话外协作合入的LAN安全发送工作，未回退或改其生产安全策略。
- 入口：apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe。
- Dart载荷：data/app.so，22,053,768字节；2026-12-01T05:59:23.0161259Z。
- SHA-256：EB1E908F1E7E4B6465853B631C2A2C930D3C5486E16CD89F2D193C3F7CC97D83。
- 8个体检源码文件SHA与接受版本一致；13项程序/原生文件完整（含Flutter、mpv、MDK、WebView2、SQLite和自有native DLL）。证明：.local/site-check-lead/windows-release-proof.json。
- 这是工作区原始Release，不是独立便携包；sidecar/Node的完整复制发生于既有package_windows.ps1打包阶段。本轮未另外运行打包器，不冒充完整ZIP发布。
- beta工作区PID53540全程保留。没有启动真实用户站源或视频起播。

## 视觉与风险闭环

七个After场景1024/420宽、深浅主题在.local/site-check-after/；实施前新增core enum使旧UI无法编译，无可靠整体Before，After-only已如实说明。窄settings浮动label裁切有同场景Before/After和几何RED/GREEN，已修。

静态复核发现并修复：qualities-only返回、详情身份误取、最近报告>100、实际play健康记账、quick未支持误判、超大报告写出不可读、未确认取消债务、保存重试/reload覆盖。独立reviewer只针对原4项回归复核并确认resolved。无已知未路由的本次功能缺陷。

全套生成的无关截图已在.local/site-check-lead/generated-evidence*备份并恢复原字节；未改用户已有LAN生产模块、未提交或清理工作区。Session未记录子代理路由白名单，执行子代理使用会话默认继承。

## 结果可扫读性修订（用户截图反馈）

- 用户日志run1 full=3/4：首页/分类/详情成功，搜索空结果；run2 quick=2/2成功；run3两站分别4/4成功与0/2空结果。三个批次的playCheck=false，首集检查按设置跳过。运行时就绪、批次completed及容错success都不等于每个内容环节全通过或实际可播放。
- 本次只调整结果呈现，不修改探测逻辑、评分、日志、保存和屏蔽策略。折叠卡片展示全部阶段的语义状态条：就绪/通过、无结果、失败、超时、未检查、跳过/未启用和待解析；颜色复用AppSemanticColors，图标与文字共同表达状态。先前分类失败后又成功不被隐藏，显示“部分通过”。
- 3/4但总评success的报告明确显示“部分环节未通过”和具体问题（例如搜索无结果）；全部为空的报告显示“未取得内容”，不暗示网络失败。展开明细保留原因/耗时，只对有内容的阶段显示条数，不重复堆叠无意义的零计数。
- 44项相关界面/筛选/管理/布局与截图回归全部通过，全应用analyze无问题。新增状态条断言先4项RED后GREEN；重试用例因卡片增高，补足滚动动画等待并检查hitTestable，仍断言实际调用次数和不扩范围。
- Before/After采用相同数据、984×665及420×860、深浅主题，四组合存于.local/site-check-visibility/before和after；无真实站源请求。
- 本轮Windows构建exit0，载荷data/app.so=22,053,768字节，2026-12-01T11:11:34.803Z，SHA-256=65ff662020ab5c4ce402f37b11204737f471c84a5fbb9f0f14d275b89b8d5cca。UI源码哈希相符，体检日志源哈希未变，13项运行文件齐全。证据.local/site-check-visibility/windows-release-proof.json。
- 系统PowerShell别名失效后通过本机原生进程执行Puro；CMake批处理失败已用对照探针证明进程ComSpec需标准Windows分隔符，修正仅在本轮构建进程环境；构建使用显式lib/main.dart路径通过，不改系统设置或SDK。保留其他工作区实例。
