# 首页 TMDB 账户推荐与本周趋势

## 已确定 / 假设 / 排除 / 完成条件

- 已确定：本次加入 TMDB 连接与退出；首页账户推荐与本周趋势两行独立；每行允许电影、剧集混合；未连接隐藏账户行。
- 假设：趋势使用 week；沿用现有主题、卡片、空行隐藏与横向分页；浏览器授权后由用户回到应用点击完成连接。
- 排除：详情页推荐改源、历史/评分同步、popular/discover、强制登录、改主题；不把应用 API Key 或 Read Token 冒充当前用户。
- 完成条件：混合类型/去重/分页、冷启动、账号授权/退出/重启恢复/失效/迟到响应、账号缓存隔离及既有首页与详情回归通过。

## 认证与持久化

v4 GET 官方支持 api_key（https://developer.themoviedb.org/v4/docs/authentication-application.md），但它不提供应用当前观看者的已授权身份。采用 request_token -> 浏览器授权 -> POST /4/auth/access_token（https://developer.themoviedb.org/v4/docs/authentication-user.md）。授权 POST 使用配置的应用 API Read Access Token，生成的用户 access_token 只用于官方 https://api.themoviedb.org 的账号请求，不经过可配置代理。

账号模块使用独立本机文件 `<configDir>/tmdb_account.json`，不写 settings/config JSON；现有备份明确选取数据库、配置及 settings 文件（lib/services/backup_service.dart:103-107），因此账号文件不随配置同步/备份。序列化写入由模块独占，失败安全退回未连接。日志、异常、缓存键不包含原始令牌。退出立即清理本地身份，远端撤销失败不阻止退出。

## 模块与接缝

- TmdbAccountService 是深模块：封装用户授权、账号生命周期、持久化、代际检查、官方账号 GET 和安全错误；调用者不直接处理用户令牌。
- TmdbHomeRecommendationProvider 是首页专用 interface，按 account/trending 加载 RecommendationPage；详情继续使用 DetailRecommendationDependencies。
- 账户候选来自 movie 与 tv recommendations，保留各自上游顺序并交错合并；一类失败不丢弃另一类成功数据；401/403 使当前会话失效。
- 趋势来自 /3/trending/all/week，只保留 movie/tv，过滤 person、无有效身份及成人内容；不强制每页各占一半。
- 每次 provider.load 最多扫描 8 个上游批次，预算按调用重置、不累积；耗尽但仍有上游时以 scan_budget 标记返回可继续游标，不伪造网络错误。
- 每行独立分页、失败和缓存；沿用首页已看/不感兴趣与可达导航处理；账号变更即清空账户行，迟到响应丢弃，趋势不依赖观看历史。

## UI

设置页在现有 TMDB 应用凭据区域增加账号连接区：未配置应用 Read Token 时说明用途并禁用连接；请求授权后可重新打开浏览器、完成连接、取消；已连接可退出。错误为就地安全文案，不展示令牌或原始 URL/响应。首页标题分别是“账户推荐 · TMDB”和“本周趋势 · TMDB”。
