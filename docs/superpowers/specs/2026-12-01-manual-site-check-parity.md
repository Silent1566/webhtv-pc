# 手动站点体检全量能力设计

## 已明确的范围
用户要求补齐参考项目的手动体检功能。补齐核心首页/分类/详情/搜索和可选首集地址检查、快速/全量模式、可设置参数、分步报告和慢速标记、最近报告保存/清除、单站复检、范围筛选与可恢复的批量屏蔽。采用本仓现有桌面交互/持久化习惯，不复制 GPL 上游代码。

- 快速模式保留当前首页 + 最多两个适用分类，保持旧构造及调用语义。全量模式额外请求最多一条普通 leaf 详情、一次自定义关键词搜索；搜索不因首页或分类失败跳过，但searchable=false明确跳过不计失败。
- 全量可选 playCheck 默认off。type0/1/2先用纯PlaybackResolver分类，不因缺play endpoint误判；type3/4只检查实际play返回。合理parse/jx结果是待外部解析，不证明能播。无URL/坏数据如实失败，无样本/目录/未支持明确跳过。
- 不进入ParseService、sniffer、播放器、PlaybackBridge、不主动下载媒体内容。不能保证第三方Spider.play内部没有联网/session副作用，文案需说明。
- 每批100站；总并发可调1–2，本地执行仍需串行保护；每站总deadline最多30秒，步骤timeout可调3–30秒（默认10），剩余总预算优先。不把Future停止等待当作运行时已终止。本地调用超时/取消且无法确认底层退出后，本体检实例不得继续追加本地调用，显式跳过并说明需重建体检窗口；独立HTTP体检不受影响。此护栏不宣称全局强制终止或跨窗口物理串行。
- 非播放已实际执行阶段计分：至少1成功且miss<=1为健康；至少1成功但miss>1为有限；无成功为失效。未支持/取消/跳过不记为死站；播放检查不计健康分。显示准确步骤统计和慢速角标。
- 额外detail/search/play用request-local cancel；迟到完成不得写report/health。沿用可选runtime capability不破坏SiteRuntime旧合同。不关闭共享runtime/client，不强停共享host。
- play可能建立替换旧owner的proxy session。只允许诊断独占/原子租约、并精确释放自身资源；不能安全检查的运行时标记“跳过：避免影响在播会话”。绝不先抢占后恢复。
- 偏好仅本机保存（沿用全局偏好习惯），最近report按config record scope隔离；store白名单只存key/name/mode/时间/状态/计数/耗时，report不保存api/ext/cookie/原始错误/搜索词/episode/URL。options的用户搜索词可本地单独存。损坏/未知版本安全降级，原子落盘失败不破坏旧记录。
- scope为全部、所选、运行时可用、本地Spider；“运行时可用”不能文案冒充联网可用。已屏蔽站仍可手动检查。重跑一站保留其他站报告；清除报告需确认。
- 默认报告排序可按结论，支持名称/状态/步骤filter、慢速标记、单站复检。批量屏蔽只作用用户明确选择/确认的真实失效结果；不包含取消、超时、未支持或部分可用。使用现有AppState.setSiteBlocked与配置scope，不改写源配置、不删除Spider文件。回收/恢复以本地可恢复屏蔽入口实现，不永久删除；用户当前播放不被中断。

## 固定模块接缝
- site_self_check.dart导出SiteCheckMode{quick,full}、SiteCheckScope{all,selected,available,local}、SiteCheckOptions（mode/scope/concurrency/stepTimeout/searchKeyword/playCheck/slowThresholdMs，具defaults构造、copyWith与normalized）。保留SiteCheckStatus旧值；SiteCheckPhase追加detail/search/play，stage新增skipped状态。
- SiteSelfCheck constructor保留service/concurrency/siteTimeout，支持options；run支持本批options，reports保留merged结果，completed/total只统计本批；restoreReports用于hydrate recent report但不网络调用。可选options触发新行为，旧调用quick不变。
- 新services/site_self_check_store.dart导出SiteCheckStore(dataDirectory), load(scopeKey,currentSites), saveOptions(options), saveReport(scopeKey,reports), clearReport(scopeKey)；load结果SiteCheckStoredState.options/reports。Store统一原子队列且持久化error不伪装成功。
- SiteSelfCheckPanel保留原constructor并追加可选store/scopeKey/blockedSiteKeys/onSetBlocked；diagnostics_pages只装配state.paths.dataDir、state.siteListScopeKey、state.blockedSiteKeys和state.setSiteBlocked，不扩散至AppState和LAN-sync边界。
- runtime安全探针置于SiteService/optional diagnostic runtime capability；新report不得直接调用完整resolvePlayback。

## 原始证据与验收
依据docs/reference/opendsplayer-assessment.md第8节、本地site_self_check.dart、site_service.dart、spider_proxy_session.dart和可取消probe测试。55 passed/10 POSIX fixture skips为本轮fresh baseline。必须TDD red-green、定向service/store/panel/runtime回归、dart analyze、同场景before/after图；完整测试/Windows构建使用puro -e webhtv flutter；TEMP/TMP只在进程内指当前worktree .local/tmp-nuget。只处置ExecutablePath确实指本dev2输出的实例；保护其他worktree。禁止改现有LAN同步未提交改动、依赖升级、git commit/reset/stash/clean/merge/push。
