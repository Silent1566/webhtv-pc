# 详情首帧评分标签 Windows AOT 崩溃修复

## 目标与不可变约束
用户要求修复 12 月 2 日快速 Home→Live→Home→详情后的实际进程崩溃。保持当前UI布局、评分来源顺序/优先/去重、剧集sliver性能、原始播放下标与历史语义，保留此前所有未提交优化。启动进入Home/站点按需准备不改。不提交或推送。

## 真实根因与验证回路
两份原生转储同 app.so offset0x113E7C5，READ access violation0x7；旧Release SHA B1B9601B…已验证。匹配app.dill/samegen编译wholeappso一致，DWARF定到browse_pages4363评分循环。针对optimized closure的IL：external.identity/kind从guard内部提前到looppreheader，甚至iterator.moveNext之前，null check留在loopbody。此不安全AOT hoist使无external首frame崩溃（不是Dart迟到setState）。

## Topology / 写入边界
Hybrid：Lead核心只改browse_pages评分publication/构建，必要一新UI helper，计最多2production文件。对外契约不变。两parallel子任务：1真实旧Release隔离配置normalUIA Home→Live→Home→detail并给After同command；2一新widgettest文件测试真实DetailPage header/异步publish/late/drop/mapownership。Lead独占Flutterlane，子任务禁止build/testcommands，UIQA只自己的进程。独立readonly AOT结论复核由原dumpchild继续。

## 计划
- [x] 冻结旧Release指纹和Before app.so/source，真实AOT/正常UI流程取得崩溃RED（外部元数据为空也复现）。
- [x] 提前安全计算external来源enum（external?.identity.kind），评分循环只比较enum，去掉loopguard中可空对象字段读取；捕获ratingmap的自有不变snapshot，在当前generation发布，异常/禁用/离页控制不改变正常评分合同。
- [x] Widget first-empty/pending/nonempty、sourcepriority/dedup、alias退休、refresh/pop/replace/禁用晚到以真实visiblechip测试。
- [x] 用相同releasegen复核新IL不在guard前读取optional external.identity；重跑真实Release Home→Live→Home→详情，程序存活且渲染内容，不以debug/widget通过代替native。
- [x] 独立finalreview、serial相关回归+fullanalyze+diff门禁；Releasebuildappso/hash/payload/libmpv与隔离smoke。
- [x] 交付中文证据/验收及归因边界；原现场用户配置由用户复验，不要求计划审批。

## 任务计数
实际navigation QA run1/3（authored≤5files写.local）；headerwidgettests run1/3（单newtestfile）。Lead-core连续执行，不开selfbrief；发现outcontract重新triage，原生产代码不开blind试错。

## 验收记录

旧版使用本地夹具复现 `0xC0000005`。修复版两次进入详情并返回首页，匹配的 AOT 编译图确认先判空再读取来源字段。46 个测试文件、563 项测试通过。独立启动与运行库指纹校验通过。见[诊断与修复记录](../evidence/2026-12-02-home-live-detail-native-crash.md)。
