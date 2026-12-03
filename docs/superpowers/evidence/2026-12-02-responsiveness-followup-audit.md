# 18:46 两次启动后的性能优化点审查

## 范围
用户反馈整体较之前好一些，但仍卡顿，要求审查剩余优化点。本轮只读检查当前代码和用户脱敏日志，不再次凭临近事件推测UI阻塞，不修改生产、不构建新包。Release app.so SHA522DB7FD1D74B37AF53516145684B5B90BE527A418DC23C8B514882152BCBBD1已现场核验，当前HEAD78b9774未提交累计改动保持。

## 日志事实
两次启动interactive608ms和385ms，不同缓存/进程状态，不构成严格A/B。首轮点击到详情内容约2802.677ms，第二次约459.314ms，站源调用1435→110ms、runtimeReady由详情run起点1140→41ms，但UI首shell109→128ms、首framebuild103.4→121ms，内容更新最长build90.1/120.4ms。数据等待减少并不等于渲染已达帧预算。
首frame的raster3.8/4.9ms远小于同frame的build103.4/121ms；以build阶段为下次剖析重点，不相加跨窗口独立max。Userlog第二entrysameframe131ms=6vsync+120.4build+4.5raster，独立maxRaster19.4不能拿来做差。
直播缓存返回2599频道/73组，elapsed0ms仅代表loader缓存命中，不是直播页面build为0。两次返回同无效XMLTV，Expected single root at1:25，属于EPG数据/解析失败，不直接证明应用卡顿。设置点击仍无timestamp。

## 调度
L2-Clear只读Fan-out：detail-render-followup-audit、home-background-followup-audit、live-epg-followup-audit各run1/1，分别限制detail/Home/live边界及最多2层相关依赖，0编辑/运行应用/Flutter/网络请求；Lead保管文档、独立接受事实。Session未记录子任务modelallowlist，沿用会话路由。

## 待审查的三个方向
详情真实首screen构建和metadata36图/credits/text；Home在非可见route时的任务/缓存开销与重复hot快照；大频道表UI工作和错误EPG结果缓存/重试。所有建议分已确认无效工作/需Profile候选/仅datafix三类，不能从syntheticprofile直接扩推真实103–121ms根因。

## Home只读审查 / Lead接受的事实
原child run1/1返回，0改动/执行。Lead已核对以下实际代码：
- home_hero_session.dart:2014-2015同投影分别请求startup和session持久化，前3张/前12张候选重叠，分别调用同一个encoder.encode；home_hero_startup_image.dart:14-42每调用创建export并toByteData，无key级inflight/result复用。这是重复export请求，不能说已重复联网/解码或定量解释UI慢。需计导出次数/字节与scope+URL+headers，再考虑共享成功结果和独立pending取消重试。
- home_hero_startup_cache.dart:132-148读校验已经worker化，不重复建议已做优化；save:151-225仍普通async队列，copy/hash/index encode/同步commit:361-378（flush+rename）在调用isolate。需测export/native codec/bytehash/commit分别的wall/CPU成本，worker seam只考虑bytes/JSON/filesystem，不能将ui.Image随意跨隔离传递；原事务排序/原子发布/校验需保。
- search_suggest_service.dart:239-251每hotRank调用都读缓存，345-367两层JSON和列表重建；Home本身已有6小时TTL，_syncContext:1848-1868会依scope/revision合法失效。所以多次fresh_cache日志证明重复parse路径，不证明相同payload或TTLbug/重复联网。先关联caller/context reason/payload freshness再谈bounded parsed reuse。
现有可见性/代际/取消守卫已工作，不从Pythonready日志或scan发生在点击之前直接推UI被阻塞。

## 详情与直播审查 / Lead复核
两子任务各run1/1，0编辑/应用/网络/Flutter执行。Lead独立读取以下具体实现，接受为source evidence，不称已定位103–121ms整帧根因。
- browse_pages.dart:2202-2215每次AppState/TMDB通知均清history projection并setState整页；进度专用监听:2249已有player-route suppression而普通监听没有。tmdb_state.dart:354-369每detailData getter构造model，browse_pages:4091和4514重复取。候选是相关性过滤/稳定metadata投影复用，必须保持favorites/follow/errortoast/settings/history/身份变化和返回补刷新；先Profile真实AppShell+source+images路径，再用真实conversion/build计数锁住无关通知。
- 外部metadata key browse_pages:2053使用tmdb.detail.hashCode，变化后:2056-2057清旧external/fields并再resolve。原用户日志同影片表现36→12→36剧照与再次聚合，确认显示/请求churn，是否同query/identity/pipeline值仍相等需实际控制；不能只按vodId/Mapidentity决定复用。真实identity/权威线路/重写ID/覆盖/配置改变必须失效。
- trailingContent在browse_pages:4414-4419单adapter/Column，所有metadata/comments/recommendation sections一起挂载；photo/cast行已有横向builder，36张available不是36张都decode。候选将footer按纵向viewport分段，必须有带36photos/credits真实DetailPage fixture与下滚/末图/person动作/BeforeAfter图片。冷首shell计数0图，所以单凭图数无法解释首帧103.4ms。
- live_page.dart:698-708仅初始化或playlist实例变时展平2672rowrefs；:733-738与897-903已有fixedextent ListView.builder，不能重复建议“加builder懒列表”作为已确认改进。allChannels重复flatten和EPG标签查找只为性能候选，先2599/73fixture区分projection与可见rowbuild，缓存loader elapsed0不等于UI0。
- epg_service.dart:130先write raw再131decompress/132parse，:108-110cachehit直接parse原始cachedbytes，不解gzip；_readCache:224-240只看日期/大小/TTL。这是代码确认的缓存一致性缺口（可能留坏XML或gzip cache-hit失败），尚未运行针对两次load的回归；该错误EPG源本身返回非有效XMLTV仍属于数据问题。修复优先validate-before-publication、统一hit/miss解压/解析，保旧validcache和manualforceRefresh，EPG不得变成播放前置。重复failure可评估短期cooldown，但强制刷新必须绕过、sharedfetch与callerchannelmapping要分开。

## 优先级与后续验证建议
1. 第一优先：真实详情首shell/内容build长帧的Profile调用栈，包含真实fullUI、后台与metadata，不再用排除这些工作的简化夹具宣称根因。当前用户103.4/121msbuild远大于raster，冷暖都慢且warm数据等待110ms，值得首先投入。
2. 第二优先：详情无关通知的全页重建与重复detailData转换、同语义元数据重新resolve/临时撤图；先计数与controlledsamevalue/mutation测试，数据归属/安全失效保持。
3. 可以正交推进：Home重叠PNGexport共享与成功落盘签名、hash/JSON/flush事务worker隔离，但先测真实各阶段CPU/墙钟；不能无脑保pendingkey或移动ui.Image跨isolate。
4. 独立正确性小修候选：EPG有效性/解压cachepipeline与重复错误冷却；它能减少无效工作，不是已证实详情或全应用卡顿原因。直播列表已经lazy，不投入重复重构。

## 审查结论与交接
还有可优化点。当前Release522DB7FD...未改，本轮没有生产编辑、新测试执行、新包或提交。该轮交付是证据分级和下一轮工作优先级；已确认的是具体重复工作/缓存结构，未确认的是各自对实机长帧的贡献。两次启动不同warmstate，不作严格版本A/B。用户主观较好与warm等待2802.677→459.314ms相符，但真实首帧121ms仍不足以叫流畅。
优化下一步必须先取得实际profile/control，把哪些已完成、哪些仅候选清楚区分；不继续改缓存→出包→用户猜测的循环。
