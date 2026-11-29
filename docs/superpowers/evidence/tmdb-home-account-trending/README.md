# TMDB 首页账户推荐与本周趋势：交付与验收

## 评审结论

**Accepted.** 首页使用独立的账户推荐和本周趋势；电影/剧集可混合。账号连接、取消、完成授权、退出、本机恢复与失效清理已实现。未连接隐藏账户行；仅 API Key 的用户可使用趋势。详情页推荐源未改，未加入历史/评分同步、popular/discover 或新依赖。

## 使用方式

1. TMDB 设置中的 API Key 或应用 API Read Access Token 可用于趋势。
2. 连接账户时须保存“API Read Access Token（应用）”并启用 TMDB；点击连接，在系统浏览器登录/授权，回到应用点击完成连接。
3. 账户请求使用返回的用户令牌及字符串账户 ID，只走官方 HTTPS；用户令牌只在本机独立文件保存，不进入配置同步或备份。

## 独立验证

- `.local/tmdb-final-acceptance.log`：32 个测试文件、**454 tests passed**，exit 0，串行执行账户/首页/设置/服务/详情兼容/备份回归。
- `.local/tmdb-final-analyze.log`：全部 26 个变更 Dart 文件 **No issues found**。
- `.local/tmdb-final-lifecycle-acceptance.log`：最终晚到分页守卫后的 **44 tests passed**，exit 0；该守卫及测试文件重新 analyze 无问题。
- `git diff --check`：exit 0。未提交或推送；无依赖修改。
- `test/tmdb_account_backup_test.dart`：实际生成并解包 ZIP，检查每一个条目均无用户令牌。

## UI 证据

`.local/tmdb-home-account-trending-after.png`：1000×900、暗色主题、确定性电影/剧集 fixture。使用仓库既有 `test_fonts.dart` 加载 CJK 与 MaterialIcons，避免 Flutter 默认 Ahem 字体方块影响判断。两行标题与卡片可见，未改主题、卡片或间距；本次为新增行及复制文案，视觉门槛不要求 Before。fixture 没有真实海报，所以图位占位不是实际 TMDB 图片可用性的证据。

## 已发现并处理的风险

| 发现 | 路由与结果 |
| --- | --- |
| v4 GET 是否只接受 Bearer 的误解 | 只读认证核查 run 1；Lead 独立核对官方文档，确认 GET 也接受 api_key，但应用凭据不代表当前用户身份 |
| 应用令牌与用户令牌文案混淆 | 原 UI child run 2；字段改名 API Read Access Token（应用），保留原表单行为；71 相关测试独立通过 |
| 过滤页连续扫描过多 | 原 feed child run 2；每 load 最多 8 批、零游标可续扫，不伪造网络错误；39 适配测试独立通过 |
| 保存新会话失败会留存旧账号 | 只读账号 review P2；Lead 用真实目录冲突重现，清理账号/待授权状态并增加代际；账号/归属 12 测试通过 |
| 短页/空页翻页、重试退避、关闭设置通知、离页租约 | Lead core 分别 RED/GREEN；保留原分页语义与一分钟失败退避；旧测试切换到真正的账户/home-provider 接缝 |
| 关闭后的晚到分页会创建 provider | Lead 最后源码审查，读取计数 0 vs 1 的 RED；分发前生命周期守卫修正，44 受影响回归通过 |
| 并发 Flutter 测试锁住 SQLite DLL | 仅处理 Lead 自己的测试作业并确认其结束；所有后续 Flutter 验证串行，没有删除 DLL 或杀其他任务进程 |

## 任务簿与路由

Hybrid：Lead 拥有账号及首页核心；内容 child 编辑范围 4 文件、run 2/3 通过；UI child 范围 3 文件、run 2/3 通过；只读认证与账号审查各 run 1。全部证据经 Lead 评审，而非以 ready 通知代替验收。本会话未记录 Session 子模型 allowlist，子任务使用继承路由；不声称 per-task routing 已启用或某条路由已授权。

## 限制

测试使用 MockClient 和浏览器边界替身；未替用户执行真实 TMDB 登录，未验证真人账号的返回数量或推荐质量。未构建/发布桌面安装包，交付为当前 dev1 工作区改动。
