# WebDAV 可选同步范围 Implementation Plan

> **For agentic workers:** use subagent-driven-development; this plan and each explicit brief freeze file ownership. No commits unless requested.

**Goal:** 将固定历史/收藏扩为用户可勾选的历史、收藏、订阅地址、安全偏好四类。
**Architecture:** 纯模型/合并与SQLite同组；状态/选择UI同组；安全偏好与订阅使用接线同组。共享接口下述冻结，所有测试使用受控服务。
**Tech Stack:** 现有Flutter/Dart/SQLite；不新增依赖。
**Spec:** 本轮用户“开始吧”接受前述推荐四类；安卓版e780dc9 docs/webdav-sync.md:5-14。

## 已定与完成标准
- 四勾选：history/favorites默认true，subscriptions/preferences默认false。旧settings无字段沿用此默认。手动/自动使用同一份已保存selection。全不选不访问keyring/网络/journal、不应用远端。
- 未选类别不捕获本地变更、不应用远端和墓碑、不结算该类journal；CAS写回保留最新GET的未选类别原值，绝不能覆盖成空或拿旧journal替代。重新开启保留待同步修改及原删除时间。
- 订阅仅HTTP(S)安全可移植地址和名称，拒嵌入账号密码、敏感query、fragment、代理/桥接/本地file路径及localhost/loopback；不复制站源JSON/脚本/凭据。只新增/更新，不传播订阅删除、不切active。新记录json空且contentType=webdav-subscription。点击该条时先用现有refresh从源拉取成功后才激活，失败保持原active与播放器。同步本身不主动fetch订阅URL。
- 偏好严格三字段：DanmakuStyle.enabled/textScale(0.5..2.5)/opacity(0.1..1)。不传弹幕API源/播放器/代理/账号。逐记录时间和指纹保护本地并发；未显式设置的默认值不抢远端。其他弹幕显示参数保留且不被普通UI写盘回滚。
- 新云文档schema=2，decoder接受旧v1并初始化新增空段；v2标记使旧客户端拒读而不是抹掉新类别。保留现有文件路径webhtv-pc-sync-v1.json（路径不是schema）；所有使用同一文件的PC须升级以读取v2。journal兼容v1升级。未知未来schema拒绝，不无声丢字段。
- 既有TLS、强ETag、取消、默认关闭auto、Linux手动会话解锁、单集地址摘要规则不变。

## 冻结接口（只加参数，不破旧测试桩）
### core/webdav_sync.dart（Task A）
- WebDavSyncSelection({bool history=true,bool favorites=true,bool subscriptions=false,bool preferences=false}); fields同名；bool get any；copyWith四可选bool；toJson；factory fromJson(Object?)。
- WebDavSubscriptionItem({required String url, required String name, required int updatedAt}); final fields、matchKey、sourceDigest getter（与LocalSourceKey.of(url)匹配）。
- WebDavPreferences({required bool enabled,required double textScale,required double opacity,required int updatedAt}); final fields。以null表示从未显式设置，而不是带当前时间的默认值。
- const webDavSubscriptionContentType = 'webdav-subscription'。
- Document增加Map<String,WebDavSubscriptionItem> subscriptions默认空和WebDavPreferences? preferences；Snapshot增加List<WebDavSubscriptionItem> subscriptions默认空和WebDavPreferences? preferences。Result.after原字段不变。
- Engine的捕获/合并/结算增加可选 selection；Journal增加必要观察基线/时间信息且兼容旧。
### services/webdav_sync_service.dart（Task A）
- WebDavSyncCoordinator.sync保留参数，增加WebDavSyncSelection selection=const WebDavSyncSelection()。
- StorageWebDavSyncStore(AppDatabase,{WebDavSyncSelection selection=const WebDavSyncSelection(),WebDavPreferencesStore? preferencesStore})。
- abstract interface WebDavPreferencesStore { Future<WebDavPreferences?> snapshot(); Future<bool> apply(WebDavPreferences incoming, WebDavPreferences? before); } 返回true才结算；false代表并发跳过。
- WebDavSyncStore.snapshot/apply签名不变；未选范围绝不能在store.apply中改写。
### services/webdav_preferences_store.dart（Task C）
- UiWebDavPreferencesStore(UiPreferencesStore) implements WebDavPreferencesStore。持久化端到端使用真实UiPreferencesStore，原子接受时校验当前三字段与before。
### state/webdav_sync_state.dart（Task B）
- WebDavSyncConfiguration新增selection，构造默认上值、序列化/复制/clear所有路径保留。
- WebDavSyncState构造新增 WebDavPreferencesStore? Function()? preferencesStore，运行时取当前adapter传给StorageWebDavSyncStore。saveConfiguration新增WebDavSyncSelection? selection参数；无参保留当前。
- getter hasSelectedData/canSync需让全不选不联网但保存与clear按钮可用；保存成功之前UI改范围不作用已存scope。取消/不选后停auto timer；忙时范围编辑禁止。
### AppState（Task C）
- 构造WebDavSyncState传preferencesStore: () => _uiPreferences==null?null:UiWebDavPreferencesStore(_uiPreferences!)。onSynced刷新_configs快照/notify，但不激活、不重建播放器。
- activateConfigRecord在改变active之前识别webdav-subscription且json为空，先refreshConfigRecord原地取配置，再按原guard验证并激活。配置列表提示“仅同步地址，点击加载”。

## 任务书与测试
### A 模型、选择过滤与订阅落库（run 1/3）
Boundary core/webdav_sync.dart, services/webdav_sync_service.dart, services/storage.dart, test/webdav_sync_test.dart, test/webdav_store_test.dart, 新test/webdav_selection_test.dart, test/webdav_subscriptions_test.dart（7文件上限）。
- [x] RED/GREEN：每类单选/全不选；disabled历史/收藏墓碑不落库且远端完整；失败journal→关闭→重开不丢待同步变更；两PC分别选择不同类仍收敛；v1迁移与未知schema拒绝。
- [x] RED/GREEN：安全订阅过滤、只新增更新/不切active不取内容；名称更新/并发修改/删除保护；偏好模型strict数字/字段白名单。
- [x] Verify 域tests+既有WebDAV/phase5/来源身份。
### B 选择UI与状态传参（run 1/3）
Boundary state/webdav_sync_state.dart, ui/webdav_sync_section.dart, test/webdav_sync_state_test.dart, test/webdav_sync_section_test.dart, test/support/webdav_state_fixture.dart, 新test/webdav_selection_state_test.dart（6文件上限）。
- [x] 原暗/亮After复制为本次Before，再改界面。四checkbox位于连接表单与操作按钮之间，“保存配置”一并持久化；同一场景/viewport/theme刷新After。
- [x] 测试默认、重启、单类、全部关/零keyring零网络、手动自动同选择、busy/保存失败、清除凭据与范围独立、文案和摘要统计。
### C 安全偏好与来源使用接线（run 1/3）
Boundary services/ui_preferences_store.dart, 新services/webdav_preferences_store.dart, state/app_state.dart, ui/config_pages.dart, 新test/webdav_preferences_test.dart, test/webdav_subscription_activation_test.dart（6文件上限）。
- [x] RED/GREEN：三字段跨PC同步；未设默认不覆盖remote；持久化失败不伪成功；UI本地编辑不被晚到同步覆盖；速度/轨道/偏移/源URL/非白名单settings不变。
- [x] RED/GREEN：同步订阅不激活；点击新placeholder先fetch成功后激活；fetch失败/延迟后用户切换时原active保持；无cached JSON不伪成功。

## Lead acceptance
- [x] 读最终diff与固定interfaces，测试每项风险；优先已返回任务。
- [x] 新WebDAV+既有同步/配置管理/偏好回归；dart analyze --fatal-infos；Linux构建；Before/After查看。
- [x] 更新docs/webdav-pc-sync.md、四类边界和升级要求，记录未实机/真实远端验证范围。

## 执行约定
每brief至多3 runs累计；commands/tests unlimited；文件按各cap累计。只在指定worktree，保留既有未提交成果、不commit/reset/clean。Flutter根.tools/flutter/bin。TMPDIR每任务独立.tmp-test/webdav-scope-{name}；长日志.local/webdav-scope-{name}只输出尾部。禁止等待轮询；交接用send_message与完成通知。

## 取消队列补充（接口已通知 A/B/C）
- WebDavPreferencesStore.apply新增可选命名参数bool Function()? isCancelled。
- StorageWebDavSyncStore构造增加相同可选isCancelled；B传本轮cancelled，A透传偏好apply并检查事务/异步阶段，C在真正执行持久化队列回调时检查。取消抛SYNC_CANCELLED，不写盘、不更新内存。
- Snapshot.skippedSubscriptions可选int默认0，只用于安全订阅过滤汇总。

## Lead review log
- 首次独立组合：188项通过（selection-regression.log）；追加现有配置/备份/启动回归48项通过（extra-regression.log）。不据此直接接受：静态检查仍有5项info。
- B run2：修复constructor lint；补安全订阅跳过条数与偏好未settled不伪报同步成功。
- C run2：4项lint修复；18新测试+66含旧回归通过，6文件analyze零问题，待Lead统一最终验证。
- A run2：Lead独立late_write_probe_test.dart RED：偏好await间新播放位置40000被当作已同步，次轮云端仍10000。要求从immutable merged结算已提交值、保留晚到写/删除基线，并重跑三异步窗口。
- B截图：.local/webdav-scope-ui/webdav-{dark,light}-{before,after}.png同1000x980；新增all-off与390x720截图，Lead已查看dark前后及小窗，无布局溢出。

## 最终验收结论（2026-12-04）
- A/B/C各2/3 runs完成，无活动写入。无额外依赖、未commit/reset/clean。Lead独立review最终差异并逐条验收。
- 最终组合 `.local/webdav-scope-lead/final-regression.log`：371 passed、exit0；包括10个WebDAV测试文件及既有LAN同步/来源身份/配置管理/启动刷新/导航/备份回归。
- `.local/webdav-scope-lead/analyze-final.log`：20个生产/测试文件 dart analyze --fatal-infos，No issues found、exit0。
- `.local/webdav-scope-lead/linux-build-final.log`：flutter build linux --release --no-pub成功，exit0，产物build/linux/x64/release/bundle/webhtv_pc。
- `.local/webdav-scope-lead/late-write-probe.log` RED；相同独立复现 `.local/webdav-scope-lead/late-write-green.log` GREEN。并发结算按本轮immutable merged而非晚到after，19新测试覆盖三异步窗口。
- 视觉验收：1000×980相同配置暗/亮Before+After均已查看；另看全不选、小窗390×720，无溢出，四项均可交互。
- 已处理审查问题：5项静态info、范围-only清会话缓存、安全订阅跳过计数缺失、偏好CAS冲突误报成功、异步期间播放写入/删除被错误结算。没有已发现而未处理的缺陷。
- 明确边界：真实远端账号/实体OS keyring交互、Windows/macOS原生构建未验证，不把受控HTTP与SQLite测试称实服务联调。
- 使用说明：docs/webdav-pc-sync.md（四类勾选、待加载订阅、安全偏好白名单、schema2升级及旧客户端拒读）。
