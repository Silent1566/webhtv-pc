# 详情剧集区按视口渲染与投影复用 Implementation Plan

## Goal / settled decisions
用户“开始完善”承接已完成profile结论，实施两个方向：当前剧集区真正按视口构建/布局，以及未变数据的投影复用。保持现有视觉、内容顺序、尺寸、range上限与标签、线路/季度切换、正倒序、版本聚合、手动/AI绑定、原始source index、history/resume marks和导航/取消语义。不会削弱此前CSP offload/完整性保护，不提交/推送。

## Baseline and acceptance
依据 docs/superpowers/evidence/2026-12-01-detail-render-profile.md：snapshot-free nativeProfile同fixture1280x720/DPR1/dark，30/120集暖content medians28.750/57.760ms；shell3.810/5.456ms，真实用户118ms首shell仍未复现。实现前重新运行同fixture并同场景截图，再与After对照，不使用旧1.17GBCPUtable污染数据。
行为RED：GridView.builder+shrinkWrap在外层ListView中会展开当前range全部卡片；新sliver适配必须减少离屏mountedcards/renderobjects，并能滚到末尾且原始index正确。投影RED：重复无关通知不能重跑episode grouping/card mapping；新内容/线路/season/manual/AI bindings/reverse/aggregation变化必须失效；进度marks仍刷新。

## Topology / write boundaries
Hybrid：Lead冻结TmdbEpisodeStrip可选sliver接口及Profile/视觉测试回路，默认box调用兼容；同一个render子任务完整实现紧耦合的DetailPage sliver接入和projection cache，避免两个child在browse_pages.dart争用。Lead负责文档、profiling/全部Flutter命令、最终review。
冻结seam（实现前TDD）：TmdbEpisodeStrip新增bool sliverMode=false，true可合法用在CustomScrollView.slivers里；旧box/horizontal用法与keys/callbacks不改。初始adapter可包SliverToBoxAdapter保功能，RED验证真正viewportlazy要求；后续child改为同scrollowner的SliverGrid，不加第二verticalScrollController。不能复制整套tile/range逻辑。

## Task 1 — Lead core (run1/3)
- [x] 保存当前production精确baseline以及Releasehash/同场景Profile Before截图。
- [x] 可选sliver接口稳定、默认兼容；真实sliver/range/tilemount/index控制RED。

## Task 2 — coupled render implementation (run1/3; max3)
Boundary UI browse_pages.dart/tmdb_detail_view.dart，必要新core projection helper，新增tests，最多7文件。
- [x] 外层CustomScrollView/sliver统一正文与episode grid；boxheader/stills/recommendation等用adapter，保padding/positions/scroll/keyboard/focus/CTA；horizontal/no-line/navsource保持既有分支。
- [x] projection按真实immutable inputs/version复用，避免每build无条件清空；抓all semantic invalidation，不用mutablelistidentity当稳定version，没有新globalAppState架构。优先page-local有限cache。时间相关progress/ago标记分开重算，不冻history。
- [x] RED→GREEN实际mountedcards/counters，range/reverse/season/manual/AI/duplicate/history/sourceindex/return/resize/all no-line旧测试，保持所有callsite自洽。

## Task 3 — Lead acceptance (reviewrun0/3)
- [x] 独立diff+scope/source behaviorreview，发现defect退子任务，不记录后出包。
- [x] serialFlutter lane（child0test）；相关regression/analyze/diff门禁。
- [x] ProfileBefore/After同fixturecaptureCpuSnapshots=false，记录首shell与content/scroll，不把instrumentationoverhead算收益。Before/After图片同sceneviewporttheme，若Before不可靠明确Afteronlynote。
- [x] 有量化收益才接受，若fixture性能无改进回看或撤回本轮，不继续叠缓存。

## Task 4 — Delivery
- [x] WindowsRelease构建exit0，app.so hash/payload/libmpv核验，独立tempAPPDATA smoke；仅处理本worktreeexe占用，保beta/dev2。
- [x] 中文总结性能/correctness证据与真实118ms首shell未归因边界；无commit/push。

## Final review rework run3/3
The final review identified order-sensitive Map snapshots as an unmet reuse criterion. Same typed key/value content with different JSON insertion order must reuse the projection; nested map ordering is irrelevant, list ordering remains semantic, and int/double scalar distinctions must remain. Rework is limited to the existing private UI projection part and its test. First successful Release was not delivered because this finding remains open. No new layout/UI decision and no global cache/interface added.

## 最终验收结果

实现子任务使用 3 次运行。独立复审确认键序、值类型、缓存所有权和续播目标的回归均已关闭。最终源码 416 项测试通过，四对截图逐字节一致。两种剧集数的内容帧中位数分别为 9.653 ms 和 18.420 ms。最终 Release 指纹、隔离启动结果和测量范围见 [验收记录](../evidence/2026-12-02-detail-episode-rendering.md)。
