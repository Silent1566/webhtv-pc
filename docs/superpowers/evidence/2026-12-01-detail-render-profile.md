# 最新包体感更卡：测量记录（进行中）

用户22:58日志为22:38构建版本，现场核对app.so SHA256 `6C59EAB0D7A891D93106DF080D8301A4148E100AEB0835A793A4949707EAC400`。这次click→shell132ms、lookup2ms；首内容在detail run开始后3136ms，即click后约3269ms；来源prepare从run55ms到1333ms（约1277ms），服务安全复核2ms、runtime取得0ms、source call1662ms。两处独立最长build约118.6ms（首shellframe250）和118.5ms（contentframe390）。本次没有12.5秒vsync样本，不表示整体已流畅。

与19:43样本相比：prepare区间12706→1277ms、first_detail14614→3136ms，但机器状态/点击时机/首轮运行时不同，不作严格A/B收益。用户这次是启动后约9秒点击；前次约1秒多；背景CPU与缓存暖度可能不同，不能归咎用户或据此证明修复优劣。

构建重复解析削减是行为测试事实，不证明118ms根因已修。新CSP worker隔离可修已复现的主线程I/O饥饿，也仍不能去掉冷Java/站源等待。本轮不继续修改生产或生成另一新包，先由isolated真实Windows profile fixture查CPU/build/layout独占热点。原始系统Windows未响应与这次build慢帧仍要区别。

Topology Hybrid：detail-render-profile仅最多2新diagnostic files，Lead运行profile/核对结果；无真实配置或站源访问。所有既有未提交改动保留。

## Profile run1实际结果
Lead通过puro webhtv flutter drive --profile -d windows --no-dds --no-pub运行，native Profile编译224秒成功，kProfileMode断言通过、VM Service连接。测试在baseline-route inventory的Finder未建立时抛Bad state:No element（harness177/393），没有有效profile数据，不归因集成插件warning，不算性能结论。已回原child run2/3修fixture首路由/测量pump；生产不改。已交付Release app.so SHA6C59EAB0...保持不变，beta进程未动。

## Profile run2实际结果与最后回路
原Profile fixture路由挂载问题已通过；native Profile再次成功编译268.3s，VMservice连接且模式断言通过。测试在_UiState.prepareEntry调用base tmdb getter时失败：AppState._ensureTmdbIdentityService引用未初始化_database!（app_state.dart5025，harness96），没有有效measurement artifact。该失败是no-bootstrap诊断夹具依赖不完整，不是生产新回归。
已退原子任务run3/3仅初始化完整UI-facing TMDB测试状态/依赖，全部生产文件/已交付Release不改；每轮按真实错误收窄，不把空数据或失败当成流畅。最后run仍不足时交回诊断限制而非继续产物猜改。

## 最后run3执行检查
诊断夹具通过静态API检查：没有类型/编译错误；仍有6项仅限未交付诊断文件的unused import、transitive vm_service引用和字符串风格提示，不作为全项目静态通过声明，也不改生产依赖。真实TmdbState采用内存identity/season stores与disabled服务，no-bootstrap避免真实DB/站源。Lead最后执行Profile run3，APPDATA/LOCALAPPDATA隔离到临时profile；已交付Release SHA6C59EAB0...执行前核验不变。该run必须实际得到有效frame/Timeline/CPU数据才形成性能结论。

## 首次有效Profile与数据质量判决
run3成功，36windows，nativeAOTProfile/dark1280x720DPR1真实routeframe。raw1167270159bytes，每windowCPUfunctiontable29731–29781条，在trace外getCpuSamples后全部保留进windows，影响后续GC可能，故拒收为完整生产rootcause结论。Lead流式建立windowranges，每window31.8–34.8MB逐一parse+exclusive summary，不一次读取1GB，未dump原数据。
无build/layoutflags的暖shellmedian30/120为7.359/6.716ms，均未复现真首shell118ms；contentupdatemedian49.323/105.728ms，120暖样本91.979/105.728/130.020ms。但第三次120样本前已有22/24巨型CPU表记录保留，serialized676/736MiB不是heap/RSS，不能把GC/allocations都归生产，也不能只按集数推算收益。独立child数据质量复核承认此confound。
Lead按R8仅接手本诊断任务（子任务3runs已终了、数据质量未通过），保存exactoldharness后只加DETAIL_PROFILE_CPU_SNAPSHOTS=false分支，关闭逐windowCPUquery/保留，保持CPU采样/正常Timeline和同夹具窗/顺序。再次同条件nativeProfile retention-control运行中；不改生产代码/不构建用户Release。

## 最终retention-control实测
Lead task-scoped诊断收尾只关闭逐窗口getCpuSamples获取/保留，CPU采样本身/标准Timeline、窗口/顺序/fixture不变；nativeProfile成功exit0，36windows、每window1pump/1identifiedframe、targetFrameNumber精确匹配，allCPUtable omitted。原数据23,032,625bytes，summary319,220bytes（正常有界reader成功），输出retention-control.log/1796144761280(-summary).json。
Warm flags-off shell30/120 medians3.810/5.456ms，warmcontent28.750/57.760ms；120样本57.760/72.761/53.991ms，最大control76.064ms、>=100ms为0。flags-on对应shell10.969/9.573、content60.665/83.292ms，插桩/顺序差异不能作为精确overhead估值。不相加跨线程Timelineexclusive；1个30on窗口有2个未闭begin，正交1秒CPU截图已省去，短窗口不能给函数rootcause。
该结果否定“首次大捕获105–130ms就是干净业务成本”结论，说明捕获保留/机器负载是confound；仍不是生产A/B，因为nativeProfile保留普通VMtimeline/profiler并stub掉database/metadata/background。首shell这轮最大11.008ms，未复现用户118.6ms；内容更新量增大从28.75到57.76ms且mountedtree从2894/1337到4689/2196，段落布局与DetailPage projection是下次可证伪热点，不证明整次主观卡顿来自集数。
实际站源冷准备约1.28秒+站源调用1.66秒未纳入此UIfixture，不得以fixture低shell耗时排除实际用户前台长帧。生产代码未修改、已交付ReleaseSHA6C59...逐次保持不变，beta和dev2进程未操作。

## 最终诊断判决 / 交接
独立只读续核确认snapshot-off36window数据，旧大捕获不能用于生产rootcause；末次无flags-off>=100ms，first-shell118ms仍未复现。全summary14个未配对begin/1个end，crossing/clipping0；不能用未完整event的exclusive总和解释整帧。旧1,167,270,159byte raw已压缩到60,760,043byte.gz，解压字节数完整验证，删除仅本任务未压缩重复文件；旧range offsets对应解压流，旧小summary保留。snapshot-off原23MB/summary319KB保持，可用于独立复查。
源码进一步确认：browse_pages.dart:4260外层ListView正文Column；_buildEpisodes:5097–5156每次重新生成排序/组/卡片投影；TmdbEpisodeStrip当前range只渲染相应entries，但gridMode下tmdb_detail_view.dart:1397–1417是shrinkWrap true、NeverScrollableScrollPhysics的内嵌GridView.builder，builder不等于viewport惰性，卡片/段落布局体量仍是明确可测优化方向。不能仅凭结构断言用户真实118ms全由它产生，也不推荐删range/卡片降低功能。下一实现应以固定fixture验证内容投影复用和真正视口级惰性布局（如同外层sliver体系），保持原始集index/选择/历史定位/视觉，并测同场景Before/After。该改造未在本轮执行。
本次交付是测量结论：最新实机慢包含冷准备1.277秒+调用1.662秒和UI首shell/content约118ms；原CSPoffload减少的是同步阻塞，不减少站源/宿主的真实总工作。没有严格同配置A/B证据证明新版整体更慢或更快。纯UIfixture关闭数据库/metadata/fullapp背景和真实源，未复现首shell118ms，因此还需真实全app CPU剖析来归因这一部分，不能用几毫秒shell排除用户体感。
本轮生产文件未编辑、未构建新Release、未commit/push，当前已交付Releasehash6C59EAB0D7A891D93106DF080D8301A4148E100AEB0835A793A4949707EAC400保持。Profile仅诊断产物。独立review与Lead验收完结，无未闭环本轮修改缺陷；已发现的根因证据不足向用户明确交接，不继续猜改。
