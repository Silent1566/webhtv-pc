# 新外壳前后对照 — 2026-11-29

本轮范围：顶部操作带、原生窗口标题区、底部八入口悬浮导航与内容净空。配色、用户壁纸/Logo、播放和站源业务保持。

## 同场景对照

四组 Before/After 均为实际 Flutter AppShell + DesktopWindowFrame 渲染，非效果图：

| 主题 / 视口 | Before | After |
|---|---|---|
| 暗色1280×800 | [Before](before-dark-1280x800.png) | [After](after-dark-1280x800.png) |
| 暗色1024×640 | [Before](before-dark-1024x640.png) | [After](after-dark-1024x640.png) |
| 亮色1280×800 | [Before](before-light-1280x800.png) | [After](after-light-1280x800.png) |
| 亮色1024×640 | [Before](before-light-1024x640.png) | [After](after-light-1024x640.png) |

After 均在最终48px窗口按钮和大字角标修正后重拍；Before 文件及元数据未修改。真实Noto CJK/Material字体、DPR1，本地StationFixture空内容配置，无外部影视数据。

## 压力与交互状态

- [悬停与真实追剧角标](after-dark-hover-badge-1280x800.png) / [键盘焦点](after-dark-focus-1280x800.png)
- [1.4倍文字](after-dark-large-text.png) / [480px压力宽度](after-dark-small-width.png)
- [长配置与站点名称](after-dark-longnames.png) / [未导入配置](after-dark-no-config.png)
- [设置页](after-dark-settings-1024x640.png) / [历史记录末行](after-dark-history-last-row-1024x640.png)

480px是低于产品最小窗口1024×640的额外压力检查，Dock横向滚动而非删除入口。常规尺寸八项常显。历史末行截图取自实际24条本地记录，滚到最后并通过长按操作检查；海报占位如实显示无图片。

## 取证来源

原图来自 .local/atrium-shell-evidence/integration；路径和SHA-256见 captures.json。截图未绘制修补、拼接或修改像素。此目录16张图与上一轮面板取证、被旧测试覆盖的历史临时文件相互独立。

### 历史临时取证事故

旧 glass_surface_test 回归意外覆盖了26个Git忽略的旧临时截图/探针文件，未影响源码、本目录新取证和原Before图。用户选择“保全并隔离，继续本轮”：26个发现时文件已完整保留并记录哈希；其中3张按旧报告SHA-256精确恢复，其余23个旧原始输出无可靠副本，已明确标记不能再作为原始历史证据。旧测试输出已隔离并通过真实路径／别名保护、原材质13项回归和151文件哈希不变验证，详见[verification.md](verification.md)。未将重新渲染的旧文件伪称为恢复。

本轮截图与测试是软件渲染/受控媒体夹具，不代表WindowsGPU、真实解码、原生窗口管理器性能或发布包验收。未构建发行包、未提交或推送。
