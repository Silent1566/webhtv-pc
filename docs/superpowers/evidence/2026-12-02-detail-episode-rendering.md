# 详情剧集渲染完善：任务及验收证据

## 最终交付（Windows x64 Release）

启动程序为 `apps/desktop-flutter/build/windows/x64/runner/Release/webhtv_pc.exe`。最终 `data/app.so` 共 22,004,616 字节，SHA-256 为 `B1B9601BE70218E126DABE601B7AF01A3F5AF515723A443AB68EFE6A546061A0`。

### 最终源码的性能对照

固定三条线路。每条线路分别使用 30 或 120 集。Windows Profile 使用 1280×720 逻辑视口、DPR 1 和深色主题。每个数值是三次预热后进入详情页、关闭组件构建与布局插桩时，内容更新目标帧构建耗时的中位数。每次更新由本地夹具提供站源结果。

| 每条线路集数 | 优化前 | 最终版 | 耗时降幅 | 挂载渲染对象数 |
|---:|---:|---:|---:|---:|
| 30 | 21.155 ms | 9.653 ms | 54.4% | 1337 → 698 |
| 120 | 48.751 ms | 18.420 ms | 62.2% | 2196 → 717 |

120 集的三次目标帧耗时依次为 18.42、30.074、11.827 ms。两种集数的页顶与滚动 600 像素处共四对 PNG 逐字节一致。外层视口按需挂载剧集卡片，保留分页、原始播放下标和续播目标。现场约 118 ms 的详情首屏长帧仍待真实站源复验。

### 验收结果

- 38 个测试文件共 416 项通过。完整 Flutter 静态分析通过。
- 最终回归反复交换外层和嵌套元数据的键顺序，卡片实例、AI 映射和元数据映射调用次数均复用。修改嵌套值、键或值的数值类型、列表顺序都会重新计算。原始下标 119 的卡片能滚入并播放，进度变更会更新续播按钮和标记。
- Release 构建退出码为 0。11 项运行文件或目录核对通过。libmpv 校验脚本首次被外层命令误读退出码，随后以独立进程执行，锁定的 DLL 指纹与隔离启动测试均通过。冒烟测试使用临时用户配置，结束后已清理。

原始对照表见 `.local/perf-followup/episode-render-final-comparison.json`，回归日志见 `.local/perf-followup/episode-final-regressions.log`，业务文件和运行库校验证据见 `.local/perf-followup/episode-render-final-artifact.json`、`.local/perf-followup/episode-final-verified.json`。

---


## 范围与约束
用户“开始完善”承接snapshot-freeProfile的热点建议，实施真正viewport-lazy剧集grid与page-local投影复用。保持样式、range分段/原始sourceindex、线路/season/reverse/聚合、AI/manual绑定、history/resume/进度标记、导航和焦点。全部此前未提交CSP等修复保留，不请求审批，不提交推送。

Hybrid：Lead冻结TmdbEpisodeStrip可选sliverMode=false seam、Before测量/visual；同一个detail-episode-render子任务完整实现2UI文件及必要projectionhelper/tests（cap7files/run1of3），避免browse_pages同文件多child写。Lead独占所有Flutter/test/profile/build，child0test。Session未记录allowlist，继承路由。

## 本轮Before与真实RED
当前production精确快照与hash在.local/perf-followup/episode-render-baseline/files.json；Releaseapp.so6C59EAB0D7A891D9...未改。Before profile同fixture1280x720/DPR1/dark、CPUtablesfalse、30/120集每组固定；rawdetail-render-profile-1796182018672.json36windows/23MB，summaryepisode-render-before-summary.json。warmcontrol shell2.847/4.908ms，content21.155/48.751ms，最大57.852ms；不使用前次CPUtable污染数据。
Before视觉top+scroll600两种固定集数截图4张，均1280x720DPR1dark，header/选集range/最近集标记/段间距作为基线。top在header区域，scroll600看5列grid/40range及recentE2。
可选sliverseam初次API插错类导致编译失败已精确纠正，不算behaviorRED；真实viewportRED以兼容SliverToBoxAdapter旧body实跑：120卡mounted120、40range mounted40，要求<30；空sliver/defaultbox通过；fixtureheight180溢出已改240，无生产tile缩小。缓存真实RED是无关notify导致cards list重建且real super.applyAI计数会增加；新增另metadata控制目前single过多元素是fixture假设问题，child修正不为过test改聚合语义。日志episode-render-actual-red.log。

## 进度/验收（进行中）
Before已冻结，child生产writelane放行run1/3；后续GREEN、独立review、串行旧语义回归、AfterProfile与同场景visual待补。旧外层ListView选择器3类测试已纳入回归，不把结构selector失败当可以跳过。

## 归因边界
content布局/投影有actual可证伪热点，仍不证明真实用户118msfirstshell的全部成本。测量改进必须通过同fixtureA/B，真实配置由用户运行新核验产物复验，不用每个局部变化猜称整体已流畅。

## 已放行的当前任务
实际RED两测试fixture稳定后：noop cards identity与重计算失败（合法RED）；120组/40range mounted数量要求<30失败，empty/default通过。生产写lane在Before36window+4截图冻结后放行，同一child warmrun1继续，不把过期blocked通知算失败或新run。metadata控制.single多元素是测试假设错误，child按既有聚合/season合同修正，不能把这条当性能RED。
Lead预留旧outerListView selector适配：detail_dock_adapters_test/source_detail_meta_test/detail_recommendations_test，不与child修改测试范围重叠。只有真实布局接口迁移造成selector无效时改选择器，保padding/scroll/字段/推荐行为断言，不提前删测试。

## run1验收与run2重工
新两文件GREEN1为3pass2fail：cache行为断言通过但progress后Timer0尾巴未pump收口；last119已lazy挂载但tap中心742.2超720viewport，fixture需真正ensureVisible+hitTestable，不能禁警告。range40/最近mark与empty/default通过。
独立viewport review run1无确认缺陷，保sliver/box尺寸、tilecallbacks和padding视图；visual尚未Gate。独立projectionreview run1三项P2：cached原始episodeslist退役清空会hero RangeError；extra int1/double1.0快照相等但aggregation int门不同漏失效；hero映射仍每notify构建seasonmap（reusecriterion未达）。Lead已核对源并回同child run2/3要求实际RED后修，未把风险仅记录后发布。

## run2有效失败回路与兼容测试适配
新两文件run2 RED5pass3fail恰好为retired source list、int/double语义、hero元数据重复映射；原progress/noop与sliverlast/range/empty控制通过，fixturecleanup与hit-test修正有效。原childrun2开始最小生产修正，不延伸新global责任。
旧语义11suite160pass15fail：1nav geometry对sliver本体getRect只能RenderBox，child已允许1existingfixture以实际cardbox reveal保mode/preference；3dock与9recommendation旧ListView root selector在CustomScrollView迁移后无效，Leadreserved3tests改为actualverticalviewport/末footerSliverPadding，不删内容断言；3Task6 fakeSiteService缺router是旧来源准备合同fixture不全，mockedrouter/appconfig补全并dispose，不改生产。所有修正待child稳定后同批测试，尚不称通过。初轮全analyze仅新sliverfixturecacheExtent deprecated，两处将在childrun2按SDK scrollCacheExtent替换。

## run2复审与唯一夹具类型修正
缓存三项真实RED后生产修正：自有不可变episode list并保alias；scalar/mapkey带runtimeType区分int/double；hero映射复用同一line的原始卡片/有限source-index结果，历史目标每次live读取。5个实际cache测试已通过，独立projectionreview run2确认三项closed，无误播回调改变；viewport复审无新confirmedissue。
6文件兼容初跑77pass1compile：仅ScrollCacheExtent.pixels namespace在fixture未import rendering。nativeSDK实际声明const factory在viewport.dart46；子任务仅追加显式rendering import后冻结，不更换cache/网格实现。旧dock/推荐/来源metadata已全部通过，子任务navbox geometry控制通过。最终六文件与完整analyze重跑中。

## 最终行为与static门禁
两reviews run2确认cache三项closed、viewport未引入确认问题。6suite80项通过；其余旧episode aggregation/season/sourceindex/rhythm/menu/name/no-line/nav/dock/recommendation/metadata和新tests13file183项全过。3brace style由Lead在已停childBoundary上只局部包block，不改逻辑；完整analyze No issues found、diff--check通过。Profile/visual After现在执行，与Before同一1280x720DPR1dark、CPUtablefalse、30/120、entry0top/scroll600；生产代码冻结，Release尚旧6C59...，不作新交付。

## 实际性能与视觉Gate
Before rawdetail-render-profile-1796182018672.json与After raw1796188749729.json均nativeWindowsProfile/36windows/CPUtablesfalse/1280x720DPR1dark/3lines/30与120集、当前range合同不变。目标frame每window实际挂载/测量，setup/capture在测量外。
暖controlcontent median：30集21.155→8.041ms（-62.0%）、120集48.751→13.329ms（-72.7%）；120三个warm样本Before39.278/48.751/57.852，After13.329/10.408/27.014ms，不声称全部帧低于预算。首shell2.847→2.364与4.908→4.248ms，仅小夹具，不代表真实118ms已归因。
对应更新后mountedtree：30 2894elements/1337render→1560/698；120 4689/2196→1615/717。变化是离屏卡片不再构建/布局，不是删剧集：末119点击、range40偏移/最近mark/fullnav/history/sourceindex测试均通过。详细对照episode-render-profile-comparison.json/episode-render-after-summary.json。
Before/After4截图（top/scroll600，30/120）PNG字节完全一致，图片SHA和实际视图已由Lead看/核对；同viewport/theme/场景，无视觉回归证据，Gate接受。AfterProfile成功，Profile产物不覆盖Release旧6C59...hash。
13file183项渲染语义测试+完整analyzeNoissues/diff检查通过，额外25file启动/来源/详情/历史/CSP/搜索安全组与finalindependentreview运行中。只有这些Gate与后续Release/payload/smoke完成才交付。

## 最终安全组与构建准备
额外25file启动/来源/详情/历史/CSP/搜索/选择器232项全部通过（episode-render-safety-accepted.log）。与13file渲染语义183项无重叠，共38文件415项，非全仓全量测试声明。完整analyzeNoissues与diff门禁通过；子任务所有编辑停止（run2/3、6files、childFlutter0），最后整轮独立review待回。Profile/visualgate已接受，Release旧6C59...仍保持，准备构建新的业务产物。

## 最后整轮审查P2与run3收尾（暂缓交付）
整轮episode-final-review确认1项P2：extra map键插入顺序变化会改变flattened typed snapshot，业务按键读取却重新group/map。独立日志415tests与视觉/performance都真实通过，但新问题不能仅汇总后ship。Lead已读helper9/19和aggregation342复核，退同child最后run3/3只改private snapshot与既有新cachetest，先真实eq-map-noop RED，再类型/递归/列表顺序保留GREEN。
第一次Release构建137.3s+payload/smoke实际通过，因最后确认问题未闭环不作交付；map修正完成后重新核验源码/测试/新app.so版本。当前原视觉/性能结果仍对应run2，用最终同fixture复核确保变化不引入隐藏成本。

## 最后run3：等价Map实际RED
目标用例在旧run2源码上编译/执行成功后语义失败：episode-map-order-red.log，expect同一TmdbEpisodeCard list但Actual新list，test304。根因是Map.entries插入顺序参与snapshot，业务按typed键和值查找；不是类型变化或编译错误。已放行同child最后run3仅private snapshot/新cachetest修正；nested maps等价顺序、typedscalar/key差异、list顺序控制必须保留。当前构建不交付，待GREEN与最终版本核验。
