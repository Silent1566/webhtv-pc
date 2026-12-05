# 播放核心切换与原生下载速度

## 当前范围
- 用户最新要求：撤回为测速引入的复杂链路，只显示当前下载速度。此要求取代先前代理测速和可信服务白名单方案。
- 保留 MPV/MDK 播放中切换和默认核心设置；点播保留位置、暂停、音量/静音与倍速，直播重新拉流。
- MDK 读取 fresh FVP/MDK `mediaInfo.bitRate`，bit/s 除以 8 转 bytes/s，复用既有屏显与刷新周期。原生值可能滞留，不对相同数值猜零，不宣称精确实时收包计数。
- 无效或不可用值与真实零区分；本地文件和未打开/已停止媒体不展示容器码率。暂停仍可能下载。
- 不为网速修改 URL、Headers 或播放路径；原有代理用途、MPV 采样和代理字节统计保持。
- 删除测速强制代理、可信服务设置/持久化/授权撤销及专用 TCP/TLS 适配层；不修改用户真实配置。
- FVP 已是当前 MDK 的适配层，不添加第三核心、不升级或替换依赖。

## 执行计划与账本
当前基线 HEAD ca431af；本次撤回前工作区备份 `/var/tmp/mdk-rate-before-simplify-owbximfg.zip`。不提交、不切分支、不整体重置工作区。

1. **代理撤回 run1/3，已核对差异**（Lead 验证三个文件与 HEAD 相同、五个新增文件不存在；子任务六文件回归 227 passed，`/var/tmp/rollback-speed-transport-run1-tests.log`，最终合并回归另计）：`core/proxy_policy.dart`、`services/proxy_server.dart`、`test/phase2_proxy_test.dart` 定向恢复；删除仅服务于可信授权与自定义连接的模型和测试。验证原有代理/HLS/Android 回归。
2. **设置撤回 run1/3，已核对差异**（Lead 验证三个生产文件与 HEAD 相同、五个新增文件不存在；44 项偏好与 11 项设置/临时截图测试通过，同场景 1280×720 dark 前后截图已审阅；最终合并回归另计）：`ui_preferences_store.dart`、`app_state.dart`、`diagnostics_pages.dart` 定向恢复；删除可信服务页面和专属测试。保留核心选择设置，验证既有设置与偏好行为。
3. **原生网速 run2/3，已验收**（run1 通过后，Lead 发现 Windows 本地路径、停止后暂停及自然结束重播门控边界；run2 全部以 RED→GREEN 闭环，17 项原生速率测试通过）：MDK engine/player 到 controller 的窄接线，页面不再强制代理；恢复数值屏显、移除代理来源标签。先验证 native sample 的 RED→GREEN，再验证切核与现有网速测试。
4. **Lead acceptance run2，已通过**：独立审阅最终 diff，查找撤回功能残留；运行 MDK、核心切换、网速、设置与代理合并回归；静态分析与 diff 检查。截图验证只涉及回退后的原有显示，不新增设计。

## 验收条件
- 每次 MDK 采样读取引擎最新值并转换单位；变化值、无效值、真实零、停止/本地文件与暂停都有测试。
- 不存在测速专属代理入口、可信服务菜单、授权模型或自定义连接层。原有代理功能仍可用。
- 播放核心切换和默认值持久化不回退。异步打开的过期回调不覆盖新媒体。
- 未亲自运行的平台不宣称通过；本轮无真实用户内网请求。

## 既有证据
此前 Linux libmdk 0.39.0 受控采样发现 `bitRate` 停流时可能保留旧值，详见 [FVP/MDK 评估](../../fvp-mdk-assessment.md)。该限制随直接采样保留，不再通过引入代理来规避。此前测试与真实 MDK 冒烟仅是历史证据；本轮最终结果如下。

## 本轮最终证据
- Lead 完整合并回归：25 个测试文件、495 passed，退出 0；`/var/tmp/lead-mdk-simple-rate-tests.log`。
- 边界修正后 Lead 复跑全部直接受影响的 MDK、核心切换、网速和播放代理生命周期：9 个文件、125 passed，退出 0；`/var/tmp/lead-mdk-simple-rate-final-tests.log`。
- 最终 17 项静态分析无问题，退出 0；`/var/tmp/lead-mdk-simple-rate-final-analyze.log`；`git diff --check` 通过。
- 已独立逐字节核对 8 个撤回文件与 HEAD 相同；核心选择菜单/设置和默认值测试与撤回前备份相同。删除功能的生产引用搜索为 0。
- 设置前后图：`/var/tmp/trusted-media-settings-evidence/connections-1280x720-dark{,-after-removal}.png`，同尺寸/主题，原图为展示新增入口有滚动偏移；删除后恢复顶端。屏显前后图：`apps/desktop-flutter/build/proxy-rate-label/{before,after}-small-wide-rate.png`，320×240 同场景/主题。
- 审阅发现并闭环：Windows drive 被误认为网络 scheme；停止后 paused 事件复活旧速率；自然结束后重播未恢复速率。均由原子任务 run2 最小修正与红绿测试验证，无未路由缺陷。
- MDK 原生估值可能滞后，这是直接使用原生字段的已知限制，已在现有屏显设置帮助中说明；不猜零、不新增代理。
- 本次没有重新打包、没有真实 FVP 播放运行验证、没有访问用户内网流，也没有验证 Windows/macOS 原生运行。
- 子任务路线 deepseek-official/gpt-6-astra；本 Session 未记录模型白名单，未宣称存在每任务授权路由策略。
