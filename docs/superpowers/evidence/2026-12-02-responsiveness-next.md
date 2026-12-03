# 性能优化续作：最终验收证据

## 范围与结论
本轮保持既有布局、文案、播放和站源身份行为；保留 dev1 的累计未提交修复，不提交或推送。
源码、测试、复审、Profile 和产物验收均由 Lead 负责；Flutter/Dart 命令串行执行。子任务无 SDK 命令。本会话未记录子模型允许列表，所有子任务使用继承路由。
最终交付路径：apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe（须与整个 Release 目录一起使用）。版本以 data/app.so 指纹为准；早期版本和补充对照不作为最终产物。完整阶段历史保留于 .superpowers/sdd/2026-12-02-responsiveness-next/evidence-stage-ledger.md。

## 已验收的变化
- 详情：TMDB 展示模型在支持的输入范围内按语义复用；每次 build 共用投影；等价替换不撤回外部元数据。只对依赖已覆盖的小型、已就绪、无外部元数据的站源页过滤无关通知，其他情形保守重建。
- 大输入：65 集以上或超过小快照上限时，使用类型敏感、Map 顺序无关的流式指纹，保留摘要和有界身份标记；保持嵌套修改、数值类型、列表顺序、配置和剧集变化的刷新行为。4 KiB 文本分块避免逐 token UTF-8/SHA 转换。
- 首页：相同解码图片及等价请求头的重叠 PNG 导出由 2 次变为 1 次；编码失败、超时和清理保留正确的重试/取消行为。原生图像/codec 留在所属 isolate，字节快照、哈希、传输、索引提交、修剪和清理移到 worker，并保留共享根队列与代际顺序。
- 首页部分失败：部分导出或读回元数据不完整时释放保存去重键，下一次有效投影可补存。没有增加自动重试循环或新计时策略。
- EPG：gzip/原始缓存使用一致解析管线；校验后才发布；异常刷新保留有效缓存；首次调用方频道无匹配时仍缓存本身有效的原始节目单，并保留该调用方错误。

## 独立复审发现与处理
|发现|处理及证据|结果|
|EPG F1：首次无匹配调用未缓存有效节目单|原始/压缩冷缓存 RED 21 成功/2 预期失败；修正后 EPG 54 成功，播放可选性 29 成功|关闭|
|Home S1：部分编码失败仍锁定全部候选键|真实生产调用链：先仅存 work1；旧键逻辑无法补存，修正后两项读回；最终同一夹具旧逻辑重放 RED、恢复字节后 GREEN|关闭|
|Home Q1：原故障用例未进入 worker 发布|已有有效索引后阻断第二次提交临时索引创建，检验旧索引/图片精确字节、孤儿清理及恢复后重试|关闭|
|Detail F1：大输入无关通知清空外部字段|65 集和 2200 节点源数据真实页 RED；指纹后保留字段，同时检验真实修改失效|关闭|
|通知路径指纹计算额外成本|补充旧详情/最终首页对照发现；分块后 100 次 Debug 指纹 137534→105446 µs；最终 Profile 原始 Before 无关通知 30 集 14.767→14.090 ms、120 集 23.892→18.078 ms|已修正，不宣称所有通知加速|
|1200 集测试滚动夹具|原实现和新实现均因一次 3000 px 滚动跳过惰性标题而失败；改为有界 400 px 揭示，保留原 1200 集和线性访问预算|关闭|
所有子实现按每 brief 最多 3 次；task1/2/3 达上限后的 Lead 兜底严格限制在对应任务。审查报告位于同名 task-2/3/4-review.md；不以子任务通知代替 Lead 验收。

## 测试与静态检查
- 最终详情专项：46 成功，包括原 45 个用例及 120 集指纹语义/成本控制。日志 responsiveness-next-fingerprint-buffered.log。
- 最终首页专项：5 文件、80 成功。日志 responsiveness-next-home-final-green2.log；包含实际 worker 故障、部分保存重试和归一化元数据检查。
- EPG 54 成功，播放可选性 29 成功。日志 responsiveness-next-epg-final-green.log / responsiveness-next-live-optional.log。
- 最终风险回归：44 文件、427 成功、1 个既有 Linux-only 用例在 Windows 跳过，退出码 0。日志 responsiveness-next-final-risk-tests.log；这些专项与风险套件相互重叠，不相加为唯一测试数量。
- 最终完整分析：No issues found，退出码 0，日志 responsiveness-next-final-analyze4.log。git diff --check 退出码 0；只有既有 LF/CRLF 提示。
源码/测试 SHA-256：.superpowers/sdd/2026-12-02-responsiveness-next/final-source-hashes.json。冻结前后检查及副本恢复均检验精确字节。

## Windows 原生 Profile
固定夹具：real AppShell/Home 历史入口→DetailPage、本地 HTTP 及实际解析器、30/120 集×3 线路、首次+3 次温热进入，72 窗口、10 张图。
诊断源码 SHA-256 34081bbd5611dee4e8a4851e7268c583d3b8b9f4786c13b6011d19a794fa6169；fixture 4ceb3e96a000d1911ec2dde9adfc91ed65b9e54658ee7c7d1bb2434b0376eeef。
Before：detail-full-ui-before-fallback6；最终 After：detail-full-ui-after-buffered3。最终测量关闭 build/layout profiler，CPU 函数/采样表未抓取。所有 13 项清理标志为 true，Profile 夹具没有未知/逃逸 HTTP。

下表为每窗口最大 native FrameTiming.build 的 3 次温热中位数，不是网络耗时或整次点击耗时：

|每线路集数|阶段|Before ms|最终 After ms|
|---:|---|---:|---:|
|30|首次壳帧（温热入口）|22.914|18.492|
|30|站源完成|19.793|12.294|
|30|元数据就绪/到达|64.882|30.773|
|120|首次壳帧（温热入口）|26.659|22.906|
|120|站源完成|23.680|22.374|
|120|元数据就绪/到达|52.100|34.691|

### 可解释边界
- 用户真实站源 103–121 ms 壳帧没有复现：原 Before 最大 48.189 ms，最终 After 最大 24.235 ms。不能据此说真实站源卡顿已完全解决。
- 部分元数据窗口已具有温热元数据，干预记录为 warm-readiness-check，不把每个窗口都当作新元数据到达。
- 原未分块 After1/2 的通知单窗口较慢且有抖动，已保留；分块后的最终 Before 对比不再重复该回归。旧详情/最终首页隔离对照 30/120 集通知 8.569/13.255 ms 仍低于最终 14.090/18.078 ms，说明更完整语义失效检查并非零成本；这个旧身份门不具备本轮要求的嵌套变化正确性。没有宣称 matched/external 页少了重建。
- 语义等价 Map 强制替换窗口中，playLinesOf 读取从 2→1；真实请求/图像/其他阶段成本不能从 getter 数量推断。
- Timeline 仅逐线程计算排他时间，不加总线程或嵌套 inclusive 时间。边界存在 unmatched/clipped；invalid/crossing 为 0。热点和 GC 记录不是整帧因果证明。
- 10 组原始 Before/最终 After 截图全像素一致，1280×720、DPR1、dark、同滚动位置；未掩码。Lead 已看过两工作量的顶部、剧照、人员、评论、推荐对照。像素证据 detail-full-ui-after-buffered3/detail-full-ui-visual-comparison.json。

## 首页响应性控制（Debug，非 Profile）
实际 PNG 导出等价请求 2→1；变更请求头仍触发新导出。10 个原工作量清理记录句柄/监听平衡。
调用者同步写入 4/13→0；缓存 schema、源字节哈希、读回及并发顺序保持。

|相同像素字节工作量|Before 最大调用循环间隔 ms|After ms|
|---|---:|---:|
|207-byte PNG×3|42.636|6.302|
|207-byte PNG×12|65.652|2.631|
|6 MiB padded PNG×3|149.312|9.729|
|6 MiB padded PNG×12|271.033|12.076|
这是 Debug/Windows 合成控制，不是实际站源的 Profile 收益；worker 启动/编组和原生导出仍有成本。

## 产物与最终二进制验收
最终 buffered Windows Release 构建退出码 0（117.2 s），data/app.so SHA-256 **5050FD6DDD0155570B3AB7F54D47208F8BAFADC833CAEA527CD8031331E40DA3**，22,053,768 bytes。已找到逐字节相同的 .dart_tool 构建缓存 AOT；最终源码哈希和 11 项运行 payload 的哈希均再次匹配。原 4EDDE5BE… 是分块前产物，不作最终交付。
基线 Release 522DB7FD… 的隔离导航通过；最终 Release 的原生导航也通过：uiExit=0、退出前存活、仅关闭测试窗口后 exit=0、0 播放请求。最终代理拒绝 6 个背景 CONNECT，没有逃逸访问。记录 .local/perf-followup/responsiveness-next-native/runs/after-5050FD6DDD01-z_at9i18/result.json。最终程序使用私有配置、临时目录、loopback 站源，验证 Home→Live→Home→Detail 两次，Detail→Settings（偏好及调整搜索线程可见）→Home；不实际播放媒体，不访问真实站源或用户数据。
原生 UI 自动化查询壁钟时间不当作引擎/屏幕呈现延迟。私有代理的 blocked-proxy CONNECT 记录是被拒绝的背景尝试（原基线 5、分块前最终 6），不能写成没有尝试或逃逸请求。
播放器库 libmpv 固定 SHA 88504ee5560942a955405e99dfb5971368e4cf851321f36565bf2a667271db1b 已校验。Python 是项目定义的 python-runtime.zip+bundle.json，离线 lock 校验通过且 Release 字节一致；不要求解包后的 python.exe。
11 项基础运行 payload 已逐文件验证；完整 manifest 为 .local/perf-followup/responsiveness-next-final-artifact.json。未制作便携 zip，不声称真实站源播放完成。
其他工作区 beta 实例路径核验并保留；没有 commit/push/reset。

## 重现与完整账簿
计划 docs/superpowers/plans/2026-12-02-responsiveness-next.md；源码、任务 brief、运行次数、报告、修正、Lead review、控制结果：.superpowers/sdd/2026-12-02-responsiveness-next/。
日志和完整原生数据：.local/perf-followup/；最终摘要 native-final-buffered-results.json 位于任务账簿。
