# 详情页接入豆瓣影评（长评）：接口实测与实现证据

日期 2026-12-03。路径相对 `apps/desktop-flutter`。

## 一、起点：上一轮的结论是错的

此前判断「影评拿不到」，依据是匿名请求返回 418 与网页跳安全验证（`sec.douban.com`）。
本轮改用**与生产客户端相同的请求头**（`User-Agent: Mozilla/5.0 (Linux; Android 10) …Chrome/120.0 Mobile`
+ `Referer: https://m.douban.com/movie/subject/{id}/`）重测，两个端点都 200。
418 是**缺 UA 的壳**，不是内容不存在。

## 二、实测事实（可复现）

| 项 | 端点 | 结果 |
|---|---|---|
| 影评列表 | `/rexxar/api/v2/{movie\|tv}/{id}/reviews?start=&count=` | 200；`reviews[]` + `total` |
| 影评全文 | `/rexxar/api/v2/review/{review_id}` | 200；`content` 为 HTML |
| 电影样本 | `movie/1292052` | `total=15088`，`title="十年·肖申克的救赎"`，`abstract` 473 字 |
| 剧集样本 | `tv/35588177` | `total=5052`，`title="圆满又理想化的结局…"`，`abstract` 464 字 |
| 全文样本 | `review/1000369` | `content` 2284 字符 / 22 个 `<p>` / 1 个 `<img>` / 正文 1765 字 |
| 剧集全文 | `review/15141694` | `content` 5033 字符 / 正文 2306 字 |

字段：`id` / `title` / `abstract` / `rating{value,max:5}` / `create_time` / `useful_count` /
`comments_count` / `sharing_url` / `user` / `photos` / `type` / `topic`。

## 三、三个会写错实现的坑

1. **返回条数少于 `count`**：`count=20` → 17 条，`count=10` → 8/9 条（剧集同一参数则足量）。
   豆瓣会过滤条目。用「返回条数 == 页长」判 `hasMore`，会让加载更多在还有上万条时提前消失。
   实现改用 `start + 返回条数 < total`。
2. **`count` 超上限静默返回空**：`count=50` → `reviews: []` 且 `total: 0`，HTTP 仍是 200。
   这就是「把接口限制读成没有影评」的来源。页长固定 10（`doubanReviewsPageLimit`），
   服务层再补一条「接口返回空」降级日志。
3. **排序参数被忽略**：`order_by=hot` / `sort_by=time` / `order_by=time` / `sort=time` 返回
   **完全相同**的 7713 字节与同样的 id。请求里因此不发送排序参数。

另：列表只给 `abstract`（473 字，明确截断），**全文必须另取** `/review/{id}`。

## 四、实现落点

- `lib/services/douban_recommendation_service.dart`：`metaReviews`、`metaReviewContent`、
  `doubanReviewsPageLimit`。沿用既有串行队列 / 750ms 间隔 / 7 天缓存 / 403·418·429 冷却，
  没有新开一条网络路径。
- `lib/core/external_detail_meta.dart`：`ExternalReview`、`ExternalReviewPage`、`externalReviews`、
  `externalReviewParagraphs`（HTML → 段落）、`halfStarsOf`（与短评共用半星换算）。
- `lib/services/external_meta_service.dart`：`reviewsByTitle` / `reviews` / `reviewParagraphs`，
  复用 `MetaField.comments` 开关与 `_commentsEpoch` 失效代。
- `lib/ui/external_rating_stars.dart`：从短评抽出的共用星级行（键前缀 `detail-comment` / `detail-review`）。
- `lib/ui/detail_reviews_section.dart`：影评列表 + `ExternalReviewReader` 全文弹窗。
- `lib/ui/browse_pages.dart`：短评/影评 `SegmentedButton` 切换、懒加载、换片失效、打开阅读面板。
- `DESIGN.md` 新增「详情页影评（长评）（2026-12-03）」一节。

## 五、验证输出

```
$ dart analyze <10 个改动/新增文件>
Analyzing … No issues found!

$ flutter test detail_reviews_test 详情页影评测试
+16: All tests passed!

$ flutter test <12 个相关测试文件，含短评/元数据/换源/缺源详情>
+149 ~1: All tests passed!   （~1 为既有跳过）
```

新增/扩展的门禁：

- `test/detail_reviews_test.dart`（16 项）：字段映射、空条目跳过、半星步进、
  「少于页长仍 hasMore」、「翻到末页收起」、「total=0 不谎称还有更多」、
  HTML 转段落（`<p>`/`<br>`/实体/script/style/`&amp;` 最后解码）、列表两个状态、阅读面板两态。
- `test/external_metadata_photos_comments_test.dart`（+3）：影评端点与字段、
  分页参数且**不含**排序参数、全文 HTML。
- `test/external_metadata_service_test.dart`（+2）：`reviewsByTitle` 编排与日志、
  开关关闭时**零请求**。

## 六、未做与已知边界

- **页面级「点标签触发加载」没有自动化用例**：服务、解析、区块、阅读面板都有测试，
  但 `browse_pages` 里 `_ensureReviews` 的点击链路只由既有详情页测试间接覆盖（它们只验证
  标签存在与短评不回退）。要补需拉起整页 + 假网络，成本高于本轮收益。
- **未在真机 GUI 里跑一次真实豆瓣数据**：接口层用 python 直连实测（见上表），
  视图层用 widget 测试；两者之间只有服务层 mock 测试衔接。
- **影评标签的出现依赖短评非空**：整块在「短评为空且影评未加载」时不渲染（沿用原「空区块不占位」
  规则）。豆瓣上「有影评但零短评」的条目极罕见，因此没有为它额外打一次探测请求。
- **`<br>` 当一个段落断点**（而不是空格）：正文里的换行多半是诗句/引文的排版意图。
  代价是段落间距会多出一点。
- **图片不渲染**：`content` 里的 `<img>` 被丢弃，图片与排版保真由「到豆瓣阅读全文（含图片）」承担。
## 七、真机运行日志（2026-12-03 01:04–01:06，`~/.local/state/webhtv-pc/logs/webhtv-pc.log`）

```
01:04:38 [metadata] 外部元数据: 短评 5/75405 来源=豆瓣
01:05:07 [metadata] 外部元数据（已降级）: 影评：本轮无数据（可能被降级，或页长超过接口上限）
01:05:11 [metadata] 外部元数据: 影评 10/976 来源=豆瓣
01:05:24 [metadata] 外部元数据: 影评正文 27 段
01:05:59 [metadata] 外部元数据: 影评 10/976 来源=豆瓣
```

（日志原文是加改动前的措辞「影评：接口返回空（页长可能超过上限）」，见下方第 3 条。）

读出来的三件事：

1. **数据链路通**：影评列表拿到 `976` 条、全文解析出 **27 段**，与接口实测一致。
2. **短评 5 条 / 影评 10 条——两边不一致**（当时影评取 10）。已在同一轮对齐为 5，
   `doubanReviewsPageLimit = 5`，并有测试锁住这个值。
3. **那句降级日志的措辞是错的**：`count=10` 距离接口上限（约 40）还远，
   「页长可能超过上限」把排障引向错方向。同一现象在 4 秒后自行恢复（`影评 10/976`），
   说明更可能是本轮被降级/限流。措辞已改为「本轮无数据（可能被降级，或页长超过接口上限）」。

另外，这次「空 → 4 秒后成功」正好验证了 UI 的取舍：空结果 + `total=0` 走失败态给「重试」，
而不是写成「暂无影评」；如果当时写了「暂无影评」，用户就会以为这部片真的没有影评。