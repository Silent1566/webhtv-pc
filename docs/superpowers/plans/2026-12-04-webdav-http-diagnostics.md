# WebDAV HTTP 与可定位错误修复

## 已定需求
用户确认：支持内外网HTTP，但仅保存端点明确勾选允许不安全HTTP，默认关闭；不自动HTTPS→HTTP降级、不跟随重定向。保留Basic凭据隔离、默认关闭自动同步、Linux会话解锁、4类勾选和数据合并规则。
错误需展示原因/阶段/HTTP状态并进入现有日志；不得输出密码、Authorization、源URL令牌、响应体、整个settings或凭据。

## 固定接线
A services/webdav_transport.dart：HttpWebDavTransport构造及normalizeEndpoint新增命名bool allowInsecureHttp=false，现有签名参数保留。新增WebDavTransportException extends WebDavSyncException，const(code,{required String method, required String stage, int? statusCode, int? osErrorCode})；继承code不变，stage受控connect/request/response/decode/verify等。错误不能含raw exception.message。网络code DNS_LOOKUP_FAILED/CONNECTION_REFUSED/NETWORK_UNREACHABLE/TLS_HANDSHAKE_FAILED/CONNECTION_FAILED/NETWORK_IO_FAILED及既有WEBDAV_TIMEOUT/SYNC_CANCELLED/HTTP_nnn。
B state/webdav_sync_state.dart：configuration.allowInsecureHttp默认false；保存/读取严格校验；HTTP未勾选拒绝；换endpoint/account后不能继承HTTP授权；saved明确endpoint授权绑定(通过config中的endpoint+bool)，UI地址或用户名变更清草稿allow，实际保存必须用户重勾，反序列化true只对同config有效。HTTPS无需HTTP授权，清除后不重新自动勾。HTTP勾选必须显示账号密码/同步数据明文风险。TransportFactory原3参数tests不改；生产默认工厂允许state传allow，测试注入仍走其原接口。
B logging：可选LogService? log注入，AppState传现有log。error显示短中文+稳定code+可用method/stage/status；先分类而不是将完整异常插值到日志。兜底含安全error runtimeType用于定位，未知message不显示。所有失败（save/load/credential/sync）记[webdav] stage/code/type等，不将取消或未勾选空操作记成功。
C services/webdav_sync_service.dart：Coordinator.sync新增可选void Function(String)? onPhase，每阶段调用受控snapshot/journal_read/journal_write/fetch/merge/upload/apply/settle；callback不得破坏执行（诊断异常不能把已完成写变失败）。B维护本轮phase，异常日志据其定位。

## Boundary与验收
A transport实现与test/webdav_transport_test.dart、新test/webdav_http_policy_test.dart，最多3文件，run1/3。先RED默认拒HTTP/explicit允许/HTTPS验证不变/生产不借test override绕过；TCP DNS拒绝TLS分类、HTTP方法状态与响应大小取消；无secret例外输出。
B state/app_state/ui/webdav_sync_section与scopeUI相关tests（可新webdav_diagnostics_test.dart），最多8文件，run1/3。测试HTTP勾选保存/重启/换端点清授权/HTTP关闭后无请求；旧配置兼容；错误显示与logger实际sink含code不含secret；Before/After固定viewport/theme。
C coordinator阶段与test/webdav_sync_test.dart、新webdav_phase_diagnostics_test.dart，最多3文件，run1/3。异常阶段精准且回调失败不改变结果。额外只读核查已报告测试配置（AppPaths、test fixtures、git baseline及只读生产DB中的元数据数量）；不读系统keyring、不输出真实URL/凭据，不对用户库写/清理。若安全防护已修不重做，交Lead事实。

## 全局约定
每brief≤3 runs累计；命令/测试无限；只自己文件。Flutter根.tools/flutter；所有测试强制独立HOME/XDG_*和TMPDIR在.local/.tmp-test，避免既有fixture混入真实profile；新测试显式AppPaths全覆盖。不得使用真实账户网络写或修改用户db；原日志测试残留清理须用户另确认。旧工作区改动保留，不commit/reset/clean、不sudo。Lead读最终diff、跑相关组合/分析/Linux构建，只对成功结果验收。

## Lead现场只读证据
- 已保存端点为HTTPS；未读取/发送系统凭据。TCP连接成功，标准TLS握手SSL RECORD_LAYER_FAILURE。
- 同一端口仅发送无认证HEAD /，返回HTTP/1.1 200；已证实服务端口为明文HTTP，当前HTTPS协议填写不匹配。未请求同步文档、未写远端、未改实际settings。
- Profile只读统计configs=28，fixture特征匹配=11。C确认历史POSIX仅传roaming/local会回落真实路径，45e40dd/561202d已修，HEAD/current无差异。用户已明确选择本次仅修WebDAV，保留这11条旧记录；不清理用户库。

## Lead验收记录
- C run1：读实现确认受控phase回调不改变sync副作用顺序、诊断回调异常隔离。独立运行phases.log：44 passed / 1 skipped，exit0，包含phase/sync/AppPaths隔离；本域接受。
- 所有Lead测试环境HOME/USERPROFILE/XDG四目录/TMP均指向.tmp-test/webdav-http-lead，固定PUB_CACHE；未启动真实profile/AppState。
- A run1：Lead复核final transport SHA256 abd5558aad6a25f208e9f69121ae6f1c539a113a348c58d1dc5f836b2c97a731；34项独立GREEN（transport-final.log）；scope.primaryError防止MOVE405被DELETE超时覆盖，未知StateError归UNEXPECTED_ERROR。
- B run2：harness中断后同代理继续，无冷替换；44本域GREEN。Lead读配置授权、生产factory、错误渲染/日志、HTTP撤权写失败fail-closed等改动。Before/After暗亮1000x980已查，小窗390x720和诊断新增场景已查，无溢出。
- 第一轮独立集成217 passed/1 skipped（combined.log），涵盖WebDAV全部相关测试与旧save-feedback/AppPaths隔离/导航。最后新增断言后再跑combined-final.log。
- 20个源码及测试文件dart analyze --fatal-infos，No issues found，exit0（analyze.log）。Linux Release --dart-define=APP_VERSION=0.1.0成功，exit0（linux-build.log）。
- 路由的风险与处理：未知异常伪报网络→改安全UNEXPECTED_ERROR；cleanup deadline竞态→保存主异常；日志sink抛出→隔离；HTTP撤权持久化失败→本会话禁同步并提示重启前重试；损坏settings读取失败→明确诊断；旧11fixture候选→用户选择保留。

## 最终接受
- 所有代理停止编辑后的combined-final.log：217 passed / 1 platform skip，exit0。
- 最终20文件analyze零问题、Linux Release构建成功，Before/After通过；A/C各run1、B因harness中断接续到run2，均在budget内。
- 用户真实profile/settings/DB未写、旧fixture记录按用户决定保留；现场仅无凭据TLS握手与HEAD /验证协议，不含真实远端认证或云文档写入验收。
- 使用：实际http地址+端口/目录（目录末尾/），明确勾选允许不安全HTTP；因endpoint变更重新输入账号应用密码，保存后同步。默认HTTPS建议与no-redirect/CAS/TLS验证均保留。
