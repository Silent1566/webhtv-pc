# 首页推荐 V2：任务簿、评审与交付

## Verdict: Accepted (superseded contract update 2026-11-29 — empty-account fallback + unified home AI style)

Latest user requirements now implemented: account recommendations with no usable content fall back to the original TMDB personal recommendations; home AI uses the exact home rail cards, gutter and 24px left padding while detail AI keeps its 130x180 layout.

用户要求已实现：未登录保留原 TMDB 个性推荐，登录后账户模式；账户0结果明确显示；剧集趋势在电影趋势上、均在热门剧集前；AI 推荐在豆瓣下；忽略豆瓣网络问题。

## 任务簿

| 任务 | 执行 / 总运行 | Lead 验收 |
| --- | --- | --- |
| 核心模式/历史语义指纹/hasLoaded/安全诊断 | Lead core run 1 | 6 起始回归、集成与最终全套通过 |
| 旧 personal 服务复用/TV 与 movie 独立趋势 | home-v2-tmdb run 1/3，attempts 2/3，4 文件 | 源码/真实 HTTP 边界/旧服务等价性与最终全套通过 |
| 既有详情 AI 的首页 adapter | home-v2-ai run 1/3，attempt 1/3，2 文件 | 61 行 wrapper/16 integration widget tests/缓存/费用指纹与最终全套通过 |
| 首页顺序/导航/空态/早期初始化/视觉 | Lead core | actual HomePage integration、Before/After、最终全套通过 |
| 只读跨模块评审 | home-v2-review run 1 | P2 已重现、修正、重新验证 |

Hybrid；本会话未记录 Session 子模型 allowlist，子任务继承会话模型；未宣称独立 per-task route 已授权。

## 验收证据

- `.local/home-v2-final-acceptance.log`：41 文件，**565 tests passed**，exit 0；所有 Flutter 命令串行，无共享 SQLite 资产竞争。
- `.local/home-v2-final-analysis.log`：本轮核心/UI/adapter/tests **No issues found**。
- `git diff --check`：exit 0。无新增依赖、提交、推送或安装包发布。
- `.local/home-v2-before.png` 与 `.local/home-v2-after.png`：同一 1000x900 暗色确定性 fixture，原混排趋势拆成剧集/电影两行；卡片/主题未重设计。fixture 海报占位不表示实际图片下载失败。AI 新增行使用既有 renderer，另有明暗主题、键盘/缓存/导航测试。

## 已发现并路由的风险

| 发现 | 处理 / 证据 |
| --- | --- |
| 无账户行被误认未登录 | 只读检查真实已绑定会话；tv/movie 均200且0结果，未打印凭据；新增账户加载/失败/空态说明 |
| 混排首屏无法保证剧集位置 | 使用 TV/movie 专用接口、独立游标，剧集行在上；类型过滤与八批扫描规则保持 |
| 匿名模式原 TMDB 推荐被隐藏 | 新 personal 模式委托原服务，四历史种子口径与缓存/排序不重写；登录/退出/历史变化与迟到结果回归覆盖 |
| 新首页 AI 在 bootstrap 前访问 late store | Lead 用真实 AppState 重现异常；AI store 懒初始化，早期未就绪隐藏且不请求；独立 RED/GREEN 与最终全套通过 |
| 前置行异步到达使 AI 同输入付费请求重启（评审 P2） | actual HomePage + real AiIntegration + mocked completion 重现两次请求；外层 AI/账户状态/每行 Sliver 稳定 key；延迟 personal 与 Douban 两场景保持一次请求和同一 Element，22 focused GREEN 后全套565 GREEN |
| 旧混合趋势的测试假设 | 更新为独立 TV/movie 数据与明确测试范围；保留分页、模式切换、缓存、已看/反馈和导航断言，最终全套通过 |
| Flutter 实时 File IO 测试时钟 / 原生 DLL 锁 | 只修测试 runAsync 边界并串行分配测试槽；只处理各自测试作业/孤立测试进程，不删除共享 DLL 或终止用户应用 |

## 不在本轮范围

豆瓣网络/实时同步/退出恢复告警不处理；详情 AI 与 AI 服务原始策略、TMDB 登录、用户令牌保护、主题与依赖保持原实现。未调用真人付费 AI；未做任何真人账号写入操作。只读账户数量是当时观测。当前交付为 dev1 工作区代码，需使用该工作区重新运行/构建才应用到旧可执行程序。

## Follow-up round: empty-account fallback and AI style unification

| Task | Run | Lead acceptance |
| --- | --- | --- |
| Empty successful account -> original personal recommendations, pending/error stay account | Lead core run 1 | 4 focused tests + full suite |
| Home AI reuses HomeRailView cards/geometry and 24px indent; detail default unchanged | home-ai-style run 1/3, 6 files + 8 artifacts | geometry RED->GREEN, 120 child tests, source review |
| Full independent acceptance | Lead | 638 tests passed, analyze clean, diff check clean |

Evidence: `.local/home-empty-fallback-{red,green}.log`, `.local/home-consistency-independent.log`, `.local/home-consistency-final-acceptance.log`, `.local/home-ai-style/` (4 matched captures + 4 logs).

Measured against the adjacent real home rail at the same viewport/theme: 1100x900 card 195x332.5, poster 195x292.5 (2:3), gutter 12, header/first card X=24; 1600x1100 card 234x391, gutter 14.4. Detail AI still asserts 130x180 with no home card.

Routed risks: fallback must not fire on pending/error (tested); account revalidation restores account mode; AI sliver identity keeps one paid request when rails arrive late; enriched AI titles sharing one TMDB id no longer redirect the wrong card (typed identity + title/year key); capture-only transparency and a 2.2e-14px float comparison were test-only corrections.

Limitations: captures use deterministic missing-poster placeholders, not live art. No live paid AI, credential reads, theme edits, new dependencies, commits or excluded-file edits. Douban network, realtime sync and recovery warnings remain out of scope.

## Title style unification (2026-11-29)

All recommendation rows now use one pattern: `类型 · 来源` with a single space around the separator. The user's `个性推荐·AI` example was illustrative; the settled separator keeps spaces.

| Row | Title |
| --- | --- |
| Personal TMDB (not connected) | 个性推荐 · TMDB |
| Account TMDB (connected, has content) | 我的推荐 · TMDB |
| Douban | 个性推荐 · 豆瓣 |
| AI | 个性推荐 · AI（弹窗来源标签与反馈副标题只用 `AI`） |
| Weekly TV trend | 热门剧集 · TMDB |
| Weekly movie trend | 热门电影 · TMDB |
| Hot TV / movie / variety | 热门剧集 · 360影视 / 热门电影 · 360影视 / 热门综艺 · 360影视 |

- Hot rows name their real source: `api.web.360kan.com/v1/rank` (360kan). The user's `360影院` was an example; the actual brand is 360影视.
- Detail page rows were aligned too (`个性推荐 · TMDB` / `个性推荐 · 豆瓣` / `个性推荐 · AI`); previously they used a no-space separator.
- `继续观看` / `追剧更新` / `猜你喜欢` are not recommendation rows and were left unchanged.
- Contract test `test/recommendation_title_style_test.dart` pins every title and asserts each is exactly one spaced `kind · source` pair.

Evidence: `.local/title-style-red.log` (missing `aiRecommendationRailTitle`), `.local/title-style-green.log` (5 GREEN), `.local/title-style-affected2.log` (71 GREEN), `.local/title-style-full.log` (**701 tests passed**), analyze clean, `git diff --check` exit 0.

### Naming follow-up

- Account row renamed `账户推荐 · TMDB` -> `我的推荐 · TMDB` (user choice from five options): "账户" is a technical word and read awkwardly.
- The legacy `AI 推荐` label is gone from user-visible surfaces: the long-press info dialog source label is now `AI` (parallel to `TMDB` / `豆瓣`), and the recommendation-feedback record subtitle starts with `AI`.
- Account status texts follow the new name (`正在加载我的推荐…`, `我的推荐暂时无法加载…`, `重新加载`); the empty-result explanation still says `TMDB 当前账户暂无可展示的电影或剧集推荐。` because it describes account state rather than the row title.
- Contract tests updated: `test/recommendation_title_style_test.dart` pins both `aiRecommendationRailTitle` and `accountRecommendationRailTitle`.

Final label verification: `.local/final-labels-regression.log` — **701 tests passed**, exit 0; `.local/ai-label-cleanup2.log` and `.local/account-row-rename2.log` cover the focused suites; `dart analyze` on all 16 touched files: No issues found; `git diff --check` exit 0; zero residual `账户推荐 · TMDB` / `'AI 推荐'` literals under `lib/`.

### Order and trend rename (final)

User-specified top-to-bottom order, with hot (360影视) and TMDB rows interleaved per category:

1. 个性推荐 · AI
2. 个性推荐 · 豆瓣
3. 个性推荐 · TMDB（已连接且有内容时为 我的推荐 · TMDB）
4. 热门剧集 · 360影视
5. 热门剧集 · TMDB
6. 热门电影 · 360影视
7. 热门电影 · TMDB
8. 热门综艺 · 360影视

- `本周剧集趋势 · TMDB` -> `热门剧集 · TMDB`; `本周电影趋势 · TMDB` -> `热门电影 · TMDB`. The two `热门剧集` rows are intentionally distinguished only by source (360kan ranking vs TMDB weekly trending), which is what the `类型 · 来源` rule encodes.
- Ordering is declared once in `homeFeedDisplayOrder` (`lib/core/home_feed.dart`); `buildHomeFeed` emits its six data rails in that relative order and `HomePage` re-sorts `rails + hot` by the same table, with AI as a virtual slot between 追剧更新 and 豆瓣.
- `继续观看` and `追剧更新` stay at the very top (they are continuation rows, not recommendations).
