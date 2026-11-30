# 首页推荐模式、双趋势和 AI 区块调整

## 已确定 / 依据 / 排除 / 完成条件

- 已确定：未连接 TMDB 时显示原本地历史 TMDB 个性推荐；已连接时显示账户推荐，仍允许电影/剧集混合。
- 已确定：趋势拆为剧集在上、电影在下，整体紧接热门剧集之前；AI 推荐在豆瓣推荐之后、趋势之前。
- 依据：本机已绑定账户 tv/movie 推荐只读 GET 均 HTTP200、total_results=0；账户空结果应明确提示，不以本地推荐冒充账户。AI 沿用详情缓存优先/过期或输入变化时一次自动刷新。
- 排除与完成：不处理豆瓣网络、realtime、恢复告警，不改登录/详情 AI/主题；验收模式切换、双类型独立分页、空态、AI费用去重/缓存/导航、Before/After 及回归。

## 接缝

TmdbHomeRecommendationKind 保留 account 与 trending（本轮明确为电影趋势），新增 personal 与 trendingTv。Provider.load 的分页 interface 不变。Provider 构造新增可选 history callback、cacheDirectory；personal 委托原 TmdbRecommendationService.personal，不重新实现排序。趋势分别使用 /3/trending/tv/week 与 /3/trending/movie/week；TmdbService.trending 新增可选 mediaType，默认 null 的旧 all/week interface 保持可用。

Core 的 tmdbHomePersonalIdentity(seeds) 统一哈希 title/year/type/id/audio/short-drama 内容，不包含进度/updatedAt。AppState.homeTmdbRecommendationSeeds 暴露原四历史种子口径。Home row state 只加载当前 personal/account 模式及两条趋势；账户变化同时作废两种推荐模式，保留趋势和豆瓣；历史变化只作废 personal。每行有 hasLoaded/error/loading 以展示账户0结果原因。新增可选安全 diagnostics，不包含任何凭据。

HomeAiRecommendationSection 是首页 adapter：内部复用 AiRecommendationSection(seedTitle:'')，监听 AI readiness/有意义输入变化，按现有 RecommendationCachePolicy 的 provider/history/站点指纹重新挂载，不按播放进度或 updatedAt 刷新。未配置时不占位、不请求；新鲜缓存不付费刷新；失败保留缓存；已看/反馈/详情与搜索导航沿用详情约定。

## 顺序

Hero → 继续观看 → 追剧更新 → TMDB 本地或账户推荐（账户空结果保留说明）→ 豆瓣 → AI → 本周剧集趋势 · TMDB → 本周电影趋势 · TMDB → 热门剧集 → 热门电影 → 热门综艺。无数据的普通行沿用隐藏策略。

## 源码依据

- lib/ui/ai_content/ai_recommendation_section.dart:29-168,253-281：seedTitle 空为观看历史，缓存优先、fresh不调用、失败保留缓存。
- lib/core/ai_content/recommendation.dart:387-413：AI 指纹忽略更新时间，只摘要片名/年份/类型与配置/站点。
- lib/services/tmdb_recommendation_service.dart:125：原 TMDB personal implementation。
- lib/core/home_hot.dart:77-80：热门顺序本来就是 TV/movie/variety，本轮保留。
- lib/state/home_hero_session.dart:1767-1779：旧模式只取 account，导致未登录无旧推荐。
