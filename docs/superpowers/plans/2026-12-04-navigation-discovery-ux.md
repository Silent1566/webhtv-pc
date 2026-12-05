# 导航详情自动找源体验优化

## 已批准的目标
用户选择“详情优先＋后台找源＋手动搜索兜底”，2026-12-04 授权开始优化。进入详情不自动播放，不自动跳搜索。保留普通可播放站点行为、换源全选、候选错误回退和即时匹配线路同步。

## 决策与兼容边界
- 内部枚举/序列化 key 不变：autoPlay 表示自动找源，legacy 表示手动找源，search 为直接搜索，sourceAware 为按源设置。
- 新安装/缺字段/非法模式缺省为 autoPlay；已明确保存的四种模式必须原样保留。不会更改真实用户设置/数据库、订阅或源能力标记。
- 设置模式标签依次为“自动找源（推荐）”“手动找源”“直接搜索”“按源设置（兼容）”；摘要可用短标签。说明自动找源不受原导航站换源开关限制，但目标源资格/范围/顺序保持现有规则。
- 默认自动分支立即显示轻量查找状态；允许既有不超过 3 秒的元数据准备，不阻塞详情首屏。未找到真实线路时不显示虚假线路栏。
- 有结果逐源并入，不抢走手选线路/集/范围，不自动播放；仍沿用完整度/可靠身份/来源数限制。
- 无结果停留详情，提供手动找源和重新查找；不显示大空白/重型弹窗，不自动转搜索。
- 提前点播放复用正在进行的发现任务；同轮无合格目标时结束等待并给出可操作反馈，不无意义地重搜同批站点。显式“重新查找”才开新轮。无后台发现的兼容按源模式仍保留显式点播精确匹配路径。
- 手动找源打开既有换源浮层（应用即搜索）；手选真实线路只播该线。查找与解析/播放验证概念分开，不提前宣称可播成功。
- 路由/配置/季集归属、取消、播放器打开后的迟到线路、重复点击均要验证。

## 拓扑与文件边界
Fan-out：三个独立写入边界，枚举与状态 API 已固定。Lead 拥有本计划与验收。

| Task | Contract / boundary | Runs | Status |
| --- | --- | --- | --- |
| A | core/navigation_playback.dart + settings/persistence tests，默认与持久化 | 1/3 | accepted: Lead 27 tests passed |
| B | ui/navigation_playback_settings_page.dart, diagnostics_pages.dart + settings page/visual tests，名称与选择顺序 | 1/3 | accepted: Lead 61 tests, matched dark/light captures |
| C | ui/browse_pages.dart + navigation flow/failure/detail/visual tests，查找 UI 与生命周期 | 1/3 | accepted: Lead combined 322 tests, matched detail captures |

A/B/C 都使用 apps/desktop-flutter 下相对路径；完整 brief 由 Lead 发给各子代理。不存在新增跨模块回调：B/C 使用既有 mode 枚举和 setNavigationPlaybackSettings。C 不更改持久化或源资格。所有实施先写回归并实证 RED/GREEN。最多 3 runs/brief，commands/tests unlimited，文件数见每份 brief；禁止覆盖前轮未提交成果。

## 预检
| Interface / task | Check | Ruling |
| --- | --- | --- |
| A → B/C | 默认值改变，但枚举/序列化及状态 setter 不变 | 显式设置保持；依赖旧默认的 fixture 明确写出旧模式 |
| B → C | 模式显示文案不作为逻辑判定 | C 使用枚举，允许详情 CTA 使用更短“播放/手动找源” |
| A | default 与 decoder 必须一致，旧保存值必须保留 | 测试缺省和每个旧模式 round trip |
| B | 设置仍有四种模式，兼容模式不能隐藏或迁移 | 推荐优先排列，说明优先级/范围不变 |
| C | 新状态要覆盖延迟/进行中/空结果/取消，不能每帧重启请求 | UI 状态由受控会话派生；重试显式启动 |

## 验收
- Lead 独立审阅增量 diff，运行默认/偏好/设置 UI/导航 session/flow/failure/detail/换源等组合回归。
- UI 使用同场景、视口、主题、滚动位置 Before/After（不可得时注明原因并提交 After）。测试字体可读，宽/窄及明暗覆盖。
- 错误取消不串页；进入详情零播放调用；选择动作不自动改变模式。
- 测试环境隔离 temp AppPaths；不运行生产应用访问真实配置，不依赖第三方站点。
- 不提交、不推送、不重新打包/发布；最终摘要标明代码验证与原生解码实测边界。

证据归档：.local/nav-discovery-ux/。任务开始保存工作区 diff 及关键文件副本，便于区分前轮未提交修改。

## Lead 验收记录（已完成）
- A：独立 default/persistence 27 项通过；保留四种显式模式及外部 UI 数据，生产仅两处缺省变更。
- B：独立 settings/model/persistence/visual 61 项通过；宽暗/窄亮配对截图核对，名称、顺序、回滚与键盘选择正确。
- C：已比对任务前 browse_pages 快照并完成生命周期审阅；pending/empty/disabled/results 配对截图和真实 Navigator push/pop 回归通过。审阅中发现的“无合格来源”与“未勾选来源”混淆已修正；元数据等待/中途改模式、覆盖路由迟到结果、取消旧缓存点播风险已通过新增 RED/GREEN 修正和验证。
- 相邻兼容性：nav_source_detail_ui/no_play_line_detail_ui/detail_source_swap/detail_source_swap_season/recommendation_back_navigation/detail_removed_actions/detail_section_rhythm 共 72 项通过，日志 lead-compatibility.log。
- 最终 Lead 组合验收：15 个 suite 共 322 项通过；15 个修改 Dart 文件分析 No issues found；git diff --check 通过。日志 lead-final-tests.log / lead-final-analyze.log。上述计数有重叠，不累加为一次测试总数。
- 交付边界：源码及测试已更新，未提交/推送/重新打包或发布，未修改真实用户配置，未验证第三方站源实播或原生解码。旧显式模式保留，用户可在设置中手选“自动找源（推荐）”。
- 路由记录：本 Session 的 list_subagent_models 未记录 Session allowlist（Unlisted）；三个任务显式选择同一 deepseek-official/gpt-6-astra，不将该目录结果称为授权清单。
