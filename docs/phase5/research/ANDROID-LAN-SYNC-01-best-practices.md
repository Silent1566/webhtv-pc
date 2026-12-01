# ANDROID-LAN-SYNC-01 · WebHTV PC → Android 安全同步调研

- 访问日期：2026-12-01。
- 范围：只读 primary-source research；本文件是 Stage 1 设计输入，不是实现或运行验证。
- 冻结结论：Stage 1 **只做 PC → 现有安全 Android APK 的手动历史/收藏发送与人工指纹核验配对 UI**。不做 PC TLS 服务端证书/接收端、不新增依赖、不持久化配对凭据；pin 与 credential 仅本次运行内存保存，退出/重启后须重新核验和配对，并在 UI 明示。双向同步与应用能力协商后置，不得宣称已完成。
- 固定安全约束：敏感同步绝不退回 HTTP；未知/变化的证书不得静默信任。旧 APK 若无配对 TLS 基线即提示升级/不支持，并失败关闭。

## 决策摘要

Stage 1 应复用现有 Android TLS 接收端，不在 PC 端生成或托管服务器私钥：Android 现已提供 TLS 1.2、稳定 AndroidKeyStore 接收身份、证书指纹、一次性配对码和配对凭据认证。PC 端在**用户看见 Android 接收端完整 SHA-256 证书指纹并明确确认之后**，才允许经固定该证书的 HTTPS 会话提交配对码/凭据及历史、收藏。配对凭据只放进进程内存；新进程不自动发送、不隐式复用旧 HTTP 配置，需重配对。

现有 PC SyncClient 仍按传入 deviceBase 走 HTTP 表单；默认 LAN 工厂虽然设为 DIRECT，但同步代码没有 pin/配对并显式禁止重定向（PC HEAD 2a7a2bb84ae0f4161984100d2d23340e668654f9：apps/desktop-flutter/lib/services/sync_client.dart:78-90,246-272；lan_http_client.dart:1-13）。Android 当前接收端的安全通道是**另一个 TLS 控制端口**：TLS 1.2 + 固定证书，而旧发现/播放 HTTP 仍在原端口。直接兼容旧 PC 版本不成立；这符合“旧 PC 只有具备配对 TLS 基线后才能直接互通”的设计约束。

**指纹回调核实**：不要用默认带系统 CA roots 的 HttpClient 加 badCertificateCallback 作为唯一 pin。Dart 文档说明回调只处理不能由可信根认证的证书；默认 roots 可能让一张不匹配 pin 但系统信任的证书绕过该回调。将独立 client 的 SecurityContext(withTrustedRoots: false) 留空（不加载 roots），则根认证失败的证书交由回调；回调仅在 host、port 和 SHA-256(X509Certificate.der) **全都匹配已确认的目标 pin** 时返回 true。探测阶段另用 TLS-only SecureSocket 握手、读取 peerCertificate 并立即关闭，不发送 HTTP 请求/应用数据；指纹经 UI 核对后才建立受 pin 限制的 HTTP client 发配对请求。不要在探测时发一个“安全的 GET”代替：那仍是应用层字节。必须把这一逻辑作为跨 Windows 目标平台的集成测试项，不只凭 API 静态推论。

**HTTP 传输的额外闸门**：每个安全请求关闭自动重定向（HttpClientRequest.followRedirects = false），任何 3xx 都按失败处理；令请求从应用固定的 DIRECT client 发出，拒绝环境代理、系统代理和任意注入的代理客户端。重定向即使跨来源也不得重发含 credential 的请求。现有 createLanHttpClient() 明确强制 DIRECT，但 SyncClient 接受任意注入 http.Client 且直接 .post()；安全路径不能未经检视地继承该客户端、redirect 行为或全局 HttpOverrides。

## 方案比较与裁定

| 方案 | 安全/互操作结论 | Stage 1 裁定 |
|---|---|---|
| 不变更 | PC 仍用明文 http:// 发含同步载荷的请求；网络窃听/篡改与未保护配对数据风险存在。 | 不采纳；不满足敏感同步受保护通道。 |
| 明文 legacy fallback | 让 TLS 失败后回退 HTTP 会使主动攻击者可降级、截取配对码/凭据/载荷；旧 peer 的存在不能成为绕过固定设计假设的理由。 | 明确拒绝；无“自动兼容”开关或隐式 fallback。 |
| 现有 Android TLS 配对基线 + PC 安全发送适配 | 现有 Android 端已有 /lan/info、/lan/pair、受保护 /action；安全发送器只信任人工核对后的指纹，并使用其短期配对 credential。 | **推荐，且为冻结 Stage 1。** 仅历史、收藏；不包含 backup/settings、APK、PC 接收服务或双向拉取。 |
| 回滚 | 回退 UI/发送功能可以；回退到明文同步则破坏安全契约。 | 出现回归时关闭/撤回 Stage 1 sender 并保留原有非敏感发现/播放，不发送同步数据；修复后重新启用安全 sender。不得把旧 HTTP sender 作为回滚路径。 |

### Stage 1 可执行协议流程

1. 用户选定 Android 目标后，PC 对由已有发现信息得到的**候选 TLS 地址**作 TLS-only 探测；只取叶证书 DER 并计算完整 SHA-256 指纹，不提交任何 HTTP 请求或读取 Android 应用身份。用户核对并确认 pin 后，才在受保护 TLS 上读取 /lan/info 的 UUID。地址来自 HTTP 不代表该 HTTP 通道可信；不能在探测期间信任其 UUID/指纹声明。
2. UI 展示目标身份和完整指纹；只有用户与 Android 接收屏幕核对并明确确认，才把该 pin 作为本次运行的临时信任。IP/UUID 是定位/标识，不是秘密或 pin 的替代品。失败、空 pin、格式错误、pin 变化均拒绝；pin 变化要求重新人工核对。
3. 在已 pin 的 TLS 上读取 /lan/info，确认正文 UUID 等于用户选定的目标；在同一受保护 origin 上 POST /lan/pair，头部 X-WebHTV-Device: <PC UUID>、Content-Type: text/plain、8 位一次性码放在正文（不是 query）。成功并收到合法 credential 后才将目标 UUID + pin + credential 放进内存。
4. 只对 history/keep 按既有 action contract 发送 POST /action?do=sync&mode=1&type=history|keep，携带 X-WebHTV-Device 与 X-WebHTV-Credential；Android 必须在 parse body 前验证授权。任何 TLS、pin、身份、配对、HTTP 状态或协议错误都明确失败，不再尝试同一动作的 HTTP 版。重启后清除内存 credential/pin，明确提示重新配对。
5. 能力协商是后续阶段，不把 TLS supported_versions、HTTP status、返回 200 或 /lan/info 的 UUID 误称为 app capability。Android 当前 /lan/info 返回 UUID，源码未提供 app 版本/能力清单；未来须在已 pin TLS 内明确定义版本/能力响应及未知/缺失能力的失败/禁用规则。TLS 未通、pin 不符或未配对时不得探测明文能力端点。

## Primary sources：证据、适用性与限制

等级：**A** = 当前一手源码、官方 API 或标准；**B** = 上游成熟项目源码/测试/维护记录；**C** = 上游缺陷报告（仅作为实际风险线索，不推断未验证版本）。除另有注明外，远端页面于 2026-12-01 读取。每项列出 claim、WebHTV 适用性、决策影响与 caveat。

| 等级；精确来源 / 版本 / 定位 | 事实 | WebHTV 适用性、 caveat 与决策影响 |
|---|---|---|
| A · PC 当前工作树 Silent1566/webhtv-pc HEAD 2a7a2bb84ae0f4161984100d2d23340e668654f9：apps/desktop-flutter/lib/services/sync_server.dart:19-22,204-205,224；sync_client.dart:78-90,246-272；services/lan_http_client.dart:1-13；pubspec.yaml:24,30。本地路径 C:/Users/Maple/orca/workspaces/webhtv-pc/dev2。 | 当前 PC 服务在普通 HTTP 地址绑定；baseUrl 是 http://；客户端以 http.Client.post() 发送表单。默认 LAN 工厂 DIRECT 且保留 dart:io 默认严格 TLS，但当前同步 uri 是 HTTP；支持注入任意 Client。已有 http 与 crypto 依赖。 | 安全发送必须新建专用 HTTPS/pinned 传输接缝，hash 可用现有 crypto；禁止复用无 pin 的 HTTP helper/调用注入 client。Stage 1 只发出端，不改当前接收服务。 |
| A · Android 当前工作树 origin https://github.com/Silent1566/webhtv.git，HEAD c2acd4c9867d712f47cf6b83cd5dd343e267eeff：LanTlsIdentity.java:31-97 (https://github.com/Silent1566/webhtv/blob/c2acd4c9867d712f47cf6b83cd5dd343e267eeff/app/src/main/java/com/fongmi/android/tv/server/LanTlsIdentity.java#L31-L97)；LanTlsServer.java:33-40；LanClient.java:48-123；LanPairingApi.java:16-40。 | 接收身份 alias webhtv_lan_tls_receiver 位于 AndroidKeyStore，仅缺失时创建；server 协议设为 TLS 1.2；指纹为证书 DER 的 SHA-256。客户端可先只读取公开证书并中止握手，正式 pair 前先验证 pin，再经固定 TLS 读取 UUID、交换码并持久化 credential。服务端 pair 要求 POST、无 query、text/plain 和长度 8；TLS action 发送方会带 Device/Credential header。 | 这是 Stage 1 的直接现有对端，不需要 PC 证书私钥或新依赖。Android 参考实现的 pin 在 LanTlsIdentity.java:88-104 比较固定 leaf cert hash，host 和 pin 在 :106-115 校验；PC 应按用户核验 pin + URI authority 严格做本地授权，不能采信目标自报 fingerprint。此 Android commit 的接收端仍以本地操作界面配合手动码。 |
| A · Android source same revision：LanTlsServer.java:80-140 (https://github.com/Silent1566/webhtv/blob/c2acd4c9867d712f47cf6b83cd5dd343e267eeff/app/src/main/java/com/fongmi/android/tv/server/LanTlsServer.java#L80-L140)；KN-1-7-lan-receive-authorization-decision.md:171-179,199-208 (https://github.com/Silent1566/webhtv/blob/c2acd4c9867d712f47cf6b83cd5dd343e267eeff/docs/KN-1-7-lan-receive-authorization-decision.md#L171-L208)。 | TLS /lan/info 当前只返回 Device UUID（LanTlsServer.java:98-102）；受保护 action 在授权后才 parse body（:104-140）。安全契约拒绝 plaintext 配对、要求完整屏幕指纹核对、TLS pin 与配对前置。 | UUID 不是版本/能力协商，不能假定已有 protocol manifest；Stage 1 固定到已知 Android route 并验证身份。后续能力协商是明确的 Android+PC 共同扩展，不是当前里程碑验收。 |
| A · Android 测试 same revision：LanTlsIdentityTest.java:26-57 (https://github.com/Silent1566/webhtv/blob/c2acd4c9867d712f47cf6b83cd5dd343e267eeff/app/src/test/java/com/fongmi/android/tv/server/LanTlsIdentityTest.java#L26-L57)；LanSecureIntegrationTest.java:106-126 (https://github.com/Silent1566/webhtv/blob/c2acd4c9867d712f47cf6b83cd5dd343e267eeff/app/src/androidTest/java/com/fongmi/android/tv/server/LanSecureIntegrationTest.java#L106-L126)；LanTlsPolicyTest.java:20-26 (https://github.com/Silent1566/webhtv/blob/c2acd4c9867d712f47cf6b83cd5dd343e267eeff/app/src/test/java/com/fongmi/android/tv/server/LanTlsPolicyTest.java#L20-L26)。 | probeAndWrongPinNeverReachHandlerButVerifiedPinDoes 证明 TLS-only probe/错 pin 在 handler 前终止，正确 pin 才能交换字节；真实 Android 集成覆盖错 pin 后同一未消费配对码仍可正确配对；旧 HTTP 控制路径有 reject 测试。 | 这些是 Android 侧前例，不代替 PC Windows 测试；复制负例语义。接收端能力相对完整并不能证明 PC sender 已接线。 |
| A · KN-1-7 文档同 commit：F:/Workspace/webtv3/webhtv/docs/KN-1-7-lan-receive-authorization-decision.md:171-179,199-208,223-228，上方 URL。 | ruling：HTTP+credential header 是不可接受中间态；HTTP 控制路径先于 body/log 拒绝；必须经本地屏幕手动确认 pin，不静默接纳变化；持久化凭据失败不可当成功。 | Stage 1 内存 only 是 lead 冻结的使用期选择，UI 必须说明重启后重配对；绝不能借此恢复 HTTP。Android 设备验收只覆盖记录中的设备/环境，不可外推 PC 平台兼容。 |
| A · Dart 3.13.4 stable：HttpClient.badCertificateCallback (https://api.dart.dev/stable/3.13.4/dart-io/HttpClient/badCertificateCallback.html)；SecurityContext (https://api.dart.dev/stable/3.13.4/dart-io/SecurityContext-class.html) 与 SecurityContext.new (https://api.dart.dev/stable/3.13.4/dart-io/SecurityContext/SecurityContext.html)；X509Certificate (https://api.dart.dev/stable/3.13.4/dart-io/X509Certificate-class.html)；SecureSocket (https://api.dart.dev/stable/3.13.4/dart-io/SecureSocket-class.html)。 | 新 SecurityContext 默认为无 roots；withTrustedRoots 决定是否 seed 系统 trusted roots。badCertificateCallback 仅对不能由受信任根认证的证书作决定，返回 false/无 callback 时拒绝；X509Certificate.der 给 DER bytes；已连接 SecureSocket 的 peerCertificate 可取证书。 | 默认系统 roots + callback **不是** pin enforcement for every certificate；空 roots + callback 的 exact host/port/DER SHA-256 比较，才使所有无根对端均被严格检查。无 root PKI/hostname 验证时，安全性依赖用户核对后精确 pin，不能变成接受任意 bad certificate。probe 用 SecureSocket 握手并立刻 close，不写 socket，因此不发送应用字节；正式请求在已验证的独立 client 发。以上仍需 Windows-target 实测以确认运行时，不在本研究中执行。 |
| A · Dart 3.13.4 stable：HttpServer.bindSecure (https://api.dart.dev/stable/3.13.4/dart-io/HttpServer/bindSecure.html)、SecurityContext.usePrivateKey (https://api.dart.dev/stable/3.13.4/dart-io/SecurityContext/usePrivateKey.html)、SecurityContext.useCertificateChain (https://api.dart.dev/stable/3.13.4/dart-io/SecurityContext/useCertificateChain.html)、usePrivateKeyBytes (https://api.dart.dev/stable/3.13.4/dart-io/SecurityContext/usePrivateKeyBytes.html)。 | Dart 服务端 TLS 入口接收 SecurityContext；密钥/证书可用 PEM 或 PKCS#12 file/bytes；file API 同步读取；private key 和 served X.509 chain 分别加载。 | 对未来 PC receive server 有用，但 Stage 1 不需 PC 私钥/服务端实现，所以不构成 sender 阻断。SecurityContext 是加载凭据的运行期对象，不能据此断言密钥已安全持久化或自动轮换；私钥生成/保管不是其加载 API 所给能力。 |
| A · Dart SDK 官方 issue #60843 (https://github.com/dart-lang/sdk/issues/60843)，报告描述 Windows Dart SDK 3.7.2 的 PEM bytes 被误按 PKCS#12 解析；发表于 2025-06-03（问题报告，不是规范）。 | Issue 报告：相同 SecurityContext.*Bytes PEM 路径 Windows 失败、Linux/Docker 可用。 | 是 desktop Windows 方向的具体互操作风险，但不能推断该问题在本项目 SDK 范围 ^3.13.4 仍存在；sender 无需创建私钥，采用 HTTPS pin client，故不阻断 Stage 1。仍在当前 Windows SDK 对目标 HTTPS 流程做测试，未来 server-side PEM/PKCS#12 选择需独立验证。 |
| A · RFC 9325 §3.2、§3.1、§4.1–4.2：https://www.rfc-editor.org/rfc/rfc9325.html#section-3.2（RFC 9325，2022）。 | 严格 TLS：避免将 plaintext 与 TLS 路径混用导致 SSL stripping；旧 TLS 1.0/1.1 禁用；TLS 1.2 推荐具 AEAD 的强 cipher suites。 | 标准安全原则支持对敏感 LAN API 完全关闭明文 fallback；它不定义 WebHTV 配对、证书核对 UI 或 HTTP route。Android 现有 receiver protocol 要求 TLS1.2，PC sender 应至少匹配它且拒绝协商失败。 |
| A · RFC 8446 §4.2.1、Appendix D：https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.1（RFC 8446，2018；TLS 1.2/1.3 协商与 backwards compatibility）。 | supported_versions 是 TLS 握手的 TLS 版本协商；协商需要双方共同支持，版本字段不能代替应用功能协商。 | WebHTV Android 当前单独设 TLS 1.2。TLS 1.2 handshake 成功仅说明 transport，不说明 APK 支持 history/keep/backup/schema 的细分能力；不会使旧 HTTP-only 客户端变成安全 peer。 |
| A · RFC 6709 §2、§4.1、§4.2：https://www.rfc-editor.org/rfc/rfc6709.html（RFC 6709，2012）。 | 可演进协议需明确定义版本兼容区间、peer 能力、未知扩展处理、共同能力与 clean failure；“最高版本互选”隐含低版本能力单调包含的假设，不总成立。 | 对未来双向 sync capability negotiation 的依据；按独立 feature 集/明确兼容规则设计，不把 TLS 协商或“未知就试试 HTTP”当 app 能力 fallback。Stage 1 可延后此项。 |
| A · RFC 7301 §3.1–3.2：https://www.rfc-editor.org/rfc/rfc7301.html#section-3.2（RFC 7301，2014）。 | ALPN 可在 TLS 握手协商单一 application protocol；服务端没有匹配协议则 fatal no_application_protocol。 | 可为未来区分应用层协议 dialect；它本身不列举 WebHTV 的 history/keep/backup 能力，且当前 Nano/Android wire 没实现共同 ALPN 协议名。Stage 1 不依赖 ALPN 或宣称 capability negotiation 已做。 |
| B · Syncthing v1.29.2，tag commit d35213f2f555762be2f1f810075ad609219b8ac4：Device IDs 官方上游文档 https://docs.syncthing.net/dev/device-ids.html（Keys / Device IDs / Connection Establishment）；deviceid.go:35-48 (https://github.com/syncthing/syncthing/blob/v1.29.2/lib/protocol/deviceid.go#L35-L48)；deviceid_test.go:1-100 (https://github.com/syncthing/syncthing/blob/v1.29.2/lib/protocol/deviceid_test.go#L1-L100)。 | 成熟同步系统把 peer ID 定义为 SHA-256 证书 DER 指纹，TLS 握手后比对已配置 device allow-list；第一次添加设备通过 out-of-band 分享/确认 ID。 | 证明稳定证书身份+显式配对是成熟 sync 模式。Syncthing 是互相配置 Device ID 的不同协议，不是 WebHTV UI/码交换的可移植 API；只借身份模型，仍要按 WebHTV 当前 pairing contract 实作。 |
| B · Kopia 上游 pinning 实作在 commit e8daf1138b836f13a512adc336b43eafc815917e：tlsutil.go:130-181 (https://github.com/kopia/kopia/blob/e8daf1138b836f13a512adc336b43eafc815917e/internal/tlsutil/tlsutil.go#L130-L181)；tlsutil_test.go:39-106 (https://github.com/kopia/kopia/blob/e8daf1138b836f13a512adc336b43eafc815917e/internal/tlsutil/tlsutil_test.go#L39-L106)；维护 PR #5610 (https://github.com/kopia/kopia/pull/5610) / #5637 (https://github.com/kopia/kopia/pull/5637)（test / remove redundant TLS verification callback; merged 2026-09-10）。 | Exact leaf SHA-256 pin callback；测试覆盖匹配/不匹配证书、格式错误 pin 与真实 HTTP TLS client。维护者将代码收敛到覆盖连接的 VerifyConnection，并有后续 review/测试改进。 | 可借“错误指纹负例 + 真实客户端流”的测试矩阵。Kopia 使用 Go TLS，并不证明 Dart callback 生命周期相同；不得从其允许的 InsecureSkipVerify 直接照搬 Dart。 |
| B/C · flutter_secure_storage upstream pub.dev README 11.2.0 (https://pub.dev/packages/flutter_secure_storage)；Microsoft CNG DPAPI (https://learn.microsoft.com/en-us/windows/win32/seccng/cng-dpapi)。 | 插件自述跨平台存储；Linux 需要 libsecret 与 keyring，Windows 需 ATL build tooling；Microsoft DPAPI 提供本机静态数据保护 API。 | 这是未来持久化的候选，不是 Stage 1 依赖或已验收安全属性；不能把跨平台包装器口号当作本机 credential manager 的等价证据。按 lead 冻结不持久化 credential；不为此阻断 PC sender。 |

## Stage 1 验收测试（实现时）

1. **探测不发应用数据**：TLS probe 使用断言型接收端，分别连接系统 CA 可验证与 self-signed 证书；Handshake 后 sender 在检查 peerCertificate 前不得写 HTTP request/method/header/body；错误、取消、超时都关闭 socket。证书 pin 用 SHA-256 DER，核对大小写/长度输入；UI 确认前没有 Pair/action 请求。
2. **正确/错误/轮换 pin**：正确已核验 pin 成功；错误 pin、空/格式错误 pin、替换证书、错误 host/port 必须在发任何 code/credential/history/favorite 前失败。测试 empty roots 下一个由 OS CA 信任但与 pin 不符的证书也拒绝，确认验证所有证书而非只处理自签错误。
3. **配对失败无授权副作用**：receiver UUID 不符、错码、过期码、已消费码、APK 旧 peer/缺失 /lan/pair 均显示明确失败、不缓存 credential、不自动重试 HTTP；正确码成功后才允许目标 UUID 的 history/keep。重启 sender 后 credential 与 pin 的临时态消失，重发前 UI 重新指引核对与配对。
4. **绝无降级/代理/重定向**：HTTP-only old APK、TLS handshake/version failure 只能给出“升级/不支持”，不得碰旧 HTTP /action；自动重定向 301/302/307/308 均停止且不跟随、不泄露 headers/body 到 Location；设系统/environment proxy 与测试 proxy 后安全 sender 均直连，检查 production path 不接受任意注入 client / HttpOverrides 配置。
5. **兼容能力边界**：当 peer 具备现有 Android TLS+pair baseline 时，手动发送 history 与 favorites 成功并逐项核对正确 route/credential；不把 backup、PC 接收、拉取、能力协商列入 Stage 1。无 TLS 基线的旧 peer 必须失败关闭；将未来 capability negotiation 测试列为独立里程碑。

## 未解决/未覆盖、阻断状态与范围边界

- **Stage 1 阻断来源类别：无。** 官方 Dart API、TLS/extension RFC、Android 实际配对/固定 pin 与测试、Syncthing 身份模型、Kopia fixed-pin client 测试、Dart Windows PEM issue 与存储平台 caveat 均已找到并核对到足以选择 sender 设计。
- **未验证事项（不阻断设计裁决）**：Dart 3.13.4 在本项目实际 Windows Flutter runtime 上的空 roots/callback 行为及完整配对握手；本任务禁止测试/构建，需由实现验收按上列用例验证。Dart issue #60843 是 Dart 3.7.2 Windows 用户报告，不足以断言当前 SDK 仍受影响。
- **明确后续项**：PC → Android 单向 sender MVP 不满足双向 receive、安全存储 credential、跨重启配对、版本/能力协商。后续 PC receiver 才需 PC 服务证书生成、私钥格式/安全生命周期与平台 credential store；这些不阻断此 sender。未来 app capabilities 要在已固定 TLS 的应用协议内双方新增后再谈互操作。
- 执行证据：**static-only；未运行 tests、build、设备或网络验证**（测试/构建运行数 0）。只允许并新增本 research 文件。
