# 免 Token 默认启用与多字幕管理实施计划

## 已定范围
- 2026-12-14 用户要求：免 Token 源默认开启；本集多个字幕需要有可见入口，参照安卓版和桌面弹幕多来源；核实并补齐第二字幕。
- 本计划替代此前 subtitle-source-parity 文档中「新增免 Token 源默认关闭」决定。默认开启迅雷、射手、SubtitleDB、Gestdown、Subtis；缺失旧字段回落开启，明确 false 保留。自动匹配仍默认关闭，收费/需 Key 源维持鉴权与显式开关。
- 当前媒体字幕管理沿用播放器锚点弹层、主题 tokens、键盘和低成本玻璃，不重构视频页。展示主/次选择、当前条数、名称/语言/格式/来源；保留本集已成功下载的不同字幕，按来源身份去重。
- MPV 支持已加载内嵌和外挂的第二字幕；主次同轨必须关闭实际副轨并同步 UI；MDK 仅主字幕，明确双字幕不可用，不自动更换核心。

## 拓扑和任务书
Hybrid：主线程冻结默认和现有接口，两个正交任务并行；各自完整自测，主线程负责最终 diff、风险相关回归、视觉与原生证据验收。
| 任务 | 所有者 / 运行 | 写边界 | 接口与验收 |
| --- | --- | --- | --- |
| 默认和旧设置兼容 | tokenless-defaults，1/3 | core/subtitle_settings.dart、ui/subtitle_settings_page.dart 和已明确的 11 个来源/设置测试 | 五源开启、旧 partial JSON 升级、显式关持久化、源数准确、独立自动匹配开关；不改 adapters |
| 多字幕管理及副轨 | subtitle-management，1/3 | core/subtitle.dart、player_controller/page/subtitle_menu.dart 与已明确的 6 个轨道/管理测试 | optional 来源信息、不破坏既有构造器、多个已成功字幕可选；原生 A/B/A + secondary-sid + 失败/过期/同轨回退；本集缓存与视频进度不变 |
| 接受和记录 | lead | 本文与先前文档；不碰活跃子任务边界 | 独立定向回归、全量静态分析、最终 diff 和相同场景截图；发现缺陷回送原所有者 |

## 执行约束
- 子任务每简报最多 3 次总运行；默认任务最多 13 个编辑文件，字幕管理最多 10 个；命令/检索/测试不限；不允许子代理再分派或提交。
- 不改用户运行数据目录、不写安卓参考仓库、不增依赖、不提交/推送。保留上一任务全部改动及预存 untracked build 目录。
- 部署后的旧配置不会被自动重写；新的应用读取缺失默认值时生效，明确关闭值仍生效。
- 字幕源公网可用性不由离线契约测试保证；来源「默认开启」不等于「本片有结果」，射手需要本地文件、Gestdown 需要剧集季集。

## 验证
- 来源设置和 adapter 全组，phase9_preferences/settings_forms_refresh；菜单、次字幕、controller lifecycle、player_origin_interactions/visual；dart analyze 改动文件与 git diff --check。
- Native: WEBHTV_TEST_LIBMPV=/home/maple/orca/webhtv-pc/.local/distro-libs/usr/lib/x86_64-linux-gnu/libmpv.so.2，配套 LD_LIBRARY_PATH，HEADLESS ao/vo=null，本地 SRT/ASS fixtures。
- UI 回归：同场景明/暗主题、1024×640 和 1280×800、系统文字缩放；Before/After，若可靠 Before 缺失记录 After-only 原因。

## 检查点
- 初始检验：原 native 主字幕复用代码存在；rawSubtitleTrackInfos 错误排除外挂轨；主菜单原来单列表缺来源识别；用户实际日志为 MDK。
- 初始默认修改后来源/设置测试 19 处失败，均已交默认任务逐项调整真实断言，不删除请求数/持久化/安全断言。
- 正在等待两任务首轮证据；尚未验收或宣称完成。