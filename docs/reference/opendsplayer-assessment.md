# hjdhnx/OpenDsPlayer 对 webhtv-pc 的参考价值评估

调研日期：2026-12-01。范围：固定上游源码快照、随库测试/工作流、项目自身 README/许可证及一次官方 Releases 页面检查。仅静态阅读；不运行规则、应用、测试或构建，不安装依赖。

## 摘要

- **可借鉴的是运行时宿主边界、规则测活步骤与崩溃安全模式；不是可直接嵌入的跨平台 Drpy 运行时。** Drpy2/3 的规则 API、模块加载、网络与代理服务由本项目 Dart host、QuickJS FFI 库、插件及其 fork/ABI 装配；只有抽离 API 契约并自行实现时，才可在别的宿主重建。
- **Windows 确实有 QuickJS 运行时**：Debug 从 vendored x64 DLL 加载；Release 本体不随包安装该 DLL，正式路径是独立 qjs-win 插件或用户导入 DLL。不能概括为 Android-only，也不能声称 Windows 开箱即用。
- 上游最值得交 Lead 对照的候选：显式 host API + 同步 HTTP 桥；分步骤、可停止的规则健康探针；原子快照/恢复及 Android 引擎进程故障隔离。以下只提供上游事实；价值与采纳由 Lead 按本地接口决定。

## 1. 固定版本、来源与核验边界

- 快照 HEAD = **80d6d797ffdb849a1f1b0e8526b0b23b2e31597d**（2026-12-01）；工作副本 remote URL 是 hjdhnx/OpenDsPlayer。以下所有源码链接固定此 commit，不以当前默认分支代替。
- 项目 README 自述定位、drpy2/drpy3、插件与播放器类别见 [README.md:17-56](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/README.md#L17-L56)。这是项目陈述，不单独证明实现；下文以 Dart/Kotlin/CMake 源码核实。
- README 的下载链接指向 DsPlayerOpen；本次官方网页检查：该 URL HTTP 404，实际仓名 OpenDsPlayer 的 Releases 页 HTTP 200、页面列出 v1.0.2。接口 /repos/hjdhnx/OpenDsPlayer/releases/latest 一次返回 HTTP 403 rate limit；不重试。发布页面是可变证据，只代表 2026-12-01 检查时状态。
- 链接核验锚点：[README.md:60-67](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/README.md#L60-L67)；[OpenDsPlayer Releases（实时页面）](https://github.com/hjdhnx/OpenDsPlayer/releases)；错误目标
  [DsPlayerOpen Releases](https://github.com/hjdhnx/DsPlayerOpen/releases)。

## 2. Drpy2 / Drpy3 的真实桥接与平台范围

### Drpy2：规则引擎不等于独立应用运行时

- 调用链：QjsRunnerPool/QjsWorker 在独立 Dart isolate 中创建 QuickjsEngine，再通过 JsSpider/TvBoxModuleLoader 装载源；JsHostApi 注入网络、取消标签、本地存储和代理函数。规则运行仍依赖本项目 tvbox_core 合约及 host 装配。
  [qjs_worker.dart:10-25](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_worker.dart#L10-L25)；
  [qjs_worker.dart:109-131](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_worker.dart#L109-L131)；
  [host_api.dart:50-68](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_core/lib/src/host/host_api.dart#L50-L68)；
  [js_spider.dart:18-36](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_core/lib/src/spider/js_spider.dart#L18-L36)；
  [js_spider.dart:240-278](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_core/lib/src/spider/js_spider.dart#L240-L278)。
- 同步规则 req 由自有 DartSyncHttpClient 通过 helper isolate、共享内存握手驱动 dart:io HttpClient，避免 FFI 栈内直接 await 导致同 isolate 事件循环死锁；不是可直接搬入宿主的纯 JS 网络 API。
  [dart_sync_http.dart:14-37](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_native/lib/src/http/dart_sync_http.dart#L14-L37)；
  [host_api.dart:73-104](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_core/lib/src/host/host_api.dart#L73-L104)。
- 模块加载是显式 host 功能：静态依赖由 TvBoxModuleLoader 与源缓存读取，预置 pako / JSON5 有单独注入；未识别依赖可能回空模块。不能据此推断兼容 Node.js 或任意 npm 包。
  [js_spider.dart:15-36](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_core/lib/src/spider/js_spider.dart#L15-L36)；
  [qjs_worker.dart:135-170](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_worker.dart#L135-L170)。

### Drpy3：fjs shim + 显式宿主 handlers + ESM bundle

- Drpy3Host.create 直接建 QuickjsEngine，注入 console、Drpy3 shim 与 module loader 后装载 bundle；源代码通过 JS fjs.bridge_call 映射为 Dart req/loadAsset/getProxy/evalModule。边界是宿主定义的少量能力，不是通用 Node host。
  [drpy3_host.dart:41-53](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L41-L53)；
  [drpy3_host.dart:180-219](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L180-L219)；
  [drpy3_host.dart:278-323](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L278-L323)。
- 默认 req 使用 Dart HttpClient，支持 headers、data/body、超时及文本/bytes/base64 响应；失败回传 error header。代理 URL 由宿主注入；assets 读取需宿主 handler。加密/编码能力可见 bundle 内 CryptoJS；drpy2 的专项测试覆盖 MD5、SHA256、Base64、AES、HMAC-SHA1；这不等于 Web Crypto / Node crypto 全面兼容。
  [drpy3_host.dart:55-74](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L55-L74)；
  [drpy3_host.dart:88-130](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L88-L130)；
  [drpy3_host.dart:47-53](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L47-L53)；
  [drpy3-qjs.bundle.js:2001-2017](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/assets/drpy3/drpy3-qjs.bundle.js#L2001-L2017)；
  [drpy3-qjs.bundle.js:2061](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/assets/drpy3/drpy3-qjs.bundle.js#L2061)。
- Drpy2/Drpy3 共用 QuickJS FFI/DLL 插件但有不同 host 与源协议；Drpy3 注释明确旧 drpy2 源不支持它的异步桥（缺 syncReq）。两套不可仅因共用引擎就视为同一兼容层。
  [drpy3_host.dart:311-323](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L311-L323)；
  [pubspec.yaml:135-143](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/pubspec.yaml#L135-L143)。

### Windows / Android 的原生边界

- Windows x64 是真实支持路径：qjs_bindings 接受绝对 DLL 路径或 TVBOX_QJS_LIB 环境变量，默认加载 quickjs_bridge.dll；qjs-win plugin.json 明确 Windows x64 native-lib 与 drpy2/drpy3，并警告插件 DLL 和 Dart FFI ABI 必须同步。
  [qjs_bindings.dart:436-457](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_native/lib/src/quickjs/qjs_bindings.dart#L436-L457)；
  [plugins/qjs-win/plugin.json:1-13](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/plugins/qjs-win/plugin.json#L1-L13)。
- 加载次序是 Windows 市场 qjs-win → files 导入 DLL → exe 同目录 DLL；CMake 只在 Debug 安装 vendored DLL，正式 Release 需要 qjs-win 或用户导入。故“有 Windows DLL”不等于“Release 本体开箱含引擎”。
  [qjs_plugin_manager.dart:22-27](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_plugin_manager.dart#L22-L27)；
  [qjs_plugin_manager.dart:90-118](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_plugin_manager.dart#L90-L118)；
  [qjs_plugin_manager.dart:170-218](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_plugin_manager.dart#L170-L218)；
  [windows/CMakeLists.txt:101-110](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/windows/CMakeLists.txt#L101-L110)。
- qjs-win ZIP 构建脚本把仓库 vendored x64 DLL 复制到插件 zip；这证明仓内有构包路径，不证明当前市场下载、签名或安装成功。主应用 Release workflow 的 Windows 产物是 runner Release 目录的 7z，未在此工作流生成/上传 qjs-win ZIP。
  [build_zip_win.py:1-12](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/plugins/qjs-win/build_zip_win.py#L1-L12)；
  [build_zip_win.py:20-45](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/plugins/qjs-win/build_zip_win.py#L20-L45)；
  [release.yml:222-234](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/.github/workflows/release.yml#L222-L234)。
- Android QJS APK 主要承载 native so；Drpy3 可在 Android 且设置开启时转入 :qjs Kotlin/AIDL 服务进程。源码明确桌面无此 Service 进程模型，Windows 仍是应用进程内 worker isolate；不能把 Android 崩溃隔离能力泛化到 Windows。
  [ext/plugin_qjs/AndroidManifest.xml:1-12](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/ext/plugin_qjs/app/src/main/AndroidManifest.xml#L1-L12)；
  [drpy3_service.dart:176-181](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_service.dart#L176-L181)；
  [qjs_engine_ipc.dart:16-24](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_engine_ipc.dart#L16-L24)。
- 固定快照有 Android arm64 so 和 Windows x64 DLL；文件存在不证明其他 ABI / macOS 具备同一已测试组合。二进制无源码行号，按路径固定到 commit：
  [native/android/arm64-v8a/libquickjs_bridge.so](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_native/native/android/arm64-v8a/libquickjs_bridge.so)；
  [native/windows/x64/quickjs_bridge.dll](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_native/native/windows/x64/quickjs_bridge.dll)。

## 3. 少数高价值候选 / 明确边界

1. **规则测活（候选）**：SiteChecker 逐步请求首页、分类、详情，可选首集 play 探针；逐步记录耗时/错误，以 healthy/partial/dead/not_supported 归类，并给每步超时。测试有评分边界与引擎缺失快返回的断言（本次未运行）。
   [site_checker.dart:28-45](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/site/site_checker.dart#L28-L45)；
   [site_checker.dart:410-515](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/site/site_checker.dart#L410-L515)；
   [site_checker.dart:590-628](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/site/site_checker.dart#L590-L628)；
   [site_checker_test.dart:23-75](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/test/site_checker_test.dart#L23-L75)。
   - 停止会在步骤边界生效，当前 in-flight 调用最多仍等当前 step timeout；不能把这个接口描述为强制中断底层网络。[site_checker.dart:410-414](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/site/site_checker.dart#L410-L414)；
     [site_checker.dart:779-787](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/site/site_checker.dart#L779-L787)。
2. **QuickJS 故障治理（模式候选，非跨端可移植实现）**：C 层 interrupt 让 JS 退栈后再销毁 worker，避免执行中的 FFI isolate 被硬杀；Android IPC 另有限速重启/冷却。桌面 worker 不在 :qjs 独立进程内，宿主风险不同。
   [quickjs_engine.dart:92-108](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_native/lib/src/quickjs/quickjs_engine.dart#L92-L108)；
   [qjs_engine_ipc.dart:22-42](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/qjs_plugin/qjs_engine_ipc.dart#L22-L42)。
3. **崩溃安全存储（通用模式候选）**：box 快照先写同目录临时文件并 flush，再 rename；恢复仅在主 box 为空时做，clear/discard 处理写入竞态，相关测试覆盖快照、清空与恢复。
   [box_backup.dart:79-93](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/utils/box_backup.dart#L79-L93)；
   [box_backup.dart:120-155](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/utils/box_backup.dart#L120-L155)；
   [box_backup_test.dart:25-84](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/test/box_backup_test.dart#L25-L84)。
4. **代理宿主边界（候选，不判定新颖）**：Drpy2 host 给代理 URL / cancelByTag，Drpy3 host 将 req/getProxy 显式路由到应用 handlers；复用的关键是接口边界，不是上游完整应用网关。
   [host_api.dart:50-68](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/packages/tvbox_core/lib/src/host/host_api.dart#L50-L68)；
   [drpy3_host.dart:278-288](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L278-L288)；
   [drpy3_host.dart:41-53](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/services/drpy3/drpy3_host.dart#L41-L53)。

## 4. GPL、二进制插件与构建耦合（风险标注）

- 根 LICENSE 逐字标明 GNU GPL **Version 3, 29 June 2007**；README 亦标 GPL-3.0。[LICENSE:1-6](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/LICENSE#L1-L6)；
  [README.md:10-12](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/README.md#L10-L12)。此处仅标源文件/整体许可风险，不对移植、组合、分发或许可证兼容性给法律意见；需复用前由 Lead 做法律/许可审阅。
- QuickJS attribution 单列为 LGPL-3.0（Operit 衍生 C 层）与 QuickJS MIT，说明为动态库分发且可替换；这不是根仓 GPL 声明的替代，也不能单凭 attribution 判定二进制完整义务。
  [attributions.dart:119-123](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/lib/common/attributions.dart#L119-L123)。
- ABI 不是只搬一个 JS 文件：qjs_ultra 固定 git commit；tvbox_native/tvbox_core 是 path 包；宿主绑定 FFI 导出、QuickJS DLL、插件 version、asset bundle 与 source store。单换 DLL 可能与现有绑定不匹配。
  [pubspec.yaml:26-31](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/pubspec.yaml#L26-L31)；
  [pubspec.yaml:135-143](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/pubspec.yaml#L135-L143)；
  [plugin.json:4-12](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/plugins/qjs-win/plugin.json#L4-L12)。
- 构建生态也固定特定环境和多个 fork：README 写 Flutter 3.47.2、JDK 24、Android SDK/NDK 与 VS2022；pubspec 可见 getx/qjs_ultra/webview/media-kit forks 和 dependency overrides。直接复用前需重新核实其代码许可、版本、ABI 与工具链，不应迁移上游整套依赖。
  [README.md:73-81](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/README.md#L73-L81)；
  [pubspec.yaml:19-22](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/pubspec.yaml#L19-L22)；
  [pubspec.yaml:135-143](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/pubspec.yaml#L135-L143)；
  [pubspec.yaml:164-193](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/pubspec.yaml#L164-L193)。

- **已识别并排除的证据风险**：旧 PC-PLUGIN-DESIGN 把 DLL 写作随本体内置；本轮以当前 CMake 的 Debug-only 安装规则及实际探测分支为准，不修上游。
  [PC-PLUGIN-DESIGN.md:91-99](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/docs/plugin/PC-PLUGIN-DESIGN.md#L91-L99)；[CMakeLists.txt:104-110](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/windows/CMakeLists.txt#L104-L110)。

## 5. 测试、发布状态与不能证明的事

- **仓库存在测试**：drpy3 worker 测试可找 Debug/Release 或 vendored Windows DLL；找不到就标记跳过并提示先 build windows。QJS crypto 测试也在没有 DLL 时 skip。测试文件存在不等于本次测试通过。
  [qjs_crypto_eval_test.dart:87-126](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/test/qjs_crypto_eval_test.dart#L87-L126)。
  [drpy3_worker_test.dart:12-24](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/test/drpy3_worker_test.dart#L12-L24)；
  [drpy3_worker_test.dart:131-144](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/test/drpy3_worker_test.dart#L131-L144)；
  [qjs_crypto_eval_test.dart:22-34](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/test/qjs_crypto_eval_test.dart#L22-L34)。
- **文档/CI 声称**：README 描述 test/analyze 命令；CI workflow 配置 Windows 跑 analyze 与排除 live 的全量 test，release workflow 也声明 Windows 门禁。这证明配置，不证明某个 Actions run 通过。
  [README.md:83-100](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/README.md#L83-L100)；
  [ci.yml:20-46](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/.github/workflows/ci.yml#L20-L46)；
  [release.yml:132-160](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/.github/workflows/release.yml#L132-L160)。
- 快照内 integration_test/drpy3_smoke_test.dart 仍引用 packages/drpy3_fjs_host/assets/drpy3-fjs.bundle.js；该包路径在固定快照不存在，属测试资产漂移警讯，不据此推断所有集成测试必然失败。
  [drpy3_smoke_test.dart:78-96](https://github.com/hjdhnx/OpenDsPlayer/blob/80d6d797ffdb849a1f1b0e8526b0b23b2e31597d/integration_test/drpy3_smoke_test.dart#L78-L96)。
- **本次未验证**：未运行任何测试/analyzer、未构建 Windows/Android、未启动应用/规则、未验证 qjs-win 下载/安装与市场仓、未对规则源/API 做线上探测，也未验证任何平台 DLL 实际加载或 ABI 兼容。Live Release 页只能补充发布页面在查询时可访问；一次 REST 403 按要求未重试。

**事实 / 推断边界**：源码与清单证明所见调用路径、插件配置和 CI 命令存在；“不宜直接复用 / 可借鉴”是基于这些耦合关系的推断，不代表跨宿主兼容、安全性或性能实测。

## 6. 可复用方向 / 不可直接照搬

- 可复用为设计输入：显式宿主端口（HTTP / 代理 / 资产 / 存储分开）、规则测活的步骤报告与预算、写盘的 temp+rename+串行删除；Lead 应按 webhtv-pc 已有隔离和接口重新决策。
- 不可直接照搬：上游 GPL-3.0 实现文件、QuickJS FFI/DLL 及 ABI、Android :qjs IPC 作为 Windows 进程隔离、qjs-win 安装与市场路径、Drpy2/3 bundle/依赖/fork 整包。尤其上游 Windows Release 需单独引擎插件，不能把 vendored Debug DLL 当作 Release 随包证明。
- 明确排除为“新增收益”的上游功能复述：播放器内核、聚合搜索取消与 WebView 嗅探均留给 Lead 用已完成的本地对照裁定；本说明不要求采纳、移植或修上游。

## 7. Lead 对照：webhtv-pc 当前现状与优先级

Lead 复核基线：本地 `webhtv-pc` HEAD `2a7a2bb84ae0f4161984100d2d23340e668654f9`。以下只核对仓内实现和既有产品边界，不运行站源、测试或构建。

- **QuickJS / 不可信代码隔离：不兼容，不能直接接引擎 DLL。** `PRODUCT.md:40-45,83` 明确要求 Spider 进独立进程，主程序不加载不可信 JS/JAR/Python；OpenDsPlayer Windows QuickJS 则在 Flutter 进程的 worker isolate 里执行（上文 `drpy3_service.dart:176-181`），不是进程隔离。即便日后确有 Drpy2/3 用户源需求，也必须把兼容实现放进受监管的独立 sidecar 和现存 ABI/协议中；不能在 UI 进程加载上游 FFI/DLL。
- **现有规则运行时：Node + `tvbox-js-v1`，不可与 Drpy 兼容性划等号。** `spider_router.dart:7-9` 将 `node*` 分派到 `spider-host-js/host.js`；`sandbox_worker.js:31-44` 说明 JS 有显式全局注入、仅经 HTTP(S) `req` 联网、不能访问 `require/process/fs`，而且站源须为同步实现；`tvbox_globals.js:27-52` 明确只实现 TVBox/HTML 规则 DSL 子集。它们不证明存在 OpenDsPlayer 的 Drpy2/3 shim、QJS FFI、source modules 或 crypto API。最值得研究的是**源/API 的互操作矩阵**，不是照搬其运行时。
- **播放器、嗅探和跨站并发搜索已有成熟实现，不计为增量收益。** `README.md:5,19-20,64` 记载 MPV/MDK、本地 Chromium 嗅探与播放器核心；`AppState.searchAll()` 已有站点并发上限、单站失败隔离、旧查询结果丢弃和范围过滤（`apps/desktop-flutter/lib/state/app_state.dart:7614-7648,7778-7788`）。OpenDsPlayer 适合作交叉检查，不是这些功能的缺失补丁。
- **最实际的产品增量：手动站点体检多走两步。** 我们当前明确只检查首页和分类、不验证播放（`README.md:19`）；实现实际请求首页再逐个尝试最多两个适用分类、归纳成功/部分/失败状态（`apps/desktop-flutter/lib/services/site_self_check.dart:232-318`）。上游 SiteChecker 展示按步报告和预算的设计，并可探测详情/首集 `play()` 返回而不等于实播（上文 `site_checker.dart:410-515,590-628`）。若希望改善“站点存在但哪一层不通”的诊断，这是比替换播放器或换 JS 引擎更贴近现有缺口的候选：后续可先研究一个**用户手动触发、明示步骤/限时、最多解析首集播放 URL、绝不开始播放流**的扩展；本报告不主张现在就增加功能。
- **采纳结论：参考价值中高，直接复用/移植代码价值低。** 优先记住站点测活的逐阶段报告与 Drpy 来源能力矩阵；规则宿主仍保留本项目进程隔离，接口自实现。上游 GPL-3.0 实现、ABI/fork 与 Windows 插件分发需先过单独许可和安全边界审查；本次没有做法律判断、没有执行站源，也没有建议把 QuickJS 引入 Windows 主进程。

## 8. 手动站点体检增加详情与首集 play 探针：可行性评估

- **结论：已有 public API 能组合出 home → category → detail → 按站型取得地址候选或 play 返回，但没有可直接复用的受限诊断 wrapper。** 体检阶段目前只有 runtime/home/category；报告 model 已支持逐阶段状态、计数和耗时（`apps/desktop-flutter/lib/services/site_self_check.dart:11-68`）。
- `SiteRuntime` 暴露 home/category/detail/play（`apps/desktop-flutter/lib/services/spider_router.dart:74-105`）；`SiteService` 有 home/category/detail wrappers（`apps/desktop-flutter/lib/services/site_service.dart:146-226`）；play 返回值 API 是 `router.runtimeFor(site).play(...)`。
- 沿用现有分类筛选：`home.classes` 的非空 `typeId` 去重、排除登录/设置，再最多尝试两类、每类 page=1；首期从分类结果按返回顺序最多选一个有效 leaf 样本（`apps/desktop-flutter/lib/services/site_self_check.dart:258-296`）。
- 样本要求有可用 `vodId`/名称，并跳过 `Vod.isFolder`；folder/cate 与 `atvp_detail:` 都可能代表目录（`apps/desktop-flutter/lib/core/protocol.dart:963-1017`）。目录 `folderDetail` 会再展开分类和条目（`apps/desktop-flutter/lib/services/site_service.dart:229-253`）；首期应报告“未覆盖/跳过”，不递归、不盲调首个条目 detail。
- 对 leaf 候选以 `vodId` 加 `VodIdentityHint(vodId,vodName)` 请求 `SiteService.detail`；详情响应只接受身份可确认且非 folder 的 Vod。用 `apps/desktop-flutter/lib/core/playback.dart:16-78` 解析 `vod_play_from`/`vod_play_url`，筛第一条非空 episode URL；实际调用播放入口时，参数用 `line.playbackFlag`、该 episode URL、详情 `vodId`（`apps/desktop-flutter/lib/core/protocol.dart:1087-1141`; `apps/desktop-flutter/lib/services/spider_router.dart:99-105`）。
- 空 home/classification/items、detail 空/无线路/空剧集应分别记 empty/limited/跳过。缺 URL 或明显坏 URL 不能回退成“Spider 返回了 URL”；有合法 parse/jx 指示时应保留“待外部解析”，不能仅因尚未解析出媒体 URL 判坏站。

**要测到哪里，不能混称为“可播放”**

- **首期停止点须按站型分支：纯逻辑得到地址候选，或读取实际播放入口返回；均不执行外部解析或实播。** 不能把 `runtime.play` 当所有站的通用入口。
- **type=0/1/2：** 先用纯 `PlaybackResolver.decide` 判断 episode 直链/相对地址/`playUrl` 前缀，只报告“取得候选地址（未验证）”或“待外部解析”；无播放入口不视为坏站。`buildPlayRequest` 对无 `playUrl` 或前缀形态主动抛错（`apps/desktop-flutter/lib/core/http_api.dart:284-303`），现有 service 正是先纯判定以避免多余请求（`apps/desktop-flutter/lib/services/site_service.dart:624-668`）；仅在确需且声明实际接口时才考虑一次受预算的入口调用。
- **type=3/4：** 必须调用实际 play，检查 `playUrl`/qualities、`parse`/`jx`/headers 返回；保留“播放入口返回候选地址”与“待外部解析”的区别，不能将合理的 parse/jx 结果直接判失败（`apps/desktop-flutter/lib/services/site_service.dart:624-625,693-750`）。URL 结构正确不证明可达、媒体类型、HTTP 响应或能播放。
- 不要复用 `SiteService.resolvePlayback` 做只取 play 返回：`apps/desktop-flutter/lib/services/site_service.dart:647-663,751-770` 对 `needParser` 自动调用 `_runParser`；`apps/desktop-flutter/lib/services/site_service.dart:773-774` 还调用 playbackBridge，可能产生解析网络请求、嗅探/浏览器或桥接副作用。
- `ParseRuntime.select` 本身是纯选择，不联网（`apps/desktop-flutter/lib/core/parse_runtime.dart:1-4,119-201`）；实际执行在 `ParseService`，type=0/4 会启动浏览器嗅探（`apps/desktop-flutter/lib/services/parse_service.dart:351-404`）。首期需要**按站型、不执行解析**的诊断 service wrapper；不能只裸调 runtime.play 绕过 `SiteService._call` 的统一错误/健康口径。
- 进入解析执行只验证解析服务能否产出其认定的媒体 URL，仍不证明播放器成功打开。真正开始 media play 会进入 `PlayerPage`/播放器路径（`apps/desktop-flutter/lib/ui/browse_pages.dart:3388-3414,3459-3462`）；首期不创建 `PlaybackRequest`、不启动 PlayerPage/PlayerController、不运行 parser/sniffer、不下载媒体流 body。
- 只能保证应用的这条诊断调用链没有主动启动上述步骤；**不能保证第三方 Spider.play 内部没有额外联网、流量、认证/session 操作或其他规则副作用。**

**等待预算、取消和副作用**

- `apps/desktop-flutter/lib/services/site_self_check.dart:75-89,148-161` 有一个默认/最大 30 秒的**每站总 workflow timer**，不是每阶段 30 秒；home 和最多两个串行 category 共用此 timer（`apps/desktop-flutter/lib/services/site_self_check.dart:258-299`）。stage 用 `signal.bind`；它停止本地等待，不会必然停掉原调用。
- 推荐保留一个全站预算，最多 home + 2 category + 1 detail + 1 次必要的 play，共五个顺序调用，不给每调用各加 30 秒。按现有最多 100 站、并发 2，若每站都耗尽 30 秒，用户可见等待上限的算术预算约 50 批次×30 秒=25 分钟；这是当前配置的理论排队时间，不是运行时实测。
- 内部默认也不等于外层预算：HTTP `siteRequestTimeout` 为 180 秒（`apps/desktop-flutter/lib/core/http_api.dart:811,833-873`）；sidecar JVM/Java detail 为 30 秒、play 为 90 秒（`apps/desktop-flutter/lib/services/spider_process.dart:1465-1480`）。外层 30 秒到点不等价于这些调用的工作已结束。
- `RequestCancellation.bind` 只让本地 waiter 退出（`apps/desktop-flutter/lib/core/request_cancellation.dart:25-46`）；`CancellableProbeRuntime` 目前只为 home/category 定义取消（`apps/desktop-flutter/lib/services/cancellable_probe_runtime.dart:4-17`）。`SiteService.detail` 只有 `isCurrent` 检查、没有 cancellation（`apps/desktop-flutter/lib/services/site_service.dart:198-226`）；还会先等待 `router.prepareAvailability`（`apps/desktop-flutter/lib/services/site_service.dart:213-225`）；`SiteRuntime.play` 也无 cancellation 参数（`apps/desktop-flutter/lib/services/spider_router.dart:99-105`）。
- HTTP 的 `AbortableRequest` 可 abort，但需 token 传到 HTTP client（`apps/desktop-flutter/lib/core/http_api.dart:853-871`）；不能据此外推当前 detail/play 已可取消。Sidecar `abandon` 是停止等待并发出取消通知（`apps/desktop-flutter/lib/services/spider_process.dart:1108-1126`）；JS/Python host 在 Spider 阻塞 req 时可继续工作，只丢弃迟到结果（`sidecars/spider-host-js/host.js:662-670`; `sidecars/spider-host-python/webhtv_ipc.py:778-791`）。
- **实际后台债务没有统一上界可证明。** 可证明的内层 timeout 是 HTTP 单请求 180 秒、sidecar play RPC 90 秒；不代表取消后的所有底层任务最多再运行相同时间。不同 runtime/用户 Spider 对取消的响应不同，所以不能把 SiteSelfCheck 30 秒说成任务终止上界。
- 超时/重跑后 generation 只拦截旧报告更新（`apps/desktop-flutter/lib/services/site_self_check.dart:136-145`；已有断言 `apps/desktop-flutter/test/site_self_check_test.dart:300-317`）；无 token 的 detail 仍可能稍后完成并由 `SiteService._call` 写入成功/失败健康历史（`apps/desktop-flutter/lib/services/site_service.dart:87-108,115-143,198-226`）。
- 详情/play 会请求用户内容，可能消耗站点速率、凭据/session、播放计数，或触发源内副作用；sidecar play 也可能准备 proxy session（`apps/desktop-flutter/lib/services/sidecar_runtime.dart:391-416`）。当前 UI 已告知手动联网、可能运行用户 Spider、计入健康历史（`apps/desktop-flutter/lib/ui/site_self_check_panel.dart:243-250,359-380,427`）。
- **工程前置（建议，不是已有保障）：** 请求级 cancellation/剩余预算必须贯通 detail/play、HTTP 与 RPC；取消/超时/重跑后禁止迟到成功或失败重新记账，只按已约定的阶段终态记录 health（`apps/desktop-flutter/lib/services/site_service.dart:115-143`）。wrapper 同时持有并释放自己创建的 proxy session/lease；`prepareProxySession`/play 会建会话（`apps/desktop-flutter/lib/services/sidecar_runtime.dart:143-162,391-416`），且新 owner 会使旧 owner 失效（`apps/desktop-flutter/lib/services/spider_proxy_session.dart:70-79`），故需防止干扰在播 session，不能“测完再恢复”冒充无影响。只清理诊断拥有的资源（`apps/desktop-flutter/lib/services/spider_proxy_session.dart:175-198`），不关闭他人 session、不杀共享宿主；这些接口与所有权治理是首期实现成本，不是追加循环就能解决。
- 建议新增独立且默认关闭的 detail/play opt-in，只作用于用户手动选择的本批站点；提示可能请求受保护内容/运行 Spider，不后台、不启动解析/播放器、不记录敏感原始 URL。该边界减少意外触发，不代表零网络副作用。

**model/test 扩展可行性与验收**

- `SiteCheckPhase/Stage/Report` 已有枚举状态、耗时、计数及不可变 stage 快照（`apps/desktop-flutter/lib/services/site_self_check.dart:11-68`），stage start/end 会持续 publish（`apps/desktop-flutter/lib/services/site_self_check.dart:175-229`）；可扩 detail/play 阶段，新增必要计数，保留既有已完成 stages。
- Stub/Fake 验收需覆盖：空 home、空分类、无有效条目；folder 跳过；detail 无线路/空 episode；type=0/1/2 无入口的直链/前缀不误判、type=3/4 parse/jx 保留待解析；bad/missing URL 不启动 parser；timeout、明确取消与 late result 不重复写 health；新 run 不被旧报告覆盖；阶段持续更新且旧结果保留；请求数有限；自己会话释放且共享在播 session 不受影响。
- 以 fake 调用表断言**应用**没有 parser/sniffer/player/媒体流 HTTP 请求；不能用该断言宣称第三方 Spider.play 零请求。现有 tests 已覆盖空结果、分类候选、阶段增量、timeout/cancel 和重跑隔离（`apps/desktop-flutter/test/site_self_check_test.dart:106-147,250-390`）；panel 已有手动开始/取消（`apps/desktop-flutter/lib/ui/site_self_check_panel.dart:192-198,333-363`）。
- 以上是源码与断言可行性评估；本次未运行 tests、analyzer、build、standalone Spider、应用或线上探测。

## 9. 后续实现状态：完整手动体检

本节记录用户随后要求“补齐”的实施，前八节保留为实施前的调研快照，其本地行号与“当前缺少”结论不再表示实施后的源码。方案与任务书分别见 `docs/superpowers/specs/2026-12-01-manual-site-check-parity.md`、`docs/superpowers/plans/2026-12-01-manual-site-check-parity.md`。

- 已实现：快速/全量模式、详情/剧集取样、独立关键词搜索、默认关闭的首集候选地址探针；每步状态与耗时、内容步骤统计、慢速标记、名称/结论/阶段筛选与排序、单站复检、最近报告读取/保存/清除、确认后的失效结果批量屏蔽和已屏蔽站恢复。
- 遵循本项目的安全适配而非逐项照搬：快速模式继续检查首页和最多两个内容分类；并发只允许1–2，每站总预算30秒；范围用“运行时可用/本地Spider”明确本机含义，不能将注册就绪冒充联网可用；“回收”通过配置作用域的可逆屏蔽覆盖实现，不永久删除用户配置或站源文件。
- 首集检查不运行外部解析器、嗅探/浏览器、PlaybackBridge或播放器，不主动请求媒体流。type0/1/2纯判断候选目标，type3/4检查隔离播放入口。Sidecar探针拥有私有进程/session，只清自己；没有隔离合同的Cat HTTP播放检查明确跳过，不影响现有播放。
- 请求级取消与代际校验保护报告和健康统计；本地任务超时/取消后若无法确认底层退出，当前体检实例停止追加本地调用并显示重建体检窗口提示，独立HTTP仍可检查；这不等同于强杀底层代码。
- Store按配置scope的SHA-256文件名分开保存最近摘要，最多100站；白名单不落盘api/ext/header/cookie、原始错误、剧集或播放URL。全文UTF-8上限1MiB，超限明确失败且保留旧数据；保存重试未决/失败时重新读取不能覆盖内存新结果。
- 独立验收已执行：12个相关测试套件共158 passed / 10 skipped（旧POSIX Python fixture），全应用 `puro -e webhtv flutter analyze` 为 No issues found。日志：`.local/site-check-lead/final-integration.log`、`final-analyze.log`。Windows Release 随后构建退出0，`data/app.so` 更新时间为2026-12-01T05:59:23Z（22,053,768字节），SHA-256为`EB1E908F1E7E4B6465853B631C2A2C930D3C5486E16CD89F2D193C3F7CC97D83`；8个体检源码哈希和13项运行文件核对通过，证据`.local/site-check-lead/windows-release-proof.json`。完整桌面套件最终并发运行完成10,571项、跳过55项，但同步服务套件末尾3项未完成，整体exit1，没有断言失败；该同步服务套件随后单独串行30项全部通过，exit0。最终全应用analyze再次为No issues found。保留“并发全量未全绿”的验证边界，不将158项或串行补跑外推成某次全量exit0。此前旧文案断言已按新增模式修正；两处门禁夹具分别适配已提交的禁止设置/备份发送合同（保留真实exporter全部敏感授权断言）与站点可用性异步准备时序，不修改生产行为。
- 视觉：七个After场景在 `.local/site-check-after/`，1024/420宽、深浅主题；实施前旧UI与新增enum接缝不可编译，无可靠整体Before，已明确记录After-only。窄设置浮动标签裁切有同场景Before/After与几何回归，已修复。
- 复核发现的quick未支持误判、超限报告自读失败、本地未确认取消债务、失败重试/reload覆盖、仅qualities返回/样本身份与最近报告上限等均已回到原任务修复，并由独立定向复核确认原触发路径关闭。未运行真实用户站源或进行真实视频起播验收。
