# 首页 → 直播 → 首页 → 详情的两次 Windows 崩溃

2026 年 12 月 2 日，两份 Windows 转储均记录了同一条读访问冲突指令。该指令属于详情页构建页头评分标签时的 `_DetailPageState._buildDetail.buildScrollView`。发布版符号将其定位到 `apps/desktop-flutter/lib/ui/browse_pages.dart` 第 4363 行，即 `for (final entry in _extraRatings.entries)`。引发无效内存读取的具体状态仍待复现。

## 当日时间线

| 本机时间（UTC+8） | 记录 |
|---|---|
| 14:33:31.119 | 应用记录点击详情。 |
| 14:33:31.121 | 跨来源上下文查询耗时 1 ms，记录进入详情路由。这是该次进入详情的最后一条应用日志。 |
| 14:33:31.630 | Windows Application Error 事件 91216 记录进程 78268 退出，异常码 `0xC0000005`。 |
| 14:34:00 | 应用重新启动并读取恢复记录。 |
| 14:34:10 | 用户截图时间。 |
| 14:34:18.560 | Windows Application Error 事件 91218 记录进程 73556 退出。转储还原到相同的详情构建调用链。这轮文本日志仅提供首页和后台活动。 |

两个 Windows 事件均指向 `dev1` 的 `runner/Release/webhtv_pc.exe`。现场应用日志在 `%LOCALAPPDATA%/webhtv-pc/logs/webhtv-pc.log`，相应转储在 `%LOCALAPPDATA%/CrashDumps/webhtv_pc.exe.78268.dmp` 和 `webhtv_pc.exe.73556.dmp`。

## 截图显示的历史记录

恢复窗口读取 `%LOCALAPPDATA%/webhtv-pc/crash.log` 的文本。截图中的 `canvas_danmaku` 调用栈与 11 月 23 日的 `RangeError` 相符，当时记录的索引是 400，有效范围是 0 到 8。这份日志的最后写入时间为 11 月 25 日 15:59:44。

## 源码行核验

1. 两份转储均记为读访问冲突。各自故障地址附近的 256 字节在交付的 `data/app.so` 中唯一匹配，文件偏移均为 `0x113E7C5`，往上五层调用地址也相同。
2. 原构建缓存中保留了对应的 `app.dill`。以相同的 Windows x64 Release `gen_snapshot` 生成调试符号后，对生成的文件与原交付文件进行了逐字节比较。两者完全一致，SHA-256 均为 `B1B9601BE70218E126DABE601B7AF01A3F5AF515723A443AB68EFE6A546061A0`。
3. 使用匹配的 DWARF 符号解出以下调用栈。顶层使用故障指令地址，其余各层以返回地址的前一字节查询调用点。

```text
#0 _DetailPageState._buildDetail.buildScrollView (package:webhtv_pc/ui/browse_pages.dart:4363)
#1 _DetailPageState._buildDetail (package:webhtv_pc/ui/browse_pages.dart:4493)
#2 _DetailPageState.build (package:webhtv_pc/ui/browse_pages.dart:3992)
#3 StatefulElement.build (package:flutter/src/widgets/framework.dart:5944)
#4 ComponentElement.performRebuild (package:flutter/src/widgets/framework.dart:5830)
#5 StatefulElement.performRebuild (package:flutter/src/widgets/framework.dart:5995)
```

附加评分异步返回时，现有代码在 `browse_pages.dart` 第 1955 行检查 `mounted` 和请求代数，再发布结果。转储确定了最终执行的评分渲染位置。快速切页、评分返回顺序与无效内存读取之间的因果关系仍待验证。

## 本机复核材料

脱敏的转储摘要在 `.local/perf-followup/crash-20261202/native-fault-evidence.json`，匹配的 DWARF 符号和解析出的 `frames.log` 在同目录的 `verified-symbols` 子目录。原始转储保存在本机。

## 修复与验证

使用隔离配置和本地测试影片，按「首页 → 直播 → 首页 → 查看详情」操作。旧版点进详情后 174 ms 内退出，进程退出码为 `0xC0000005`。修复版连续两次执行这组操作，两次都显示影片标题和简介，并可返回首页。

旧版的 Dart AOT 编译结果将可空外部元数据的 `identity.kind` 字段读取移动到了评分循环之前。读取先于判空和迭代检查。修复在进入循环前用 `external?.identity.kind` 取得来源类型，循环只比较该类型。重新生成的 AOT 文件和修复版逐字节一致。编译图显示判空分支先于字段读取，评分循环只读取来源类型。另用不可修改的副本保存收到的评分结果。测试覆盖外部元数据为空、评分晚到、刷新或离页、来源顺序和去重，以及服务返回的评分 Map 被修改。

共 46 个测试文件、563 项测试通过。测试文件格式化后再次通过 9 项评分回归。完整 Flutter 静态分析、Windows Release 构建、11 项运行文件和目录检查、libmpv 指纹校验及隔离启动均通过。子任务沿用会话默认路由，本会话无子任务模型允许列表。

交付程序位于 `apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe`。版本以目录内的 `data/app.so` 为准。SHA-256 为 `5DEBBF23C435F19B38AB2A1E0963A4DB78CF33F48949A99580C23E6E0743DB1C`。

旧版复现记录位于 `.local/perf-followup/detail-crash-navigation/runs/before-B1B9601BE702-snfdxkso/result.json`。新版复测记录位于 `.local/perf-followup/detail-crash-navigation/runs/after-5DEBBF23C435-57hr5v60/result.json`。最终回归、分析和产物校验记录位于 `.local/perf-followup/detail-header-crash-fix`。
