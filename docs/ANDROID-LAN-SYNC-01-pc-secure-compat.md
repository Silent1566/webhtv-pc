# ANDROID-LAN-SYNC-01 — 跨版本安全同步实施与验收

**Goal:** 应用版本解耦；同步仅使用双方共同支持的安全协议，禁止自动明文回退。
**Architecture:** 接缝位于 PC SyncClient 的发送传输层，复用 Android 已发布的 TLS/配对协议，不改 APK、不改变历史身份和合并语义。先交付安全发送，再单独实现 PC 安全接收与通用能力协商。
**Tech Stack:** Dart 3.13.4 / Flutter 3.47.5（puro -e webhtv）；dart:io SecureSocket/HttpClient，已有 crypto/http 依赖。
**Spec:** 本文 §§1–4；研究来源：[primary-source notes](phase5/research/ANDROID-LAN-SYNC-01-best-practices.md)。该研究完成并经 Lead 采纳后才开始生产代码。

## 1. 状态与授权
- 用户 2026-12-01 说“开始吧”，授权执行此前安全兼容建议；不再请求计划审批。
- 已定：不回退 HTTP、不跳过证书核验、不把应用版本相等作为协议兼容条件。
- 假设：先以最小独立交付推进。第一阶段只做 PC→现有安全 APK 的手动历史/收藏发送；设置/backup发送在生产路径明确拒绝且不泄露数据；配对状态仅会话内存，重启需重新核对、配对。第二、三阶段没有实施时必须明确列出，不声称全双向完成。
- 排除：文件 ZIP/登录态同步、新增加密算法或依赖、Android 修改、播放器/实时读取协议改造、修改用户数据、启动用户现有应用、推送/发布。

## 2. 基线与保护范围
- Android read-only: F:/Workspace/webtv3/webhtv, dev3, c2acd4c9867d712f47cf6b83cd5dd343e267eeff。tracked clean；276条预存未跟踪路径全部保护，禁止变更。
- PC implementation: C:/Users/Maple/orca/workspaces/webhtv-pc/dev2，linked worktree，dev2，2a7a2bb84ae0f4161984100d2d23340e668654f9。tracked clean；保护 docs/reference/opendsplayer-assessment.md。
- PC 无 .codex/scripts/task_guard.sh，不伪称执行过 guard；以明确路径白名单、初始保护清单、独立diff检查、原子提交和唯一annotated recovery tag闭环。禁止修改Android仓库。
- 允许编辑：本文、指定 research 文件；apps/desktop-flutter/lib/services/lan_sync_transport.dart、services/sync_client.dart、state/sync_state.dart、ui/lan_sync_pairing_dialog.dart、ui/config_pages.dart，以及brief列出的新增/定向测试。Lead于验收明确扩入test/lan_http_direct_test.dart与test/phase5_sync_ui_test.dart（既有HTTP/injection预期必须随安全门槛改），因SyncClient原始http.Client参数只被测试调用、生产构造器忽略会制造误用，S1允许这5个测试旧注入迁移到显式forTesting seam：phase5_bridge_picker_ui_test.dart、phase5_sync_refresh_test.dart、phase7_identity_persistence_test.dart、phase7_realtime_state_test.dart、phase7_sync_ui_test.dart；总代码/测试文件上限21累计。不得修改其他模块、pubspec/lock、native文件。
- 现场确认：Flutter 3.47.5 / Dart 3.13.4；puro -e webhtv flutter。运行中的 webhtv_pc.exe 属 beta 工作区，必须保留；dev2 无实例占用。

## 3. 真实现行契约
| 来源 | 决定行为 |
|---|---|
| Android server/LanClient.java:89–108,128–137 | http发现地址端口9978–9998映射到https原端口+1000；action必须有当前设备UUID与对端凭据 |
| Android server/LanClient.java:53–85 | 固定用户已核验的SHA-256 DER证书指纹，GET /lan/info严格比对UUID，再POST /lan/pair交换凭据 |
| Android server/process/LanPairingApi.java:18–36 | POST /lan/pair无query；Content-Type恰为text/plain；body为8个ASCII数字；X-WebHTV-Device；成功返回43个base64url字符 |
| Android server/LanTlsServer.java:98–139 | /lan/info仍是纯UUID；action只允许正确方法/参数，先鉴权后读body；不改此契约 |
| PC services/sync_client.dart:246–319 | 现有_post走明文http、无配对；403文案仍是旧本机写开关，应分类更新 |
| PC core/android_sync.dart:1118–1137 | 保留mode/type与现有安全字段投影，不引入force=true |
| PC state/sync_state.dart:1917–1965 | 拉取依赖接收及反向发送；第一阶段不将它升级为安全接收能力 |

## 4. 阶段一验收规范
1. 默认生产 SyncClient 的手动写请求只走配对固定证书TLS。调用未配对、目标UUID不明或旧端安全监听不可达时，在发出任何业务payload前拒绝；无HTTP重试、无重定向、无系统代理。
2. 发现只获取公开证书；指纹来自SHA-256(实际leaf DER)。没有发配对码、凭据、HTTP应用请求或同步数据的隐式探测。UI完整可选择复制指纹并要求用户核对APK屏幕；未勾选不能提交。
3. 配对使用已核对pin连接；在验证实际leaf pin之后，先严格验证 /lan/info UUID；再发送8位码。错误pin/UUID/格式/HTTP状态均不能发布配对状态。凭据校验43字符base64url，只存在会话内存；无日志、toString、settings JSON、备份透出。
4. 所有生产操作都校验实际连接上的leaf pin，而不只是系统认为坏证书时的callback。不能依赖全局HttpOverrides、trust-all、系统根证书来跳过pin。每个目标独立身份，不沿重定向转发秘密。
5. 按现有SyncClient接口发送UTF-8表单、正确Host、Content-Length、do/mode/type，保留未传force=true和pcDefault显式关闭不支持项。客户端内部注入的测试transport必须清楚作为test seam，不留生产默认明文通道。
6. 状态层用独立API提供fingerprint probe、pair、paired status、session revoke。既有发现/导入不变；自动authorizePeer仅是旧接收白名单，不能等同于已配对。重启后会话状态为空；UI不能把它标记为仍可安全发送。
7. 配对入口与推送按钮可达；未配对发送前引导配对，失败不发送旧意图。403提示当前APK局域网授权/敏感操作和重新配对，而不误称网络或本机API修改。取消/销毁后不发送、不复活dialog。
8. 第一阶段明确披露PC当前接收/旧实时协议未升级，不宣称整个LAN服务已TLS。APK需要安全基线但不要求应用最新版；不支持基线的旧端返回可行动错误。

## 5. Task book / runs
| ID | 产出及边界 | 状态 / runs |
|---|---|---|
| R | 官方Dart/协议/成熟项目与问题证据，只能写指定research文件 | accepted / 1 of 3；Lead已读关键来源与设计结论 |
| S1 | 自包含安全发送、状态接线、配对UI与对应定向测试；无依赖/Android编辑 | accepted / 3 of 3；Lead独立快照验证135 tests pass、17 Dart analyze clean，Windows Release exit0，全部已知缺陷已修正 |
| A1 | Lead最终diff、规格与质量核对、定向测试/分析，Windows release；提交与tag | accepted / 3；19任务源码/测试与通过快照SHA256完全一致，预存/并行dirty隔离；下面记录本地原子闭环 |
| S2 | PC安全接收端、身份/撤销持久化、双向实际同步 | not_started / 0；不在S1完成声明中 |
| S3 | 独立caps协商、领域schema与升级矩阵/旧端功能交集 | not_started / 0；不在S1完成声明中 |

## 6. TDD与验证
- 先新增真实行为失败测试，记录RED命令/退出结果；再最小实现；不得以源文件contains或只断言mock应答代替传输安全证据。
- TLS loopback fixture必须自包含：正确pin成功，错误pin零应用请求；旧HTTP对端零秘密；错误UUID零配对码；HTTP重定向不跟随；发出正确固定头/UTF-8/length；超限/异常响应拒绝。
- 状态/UI：仅会话、取消/重试、输入校验、核对勾选前禁用；既有client/bridge相关定向回归不变。冻结任务明确要求loopback真实TLS测试以覆盖系统根证书绕pin，该局部合同优先于Phase5旧设计03的无网络L1/L2表；不把该例外推广到其他纯逻辑套件，也不声称L3/真机通过。
- 目标命令：puro -e webhtv flutter test --no-pub --concurrency=1 <新增传输/配对/state/widget、phase5_sync_client、lan_http_direct、phase5_sync_ui及五个迁移测试>（串行单进程）；puro -e webhtv flutter analyze --no-pub <变更Dart路径>；git diff --check。
- 最终测试/分析各一次；仅代码相关修改或结果不确定才重跑。日志完整保存到.local任务目录、只输出summary。构建/测试前设置TEMP/TMP为当前worktree可写.local目录，保留beta进程。
- Windows release若运行，puro -e webhtv flutter build windows --release --no-pub，需退出0、data/app.so与运行库核对才称产物可交付。无设备证据不得称真实APK/完整双向通过。

## 7. 备选、风险与回滚
- No change：安全APK仍不能被当前PC发送端同步，不满足目标。
- 旧HTTP自动fallback：虽然可连接部分旧端，但无法防旁路监听/伪装，明确拒绝。
- 直接一次补全TLS双向及长期私钥存储：成本/验证耦合较大，拆为S2；先交付sender不改APK。
- 选用窄适配：复用已有APK安全契约；仅会话配对避免新增凭据持久化风险，代价是每次PC重启重配。pin变更需再次手工核对。
- 发现缺陷不得仅写摘要后放行；S1范围内修复重验。S1之外的S2/S3仍标not_started，不夸大完成。
- 回滚：安全问题应关闭/撤下sender；如revert S1，禁止把恢复的旧HTTP sender重新发布为安全兼容。会话凭据随进程结束失效；不清用户数据、不移动已发布tag。

## 8. 独立审查记录
- Standards（pc-sender-standard-review-final）：审阅19个代码/测试路径和git diff HEAD，最终0项硬违规/0项具体smell；唯一旧测试分层异议已撤回（本任务§4/6要求真实loopback TLS），只读未运行测试。
- Spec（pc-sender-spec-review-final）：2项Important，当前拒绝验收：transport在openUrl等待后仍可能发送撤销前捕获的headers/body（含配对码或凭据）；state pushSettingsTo在客户端拒绝前调用敏感exporter。需要取消在途client+副作用前重新校验操作代际，以及state入口拒绝/零exporter调用回归。
- Lead：独立检查确认两项成立，均已回原实现者run3/3；17个变更Dart文件analyze的18项问题同轮路由，不降低门禁。独立测试外层超时为不确定结果，不记通过。
- Run3处理中（child自报，未验收）：exporter回归RED为计数1、预期0；已改为state入口先拒绝。真实TLS延迟握手覆盖首次pair/code阶段/action三路径，撤销/关闭取消在途client、socket与waiter并在写headers/body前校验代际；仅HttpClient.close(force:true)不足以及时中断本SDK pending handshake，因此实现需要显式管理连接生命周期。18项lint已改，待定向测试和analyzer最终结果。保留19文件边界，无build/commit。

## 9. Lead最终验收与交付（2026-12-01 12:18 UTC+08:00）

### 结论与独立验证
- **S1 ACCEPT**：只做 PC→已有TLS配对能力APK的手动历史/收藏安全发送。Android无需再升级到相同应用版本；不能兼容不具备TLS/配对基线的老APK。PC安全接收、跨重启凭据与通用capabilities协商仍是S2/S3，明确未实施，不称全部双端完成。
- **范围**：19个代码/测试/公开fixture + 本文/研究文档，共21个task-owned路径；依赖、Android代码、native、并行站源体检dirty均不纳入提交。
- **独立测试**：F:/temp/ls01-accept-20261201 同步独立快照，11套件串行，**135 passed / 0 failed，exit0**，包含撤销/close后延迟TLS零应用字节、pin/UUID错误、零秘密探测、DIRECT、重定向拒绝、状态exporter=0、父页面配对/取消、旧套件迁移。完整日志 .local/lan-sync-01/lead-sync-only-tests.log（快照根目录）。
- **独立静态分析**：同快照17个变更Dart文件，**No issues found，exit0**；.local/lan-sync-01/lead-sync-only-analyze.log。task-scoped git diff --check通过。
- **独立Review**：Standards最终0项，Spec初始2 Important都已回run3修复，scoped re-review确认0 unresolved Critical/Important；Lead已检查ActiveRequest/socket/task取消+epoch prewrite及state出口，确认两处修改和行为测试对应。
- **视觉证据**：原PC工作区 .local/lan-sync-01/pairing-after-600x500-scale1.6.png，600×500 light/1.6x字体/滚动至验证码，完整指纹、核对框、输入与固定动作可读可用，Lead read_image已检查。无可靠Before；原RED复现239px overflow，修复后定向用例通过。run3只作等价lint变化，无视觉设计再改。

### 隔离与环境故障处理
- 独立11suite首次外层run_code120秒中断(+84)不记通过，只清理本dev2孤儿flutter_tester PID26928，beta PID53540保留。
- 后一次在原工作区独立跑次为104pass/2加载失败；失败明确来自并行站源体检新增枚举detail/skipped而ui/site_self_check_panel.dart switch未同步，非本任务源码，原测试时本任务17Dart SHA256全未变。未修/回退其他任务，改用git archive基线2a7a2bb84ae0f4161984100d2d23340e668654f9+19个task文件的独立快照；manifest在原worktree .local/lan-sync-01/accept-snapshot.json，最终逐路径对照hash mismatch=0。此后验证135项通过。
- 快照offline pub get成功，无依赖/lock改动用于提交。构建依次发现并只修本地输入：缺MDK缓存→复用已锁本机MDK/audio_ai缓存；Python安全校验拒绝junction→将快照任务创建链接替换为原bundle.json+zip物理副本；NuGet F盘temp锁不可取→仅构建进程TEMP/TMP/NUGET_SCRATCH用原PCworktree C盘.local/tmp-nuget-ls01-accept；前次CMake失败遗留Program Files prefix→仅生成cache指定快照Release路径。未改tracked构建脚本、未管理员提权、未降门禁。

### Windows Release
- **puro -e webhtv flutter build windows --release --no-pub：exit0**；快照日志 .local/lan-sync-01/lead-sync-only-build-windows-accepted.log，artifact manifest .local/lan-sync-01/release-artifact-manifest.json。
- 产物目录 F:/temp/ls01-accept-20261201/apps/desktop-flutter/build/windows/x64/runner/Release。
- data/app.so：21,939,080 bytes，SHA256 E7604B8E412DC8AA3D5BCD13CF2146C60971C9551D951715615569FA046E425F，生成时间2026-12-01 12:12:41；与任务源码hash匹配的快照编译。本轮Dart版本以此为准，不以EXE时间判断。
- 检查必需文件：webhtv_pc.exe、flutter_windows.dll、data/app.so、data/icudtl.dat、data/flutter_assets/AssetManifest.bin；运行DLL包括mpv/MDK、WebView2、sqlite3、audio_ai/LiteRT/ONNX/sherpa及Flutter插件，清单已留artifact manifest。未启动该产物、不替换beta、不发布。

### 诚实边界与闭环
- 没有真实APK设备互通/用户资料试验；Windows loopback真实TLS测试与编译不等于实机全双向验收。
- 没有Session子代理路由allowlist记录；执行用了显式provider/model，不称路由已获allowlist授权。
- 工作区并行站源体检dirty和初始参考文档全部保护。提交只包含21个task-owned路径，commit后立即创建annotated local recovery/ANDROID-LAN-SYNC-01/<timestamp>标签；不push。

## Recovery anchor
2026-12-01 12:18 UTC+08:00，S1代码/测试accepted（3/3），最终独立135测试、17路径分析、Release exit0及artifact核对全部完成；19task文件hash与快照一致。无未路由已知缺陷；S2/S3未开始，真APK互通未验。原PCdev2基线2a7a2bb84ae0f4161984100d2d23340e668654f9，保留所有并行dirty。下一步：对唯一task-owned21路径执行本地原子commit并立即annotated recovery tag（不push），交付这些坐标与Release路径。
