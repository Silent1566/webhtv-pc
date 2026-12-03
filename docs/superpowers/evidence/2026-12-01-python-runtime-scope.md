# Python 发布与 JVM 预检隔离：验收记录

## 范围与决策
基线 `78b97747db849ca79519c1c6638885fe52d6a59b`，dev1 linked worktree。继续性能优化，无界面/功能变更；启动 Home、按需用站、安全复核和文件/配置/传输失效仍保留。未访问真实站源/用户数据，不提交推送。

本轮采用 Lead-Core：Python 发布跨 AppState、Router、命令快照紧耦合；两个只读审查分别检查运行时重用与详情工作，独立最终审查 python-scope-review run1/3。Session 未记录子代理 allowlist，子任务继承路由。

## 可重复证据
- 基线：startup_runtime_responsiveness、current_site_readiness、detail_load_trace 32 项通过。
- 新测试 `python_runtime_scope_test.dart` 用临时 CSP ZIP/manifest、缺失 JVM host、跨 isolate 文件计数，经过真实 SiteService.detail 安全复核；不依赖真实站源。
- RED 三例：直接 Python 发布、JVM 准备途中发布、实际 AppState.refreshPythonEnvironment 发布均触发 2 次 entryFor，期望 1；日志 `.local/perf-followup/python-red.log`，exit1。
- GREEN 三例均 1 次，即第二次不再重查，调用方 isolate 无 entry 读取；与既有 startup suite 合跑10项通过，日志 python-green.log。
- 初步12项安全控制通过：保留 JVM runtime identity、旧 Python 快照不恢复到新未探测版本、direct/local/CatVod 命令替换与不可用结论、文件/传输/通用失效、详情取消。日志 python-controls2.log。
- 更新历史来源回归：旧测试用 type1 HTTP 却要求 Python 更新后 runtime 对象必变；改为 HTTP 保留同时真实历史 Python runtime/command 更新，history-control.log 通过。

## 实现
- LocalSpiderCommand 原 runtimeRevision 只由 Python cache 变更推进；保留该接口。
- Router 记录站点是否依赖 Python；Python 发布仅清理对应 availability/runtime/commands/sidecars，不推进通用 preparation epoch。普通 JVM/Node/HTTP 可复用。
- Availability flights 与 command flights 的世代依据相应站点依赖；JVM worker 不因 Python 变更作废，但 mergeSnapshot 在 Python 世代变更时不导入 Python/CatVod 字段。
- AppState 主 router 与已有历史 playback router 都调用 Python 专属失效；通用 invalidateRuntimes/notifySiteFilesChanged/updateTransport/setCspConfig 保持原用途。SiteService 安全复核与取消检查未修改。

## 审查 / 问题处置
- python-scope-review run1/3 未发现确认的正确性缺陷；补上无预检 runtimeFor 的 Python direct/local/CatVod 安全控制；历史上下文控制也已补充。
- 13文件首轮163通过、1超时：真实Node sidecar用例超过其既有5秒deadline。未改阈值；单例复跑273ms，全current_site_readiness套件21项通过且该例385ms。最终同批重跑167项通过，该例355ms；首轮不计为全绿。
- 新测试初次扩展缺 IPC import 编译失败，已修复后12项通过；不计失败运行作通过。
- UI只读审查发现一次 build 内重复解析线路，以及 runtime审查发现成功CSP worker内两次入口/manifest读取，均非本轮已证实的真实卡顿根因；不扩大为UI重构。

## 最终验收结果
最终串行 runtime/detail/environment/startup 13文件167项通过；search/picker/Home/detail-navigation 8文件58项通过；合计21文件225项，非全仓全部测试。无预检runtimeFor分支最终补测15项通过。完整 flutter analyze --no-pub --fatal-infos：No issues found，exit0；git diff --check exit0。日志 runtime-acceptance.log、projection-acceptance.log、scope-final.log、analyze-acceptance.log。测试if样式提示已修正，不以降级规则消除提示。Release构建与隔离烟测通过，详情如下。旧产物app.so：21889928 bytes，2026-12-01T10:08:51+08:00，SHA256 `0BD7FC055348802339AABFABD47617678513F0530387EB7A07FDCE65CD5F88E1`。

## 归因边界
本轮减少的是可重现的多余预检和缓存重建；预检运行在后台 isolate，不把它当作用户89.2ms build长帧的全部原因。未生成同一真实作品/机器状态的帧级After样本，不能声称首次详情卡顿彻底解决。

## Windows Release 交付
- 构建：scripts/flutter_build_windows.ps1 -Mode release -FlutterBat <Puro webhtv flutter.bat> -FlutterArgs --no-pub；TEMP/TMP为dev1/.local/tmp-nuget，exit0，158.8秒。120秒无输出快照显示gen_snapshot仍在执行，最终成功。
- 产物：apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe；data/app.so 21889928 bytes，2026-12-01T15:24:49.1317062+08:00，SHA256 `01460F88DC2CD12C57EF29489E528453260C1E2F9A0E7387507BF6308042FC46`（不同于旧产物）。
- Payload：flutter_windows.dll、flutter_assets、libmpv、mdk、SQLite、WebView2及Python/JS/JVM sidecar均存在；prepare_libmpv_windows.ps1 -VerifyPath完整性核对通过。
- smoke_windows.ps1使用独立临时APPDATA/LOCALAPPDATA；最终exit0、startup271ms；仅证明隔离启动可交互，不代表209站点真实配置性能。
- 首次烟测本体通过、清理时SQLite仍在退出占用，wrapper exit1；确认仅beta常驻、清理该临时profile后重跑，加入精确dev1进程WaitForExit完成清理。最终profile已删除。beta PID53540及其输出未操作。
- 既有webview_windows CMake CMP0175开发警告仍出现，未影响成功构建，未修改第三方。
- 本轮未提交/推送。保留3生产文件、2测试文件及2文档改动。
