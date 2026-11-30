# TMDB 推荐接口：一手资料核查

核查范围：TMDB 官方公开的 v3/v4 API 文档，以及本工作区 Flutter 客户端的现有调用；本次未使用用户凭据执行真实账户请求。

## 严格的 recommendations 接口：两类、四个

| 推荐依据 | GET 路径 | 官方文档 |
| --- | --- | --- |
| 某部电影（v3） | `/3/movie/{movie_id}/recommendations` | [Movie Recommendations](https://developer.themoviedb.org/reference/movie-recommendations) |
| 某部剧集（v3） | `/3/tv/{series_id}/recommendations` | [TV Series Recommendations](https://developer.themoviedb.org/reference/tv-series-recommendations) |
| TMDB 账户的电影推荐（v4） | `/4/account/{account_object_id}/movie/recommendations` | [Recommended Movies](https://developer.themoviedb.org/v4/reference/account-movie-recommendations) |
| TMDB 账户的剧集推荐（v4） | `/4/account/{account_object_id}/tv/recommendations` | [Recommended TV Shows](https://developer.themoviedb.org/v4/reference/account-tv-recommendations) |

作品级路径以作品 ID 为输入，账户级文档明确说明返回该用户的推荐列表。上述四个文档页面均仍列出相应 GET 接口；这不构成对某个真实账户返回数量或推荐质量的验证。

## 当前账户接入的区别

官方 [Application Authentication](https://developer.themoviedb.org/v4/docs/authentication-application.md) 明确允许 v4 GET 使用 v3 `api_key` 查询参数；不能声称 v4 GET 一律只支持 Bearer。应用凭据能认证请求，不等于已确定应用当前观看者的 TMDB 账户身份。

TMDB 区分应用认证和用户认证。接入当前 TMDB 用户的能力，应走 request token → 用户在 TMDB 授权 → user access token 流程，而不是把应用的 API 读取凭据当成已登录用户。见 [User Authentication](https://developer.themoviedb.org/v4/docs/authentication-user)。

完成授权的 [Create Access Token](https://developer.themoviedb.org/v4/reference/auth-create-access-token) 返回 `access_token` 和字符串 `account_id`；账户推荐路径要求字符串 `account_object_id`。见上述授权接口响应和 [TV Recommendations OpenAPI](https://developer.themoviedb.org/v4/reference/account-tv-recommendations.md)。

接口文档没有说明应用本地观看记录会自动成为 TMDB 推荐输入，也没有公开推荐算法的具体权重；不能仅凭接口名称承诺这些行为。

## 标题口径

所有推荐行统一为 `类型 · 来源`（分隔符两侧各一个空格）：`个性推荐 · TMDB`、`我的推荐 · TMDB`、`个性推荐 · 豆瓣`、`个性推荐 · AI`、`热门剧集 · TMDB`、`热门电影 · TMDB`、`热门剧集/电影/综艺 · 360影视`；顺序为 AI、豆瓣、TMDB 个人/账户，然后按类目交错站源榜与 TMDB 榜。热门三条的来源是 360kan 榜单（`api.web.360kan.com/v1/rank`），不是当前配置的站点。`继续观看`、`追剧更新`、`猜你喜欢` 不属于推荐行，保持原样。契约见 `test/recommendation_title_style_test.dart`。

## 项目现状（2026-11-29 更新）

- 未连接 TMDB 账户：首页使用原本地历史个性推荐（委托既有 TmdbRecommendationService.personal）。连接后优先显示该账户的电影/剧集推荐；若账户成功返回但无可用内容，则回退到同一份本地个性推荐，而加载中/失败仍保留账户态说明，不误判为空。
- 趋势拆为“本周剧集趋势 · TMDB”和“本周电影趋势 · TMDB”，分别使用 `/3/trending/tv/week` 与 `/3/trending/movie/week`，独立缓存与分页；剧集在电影上，整体在热门剧集前。通用 all/week API 仍保留可用。
- 首页顺序：继续观看/追剧 → TMDB个人或账户 → 豆瓣 → AI → 剧集趋势 → 电影趋势 → 热门剧集/电影/综艺。
- AI 复用详情 AiRecommendationSection（新增 `AiRecommendationLayout.home` 展示分支，默认仍为详情样式）；首页与其它推荐行共用 HomeRailView 卡片、间距与 24px 左缩进，历史模式、缓存优先与一次必要刷新不变。语义指纹忽略播放进度/updatedAt；外层稳定 Sliver key 避免前方行异步到达导致相同 AI 请求重启。未配置 AI 时隐藏、不请求。
- 用户令牌仍只在本机独立文件保存，不进入配置同步/备份；账号 HTTP 只走官方 HTTPS。详情/登录/豆瓣网络/实时同步逻辑未改。
- 本轮只读诊断时，本机已绑定账户 tv/movie 推荐均 HTTP200、total_results=0；只输出状态/数量，未输出凭据，未做任何账户写入或实时付费 AI 请求。数量是诊断当时状态，不承诺永久不变。
- 565 相关测试通过，静态检查无问题；具体任务、风险与视觉证据见 `docs/superpowers/evidence/home-recommendations-v2/README.md`。

## 其他相关能力不应混为账户推荐

[Similar Movies](https://developer.themoviedb.org/reference/movie-similar) 和 [Similar TV Shows](https://developer.themoviedb.org/reference/tv-series-similar) 是另外两个作品级相似内容接口。若把 `similar` 也纳入推荐相关口径，上述明确列举的接口合计六个；这不是整个内容发现 API 的总数。
