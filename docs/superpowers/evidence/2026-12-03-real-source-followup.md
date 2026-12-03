# 新的真实站源日志 — 诊断证据

提供时间段2026-12-03T16:44:31–59；以下仅记录测量，不保存原始站源URL/账号/内容。

| 指标 | Entry1/run2 | Entry2/run4 |
|---|---:|---:|
| firstBuildFrameMs | 98.7 | 138.8 |
| routeToFirstBuildMs | 2 | 4 |
| routeToFirstShellMs | 102 | 145 |
| first-frame rasterMs | 3.5 | 3.5 |
| mountToShellMs | 100 | 140 |
| runtime_ready（相对detailrun） | 1397 | 67 |
| source callMs | 6832 | 118 |
| first_detail_frame（相对detailrun） | 8388 | 387 |

初始首帧在postframe/来源调用前完成，且Entry1 TMDB为空。网络与JVM首请求耗时不是首帧98.7/138.8ms的解释；详细FrameTiming包含全应用同帧工作，未分离page/descendantlayout/sharedHome。
Frame536 maxTotal4426.7ms由vsync4415.5+build6.2+raster5.1组成；不能说Dart卡4.4秒。
元数据初始0→24→12→36包含真正TMDB身份/可用状态变动；ready后的撤回发生两次仍须确认路由/代际/输入原因。一次撤回紧邻Home扫描恢复，不直接断言bug或归因缓存。
EPG XML single-root错误是响应校验失败证据，不证明本轮缓存回归；不访问提供的内网地址。

现场dev1finalapp1326D586…，源码19指纹与final匹配；当前仅beta进程79600（10:58创建）diskapp0CAB72EF…运行。16:44日志没有businessSHA；不能据时间认定这是final1326D586版本，当前进程也不证明过去日志来源。
两条新只读审计已dispatch run1/3；生产门关闭。下一步根据report冻结最小诊断seam/正确复现fixture，不再用合成测试GREEN直接宣称真实98–139ms解决。

## 本轮已证明的窄路径与诊断
Direct-runtime权威45不变，备用episode40→55导致新dataidentity继而policyclear照片36→12，实际mountedsectionRED已命中。只让未消费fallback不参与cache输入后，freshresolver仍触发且墙36保持/新tag替换；4文件62testsGREEN（非真实日志原因归属）。新diag接口missing-contractRED后完成6scopedtests，含nullableaction一次执行/exception保留/透明布局/timercleanup；三文件57tests及7文件85testsGREEN，全analyze0。
原生optin诊断37ops/17cleanuptrue/unknown0、真实1280x720DPR1; summary有workRevision real-source-v1、page/external/history/favorite/layout的原始µs与次数，未测descendant/shared明确unobserved。合成暖pagePrepare0.7–1.9ms、detailLayout15–29ms只是诊断合同验收，不认定真实100ms是布局。Meta24eventcap，service24eventcap，只输出原因/代际/索引/布尔/计数，无URL/title/payload。

## 最终渲染阶段诊断合同
审查发现last engine frame id不能区分idle与渲染；已限制persistentCallbacks且精确firstframe，新增同frameidle/postframe排除控制，17work+trace tests通过。服务clear100次时，诊断ON只24日志、OFF0日志，8控制在两编译模式均通过。最终source nativeproof2 exit0/37ops/17cleanuptrue/unknown0，9条包含实际渲染scope summary；默认shared/descendant未观察不归因。53风险文件524passed/1既有Linux-only skip，全analyze0；新增服务cap测试单独两开关运行，不混入旧风险计数。
正在构建WEBHTV_DETAIL_WORK_DIAGNOSTICS=true的已核验诊断Release；它修权威runtime稳定性并供用户真实站源日志分段，不声称已修98.7/138.8ms。

## 最终诊断版已核验
Windows Release构建exit0；业务data/app.so SHA256 `5B053F7A112CD31E0B5BCE3707C0CC32E85D02D84DA338D7CF7B3CEC63B64FE7`，22,070,152bytes；明确启用 `WEBHTV_DETAIL_WORK_DIAGNOSTICS=true`，修订`real-source-v1`。13运行载荷逐项哈希与AOTcache匹配，21源码/测试/诊断指纹无漂移。实际二进制Home/Live/Detail/Settings重复导航PASS、关闭仅本轮ownedwindowexit0、无播放请求、beta79600保留。实际隔离Release日志有2条workRevision summary；元数据在该二进制资料库明确disabled所以metadata-audit0，元数据事件另由启用的Profile合成fixture证明。
实际binary本地proxy拒绝9次背景CONNECT，目标仅既有movie.douban.com/api.web.360kan.com，没有真实外部HTTP；不能误称运行应用无外连尝试。受控Profile未知外连0。53风险文件524passed/1既有Linux-only skip，全analyze0；新增cap-test在两开关下各8passed，公共数据不越界。独立审查run2 codecriteriaPASS、firstframeidle归属误差修正，剩余真实首帧与service/callback交互因果待用户新诊断日志，不扩大行为。
入口：`apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe`；详情日志读法见 `docs/superpowers/evidence/2026-12-03-real-source-diagnostic-guide.md`。
