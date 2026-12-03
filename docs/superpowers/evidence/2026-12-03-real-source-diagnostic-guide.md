# 真实首帧诊断包的日志读法

此包启用 `WEBHTV_DETAIL_WORK_DIAGNOSTICS=true`，修订标识 `workRevision=real-source-v1`。开关默认 false，不改变界面/播放/站源数据；本包为了下一次真实站源采样主动启用。

## 首次渲染 summary
- `pagePrepareUs`：DetailPage 同步准备原始总值；包含嵌套 external/history/favorite 的一部分。
- `externalPrepareUs`：外部字段、短评/评分入口键与来源展示投影的同步前缀，不包含等待网络；评分控制器的其他准备仍在 pagePrepare 中，未单独计时。
- `historyReadUs`、`favoriteReadUs`：实际已发生入口调用的原始耗时与次数（含入口 seed 快路径、收藏与追番读取）；不是新增 SQL 统计或扫描。没有调用输出 none，而非伪造 0。
- `detailLayoutUs`：透明 RenderProxyBox 包裹详情子树的布局总值；可能包含 LayoutBuilder 中的构建，不当作纯布局或独占 CPU。
- 所有值仅来自 `persistentCallbacks` 且帧号精确等于 first_build；idle/postframe 的旧帧号不计入。
- `workAccounting=inclusive_scopes`：不得直接相加，不能减掉这些值就认定剩余时间是哪个模块。`descendantBuildUs=unobserved sharedFrameUs=unobserved` 表示尚未测量。

## 剧照失效原因
`[detail-meta-audit]` 每页最多24条，只记录序号、代际、路由当前性、数据对象是否变动与变化分类；不输出标题/URL/token/原始payload。
- `clear policy_changed`：现有字段被真正清理；`categories` 为下面的顶层索引。
- `clear external_disabled` / `explicit_refresh`：用户策略或显式刷新。
- `resolve inputs_changed`：进入当前请求；仍保留 prior fields 与否由 hasFields 标识。
- `apply current_result` / `no_primary`：当前结果应用；incomingPhotos/providers 能识别“没clear却收到了空/少字段”。
- `drop unmounted` / `generation_changed` / `disabled`：迟到页面结果未应用。

policy 顶层索引：0来源vodId；1名称；2海报；3简介；4地区；5年份；6导演；7演员；8线路名；9线路URL；10tag；11类型；12原名；13TMDB id；14mediaType；15query；16提供方/配置/管线/固定身份等策略；17TMDB展示对象；18external_ids。
- 索引是“哪些组不同”，不是字段内容或单项根因；17是对象身份变化，不自动说明展示内容不同。
- categories=unavailable 表示该次比较没有可用小快照，不能认定所有字段改变。

`[detail-meta-service-audit]` 全服务最多24条，记录共享服务 clear/drop generation。若它先出现 generation_changed，再页面 apply no_primary，就可区分共享服务失效和页面自身取消；不要凭一个空结果行认定原因。

## 已修正但尚未归因用户日志的一条路径
权威 runtime 或 episode_run_time 首项为正时，未参与显示的备用季集时长不再使详情展示缓存改变身份；真实备用时长变为有效值时仍会更新。实际 TV 页面 RED→GREEN：runtime45固定、episodes40→55，resolver仍重新调用，36墙保留直到新字段到达。

用户日志 first-frame98.7/138.8ms尚未复现。下一次真实日志中若 pagePrepare 较小而 detailLayout较大，可定位到详情子树；若两者都小，也不能自动归共享Home，需进一步同帧分段。截图与 FrameTiming 是不同证据，网络/JVM耗时不要混作首帧原因。
